package main

import (
	"encoding/json"
	"reflect"
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
	"github.com/luweiCN/token-meter/internal/windowusage"
)

func TestViewerAntigravityHistoryAheadOfPublishedQuota(t *testing.T) {
	s, viewer := testStore(t), testStore(t)
	start := time.Now().UTC().Truncate(5 * time.Minute).Add(-time.Hour)
	published := start.Add(17 * time.Minute)
	reset := start.Add(24 * time.Hour)
	quota := Quota{Provider: "antigravity", Account: "shared", Observed: published.Format(time.RFC3339), Windows: []Window{
		{ID: "gemini-weekly", Remaining: new(65.0), ResetAt: reset.Format(time.RFC3339)},
		{ID: "3p-weekly", Remaining: new(100.0)},
	}}
	check(t, s.publish(nil, []Quota{quota}, 0))
	tx, err := s.db.Begin()
	check(t, err)
	defer tx.Rollback()
	read := func(login, window string, at time.Time, left float64, end *int64) {
		t.Helper()
		check(t, insertQuota(tx, historyQuota{Provider: "antigravity", Device: s.id, AccountHash: login,
			WindowID: window, Observed: at.Unix(), Remaining: &left, ResetAt: end, Duration: new(int64(604800))}))
	}
	read("login", "gemini-weekly", start, 70, new(reset.Unix()))
	read("login", "gemini-weekly", published, 65, new(reset.Unix()))
	read("login", "3p-weekly", published, 100, nil)
	later := published.Add(10 * time.Minute)
	read("login", "gemini-weekly", later, 60, new(reset.Unix()))
	read("login", "3p-weekly", later, 100, nil)
	read("other", "gemini-weekly", later.Add(time.Minute), 65, new(reset.Unix()))
	for i, at := range []time.Time{start.Add(5 * time.Minute), start.Add(20 * time.Minute)} {
		check(t, upsertFine(tx, historyFine{Device: s.id, AccountHash: "login", Start: at.Unix(), Source: "cli",
			Agent: antigravityAgent, Model: "gemini-2.5-pro", Input: 100, CostMicros: int64(i+1) * 2_000, Events: 1}))
	}
	// Usage one minute after publication shares the snapshot's five-minute bucket.
	late := published.Add(time.Minute).Truncate(5 * time.Minute)
	check(t, upsertFine(tx, historyFine{Device: s.id, AccountHash: "login", Start: late.Unix(), Source: "cli",
		Agent: antigravityAgent, Model: "gemini-3.1-pro-preview", Input: 123_456, CostMicros: 6_000, Events: 1}))
	check(t, tx.Commit())
	check(t, s.addPeer(viewer.id, "", "viewer"))
	server := testPeerServer(t, s)
	route := device.Route{ID: s.id, Direct: server.Listener.Addr().String()}
	client, err := device.PeerClient(viewer.key, route, 5*time.Second)
	check(t, err)
	defer client.CloseIdleConnections()
	var report Report
	check(t, device.FetchUsage(t.Context(), client, route, "", day(start), day(start), device.UsageQuotaDetails, &report))
	if !reflect.DeepEqual(report.Quotas, []Quota{quota}) || len(report.QuotaDetails) != 1 ||
		report.QuotaDetails[0].Account != "login" || len(report.QuotaDetails[0].Windows) != 2 {
		t.Fatalf("wrong published account or snapshot: %+v", report.QuotaDetails)
	}
	got, full := report.QuotaDetails[0].Windows[0], report.QuotaDetails[0].Windows[1]
	if got.ObservedAt != quota.Observed || got.Basis == nil || len(got.Basis.Current.Readings) != 2 ||
		!got.Basis.Current.Readings[1].At.Equal(published) || got.Estimate == nil || got.Estimate.CostMicros == nil ||
		*got.Estimate.CostMicros != 26_000 || got.Estimate.FullCostMicros == nil || *got.Estimate.FullCostMicros != 40_000 {
		t.Fatalf("estimate did not use the signed reading: %+v", got)
	}
	if samples := got.Basis.Current.Samples; len(samples) != 1 || samples[0].Tokens == nil || *samples[0].Tokens != 100 {
		t.Fatalf("crossing bucket changed the published samples: %+v", samples)
	}
	if got.RecordedUsage == nil || len(got.RecordedUsage.Models) != 1 || got.RecordedUsage.Models[0].Tokens != 100 ||
		!got.RecordedUsage.Through.Equal(published) {
		t.Fatalf("recorded usage includes later activity: %+v", got.RecordedUsage)
	}
	if full.Estimate != nil || full.Status != "insufficient" || full.Basis == nil || len(full.Basis.Current.Readings) != 1 {
		t.Fatalf("lost the published full allowance: %+v", full)
	}
	query, err := json.Marshal(viewerPlanRequest{Provider: "antigravity", Account: "login", Window: "gemini-weekly"})
	check(t, err)
	var plan viewerPlanResponse
	check(t, device.FetchQuotaPlan(t.Context(), client, route, query, &plan))
	if len(plan.Models) != 1 || plan.Models[0].ID != "gemini-2.5-pro" || plan.BudgetMicros == nil ||
		*plan.BudgetMicros != *got.Estimate.FullCostMicros {
		t.Fatalf("plan budget did not match the published window: %+v", plan)
	}
	desktop, err := s.windowReport(windowFilter{details: true, provider: "antigravity"})
	check(t, err)
	for _, group := range desktop.Groups {
		for _, window := range group.Windows {
			if group.Hash == "login" && window.ID == "gemini-weekly" && window.ReadingAt == later.Format(time.RFC3339) &&
				window.Basis != nil && len(window.Basis.Current.Readings) == 3 && window.RecordedUsage != nil &&
				len(window.RecordedUsage.Models) == 2 && window.RecordedUsage.Models[0].Tokens == 123_456 &&
				window.RecordedUsage.Models[1].Tokens == 200 {
				return
			}
		}
	}
	t.Fatal("the viewer cutoff changed the desktop report")
}

