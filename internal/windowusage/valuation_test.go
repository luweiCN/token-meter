package windowusage

import (
	"reflect"
	"strconv"
	"testing"
	"time"
)

func TestQuotaAmountsInEachFivePointSegmentUseTheirOwnUsage(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	var readings []Reading
	for i, used := range []float64{0, 4, 8, 10} {
		readings = append(readings, percentReading("codex", "mac", "login", "codex-primary", "7d",
			start.Add(time.Duration(i)*10*time.Minute), used, 100-used, start.Add(time.Hour), time.Hour))
	}
	usage := []Usage{
		{Provider: "codex", Device: "mac", AccountHash: "login", Start: start.Add(5 * time.Minute), CostMicros: 8_000_000, Tokens: 400},
		{Provider: "codex", Device: "mac", AccountHash: "login", Start: start.Add(15 * time.Minute), CostMicros: 4_000_000, Tokens: 400},
		{Provider: "codex", Device: "mac", AccountHash: "login", Start: start.Add(25 * time.Minute), CostMicros: 2_000_000, Tokens: 200},
	}
	window := openWindow(t, Current(start.Add(40*time.Minute), readings, usage, usage), "codex", "codex-primary")
	value := window.Valuation
	if value == nil || len(value.Samples) != 2 || value.Step != 5 ||
		*value.CostMicros != 126_000_000 || *value.Tokens != 9_000 {
		t.Fatalf("unexpected remaining quota valuation: %+v", value)
	}
	first, second := value.Samples[0], value.Samples[1]
	if first.From != 0 || first.To != 5 || *first.CostMicros != 9_000_000 || *second.CostMicros != 5_000_000 {
		t.Fatalf("usage was reassigned across segments: %+v", value.Samples)
	}
}

func TestQuotaSamplesWeightCacheAndModelsAcrossFivePointBoundaries(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	var readings []Reading
	for i, used := range []float64{0, 4, 8, 10} {
		readings = append(readings, percentReading("codex", "mac", "login", "7d", "7d",
			start.Add(time.Duration(i)*10*time.Minute), used, 100-used, start.Add(time.Hour), time.Hour))
	}
	first, middle, last := start.Add(5*time.Minute), start.Add(15*time.Minute), start.Add(25*time.Minute)
	usage := []Usage{
		{Start: first, Model: "zeta", Tokens: 200, CostMicros: 120, Input: 20, CacheRead: 100, CacheWrite: 30, Output: 50},
		{Start: first, Model: "alpha", Tokens: 40, CostMicros: 30, Input: 15, Output: 25},
		{Start: middle, Model: "beta", Tokens: 102, CostMicros: 50, Input: 40, CacheRead: 30, CacheWrite: 10, Output: 22},
		{Start: middle, Model: "alpha", Tokens: 102, CostMicros: 70, Input: 60, CacheRead: 10, CacheWrite: 30, Output: 2},
		{Start: last, Model: "omega", Tokens: 40, CostMicros: 30, Input: 15, Output: 25},
	}
	samples := percentageSamples(readings, usage)
	want := []struct {
		cacheHitRate float64
		models       []WindowModelUsage
	}{
		{110.0 / 210, []WindowModelUsage{
			{Model: "zeta", Tokens: 200, CostMicros: 120, CacheHitRate: new(float64(100.0 / 150))},
			{Model: "alpha", Tokens: 66, CostMicros: 48, CacheHitRate: new(float64(2.5 / 40))},
			{Model: "beta", Tokens: 26, CostMicros: 13, CacheHitRate: new(float64(30.0 / 80))},
		}},
		{30.0 / 150, []WindowModelUsage{
			{Model: "alpha", Tokens: 77, CostMicros: 53, CacheHitRate: new(float64(10.0 / 100))},
			{Model: "beta", Tokens: 77, CostMicros: 38, CacheHitRate: new(float64(30.0 / 80))},
			{Model: "omega", Tokens: 40, CostMicros: 30, CacheHitRate: new(float64(0))},
		}},
	}
	if len(samples) != len(want) {
		t.Fatalf("got %d samples, want %d", len(samples), len(want))
	}
	for i, expected := range want {
		got := samples[i]
		if got.CacheHitRate == nil || *got.CacheHitRate != expected.cacheHitRate {
			t.Errorf("sample %d cache hit rate = %+v, want %v", i, got, expected.cacheHitRate)
		}
		if !reflect.DeepEqual(got.Models, expected.models) {
			t.Errorf("sample %d models = %+v, want %+v", i, got.Models, expected.models)
		}
	}
}

