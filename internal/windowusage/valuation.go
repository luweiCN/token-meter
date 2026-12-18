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
	Issues        []Issue            `json:"issues,omitempty"`
}

// Valuation holds the typical segment and its projections at the reported
// remainder and, for a subscription window, at 100 percent.
type Valuation struct {
	Step              float64            `json:"step"`
	StepCostMicros    *int64             `json:"stepCostMicros,omitempty"`
	StepTokens        *int64             `json:"stepTokens,omitempty"`
	CostMicros        *int64             `json:"costMicros,omitempty"`
	Tokens            *int64             `json:"tokens,omitempty"`
	FullCostMicros    *int64             `json:"fullCostMicros,omitempty"`
	FullTokens        *int64             `json:"fullTokens,omitempty"`
	Samples           []MeterSample      `json:"samples"`
	SegmentComparison *SegmentComparison `json:"segmentComparison,omitempty"`
	costSample        *MeterSample
	tokenSample       *MeterSample
}

type SegmentComparison struct {
	PreviousFullCostMicros int64   `json:"previousFullCostMicros"`
	DeltaPercent           float64 `json:"deltaPercent"`
}

func (v Valuation) sampleRange() (from, through string) {
	for _, s := range []*MeterSample{v.costSample, v.tokenSample} {
		if s != nil {
			if from == "" || s.FromAt < from {
				from = s.FromAt
			}
			through = max(through, s.ToAt)
		}
	}
	return from, through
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
	return independentSampleStats(samples, percentageCost)
}

func costValue(sample MeterSample) *int64  { return sample.CostMicros }
func tokenValue(sample MeterSample) *int64 { return sample.Tokens }

func percentageCost(sample MeterSample) *int64 {
	if sample.CostExcluded {
		return nil
	}
	return sample.CostMicros
}

func percentageTokens(sample MeterSample) *int64 {
	if sample.TokenExcluded {
		return nil
	}
	return sample.Tokens
}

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
		j := observationEnd(samples, i)
		stats := measureSamples(samples[i:j], value)
		if stats.count > 0 {
			out = append(out, observation{start: i, end: j, value: stats.median})
		}
		i = j
	}
	return out
}

func observationEnd(samples []MeterSample, i int) int {
	j := i + 1
	if samples[i].ToAt != "" {
		for j < len(samples) && samples[j].ToAt == samples[i].ToAt && samples[j].Historical == samples[i].Historical {
			j++
		}
	}
	return j
}

