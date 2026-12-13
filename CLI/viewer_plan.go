package main

import (
	"context"
	"database/sql"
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
	scope, err := s.viewerPlanScopeContext(r.Context(), query, day(time.Now()))
	if err != nil {
		if errors.Is(err, errUnknownQuotaAccount) || errors.Is(err, errUnknownQuotaWindow) {
			http.Error(w, err.Error(), http.StatusNotFound)
		} else {
			http.Error(w, "quota plan unavailable", http.StatusServiceUnavailable)
		}
		return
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

func (s *Store) viewerPlanScope(query viewerPlanRequest, date string) (tokenPlanScope, error) {
	return s.viewerPlanScopeContext(context.Background(), query, date)
}

func (s *Store) viewerPlanScopeContext(ctx context.Context, query viewerPlanRequest, date string) (tokenPlanScope, error) {
	type planSnapshot struct {
		usage  Report
		report windowReport
	}
	loaded, err := retryReadOnly(ctx, func(ctx context.Context) (planSnapshot, error) {
		tx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return planSnapshot{}, err
		}
		defer tx.Rollback()
		var usage Report
		var codexQuotas []Quota
		if query.Account != "" {
			snaps, err := s.calendarUsage(tx, "", date, date)
			if err != nil {
				return planSnapshot{}, err
			}
			usage, err = s.reportSnapshots(snaps, "", date, date)
			if err != nil {
				return planSnapshot{}, err
			}
			codexQuotas = snapshotProviderQuotas(snaps, "codex")
		}
		filter := usage.viewerWindowFilter(date)
		filter.viewerCodex = codexQuotas
		filter.viewerPlanner, filter.provider, filter.viewerWindow = true, query.Provider, query.Window
		filter.viewerProviderModels = query.Account == "" || (query.Provider != "antigravity" && query.Provider != "codex")
		report, err := s.windowReportTx(ctx, tx, filter)
		if err != nil {
			return planSnapshot{}, err
		}
		if err := tx.Commit(); err != nil {
			return planSnapshot{}, err
		}
		return planSnapshot{usage: usage, report: report}, nil
	})
	if err != nil {
		return tokenPlanScope{}, err
	}
	usage, report := loaded.usage, loaded.report
	scope := tokenPlanScope{Models: report.viewerModels}
	if query.Account == "" {
		return scope, nil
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
	row := rows[index]
	if query.Balance && row.Balance != "" {
		if query.Provider == "codex" {
			scope.Models = row.balancePlannerModels
		}
		if row.BalanceEstimate != nil {
			scope.BudgetMicros = row.BalanceEstimate.CostMicros
		}
		return scope, nil
	}
	for _, window := range row.Windows {
		if window.ID != query.Window {
			continue
		}
		switch query.Provider {
		case "antigravity":
			scope.Models = window.plannerModels
		case "codex":
			scope.Models = window.plannerModels
			if scope.Models == nil && !window.conflict {
				scope.Models = row.accountPlannerModels
			}
		}
		if window.Estimate != nil {
			scope.BudgetMicros = window.Estimate.FullCostMicros
		}
		return scope, nil
	}
	return tokenPlanScope{}, errUnknownQuotaWindow
}