func TestQuotaSamplesPreserveFractionalUnknownCostsWithoutPromptTokens(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	readings := []Reading{
		percentReading("codex", "mac", "login", "5h", "5h", start, 0, 100, start.Add(time.Hour), time.Hour),
		percentReading("codex", "mac", "login", "5h", "5h", start.Add(10*time.Minute), 20, 80, start.Add(time.Hour), time.Hour),
	}
	at := start.Add(5 * time.Minute)
	samples := percentageSamples(readings, []Usage{
		{Start: at, Model: "  ", Tokens: 1, Output: 1, UnknownCost: 1},
		{Start: at, Model: "trace", Tokens: 1, Output: 1, CostMicros: 1},
		{Start: at, Model: "output-only", Tokens: 80, Output: 80, CostMicros: 800, UnknownCost: 7},
	})
	want := []WindowModelUsage{
		{Model: "output-only", Tokens: 20, CostMicros: 200, UnknownCost: 2},
		{Model: "unknown", UnknownCost: 1},
	}
	if len(samples) != 4 {
		t.Fatalf("got %d samples, want 4", len(samples))
	}
	for i, sample := range samples {
		if sample.CacheHitRate != nil || sample.CostMicros != nil || !reflect.DeepEqual(sample.Models, want) {
			t.Errorf("sample %d with output-only usage = %+v, want models %+v and no cache rate or total cost", i, sample, want)
		}
	}
}

func TestQuotaSamplesDiscardPartialUsageOnReset(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	reset := start.Add(time.Hour)
	readings := []Reading{
		percentReading("codex", "mac", "login", "5h", "5h", start, 10, 90, reset, time.Hour),
		percentReading("codex", "mac", "login", "5h", "5h", start.Add(10*time.Minute), 17, 83, reset, time.Hour),
		percentReading("codex", "mac", "login", "5h", "5h", reset, 0, 100, reset.Add(time.Hour), time.Hour),
		percentReading("codex", "mac", "login", "5h", "5h", reset.Add(10*time.Minute), 5, 95, reset.Add(time.Hour), time.Hour),
	}
	samples := percentageSamples(readings, []Usage{
		{Start: start.Add(5 * time.Minute), Model: "previous", Tokens: 140, CostMicros: 1400, Input: 40, CacheRead: 100},
		{Start: reset, Model: "current", Tokens: 100, CostMicros: 800, Input: 60, CacheRead: 20, Output: 20},
	})
	if len(samples) != 2 || samples[0].From != 10 || samples[0].To != 15 {
		t.Fatalf("expected a completed segment on either side of the reset, got %+v", samples)
	}
	got := samples[1]
	want := []WindowModelUsage{{Model: "current", Tokens: 100, CostMicros: 800, CacheHitRate: new(float64(0.25))}}
	if got.From != 0 || got.To != 5 || got.CacheHitRate == nil || *got.CacheHitRate != 0.25 || !reflect.DeepEqual(got.Models, want) {
		t.Fatalf("previous cycle leaked into current sample: %+v", got)
	}
}

func TestCreditSamplesNormalizeModelsUsingTheReadingProvider(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	for _, test := range []struct {
		name, readingProvider, usageProvider string
	}{
		{"reading provider takes precedence", "antigravity", "codex"},
		{"missing reading provider falls back to usage", "", "antigravity"},
	} {
		t.Run(test.name, func(t *testing.T) {
			readings := []Reading{
				{Provider: test.readingProvider, Device: "mac", At: start, Balance: "1000", BalanceUnit: "credits"},
				{Provider: test.readingProvider, Device: "mac", At: start.Add(10 * time.Minute), Balance: "990", BalanceUnit: "credits"},
			}
			at := start.Add(5 * time.Minute)
			usage := []Usage{
				{Provider: test.usageProvider, Start: at, Model: "agy/gemini-4-neon-low", Tokens: 100, CostMicros: 300, Input: 75, CacheRead: 25},
				{Provider: test.usageProvider, Start: at, Model: "gemini-4-neon-tiered-high", Tokens: 300, CostMicros: 900, Input: 30, CacheRead: 150, CacheWrite: 20, Output: 100},
			}
			value := creditValuation(readings[1], readings, readings, usage)
			if value == nil || len(value.Samples) != 1 {
				t.Fatalf("expected one credit sample, got %+v", value)
			}
			sample := value.Samples[0]
			const hit = 175.0 / 300
			want := []WindowModelUsage{{Model: "gemini-4-neon", Tokens: 400, CostMicros: 1200, CacheHitRate: new(float64(hit))}}
			if sample.From != 1000 || sample.To != 990 || sample.CacheHitRate == nil || *sample.CacheHitRate != hit || !reflect.DeepEqual(sample.Models, want) {
				t.Fatalf("incorrect credit sample: %+v", sample)
			}
		})
	}
}

func TestRemainingEstimateUsesMedianWithAllPricedSamples(t *testing.T) {
	samples := []MeterSample{
		{CostMicros: pricedValue(1_000_000), Tokens: pricedValue(100)},
		{CostMicros: pricedValue(2_000_000), Tokens: pricedValue(200)},
		{CostMicros: pricedValue(100_000_000), Tokens: pricedValue(300)},
		{Tokens: pricedValue(400)},
	}
	estimate := estimateValue(5, 80, samples, true)
	if *estimate.CostMicros != 32_000_000 || *estimate.Tokens != 4_000 || len(estimate.Samples) != 4 ||
		*estimate.FullCostMicros != 40_000_000 || *estimate.FullTokens != 5_000 {
		t.Fatalf("different metric coverage was averaged or removed: %+v", estimate)
	}
}

