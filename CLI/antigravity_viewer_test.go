package main

import (
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/windowusage"
)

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
	if len(details) != 1 || details[0].Account != s.id || len(details[0].LegacyAccounts) != 0 {
		t.Fatalf("same-second switch was credited to an old account: %+v", details)
	}
	var oldHash string
	check(t, s.db.QueryRow(`SELECT account_hash FROM quota_read WHERE provider='antigravity'`).Scan(&oldHash))
	if oldHash != "first" {
		t.Fatalf("the original reading lost its verified account: %q", oldHash)
	}
}
