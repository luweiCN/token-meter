package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"slices"
	"sort"
	"time"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

type accountingDay struct {
	Day   string `json:"day"`
	Start int64  `json:"start"`
	End   int64  `json:"end"`
}

func (d accountingDay) validFor(date time.Time) bool {
	return d.Start < d.End && d.Start >= date.Unix()-14*3600 && d.Start <= date.Unix()+12*3600 &&
		d.End >= date.Unix()+10*3600 && d.End <= date.Unix()+36*3600
}

func accountingDayAt(bounds []accountingDay, start int64) (accountingDay, bool) {
	i := sort.Search(len(bounds), func(i int) bool { return bounds[i].End > start })
	if i == len(bounds) || bounds[i].Start > start || start+300 > bounds[i].End {
		return accountingDay{}, false
	}
	return bounds[i], true
}

func validAccountingDays(s Snapshot) bool {
	if len(s.DayBounds) == 0 {
		return true
	}
	dates := make(map[string]bool)
	for _, b := range s.Buckets {
		dates[b.Day] = true
	}
	if s.UsageProjection == nil && len(dates) != len(s.DayBounds) {
		return false
	}
	for i, d := range s.DayBounds {
		t, err := time.Parse(time.DateOnly, d.Day)
		if err != nil || !dates[d.Day] || !d.validFor(t) ||
			(i > 0 && (s.DayBounds[i-1].Day >= d.Day || s.DayBounds[i-1].End > d.Start)) {
			return false
		}
	}
	return true
}

func (row historyFine) counts() Counts {
	return Counts{Input: row.Input, Output: row.Output, CacheRead: row.CacheRead, CacheWrite: row.CacheWrite,
		CostMicros: row.CostMicros, UnknownCost: row.UnknownCost, Events: row.Events}
}

func (c Counts) fineFields() Counts {
	c.UnknownTokens, c.Credits = 0, 0
	return c
}

func (c Counts) withoutFine(f Counts) (Counts, bool) {
	c.Input -= f.Input
	c.Output -= f.Output
	c.CacheRead -= f.CacheRead
	c.CacheWrite -= f.CacheWrite
	c.CostMicros -= f.CostMicros
	c.UnknownCost -= f.UnknownCost
	c.Events -= f.Events
	return c, c.valid() && (f == (Counts{}) || c.Events != 0 || c.fineFields() == (Counts{}))
}

type usageSource struct {
	Snapshot
	applied int64
}

type usageDayKey struct{ date, agent, model string }

type usageDay struct {
	Bucket
	start, end      time.Time
	bounded         bool
	duplicate       bool
	ambiguous       bool
	uncertain       bool
	baseline        Counts // fine portion when the daily bucket was generated
	proven          bool
	fine            Counts // portion actually received, after replacements and deletions
	timedNoTokens   int64
	timedWithTokens int64
	timedEvidence   bool
	remainder       Counts
	calendarOnly    bool
	staleFine       bool
	partial         bool
}

type fineObservation struct {
	historyFine
	first, last string // possible source dates, independent of the viewer
	day         *usageDay
	ambiguous   bool
}

func (f fineObservation) date() string {
	if f.first == f.last {
		return f.first
	}
	return ""
}

func datesWithin(first, last, from, to string) bool {
	return (from == "" || first != "" && first >= from) && (to == "" || last != "" && last <= to)
}

type sourceCoverage struct {
	usageSource
	bounds  map[string]accountingDay
	days    map[usageDayKey]*usageDay
	rows    []fineObservation
	behind  bool
	partial bool
}

func coverageFor(source usageSource) *sourceCoverage {
	c := &sourceCoverage{usageSource: source, bounds: make(map[string]accountingDay), days: make(map[usageDayKey]*usageDay)}
	p := source.UsageProjection
	c.behind = p != nil && source.applied < p.Through
	c.partial = c.behind || source.Revision == 0 || source.PartialSources > 0
	for _, bound := range source.DayBounds {
		c.bounds[bound.Day] = bound
	}
	split := 0
	for i, b := range source.Buckets {
		key := usageDayKey{b.Day, b.Agent, b.Model}
		d := &usageDay{Bucket: b, baseline: b.Counts.fineFields(), proven: p != nil}
		if p != nil && split < len(p.Splits) && p.Splits[split].Bucket == i {
			part := p.Splits[split].Fine
			d.proven = part != nil
			if part != nil {
				d.baseline = *part
			}
			split++
		}
		if prev := c.days[key]; prev != nil {
			prev.Counts.add(b.Counts)
			prev.duplicate, prev.proven = true, false
			continue
		}
		if bound, ok := c.bounds[b.Day]; ok {
			d.bounded = true
			d.start, d.end = time.Unix(bound.Start, 0).UTC(), time.Unix(bound.End, 0).UTC()
		} else {
			date, _ := time.Parse(time.DateOnly, b.Day)
			d.start, d.end = date.Add(-14*time.Hour), date.Add(36*time.Hour)
		}
		c.days[key] = d
	}
	return c
}