func TestSameBucketReadingsShareTheirUsageBeforeSlicing(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	readings := []Reading{
		percentReading("antigravity", "a", "", "gemini-5h", "5h", start, 0, 100, start.Add(time.Hour), time.Hour),
		percentReading("antigravity", "a", "", "gemini-5h", "5h", start.Add(11*time.Minute), 5, 95, start.Add(time.Hour), time.Hour),
		percentReading("antigravity", "b", "", "gemini-5h", "5h", start.Add(13*time.Minute), 10, 90, start.Add(time.Hour), time.Hour),
	}
	samples := percentageSamples(readings, []Usage{{Start: start.Add(10 * time.Minute), CostMicros: 800_000, Tokens: 20_000}})
	if len(samples) != 2 || *samples[0].CostMicros != 400_000 || *samples[1].CostMicros != 400_000 ||
		*samples[1].Tokens != 10_000 {
		t.Fatalf("usage was not shared across the movement in a single bucket: %+v", samples)
	}
}

func TestCreditEstimateFiltersOnlyExtremeDeviationsInACluster(t *testing.T) {
	var samples []MeterSample
	for _, cost := range []int64{390, 400, 400, 402, 410, 200, 1000} {
		samples = append(samples, MeterSample{CostMicros: &cost, Tokens: pricedValue(10_000)})
	}
	value := estimateValue(5, 25, samples, false)
	if *value.StepCostMicros != 400 || *value.CostMicros != 2_000 || *value.Tokens != 50_000 {
		t.Fatalf("unexpected estimate: %+v", value)
	}
	for i, sample := range value.Samples {
		if sample.CostExcluded != (i >= 5) || sample.TokenExcluded {
			t.Fatalf("unexpected selection for sample %d: %+v", i, sample)
		}
	}
	var variable []MeterSample
	for _, cost := range []int64{19, 28, 47, 51, 73} {
		variable = append(variable, MeterSample{CostMicros: &cost})
	}
	for _, sample := range estimateValue(5, 25, variable, false).Samples {
		if sample.CostExcluded {
			t.Fatalf("excluded a sample within a variable series: %+v", sample)
		}
	}
}

func TestFreshWindowShowsTheThreeLatestCompletedCyclesWithoutEstimating(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 5 * time.Hour
	var readings []Reading
	var usage []Usage
	for i, cost := range []int64{8000, 1000, 20, 40, 0} {
		first := start.Add(time.Duration(i) * period)
		readings = append(readings, percentReading("codex", "a", "login", "5h", "5h", first, 0, 100, first.Add(period), period))
		if cost != 0 {
			readings = append(readings, percentReading("codex", "a", "login", "5h", "5h", first.Add(10*time.Minute), 5, 95, first.Add(period), period))
			usage = append(usage, Usage{Provider: "codex", Device: "a", AccountHash: "login", Start: first.Add(5 * time.Minute), CostMicros: cost})
		}
	}
	window := openWindow(t, Current(start.Add(21*time.Hour), readings, usage, usage), "codex", "5h")
	if window.Valuation != nil || *window.RemainingPercent != 100 ||
		window.Basis == nil || window.Basis.Previous == nil || len(window.Basis.Previous.Samples) != 1 ||
		*window.Basis.Previous.Samples[0].CostMicros != 40 {
		t.Fatalf("expected the previous window and no estimate: %+v", window)
	}
	earlier := window.Basis.Earlier
	if len(earlier) != 2 {
		t.Fatalf("expected two older summaries alongside the current and previous windows: %+v", earlier)
	}
	for i, cost := range []int64{20, 1000} {
		from := start.Add(time.Duration(2-i) * period)
		cycle := earlier[i]
		if !cycle.From.Equal(from) || !cycle.Through.Equal(from.Add(10*time.Minute)) ||
			len(cycle.Samples) != 1 || cycle.Samples[0].CostMicros == nil || *cycle.Samples[0].CostMicros != cost {
			t.Fatalf("wrong historical window at %d: %+v", i, cycle)
		}
	}
}

func TestFirstPartialMovementCanEstimateFromItsObservedSpan(t *testing.T) {
	at := time.Unix(1_800_000_000, 0).UTC()
	readings := []Reading{
		percentReading("codex", "a", "h1", "7d", "7d", at, 0, 100, at.Add(7*24*time.Hour), 7*24*time.Hour),
		percentReading("codex", "a", "h1", "7d", "7d", at.Add(10*time.Minute), 2, 98, at.Add(7*24*time.Hour), 7*24*time.Hour),
	}
	usage := []Usage{{Provider: "codex", Device: "a", AccountHash: "h1", Start: at.Add(5 * time.Minute), CostMicros: 1_000_000, Tokens: 600}}
	window := openWindow(t, Current(at.Add(11*time.Minute), readings, usage, usage), "codex", "7d")
	if v := window.Valuation; v == nil || v.Step != 2 || *v.FullCostMicros != 50_000_000 || *v.FullTokens != 30_000 {
		t.Fatalf("the partial movement should extrapolate from its actual 2 points: %+v", v)
	}
	if len(window.Basis.Current.Readings) != 2 || len(window.Basis.Current.Samples) != 1 ||
		window.Basis.Current.Readings[1].Remaining != 98 || window.Basis.Current.Samples[0].To != 2 {
		t.Fatalf("partial movement missing from the basis: %+v", window.Basis)
	}
}

