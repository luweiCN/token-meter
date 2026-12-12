package windowusage

import (
	"math"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	percentStep       = 5
	exhaustedPercent  = 100 - 1e-6
	regimeRatio       = 2.0
	regimeMajorityNum = 3
	regimeMajorityDen = 4
	inCycleMinObs     = 3
)

// MeterSample holds the usage attributed to one complete movement of a meter.
// The endpoints use consumed percent for quotas and remaining units for credits.
type MeterSample struct {
	From          float64            `json:"from"`
	To            float64            `json:"to"`
	FromAt        string             `json:"fromAt,omitempty"`
	ToAt          string             `json:"toAt,omitempty"`
	CostMicros    *int64             `json:"costMicros,omitempty"`
	Tokens        *int64             `json:"tokens,omitempty"`
	CacheHitRate  *float64           `json:"cacheHitRate,omitempty"`
	Models        []WindowModelUsage `json:"models,omitempty"`
	CostExcluded  bool               `json:"costExcluded,omitempty"`
	TokenExcluded bool               `json:"tokenExcluded,omitempty"`
	Historical    bool               `json:"historical,omitempty"`
}

// Valuation holds the typical segment and its projections at the reported
// remainder and, for a subscription window, at 100 percent.
type Valuation struct {
	Step           float64       `json:"step"`
	StepCostMicros *int64        `json:"stepCostMicros,omitempty"`
	StepTokens     *int64        `json:"stepTokens,omitempty"`
	CostMicros     *int64        `json:"costMicros,omitempty"`
	Tokens         *int64        `json:"tokens,omitempty"`
	FullCostMicros *int64        `json:"fullCostMicros,omitempty"`
	FullTokens     *int64        `json:"fullTokens,omitempty"`
	Samples        []MeterSample `json:"samples"`
}

type sampleStats struct {
	median float64
	mean   float64
	count  int
}

func measureSamples(samples []MeterSample, value func(MeterSample) *int64) sampleStats {
	var amounts []int64
	var sum float64
	for _, sample := range samples {
		if n := value(sample); n != nil {
			amounts = append(amounts, *n)
			sum += float64(*n)
		}
	}
	if len(amounts) == 0 {
		return sampleStats{}
	}
	sort.Slice(amounts, func(i, j int) bool { return amounts[i] < amounts[j] })
	mid := float64(amounts[len(amounts)/2])
	if len(amounts)%2 == 0 {
		mid = (mid + float64(amounts[len(amounts)/2-1])) / 2
	}
	return sampleStats{median: mid, mean: sum / float64(len(amounts)), count: len(amounts)}
}

func costsInSamples(samples []MeterSample) sampleStats {
	return measureSamples(samples, costValue)
}

func costValue(sample MeterSample) *int64  { return sample.CostMicros }
func tokenValue(sample MeterSample) *int64 { return sample.Tokens }

type observation struct {
	start int
	end   int
	value float64
}

// extractObservations collapses consecutive slices completed by the same quota
// reading timestamp into one independent observation, so a single polling jump
// across multiple 5-point steps cannot spoof multiple independent confirmations.
func extractObservations(samples []MeterSample, value func(MeterSample) *int64) []observation {
	var out []observation
	for i := 0; i < len(samples); {
		j := i + 1
		if samples[i].ToAt != "" {
			for j < len(samples) && samples[j].ToAt == samples[i].ToAt && samples[j].Historical == samples[i].Historical {
				j++
			}
		}
		stats := measureSamples(samples[i:j], value)
		if stats.count > 0 {
			out = append(out, observation{start: i, end: j, value: stats.median})
		}
		i = j
	}
	return out
}

func medianObservations(obs []observation) float64 {
	values := make([]float64, len(obs))
	for i, item := range obs {
		values[i] = item.value
	}
	return median(values)
}

func median(values []float64) float64 {
	if len(values) == 0 {
		return 0
	}
	sort.Float64s(values)
	mid := values[len(values)/2]
	if len(values)%2 == 0 {
		mid = (mid + values[len(values)/2-1]) / 2
	}
	return mid
}

func obsOnSide(value, baseline float64, dir int) bool {
	if dir > 0 {
		return value >= baseline*regimeRatio
	}
	if dir < 0 {
		return value <= baseline/regimeRatio
	}
	return false
}

