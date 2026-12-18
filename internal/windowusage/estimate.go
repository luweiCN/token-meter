package windowusage

import (
	"math"
	"slices"
	"time"
)

type EstimateKind string

const (
	EstimateCurrent     EstimateKind = "current"
	EstimateHistorical  EstimateKind = "historical"
	EstimateReading     EstimateKind = "reading"
	EstimateFirst       EstimateKind = "first"
	EstimateUnavailable EstimateKind = "unavailable"
)

type EstimateContext struct {
	Kind     EstimateKind     `json:"kind"`
	From     string           `json:"from,omitempty"`
	Through  string           `json:"through,omitempty"`
	Previous *PreviousReading `json:"previous,omitempty"`
	Issues   []Issue          `json:"issues,omitempty"`
}

type PreviousReading struct {
	At               time.Time `json:"at"`
	RemainingPercent *float64  `json:"remainingPercent,omitempty"`
	Adjacent         bool      `json:"adjacent,omitempty"`
}

// Search outside the presentation group too. A device label can separate
// observations of the same login, and older rows can have no owner at all.
func hasPriorEvidence(account Account, window Estimate, readings []Reading, usage []Usage) bool {
	for _, r := range readings {
		if r.Provider == account.Provider && r.WindowID == window.ID && r.At.Before(window.ReadingAt) &&
			(r.AccountHash == "" || r.AccountHash == account.Hash || r.IdentityConflict) {
			return true
		}
	}
	for _, row := range usage {
		if (row.AccountHash == "" || row.AccountHash == account.Hash) && row.Start.Before(window.ReadingAt) &&
			usageProvider(row) == account.Provider && ModelMatchesWindow(account.Provider, window.ID, row.Model) {
			return true
		}
	}
	return false
}

func differentPeriod(a, b Reading) bool {
	return a.Duration > 0 && b.Duration > 0 && a.Duration != b.Duration
}

// Only the estimate may look outside its presentation group. Use the same
// split and attribution rules as Project, at this group's observation time.
func loginHistory(latest Reading, groups []*accountGroup, issues usageIssueIndex) ([]quotaCycle, []Reading) {
	var readings, amounts []Reading
	var usage []Usage
	devices := map[string]bool{}
	for _, group := range groups {
		for _, r := range group.readings {
			if r.Provider != latest.Provider || r.AccountHash != latest.AccountHash || r.At.After(latest.At) {
				continue
			}
			if isCreditBalance(r) || r.WindowID != latest.WindowID {
				if latest.Provider == "qoder" && (isCreditBalance(r) || r.HasPercent) {
					return nil, nil
				}
				continue
			}
			if r.HasPercent {
				readings = append(readings, r)
				devices[r.Device] = true
			} else if r.Balance != "" {
				amounts = append(amounts, r)
			}
		}
		for _, row := range group.segment {
			if row.AccountHash == latest.AccountHash && usageProvider(row) == latest.Provider &&
				row.Start.Before(latest.At) && ModelMatchesWindow(latest.Provider, latest.WindowID, row.Model) {
				usage = append(usage, row)
				devices[row.Device] = true
			}
		}
	}
	slices.SortFunc(usage, func(a, b Usage) int { return a.Start.Compare(b.Start) })
	cycles := splitSegments(readings)
	measureCycles(latest.At, cycles, usage, false, devices, issues)
	return cycles, amounts
}

func measureCycles(asOf time.Time, cycles []quotaCycle, usage []Usage, unlinked bool, devices map[string]bool, issues usageIssueIndex) {
	for i := range cycles {
		c := &cycles[i]
		var prior time.Time
		if i > 0 {
			prior = cycles[i-1].last().At
		}
		c.usageIssues = c.issuesFor(c.last(), prior, devices, issues)
		c.conflict = cycleConflict(*c)
		if i > 0 && !cycles[i-1].last().At.Before(c.readings[0].At) {
			// The unassigned group may contain independent subscriptions.
			// Overlapping observations with distinct resets don't link them.
			prior := cycles[i-1]
			if !unlinked || prior.latestReset.IsZero() || c.earliestReset.IsZero() ||
				MatchingReset(prior.latestReset, c.earliestReset) {
				c.conflict = true
			}
		}
		if len(c.readings) > 1 && c.anchored() {
			rows, edges := cycleUsage(usage, cycles, i, asOf)
			c.samples = percentageSamples(c.readings, rows, append(edges, c.usageIssues...)...)
		}
	}
	markCodexSameResetRegressions(cycles)
	for i := range cycles {
		c := &cycles[i]
		c.conflict = c.conflict || !verifiedCycle(c.last(), c.readings)
		if c.conflict {
			for j := range c.samples {
				c.samples[j].addIssue(IssueReadingConflict)
			}
		}
	}
}

