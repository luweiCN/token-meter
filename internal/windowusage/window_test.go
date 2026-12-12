package windowusage

import (
	"testing"
	"time"
)

func TestBasisKeepsBothWindowsEvenWithoutAnEstimate(t *testing.T) {
	start := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	const duration = 5 * time.Hour
	for _, test := range []struct {
		name   string
		cycles []int
	}{
		{"both recent cycles", []int{20, 12, 12}},
		{"short windows", []int{10, 6, 6}},
		{"empty recent windows", []int{6, 0, 0, 0}},
		{"first observed window", []int{4}},
	} {
		t.Run(test.name, func(t *testing.T) {
			var readings []Reading
			var usage []Usage
			for cycle, count := range test.cycles {
				from := start.Add(time.Duration(cycle) * duration)
				for i := 0; i <= count; i++ {
					at := from.Add(time.Duration(i) * 10 * time.Minute)
					readings = append(readings, percentReading("codex", "a", "h", "5h", "5 小时",
						at, 5*float64(i), 100-5*float64(i), from.Add(duration), duration))
					if i < count {
						usage = append(usage, Usage{
							Provider: "codex", Device: "a", AccountHash: "h", Start: at.Add(5 * time.Minute),
							Tokens: 100_000, CostMicros: 1000,
						})
					}
				}
			}
			window := openWindow(t, Project(start.Add(time.Duration(len(test.cycles))*duration-time.Minute),
				readings, usage, usage), "codex", "5h")
			basis := window.Basis
			count := test.cycles[len(test.cycles)-1]
			if basis == nil || len(basis.Current.Samples) != count || len(basis.Current.Readings) != count+1 {
				t.Fatalf("missing current readings or samples: %+v", basis)
			}
			if (window.Valuation == nil) != (count == 0) {
				t.Fatalf("current estimate did not match current measurement availability: %+v", window.Valuation)
			}
			if len(test.cycles) > 1 {
				previous := test.cycles[len(test.cycles)-2]
				if basis.Previous == nil || len(basis.Previous.Samples) != previous || len(basis.Previous.Readings) != previous+1 {
					t.Fatalf("only the immediately preceding window belongs in the comparison: %+v", basis.Previous)
				}
			} else if basis.Previous != nil {
				t.Fatalf("unobserved previous window: %+v", basis.Previous)
			}
		})
	}
}

func TestResetExtrapolatesObservedDropNotTime(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	resetOld := now.Add(-30 * time.Minute)
	resetNew := now.Add(4 * time.Hour)
	first := now.Add(-2 * time.Hour)
	mid := now.Add(-time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "5h", "5 小时", first, 0, 100, resetOld, 5*time.Hour),
		percentReading("codex", "a", "h1", "5h", "5 小时", mid, 50, 50, resetOld, 5*time.Hour),
		percentReading("codex", "a", "h1", "5h", "5 小时", now.Add(-20*time.Minute), 0, 100, resetNew, 5*time.Hour),
	}
	usage := []Usage{{
		Provider: "codex", Device: "a", AccountHash: "h1", Agent: "codex", Model: "gpt",
		Start: bucketTime(first), Tokens: 2_000_000, CostMicros: 800_000,
	}}
	accounts := Project(now, readings, usage, usage)
	closed := closedWindow(t, accounts, "codex", "5h")
	if closed.TimeProgress == nil || *closed.TimeProgress != 100 {
		t.Fatalf("closed time progress = %v, want 100", closed.TimeProgress)
	}
	if closed.FullTokens == nil || *closed.FullTokens != 4_000_000 {
		t.Fatalf("full tokens = %v, want 4000000 from a 50 point drop, not the 100%% time progress", closed.FullTokens)
	}
	if closed.FullCostMicros == nil || *closed.FullCostMicros != 1_600_000 {
		t.Fatalf("full cost = %v", closed.FullCostMicros)
	}
	if closed.RemainTokens != nil {
		t.Fatalf("closed window should not invent a remaining estimate: %d", *closed.RemainTokens)
	}
	open := openWindow(t, Current(now, readings, usage, usage), "codex", "5h")
	if open.FullTokens != nil {
		t.Fatalf("the new window has not moved: %#v", open)
	}
}