func TestCreditStepAdaptsToBalanceMagnitudeAndObservedMovement(t *testing.T) {
	for _, test := range []struct{ balance, used, want float64 }{
		{17_595, 2700, 100},
		{1_000_000_000, 50_000_000, 10_000_000},
		{1_000_000_000, 5_000, 5_000},
		{1000, 0, 0},
	} {
		if got := creditStep(test.balance, test.used); got != test.want {
			t.Errorf("step(%v, %v) = %v, want %v", test.balance, test.used, got, test.want)
		}
	}
}

func TestCodexCreditEstimateUsesOnlyPaidDrawdownAndKeepsItAfterARefill(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	var readings []Reading
	for i, balance := range []string{"1100", "1000", "980", "940", "1200"} {
		at := start.Add(time.Duration(i) * 10 * time.Minute)
		used := float64(100)
		if i == 0 || i == 4 {
			used = 90
		}
		readings = append(readings,
			percentReading("codex", "mac", "login", "codex-primary", "7d", at, used, 100-used, start.Add(time.Hour), time.Hour),
			Reading{Provider: "codex", Device: "mac", AccountHash: "login", WindowID: "wallet", Label: "余额", At: at, Balance: balance})
	}
	usage := []Usage{
		{Provider: "codex", Device: "mac", AccountHash: "login", Start: start.Add(5 * time.Minute), CostMicros: 40_000_000, Tokens: 10_000},
		{Provider: "codex", Device: "mac", AccountHash: "login", Start: start.Add(15 * time.Minute), CostMicros: 2_000_000, Tokens: 200},
		{Provider: "codex", Device: "mac", AccountHash: "login", Start: start.Add(25 * time.Minute), CostMicros: 4_000_000, Tokens: 400},
		{Provider: "codex", Device: "mac", AccountHash: "login", Start: start.Add(35 * time.Minute), CostMicros: 50_000_000, Tokens: 20_000},
	}
	balance := Assign(start.Add(time.Hour), readings, usage, usage, nil)[0].Balances[0]
	estimate := balance.Valuation
	if !balance.IsCredit || balance.Amount != "1200" || estimate == nil || estimate.Step != 10 ||
		len(estimate.Samples) != 6 || estimate.Samples[0].From != 1000 ||
		*estimate.CostMicros != 120_000_000 || *estimate.Tokens != 12_000 {
		t.Fatalf("credit valuation included subscription usage or crossed a refill: %+v (%+v)", balance, estimate)
	}
}

func TestUnpricedUsageCanSupplyTokensButDoesNotSupplyAnAPICost(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	readings := []Reading{
		percentReading("grok", "a", "", "7d", "7d", start, 0, 100, start.Add(time.Hour), time.Hour),
		percentReading("grok", "a", "", "7d", "7d", start.Add(15*time.Minute), 5, 95, start.Add(time.Hour), time.Hour),
	}
	usage := []Usage{
		{Provider: "grok", Device: "a", Start: start.Add(5 * time.Minute), CostMicros: 1_000_000, Tokens: 100},
		{Provider: "grok", Device: "a", Start: start.Add(10 * time.Minute), Tokens: 50},
	}
	window := openWindow(t, Current(start.Add(30*time.Minute), readings, usage, usage), "grok", "7d")
	if window.Valuation == nil || window.Valuation.CostMicros != nil || *window.Valuation.Tokens != 2850 {
		t.Fatalf("unknown price leaked into price estimation: %+v", window.Valuation)
	}
}

func appendCycleSlices(
	readings *[]Reading, usage *[]Usage,
	provider, windowID string, cycleStart time.Time, period time.Duration,
	slices int, costPerSlice, tokensPerSlice int64,
) {
	reset := cycleStart.Add(period)
	*readings = append(*readings, percentReading(provider, "a", "h1", windowID, windowID, cycleStart, 0, 100, reset, period))
	model := "gpt-5"
	if provider == "antigravity" {
		model = "gemini-4-neon"
	}
	for s := 1; s <= slices; s++ {
		readAt := cycleStart.Add(time.Duration(s) * 10 * time.Minute)
		used := float64(s * percentStep)
		*readings = append(*readings, percentReading(provider, "a", "h1", windowID, windowID, readAt, used, 100-used, reset, period))
		*usage = append(*usage, Usage{
			Provider: provider, Device: "a", AccountHash: "h1", Model: model,
			Start: readAt.Add(-5 * time.Minute), CostMicros: costPerSlice, Tokens: tokensPerSlice,
		})
	}
}

