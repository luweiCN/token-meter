package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strings"
	"time"
)

var (
	errUnknownQuotaAccount = errors.New("unknown quota account")
	errUnknownQuotaWindow  = errors.New("unknown quota window")
)

type viewerPlanRequest struct {
	Provider string     `json:"provider"`
	Account  string     `json:"account"`
	Window   string     `json:"window,omitempty"`
	Balance  bool       `json:"balance,omitempty"`
	Plan     *tokenPlan `json:"plan,omitempty"`
}

type viewerPlanModel struct {
	ID    string `json:"id"`
	Label string `json:"label"`
}

type viewerPlanResponse struct {
	Models       []viewerPlanModel `json:"models"`
	BudgetMicros *int64            `json:"budgetMicros,omitempty"`
	Estimate     *tokenPlanResult  `json:"estimate,omitempty"`
}

func (query viewerPlanRequest) valid() bool {
	if !tokenPlanProvider.MatchString(query.Provider) || len(query.Account) > 256 || len(query.Window) > 128 {
		return false
	}
	if query.Account == "" {
		if query.Balance || query.Window != "" || defaultPlanModels[query.Provider] == nil {
			return false
		}
	} else if (query.Window == "") != query.Balance {
		return false
	}
	if query.Plan == nil {
		return true
	}
	plan := query.Plan
	return plan.ID != "" && len(plan.ID) <= 128 && strings.TrimSpace(plan.Name) != "" && len(plan.Name) <= 240 &&
		len(plan.Entries) > 0 && len(plan.Entries) <= 24 && !slices.ContainsFunc(plan.Entries, func(entry tokenPlanEntry) bool {
		return entry.Pool != "" || entry.ModelID == "" || len(entry.ModelID) > 256 || (query.Account == "" && entry.Mode != "tokens")
	})
}

func (s *Store) previewViewerPlan(w http.ResponseWriter, r *http.Request) {
	var query viewerPlanRequest
	if err := readTokenPlanPayload(http.MaxBytesReader(w, r.Body, 64<<10), &query); err != nil || !query.valid() {
		http.Error(w, "invalid quota plan", http.StatusBadRequest)
		return
	}
	date := day(time.Now())
	report, err := s.windowReport(windowFilter{
		viewerQuotas: true, viewerDay: date, viewerPlanner: true, provider: query.Provider, viewerWindow: query.Window,
	})
	if err != nil {
		http.Error(w, "quota plan unavailable", http.StatusServiceUnavailable)
		return
	}
	scope := tokenPlanScope{Models: report.viewerModels}
	if query.Account != "" {
		scope, err = s.viewerPlanScope(query, report, date)
		if err != nil {
			if errors.Is(err, errUnknownQuotaAccount) || errors.Is(err, errUnknownQuotaWindow) {
				http.Error(w, err.Error(), http.StatusNotFound)
			} else {
				http.Error(w, "quota plan unavailable", http.StatusServiceUnavailable)
			}
			return
		}
	}
	result := viewerPlanResponse{Models: make([]viewerPlanModel, 0, len(scope.Models)), BudgetMicros: scope.BudgetMicros}
	for _, model := range scope.Models {
		result.Models = append(result.Models, viewerPlanModel{ID: model.ID, Label: model.Label})
	}
	if query.Plan != nil {
		result.Estimate = query.Plan.result("", scope)
	}
	_ = json.NewEncoder(w).Encode(result)
}

func (s *Store) viewerPlanScope(query viewerPlanRequest, report windowReport, date string) (tokenPlanScope, error) {
	usage, err := s.report("", date, date)
	if err != nil {
		return tokenPlanScope{}, err
	}
	var quotas []Quota
	for _, quota := range usage.viewerQuotaInputs() {
		if quota.Provider == query.Provider {
			quotas = append(quotas, quota)
		}
	}
	rows := assembleViewerQuotas(quotas, report)
	index := slices.IndexFunc(rows, func(row viewerQuota) bool { return row.Account == query.Account })
	if index < 0 {
		index = slices.IndexFunc(rows, func(row viewerQuota) bool { return slices.Contains(row.LegacyAccounts, query.Account) })
	}
	if index < 0 {
		return tokenPlanScope{}, errUnknownQuotaAccount
	}
	scope := tokenPlanScope{Models: report.viewerModels}
	row := rows[index]
	if query.Balance && row.Balance != "" {
		if row.BalanceEstimate != nil {
			scope.BudgetMicros = row.BalanceEstimate.CostMicros
		}
		return scope, nil
	}
	for _, window := range row.Windows {
		if window.ID != query.Window {
			continue
		}
		if query.Provider == "antigravity" {
			scope.Models = window.plannerModels
		}
		if window.Estimate != nil {
			scope.BudgetMicros = window.Estimate.FullCostMicros
		}
		return scope, nil
	}
	return tokenPlanScope{}, errUnknownQuotaWindow
}