// shiftedDirection returns +1 (upward), -1 (downward), or 0 when obs has at
// least minObs independent observations whose median and >= 75% of observations
// sit on the same >= 2x / <= 0.5x side of baseline.
func shiftedDirection(obs []observation, baseline float64, minObs int) int {
	if len(obs) < minObs || baseline <= 0 {
		return 0
	}
	med := medianObservations(obs)
	if med <= 0 {
		return 0
	}
	dir := 0
	switch {
	case med >= baseline*regimeRatio:
		dir = 1
	case med <= baseline/regimeRatio:
		dir = -1
	default:
		return 0
	}
	shifted := 0
	for _, item := range obs {
		if obsOnSide(item.value, baseline, dir) {
			shifted++
		}
	}
	if shifted < minObs || shifted*regimeMajorityDen < len(obs)*regimeMajorityNum {
		return 0
	}
	return dir
}

func withinRegime(value, median float64) bool {
	return median > 0 && value > median/regimeRatio && value < median*regimeRatio
}

// trimTrailingRegimeShift drops older samples before a sustained mid-cycle
// quota rate change (>= 3 independent trailing observations shifted >= 2x or
// <= 0.5x relative to the earlier baseline).
func trimTrailingRegimeShift(samples []MeterSample) []MeterSample {
	obs := extractObservations(samples, costValue)
	if len(obs) == 0 {
		obs = extractObservations(samples, tokenValue)
	}
	if len(obs) <= inCycleMinObs {
		return samples
	}
	bestCut := -1
	bestDir := 0
	fallbackCut := -1
	var regimeMed float64
	for cut := len(obs) - inCycleMinObs; cut >= 1; cut-- {
		prefixMed := medianObservations(obs[:cut])
		dir := shiftedDirection(obs[cut:], prefixMed, inCycleMinObs)
		if dir == 0 || !obsOnSide(obs[cut].value, prefixMed, dir) {
			continue
		}
		if fallbackCut < 0 {
			fallbackCut = cut
		}
		suffixMed := medianObservations(obs[cut:])
		if withinRegime(obs[cut].value, suffixMed) {
			bestCut = cut
			bestDir = dir
			regimeMed = suffixMed
			break
		}
	}
	if bestCut < 0 {
		if fallbackCut < 0 {
			return samples
		}
		return samples[obs[fallbackCut].start:]
	}
	for cut := bestCut - 1; cut >= 1; cut-- {
		prefixMed := medianObservations(obs[:cut])
		if obsOnSide(obs[cut].value, prefixMed, bestDir) &&
			withinRegime(obs[cut].value, regimeMed) &&
			shiftedDirection(obs[cut:], prefixMed, inCycleMinObs) == bestDir {
			bestCut = cut
			regimeMed = medianObservations(obs[cut:])
			continue
		}
		break
	}
	return samples[obs[bestCut].start:]
}

func typicalSegment(samples []MeterSample, metric func(*MeterSample) (*int64, *bool)) sampleStats {
	value := func(sample MeterSample) *int64 {
		amount, excluded := metric(&sample)
		if *excluded {
			return nil
		}
		return amount
	}
	stats := measureSamples(samples, value)
	if stats.count < 5 {
		return stats
	}
	var deviations []float64
	for _, sample := range samples {
		if amount := value(sample); amount != nil {
			deviations = append(deviations, math.Abs(math.Log(float64(*amount)/stats.median)))
		}
	}
	sort.Float64s(deviations)
	distance := (deviations[len(deviations)/2] + deviations[(len(deviations)-1)/2]) / 2
	// Log ratios treat half and double equally. In a variable sample set,
	// the median absolute deviation widens the cutoff rather than rejecting a tail.
	cutoff := max(math.Log(2), 4*1.4826*distance)
	for i := range samples {
		amount, excluded := metric(&samples[i])
		if amount != nil && math.Abs(math.Log(float64(*amount)/stats.median)) >= cutoff {
			*excluded = true
		}
	}
	return measureSamples(samples, value)
}