func isCodexCycle(c quotaCycle) bool {
	return len(c.readings) > 0 && c.readings[0].Provider == "codex"
}

func differentCyclePeriod(a, b quotaCycle) bool {
	return a.duration > 0 && b.duration > 0 && a.duration != b.duration
}

// Two Codex segments without an advancing reset boundary belong to the same
// reset window. A drop across them is a regression, not a new cycle.
func sameCodexResetBoundary(prior, curr quotaCycle) bool {
	if prior.latestReset.IsZero() {
		return false
	}
	if !curr.earliestReset.IsZero() {
		return curr.earliestReset.Sub(prior.latestReset) < crossDeviceResetTolerance
	}
	return len(curr.readings) > 0 && curr.readings[0].At.Before(prior.latestReset)
}

// A pure same-reset Codex segment (e.g., an early first reading split by strict
// fits bounds) is neither a prior cycle to borrow nor a regression; skip it so
// history search can still reach the real previous cycle.
func skippableSameResetCodexSegment(latest Reading, next, cycle quotaCycle) bool {
	if cycle.conflict || next.conflict || !monotonicVerifiedCodexCycle(cycle) || !monotonicVerifiedCodexCycle(next) {
		return false
	}
	a, b := cycle.readings[0], next.readings[0]
	if a.AccountHash != latest.AccountHash || b.AccountHash != latest.AccountHash ||
		a.WindowID != latest.WindowID || b.WindowID != latest.WindowID ||
		a.Duration != latest.Duration || b.Duration != latest.Duration {
		return false
	}
	return MatchingReset(cycle.earliestReset, next.latestReset) &&
		MatchingReset(cycle.latestReset, next.earliestReset) &&
		b.Used >= cycle.last().Used-1e-6
}

func markCodexSameResetRegressions(cycles []quotaCycle) {
	for i := 1; i < len(cycles); i++ {
		if !isCodexCycle(cycles[i]) {
			continue
		}
		currMin := cycles[i].readings[0].Used
		for _, r := range cycles[i].readings[1:] {
			currMin = min(currMin, r.Used)
		}
		for j := i - 1; j >= 0; j-- {
			if !isCodexCycle(cycles[j]) || differentCyclePeriod(cycles[j], cycles[i]) {
				break
			}
			if cycles[j].latestReset.IsZero() {
				continue
			}
			if !sameCodexResetBoundary(cycles[j], cycles[i]) {
				break
			}
			priorMax := cycles[j].readings[0].Used
			for _, r := range cycles[j].readings[1:] {
				priorMax = max(priorMax, r.Used)
			}
			if currMin < priorMax-1e-6 {
				cycles[j].conflict = true
				cycles[i].conflict = true
			}
		}
	}
}

func cycleConflict(c quotaCycle) bool {
	if len(c.readings) == 0 {
		return false
	}
	if !isCodexCycle(c) {
		for _, r := range c.readings {
			if !r.agyReviewedThrough.IsZero() {
				return true
			}
		}
		return crossDeviceConflict(c.readings)
	}
	if !codexMonotonicSeries(c.readings) {
		return true
	}
	if monotonicVerifiedCodexCycle(c) {
		return false
	}
	latest := map[string]float64{}
	for _, r := range c.readings {
		latest[r.Device] = r.Used
	}
	low, high := c.last().Used, c.last().Used
	for _, used := range latest {
		low, high = min(low, used), max(high, used)
	}
	return high-low >= ConflictPoints
}

// splitSegments keeps readings in observation order. An idle device can lag
// behind, but a later device cannot undo earlier use. Nearly simultaneous
// observations must agree in either direction.
func crossDeviceConflict(readings []Reading) bool {
	const observationTolerance = time.Minute
	latest := make(map[string]*Reading)
	for i := range readings {
		r := &readings[i]
		for device, previous := range latest {
			if device == r.Device {
				continue
			}
			delta := r.Used - previous.Used
			if delta <= -ConflictPoints || delta >= ConflictPoints && r.At.Sub(previous.At) < observationTolerance {
				return true
			}
		}
		latest[r.Device] = r
	}
	return false
}

