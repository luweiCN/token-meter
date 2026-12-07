package windowusage

import (
	"testing"
	"time"
)

func TestRecordedWindowUsageGroupsTheSelectedAccountAndPool(t *testing.T) {
	from := time.Date(2026, 12, 5, 8, 2, 0, 0, time.UTC)
	now, reset := from.Add(3*time.Hour+21*time.Minute), from.Add(5*time.Hour)
	at := now.Add(-30 * time.Minute)
	reading := Reading{Provider: "antigravity", Device: "mac", AccountHash: "login", WindowID: "3p-5h",
		At: at, HasPercent: true, Used: 100, ResetAt: reset, Duration: 5 * time.Hour}
	first := reading
	first.At, first.Used, first.Remaining = at.Add(-time.Hour), 0, 100
	row := func(model, device, login string, start time.Time, mix TokenMix, cost, unknown int64) Usage {
		return Usage{
			Provider: "antigravity", Device: device, AccountHash: login, Model: model, Start: start,
			Input: mix.Input, Output: mix.Output, CacheRead: mix.CacheRead, CacheWrite: mix.CacheWrite,
			Tokens: mix.Total(), CostMicros: cost, UnknownCost: unknown,
		}
	}
	rows := []Usage{
		row("agy/claude-sonnet-5-5-low", "mac", "login", from.Add(3*time.Minute), TokenMix{Input: 6, CacheRead: 4}, 20, 0),
		row("claude-sonnet-5-5-tiered-medium", "other", "login", now.Truncate(5*time.Minute), TokenMix{Input: 10, CacheRead: 80, CacheWrite: 10, Output: 20}, 0, 1),
		row("gpt-5.6", "mac", "login", from.Add(8*time.Minute), TokenMix{Output: 70}, 300, 0),
		row("gemini-3.1-pro", "other", "login", from.Add(3*time.Minute), TokenMix{Input: 999}, 0, 0),
		row("claude-sonnet-5-5", "other", "separate", from.Add(3*time.Minute), TokenMix{Input: 999}, 0, 0),
		row("claude-sonnet-5-5", "mac", "login", from.Add(-2*time.Minute), TokenMix{Input: 999}, 0, 0),
		row("claude-sonnet-5-5", "mac", "login", now.Truncate(5*time.Minute).Add(5*time.Minute), TokenMix{Input: 999}, 0, 0),
	}
	daily := row("claude-sonnet-5-5", "mac", "login", now, TokenMix{Input: 999}, 0, 0)
	daily.Daily = true
	rows = append(rows, daily)
	groups := Assign(now, []Reading{first, reading}, rows, rows, nil)
	for _, group := range groups {
		if group.Hash != "login" {
			continue
		}
		if len(group.Windows) != 1 {
			t.Fatalf("unexpected current windows: %+v", group.Windows)
		}
		got := group.Windows[0].RecordedUsage
		if got == nil || !got.From.Equal(from) || !got.Through.Equal(now) || got.Partial || len(got.Models) != 2 {
			t.Fatalf("unexpected window usage: %+v", got)
		}
		sonnet, gpt := got.Models[0], got.Models[1]
		if sonnet.Model != "claude-sonnet-5-5" || sonnet.Tokens != 130 || sonnet.CostMicros != 20 ||
			sonnet.UnknownCost != 1 || sonnet.CacheHitRate == nil || *sonnet.CacheHitRate != 84.0/110 {
			t.Fatalf("unexpected Sonnet totals: %+v", sonnet)
		}
		if gpt.Model != "gpt-5.6" || gpt.Tokens != 70 || gpt.CostMicros != 300 || gpt.CacheHitRate != nil {
			t.Fatalf("unexpected GPT totals: %+v", gpt)
		}
		return
	}
	t.Fatal("matched account missing")
}

func TestRecordedWindowUsageSkipsBucketsAtIndicativeBoundaries(t *testing.T) {
	from := time.Date(2026, 12, 5, 8, 42, 0, 0, time.UTC)
	through := from.Add(20 * time.Minute)
	first, latest := Reading{At: from}, Reading{At: through}
	rows := []Usage{
		{Model: "gpt-5", Start: from.Truncate(5 * time.Minute), Tokens: 100},
		{Model: "gpt-5", Start: from.Truncate(5 * time.Minute).Add(5 * time.Minute), Tokens: 1},
		{Model: "gpt-5", Start: through.Truncate(5 * time.Minute), Tokens: 100},
	}
	got := recordedWindowUsage(through.Add(time.Minute), first, latest, time.Time{}, rows)
	if got == nil || !got.Partial || !got.From.Equal(from) || !got.Through.Equal(through) ||
		len(got.Models) != 1 || got.Models[0].Tokens != 1 {
		t.Fatalf("overlapping buckets must stay outside an uncertain window: %+v", got)
	}
}

func TestPlannerModelCacheMedianUsesAllMeasuredInputDays(t *testing.T) {
	now := time.Date(2026, 12, 2, 12, 0, 0, 0, time.Local)
	rows := []Usage{
		{Model: "anthropic/claude-sonnet-5-5-medium", Start: now.AddDate(0, 0, -1), Input: 10, CacheRead: 90},
		{Model: "claude-sonnet-5-5-high", Start: now.AddDate(0, 0, -1), CacheWrite: 100},
		{Model: "claude-sonnet-5-5", Start: now.AddDate(0, 0, -2), Output: 200},
		{Model: "claude-sonnet-5-5", Start: now.AddDate(0, 0, -35), Input: 1_500},
		{Model: "claude-sonnet-5-5", Start: now.AddDate(0, 0, -40), Input: 1, CacheRead: 9},
		{Model: "claude-sonnet-5-5", Start: now.AddDate(0, 0, 1), Input: 10_000},
		{Model: "only-output", Start: now, Output: 100},
	}
	models := PlannerModelUsage(now, "antigravity", rows)
	if len(models) != 2 || models[0].Model != "claude-sonnet-5-5" {
		t.Fatalf("unexpected models: %+v", models)
	}
	model := models[0]
	if model.RecentMix != (TokenMix{Input: 10, Output: 200, CacheRead: 90, CacheWrite: 100}) ||
		model.HistoricalMix.Total() != 1_910 {
		t.Fatalf("history and pricing windows were mixed: %+v", model)
	}
	if model.PromptCache == nil || *model.PromptCache != (PromptCacheHistory{MedianHitRate: 0.45, Days: 3}) {
		t.Fatalf("daily median should include zero hits and exclude output-only days: %+v", model.PromptCache)
	}
	if models[1].PromptCache != nil {
		t.Fatalf("missing prompt telemetry must remain unknown: %+v", models[1])
	}
}
