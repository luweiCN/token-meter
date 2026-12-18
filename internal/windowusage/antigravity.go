package windowusage

import (
	"math"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
)

// Allow adjacent polls to straddle a five-minute usage bucket. A single
// device needs at least this much time at the lower level to establish a
// capacity change without independent corroboration.
const antigravityReviewSpan = 2 * usageBucket

const AntigravitySameSecondTolerance = 0.5

func mergeAntigravitySecond(sorted []Reading) []Reading {
	if len(sorted) < 2 || sorted[0].Provider != "antigravity" {
		return sorted
	}
	merged := sorted[:0]
	for i := 0; i < len(sorted); {
		first := sorted[i]
		j := i + 1
		low, high := first.Used, first.Used
		compatible := true
		for j < len(sorted) && sorted[j].At.Unix() == first.At.Unix() {
			r := sorted[j]
			low, high = min(low, r.Used), max(high, r.Used)
			compatible = compatible && sameAntigravityWindow(first, r) && first.ResetAt.Equal(r.ResetAt) && r.Device != sorted[j-1].Device
			first.LimitUsageToReading = first.LimitUsageToReading || r.LimitUsageToReading
			first.agyRebase = first.agyRebase || r.agyRebase
			if r.agyReviewedThrough.After(first.agyReviewedThrough) {
				first.agyReviewedThrough = r.agyReviewedThrough
			}
			j++
		}
		if j-i > 1 && compatible && high-low <= AntigravitySameSecondTolerance+1e-6 {
			first.agyCoalesced = true
			merged = append(merged, first)
		} else {
			merged = append(merged, sorted[i:j]...)
		}
		i = j
	}
	return merged
}

func sameAntigravityMeter(a, b Reading) bool {
	return a.Provider == "antigravity" && b.Provider == a.Provider &&
		a.AccountHash != "" && b.AccountHash == a.AccountHash &&
		a.WindowID != "" && b.WindowID == a.WindowID &&
		a.Device != "" && b.Device != "" && a.HasPercent && b.HasPercent &&
		validReading(a) && validReading(b)
}

func sameAntigravityWindow(a, b Reading) bool {
	return sameAntigravityMeter(a, b) && a.Duration > 0 && b.Duration == a.Duration &&
		!a.ResetAt.IsZero() && !b.ResetAt.IsZero() && MatchingReset(a.ResetAt, b.ResetAt) &&
		b.At.Before(a.ResetAt)
}

// Check allowance changes before the cycle split can turn one bad reading
// and its recovery into a new segment. The ledger remains untouched.
func reviewAntigravityReadings(sorted []Reading) []Reading {
	if len(sorted) < 2 || sorted[0].Provider != "antigravity" {
		return sorted
	}
	accepted := sorted[:0]
	var candidate Reading
	var baseline Reading
	var reviewedThrough time.Time
	previousByDevice := make(map[string]Reading)
	for i, reading := range sorted {
		if len(accepted) > 0 {
			last := &accepted[len(accepted)-1]
			sameWindow := sameAntigravityWindow(*last, reading)
			if !candidate.At.IsZero() {
				switch {
				case !sameWindow && skipAntigravityReviewInterruption(*last, reading, sorted[i+1:]):
					continue
				case !sameWindow || !sameAntigravityWindow(candidate, reading):
					holdAntigravityReading(last, reviewedThrough)
				case (reading.At.After(candidate.At) || reading.Device != candidate.Device) &&
					reading.Used > baseline.Used-ConflictPoints:
					// The original level is observed again before a rebase was confirmed.
				case confirmsAntigravityRebase(baseline, candidate, reading):
					candidate.agyRebase = true
					accepted = append(accepted, candidate)
					clear(previousByDevice)
					previousByDevice[candidate.Device] = candidate
				default:
					reviewedThrough = reading.At
					// A device polling later can still establish its own sustained
					// lower level once the first candidate is too old to corroborate it.
					if reading.Device != candidate.Device && reading.At.Sub(candidate.At) > antigravityReviewSpan &&
						account.AntigravityAllowanceDrop(baseline.Used, reading.Used) {
						candidate = reading
					}
					continue
				}
				candidate = Reading{}
			} else if sameWindow {
				baseline = *last
				own := previousByDevice[reading.Device]
				if sameAntigravityWindow(own, reading) && reading.At.Sub(own.At) <= antigravityReviewSpan && own.Used > baseline.Used {
					baseline = own
				}
				if account.AntigravityAllowanceDrop(baseline.Used, reading.Used) {
					candidate = reading
					reviewedThrough = reading.At
					continue
				}
			} else {
				clear(previousByDevice)
			}
		}
		accepted = append(accepted, reading)
		previousByDevice[reading.Device] = reading
	}
	if !candidate.At.IsZero() {
		holdAntigravityReading(&accepted[len(accepted)-1], reviewedThrough)
	}
	return accepted
}

func skipAntigravityReviewInterruption(previous, reading Reading, later []Reading) bool {
	if !sameAntigravityMeter(previous, reading) || differentPeriod(previous, reading) || !reading.At.Before(previous.ResetAt) {
		return false
	}
	// An incomplete boundary neither proves a reset nor corroborates a rebase.
	if reading.ResetAt.IsZero() || reading.Duration <= 0 {
		return true
	}
	if reading.Used != 0 {
		return false
	}
	var cycle quotaCycle
	cycle.add(previous)
	return isolatedAntigravityReset(cycle, reading, later)
}

func confirmsAntigravityRebase(previous, candidate, reading Reading) bool {
	if !reading.At.After(previous.At) || reading.Used >= previous.Used-ConflictPoints {
		return false
	}
	gap := reading.At.Sub(candidate.At)
	if reading.Device != candidate.Device {
		return gap <= antigravityReviewSpan && math.Abs(reading.Used-candidate.Used) < ConflictPoints
	}
	return gap >= antigravityReviewSpan && reading.Used > candidate.Used-ConflictPoints
}

func holdAntigravityReading(previous *Reading, through time.Time) {
	previous.agyReviewedThrough = through
	previous.LimitUsageToReading = true
}