func TestViewerAntigravityRespectsEachOriginsSnapshotAndVerifiedLogin(t *testing.T) {
	s := testStore(t)
	start := time.Now().UTC().Truncate(5 * time.Minute).Add(-time.Hour)
	reset := start.Add(24 * time.Hour)
	read := func(device, login string, minute int, left float64) Snapshot {
		t.Helper()
		at := start.Add(time.Duration(minute) * time.Minute)
		_, err := s.db.Exec(`INSERT INTO quota_read(provider,account_hash,device,window_id,observed,remaining_percent,reset_at,duration_sec)
			VALUES ('antigravity',?,?,'gemini-weekly',?,?,?,604800)`, login, device, at.Unix(), left, reset.Unix())
		check(t, err)
		return Snapshot{Origin: device, Quotas: []Quota{{Provider: "antigravity", Account: "shared", Observed: at.Format(time.RFC3339),
			Windows: []Window{{ID: "gemini-weekly", Remaining: &left, ResetAt: reset.Format(time.RFC3339)}}}}}
	}
	read("offline", "login", 0, 70)
	a := read("a", "login", 10, 68)
	read("a", "login", 15, 67) // Ahead of a's own snapshot but earlier than b's.
	b := read("b", "login", 20, 65)
	read("offline", "login", 25, 63)
	mismatch := read("stale", "login", 28, 61)
	mismatch.Quotas[0].Windows[0].ResetAt = reset.Add(time.Hour).Format(time.RFC3339)
	c := read("c", "separate", 30, 65)
	missing := c
	missing.Origin = "no-reading"
	report, err := s.reportSnapshots([]Snapshot{a, b, c, missing, mismatch}, "", day(start), day(start))
	check(t, err)
	rows, err := s.viewerQuotaDetails(report, day(start), false)
	check(t, err)
	if len(rows) != 4 || rows[0].Account != "login" || rows[1].Account != "separate" ||
		rows[2].Account != missing.Origin || rows[3].Account != mismatch.Origin {
		t.Fatalf("device aliases changed account attribution: %+v", rows)
	}
	got := rows[0].Windows[0]
	if got.ObservedAt != b.Quotas[0].Observed || got.Basis == nil ||
		!reflect.DeepEqual(got.Basis.Current.Readings, []windowusage.WindowObservation{
			{At: start, Remaining: 70}, {At: start.Add(10 * time.Minute), Remaining: 68}, {At: start.Add(20 * time.Minute), Remaining: 65},
		}) {
		t.Fatalf("wrong published history for two devices: %+v", got.Basis)
	}
	if basis := rows[1].Windows[0].Basis; basis == nil || len(basis.Current.Readings) != 1 {
		t.Fatalf("separate login shared a cutoff or history: %+v", basis)
	}
	for _, row := range rows[2:] {
		if unmatched := row.Windows[0]; unmatched.Basis != nil || unmatched.Estimate != nil || unmatched.RecordedUsage != nil {
			t.Fatalf("no official reading matched this origin: %+v", unmatched)
		}
	}
}