func estimateValue(step, remaining float64, samples []MeterSample, percent bool) *Valuation {
	if len(samples) == 0 {
		return nil
	}
	costs, tokens := costsInSamples(samples), measureSamples(samples, tokenValue)
	if !percent {
		costs = typicalSegment(samples, func(sample *MeterSample) (*int64, *bool) {
			return sample.CostMicros, &sample.CostExcluded
		})
		tokens = typicalSegment(samples, func(sample *MeterSample) (*int64, *bool) {
			return sample.Tokens, &sample.TokenExcluded
		})
	}
	if costs.count == 0 && tokens.count == 0 {
		return nil
	}
	result := &Valuation{Step: step, Samples: samples}
	if costs.count > 0 {
		result.StepCostMicros = roundedCount(costs.median)
		result.CostMicros = roundedCount(costs.median * remaining / step)
		if percent {
			result.FullCostMicros = roundedCount(costs.median * 100 / step)
		}
	}
	if tokens.count > 0 {
		result.StepTokens = roundedCount(tokens.median)
		result.Tokens = roundedCount(tokens.median * remaining / step)
		if percent {
			result.FullTokens = roundedCount(tokens.median * 100 / step)
		}
	}
	return result
}

func completePercentageSamples(samples []MeterSample) []MeterSample {
	if n := len(samples); n > 0 && samples[n-1].To-samples[n-1].From < percentStep-1e-6 {
		return samples[:n-1]
	}
	return samples
}

func currentWindowValuation(remaining float64, samples []MeterSample) *Valuation {
	complete := completePercentageSamples(samples)
	if value := estimateValue(percentStep, remaining, complete, true); value != nil {
		return value
	}
	if len(complete) < len(samples) {
		tail := samples[len(complete)]
		if span := tail.To - tail.From; span >= minSpan-1e-6 {
			return estimateValue(span, remaining, samples[len(complete):], true)
		}
	}
	return nil
}

func roundedCount(value float64) *int64 {
	if math.IsNaN(value) || value < 0 || value >= float64(math.MaxInt64) {
		return nil
	}
	rounded := int64(math.Round(value))
	return &rounded
}

func pricedValue(value float64) *int64 {
	if value < 1 {
		return nil
	}
	return roundedCount(value)
}

func sortReadings(readings []Reading) {
	sort.SliceStable(readings, func(i, j int) bool {
		if !readings[i].At.Equal(readings[j].At) {
			return readings[i].At.Before(readings[j].At)
		}
		return readings[i].Device < readings[j].Device
	})
}

func percentageSamples(readings []Reading, usage []Usage) []MeterSample {
	series := make([]Reading, 0, len(readings))
	for _, reading := range readings {
		if reading.HasPercent {
			series = append(series, reading)
		}
	}
	sortReadings(series)
	return meterSamples(series, usage, percentStep, true)
}

func movementReadings(readings []Reading, percent bool) []Reading {
	points := []Reading{readings[0]}
	baseline := 0
	for _, next := range readings[1:] {
		prev := points[len(points)-1]
		if next.Used <= prev.Used {
			if percent && next.Device == prev.Device && next.Used < prev.Used-0.5 && startsNewWindow(prev, next) {
				baseline = len(points)
				points = append(points, next)
			}
			continue
		}
		// Usage has one timestamp per five-minute bucket. Combine meter
		// movements in that bucket before attributing its usage.
		if len(points)-1 > baseline && bucketUnix(next.At) == bucketUnix(prev.At) &&
			(!percent || !prev.At.Equal(prev.At.Truncate(usageBucket))) {
			points[len(points)-1] = next
		} else {
			points = append(points, next)
		}
	}
	return points
}