func TestNewWindowUsesTheFirstObservationWithoutPreviousCycles(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	var readings []Reading
	var usage []Usage
	// Two prior Pro cycles: 10 slices each @ $1/5%.
	appendCycleSlices(&readings, &usage, "antigravity", "gemini-weekly", start, period, 10, 1_000_000, 1_000)
	appendCycleSlices(&readings, &usage, "antigravity", "gemini-weekly", start.Add(period), period, 10, 1_000_000, 1_000)

	// The first sample after the upgrade is valid even though its cost differs tenfold.
	ultraStart := start.Add(2 * period)
	appendCycleSlices(&readings, &usage, "antigravity", "gemini-weekly", ultraStart, period, 1, 10_000_000, 10_000)
	oneSlice := openWindow(t, Current(ultraStart.Add(30*time.Minute), readings, usage, usage), "antigravity", "gemini-weekly")
	if oneSlice.Valuation == nil || *oneSlice.Valuation.FullCostMicros != 200_000_000 || len(oneSlice.Valuation.Samples) != 1 {
		t.Fatalf("the first new slice must determine the new window: %+v", oneSlice.Valuation)
	}

	// 2nd independent Ultra slice ($10/5%) immediately cuts off Pro history.
	read2 := ultraStart.Add(20 * time.Minute)
	readings = append(readings, percentReading("antigravity", "a", "h1", "gemini-weekly", "gemini-weekly", read2, 10, 90, ultraStart.Add(period), period))
	usage = append(usage, Usage{Provider: "antigravity", Device: "a", AccountHash: "h1", Model: "gemini-4-neon", Start: read2.Add(-5 * time.Minute), CostMicros: 10_000_000, Tokens: 10_000})
	twoSlices := openWindow(t, Current(ultraStart.Add(30*time.Minute), readings, usage, usage), "antigravity", "gemini-weekly")
	if twoSlices.Valuation == nil || *twoSlices.Valuation.FullCostMicros != 200_000_000 ||
		*twoSlices.Valuation.FullTokens != 200_000 || len(twoSlices.Valuation.Samples) != 2 {
		t.Fatalf("two Ultra observations should cut off Pro cycles: %+v", twoSlices.Valuation)
	}
	for _, sample := range twoSlices.Valuation.Samples {
		if sample.Historical {
			t.Fatalf("Pro historical sample leaked after upgrade cutoff: %+v", twoSlices.Valuation.Samples)
		}
	}

	// Before the first movement, no previous cycle can supply the new estimate.
	nextUltra := start.Add(3 * period)
	readings = append(readings, percentReading("antigravity", "a", "h1", "gemini-weekly", "gemini-weekly", nextUltra, 0, 100, nextUltra.Add(period), period))
	resetWin := openWindow(t, Current(nextUltra.Add(time.Minute), readings, usage, usage), "antigravity", "gemini-weekly")
	if resetWin.Valuation != nil {
		t.Fatalf("reset into a window without measured usage reused an old estimate: %+v", resetWin.Valuation)
	}
}

func TestDowngradeCutsOffPriorUltraCyclesAfterTwoObservations(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	var readings []Reading
	var usage []Usage
	appendCycleSlices(&readings, &usage, "codex", "7d", start, period, 10, 10_000_000, 10_000)
	appendCycleSlices(&readings, &usage, "codex", "7d", start.Add(period), period, 10, 10_000_000, 10_000)
	downStart := start.Add(2 * period)
	appendCycleSlices(&readings, &usage, "codex", "7d", downStart, period, 2, 1_000_000, 1_000)

	window := openWindow(t, Current(downStart.Add(time.Hour), readings, usage, usage), "codex", "7d")
	if window.Valuation == nil || *window.Valuation.FullCostMicros != 20_000_000 || len(window.Valuation.Samples) != 2 {
		t.Fatalf("downgrade did not cut off prior Ultra history: %+v", window.Valuation)
	}
}

func TestSinglePollingJumpUsesCurrentUsageAndTwoRealReadings(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	var readings []Reading
	var usage []Usage
	appendCycleSlices(&readings, &usage, "codex", "7d", start, period, 10, 10_000_000, 10_000)

	// One single reading jumps 0% -> 20% after sleep/off-device spend, creating 4 identical low slices.
	cur := start.Add(period)
	reset := cur.Add(period)
	readings = append(readings,
		percentReading("codex", "a", "h1", "7d", "7d", cur, 0, 100, reset, period),
		percentReading("codex", "a", "h1", "7d", "7d", cur.Add(time.Hour), 20, 80, reset, period),
	)
	usage = append(usage, Usage{
		Provider: "codex", Device: "a", AccountHash: "h1", Model: "gpt-5",
		Start: cur.Add(30 * time.Minute), CostMicros: 4_000_000, Tokens: 4_000,
	})
	window := openWindow(t, Current(cur.Add(2*time.Hour), readings, usage, usage), "codex", "7d")
	if window.Valuation == nil || *window.Valuation.FullCostMicros != 20_000_000 ||
		len(window.Basis.Current.Readings) != 2 || len(window.Basis.Current.Samples) != 4 {
		t.Fatalf("expected a current-only estimate and two actual readings: %+v", window)
	}
}