func TestResetClockJitterStaysOneWindow(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(3 * time.Hour)
	first := now.Add(-2 * time.Hour)
	readings := []Reading{
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", first, 10, 90, reset, 5*time.Hour),
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", first.Add(10*time.Minute), 15, 85, reset.Add(6*time.Minute), 5*time.Hour),
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", first.Add(20*time.Minute), 20, 80, reset.Add(time.Second), 5*time.Hour),
	}
	accounts := Project(now, readings, nil, nil)
	if len(accounts) != 1 || len(accounts[0].Windows) != 1 || accounts[0].Windows[0].Closed {
		t.Fatalf("jitter split the window: %+v", accounts)
	}
	jumped := append(readings, percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", first.Add(30*time.Minute), 0, 100, reset.Add(5*time.Hour), 5*time.Hour))
	accounts = Project(now, jumped, nil, nil)
	if len(accounts) != 1 || len(accounts[0].Windows) != 2 || !accounts[0].Windows[0].Closed || accounts[0].Windows[1].Closed {
		t.Fatalf("a full period reset should open one new window: %+v", accounts[0].Windows)
	}
}

func TestDevicesObservingTheSameResetJoinOneWindow(t *testing.T) {
	start := time.Date(2026, 11, 30, 3, 0, 0, 0, time.UTC)
	duration := 5 * time.Hour
	read := func(device string, at time.Duration, used float64, reset time.Time) Reading {
		return percentReading("antigravity", device, "h1", "gemini-5h", "5 小时",
			start.Add(at), used, 100-used, reset, duration)
	}
	nextReset := start.Add(duration)
	readings := []Reading{
		read("a", -10*time.Minute, 75, start),
		read("b", -8*time.Minute, 76, start),
		read("a", time.Minute, 0, nextReset),
		read("b", 3*time.Minute, 0, nextReset),
		read("a", 11*time.Minute, 5, nextReset),
		read("b", 13*time.Minute, 6, nextReset),
	}
	windows := Project(start.Add(15*time.Minute), readings, nil, nil)[0].Windows
	if len(windows) != 2 || !windows[0].Closed || windows[1].Closed ||
		windows[1].OfficialUsed == nil || *windows[1].OfficialUsed != 6 {
		t.Fatalf("staggered readings created separate windows: %+v", windows)
	}
}

func TestAntigravityLimitedWindowUsesCompleteBucketsAndCurrentClock(t *testing.T) {
	boundary := time.Date(2026, 12, 12, 9, 0, 0, 0, time.UTC)
	now, reset := boundary.Add(9*time.Minute), boundary.Add(15*time.Minute)
	read := func(at time.Time, used float64) Reading {
		return percentReading("antigravity", "a", "login", "gemini-5h", "5h", at, used, 100-used, reset, 5*time.Hour)
	}
	first := read(boundary.Add(-10*time.Minute), 30)
	rows := []Usage{
		{Provider: "antigravity", Device: "a", AccountHash: "login", Model: "gemini-2.5-pro", Start: boundary.Add(-5 * time.Minute), Tokens: 100, Input: 100, CostMicros: 2_000},
		{Provider: "antigravity", Device: "a", AccountHash: "login", Model: "gemini-2.5-pro", Start: boundary, Tokens: 900, CacheRead: 900, CostMicros: 6_000},
	}
	for _, at := range []time.Time{boundary, boundary.Add(2 * time.Minute)} {
		latest := read(at, 33)
		latest.LimitUsageToReading = true
		window := func(clock time.Time) Estimate {
			t.Helper()
			return openWindow(t, Assign(clock, []Reading{first, latest}, rows, rows, nil), "antigravity", "gemini-5h")
		}
		got := window(now)
		if got.RecordedUsage == nil || !got.RecordedUsage.Through.Equal(at) || len(got.RecordedUsage.Models) != 1 ||
			got.RecordedUsage.Models[0].Tokens != 100 {
			t.Errorf("%v: wrong recorded usage: %+v", at, got.RecordedUsage)
		}
		if got.Tokens != 100 || got.CostMicros != 2_000 || got.Valuation == nil || got.Valuation.Step != 3 ||
			got.Valuation.StepTokens == nil || *got.Valuation.StepTokens != 100 {
			t.Errorf("%v: crossing bucket counted in valuation: %d tokens, %d micros", at, got.Tokens, got.CostMicros)
		}
		if len(got.Models) != 1 || got.Models[0].RecentMix.Total() != 100 || got.Models[0].HistoricalMix.Total() != 100 {
			t.Errorf("%v: crossing bucket reached planner: %+v", at, got.Models)
		}
		if got.TimeProgress == nil || *got.TimeProgress != 98 {
			t.Errorf("%v: window progress should use 09:09", at)
		}
		if expired := window(reset); expired.Valuation != nil || expired.TimeProgress == nil || *expired.TimeProgress != 100 {
			t.Errorf("%v: expired window should have full time progress and no valuation", at)
		}
		latest.LimitUsageToReading = false
		live := window(now)
		if live.Tokens != 1_000 || live.Valuation == nil || live.Valuation.StepTokens == nil || *live.Valuation.StepTokens != 1_000 ||
			live.RecordedUsage == nil || !live.RecordedUsage.Through.Equal(now) ||
			len(live.RecordedUsage.Models) != 1 || live.RecordedUsage.Models[0].Tokens != 1_000 ||
			len(live.Models) != 1 || live.Models[0].HistoricalMix.Total() != 1_000 {
			t.Fatal("live window lost its current bucket")
		}
	}
}

func TestAntigravityWeeklyCorrectionKeepsTheObservedCostAndSpan(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	duration := 7 * 24 * time.Hour
	reset := start.Add(duration)
	readings := []Reading{
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start, 50, 50, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(10*time.Minute), 54, 46, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(20*time.Minute), 53, 47, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(30*time.Minute), 55, 45, reset, duration),
	}
	usage := []Usage{
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(5 * time.Minute), CostMicros: 3_000_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(25 * time.Minute), CostMicros: 1_000_000},
	}
	windows := Project(start.Add(time.Hour), readings, usage, usage)[0].Windows
	if len(windows) != 1 || windows[0].WorthSlices != 1 || windows[0].WorthMedianMicros == nil || *windows[0].WorthMedianMicros != 80_000_000 {
		t.Fatalf("same reset time lost the 5-point run: %+v", windows)
	}
}

func TestAntigravityResetNeedsAnIsolatedReturnBeforeRejoiningTheWindow(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	const week = 7 * 24 * time.Hour
	reset := start.Add(24 * time.Hour)
	read := func(minute int, used float64, end time.Time) Reading {
		return percentReading("antigravity", "a", "login", "gemini-weekly", "7d",
			start.Add(time.Duration(minute)*time.Minute), used, 100-used, end, week)
	}
	first := read(0, 60, reset)
	peer := first
	peer.Device = "b"
	lastWeek := read(-7*24*60, 80, reset.Add(-week))
	jump := read(6, 0, start.Add(week))
	shortJump := read(6, 0, reset.Add(time.Minute))
	back := read(12, 65, reset)
	other := read(8, 63, reset.Add(time.Second))
	other.Device = "b"
	changed := back
	changed.Duration = 5 * time.Hour
	confirmed := read(8, 1, jump.ResetAt)
	confirmed.Device = "b"
	nearNew := confirmed
	nearNew.ResetAt = shortJump.ResetAt.Add(-time.Second)
	unknown := jump
	unknown.AccountHash = ""
	switched := back
	switched.AccountHash = "other"
	for _, tc := range []struct {
		name string
		rows []Reading
		want int
	}{
		{"isolated", []Reading{first, jump, back}, 1},
		{"first sync", []Reading{peer, jump, back}, 1},
		{"last seen last week", []Reading{lastWeek, peer, jump, back}, 2},
		{"no prior reading", []Reading{jump, back}, 2},
		{"switched account", []Reading{peer, jump, switched}, 3},
		{"new device after expansion", []Reading{peer, jump, read(12, 10, reset)}, 3},
		{"other device one second late", []Reading{first, jump, other, back}, 1},
		{"return 59 seconds early", []Reading{first, jump, read(12, 65, reset.Add(-59*time.Second))}, 1},
		{"return one minute early", []Reading{first, jump, read(12, 65, reset.Add(-time.Minute))}, 3},
		{"return one minute late", []Reading{first, jump, read(12, 65, reset.Add(time.Minute))}, 3},
		{"closer to original reset", []Reading{first, shortJump, read(12, 65, reset.Add(29*time.Second))}, 1},
		{"equidistant resets", []Reading{first, shortJump, read(12, 65, reset.Add(30*time.Second))}, 2},
		{"closer to new reset", []Reading{first, shortJump, read(12, 65, reset.Add(31*time.Second))}, 2},
		{"other device near new reset", []Reading{first, shortJump, nearNew, back}, 2},
		{"missing reset", []Reading{first, jump, read(12, 65, time.Time{})}, 2},
		{"different period", []Reading{first, jump, changed}, 3},
		{"original expiry", []Reading{first, jump, read(1440, 65, reset.Add(time.Second))}, 3},
		{"pending", []Reading{first, jump}, 2},
		{"sustained", []Reading{first, jump, read(12, 5, jump.ResetAt)}, 2},
		{"confirmed then reverted", []Reading{first, jump, read(8, 1, jump.ResetAt), back}, 3},
		{"confirmed on another device", []Reading{first, jump, confirmed, back}, 3},
		{"expired", []Reading{first, jump, read(1441, 65, reset)}, 3},
		{"new capacity", []Reading{first, jump, read(12, 10, reset)}, 3},
		{"unverified", []Reading{first, unknown, back}, 3},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := len(splitSegments(tc.rows)); got != tc.want {
				t.Fatalf("got %d windows, want %d", got, tc.want)
			}
		})
	}
}

