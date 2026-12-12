package main

import (
	"math"
	"slices"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

type viewerQuotaWindow struct {
	Window
	ObservedAt      string                       `json:"observedAt"`
	Estimate        *windowusage.Valuation       `json:"estimate,omitempty"`
	EstimateContext *windowusage.EstimateContext `json:"estimateContext,omitempty"`
	Status          string                       `json:"estimateStatus,omitempty"`
	ModelPlan       *tokenPlanResult             `json:"modelPlan,omitempty"`
	RecordedUsage   *windowusage.WindowUsage     `json:"recordedUsage,omitempty"`
	Basis           *windowusage.WindowBasis     `json:"basis,omitempty"`
	plannerModels   []plannerModel
	conflict        bool
}

type viewerQuotaUsage struct {
	Tokens        int64 `json:"tokens"`
	CostMicros    int64 `json:"costMicros"`
	UnknownCost   int64 `json:"unknownCost"`
	UnknownTokens int64 `json:"unknownTokens"`
}

type viewerQuota struct {
	Quota
	Windows          []viewerQuotaWindow    `json:"windows,omitempty"`
	AccountLabel     string                 `json:"accountLabel,omitempty"`
	LegacyAccounts   []string               `json:"legacyAccounts,omitempty"`
	BalanceEstimate  *windowusage.Valuation `json:"balanceEstimate,omitempty"`
	BalanceModelPlan *tokenPlanResult       `json:"balanceModelPlan,omitempty"`
	TodayUsage       *viewerQuotaUsage      `json:"todayUsage,omitempty"`
}

func (r Report) viewerWindowFilter(day string) windowFilter {
	return windowFilter{viewerQuotas: true, viewerDay: day, viewerAGY: r.antigravityQuotas}
}

func (s *Store) viewerQuotaDetails(usage Report, day string, legacyPlans bool) ([]viewerQuota, error) {
	filter := usage.viewerWindowFilter(day)
	filter.viewerSavedPlans = legacyPlans
	report, err := s.windowReport(filter)
	if err != nil {
		return nil, err
	}
	return assembleViewerQuotas(usage.viewerQuotaInputs(), report), nil
}

func (r Report) viewerQuotaInputs() []Quota {
	quotas := make([]Quota, 0, len(r.Quotas)+len(r.antigravityQuotas))
	for _, quota := range r.Quotas {
		if quota.Provider != "antigravity" {
			quotas = append(quotas, quota)
		}
	}
	return append(quotas, r.antigravityQuotas...)
}

func assembleViewerQuotas(quotas []Quota, report windowReport) []viewerQuota {
	details := make([]viewerQuota, 0, len(quotas))
	positions := map[int]int{}
	verifiedCodex := -1
	for index, account := range report.Groups {
		if account.Provider != "codex" || !identifiedViewerAccount(account) || len(account.Windows) == 0 {
			continue
		}
		if verifiedCodex >= 0 {
			verifiedCodex = -1
			break
		}
		verifiedCodex = index
	}
	var olderCodexIDs []string
	for _, quota := range quotas {
		group := viewerQuotaGroup(quota, report.Groups, report.viewerReadings)
		if verifiedCodex >= 0 && (group < 0 || !identifiedViewerAccount(report.Groups[group])) &&
			olderUnassignedCodex(quota, report.Groups[verifiedCodex], report.viewerReadings) {
			olderCodexIDs = append(olderCodexIDs, quota.Account)
			continue
		}
		row := viewerQuota{Quota: quota}
		if quota.origin != "" {
			row.Account = quota.origin
		}
		for _, window := range quota.Windows {
			row.Windows = append(row.Windows, viewerQuotaWindow{
				Window: window, ObservedAt: quota.Observed,
				EstimateContext: &windowusage.EstimateContext{Kind: windowusage.EstimateUnavailable},
			})
		}
		if group < 0 {
			details = append(details, row)
			continue
		}
		account := report.Groups[group]
		identified := identifiedViewerAccount(account)
		if identified {
			row.AccountLabel = account.Label
			if account.Hash != "" {
				row.Account = account.Hash
			} else {
				row.Account = "group:" + account.Label
			}
		}
		// Apple clients can preserve prior windows by legacy ID. An AGY device
		// alias does not prove that its previous reading used this login.
		if quota.Provider != "antigravity" && row.Account != quota.Account {
			row.LegacyAccounts = []string{quota.Account}
		}
		for i, window := range row.Windows {
			for _, estimate := range account.Windows {
				if !sameWindowReading(estimate, window.Window, quota.Observed) {
					continue
				}
				// Outside AGY a legacy ID can be a device or alias shared by
				// several logins. Its own reading must confirm the projection.
				if quota.Provider != "antigravity" && quota.Account != account.Hash &&
					estimate.EstimateContext != nil && estimate.EstimateContext.Kind != windowusage.EstimateUnavailable &&
					!slices.ContainsFunc(report.viewerReadings, func(r windowusage.Reading) bool {
						return r.WindowID == window.ID && r.AccountHash != "" && r.HasPercent && matchesHistoricalReading(quota, account, r)
					}) {
					break
				}
				row.Windows[i].Estimate = estimate.Valuation
				row.Windows[i].EstimateContext = estimate.EstimateContext
				row.Windows[i].ModelPlan = estimate.ModelPlan
				row.Windows[i].plannerModels = estimate.PlannerModels
				if identified || len(account.Devices) == 1 {
					row.Windows[i].RecordedUsage = estimate.RecordedUsage
					row.Windows[i].Basis = estimate.Basis
				}
				if estimate.Valuation == nil {
					row.Windows[i].Status = "insufficient"
				}
				break
			}
		}
		var credits []windowAmount
		for _, balance := range account.Balances {
			if sameCreditReading(balance, quota) {
				credits = append(credits, balance)
			}
		}
		if len(credits) == 1 {
			row.BalanceEstimate = credits[0].Valuation
			row.BalanceModelPlan = credits[0].ModelPlan
		}
		if identified || len(account.Devices) == 1 {
			row.TodayUsage = account.viewerUsage
		}
		if !identified {
			details = append(details, row)
			continue
		}
		if index, found := positions[group]; found {
			details[index].merge(row)
		} else {
			positions[group] = len(details)
			details = append(details, row)
		}
	}
	if pos, ok := positions[verifiedCodex]; ok {
		details[pos].LegacyAccounts = append(details[pos].LegacyAccounts, olderCodexIDs...)
	}
	return details
}

func identifiedViewerAccount(account windowAccount) bool {
	return account.Hash != "" || (account.Label != "" && account.Label != "未指定")
}

func olderUnassignedCodex(quota Quota, current windowAccount, readings []windowusage.Reading) bool {
	if quota.Provider != "codex" || quota.Balance != "" || len(quota.Windows) == 0 || quotaTime(quota.Observed).IsZero() {
		return false
	}
	// A known separate login keeps its own window even when one of its devices is offline.
	if slices.ContainsFunc(readings, func(reading windowusage.Reading) bool {
		return reading.Provider == quota.Provider && reading.Device == quota.Account &&
			reading.AccountHash != "" && reading.AccountHash != current.Hash
	}) {
		return false
	}
	for _, window := range quota.Windows {
		if !slices.ContainsFunc(current.Windows, func(reading windowView) bool {
			return reading.ID == window.ID && quotaTime(reading.ReadingAt).Sub(quotaTime(quota.Observed)) >= 24*time.Hour
		}) {
			return false
		}
	}
	return true
}

func viewerQuotaGroup(quota Quota, groups []windowAccount, readings []windowusage.Reading) int {
	if quota.Provider == "antigravity" {
		return viewerAntigravityGroup(quota, groups, readings)
	}
	match := -1
	for i, account := range groups {
		if account.Provider != quota.Provider {
			continue
		}
		if account.Hash != "" && account.Hash == quota.Account {
			return i
		}
		linked := slices.ContainsFunc(account.Devices, func(device windowDevice) bool {
			return device.ID == quota.Account || (device.Account != "" && device.Account == quota.Account)
		})
		if !linked && (quota.Account == "" || account.Label != quota.Account) {
			continue
		}
		// A device may have used multiple logins. Require a matching official
		// reading before attaching a projection or merging legacy device accounts.
		found := slices.ContainsFunc(account.Windows, func(estimate windowView) bool {
			return slices.ContainsFunc(quota.Windows, func(window Window) bool {
				return sameWindowReading(estimate, window, quota.Observed)
			})
		}) || slices.ContainsFunc(account.Balances, func(balance windowAmount) bool { return sameCreditReading(balance, quota) })
		if !found {
			found = slices.ContainsFunc(readings, func(reading windowusage.Reading) bool {
				return matchesHistoricalReading(quota, account, reading)
			})
		}
		if found {
			if match >= 0 {
				return -1
			}
			match = i
		}
	}
	return match
}

func matchesHistoricalReading(quota Quota, account windowAccount, reading windowusage.Reading) bool {
	if reading.Provider != quota.Provider || !reading.At.Equal(quotaTime(quota.Observed)) {
		return false
	}
	link := slices.IndexFunc(account.Devices, func(link windowDevice) bool { return link.ID == reading.Device })
	if link < 0 || (quota.Account != reading.Device && quota.Account != reading.Alias && quota.Account != account.Devices[link].Account) {
		return false
	}
	if account.Hash != "" {
		if reading.AccountHash != account.Hash {
			return false
		}
	} else if reading.AccountHash != "" && account.Label != account.Devices[link].Account {
		return false
	}
	if reading.Balance != "" && reading.Balance == quota.Balance &&
		strings.EqualFold(reading.BalanceUnit, quota.BalanceUnit) {
		return true
	}
	return reading.HasPercent && slices.ContainsFunc(quota.Windows, func(window Window) bool {
		return reading.WindowID == window.ID && window.Remaining != nil &&
			math.Abs(reading.Remaining-*window.Remaining) < 1e-6 && reading.ResetAt.Equal(quotaTime(window.ResetAt))
	})
}

func quotaTime(value string) time.Time {
	at, _ := time.Parse(time.RFC3339Nano, value)
	return at.Truncate(time.Second)
}

func sameWindowReading(estimate windowView, window Window, observed string) bool {
	return estimate.ID == window.ID && estimate.RemainingPercent != nil && window.Remaining != nil &&
		math.Abs(*estimate.RemainingPercent-*window.Remaining) < 1e-6 &&
		quotaTime(estimate.ReadingAt).Equal(quotaTime(observed)) && quotaTime(estimate.ResetAt).Equal(quotaTime(window.ResetAt))
}

func sameCreditReading(balance windowAmount, quota Quota) bool {
	return quota.Balance != "" && balance.IsCredit && balance.Amount == quota.Balance &&
		strings.EqualFold(balance.Unit, quota.BalanceUnit) && quotaTime(balance.ReadingAt).Equal(quotaTime(quota.Observed))
}

func (quota *viewerQuota) merge(newer viewerQuota) {
	for _, window := range newer.Windows {
		i := slices.IndexFunc(quota.Windows, func(old viewerQuotaWindow) bool { return old.ID == window.ID })
		switch {
		case i < 0:
			quota.Windows = append(quota.Windows, window)
		case quotaTime(window.ObservedAt).After(quotaTime(quota.Windows[i].ObservedAt)):
			quota.Windows[i] = window
		case quotaTime(window.ObservedAt).Equal(quotaTime(quota.Windows[i].ObservedAt)):
			old := quota.Windows[i]
			if old.conflict {
				continue
			}
			if !windowusage.MatchingReset(quotaTime(old.ResetAt), quotaTime(window.ResetAt)) || (old.Remaining == nil) != (window.Remaining == nil) ||
				(old.Remaining != nil && math.Abs(*old.Remaining-*window.Remaining) >= 1e-6) {
				quota.Windows[i] = viewerQuotaWindow{
					Window: old.Window, ObservedAt: old.ObservedAt, conflict: true, Status: "insufficient",
					EstimateContext: &windowusage.EstimateContext{Kind: windowusage.EstimateUnavailable},
				}
				continue
			}
			if window.moreCompleteThan(old) {
				quota.Windows[i] = window
			}
		}
	}
	if (newer.Balance != "" && quota.Balance == "") || quotaTime(newer.Observed).After(quotaTime(quota.Observed)) ||
		(quota.Balance == newer.Balance && ((quota.BalanceEstimate == nil && newer.BalanceEstimate != nil) ||
			(quota.BalanceModelPlan == nil && newer.BalanceModelPlan != nil))) {
		quota.Balance, quota.BalanceUnit, quota.BalanceEstimate = newer.Balance, newer.BalanceUnit, newer.BalanceEstimate
		quota.BalanceModelPlan = newer.BalanceModelPlan
		quota.Observed = newer.Observed
	}
	quota.LegacyAccounts = append(quota.LegacyAccounts, newer.LegacyAccounts...)
}

func (window viewerQuotaWindow) moreCompleteThan(old viewerQuotaWindow) bool {
	if (old.Estimate == nil) != (window.Estimate == nil) {
		return window.Estimate != nil
	}
	hasEvidence := func(row viewerQuotaWindow) bool {
		return row.EstimateContext != nil && row.EstimateContext.Kind != windowusage.EstimateUnavailable
	}
	if hasEvidence(old) != hasEvidence(window) {
		return hasEvidence(window)
	}
	return (old.ModelPlan == nil && window.ModelPlan != nil) || (old.RecordedUsage == nil && window.RecordedUsage != nil) ||
		(old.Basis == nil && window.Basis != nil)
}