func TestCurrentWindowRetainsBothLowAndHighSlices(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	var readings []Reading
	var usage []Usage
	appendCycleSlices(&readings, &usage, "codex", "7d", start, period, 10, 10_000_000, 10_000)

	cur := start.Add(period)
	reset := cur.Add(period)
	readings = append(readings, percentReading("codex", "a", "h1", "7d", "7d", cur, 0, 100, reset, period))
	for i, cost := range []int64{2_000_000, 2_000_000, 10_000_000, 10_000_000} {
		at := cur.Add(time.Duration(i+1) * 10 * time.Minute)
		used := float64((i + 1) * percentStep)
		readings = append(readings, percentReading("codex", "a", "h1", "7d", "7d", at, used, 100-used, reset, period))
		usage = append(usage, Usage{Provider: "codex", Device: "a", AccountHash: "h1", Model: "gpt-5", Start: at.Add(-5 * time.Minute), CostMicros: cost, Tokens: cost / 1_000})
	}
	window := openWindow(t, Current(cur.Add(time.Hour), readings, usage, usage), "codex", "7d")
	if window.Valuation == nil || *window.Valuation.FullCostMicros != 120_000_000 || len(window.Valuation.Samples) != 4 {
		t.Fatalf("all four samples should contribute to the current median: %+v", window.Valuation)
	}
}

func TestMildChangeUsesCurrentRateIgnoringPreviousWindowSize(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	var readings []Reading
	var usage []Usage
	appendCycleSlices(&readings, &usage, "codex", "7d", start, period, 10, 10_000_000, 10_000)
	cur := start.Add(period)
	appendCycleSlices(&readings, &usage, "codex", "7d", cur, period, 1, 15_000_000, 15_000)

	window := openWindow(t, Current(cur.Add(2*time.Hour), readings, usage, usage), "codex", "7d")
	if window.Valuation == nil || *window.Valuation.FullCostMicros != 300_000_000 || len(window.Valuation.Samples) != 1 {
		t.Fatalf("a one-segment 1.5x change should use the new window: %+v", window.Valuation)
	}
}

func TestEmptyPreviousCycleDoesNotSkipBackToAnOlderCycle(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 5 * time.Hour
	var readings []Reading
	var usage []Usage
	appendCycleSlices(&readings, &usage, "codex", "5h", start, period, 3, 10_000_000, 10_000)
	// Middle cycle is completely empty (e.g. overnight), current cycle just reset.
	mid := start.Add(period)
	cur := start.Add(2 * period)
	readings = append(readings,
		percentReading("codex", "a", "h1", "5h", "5h", mid, 0, 100, mid.Add(period), period),
		percentReading("codex", "a", "h1", "5h", "5h", cur, 0, 100, cur.Add(period), period),
	)
	window := openWindow(t, Current(cur.Add(time.Minute), readings, usage, usage), "codex", "5h")
	if window.Valuation != nil || window.Basis.Previous == nil || len(window.Basis.Previous.Samples) != 0 ||
		window.Basis.Previous.Readings[0].At != mid {
		t.Fatalf("expected the empty previous cycle to remain visible: %+v", window)
	}
}

func TestModelSwitchUsesNewTokenMixDespiteSameCost(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	var readings []Reading
	var usage []Usage
	// Cycle 0: cheap model (50k tokens / $10 per 5%).
	appendCycleSlices(&readings, &usage, "codex", "7d", start, period, 10, 10_000_000, 50_000)
	// Cycle 1: expensive model (5k tokens / $10 per 5%) - tokens fell 10x, API cost unchanged.
	cur := start.Add(period)
	appendCycleSlices(&readings, &usage, "codex", "7d", cur, period, 2, 10_000_000, 5_000)

	window := openWindow(t, Current(cur.Add(time.Hour), readings, usage, usage), "codex", "7d")
	if window.Valuation == nil || *window.Valuation.FullCostMicros != 200_000_000 ||
		*window.Valuation.FullTokens != 100_000 || len(window.Valuation.Samples) != 2 {
		t.Fatalf("new token mix did not determine the estimate: %+v", window.Valuation)
	}
}

