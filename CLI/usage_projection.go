package main

import (
	"database/sql"
	"math"
	"slices"
	"sort"
	"time"
)

// The normal case is a daily bucket wholly represented in fine_usage.
// Exceptions name the original bucket index. Zero fine counts mean
// daily-only, an absent one means the two projections could not be split.
type usageProjection struct {
	Through  int64        `json:"through"`
	Splits   []usageSplit `json:"splits,omitempty"`
	Unmapped bool         `json:"unmapped,omitempty"`
}

type usageSplit struct {
	Bucket int     `json:"bucket"`
	Fine   *Counts `json:"fine,omitempty"`
}

func (p *usageProjection) valid(buckets []Bucket) bool {
	if p == nil {
		return true
	}
	if p.Through < 0 || p.Through == math.MaxInt64 {
		return false
	}
	last := -1
	for _, split := range p.Splits {
		if split.Bucket <= last || split.Bucket >= len(buckets) {
			return false
		}
		last = split.Bucket
		if split.Fine != nil {
			if !split.Fine.valid() || split.Fine.Credits != 0 || split.Fine.UnknownTokens != 0 {
				return false
			}
			if _, ok := buckets[last].Counts.withoutFine(*split.Fine); !ok {
				return false
			}
		}
	}
	return true
}

// Capture the position only after applying this scan's exact fine projection
// in the transaction that publishes its daily buckets. Quota refreshes reuse it.
func (snap *Snapshot) recordProjection(tx *sql.Tx, buckets []Bucket, desired map[fineKey]historyFine, recorded map[usageDayKey]Counts) error {
	var p usageProjection
	if err := tx.QueryRow("SELECT coalesce(max(seq),0) FROM history_log").Scan(&p.Through); err != nil {
		return err
	}
	bounds := snap.projectedDays(buckets, desired, recorded)
	snap.Buckets, snap.DayBounds, snap.UsageProjection = buckets, bounds, nil
	c := coverageFor(usageSource{Snapshot: *snap})
	for _, row := range desired {
		f, err := c.record(row)
		if err != nil {
			return err
		}
		p.Unmapped = p.Unmapped || f.day == nil
	}
	for i, b := range buckets {
		key := usageDayKey{b.Day, b.Agent, b.Model}
		d := c.days[key]
		part := d.fine
		unconfirmed := d.uncertain && recorded[key] != part && b.Counts.fineFields() != part
		if _, ok := b.Counts.withoutFine(part); !ok || d.ambiguous || d.duplicate || unconfirmed {
			p.Splits = append(p.Splits, usageSplit{Bucket: i})
		} else if part != b.Counts.fineFields() {
			p.Splits = append(p.Splits, usageSplit{Bucket: i, Fine: &part})
		}
	}
	snap.UsageProjection = &p
	return nil
}

// A saved date can outlive the time zone in which it was indexed. Retain
// its original bounds. A legacy date can regain bounds if signed adjacent
// dates pin both ends and the timed rows reconcile with the daily totals.
func (snap Snapshot) projectedDays(buckets []Bucket, desired map[fineKey]historyFine, recorded map[usageDayKey]Counts) []accountingDay {
	old := make(map[string]accountingDay)
	previous := make(map[usageDayKey]Counts, len(snap.Buckets))
	for _, b := range snap.Buckets {
		old[b.Day] = accountingDay{}
		previous[usageDayKey{b.Day, b.Agent, b.Model}] = b.Counts
	}
	for _, d := range snap.DayBounds {
		old[d.Day] = d
	}
	changed := make(map[string]bool)
	for _, b := range buckets {
		key := usageDayKey{b.Day, b.Agent, b.Model}
		if counts, ok := previous[key]; !ok || counts != b.Counts {
			changed[b.Day] = true
		}
		delete(previous, key)
	}
	for key := range previous {
		changed[key.date] = true
	}

	dates := make(map[string]accountingDay)
	check := make(map[string]bool)
	for _, b := range buckets {
		if _, ok := dates[b.Day]; ok {
			continue
		}
		previous, exists := old[b.Day]
		dates[b.Day] = previous
		if exists && previous.Day == "" {
			date, err := time.Parse(time.DateOnly, b.Day)
			if err != nil {
				continue
			}
			left, right := old[date.AddDate(0, 0, -1).Format(time.DateOnly)], old[date.AddDate(0, 0, 1).Format(time.DateOnly)]
			candidate := accountingDay{Day: b.Day, Start: left.End, End: right.Start}
			if left.Day != "" && right.Day != "" && candidate.validFor(date) {
				dates[b.Day], check[b.Day] = candidate, true
			}
			continue
		}
		if exists && !changed[b.Day] {
			continue
		}
		start, err := time.ParseInLocation(time.DateOnly, b.Day, time.Local)
		if err != nil {
			continue
		}
		current := accountingDay{b.Day, start.Unix(), start.AddDate(0, 0, 1).Unix()}
		if current != previous {
			dates[b.Day], check[b.Day] = current, true
		}
	}
	var bounds []accountingDay
	for _, d := range dates {
		if d.Day != "" {
			bounds = append(bounds, d)
		}
	}
	sort.Slice(bounds, func(i, j int) bool { return bounds[i].Day < bounds[j].Day })
	// A zone change can produce overlapping adjacent dates. Never displace
	// the earlier evidence with an inferred interval.
	out := bounds[:0]
	for i, d := range bounds {
		if check[d.Day] && ((i > 0 && bounds[i-1].End > d.Start) ||
			(i+1 < len(bounds) && d.End > bounds[i+1].Start)) {
			continue
		}
		out = append(out, d)
	}
	// A newly indexed adjacent date can contain observations that would
	// fall in the old interval. Don't sign a contradictory partition.
	observed := make(map[usageDayKey]Counts)
	for _, row := range desired {
		if d, ok := accountingDayAt(out, row.Start); ok {
			key := usageDayKey{d.Day, row.Agent, row.Model}
			counts := observed[key]
			counts.add(row.counts())
			observed[key] = counts
		}
	}
	for _, b := range buckets {
		key := usageDayKey{b.Day, b.Agent, b.Model}
		// CLI samples carry their recorded date even if only a subset has
		// timestamps. The desktop ledger stores dates on rollups only.
		expected := b.Counts.fineFields()
		if counts, ok := recorded[key]; ok {
			expected = counts
		}
		if (check[b.Day] || observed[key].Events > 0) && (observed[key] != expected || expected.Events == 0) {
			delete(dates, b.Day)
		}
		delete(observed, key)
	}
	for key := range observed {
		delete(dates, key.date)
	}
	return slices.DeleteFunc(out, func(d accountingDay) bool { return dates[d.Day].Day == "" })
}