func TestAntigravityLargeDropStartsNewWindowEvenWithSameReset(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	duration := 7 * 24 * time.Hour
	reset := start.Add(duration)
	readings := []Reading{
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start, 70, 30, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(10*time.Minute), 75, 25, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(20*time.Minute), 80, 20, reset, duration),
		// Mid-window Pro -> Ultra upgrade expands denominator so used drops 80% -> 5% with same reset_time.
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(30*time.Minute), 5, 95, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(40*time.Minute), 10, 90, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-weekly", "每周", start.Add(50*time.Minute), 15, 85, reset, duration),
	}
	usage := []Usage{
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(5 * time.Minute), CostMicros: 1_000_000, Tokens: 1_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(15 * time.Minute), CostMicros: 1_000_000, Tokens: 1_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(35 * time.Minute), CostMicros: 10_000_000, Tokens: 10_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(45 * time.Minute), CostMicros: 10_000_000, Tokens: 10_000},
	}
	windows := Project(start.Add(time.Hour), readings, usage, usage)[0].Windows
	if len(windows) != 2 || !windows[0].Closed || windows[1].Closed {
		t.Fatalf("large AGY capacity drop should open a new window: %+v", windows)
	}
	if windows[1].Valuation == nil || *windows[1].Valuation.FullCostMicros != 200_000_000 || len(windows[1].Valuation.Samples) != 2 {
		t.Fatalf("post-upgrade Ultra window should price from its own observations: %+v", windows[1].Valuation)
	}
}

func TestAntigravityEarlyResetMidWindowUpgradeSplitsAcrossDevices(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	duration := 5 * time.Hour
	proReset := start.Add(duration)
	// Upgrade happens 1h18m into the 5h Pro window (< half period), resetting used 5.4% -> 0%
	// and moving reset_at forward by 78 minutes across two devices.
	ultraReset := proReset.Add(78 * time.Minute)
	readings := []Reading{
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", start, 0, 100, proReset, duration),
		percentReading("antigravity", "b", "h1", "gemini-5h", "5 小时", start.Add(2*time.Minute), 0, 100, proReset, duration),
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", start.Add(60*time.Minute), 3.0, 97.0, proReset, duration),
		percentReading("antigravity", "b", "h1", "gemini-5h", "5 小时", start.Add(72*time.Minute), 5.38, 94.62, proReset, duration),
		// Ultra kicks in: used resets to 0% and reset_at advances 78 minutes.
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", start.Add(75*time.Minute), 0, 100, ultraReset, duration),
		percentReading("antigravity", "b", "h1", "gemini-5h", "5 小时", start.Add(78*time.Minute), 0.15, 99.85, ultraReset, duration),
		percentReading("antigravity", "b", "h1", "gemini-5h", "5 小时", start.Add(145*time.Minute), 5.26, 94.74, ultraReset, duration),
		percentReading("antigravity", "b", "h1", "gemini-5h", "5 小时", start.Add(220*time.Minute), 10.62, 89.38, ultraReset, duration),
	}
	usage := []Usage{
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(55 * time.Minute), CostMicros: 1_400_000, Tokens: 4_800_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(100 * time.Minute), CostMicros: 12_000_000, Tokens: 34_000_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(180 * time.Minute), CostMicros: 12_500_000, Tokens: 36_000_000},
	}
	windows := Project(start.Add(225*time.Minute), readings, usage, usage)[0].Windows
	if len(windows) != 2 || !windows[0].Closed || windows[1].Closed {
		t.Fatalf("early reset on mid-window upgrade should open a new window: %+v", windows)
	}
	val := windows[1].Valuation
	if val == nil || len(val.Samples) != 2 || *val.FullCostMicros < 200_000_000 {
		t.Fatalf("Ultra 5h window should drop prior Pro cycle after two slices, got %+v", val)
	}
	for _, sample := range val.Samples {
		if sample.Historical {
			t.Fatalf("Pro historical sample leaked into Ultra window: %+v", val.Samples)
		}
	}
}

func TestLaggingDeviceWithClockJitterJoinsActiveWindow(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	duration := 5 * time.Hour
	reset1 := start.Add(duration)
	reset2 := reset1.Add(duration)
	readings := []Reading{
		percentReading("codex", "a", "h1", "codex-primary", "5 小时", start, 80, 20, reset1, duration),
		percentReading("codex", "b", "h1", "codex-primary", "5 小时", start.Add(time.Minute), 82, 18, reset1, duration),
		// Device a sees the new window first and advances to 2%.
		percentReading("codex", "a", "h1", "codex-primary", "5 小时", reset1.Add(time.Minute), 0, 100, reset2, duration),
		percentReading("codex", "a", "h1", "codex-primary", "5 小时", reset1.Add(5*time.Minute), 2, 98, reset2, duration),
		// Device b catches up to the new window with a slightly stale 0.5% reading and +1s reset jitter.
		percentReading("codex", "b", "h1", "codex-primary", "5 小时", reset1.Add(6*time.Minute), 0.5, 99.5, reset2.Add(time.Second), duration),
	}
	windows := Project(reset1.Add(10*time.Minute), readings, nil, nil)[0].Windows
	if len(windows) != 2 || !windows[0].Closed || windows[1].Closed {
		t.Fatalf("lagging device with 1s reset jitter should join active window, got %d windows: %+v", len(windows), windows)
	}
}