func independentSampleStats(samples []MeterSample, value func(MeterSample) *int64) sampleStats {
	observations := extractObservations(samples, value)
	if len(observations) == 0 {
		return sampleStats{}
	}
	var sum float64
	for _, item := range observations {
		sum += item.value
	}
	return sampleStats{
		median: medianObservations(observations),
		mean:   sum / float64(len(observations)),
		count:  len(observations),
	}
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
	if percent {
		return currentWindowValuation(remaining, samples)
	}
	if len(samples) == 0 {
		return nil
	}
	costs := typicalSegment(samples, func(sample *MeterSample) (*int64, *bool) {
		return sample.CostMicros, &sample.CostExcluded
	})
	tokens := typicalSegment(samples, func(sample *MeterSample) (*int64, *bool) {
		return sample.Tokens, &sample.TokenExcluded
	})
	if costs.count == 0 && tokens.count == 0 {
		return nil
	}
	result := &Valuation{Step: step, Samples: samples}
	if costs.count > 0 {
		result.StepCostMicros = roundedCount(costs.median)
		result.CostMicros = roundedCount(costs.median * remaining / step)
	}
	if tokens.count > 0 {
		result.StepTokens = roundedCount(tokens.median)
		result.Tokens = roundedCount(tokens.median * remaining / step)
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
	step := float64(percentStep)
	eligible := complete
	if len(complete) == 0 && len(samples) == 1 {
		step = samples[0].To - samples[0].From
		if step >= minSpan-1e-6 {
			eligible = samples
		}
	}
	value := &Valuation{Step: step, Samples: samples}
	compared := false
	for i := len(eligible) - 1; i >= 0; i-- {
		sample := &eligible[i]
		if tokens := percentageTokens(*sample); tokens != nil && value.tokenSample == nil {
			value.tokenSample, value.StepTokens = sample, tokens
			value.Tokens = roundedCount(float64(*tokens) * remaining / step)
			value.FullTokens = roundedCount(float64(*tokens) * 100 / step)
		}
		if cost := percentageCost(*sample); cost != nil {
			if value.costSample == nil {
				value.costSample, value.StepCostMicros = sample, cost
				value.CostMicros = roundedCount(float64(*cost) * remaining / step)
				value.FullCostMicros = roundedCount(float64(*cost) * 100 / step)
			} else if !compared && sample.ToAt != value.costSample.ToAt && len(complete) > 0 {
				compared = true
				if previous := roundedCount(float64(*cost) * 100 / step); value.FullCostMicros != nil && previous != nil && *previous > 0 {
					value.SegmentComparison = &SegmentComparison{
						PreviousFullCostMicros: *previous,
						DeltaPercent:           100 * (float64(*value.StepCostMicros)/float64(*cost) - 1),
					}
				}
			}
		}
	}
	if value.costSample == nil && value.tokenSample == nil {
		return nil
	}
	return value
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

func percentageSamples(readings []Reading, usage []Usage, issues ...UsageIssue) []MeterSample {
	series := make([]Reading, 0, len(readings))
	for _, reading := range readings {
		if reading.HasPercent {
			series = append(series, reading)
		}
	}
	sortReadings(series)
	return meterSamples(series, usage, percentStep, true, issues...)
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
	last := readings[len(readings)-1]
	prev := points[len(points)-1]
	if percent && len(points) > 1 && last.Used == prev.Used && last.At.After(prev.At) {
		// A later unchanged reading can close the last usage bucket. The
		// portion after the last advance is outside any measured segment.
		points = append(points, last)
	}
	return points
}

// meterSamples assigns an interval's usage proportionally within that
// observation interval. An earlier partial segment keeps its own usage when
// the next reading completes it. Buckets are assigned once.
func meterSamples(readings []Reading, usage []Usage, step float64, percent bool, issues ...UsageIssue) []MeterSample {
	if len(readings) < 2 || step <= 0 {
		return nil
	}
	points := movementReadings(readings, percent)
	runs := splitMovementRuns(points)
	acc := sampleAccumulator{step: step, epsilon: step * 1e-9}
	var samples []MeterSample
	var prevRunEnd time.Time
	hasPrevRun := false
	for rIdx, run := range runs {
		if len(run) < 2 {
			prevRunEnd = run[len(run)-1].At
			hasPrevRun = true
			continue
		}
		acc.startRun(run[0])
		if !percent {
			for _, next := range run[1:] {
				charges := measuredToInterval(usageBetween(acc.cursor.At, next.At, usage, false, readings[0].Provider))
				acc.advance(next, charges, func(p pendingSample) {
					if sample, ok := creditSampleFromPending(p); ok {
						samples = append(samples, sample)
					}
				})
			}
			prevRunEnd = run[len(run)-1].At
			hasPrevRun = true
			continue
		}
		runStart := run[0].At
		if run[0].Used == 0 {
			// With a full first reading, cycleUsage has already checked
			// whether the entire opening bucket is within this cycle.
			runStart = runStart.Truncate(usageBucket)
		}
		if hasPrevRun && runStart.Before(prevRunEnd) {
			runStart = prevRunEnd
		}
		intervals, runTotals := allocateRunUsage(run, runStart, usage, readings[0].Provider, issues)
		var pending []pendingSample
		allIntervalsEmitted := true
		for i, next := range run[1:] {
			charges := intervals[i]
			if acc.progress+next.Used-acc.cursor.Used >= 2*step-acc.epsilon {
				// Mark every contribution of this jump, including a partial
				// segment which a later independent reading may finish.
				charges.issues = addIssues(charges.issues, IssueMultiStep)
			}
			if !acc.advance(next, charges, func(p pendingSample) {
				pending = append(pending, p)
			}) {
				allIntervalsEmitted = false
			}
		}
		prevRunEnd = run[len(run)-1].At
		hasPrevRun = true
		if acc.progress > acc.epsilon {
			if rIdx == len(runs)-1 {
				pending = append(pending, acc.takeSnapshot(acc.sampleStart+acc.progress))
			} else {
				allIntervalsEmitted = false
			}
		}
		samples = append(samples, finalizePercentSamples(pending, runTotals, allIntervalsEmitted)...)
	}
	return samples
}

type sampleAccumulator struct {
	step          float64
	epsilon       float64
	cursor        Reading
	sampleStart   float64
	sampleStartAt time.Time
	progress      float64
	cost          float64
	tokens        float64
	unpriced      bool
	pricedZero    bool
	missingTokens bool
	cacheRead     float64
	prompt        float64
	models        map[string]weightedModelUsage
	issues        []Issue
}

type pendingSample struct {
	from, to          float64
	fromAt, toAt      time.Time
	cost, tokens      float64
	cacheRead, prompt float64
	unpriced          bool
	pricedZero        bool
	missingTokens     bool
	models            map[string]weightedModelUsage
	issues            []Issue
}

func (acc *sampleAccumulator) startRun(first Reading) {
	acc.cursor = first
	acc.sampleStart = first.Used
	acc.sampleStartAt = first.At
	acc.reset()
}

func (acc *sampleAccumulator) reset() {
	acc.progress, acc.cost, acc.tokens = 0, 0, 0
	acc.unpriced, acc.pricedZero, acc.missingTokens = false, false, false
	acc.cacheRead, acc.prompt = 0, 0
	acc.models = nil
	acc.issues = nil
}

func (acc *sampleAccumulator) takeSnapshot(end float64) pendingSample {
	snapshot := pendingSample{
		from:          acc.sampleStart,
		to:            end,
		fromAt:        acc.sampleStartAt,
		toAt:          acc.cursor.At,
		cost:          acc.cost,
		tokens:        acc.tokens,
		cacheRead:     acc.cacheRead,
		prompt:        acc.prompt,
		unpriced:      acc.unpriced,
		pricedZero:    acc.pricedZero,
		missingTokens: acc.missingTokens,
		models:        acc.models,
		issues:        acc.issues,
	}
	acc.reset()
	return snapshot
}

func (acc *sampleAccumulator) advance(next Reading, charges intervalUsage, emit func(pendingSample)) bool {
	delta := next.Used - acc.cursor.Used
	acc.cursor = next
	if delta <= acc.epsilon {
		return false
	}
	for left := delta; left > acc.epsilon; {
		take := math.Min(left, acc.step-acc.progress)
		share := take / delta
		acc.cost += charges.cost * share
		acc.tokens += charges.tokens * share
		acc.cacheRead += charges.cacheRead * share
		acc.prompt += charges.prompt * share
		if len(charges.models) > 0 {
			if acc.models == nil {
				acc.models = make(map[string]weightedModelUsage, len(charges.models))
			}
			for model, measured := range charges.models {
				weighted := acc.models[model]
				weighted.tokens += measured.tokens * share
				weighted.cost += measured.cost * share
				weighted.unknownCost += measured.unknownCost * share
				weighted.cacheRead += measured.cacheRead * share
				weighted.prompt += measured.prompt * share
				acc.models[model] = weighted
			}
		}
		acc.unpriced = acc.unpriced || charges.unpriced
		acc.pricedZero = acc.pricedZero || charges.pricedZero
		acc.missingTokens = acc.missingTokens || charges.missingTokens
		acc.issues = addIssues(acc.issues, charges.issues...)
		acc.progress += take
		left -= take
		if acc.progress < acc.step-acc.epsilon {
			continue
		}
		emit(acc.takeSnapshot(acc.sampleStart + acc.step))
		acc.sampleStart += acc.step
		acc.sampleStartAt = next.At
	}
	return true
}

func creditSampleFromPending(p pendingSample) (MeterSample, bool) {
	sample := MeterSample{
		From:   p.from,
		To:     p.to,
		Tokens: pricedValue(p.tokens),
		FromAt: p.fromAt.UTC().Format(time.RFC3339),
		ToAt:   p.toAt.UTC().Format(time.RFC3339),
	}
	if !p.unpriced {
		sample.CostMicros = pricedValue(p.cost)
	}
	if sample.CostMicros == nil && sample.Tokens == nil {
		return MeterSample{}, false
	}
	sample.CacheHitRate = sampleCacheRate(p.cacheRead, p.prompt)
	sample.Models = sampleModelRows(p.models)
	return sample, true
}

type modelTotals struct {
	tokens, cost int64
}

type modelRounding struct {
	tokensExact float64
	tokensAlloc int64
	costExact   float64
	costAlloc   int64
}

// finalizePercentSamples turns fractional per-model shares into integer counts
// using per-model cumulative rounding so complete and trailing segments sum to
// the exact integer totals of the run and each segment's total matches its
// model breakdown.
func finalizePercentSamples(pending []pendingSample, runTotals map[string]modelTotals, completeRun bool) []MeterSample {
	if len(pending) == 0 {
		return nil
	}
	var lastTokIdx, lastCostIdx map[string]int
	if completeRun {
		lastTokIdx = make(map[string]int, len(runTotals))
		lastCostIdx = make(map[string]int, len(runTotals))
		for i, p := range pending {
			for model, totals := range p.models {
				if totals.tokens > 0 {
					lastTokIdx[model] = i
				}
				if totals.cost > 0 {
					lastCostIdx[model] = i
				}
			}
		}
	}
	rounding := make(map[string]modelRounding, len(runTotals))
	samples := make([]MeterSample, 0, len(pending))
	for i, p := range pending {
		var sampleTokens, sampleCost int64
		var rows []WindowModelUsage
		for model, totals := range p.models {
			state := rounding[model]
			tokInt := allocateModelMetric(totals.tokens, &state.tokensExact, &state.tokensAlloc,
				runTotals[model].tokens, completeRun, lastTokIdx, model, i)
			costInt := allocateModelMetric(totals.cost, &state.costExact, &state.costAlloc,
				runTotals[model].cost, completeRun, lastCostIdx, model, i)
			rounding[model] = state
			sampleTokens += tokInt
			sampleCost += costInt
			if tokInt <= 0 && costInt <= 0 && totals.unknownCost == 0 {
				continue
			}
			row := WindowModelUsage{Model: model, Tokens: tokInt, CostMicros: costInt}
			if totals.unknownCost > 0 {
				row.UnknownCost = max(1, int64(math.Round(totals.unknownCost)))
			}
			row.CacheHitRate = sampleCacheRate(totals.cacheRead, totals.prompt)
			rows = append(rows, row)
		}
		sortModelRows(rows)
		sample := MeterSample{
			From:   p.from,
			To:     p.to,
			FromAt: p.fromAt.UTC().Format(time.RFC3339),
			ToAt:   p.toAt.UTC().Format(time.RFC3339),
			Models: rows,
		}
		if sampleTokens > 0 {
			t := sampleTokens
			sample.Tokens = &t
		}
		if sampleCost > 0 || p.pricedZero {
			sample.CostMicros = &sampleCost
		}
		for _, issue := range p.issues {
			sample.addIssue(issue)
		}
		if p.unpriced {
			sample.addIssue(IssueMissingPrice)
		}
		if p.missingTokens {
			sample.Issues = addIssues(sample.Issues, IssueMissingUsage)
			sample.TokenExcluded = true
		}
		if sample.Tokens == nil && sample.CostMicros == nil && len(sample.Issues) == 0 {
			sample.addIssue(IssueMissingUsage)
		}
		if sample.Tokens != nil || sample.CostMicros != nil || len(sample.Models) > 0 {
			sample.CacheHitRate = sampleCacheRate(p.cacheRead, p.prompt)
		}
		samples = append(samples, sample)
	}
	return samples
}

func allocateModelMetric(
	share float64,
	exact *float64,
	allocated *int64,
	total int64,
	completeRun bool,
	lastIdx map[string]int,
	model string,
	index int,
) int64 {
	if share <= 0 {
		return 0
	}
	*exact += share
	var target int64
	if completeRun && lastIdx[model] == index {
		target = total
	} else {
		target = int64(math.Round(*exact))
		if completeRun && target > total {
			target = total
		}
	}
	if target <= *allocated {
		return 0
	}
	delta := target - *allocated
	*allocated = target
	return delta
}

func measuredToInterval(measured measuredUsage) intervalUsage {
	out := intervalUsage{
		cost:          float64(measured.cost),
		tokens:        float64(measured.tokens),
		cacheRead:     float64(measured.cacheRead),
		prompt:        float64(measured.prompt),
		unpriced:      measured.unpriced,
		pricedZero:    measured.pricedZero,
		missingTokens: measured.missingTokens,
	}
	if len(measured.models) > 0 {
		out.models = make(map[string]weightedModelUsage, len(measured.models))
		for model, m := range measured.models {
			out.models[model] = weightedModelUsage{
				tokens:      float64(m.tokens),
				cost:        float64(m.cost),
				unknownCost: float64(m.unknownCost),
				cacheRead:   float64(m.cacheRead),
				prompt:      float64(m.prompt),
			}
		}
	}
	return out
}

func splitMovementRuns(points []Reading) [][]Reading {
	var runs [][]Reading
	start := 0
	for i := 1; i < len(points); i++ {
		if points[i].Used < points[i-1].Used {
			runs = append(runs, points[start:i])
			start = i
		}
	}
	runs = append(runs, points[start:])
	return runs
}

type intervalUsage struct {
	cost, tokens, cacheRead, prompt     float64
	unpriced, pricedZero, missingTokens bool
	models                              map[string]weightedModelUsage
	issues                              []Issue
}

// allocateRunUsage distributes each five-minute bucket that lies completely
// inside [runStart, run[last].At] across the contiguous reading intervals of
// the run in proportion to time overlap. Outer boundaries stay strict, while
// buckets crossing internal reading timestamps are conserved and allocated once.
func allocateRunUsage(run []Reading, runStart time.Time, usage []Usage, sampleProvider string, issues []UsageIssue) ([]intervalUsage, map[string]modelTotals) {
	k := len(run) - 1
	intervals := make([]intervalUsage, k)
	bounds := make([]time.Time, len(run))
	bounds[0] = runStart
	for i := 1; i < len(run); i++ {
		bounds[i] = run[i].At
	}
	mark := func(issue UsageIssue) {
		first := sort.Search(k, func(i int) bool { return issue.From.IsZero() || bounds[i+1].After(issue.From) })
		for i := first; i < k && issue.overlaps(bounds[i], bounds[i+1]); i++ {
			if issue.TokenOnly {
				intervals[i].missingTokens = true
			} else {
				intervals[i].issues = addIssues(intervals[i].issues, issue.Kind)
			}
		}
	}
	for _, issue := range issues {
		mark(issue)
	}
	var runTotals map[string]modelTotals
	for _, row := range usage {
		if row.Daily {
			continue
		}
		bStart := row.Start
		bEnd := bStart.Add(usageBucket)
		if bStart.Before(bounds[0]) || bEnd.After(bounds[k]) {
			if row.hasMeterUsage() && bStart.Before(bounds[k]) && bEnd.After(bounds[0]) {
				mark(UsageIssue{Kind: IssueBucketBoundary, From: bStart, Through: bEnd})
			}
			continue
		}
		provider := sampleProvider
		if provider == "" {
			provider = row.Provider
		}
		model := usageModelName(provider, row.Model)
		if model == "" {
			model = "unknown"
		}
		if runTotals == nil {
			runTotals = make(map[string]modelTotals)
		}
		modelTotal := runTotals[model]
		modelTotal.tokens += row.Tokens
		modelTotal.cost += row.CostMicros
		runTotals[model] = modelTotal
		prompt := row.tokenMix().PromptTotal()
		unpriced := row.UnknownCost > 0 || (row.Tokens > 0 && row.CostMicros <= 0 && !row.PricedZero)
		missingTokens := row.Tokens == 0 && (row.CostMicros > 0 || row.UnknownCost > 0)
		j := sort.Search(k, func(idx int) bool { return bounds[idx+1].After(bStart) })
		for ; j < k && bounds[j].Before(bEnd); j++ {
			ovStart := bStart
			if bounds[j].After(ovStart) {
				ovStart = bounds[j]
			}
			ovEnd := bEnd
			if bounds[j+1].Before(ovEnd) {
				ovEnd = bounds[j+1]
			}
			if !ovEnd.After(ovStart) {
				continue
			}
			weight := float64(ovEnd.Sub(ovStart)) / float64(usageBucket)
			slot := &intervals[j]
			slot.cost += float64(row.CostMicros) * weight
			slot.tokens += float64(row.Tokens) * weight
			slot.unpriced = slot.unpriced || unpriced
			slot.pricedZero = slot.pricedZero || row.PricedZero
			slot.missingTokens = slot.missingTokens || missingTokens
			if slot.models == nil {
				slot.models = make(map[string]weightedModelUsage)
			}
			slot.cacheRead += float64(row.CacheRead) * weight
			slot.prompt += float64(prompt) * weight
			totals := slot.models[model]
			totals.tokens += float64(row.Tokens) * weight
			totals.cost += float64(row.CostMicros) * weight
			totals.unknownCost += float64(row.UnknownCost) * weight
			totals.cacheRead += float64(row.CacheRead) * weight
			totals.prompt += float64(prompt) * weight
			slot.models[model] = totals
		}
	}
	return intervals, runTotals
}

type weightedModelUsage struct {
	tokens, cost, unknownCost, cacheRead, prompt float64
}

func sortModelRows(rows []WindowModelUsage) {
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Tokens != rows[j].Tokens {
			return rows[i].Tokens > rows[j].Tokens
		}
		return rows[i].Model < rows[j].Model
	})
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
	sortModelRows(rows)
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