// meterSamples assigns an interval's usage proportionally within that
// observation interval. An earlier partial segment keeps its own usage when
// the next reading completes it. Buckets are assigned once.
func meterSamples(readings []Reading, usage []Usage, step float64, percent bool) []MeterSample {
	if len(readings) < 2 || step <= 0 {
		return nil
	}
	points := movementReadings(readings, percent)
	var samples []MeterSample
	cursor := points[0]
	sampleStart := cursor.Used
	sampleStartAt := cursor.At
	epsilon := step * 1e-9
	var progress, cost, tokens float64
	var unpriced, pricedZero, missingTokens bool
	var sampleCacheRead, samplePrompt float64
	sampleModels := make(map[string]weightedModelUsage)
	resetSample := func() {
		progress, cost, tokens = 0, 0, 0
		unpriced, pricedZero, missingTokens = false, false, false
		sampleCacheRead, samplePrompt = 0, 0
		clear(sampleModels)
	}
	appendSample := func(end float64) {
		sample := MeterSample{
			From: sampleStart, To: end, Tokens: pricedValue(tokens),
			FromAt: sampleStartAt.UTC().Format(time.RFC3339), ToAt: cursor.At.UTC().Format(time.RFC3339),
		}
		if percent && missingTokens {
			sample.Tokens = nil
		}
		if !unpriced {
			sample.CostMicros = pricedValue(cost)
			if percent && pricedZero && cost == 0 {
				sample.CostMicros = roundedCount(0)
			}
		}
		if percent || sample.CostMicros != nil || sample.Tokens != nil {
			sample.CacheHitRate = sampleCacheRate(sampleCacheRead, samplePrompt)
			sample.Models = sampleModelRows(sampleModels)
			samples = append(samples, sample)
		}
		resetSample()
	}

	for _, next := range points[1:] {
		if next.Used < cursor.Used {
			cursor, sampleStart, sampleStartAt = next, next.Used, next.At
			resetSample()
			continue
		}
		from := cursor.At
		if percent && cursor.Used == 0 {
			// With a full first reading, cycleUsage has already checked
			// whether the entire opening bucket is within this cycle.
			from = from.Truncate(usageBucket)
		}
		charges := usageBetween(from, next.At, usage, percent, readings[0].Provider)
		delta := next.Used - cursor.Used
		cursor = next
		for left := delta; left > epsilon; {
			take := math.Min(left, step-progress)
			share := take / delta
			cost += float64(charges.cost) * share
			tokens += float64(charges.tokens) * share
			sampleCacheRead += float64(charges.cacheRead) * share
			samplePrompt += float64(charges.prompt) * share
			for model, measured := range charges.models {
				weighted := sampleModels[model]
				weighted.tokens += float64(measured.tokens) * share
				weighted.cost += float64(measured.cost) * share
				weighted.unknownCost += float64(measured.unknownCost) * share
				weighted.cacheRead += float64(measured.cacheRead) * share
				weighted.prompt += float64(measured.prompt) * share
				sampleModels[model] = weighted
			}
			unpriced = unpriced || charges.unpriced
			pricedZero = pricedZero || charges.pricedZero
			missingTokens = missingTokens || charges.missingTokens
			progress += take
			left -= take
			if progress < step-epsilon {
				continue
			}
			appendSample(sampleStart + step)
			sampleStart += step
			sampleStartAt = next.At
		}
	}
	if percent && progress > epsilon {
		appendSample(sampleStart + progress)
	}
	return samples
}

type weightedModelUsage struct {
	tokens, cost, unknownCost, cacheRead, prompt float64
}

func sampleModelRows(models map[string]weightedModelUsage) []WindowModelUsage {
	var rows []WindowModelUsage
	for model, totals := range models {
		row := WindowModelUsage{
			Model: model, Tokens: int64(math.Round(totals.tokens)), CostMicros: int64(math.Round(totals.cost)),
		}
		if row.Tokens <= 0 && row.CostMicros <= 0 && totals.unknownCost == 0 {
			continue
		}
		if totals.unknownCost > 0 {
			row.UnknownCost = max(1, int64(math.Round(totals.unknownCost)))
		}
		row.CacheHitRate = sampleCacheRate(totals.cacheRead, totals.prompt)
		rows = append(rows, row)
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Tokens != rows[j].Tokens {
			return rows[i].Tokens > rows[j].Tokens
		}
		return rows[i].Model < rows[j].Model
	})
	return rows
}

func sampleCacheRate(cacheRead, prompt float64) *float64 {
	if prompt <= 0 {
		return nil
	}
	hit := min(1, max(0, cacheRead/prompt))
	return &hit
}

type measuredUsage struct {
	cost, tokens, cacheRead, prompt     int64
	unpriced, pricedZero, missingTokens bool
	models                              map[string]measuredModelUsage
}

type measuredModelUsage struct {
	tokens, cost, unknownCost, cacheRead, prompt int64
}