func TestAntigravityPricesEachQuotaPoolWithItsOwnModels(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	duration := 5 * time.Hour
	var readings []Reading
	for _, window := range []string{"gemini-5h", "3p-5h", "unknown-5h"} {
		readings = append(readings,
			percentReading("antigravity", "a", "h1", window, window, start, 0, 100, start.Add(duration), duration),
			percentReading("antigravity", "a", "h1", window, window, start.Add(10*time.Minute), 5, 95, start.Add(duration), duration))
	}
	usage := []Usage{
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "google/gemini-4-neon", Start: start.Add(5 * time.Minute), CostMicros: 1_000_000, Tokens: 100, Input: 30, CacheRead: 70},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "anthropic/claude-sonnet-5-5", Start: start.Add(5 * time.Minute), CostMicros: 3_000_000, Tokens: 100, Output: 100},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "unknown", Start: start.Add(5 * time.Minute), CostMicros: 5_000_000},
	}
	accounts := Current(start.Add(time.Hour), readings, usage, usage)
	for window, want := range map[string]int64{"gemini-5h": 20_000_000, "3p-5h": 60_000_000} {
		got := openWindow(t, accounts, "antigravity", window)
		if got.WorthMedianMicros == nil || *got.WorthMedianMicros != want {
			t.Errorf("%s worth = %+v, want %d", window, got, want)
		}
	}
	if got := openWindow(t, accounts, "antigravity", "unknown-5h"); got.WorthMedianMicros != nil {
		t.Errorf("unknown pool should not inherit another pool's costs: %+v", got)
	}
	thirdParty := openWindow(t, accounts, "antigravity", "3p-5h")
	if len(thirdParty.Models) != 1 || thirdParty.Models[0].Model != "claude-sonnet-5-5" ||
		thirdParty.Models[0].RecentMix != (TokenMix{Output: 100}) || thirdParty.Valuation == nil ||
		thirdParty.Valuation.FullCostMicros == nil ||
		*thirdParty.Valuation.FullCostMicros != 60_000_000 {
		t.Fatalf("Claude/GPT estimate and model mix must use its own pool, got %+v", thirdParty)
	}
}

func TestFullCostIncludesUsageAfterNinetyNinePointFive(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	duration := 5 * time.Hour
	reset := start.Add(duration)
	readings := []Reading{
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", start, 90, 10, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", start.Add(10*time.Minute), 99.5, 0.5, reset, duration),
		percentReading("antigravity", "b", "h1", "gemini-5h", "5 小时", start.Add(25*time.Minute), 100, 0, reset, duration),
		percentReading("antigravity", "b", "h1", "gemini-5h", "5 小时", start.Add(30*time.Minute), 99.2, 0.8, reset, duration),
	}
	usage := []Usage{
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(5 * time.Minute), CostMicros: 5_000_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(20 * time.Minute), CostMicros: 1_000_000},
		{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: start.Add(30 * time.Minute), CostMicros: 2_000_000},
	}
	window := openWindow(t, Current(start.Add(time.Hour), readings, usage, usage), "antigravity", "gemini-5h")
	if !window.WorthSpent || window.WorthMedianMicros == nil || *window.WorthMedianMicros != 6_000_000 {
		t.Fatalf("estimate must use only the cost up to the first 100%% reading: %+v", window)
	}
}

func TestOpenWindowIgnoresTimeProgress(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(150 * time.Minute)
	first := now.Add(-100 * time.Minute)
	last := now.Add(-10 * time.Minute)
	readings := []Reading{
		percentReading("codex", "a", "h1", "5h", "5 小时", first, 0, 100, reset, 5*time.Hour),
		percentReading("codex", "a", "h1", "5h", "5 小时", last, 25, 75, reset, 5*time.Hour),
	}
	usage := []Usage{{
		Provider: "codex", Device: "a", AccountHash: "h1", Start: bucketTime(first), Tokens: 1_000_000, CostMicros: 100,
	}}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "5h")
	if window.TimeProgress == nil || *window.TimeProgress < 49 || *window.TimeProgress > 51 {
		t.Fatalf("time progress = %v, want about 50", window.TimeProgress)
	}
	if window.FullTokens == nil || *window.FullTokens != 4_000_000 {
		t.Fatalf("full = %v, want 4000000 from the 25 point quota drop", window.FullTokens)
	}
	if window.RemainTokens == nil || *window.RemainTokens != 3_000_000 {
		t.Fatalf("remain = %v, want 75%% of the full estimate", window.RemainTokens)
	}
}

func TestLateStartUsesObservedSpan(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(3 * time.Hour)
	first := now.Add(-2 * time.Hour)
	last := now.Add(-time.Minute)
	readings := []Reading{
		percentReading("codex", "a", "h1", "5h", "5 小时", first, 20, 80, reset, 5*time.Hour),
		percentReading("codex", "a", "h1", "5h", "5 小时", last, 50, 50, reset, 5*time.Hour),
	}
	usage := []Usage{{
		Provider: "codex", Device: "a", AccountHash: "h1", Start: bucketTime(first.Add(time.Minute)), Tokens: 300_000,
	}}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "5h")
	if !window.PartialStart || window.ObservedSpan == nil || *window.ObservedSpan != 30 {
		t.Fatalf("span = %+v", window)
	}
	if window.OfficialUsed == nil || *window.OfficialUsed != 50 {
		t.Fatalf("official used = %v, want the cumulative 50", window.OfficialUsed)
	}
	if window.FullTokens == nil || *window.FullTokens != 1_000_000 {
		t.Fatalf("full = %v, want 1000000 from the 30 points actually seen", window.FullTokens)
	}
}