func TestSameWindowKeepsItsSamplesThroughAFeeShift(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	reset := start.Add(period)

	// Subcase A: mid-cycle vendor quota cut ($10 -> $3), with a 15-point cut jump ($0.1/slice) in between.
	var readings []Reading
	var usage []Usage
	readings = append(readings, percentReading("codex", "a", "h1", "7d", "7d", start, 0, 100, reset, period))
	stepIdx := 0
	addStep := func(used float64, cost int64) {
		stepIdx++
		at := start.Add(time.Duration(stepIdx) * 10 * time.Minute)
		readings = append(readings, percentReading("codex", "a", "h1", "7d", "7d", at, used, 100-used, reset, period))
		usage = append(usage, Usage{Provider: "codex", Device: "a", AccountHash: "h1", Model: "gpt-5", Start: at.Add(-5 * time.Minute), CostMicros: cost, Tokens: cost / 1_000})
	}
	for i := 1; i <= 6; i++ {
		addStep(float64(i*5), 10_000_000)
	}
	// Vendor cuts cap: single jump 30% -> 45% with tiny $0.3 spend (3 slices of $0.1 each).
	addStep(45, 300_000)
	// Three independent post-cut readings @ $3/5%.
	addStep(50, 3_000_000)
	addStep(55, 3_000_000)
	addStep(60, 3_000_000)

	cutWin := openWindow(t, Current(start.Add(3*time.Hour), readings, usage, usage), "codex", "7d")
	if cutWin.Valuation == nil || *cutWin.Valuation.FullCostMicros != 130_000_000 ||
		len(cutWin.Valuation.Samples) != 12 || len(cutWin.Basis.Current.Readings) != 11 {
		t.Fatalf("all observed segments and official readings should remain available: %+v", cutWin)
	}

	// A brief change in observed cost leaves all samples in the same official window.
	var pReadings []Reading
	var pUsage []Usage
	pReadings = append(pReadings, percentReading("codex", "a", "h1", "7d", "7d", start, 0, 100, reset, period))
	pStep := 0
	addPromo := func(cost int64) {
		pStep++
		at := start.Add(time.Duration(pStep) * 10 * time.Minute)
		used := float64(pStep * 5)
		pReadings = append(pReadings, percentReading("codex", "a", "h1", "7d", "7d", at, used, 100-used, reset, period))
		pUsage = append(pUsage, Usage{Provider: "codex", Device: "a", AccountHash: "h1", Model: "gpt-5", Start: at.Add(-5 * time.Minute), CostMicros: cost, Tokens: cost / 1_000})
	}
	for i := 0; i < 6; i++ {
		addPromo(10_000_000)
	}
	for i := 0; i < 3; i++ {
		addPromo(22_000_000)
	}
	promoWin := openWindow(t, Current(start.Add(3*time.Hour), pReadings, pUsage, pUsage), "codex", "7d")
	if promoWin.Valuation == nil || *promoWin.Valuation.FullCostMicros != 200_000_000 || len(promoWin.Valuation.Samples) != 9 {
		t.Fatalf("the estimate should use the median of all nine samples: %+v", promoWin.Valuation)
	}
	addPromo(10_000_000)
	addPromo(10_000_000)
	recovered := openWindow(t, Current(start.Add(4*time.Hour), pReadings, pUsage, pUsage), "codex", "7d")
	if recovered.Valuation == nil || *recovered.Valuation.FullCostMicros != 200_000_000 || len(recovered.Valuation.Samples) != 11 {
		t.Fatalf("estimate did not recover after temporary promo ended: %+v", recovered.Valuation)
	}
}

func TestCreditValuationTrimsMidRunRateChange(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	var readings []Reading
	var usage []Usage
	balances := []string{"1000", "990", "980", "970", "960", "950", "940", "930"}
	costs := []int64{10_000_000, 10_000_000, 10_000_000, 10_000_000, 3_000_000, 3_000_000, 3_000_000}
	for i, bal := range balances {
		at := start.Add(time.Duration(i) * 10 * time.Minute)
		readings = append(readings, Reading{
			Provider: "qoder", Device: "mac", AccountHash: "login", WindowID: "credits",
			Label: "积分", At: at, Balance: bal, BalanceUnit: "Credits",
		})
		if i > 0 {
			usage = append(usage, Usage{
				Provider: "qoder", Device: "mac", AccountHash: "login",
				Start: at.Add(-5 * time.Minute), CostMicros: costs[i-1], Tokens: costs[i-1] / 1_000,
			})
		}
	}
	balance := Assign(start.Add(2*time.Hour), readings, usage, usage, nil)[0].Balances[0]
	if balance.Valuation == nil || *balance.Valuation.StepCostMicros != 3_000_000 || len(balance.Valuation.Samples) != 3 {
		t.Fatalf("credit valuation did not trim mid-run rate change: %+v", balance.Valuation)
	}
}

