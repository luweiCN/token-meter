package main

import (
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

func TestViewerAntigravityUsesTwoMatchingRollingWindowsForLegacyReplicas(t *testing.T) {
	now := time.Now().UTC().Truncate(time.Second)
	reset := now.Add(2 * time.Hour)
	oldReset := reset.AddDate(0, 0, -7)
	makeRow := func(id string, at time.Time, remaining float64) viewerQuota {
		return viewerQuota{Quota: Quota{Provider: "antigravity", Account: id, Observed: at.Format(time.RFC3339)},
			Windows: []viewerQuotaWindow{{ObservedAt: at.Format(time.RFC3339), Window: Window{
				ID: "gemini-weekly", Remaining: &remaining, ResetAt: reset.Format(time.RFC3339),
			}}}}
	}
	older, newer := makeRow("old-device", now.Add(-time.Hour), 64), makeRow("current-device", now, 46)
	readings := []windowusage.Reading{
		{Provider: "antigravity", Device: older.Account, WindowID: "gemini-weekly", HasPercent: true, At: now.Add(-time.Hour), ResetAt: reset},
		{Provider: "antigravity", Device: newer.Account, WindowID: "gemini-weekly", HasPercent: true, At: now, ResetAt: reset},
		{Provider: "antigravity", Device: older.Account, WindowID: "gemini-weekly", HasPercent: true, At: oldReset.Add(-time.Hour), ResetAt: oldReset},
		{Provider: "antigravity", Device: newer.Account, WindowID: "gemini-weekly", HasPercent: true, At: oldReset.Add(-time.Hour), ResetAt: oldReset},
	}
	if got := mergeLegacyAntigravityQuotas([]viewerQuota{older, newer}, readings[:2]); len(got) != 2 {
		t.Fatal("one coincident reset merged unverified accounts")
	}
	got := mergeLegacyAntigravityQuotas([]viewerQuota{older, newer}, readings)
	if len(got) != 1 || got[0].Account != newer.Account || len(got[0].LegacyAccounts) != 1 || got[0].LegacyAccounts[0] != older.Account {
		t.Fatalf("unexpected deduplication: %+v", got)
	}
	readings[0].AccountHash = "old-confirmed-login"
	if got := mergeLegacyAntigravityQuotas([]viewerQuota{older, newer}, readings); len(got) != 2 {
		t.Fatal("a verified account was merged using a reset fingerprint")
	}
}