// The sample provider opts in to model attribution. Spent worth needs only the totals.
func usageBetween(prev, next time.Time, usage []Usage, percent bool, sampleProvider ...string) measuredUsage {
	start, end := bucketUnix(prev), bucketUnix(next)
	var found measuredUsage
	for _, row := range usage {
		if row.Daily {
			continue
		}
		if percent {
			// The bucket starting exactly at an observation belongs to the
			// following interval. A bucket crossing it belongs to neither.
			if row.Start.Before(prev) || row.Start.Add(usageBucket).After(next) {
				continue
			}
		} else if sec := row.Start.Unix(); sec <= start || sec > end {
			continue
		}
		found.cost += row.CostMicros
		found.tokens += row.Tokens
		found.unpriced = found.unpriced || row.UnknownCost > 0 || (row.Tokens > 0 && row.CostMicros <= 0 && !row.PricedZero)
		found.pricedZero = found.pricedZero || row.PricedZero
		found.missingTokens = found.missingTokens || (row.Tokens == 0 && row.CostMicros > 0)
		if len(sampleProvider) == 0 {
			continue
		}
		provider := sampleProvider[0]
		if provider == "" {
			provider = row.Provider
		}
		model := usageModelName(provider, row.Model)
		if model == "" {
			model = "unknown"
		}
		if found.models == nil {
			found.models = make(map[string]measuredModelUsage)
		}
		prompt := row.tokenMix().PromptTotal()
		found.cacheRead += row.CacheRead
		found.prompt += prompt
		totals := found.models[model]
		totals.tokens += row.Tokens
		totals.cost += row.CostMicros
		totals.unknownCost += row.UnknownCost
		totals.cacheRead += row.CacheRead
		totals.prompt += prompt
		found.models[model] = totals
	}
	return found
}

// IsCreditUnit reports whether a provider amount unit represents consumable
// credits or points rather than currency or request counts.
func IsCreditUnit(unit string) bool {
	switch strings.ToLower(strings.TrimSpace(unit)) {
	case "credits", "credit", "points", "point", "积分":
		return true
	default:
		return false
	}
}

func isCreditBalance(reading Reading) bool {
	if IsCreditUnit(reading.BalanceUnit) {
		return true
	}
	return strings.TrimSpace(reading.BalanceUnit) == "" && reading.Provider == "codex" && reading.WindowID == "wallet"
}

func creditAmount(raw string) (float64, bool) {
	amount, err := strconv.ParseFloat(strings.ReplaceAll(strings.TrimSpace(raw), ",", ""), 64)
	return amount, err == nil && amount >= 0 && !math.IsInf(amount, 0)
}

func creditValuation(latest Reading, history, accountReadings []Reading, usage []Usage) *Valuation {
	amount, ok := creditAmount(latest.Balance)
	if !ok || amount <= 0 {
		return nil
	}
	paid := map[int64]bool{}
	gate := latest.Provider == "codex" && latest.WindowID == "wallet"
	if gate {
		for _, r := range accountReadings {
			if r.Device == latest.Device && r.HasPercent && r.Used >= exhaustedPercent &&
				(r.WindowID == "codex-primary" || r.WindowID == "codex-secondary") {
				paid[r.At.Unix()] = true
			}
		}
	}

	sortReadings(history)
	var runs [][]Reading
	var series []Reading
	closeRun := func() {
		if len(series) > 1 {
			runs = append(runs, series)
		}
		series = nil
	}
	for _, r := range history {
		if r.Device != latest.Device {
			continue
		}
		value, valid := creditAmount(r.Balance)
		if !valid || (gate && !paid[r.At.Unix()]) {
			closeRun()
			continue
		}
		r.Used = -value
		if len(series) > 0 && r.Used < series[len(series)-1].Used {
			closeRun()
		}
		series = append(series, r)
	}
	closeRun()

	for i := len(runs) - 1; i >= 0; i-- {
		run := runs[i]
		last := run[len(run)-1]
		step := creditStep(-run[0].Used, last.Used-run[0].Used)
		samples := meterSamples(run, usage, step, false)
		for j := range samples {
			samples[j].From = -samples[j].From
			samples[j].To = -samples[j].To
		}
		samples = trimTrailingRegimeShift(samples)
		if estimate := estimateValue(step, amount, samples, false); estimate != nil {
			return estimate
		}
	}
	return nil
}

// Select a 1/2/5 step near one hundredth of the observed balance, bounded by
// actual consumption so small but observed changes are still usable.
func creditStep(balance, consumed float64) float64 {
	target := math.Min(balance/100, consumed)
	if target <= 0 || math.IsNaN(target) || math.IsInf(target, 0) {
		return 0
	}
	base := math.Pow(10, math.Floor(math.Log10(target)))
	switch {
	case target >= base*5:
		return base * 5
	case target >= base*2:
		return base * 2
	default:
		return base
	}
}