func TestFiveValidObservationsStopLookbackEvenWithMostlyTokenOnly(t *testing.T) {
	start := time.Unix(1_800_000_000, 0).UTC()
	period := 7 * 24 * time.Hour
	var readings []Reading
	var usage []Usage
	// Older cycle has 8 priced observations @ $10/5%.
	appendCycleSlices(&readings, &usage, "codex", "7d", start, period, 8, 10_000_000, 10_000)

	// New cycle has 5 independent valid observations: 1 priced ($10/5%) + 4 token-only (unpriced).
	cur := start.Add(period)
	reset := cur.Add(period)
	readings = append(readings, percentReading("codex", "a", "h1", "7d", "7d", cur, 0, 100, reset, period))
	for i := 1; i <= 5; i++ {
		at := cur.Add(time.Duration(i) * 10 * time.Minute)
		used := float64(i * percentStep)
		readings = append(readings, percentReading("codex", "a", "h1", "7d", "7d", at, used, 100-used, reset, period))
		u := Usage{Provider: "codex", Device: "a", AccountHash: "h1", Model: "gpt-5", Start: at.Add(-5 * time.Minute), Tokens: 12_000}
		if i == 1 {
			u.CostMicros = 12_000_000
		} else {
			u.UnknownCost = 1
		}
		usage = append(usage, u)
	}
	window := openWindow(t, Current(cur.Add(2*time.Hour), readings, usage, usage), "codex", "7d")
	if window.Valuation == nil || len(window.Valuation.Samples) != 5 {
		t.Fatalf("5 valid observations must stop lookback and not pull back 8 older slices: %+v", window.Valuation)
	}
	for _, sample := range window.Valuation.Samples {
		if sample.Historical {
			t.Fatalf("historical sample leaked past 5 independent observations: %+v", window.Valuation.Samples)
		}
	}
}

func TestCreditTrailingRegimeShiftAcceptsValidThresholdWithoutWithinRegime(t *testing.T) {
	// Prefix [10, 10, 10], trailing [20, 100, 100, 10]: 3/4 >= 2x of 10, cut value 20 >= 2x of 10.
	start := time.Unix(1_800_000_000, 0).UTC()
	costs := []int64{10_000_000, 10_000_000, 10_000_000, 20_000_000, 100_000_000, 100_000_000, 10_000_000}
	var cReadings []Reading
	var cUsage []Usage
	cReadings = append(cReadings, Reading{
		Provider: "qoder", Device: "mac", AccountHash: "login", WindowID: "credits",
		Label: "积分", At: start, Balance: "1000", BalanceUnit: "Credits",
	})
	for i, cost := range costs {
		at := start.Add(time.Duration(i+1) * 10 * time.Minute)
		bal := 1000 - (i+1)*10
		cReadings = append(cReadings, Reading{
			Provider: "qoder", Device: "mac", AccountHash: "login", WindowID: "credits",
			Label: "积分", At: at, Balance: strconv.Itoa(bal), BalanceUnit: "Credits",
		})
		cUsage = append(cUsage, Usage{
			Provider: "qoder", Device: "mac", AccountHash: "login",
			Start: at.Add(-5 * time.Minute), CostMicros: cost, Tokens: cost / 1_000,
		})
	}
	balance := Assign(start.Add(3*time.Hour), cReadings, cUsage, cUsage, nil)[0].Balances[0]
	if balance.Valuation == nil || len(balance.Valuation.Samples) != 4 || *balance.Valuation.StepCostMicros != 60_000_000 {
		t.Fatalf("credit trailing regime shift rejected valid cut: %+v", balance.Valuation)
	}
}

func TestPreviousWindowShowsOlderReadingsWithoutIncludingThemInTheEstimate(t *testing.T) {
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	oldSampleStart := now.Add(-26 * 24 * time.Hour)
	oldSampleEnd := oldSampleStart.Add(10 * time.Minute)
	recentZeroDelta := now.Add(-2 * time.Hour)
	curStart := now.Add(-1 * time.Hour)
	oldReset := now.Add(-1 * time.Hour)
	curReset := now.Add(29 * 24 * time.Hour)

	// The previous window's sample and quiet time are both part of its evidence.
	readings := []Reading{
		percentReading("codex", "a", "h1", "monthly", "月度", oldSampleStart, 0, 100, oldReset, 0),
		percentReading("codex", "a", "h1", "monthly", "月度", oldSampleEnd, 5, 95, oldReset, 0),
		percentReading("codex", "a", "h1", "monthly", "月度", recentZeroDelta, 5, 95, oldReset, 0),
		// Current cycle has 1 fresh sample ($12/5%).
		percentReading("codex", "a", "h1", "monthly", "月度", curStart, 0, 100, curReset, 0),
		percentReading("codex", "a", "h1", "monthly", "月度", now.Add(-30*time.Minute), 5, 95, curReset, 0),
	}
	usage := []Usage{
		{Provider: "codex", Device: "a", AccountHash: "h1", Model: "gpt-5", Start: oldSampleStart.Add(5 * time.Minute), CostMicros: 10_000_000, Tokens: 10_000},
		{Provider: "codex", Device: "a", AccountHash: "h1", Model: "gpt-5", Start: curStart.Add(15 * time.Minute), CostMicros: 12_000_000, Tokens: 12_000},
	}
	window := openWindow(t, Current(now, readings, usage, usage), "codex", "monthly")
	if window.Valuation == nil || len(window.Valuation.Samples) != 1 || *window.Valuation.FullCostMicros != 240_000_000 ||
		window.Basis.Previous == nil || len(window.Basis.Previous.Samples) != 1 || len(window.Basis.Previous.Readings) != 3 {
		t.Fatalf("previous measurements should be visible and the estimate should be current: %+v", window)
	}
}