func codexMonotonicSeries(readings []Reading) bool {
	maxUsed := readings[0].Used
	for i := 1; i < len(readings); i++ {
		prev, r := readings[i-1], readings[i]
		if r.At.Equal(prev.At) && !(math.Abs(r.Used-prev.Used) <= 1e-6) {
			return false
		}
		if !(r.Used >= maxUsed-1e-6) {
			return false
		}
		if r.Used > maxUsed {
			maxUsed = r.Used
		}
	}
	return true
}

// A verified Codex login observes one shared monotonic counter across devices.
// Older readings from idle or offline devices lag behind newer ones without
// disagreeing, provided every reading in the cycle has the same verified
// identity, pool, period, matching reset boundary, same-second agreement, and no regression.
func monotonicVerifiedCodexCycle(c quotaCycle) bool {
	first := c.readings[0]
	if first.Provider != "codex" || first.AccountHash == "" || first.Duration <= 0 ||
		c.earliestReset.IsZero() || !MatchingReset(c.earliestReset, c.latestReset) ||
		!verifiedCycle(first, c.readings) || !codexMonotonicSeries(c.readings) {
		return false
	}
	for _, r := range c.readings {
		if r.Provider != "codex" || r.WindowID != first.WindowID || !r.HasPercent ||
			r.Duration != first.Duration || r.ResetAt.IsZero() {
			return false
		}
	}
	return true
}

// A duration alone can disprove membership, but cannot locate a reset
// between two observations. Keep such readings without manufacturing a span.
func (c quotaCycle) anchored() bool {
	first, last := c.readings[0], c.last()
	if c.earliestReset.IsZero() || !last.At.Before(c.earliestReset) {
		return false
	}
	if c.duration <= 0 {
		return !first.ResetAt.IsZero() && MatchingReset(first.ResetAt, last.ResetAt)
	}
	return c.fits(last)
}

func validReading(r Reading) bool {
	return !r.IdentityConflict && !r.At.IsZero() &&
		r.Remaining >= 0 && r.Remaining <= 100 &&
		math.Abs(r.Used+r.Remaining-100) <= 1e-6 &&
		(r.ResetAt.IsZero() || r.At.Before(r.ResetAt))
}

// A device alias or a login inferred by Assign is not an observation of
// the owner of a reading. Check the original observations before extrapolating.
func verifiedCycle(latest Reading, cycle []Reading) bool {
	for i, r := range cycle {
		if !validReading(r) || r.AccountHash != latest.AccountHash || differentPeriod(latest, r) {
			return false
		}
		if i > 0 && r.At.Equal(cycle[i-1].At) && !(math.Abs(r.Remaining-cycle[i-1].Remaining) <= 1e-6) {
			return false
		}
	}
	return true
}

func (c *EstimateContext) observePrevious(r, latest Reading) {
	if c.Previous != nil && !r.At.After(c.Previous.At) {
		return
	}
	previous := &PreviousReading{At: r.At.UTC()}
	if r.HasPercent {
		previous.RemainingPercent = &r.Remaining
	}
	if latest.Duration > 0 && r.Duration == latest.Duration && !latest.ResetAt.IsZero() && !r.ResetAt.IsZero() {
		start := latest.ResetAt.Add(-latest.Duration)
		previous.Adjacent = !r.At.Before(r.ResetAt.Add(-r.Duration)) && r.At.Before(r.ResetAt) &&
			!r.ResetAt.After(latest.At) && MatchingReset(r.ResetAt, start)
	}
	c.Previous = previous
	if c.Kind == EstimateUnavailable {
		c.Kind = EstimateReading
	}
}

