package main

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

var errUnknownUsageHost = errors.New("unknown usage host")

func (s *Store) reportBetween(ctx context.Context, host string, start, end time.Time) (Report, error) {
	tx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return Report{}, err
	}
	defer tx.Rollback()
	sources, err := s.usageSources(ctx, tx, host)
	if err != nil {
		return Report{}, err
	}
	if len(sources) == 0 && host != "" {
		return Report{}, errUnknownUsageHost
	}
	selected := make([]Snapshot, 0, len(sources))
	partial := false
	for _, source := range sources {
		read := func(desktop *sql.Tx) error {
			span := usageInterval{start, end, desktop}
			c, err := source.coverage(ctx, tx, &span)
			if err != nil {
				return err
			}
			buckets, err := span.buckets(ctx, c)
			if err != nil {
				return err
			}
			partial = partial || c.partial
			snap := source.Snapshot
			snap.Buckets, snap.Quotas = buckets, nil
			selected = append(selected, snap)
			return nil
		}
		if source.Origin == s.id {
			err = s.withDesktopLedger(read)
		} else {
			err = read(nil)
		}
		if err != nil {
			return Report{}, err
		}
	}
	report, err := s.reportSnapshots(selected, host, "", "")
	if err != nil {
		return Report{}, err
	}
	report.TimePrecision = "second"
	if partial {
		report.TimePrecision = "partial"
	}
	return report, nil
}

func usageMidnight(instant time.Time, location *time.Location) time.Time {
	year, month, day := instant.In(location).Date()
	return time.Date(year, month, day, 0, 0, 0, 0, location)
}

type usageInterval struct {
	start, end time.Time
	desktop    *sql.Tx
}

func (span usageInterval) contains(d accountingDay) bool {
	return d.Start >= span.start.Unix() && d.End <= span.end.Unix()
}

func (span usageInterval) wholeDesktopDay(bounds []accountingDay, start int64) bool {
	d, ok := accountingDayAt(bounds, start)
	return ok && span.contains(d)
}

func (span usageInterval) direct(d *usageDay) bool {
	return span.desktop != nil && d.Agent != "openclaw" && d.Agent != "hermes" &&
		(!d.bounded || d.start.Before(span.start) || d.end.After(span.end))
}

func (span usageInterval) buckets(ctx context.Context, c *sourceCoverage) ([]Bucket, error) {
	var out []Bucket
	if span.desktop != nil {
		// Exact local events fill only the gaps between complete accounting
		// days. Those gaps need not match the machine's current midnights.
		lo := span.start
		read := func(hi time.Time) error {
			if !hi.After(lo) {
				return nil
			}
			buckets, err := desktopUsageBetween(ctx, span.desktop, lo, hi)
			out = append(out, buckets...)
			return err
		}
		for _, d := range c.DayBounds {
			if span.contains(d) {
				if err := read(time.Unix(d.Start, 0)); err != nil {
					return nil, err
				}
				lo = time.Unix(d.End, 0)
			}
		}
		if err := read(span.end); err != nil {
			return nil, err
		}
	}
	for _, f := range c.rows {
		if c.superseded(f) {
			continue
		}
		if span.desktop == nil || f.Source != "desktop" {
			c.partial = true
		}
		out = append(out, Bucket{Agent: f.Agent, Model: f.Model, Counts: f.counts()})
	}
	for _, d := range c.days {
		if !d.end.After(span.start) || !d.start.Before(span.end) || span.direct(d) {
			continue
		}
		// Unbounded legacy dates span every possible UTC offset.
		if d.ambiguous || d.start.Before(span.start) || d.end.After(span.end) {
			c.partial = c.partial || d.hasUsage() || d.Events > 0
			continue
		}
		if d.remainder != (Counts{}) {
			out = append(out, Bucket{Agent: d.Agent, Model: d.Model, Counts: d.remainder})
		}
	}
	return out, nil
}

const desktopUnknownCost = "e.cost_source = 'unknown' AND (e.tokens_reported != 0 OR e.credits_picos IS NULL)"

func desktopUsageBetween(ctx context.Context, db *sql.Tx, start, end time.Time) ([]Bucket, error) {
	rows, err := db.QueryContext(ctx, `SELECT '', s.provider_id, coalesce(e.model_canonical,''),
		SUM(e.tokens_input), SUM(e.tokens_output), SUM(e.tokens_cache_read),
		SUM(e.tokens_cache_write_5m + e.tokens_cache_write_1h), SUM(coalesce(e.cost_usd_micros,0)),
		SUM(`+desktopUnknownCost+`),
		SUM(e.tokens_reported = 0), count(*), SUM(coalesce(e.credits_picos,0))
		FROM usage_events e JOIN agent_sessions s ON s.id = e.session_id
		WHERE e.observed_epoch_ms >= ? AND e.observed_epoch_ms < ?
		AND s.status != 'deleted' AND s.provider_id NOT IN ('openclaw','hermes')
		GROUP BY s.provider_id, coalesce(e.model_canonical,'')`, start.UnixMilli(), end.UnixMilli())
	if err != nil {
		return nil, err
	}
	return scanBucketRows(rows)
}