func TestSmallDropSkipsDivisionUntilOnePoint(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(time.Hour)
	base := []Reading{
		percentReading("codex", "a", "h1", "5h", "5 小时", now.Add(-30*time.Minute), 10, 90, reset, time.Hour),
	}
	usage := []Usage{{Provider: "codex", Device: "a", AccountHash: "h1", Start: bucketTime(now.Add(-30 * time.Minute)), Tokens: 80_000}}
	small := append([]Reading{}, base...)
	small = append(small, percentReading("codex", "a", "h1", "5h", "5 小时", now.Add(-time.Minute), 10.4, 89.6, reset, time.Hour))
	window := openWindow(t, Current(now, small, usage, usage), "codex", "5h")
	if window.FullTokens != nil || window.Tokens != 80_000 {
		t.Fatalf("under 1 point should keep the recorded usage and skip division: %+v", window)
	}
	reached := append([]Reading{}, base...)
	reached = append(reached, percentReading("codex", "a", "h1", "5h", "5 小时", now.Add(-time.Minute), 11, 89, reset, time.Hour))
	window = openWindow(t, Current(now, reached, usage, usage), "codex", "5h")
	if window.FullTokens == nil || *window.FullTokens != 8_000_000 {
		t.Fatalf("a 1 point drop should publish the estimate, got %+v", window)
	}
}

func TestHashMatchMergesAndMismatchDoesNot(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	usage := []Usage{
		{Provider: "codex", Device: "a", Name: "办公机", AccountHash: "h1", Alias: "work", Start: bucketTime(now), Tokens: 100},
		{Provider: "codex", Device: "b", Name: "家里", AccountHash: "h1", Alias: "other", Start: bucketTime(now), Tokens: 50},
		{Provider: "codex", Device: "c", Name: "另一登录", AccountHash: "h2", Alias: "work", Start: bucketTime(now), Tokens: 80},
		{Provider: "codex", Device: "gw", Name: "网关", Alias: "work", Agent: "openrouter", Start: bucketTime(now), Tokens: 20},
		{Provider: "codex", Device: "d1", Name: "未识别甲", Alias: "shared", Start: bucketTime(now), Tokens: 10},
		{Provider: "codex", Device: "d2", Name: "未识别乙", Alias: "shared", Start: bucketTime(now), Tokens: 15},
	}
	accounts := Project(now, nil, nil, usage)
	if got := tokensOf(accounts, "h1"); got != 150 {
		t.Fatalf("matching hash tokens = %d, want 150", got)
	}
	if got := tokensOf(accounts, "h2"); got != 80 {
		t.Fatalf("other hash tokens = %d, want 80 even though the alias is work", got)
	}
	gateway := findAccount(accounts, func(a Account) bool { return a.Hash == "" && containsDevice(a, "网关") })
	if gateway.Tokens != 20 {
		t.Fatalf("gateway usage joined an official account: %+v", accounts)
	}
	shared := findAccount(accounts, func(a Account) bool { return containsDevice(a, "未识别甲") })
	if shared.Tokens != 25 || !containsDevice(shared, "未识别乙") {
		t.Fatalf("same alias without a hash should merge, got %+v", shared)
	}
}

func TestEmailLabelsWithoutChangingHashMerge(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "5h", "5 小时", now, 10, 90, reset, time.Hour),
		percentReading("codex", "b", "h1", "5h", "5 小时", now, 10, 90, reset, time.Hour),
		percentReading("codex", "c", "h2", "5h", "5 小时", now, 10, 90, reset, time.Hour),
	}
	readings[0].Email = "ada@example.com"
	readings[2].Email = "ada@example.com"
	named := percentReading("claude-code", "a", "org", "5h", "5 小时", now, 1, 99, reset, time.Hour)
	accounts := Current(now, append(readings, named), nil, nil)
	same := findAccount(accounts, func(a Account) bool { return a.Hash == "h1" })
	if same.Label != "ada@example.com" || len(same.Devices) != 2 {
		t.Fatalf("email should name the merged hash, missing email still joins: %+v", same)
	}
	other := findAccount(accounts, func(a Account) bool { return a.Hash == "h2" })
	if other.Label != "ada@example.com" || other.Tokens != 0 && len(accounts) < 3 {
		t.Fatalf("same email on another hash must stay separate: %+v", other)
	}
	blank := findAccount(accounts, func(a Account) bool { return a.Hash == "org" })
	if blank.Label != "已识别的登录" {
		t.Fatalf("label = %q, want 已识别的登录", blank.Label)
	}
}

func TestMissingDeviceMarksIncomplete(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(time.Hour)
	first := now.Add(-30 * time.Minute)
	last := now.Add(-time.Minute)
	readings := []Reading{
		percentReading("codex", "a", "h1", "5h", "5 小时", first, 0, 100, reset, time.Hour),
		percentReading("codex", "b", "h1", "5h", "5 小时", first, 0, 100, reset, time.Hour),
		percentReading("codex", "a", "h1", "5h", "5 小时", last, 20, 80, reset, time.Hour),
		percentReading("codex", "b", "h1", "5h", "5 小时", last, 20, 80, reset, time.Hour),
	}
	usage := []Usage{{Provider: "codex", Device: "a", AccountHash: "h1", Start: bucketTime(first), Tokens: 200}}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "5h")
	if !window.Incomplete || window.FullTokens == nil || *window.FullTokens != 1_000 {
		t.Fatalf("missing device should flag the estimate, not hide it: %+v", window)
	}
}

func TestConflictUsesNewerDeviceSpan(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(2 * time.Hour)
	readings := []Reading{
		percentReading("codex", "b", "h1", "5h", "5 小时", now.Add(-40*time.Minute), 20, 80, reset, 2*time.Hour),
		percentReading("codex", "a", "h1", "5h", "5 小时", now.Add(-30*time.Minute), 0, 100, reset, 2*time.Hour),
		percentReading("codex", "a", "h1", "5h", "5 小时", now.Add(-20*time.Minute), 10, 90, reset, 2*time.Hour),
		percentReading("codex", "b", "h1", "5h", "5 小时", now.Add(-time.Minute), 40, 60, reset, 2*time.Hour),
	}
	usage := []Usage{
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: bucketTime(now.Add(-40 * time.Minute)), Tokens: 100},
		{Provider: "codex", Device: "b", AccountHash: "h1", Start: bucketTime(now.Add(-40 * time.Minute)), Tokens: 100},
	}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "5h")
	if !window.Conflict || window.ObservedSpan == nil || *window.ObservedSpan != 20 {
		t.Fatalf("span = %+v, want the newer device's own 20 points", window)
	}
	if window.FullTokens == nil || *window.FullTokens != 1_000 {
		t.Fatalf("full = %v, want 1000 from both devices over the newer device's span", window.FullTokens)
	}
}