// A signed exclusion is definitive. Only undated intervals can participate
// in the legacy overlap check, even when no signed date contains this row.
func (c *sourceCoverage) record(row historyFine) (fineObservation, error) {
	f := fineObservation{historyFine: row}
	if bound, ok := accountingDayAt(c.DayBounds, row.Start); ok {
		f.first, f.last = bound.Day, bound.Day
		f.day = c.days[usageDayKey{f.first, row.Agent, row.Model}]
		if f.day != nil {
			f.day.timedEvidence = true
		}
	} else {
		start := time.Unix(row.Start, 0).UTC()
		last := start.Add(14*time.Hour + 5*time.Minute - time.Nanosecond).Format(time.DateOnly)
		for t := start.Add(-12 * time.Hour); ; t = t.AddDate(0, 0, 1) {
			date := t.Format(time.DateOnly)
			bound, known := c.bounds[date]
			if !known || bound.Start < row.Start+300 && bound.End > row.Start {
				if f.first == "" {
					f.first = date
				}
				f.last = date
				if d := c.days[usageDayKey{date, row.Agent, row.Model}]; d != nil {
					d.timedEvidence = true
					if f.day != nil {
						f.day.ambiguous, d.ambiguous, f.ambiguous = true, true, true
					}
					f.day = d
				}
			}
			if date == last {
				break
			}
		}
		c.partial = true
	}
	if f.day != nil && !f.ambiguous {
		f.day.uncertain = f.day.uncertain || f.date() == ""
		var ok bool
		if f.day.fine, ok = f.day.fine.checkedSum(row.counts()); !ok {
			return f, errors.New("daily totals exceed supported range")
		}
		if row.Events == 1 {
			if row.counts().tokens() > 0 {
				f.day.timedWithTokens++
			} else if row.CostMicros > 0 || row.UnknownCost > 0 {
				f.day.timedNoTokens++
			}
		}
	} else {
		c.partial = true
	}
	return f, nil
}

const quotaScanFailuresKey = "usage.scanFailureKinds"

func recordQuotaScanFailures(tx *sql.Tx, kinds []string) error {
	if len(kinds) == 0 {
		_, err := tx.Exec("DELETE FROM settings WHERE k=?", quotaScanFailuresKey)
		return err
	}
	slices.Sort(kinds)
	data, err := json.Marshal(kinds)
	if err != nil {
		return err
	}
	_, err = tx.Exec("INSERT OR REPLACE INTO settings(k,v) VALUES(?,?)", quotaScanFailuresKey, string(data))
	return err
}

func (s *Store) windowCoverageIssues(ctx context.Context, tx *sql.Tx, c *sourceCoverage) ([]windowusage.UsageIssue, error) {
	var issues []windowusage.UsageIssue
	localizedSync := false
	for _, d := range c.days {
		provider := windowusage.ProviderForAgent(d.Agent)
		if provider == "" {
			provider = d.Agent
		}
		scope := windowusage.UsageIssue{Device: c.Origin, Provider: provider, Model: d.Model, From: d.start, Through: d.end}
		add := func(kind windowusage.Issue, tokenOnly bool) {
			finding := scope
			finding.Kind, finding.TokenOnly = kind, tokenOnly
			issues = append(issues, finding)
		}
		if !d.bounded || d.uncertain || d.ambiguous {
			add(windowusage.IssueDayBoundary, false)
		}
		behindDay := c.behind && d.proven && d.fine != d.baseline && !d.ambiguous
		if behindDay {
			add(windowusage.IssueSyncGap, false)
			localizedSync = true
		}
		unplaced := d.remainder.fineFields()
		if d.ambiguous || d.uncertain || !d.bounded || behindDay {
			unplaced = Counts{}
			if d.proven && !c.behind {
				unplaced, _ = d.Counts.fineFields().withoutFine(d.baseline)
			} else if !d.timedEvidence && !c.behind {
				unplaced = d.Counts.fineFields()
			}
		}
		if unplaced.Events != 0 || unplaced.tokens() != 0 {
			add(windowusage.IssueMissingUsage, false)
		} else if unplaced.CostMicros != 0 || unplaced.UnknownCost != 0 {
			add(windowusage.IssueMissingPrice, false)
		}
		if !c.behind && d.proven && c.applied == c.UsageProjection.Through && d.bounded && !d.ambiguous && d.fine != d.baseline {
			expected, have := d.baseline, d.fine
			if expected.Events != have.Events || expected.tokens() != have.tokens() {
				add(windowusage.IssueMissingUsage, false)
			} else {
				add(windowusage.IssueMissingPrice, false)
			}
		}
		if c.unlocatedMissingTokens(d) {
			add(windowusage.IssueMissingUsage, true)
		}
	}
	if c.Revision == 0 || c.behind && (!localizedSync || c.UsageProjection.Unmapped) {
		issue := windowusage.UsageIssue{Kind: windowusage.IssueSyncGap, Device: c.Origin}
		if c.Observed != 0 {
			issue.Through = time.Unix(c.Observed, 0).UTC()
		}
		issues = append(issues, issue)
	}
	if c.PartialSources == 0 {
		return issues, nil
	}
	var kinds []string
	if c.Origin == s.id {
		var raw string
		err := tx.QueryRowContext(ctx, "SELECT v FROM settings WHERE k=?", quotaScanFailuresKey).Scan(&raw)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return nil, err
		}
		if err == nil && json.Unmarshal([]byte(raw), &kinds) != nil {
			kinds = nil
		}
	}
	if len(kinds) != c.PartialSources {
		kinds = []string{""}
	}
	for _, kind := range slices.Compact(kinds) {
		provider := windowusage.ProviderForAgent(kind)
		if provider == "" {
			provider = kind
		}
		issues = append(issues, windowusage.UsageIssue{Kind: windowusage.IssueScanFailed, Device: c.Origin, Provider: provider})
	}
	return issues, nil
}