func (open *Estimate) estimate(now time.Time, history []quotaCycle, amounts []Reading, peers []*accountGroup, issues usageIssueIndex) {
	context := &EstimateContext{Kind: EstimateUnavailable}
	open.EstimateContext = context
	current := history[len(history)-1]
	latest := current.last()
	for _, issue := range current.usageIssues {
		context.Issues = addIssues(context.Issues, issue.Kind)
	}
	for _, sample := range current.samples {
		context.Issues = addIssues(context.Issues, sample.Issues...)
	}
	if open.Conflict {
		context.Issues = addIssues(context.Issues, IssueReadingConflict)
	}
	if latest.AccountHash == "" {
		context.Issues = addIssues(context.Issues, IssueUnassigned)
	}
	if latest.AccountHash == "" || latest.At.After(now) || open.Conflict ||
		(!open.ResetAt.IsZero() && !now.Before(open.ResetAt)) {
		return
	}
	for _, r := range amounts {
		// A newer amount without a percentage supersedes this device's reading.
		if r.AccountHash == latest.AccountHash && !r.IdentityConflict && r.At.After(latest.At) {
			return
		}
	}
	if len(peers) > 1 {
		if !verifiedCycle(latest, current.readings) {
			return
		}
		history, amounts = loginHistory(latest, peers, issues)
		if len(history) == 0 {
			return
		}
	}
	last := len(history) - 1
	head := history[last]
	if head.conflict || !head.last().At.Equal(latest.At) || !verifiedCycle(latest, head.readings) ||
		head.readings[0].At.After(current.readings[0].At) || (!head.earliestReset.IsZero() && !now.Before(head.earliestReset)) {
		if head.conflict || !verifiedCycle(latest, head.readings) {
			context.Issues = addIssues(context.Issues, IssueReadingConflict)
			open.Conflict = true
		}
		return
	}
	var periodChange time.Time
	for _, r := range amounts {
		if r.AccountHash == latest.AccountHash && differentPeriod(latest, r) && r.At.After(periodChange) {
			periodChange = r.At
		}
	}
	if !head.readings[0].At.After(periodChange) {
		return
	}
	start := latest.ResetAt.Add(-latest.Duration)
	for _, r := range amounts {
		if r.AccountHash != latest.AccountHash || r.IdentityConflict || !r.At.After(periodChange) {
			continue
		}
		if r.At.Before(head.readings[0].At) && r.At.Before(start) && latest.Duration > 0 {
			context.observePrevious(r, latest)
		}
	}
	if value := currentWindowValuation(latest.Remaining, current.samples); value != nil {
		open.Valuation, context.Kind = value, EstimateCurrent
		context.From, context.Through = value.sampleRange()
	} else if len(context.Issues) == 0 && last == 0 && len(amounts) == 0 && head.readings[0].At.Equal(latest.At) &&
		(latest.Provider != "antigravity" || AntigravityWindowPool(latest.WindowID) != "") &&
		latest.Duration > 0 && !latest.ResetAt.IsZero() && !start.After(latest.At) {
		context.Kind = EstimateFirst
	}
	// The history search is independent of the number of charted cycles.
	canBorrow := open.Valuation == nil && latest.Duration > 0 && head.anchored()
	for i := last - 1; i >= 0; i-- {
		if !history[i].readings[0].At.After(periodChange) || !open.considerHistory(latest, history[i+1], history[i], canBorrow) {
			break
		}
	}
}

func (open *Estimate) considerHistory(latest Reading, next, cycle quotaCycle, canBorrow bool) bool {
	last := cycle.last()
	// A change of period is a boundary, even if an older period matches again.
	if (cycle.duration > 0 && latest.Duration > 0 && cycle.duration != latest.Duration) || !last.At.Before(next.readings[0].At) {
		return false
	}
	if latest.Provider == "codex" && sameCodexResetBoundary(cycle, next) {
		return skippableSameResetCodexSegment(latest, next, cycle)
	}
	context := open.EstimateContext
	// AGY can rebase an allowance before its scheduled reset on a plan change.
	rebase := latest.Provider == "antigravity" && !cycle.latestReset.IsZero() &&
		(MatchingReset(cycle.latestReset, next.earliestReset) || cycle.latestReset.Sub(next.readings[0].At) >= crossDeviceResetTolerance)
	if cycle.conflict || !verifiedCycle(latest, cycle.readings) {
		return !rebase
	}
	context.observePrevious(last, latest)
	if !canBorrow || rebase {
		return false
	}
	if cycle.duration != latest.Duration {
		return true
	}
	value := currentWindowValuation(latest.Remaining, cycle.samples)
	if value == nil {
		return true
	}
	// The original sample structs belong to basis.previous / basis.earlier.
	// Only the projection carries historical markers. Model rows stay read-only.
	value.SegmentComparison = nil
	context.From, context.Through = value.sampleRange()
	var used []MeterSample
	for i := range value.Samples {
		sample := &value.Samples[i]
		if sample == value.costSample || sample == value.tokenSample {
			historical := *sample
			historical.Historical = true
			used = append(used, historical)
		}
	}
	value.Samples = used
	open.Valuation, context.Kind = value, EstimateHistorical
	return false
}