func TestBalanceStaysInProviderUnits(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	readings := []Reading{{
		Provider: "zhipu", Device: "a", AccountHash: "hz", WindowID: "wallet", Label: "余额",
		At: now, HasPercent: false, Balance: "12.50", BalanceUnit: "CNY",
	}}
	accounts := Current(now, readings, nil, nil)
	account := findAccount(accounts, func(a Account) bool { return a.Provider == "zhipu" })
	if len(account.Windows) != 0 || len(account.Balances) != 1 || account.Balances[0].Amount != "12.50" || account.Balances[0].Unit != "CNY" {
		t.Fatalf("balance should stay as reported: %+v", account)
	}
}

func TestFivePointSlicesTakeMedianAndMean(t *testing.T) {
	b0 := time.Unix(1_800_000_000, 0).UTC()
	reset := b0.Add(7 * 24 * time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", b0, 0, 100, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(10*time.Minute), 5, 95, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(20*time.Minute), 10, 90, reset, 7*24*time.Hour),
	}
	usage := []Usage{
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(5 * time.Minute), CostMicros: 1_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(15 * time.Minute), CostMicros: 3_000_000},
	}
	median, mean, n := testSliceWorth(readings, usage)
	if n != 2 || median == nil || *median != 40_000_000 || mean == nil || *mean != 40_000_000 {
		t.Fatalf("median=%v mean=%v slices=%d", median, mean, n)
	}
}

func TestShortOrEmptyRunDoesNotPriceTheWindow(t *testing.T) {
	b0 := time.Unix(1_800_000_000, 0).UTC()
	reset := b0.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", b0, 0, 100, reset, time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(10*time.Minute), 4, 96, reset, time.Hour),
	}
	usage := []Usage{{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(5 * time.Minute), CostMicros: 1_000_000}}
	if median, _, n := testSliceWorth(readings, usage); median != nil || n != 0 {
		t.Fatalf("4 points priced the window: %v slices=%d", median, n)
	}
	readings[1].Used, readings[1].Remaining = 5, 95
	usage[0].CostMicros = 0
	if median, _, n := testSliceWorth(readings, usage); median != nil || n != 0 {
		t.Fatalf("a run with no cost priced the window: %v slices=%d", median, n)
	}
}

func TestSixPointRunDropsTheLeftover(t *testing.T) {
	b0 := time.Unix(1_800_000_000, 0).UTC()
	reset := b0.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", b0, 0, 100, reset, time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(10*time.Minute), 6, 94, reset, time.Hour),
	}
	usage := []Usage{{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(5 * time.Minute), CostMicros: 1_200_000}}
	median, mean, n := testSliceWorth(readings, usage)
	if n != 1 || median == nil || *median != 20_000_000 || mean == nil || *mean != 20_000_000 {
		t.Fatalf("median=%v mean=%v slices=%d", median, mean, n)
	}
}

func TestSliceWorthRestartsAfterTheMeterDrops(t *testing.T) {
	b0 := time.Unix(1_800_000_000, 0).UTC()
	reset := b0.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", b0, 0, 100, reset, time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(10*time.Minute), 5, 95, reset, time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(20*time.Minute), 0, 100, reset, time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(30*time.Minute), 5, 95, reset, time.Hour),
	}
	usage := []Usage{
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(5 * time.Minute), CostMicros: 1_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(25 * time.Minute), CostMicros: 3_000_000},
	}
	median, mean, n := testSliceWorth(readings, usage)
	if n != 2 || median == nil || *median != 40_000_000 || mean == nil || *mean != 40_000_000 {
		t.Fatalf("median=%v mean=%v slices=%d", median, mean, n)
	}
}

func TestSliceWorthKeepsSpendWhileTheMeterSitsStill(t *testing.T) {
	b0 := time.Unix(1_800_000_000, 0).UTC()
	reset := b0.Add(7 * 24 * time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", b0, 0, 100, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(10*time.Minute), 0, 100, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(20*time.Minute), 0, 100, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(30*time.Minute), 5, 95, reset, 7*24*time.Hour),
	}
	usage := []Usage{
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(5 * time.Minute), CostMicros: 1_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(15 * time.Minute), CostMicros: 1_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(25 * time.Minute), CostMicros: 1_000_000},
	}
	median, mean, n := testSliceWorth(readings, usage)
	if n != 1 || median == nil || *median != 60_000_000 || mean == nil || *mean != 60_000_000 {
		t.Fatalf("median=%v mean=%v slices=%d", median, mean, n)
	}
}

func TestSliceWorthIgnoresAStaleDevicePoll(t *testing.T) {
	b0 := time.Unix(1_800_000_000, 0).UTC()
	reset := b0.Add(7 * 24 * time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", b0, 0, 100, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(10*time.Minute), 4, 96, reset, 7*24*time.Hour),
		percentReading("codex", "b", "h1", "7d", "7d", b0.Add(12*time.Minute), 3, 97, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(20*time.Minute), 5, 95, reset, 7*24*time.Hour),
	}
	usage := []Usage{
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(5 * time.Minute), CostMicros: 1_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(15 * time.Minute), CostMicros: 1_000_000},
	}
	median, mean, n := testSliceWorth(readings, usage)
	if n != 1 || median == nil || *median != 40_000_000 || mean == nil || *mean != 40_000_000 {
		t.Fatalf("median=%v mean=%v slices=%d", median, mean, n)
	}
}

func TestFullBarUsesSpendUntilItFilled(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	reset := start.Add(7 * 24 * time.Hour)
	duration := 7 * 24 * time.Hour
	now := start.Add(3 * 24 * time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", start.Add(24*time.Hour), 40, 60, reset, duration),
		percentReading("codex", "a", "h1", "7d", "7d", start.Add(48*time.Hour), 100, 0, reset, duration),
		percentReading("codex", "a", "h1", "7d", "7d", start.Add(50*time.Hour), 100, 0, reset, duration),
	}
	usage := []Usage{
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: start.Add(-time.Hour), CostMicros: 9_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: start.Add(2 * time.Hour), CostMicros: 4_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: start.Add(36 * time.Hour), CostMicros: 3_000_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Start: start.Add(49 * time.Hour), CostMicros: 8_000_000},
	}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "7d")
	if !window.WorthSpent || window.WorthMedianMicros == nil || *window.WorthMedianMicros != 7_000_000 {
		t.Fatalf("spent = %+v, want 7000000 from window start until the bar filled", window)
	}
	if window.WorthMeanMicros != nil || window.WorthSlices != 0 {
		t.Fatalf("a filled window should not keep the 5 point extrapolation: %+v", window)
	}
}

