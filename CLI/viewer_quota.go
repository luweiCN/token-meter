package main

import (
	"context"
	"database/sql"
	"math"
	"slices"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

type viewerQuotaWindow struct {
	Window
	ObservedAt      string                       `json:"observedAt"`
	ReviewedThrough string                       `json:"reviewedThrough,omitempty"`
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
	Windows              []viewerQuotaWindow    `json:"windows,omitempty"`
	AccountLabel         string                 `json:"accountLabel,omitempty"`
	LegacyAccounts       []string               `json:"legacyAccounts,omitempty"`
	BalanceEstimate      *windowusage.Valuation `json:"balanceEstimate,omitempty"`
	BalanceModelPlan     *tokenPlanResult       `json:"balanceModelPlan,omitempty"`
	TodayUsage           *viewerQuotaUsage      `json:"todayUsage,omitempty"`
	balancePlannerModels []plannerModel
	accountPlannerModels []plannerModel
}

func (r Report) codexQuotas() []Quota {
	var quotas []Quota
	for _, quota := range r.Quotas {
		if quota.Provider == "codex" {
			quotas = append(quotas, quota)
		}
	}
	return quotas
}

func (r Report) viewerWindowFilter(day string) windowFilter {
	return windowFilter{
		viewerQuotas: true,
		viewerDay:    day,
		viewerAGY:    r.antigravityQuotas,
		viewerCodex:  r.codexQuotas(),
	}
}

func (s *Store) viewerUsageReport(ctx context.Context, from, to string, legacyPlans bool) (Report, error) {
	return retryReadOnly(ctx, func(ctx context.Context) (Report, error) {
		tx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return Report{}, err
		}
		defer tx.Rollback()
		snaps, err := s.calendarUsage(tx, "", from, to)
		if err != nil {
			return Report{}, err
		}
		usage, err := s.reportSnapshots(snaps, "", from, to)
		if err != nil {
			return Report{}, err
		}
		usage.PlanningProviders = planningProviders()
		if len(usage.Quotas) > 0 {
			filter := usage.viewerWindowFilter(from)
			filter.viewerCodex = snapshotProviderQuotas(snaps, "codex")
			filter.viewerSavedPlans = legacyPlans
			report, err := s.windowReportTx(ctx, tx, filter)
			if err != nil {
				return Report{}, err
			}
			usage.QuotaDetails = assembleViewerQuotas(usage.viewerQuotaInputs(), report)
		}
		if err := tx.Commit(); err != nil {
			return Report{}, err
		}
		return usage, nil
	})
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
	resolved := make([]int, len(quotas))
	for i, quota := range quotas {
		resolved[i] = viewerQuotaGroup(quota, report.Groups, report.viewerReadings)
	}
	verifiedCodex := -1
	verifiedCodexHash := ""
	for i, quota := range quotas {
		if quota.Provider != "codex" {
			continue
		}
		group := resolved[i]
		if group < 0 {
			continue
		}
		account := report.Groups[group]
		if account.Provider != "codex" || !identifiedViewerAccount(account) {
			continue
		}
		if verifiedCodex >= 0 && verifiedCodex != group {
			verifiedCodex = -1
			verifiedCodexHash = ""
			break
		}
		verifiedCodex = group
		if verifiedCodexHash == "" {
			verifiedCodexHash = currentCodexWindowHash(quota, account, report.viewerReadings)
		}
	}
	if verifiedCodexHash == "" || (verifiedCodex >= 0 && len(report.Groups[verifiedCodex].Windows) == 0) {
		verifiedCodex = -1
	}
	if verifiedCodex >= 0 {
		for i, quota := range quotas {
			if quota.Provider != "codex" {
				continue
			}
			// Purely historical identity rows on the verified device itself
			// must not globally block unrelated unassigned devices from
			// deduplicating, while real conflicts, other accounts, and
			// candidate-device login evidence still disable or block it.
			if report.viewerCodexConflictDevices[quota.Account] ||
				(resolved[i] != verifiedCodex && hasOtherCodexLoginEvidence(quota, verifiedCodexHash, report)) ||
				slices.ContainsFunc(report.viewerReadings, func(r windowusage.Reading) bool {
					return r.Provider == "codex" && r.Device == quota.Account &&
						r.AccountHash != "" && r.AccountHash != verifiedCodexHash
				}) {
				verifiedCodex = -1
				break
			}
		}
	}
	var verifiedCodexAccount windowAccount
	if verifiedCodex >= 0 {
		verifiedCodexAccount = report.Groups[verifiedCodex]
		if verifiedCodexAccount.Hash == "" {
			verifiedCodexAccount.Hash = verifiedCodexHash
		}
	}
	var olderCodexIDs []string
	for idx, quota := range quotas {
		group := resolved[idx]
		if verifiedCodex >= 0 && (group < 0 || !identifiedViewerAccount(report.Groups[group])) &&
			!hasOtherCodexLoginEvidence(quota, verifiedCodexHash, report) &&
			olderUnassignedCodex(quota, verifiedCodexAccount, report.viewerReadings) {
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
				held := quota.Provider == "antigravity" && !estimate.reviewedThrough.IsZero()
				if estimate.Coalesced && account.Hash != "" && estimate.ID == window.ID &&
					estimate.RemainingPercent != nil && window.Remaining != nil &&
					quotaTime(quota.Observed).Equal(quotaTime(estimate.ReadingAt)) &&
					quotaTime(window.ResetAt).Equal(quotaTime(estimate.ResetAt)) &&
					math.Abs(*estimate.RemainingPercent-*window.Remaining) <= windowusage.AntigravitySameSecondTolerance+1e-6 {
					row.Windows[i].Remaining = estimate.RemainingPercent
				} else if !sameWindowReading(estimate, window.Window, quota.Observed) {
					observed := quotaTime(quota.Observed)
					if !held || estimate.ID != window.ID ||
						estimate.RemainingPercent == nil || window.Remaining == nil ||
						observed.Before(quotaTime(estimate.ReadingAt)) || observed.After(estimate.reviewedThrough) ||
						!windowusage.MatchingReset(quotaTime(window.ResetAt), quotaTime(estimate.ResetAt)) {
						continue
					}
					row.Windows[i].Window = Window{
						ID: window.ID, Label: window.Label, Remaining: estimate.RemainingPercent, ResetAt: estimate.ResetAt,
					}
					row.Windows[i].ObservedAt = estimate.ReadingAt
				}
				if held {
					row.Windows[i].ReviewedThrough = estimate.reviewedThrough.UTC().Format(time.RFC3339)
					row.Windows[i].conflict = true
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
				row.Windows[i].conflict = row.Windows[i].conflict || estimate.Conflict
				row.Windows[i].ModelPlan = estimate.ModelPlan
				if quota.Provider != "codex" || codexQuotaMatchesWindow(quota, account, window.ID, identified, report.viewerReadings) {
					row.Windows[i].plannerModels = estimate.PlannerModels
				}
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
			if quota.Provider != "codex" || codexQuotaMatchesBalance(quota, account, identified, report.viewerReadings) {
				row.balancePlannerModels = credits[0].PlannerModels
			}
		}
		if quota.Provider == "codex" && len(account.viewerPlannerModels) > 0 &&
			codexQuotaMatchesAccount(quota, account, identified, report.viewerReadings) {
			row.accountPlannerModels = account.viewerPlannerModels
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

func currentCodexWindowHash(quota Quota, account windowAccount, readings []windowusage.Reading) string {
	if quota.Provider != "codex" || account.Provider != "codex" || !identifiedViewerAccount(account) {
		return ""
	}
	for _, window := range quota.Windows {
		for _, estimate := range account.Windows {
			if !sameWindowReading(estimate, window, quota.Observed) {
				continue
			}
			if account.Hash != "" && quota.Account == account.Hash {
				return account.Hash
			}
			for _, r := range readings {
				if r.WindowID == window.ID && r.HasPercent && r.AccountHash != "" && matchesHistoricalReading(quota, account, r) &&
					(account.Hash == "" || r.AccountHash == account.Hash) {
					return r.AccountHash
				}
			}
		}
	}
	return ""
}

func hasOtherCodexLoginEvidence(quota Quota, currentHash string, report windowReport) bool {
	if report.viewerCodexConflictDevices[quota.Account] {
		return true
	}
	for hash := range report.viewerCodexIdentityHashes[quota.Account] {
		if hash != "" && hash != currentHash {
			return true
		}
	}
	return false
}

func codexQuotaMatchesWindow(quota Quota, account windowAccount, windowID string, identified bool, readings []windowusage.Reading) bool {
	if !identified {
		return len(account.Devices) == 1 && account.Devices[0].ID == quota.Account
	}
	if account.Hash != "" && quota.Account == account.Hash {
		return true
	}
	return slices.ContainsFunc(readings, func(r windowusage.Reading) bool {
		return r.WindowID == windowID && r.HasPercent && matchesHistoricalReading(quota, account, r) &&
			(account.Hash == "" || r.AccountHash == account.Hash)
	})
}

func codexQuotaMatchesBalance(quota Quota, account windowAccount, identified bool, readings []windowusage.Reading) bool {
	if !identified {
		return len(account.Devices) == 1 && account.Devices[0].ID == quota.Account
	}
	if account.Hash != "" && quota.Account == account.Hash {
		return true
	}
	return slices.ContainsFunc(readings, func(r windowusage.Reading) bool {
		return r.WindowID == "wallet" && matchesHistoricalReading(quota, account, r) &&
			(account.Hash == "" || r.AccountHash == account.Hash)
	})
}

func codexQuotaMatchesAccount(quota Quota, account windowAccount, identified bool, readings []windowusage.Reading) bool {
	if !identified {
		return len(account.Devices) == 1 && account.Devices[0].ID == quota.Account
	}
	if account.Hash != "" && quota.Account == account.Hash {
		return true
	}
	return slices.ContainsFunc(readings, func(r windowusage.Reading) bool {
		return matchesHistoricalReading(quota, account, r) && (account.Hash == "" || r.AccountHash == account.Hash)
	})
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
		oldReset := quotaTime(window.ResetAt)
		if !slices.ContainsFunc(current.Windows, func(reading windowView) bool {
			if reading.ID != window.ID || quotaTime(reading.ReadingAt).Sub(quotaTime(quota.Observed)) < 24*time.Hour {
				return false
			}
			currReset := quotaTime(reading.ResetAt)
			if !oldReset.IsZero() && !currReset.IsZero() {
				if oldReset.Sub(currReset) >= time.Minute {
					return false
				}
				if windowusage.MatchingReset(oldReset, currReset) &&
					window.Remaining != nil && reading.RemainingPercent != nil &&
					*reading.RemainingPercent > *window.Remaining+1e-6 {
					return false
				}
			}
			return true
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
		if i < 0 {
			quota.Windows = append(quota.Windows, window)
			continue
		}
		old := quota.Windows[i]
		if prefer, decided := window.reviewPreference(old); decided {
			if prefer {
				quota.Windows[i] = window
			}
			continue
		}
		switch {
		case quotaTime(window.ObservedAt).After(quotaTime(old.ObservedAt)):
			quota.Windows[i] = window
		case quotaTime(window.ObservedAt).Equal(quotaTime(old.ObservedAt)):
			if old.conflict {
				continue
			}
			if !windowusage.MatchingReset(quotaTime(old.ResetAt), quotaTime(window.ResetAt)) || (old.Remaining == nil) != (window.Remaining == nil) ||
				(old.Remaining != nil && math.Abs(*old.Remaining-*window.Remaining) >= 1e-6) {
				quota.Windows[i] = viewerQuotaWindow{
					Window: old.Window, ObservedAt: old.ObservedAt, conflict: true, Status: "insufficient",
					EstimateContext: &windowusage.EstimateContext{Kind: windowusage.EstimateUnavailable, Issues: []windowusage.Issue{windowusage.IssueReadingConflict}},
				}
				continue
			}
			if window.conflict || window.moreCompleteThan(old) {
				quota.Windows[i] = window
			}
		}
	}
	if (newer.Balance != "" && quota.Balance == "") || quotaTime(newer.Observed).After(quotaTime(quota.Observed)) ||
		(quota.Balance == newer.Balance && ((quota.BalanceEstimate == nil && newer.BalanceEstimate != nil) ||
			(quota.BalanceModelPlan == nil && newer.BalanceModelPlan != nil) ||
			(len(quota.balancePlannerModels) == 0 && len(newer.balancePlannerModels) > 0))) {
		quota.Balance, quota.BalanceUnit, quota.BalanceEstimate = newer.Balance, newer.BalanceUnit, newer.BalanceEstimate
		quota.BalanceModelPlan = newer.BalanceModelPlan
		quota.balancePlannerModels = newer.balancePlannerModels
		quota.Observed = newer.Observed
	}
	if len(quota.accountPlannerModels) == 0 && len(newer.accountPlannerModels) > 0 {
		quota.accountPlannerModels = newer.accountPlannerModels
	}
	quota.LegacyAccounts = append(quota.LegacyAccounts, newer.LegacyAccounts...)
}

// A replica can carry a newer observation within the already reviewed span.
// Only a later observation or a different reset boundary can supersede it.
func (window viewerQuotaWindow) reviewPreference(old viewerQuotaWindow) (prefer, decided bool) {
	if window.ReviewedThrough == "" && old.ReviewedThrough == "" {
		return false, false
	}
	reset := quotaTime(window.ResetAt)
	if reset.IsZero() || !windowusage.MatchingReset(reset, quotaTime(old.ResetAt)) {
		return false, false
	}
	through, priorThrough := quotaTime(window.ReviewedThrough), quotaTime(old.ReviewedThrough)
	if !through.IsZero() && !priorThrough.IsZero() && !through.Equal(priorThrough) {
		return through.After(priorThrough), true
	}
	if priorThrough.IsZero() && !quotaTime(old.ObservedAt).After(through) {
		return true, true
	}
	if through.IsZero() && !quotaTime(window.ObservedAt).After(priorThrough) {
		return false, true
	}
	return false, false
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
		(old.Basis == nil && window.Basis != nil) || (len(old.plannerModels) == 0 && len(window.plannerModels) > 0)
}