func TestViewerAntigravityMatchingRollingWindowsKeepUnverifiedDevicesApart(t *testing.T) {
	now := time.Now().UTC().Truncate(time.Second)
	reset := now.Add(2 * time.Hour)
	oldReset := reset.AddDate(0, 0, -7)
	makeRow := func(id string, at time.Time, remaining float64) Quota {
		return Quota{Provider: "antigravity", Account: id, Observed: at.Format(time.RFC3339),
			Windows: []Window{{ID: "gemini-weekly", Remaining: &remaining, ResetAt: reset.Format(time.RFC3339)}}}
	}
	older, newer := makeRow("old-device", now.Add(-time.Hour), 64), makeRow("current-device", now, 46)
	readings := []windowusage.Reading{
		{Provider: "antigravity", Device: older.Account, WindowID: "gemini-weekly", HasPercent: true, Remaining: 64, At: now.Add(-time.Hour), ResetAt: reset},
		{Provider: "antigravity", Device: newer.Account, WindowID: "gemini-weekly", HasPercent: true, Remaining: 46, At: now, ResetAt: reset},
		{Provider: "antigravity", Device: older.Account, WindowID: "gemini-weekly", HasPercent: true, At: oldReset.Add(-time.Hour), ResetAt: oldReset},
		{Provider: "antigravity", Device: newer.Account, WindowID: "gemini-weekly", HasPercent: true, At: oldReset.Add(-time.Hour), ResetAt: oldReset},
	}
	for _, hash := range []string{"", "new-confirmed-login"} {
		readings[1].AccountHash = hash
		groups := []windowAccount{
			{Provider: "antigravity", Label: "未指定", Devices: []windowDevice{{ID: older.Account}}},
			{Provider: "antigravity", Hash: hash, Label: "未指定", Devices: []windowDevice{{ID: newer.Account}}},
		}
		got := assembleViewerQuotas([]Quota{older, newer}, windowReport{Groups: groups, viewerReadings: readings})
		if len(got) != 2 || got[0].Account != older.Account || len(got[0].LegacyAccounts) != 0 || got[0].AccountLabel != "" {
			t.Fatalf("matching reset times merged unverified readings: %+v", got)
		}
		if hash != "" && got[1].Account != hash {
			t.Fatalf("the verified reading lost its account: %+v", got)
		}
	}
}

func TestViewerAntigravityReadingAfterSameSecondSwitchDoesNotInheritOldAccount(t *testing.T) {
	s := testStore(t)
	at := time.Now().UTC().Add(-time.Minute).Truncate(time.Second)
	reset := at.Add(5 * time.Hour)
	check(t, account.RememberIdentity(s.home, "antigravity", "first", "first@example.invalid", at.Add(-time.Hour)))
	check(t, account.RememberIdentity(s.home, "antigravity", "second", "second@example.invalid", at.Add(500*time.Millisecond)))
	check(t, s.importIdentityFile())
	tx, err := s.db.Begin()
	check(t, err)
	defer tx.Rollback()
	left := 80.0
	check(t, insertQuota(tx, historyQuota{Provider: "antigravity", Device: s.id, AccountHash: "first",
		WindowID: "gemini-5h", Observed: at.Unix(), Remaining: &left, ResetAt: new(reset.Unix())}))
	check(t, tx.Commit())
	quota := Quota{Provider: "antigravity", Account: "shared", Observed: at.Add(500 * time.Millisecond).Format(time.RFC3339Nano),
		Windows: []Window{{ID: "gemini-5h", Remaining: &left, ResetAt: reset.Format(time.RFC3339)}}}
	check(t, s.publish(nil, []Quota{quota}, 0))
	date := day(time.Now())
	usage, err := s.report("", date, date)
	check(t, err)
	details, err := s.viewerQuotaDetails(usage, date, false)
	check(t, err)
	if len(details) != 1 || details[0].Account != s.id || len(details[0].LegacyAccounts) != 0 ||
		len(details[0].Windows) != 1 || details[0].Windows[0].Basis != nil || details[0].Windows[0].RecordedUsage != nil {
		t.Fatalf("same-second switch was credited to an old account: %+v", details)
	}
	var oldHash string
	check(t, s.db.QueryRow(`SELECT account_hash FROM quota_read WHERE provider='antigravity'`).Scan(&oldHash))
	if oldHash != "first" {
		t.Fatalf("the original reading lost its verified account: %q", oldHash)
	}
}