func TestAlreadyFullBarDoesNotPriceEarlierSpend(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	reset := start.Add(7 * 24 * time.Hour)
	now := start.Add(48 * time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", start.Add(24*time.Hour), 100, 0, reset, 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", start.Add(25*time.Hour), 100, 0, reset, 7*24*time.Hour),
	}
	usage := []Usage{{Provider: "codex", Device: "a", AccountHash: "h1", Start: start.Add(2 * time.Hour), CostMicros: 5_000_000}}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "7d")
	if window.WorthSpent || window.WorthMedianMicros != nil {
		t.Fatalf("an already full bar priced the window from earlier spend: %+v", window)
	}
}

func TestOpenWindowPublishesSliceWorthWithoutChangingTokenMath(t *testing.T) {
	b0 := time.Unix(1_800_000_000, 0).UTC()
	now := b0.Add(30 * time.Minute)
	reset := now.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", b0, 0, 100, reset, time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", b0.Add(10*time.Minute), 5, 95, reset, time.Hour),
	}
	usage := []Usage{{Provider: "codex", Device: "a", AccountHash: "h1", Start: b0.Add(5 * time.Minute), Tokens: 100, CostMicros: 1_000_000}}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "7d")
	if window.WorthSlices != 1 || window.WorthMedianMicros == nil || *window.WorthMedianMicros != 20_000_000 {
		t.Fatalf("worth = %+v", window)
	}
	if window.FullTokens == nil || *window.FullTokens != 2_000 {
		t.Fatalf("full tokens = %v, want 2000", window.FullTokens)
	}
}

func TestAssignFoldsUnhashedRowsIntoTheMachinesLogin(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", now, 10, 90, reset, time.Hour),
		percentReading("codex", "a", "", "7d", "7d", now.Add(time.Minute), 40, 60, reset, time.Hour),
		percentReading("codex", "b", "", "7d", "7d", now, 10, 90, reset, time.Hour),
		percentReading("codex", "c", "", "7d", "7d", now, 12, 88, reset, time.Hour),
	}
	readings[0].Email = "ada@example.com"
	usage := []Usage{
		{Provider: "codex", Device: "a", Name: "Studio", AccountHash: "h1", Start: bucketTime(now), Tokens: 100},
		{Provider: "codex", Device: "a", Name: "Studio", Start: bucketTime(now), Tokens: 5},
		{Provider: "codex", Device: "b", Name: "Omarchy", Start: bucketTime(now), Tokens: 7},
		{Provider: "codex", Device: "c", Name: "Forge", Start: bucketTime(now), Tokens: 8},
	}
	accounts := Assign(now, readings, usage, usage, nil)
	if len(accounts) != 2 {
		t.Fatalf("%d accounts, want the login and one shared group: %+v", len(accounts), accounts)
	}
	login := findAccount(accounts, func(a Account) bool { return a.Hash == "h1" })
	if login.Label != "ada@example.com" || login.Tokens != 105 || !containsDevice(login, "Studio") {
		t.Fatalf("login = %+v", login)
	}
	shared := findAccount(accounts, func(a Account) bool { return a.Label == "未指定" })
	if shared.Hash != "" || shared.Tokens != 15 || !containsDevice(shared, "Omarchy") || !containsDevice(shared, "Forge") {
		t.Fatalf("shared = %+v", shared)
	}
}

func TestAssignLabelOverridesTheLoginAndKeepsOtherLogins(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", now, 10, 90, reset, time.Hour),
		percentReading("codex", "d", "h2", "7d", "7d", now, 10, 90, reset, time.Hour),
	}
	readings[0].Email = "ada@example.com"
	readings[1].Email = "ada@example.com"
	usage := []Usage{
		{Provider: "codex", Device: "a", Name: "Studio", AccountHash: "h1", Start: bucketTime(now), Tokens: 100},
		{Provider: "codex", Device: "b", Name: "Omarchy", Start: bucketTime(now), Tokens: 7},
		{Provider: "codex", Device: "c", Name: "Forge", Start: bucketTime(now), Tokens: 8},
		{Provider: "codex", Device: "d", Name: "Other", AccountHash: "h2", Start: bucketTime(now), Tokens: 9},
	}
	labels := map[string]string{"codex\x00a": "家里", "codex\x00b": "家里"}
	accounts := Assign(now, readings, usage, usage, labels)
	home := findAccount(accounts, func(a Account) bool { return a.Label == "家里" })
	if home.Hash != "" || home.Tokens != 107 || !containsDevice(home, "Studio") || !containsDevice(home, "Omarchy") {
		t.Fatalf("labeled = %+v", home)
	}
	if findAccount(accounts, func(a Account) bool { return a.Hash == "h1" }).Tokens != 0 {
		t.Fatalf("labeled machine still has its own login group: %+v", accounts)
	}
	other := findAccount(accounts, func(a Account) bool { return a.Hash == "h2" })
	if other.Label != "ada@example.com" || other.Tokens != 9 {
		t.Fatalf("other login = %+v", other)
	}
	shared := findAccount(accounts, func(a Account) bool { return a.Label == "未指定" })
	if shared.Tokens != 8 || !containsDevice(shared, "Forge") || containsDevice(shared, "Omarchy") {
		t.Fatalf("shared = %+v", shared)
	}
}

func TestAssignDoesNotMergeDistinctOfficialHashesWithSameManualLabel(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	reset := now.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "a", "h1", "5h", "5h", now, 10, 90, reset, time.Hour),
		percentReading("codex", "b", "h2", "5h", "5h", now, 50, 50, reset, time.Hour),
	}
	readings[0].Email = "first@example.com"
	readings[1].Email = "second@example.com"
	usage := []Usage{
		{Provider: "codex", Device: "a", Name: "Mac", AccountHash: "h1", Start: bucketTime(now), Tokens: 100},
		{Provider: "codex", Device: "b", Name: "Linux", AccountHash: "h2", Start: bucketTime(now), Tokens: 200},
	}
	labels := map[string]string{"codex\x00a": "工作", "codex\x00b": "工作"}
	accounts := Assign(now, readings, usage, usage, labels)
	if len(accounts) != 2 {
		t.Fatalf("distinct official hashes must stay separate despite matching manual alias: %+v", accounts)
	}
	first := findAccount(accounts, func(a Account) bool { return a.Hash == "h1" })
	second := findAccount(accounts, func(a Account) bool { return a.Hash == "h2" })
	if first.Tokens != 100 || second.Tokens != 200 {
		t.Fatalf("unexpected account split: first=%+v second=%+v", first, second)
	}
}

