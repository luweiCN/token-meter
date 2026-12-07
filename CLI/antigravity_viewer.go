package main

import (
	"slices"
	"time"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

func mergeLegacyAntigravityQuotas(rows []viewerQuota, readings []windowusage.Reading) []viewerQuota {
	const weekly = "gemini-weekly"
	var indexes []int
	for i, row := range rows {
		if row.Provider == "antigravity" {
			indexes = append(indexes, i)
		}
	}
	if len(indexes) < 2 {
		return rows
	}
	slices.SortFunc(indexes, func(a, b int) int { return quotaTime(rows[a].Observed).Compare(quotaTime(rows[b].Observed)) })
	merged := make(map[int]bool)
	for offset, i := range indexes {
		old := rows[i]
		if old.AccountLabel != "" || old.Balance != "" || slices.ContainsFunc(readings, func(reading windowusage.Reading) bool {
			return reading.Provider == "antigravity" && reading.Device == old.Account && reading.AccountHash != ""
		}) {
			continue
		}
		windowIndex := slices.IndexFunc(old.Windows, func(window viewerQuotaWindow) bool { return window.ID == weekly })
		if windowIndex < 0 {
			continue
		}
		window := old.Windows[windowIndex]
		reset := quotaTime(window.ResetAt)
		observed := quotaTime(window.ObservedAt)
		if window.Remaining == nil || !reset.After(observed) || observed.Before(reset.AddDate(0, 0, -7)) {
			continue
		}
		oldCycles := map[time.Time]bool{}
		for _, reading := range readings {
			if reading.Provider == "antigravity" && reading.Device == old.Account && reading.WindowID == weekly &&
				reading.HasPercent && reading.ResetAt.After(reading.At) && reading.At.After(observed.AddDate(0, 0, -21)) {
				oldCycles[reading.ResetAt] = true
			}
		}
		if len(oldCycles) < 2 {
			continue
		}
		var matches []int
		for _, j := range indexes[offset+1:] {
			newer := rows[j]
			latest := slices.ContainsFunc(newer.Windows, func(other viewerQuotaWindow) bool {
				at := quotaTime(other.ObservedAt)
				return other.ID == weekly && other.Remaining != nil && quotaTime(other.ResetAt).Equal(reset) &&
					at.After(observed) && at.Before(reset) && *other.Remaining <= *window.Remaining+0.2
			})
			if !latest {
				continue
			}
			// An exact second within a rolling window is evidence only when
			// another distinct window independently matched both devices.
			if slices.ContainsFunc(readings, func(reading windowusage.Reading) bool {
				return reading.Provider == "antigravity" && reading.WindowID == weekly && reading.HasPercent &&
					(reading.Device == newer.Account || slices.Contains(newer.LegacyAccounts, reading.Device)) &&
					reading.ResetAt != reset && oldCycles[reading.ResetAt] && reading.ResetAt.After(reading.At)
			}) {
				matches = append(matches, j)
			}
		}
		if len(matches) == 1 {
			winner := &rows[matches[0]]
			winner.merge(old)
			winner.LegacyAccounts = append(winner.LegacyAccounts, old.Account)
			merged[i] = true
		}
	}
	if len(merged) == 0 {
		return rows
	}
	result := make([]viewerQuota, 0, len(rows)-len(merged))
	for i, row := range rows {
		if !merged[i] {
			result = append(result, row)
		}
	}
	return result
}
