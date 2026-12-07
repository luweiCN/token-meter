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
		scope.BudgetMicros, err = s.viewerPlanBudget(query, report, date)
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

func (s *Store) viewerPlanBudget(query viewerPlanRequest, report windowReport, date string) (*int64, error) {
	usage, err := s.report("", date, date)
	if err != nil {
		return nil, err
	}
	var quotas []Quota
	for _, quota := range usage.Quotas {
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
		return nil, errUnknownQuotaAccount
	}
	row := rows[index]
	if query.Balance && row.Balance != "" {
		if row.BalanceEstimate != nil {
			return row.BalanceEstimate.CostMicros, nil
		}
		return nil, nil
	} else if index := slices.IndexFunc(row.Windows, func(window viewerQuotaWindow) bool { return window.ID == query.Window }); index >= 0 {
		if estimate := row.Windows[index].Estimate; estimate != nil {
			return estimate.FullCostMicros, nil
		}
		return nil, nil
	}
	return nil, errUnknownQuotaWindow
}
