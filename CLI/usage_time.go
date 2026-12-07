package main

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"time"
)

var errUnknownUsageHost = errors.New("unknown usage host")

func (s *Store) reportBetween(ctx context.Context, host string, start, end time.Time) (Report, error) {
	snapshots, err := s.snapshots()
	if err != nil {
		return Report{}, err
	}
	if host == "local" {
		host = s.id
	}
	selected := make([]Snapshot, 0, len(snapshots))
	partial := false
	for _, snapshot := range snapshots {
		if host != "" && host != snapshot.Origin {
			continue
		}
		var buckets []Bucket
		var missing bool
		if snapshot.Origin == s.id {
			buckets, missing, err = s.localUsageBetween(ctx, snapshot.Buckets, start, end)
		} else {
			buckets, missing, err = s.peerUsageBetween(ctx, snapshot, start, end)
		}
		if err != nil {
			return Report{}, err
		}
		partial = partial || missing || snapshot.PartialSources > 0
		snapshot.Buckets = buckets
		snapshot.Quotas = nil
		selected = append(selected, snapshot)
	}
	if len(selected) == 0 && host != "" {
		return Report{}, errUnknownUsageHost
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

func (s *Store) localUsageBetween(ctx context.Context, daily []Bucket, start, end time.Time) ([]Bucket, bool, error) {
	firstDay := usageMidnight(start, time.Local)
	lastDay := usageMidnight(end.Add(-time.Nanosecond), time.Local)
	fullFrom, fullUntil := firstDay, usageMidnight(end, time.Local)
	if start.After(firstDay) {
		fullFrom = firstDay.AddDate(0, 0, 1)
	}
	fromDay, untilDay := fullFrom.Format(time.DateOnly), fullUntil.Format(time.DateOnly)
	var out []Bucket
	for _, row := range daily {
		if row.Day >= fromDay && row.Day < untilDay {
			out = append(out, row)
		}
	}

	var edges []time.Time
	if start.After(firstDay) || end.Before(firstDay.AddDate(0, 0, 1)) {
		edges = append(edges, firstDay)
	}
	if !lastDay.Equal(firstDay) && end.Before(lastDay.AddDate(0, 0, 1)) {
		edges = append(edges, lastDay)
	}
	if len(edges) == 0 {
		return out, false, nil
	}
	path := filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")
	var desktop *sql.DB
	if _, err := os.Stat(path); err == nil {
		desktop, err = readDB(path)
		if err != nil {
			return nil, false, err
		}
		defer desktop.Close()
	} else if !os.IsNotExist(err) {
		return nil, false, err
	}
	partial := false
	for _, date := range edges {
		next := date.AddDate(0, 0, 1)
		lo, hi := start, end
		if lo.Before(date) {
			lo = date
		}
		if hi.After(next) {
			hi = next
		}
		if desktop != nil {
			rows, err := desktopUsageBetween(ctx, desktop, lo, hi)
			if err != nil {
				return nil, false, err
			}
			out = append(out, rows...)
		}
		coarse, err := s.fiveMinuteUsageBetween(ctx, s.id, lo, hi, desktop != nil)
		if err != nil {
			return nil, false, err
		}
		out = append(out, coarse...)
		partial = partial || len(coarse) != 0
		day := date.Format(time.DateOnly)
		for _, row := range daily {
			if row.Day == day && (row.hasUsage() || row.Events > 0) && (desktop == nil || row.Agent == "openclaw" || row.Agent == "hermes") {
				partial = true
				break
			}
		}
	}
	return out, partial, nil
}

func desktopUsageBetween(ctx context.Context, db *sql.DB, start, end time.Time) ([]Bucket, error) {
	rows, err := db.QueryContext(ctx, `SELECT '', s.provider_id, coalesce(e.model_canonical,''),
		SUM(e.tokens_input), SUM(e.tokens_output), SUM(e.tokens_cache_read),
		SUM(e.tokens_cache_write_5m + e.tokens_cache_write_1h), SUM(coalesce(e.cost_usd_micros,0)),
		SUM(e.cost_source = 'unknown' AND (e.tokens_reported != 0 OR e.credits_picos IS NULL)),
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

func (s *Store) fiveMinuteUsageBetween(ctx context.Context, id string, start, end time.Time, skipDesktop bool) ([]Bucket, error) {
	const width = 5 * time.Minute
	// Reuse only complete UTC buckets. A bucket spanning a selected boundary cannot be split.
	last := end.Add(-width)
	if last.Before(start) {
		return nil, nil
	}
	rows, err := s.db.QueryContext(ctx, `SELECT '', agent, model, SUM(input), SUM(output), SUM(hit), SUM(written),
		SUM(cost), SUM(unknown_cost), 0, SUM(events), 0 FROM fine_usage
		WHERE device=? AND daily=0 AND start>=? AND start<=? AND (?=0 OR source!='desktop')
		GROUP BY agent,model`, id, start.Unix(), last.Unix(), boolArg(skipDesktop))
	if err != nil {
		return nil, err
	}
	return scanBucketRows(rows)
}

func (s *Store) peerUsageBetween(ctx context.Context, snapshot Snapshot, start, end time.Time) ([]Bucket, bool, error) {
	fine, err := s.fiveMinuteUsageBetween(ctx, snapshot.Origin, start, end, false)
	if err != nil || len(fine) > 0 {
		return fine, len(fine) > 0, err
	}
	// Older snapshots do not carry the peer's accounting time zone. A daily total is safe
	// to use only if the whole day falls inside the interval in every possible local zone.
	possibleFrom := start.UTC().Add(-12 * time.Hour).Format(time.DateOnly)
	possibleTo := end.UTC().Add(14*time.Hour - time.Nanosecond).Format(time.DateOnly)
	firstFull := start.UTC().Add(14 * time.Hour)
	if midnight := usageMidnight(firstFull, time.UTC); !firstFull.Equal(midnight) {
		firstFull = midnight.AddDate(0, 0, 1)
	}
	from, until := firstFull.Format(time.DateOnly), end.UTC().Add(-12*time.Hour).Format(time.DateOnly)
	partial := false
	for _, row := range snapshot.Buckets {
		if row.Day >= from && row.Day < until {
			fine = append(fine, row)
		} else if row.Day >= possibleFrom && row.Day <= possibleTo && (row.hasUsage() || row.Events > 0) {
			partial = true
		}
	}
	return fine, partial, nil
}