func (c *sourceCoverage) unlocatedMissingTokens(d *usageDay) bool {
	unknown := d.Counts.UnknownTokens
	if p := c.UsageProjection; p != nil && c.applied > p.Through && d.proven && d.bounded && !d.ambiguous && d.fine != d.baseline {
		// The original aggregate counted missing tokens at publication.
		// Corrections replace its timed portion. Bound unresolved events
		// by the effective remainder and the current timed evidence.
		untimed := min(unknown, d.remainder.Events)
		possibleTimed := d.fine.Events - d.timedWithTokens
		unknown = untimed + min(unknown-untimed, possibleTimed)
	}
	return unknown > d.timedNoTokens
}

// When the cursor has crossed the signed projection, replace its original
// fine portion, even if no rows survive. Before that point only use a
// compatible subset of the daily total. A legacy snapshot proves no order.
func (c *sourceCoverage) resolve(d *usageDay) {
	d.remainder = d.Counts
	d.calendarOnly = d.uncertain || d.ambiguous
	if d.ambiguous {
		d.partial = true
		return
	}
	if p := c.UsageProjection; p != nil && !d.proven {
		d.partial, d.calendarOnly = true, true
		d.ambiguous = d.fine != (Counts{}) || c.applied > p.Through
		return
	}
	if d.proven && !c.behind {
		d.remainder, _ = d.Counts.withoutFine(d.baseline)
		d.partial = d.fine != d.baseline
		d.calendarOnly = d.uncertain && !d.partial
		if d.remainder.fineFields() != (Counts{}) && (d.fine.Events > d.baseline.Events || d.baseline == (Counts{}) && d.partial) {
			// A newly timed event can be a backfill of a daily-only one.
			// Only keep a residual if the combined counts still admit it.
			if rest, ok := d.Counts.withoutFine(d.fine); ok {
				d.remainder = rest
			} else {
				d.remainder = Counts{}
			}
		}
		if d.partial && d.baseline != (Counts{}) {
			// These fields have no fine representation or deletion identity.
			d.remainder.UnknownTokens, d.remainder.Credits = 0, 0
		}
		return
	}
	if d.fine == (Counts{}) {
		d.partial = c.UsageProjection != nil || c.applied > 0
		return
	}
	if d.proven {
		if _, ok := d.baseline.withoutFine(d.fine); !ok {
			d.staleFine, d.partial, d.calendarOnly = true, true, true
			return
		}
	}
	rest, ok := d.Counts.withoutFine(d.fine)
	if ok {
		d.remainder, d.partial = rest, rest != (Counts{})
		return
	}
	// An unreconciled total cannot supplement timed rows. Without a known
	// accounting date those rows cannot replace the calendar total either.
	d.remainder, d.partial = Counts{}, true
}

func (c *sourceCoverage) superseded(f fineObservation) bool {
	if f.day == nil {
		return c.behind && !c.UsageProjection.Unmapped
	}
	return f.day.staleFine
}