func TestLateOldCycleReadingDoesNotOverwriteEarlyResetWindow(t *testing.T) {
	start := time.Date(2026, 11, 30, 0, 0, 0, 0, time.UTC)
	duration := 5 * time.Hour
	oldReset := start.Add(5 * time.Hour)
	newReset := start.Add(6*time.Hour + 18*time.Minute)

	// Subcase A: Device b appears for the first time with a stale 05:00 reset after device a opened 06:18 reset.
	readingsA := []Reading{
		percentReading("codex", "a", "h1", "5h", "5h", start.Add(time.Hour+18*time.Minute), 0, 100, newReset, duration),
		percentReading("codex", "b", "h1", "5h", "5h", start.Add(time.Hour+20*time.Minute), 40, 60, oldReset, duration),
	}
	openA := openWindow(t, Current(start.Add(time.Hour+25*time.Minute), readingsA, nil, nil), "codex", "5h")
	if openA.OfficialUsed == nil || *openA.OfficialUsed != 0 || !openA.ResetAt.Equal(newReset) {
		t.Fatalf("late first-seen old-cycle reading overwrote early-reset open window: %+v", openA)
	}

	// Subcase B: Device b lags one cycle behind (00:00 -> 05:00) while device a already moved to 06:18.
	olderReset := start
	readingsB := []Reading{
		percentReading("codex", "a", "h1", "5h", "5h", start.Add(-10*time.Minute), 80, 20, olderReset, duration),
		percentReading("codex", "b", "h1", "5h", "5h", start.Add(-9*time.Minute), 82, 18, olderReset, duration),
		percentReading("codex", "a", "h1", "5h", "5h", start.Add(time.Hour+18*time.Minute), 0, 100, newReset, duration),
		percentReading("codex", "b", "h1", "5h", "5h", start.Add(time.Hour+20*time.Minute), 40, 60, oldReset, duration),
	}
	openB := openWindow(t, Current(start.Add(time.Hour+25*time.Minute), readingsB, nil, nil), "codex", "5h")
	if openB.OfficialUsed == nil || *openB.OfficialUsed != 0 || !openB.ResetAt.Equal(newReset) {
		t.Fatalf("lagging device old-cycle reading overwrote early-reset open window: %+v", openB)
	}

	// Subcase C: Duration mismatch across devices must not merge into the same segment.
	readingsC := []Reading{
		percentReading("codex", "a", "h1", "5h", "5h", start.Add(time.Hour), 10, 90, oldReset, 5*time.Hour),
		percentReading("codex", "b", "h1", "5h", "5h", start.Add(time.Hour+time.Minute), 20, 80, oldReset, 7*24*time.Hour),
	}
	windowsC := Project(start.Add(time.Hour+2*time.Minute), readingsC, nil, nil)[0].Windows
	if len(windowsC) != 2 {
		t.Fatalf("different window durations merged into one segment: %+v", windowsC)
	}
}

func TestAntigravityExactTenPointFloatDropOpensNewWindow(t *testing.T) {
	start := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	duration := 5 * time.Hour
	reset := start.Add(duration)
	usedBefore := (1 - 0.896) * 100
	usedAfter := (1 - 0.996) * 100
	readings := []Reading{
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", start, usedBefore, 89.6, reset, duration),
		percentReading("antigravity", "a", "h1", "gemini-5h", "5 小时", start.Add(5*time.Minute), usedAfter, 99.6, reset, duration),
	}
	windows := Project(start.Add(10*time.Minute), readings, nil, nil)[0].Windows
	if len(windows) != 2 {
		t.Fatalf("0.896 -> 0.996 exact 10-point drop failed to open a new window (diff=%.17g): %+v", usedBefore-usedAfter, windows)
	}
}

func testSliceWorth(readings []Reading, usage []Usage) (median, mean *int64, n int) {
	costs := costsInSamples(completePercentageSamples(percentageSamples(readings, usage)))
	if costs.count == 0 {
		return nil, nil, 0
	}
	return roundedCount(costs.median * 100 / percentStep), roundedCount(costs.mean * 100 / percentStep), costs.count
}

func percentReading(provider, device, hash, id, label string, at time.Time, used, remaining float64, reset time.Time, duration time.Duration) Reading {
	return Reading{
		Provider: provider, Device: device, AccountHash: hash, WindowID: id, Label: label,
		At: at, Used: used, Remaining: remaining, HasPercent: true, ResetAt: reset, Duration: duration,
	}
}

func bucketTime(t time.Time) time.Time {
	return time.Unix(t.UTC().Unix()/300*300, 0).UTC()
}

func closedWindow(t *testing.T, accounts []Account, provider, id string) Estimate {
	t.Helper()
	for _, account := range accounts {
		if account.Provider != provider {
			continue
		}
		for _, window := range account.Windows {
			if window.ID == id && window.Closed {
				return window
			}
		}
	}
	t.Fatalf("no closed %s/%s window in %+v", provider, id, accounts)
	return Estimate{}
}

func openWindow(t *testing.T, accounts []Account, provider, id string) Estimate {
	t.Helper()
	for _, account := range accounts {
		if account.Provider != provider {
			continue
		}
		for _, window := range account.Windows {
			if window.ID == id && !window.Closed {
				return window
			}
		}
	}
	t.Fatalf("no open %s/%s window in %+v", provider, id, accounts)
	return Estimate{}
}

func tokensOf(accounts []Account, hash string) int64 {
	return findAccount(accounts, func(a Account) bool { return a.Hash == hash }).Tokens
}

func findAccount(accounts []Account, match func(Account) bool) Account {
	for _, account := range accounts {
		if match(account) {
			return account
		}
	}
	return Account{}
}

func containsDevice(account Account, name string) bool {
	for _, device := range account.Devices {
		if device == name {
			return true
		}
	}
	return false
}