func (source usageSource) coverage(ctx context.Context, tx *sql.Tx, span *usageInterval) (*sourceCoverage, error) {
	c := coverageFor(source)
	query := `SELECT start,agent,model,account_hash,source,input,output,hit,written,cost,unknown_cost,events
		FROM fine_usage WHERE device=? AND daily=0`
	args := []any{source.Origin}
	if span != nil {
		query += " AND start>? AND start<?"
		args = append(args, span.start.Add(-5*time.Minute).Unix(), span.end.Unix())
	}
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		row := historyFine{Device: source.Origin}
		if err = rows.Scan(&row.Start, &row.Agent, &row.Model, &row.AccountHash, &row.Source,
			&row.Input, &row.Output, &row.CacheRead, &row.CacheWrite, &row.CostMicros, &row.UnknownCost, &row.Events); err != nil {
			return nil, err
		}
		if span != nil && span.desktop != nil && row.Source == "desktop" && !span.wholeDesktopDay(c.DayBounds, row.Start) {
			continue
		}
		if span != nil && (row.Start < span.start.Unix() || row.Start+300 > span.end.Unix()) {
			c.partial = true
			continue
		}
		f, err := c.record(row)
		if err != nil {
			return nil, err
		}
		c.rows = append(c.rows, f)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	for _, d := range c.days {
		if span != nil && (!d.end.After(span.start) || !d.start.Before(span.end) || span.direct(d)) {
			continue
		}
		c.resolve(d)
		c.partial = c.partial || d.partial
	}
	return c, nil
}

func (d *usageDay) calendarRemainder() Counts {
	if d.calendarOnly {
		return d.Counts
	}
	return d.remainder
}

// A whole calendar bucket can still be split by account without assigning
// its observations a date. Either all of its candidates fit the query and
// reconcile to that bucket, or the calendar total must stand on its own.
func (c *sourceCoverage) accountSplits(from, to string) map[*usageDay]bool {
	split := make(map[*usageDay]bool)
	validCosts := func(v Counts) bool {
		return v.UnknownCost <= v.Events && (v.UnknownCost < v.Events || v.CostMicros == 0)
	}
	for _, d := range c.days {
		if !d.calendarOnly || !d.uncertain || d.ambiguous || d.staleFine || d.duplicate || d.fine.Events == 0 {
			continue
		}
		rest, ok := d.Counts.withoutFine(d.fine)
		if ok && rest == d.remainder && rest.UnknownTokens <= rest.Events && validCosts(rest) {
			split[d] = true
		}
	}
	if len(split) > 0 {
		for _, f := range c.rows {
			if split[f.day] && (!datesWithin(f.first, f.last, from, to) || f.Events == 0 || !validCosts(f.counts())) {
				delete(split, f.day)
			}
		}
	}
	return split
}

func (s *Store) calendarUsage(tx *sql.Tx, host, from, to string) ([]Snapshot, error) {
	ctx := context.Background()
	sources, err := s.usageSources(ctx, tx, host)
	if err != nil {
		return nil, err
	}
	snapshots := make([]Snapshot, 0, len(sources))
	for _, source := range sources {
		// PartialSources counts scan failures at the origin. Missing time
		// detail affects interval queries, not the origin's scan result.
		// Most menu reads are at the exact signed position. There cannot be
		// newer usage then, and the origin attests that no rows sit outside
		// the daily buckets. Avoid replaying the full ledger on every sync.
		if p := source.UsageProjection; p != nil && !p.Unmapped && source.applied <= p.Through {
			snapshots = append(snapshots, source.Snapshot)
			continue
		}
		c, err := source.coverage(ctx, tx, nil)
		if err != nil {
			return nil, err
		}
		snap := source.Snapshot
		snap.Buckets = make([]Bucket, 0, len(c.days))
		for _, d := range c.days {
			b := d.Bucket
			b.Counts = d.calendarRemainder()
			if !d.calendarOnly && !d.uncertain {
				var ok bool
				if b.Counts, ok = b.Counts.checkedSum(d.fine); !ok {
					return nil, errors.New("daily totals exceed supported range")
				}
			}
			if b.Counts != (Counts{}) {
				snap.Buckets = append(snap.Buckets, b)
			}
		}
		for _, f := range c.rows {
			unassigned := f.day == nil || f.day.uncertain && !f.day.calendarOnly
			if unassigned && !c.superseded(f) && datesWithin(f.first, f.last, from, to) {
				snap.Buckets = append(snap.Buckets, Bucket{Day: f.date(), Agent: f.Agent, Model: f.Model, Counts: f.counts()})
			}
		}
		snapshots = append(snapshots, snap)
	}
	return snapshots, nil
}
