package main

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"regexp"
	"slices"
	"strings"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

const (
	tokenPlanKey      = "token-plan.active."
	budgetBasisPoints = 10_000
	maxPlanNumber     = 1<<53 - 1
)

type tokenPlanEntry struct {
	ModelID  string `json:"modelId"`
	Mode     string `json:"mode"`
	Quantity *int64 `json:"quantity,omitempty"`
	Pool     string `json:"pool,omitempty"`
}

type tokenPlan struct {
	ID      string           `json:"id"`
	Name    string           `json:"name"`
	Entries []tokenPlanEntry `json:"entries"`
}

type tokenPlanAllocation struct {
	ModelID         string                          `json:"modelId"`
	Label           string                          `json:"label"`
	Mode            string                          `json:"mode"`
	Tokens          *int64                          `json:"tokens,omitempty"`
	CostMicros      *int64                          `json:"costMicros,omitempty"`
	APIPrice        *windowPrice                    `json:"apiPrice,omitempty"`
	USDPerMillion   *float64                        `json:"usdPerMillion,omitempty"`
	CacheReadTokens *int64                          `json:"cacheReadTokens,omitempty"`
	PromptCache     *windowusage.PromptCacheHistory `json:"promptCache,omitempty"`
	Issue           string                          `json:"issue,omitempty"`
}

type tokenPlanEstimate struct {
	BudgetMicros     *int64                `json:"budgetMicros,omitempty"`
	DifferenceMicros *int64                `json:"differenceMicros,omitempty"`
	TotalTokens      *int64                `json:"totalTokens,omitempty"`
	TotalCostMicros  *int64                `json:"totalCostMicros,omitempty"`
	Allocations      []tokenPlanAllocation `json:"allocations"`
	Error            string                `json:"error,omitempty"`
}

type tokenPlanResult struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	tokenPlanEstimate
}

type tokenPlanScope struct {
	BudgetMicros *int64         `json:"budgetMicros,omitempty"`
	Models       []plannerModel `json:"models"`
}

func (plan tokenPlan) result(pool string, scope tokenPlanScope) *tokenPlanResult {
	var entries []tokenPlanEntry
	for _, entry := range plan.Entries {
		if entry.Pool == pool {
			entries = append(entries, entry)
		}
	}
	if len(entries) == 0 {
		return nil
	}
	return &tokenPlanResult{ID: plan.ID, Name: plan.Name, tokenPlanEstimate: estimateTokenPlan(entries, scope)}
}

func estimateTokenPlan(entries []tokenPlanEntry, scope tokenPlanScope) tokenPlanEstimate {
	result := tokenPlanEstimate{BudgetMicros: scope.BudgetMicros, Allocations: []tokenPlanAllocation{}}
	invalid := func(message string) tokenPlanEstimate {
		result.Error = message
		return result
	}
	if len(entries) == 0 {
		return invalid("请选择模型")
	}
	lastShare := -1
	for index, entry := range slices.Backward(entries) {
		if entry.Mode == "share" {
			lastShare = index
			break
		}
	}
	auto := -1
	if slices.ContainsFunc(entries, func(entry tokenPlanEntry) bool { return entry.Mode == "tokens" }) {
		auto = lastShare
	}
	models := make(map[string]plannerModel, len(scope.Models))
	for _, model := range scope.Models {
		models[model.ID] = model
	}
	seen := make(map[string]bool, len(entries))
	shares := make([]int64, len(entries))
	rows := make([]tokenPlanAllocation, len(entries))
	var shareTotal, fixed int64
	fixedUnpriced := false
	for index, entry := range entries {
		if entry.ModelID == "" {
			return invalid("请选择模型")
		}
		if seen[entry.ModelID] {
			return invalid("每个模型只能添加一次")
		}
		seen[entry.ModelID] = true
		model := models[entry.ModelID]
		row := tokenPlanAllocation{
			ModelID: entry.ModelID, Label: model.Label, Mode: entry.Mode, PromptCache: model.PromptCache,
			APIPrice: model.APIPrice, USDPerMillion: model.USDPerMillion,
		}
		rate := model.USDPerMillion
		switch {
		case model.ID == "":
			row.Label, row.Issue = entry.ModelID, "暂未获取该模型"
		case rate == nil || *rate < 0 || math.IsNaN(*rate) || math.IsInf(*rate, 0):
			row.Issue = "API 单价不完整"
			if model.Unavailable == "usage" {
				row.Issue = "暂无用量比例"
			}
		}
		switch entry.Mode {
		case "tokens":
			if entry.Quantity == nil || *entry.Quantity <= 0 || *entry.Quantity > maxPlanNumber {
				return invalid("请输入有效的百万 Token 数量")
			}
			row.Tokens = entry.Quantity
			if row.Issue != "" {
				fixedUnpriced = true
			} else {
				cost := math.Round(float64(*entry.Quantity) * *rate)
				if cost > float64(maxPlanNumber-fixed) {
					return invalid("预计费用超出可计算范围")
				}
				amount := int64(cost)
				row.CostMicros = &amount
				fixed += amount
			}
		case "share":
			if index != auto {
				if entry.Quantity == nil || *entry.Quantity < 0 || *entry.Quantity > budgetBasisPoints {
					return invalid("请输入 0% 到 100% 的预算比例")
				}
				shares[index] = *entry.Quantity
				shareTotal += *entry.Quantity
			}
		default:
			return invalid("请选择分配方式")
		}
		rows[index] = row
	}
	if auto >= 0 {
		if shareTotal > budgetBasisPoints {
			return invalid("手动分配的比例合计需在 100% 以内")
		}
		shares[auto] = budgetBasisPoints - shareTotal
	} else if lastShare >= 0 && shareTotal != budgetBasisPoints {
		return invalid("预算比例合计需为 100%")
	}
	var remaining, cumulativeShare, allocated, total int64
	hasBudget := scope.BudgetMicros != nil && !fixedUnpriced
	if hasBudget {
		if *scope.BudgetMicros < 0 || *scope.BudgetMicros > maxPlanNumber {
			return invalid("额度预算超出可计算范围")
		}
		remaining = max(0, *scope.BudgetMicros-fixed)
	}
	complete := true
	for index := range rows {
		row := &rows[index]
		model := models[row.ModelID]
		if row.Mode == "share" && hasBudget {
			cumulativeShare += shares[index]
			used := (remaining/budgetBasisPoints)*cumulativeShare + (remaining%budgetBasisPoints)*cumulativeShare/budgetBasisPoints
			cost := used - allocated
			row.CostMicros = &cost
			allocated = used
			if row.Issue == "" {
				switch {
				case cost == 0:
					zero := int64(0)
					row.Tokens = &zero
				case *model.USDPerMillion == 0:
					row.Issue = "加权单价为零，请填写固定 Token"
				default:
					count := math.Floor(float64(cost) / *model.USDPerMillion)
					if count > maxPlanNumber {
						return invalid("预计 Token 超出可计算范围")
					}
					tokens := int64(count)
					row.Tokens = &tokens
				}
			}
		}
		if row.Mode == "share" && !hasBudget && row.Issue == "" {
			row.Issue = "暂无可分配的 API 预算"
		}
		if row.Tokens == nil || row.Issue != "" {
			complete = false
			continue
		}
		if *row.Tokens > maxPlanNumber-total {
			return invalid("预计 Token 超出可计算范围")
		}
		total += *row.Tokens
		if share := model.CacheReadShare; model.MixSource != "pool" && share != nil && *share >= 0 && *share <= 1 {
			cached := int64(math.Round(float64(*row.Tokens) * *share))
			row.CacheReadTokens = &cached
		}
	}
	if hasBudget {
		value := *scope.BudgetMicros - fixed - allocated
		result.DifferenceMicros = &value
	}
	if !fixedUnpriced && (lastShare < 0 || hasBudget) {
		cost := fixed + allocated
		result.TotalCostMicros = &cost
	}
	if complete {
		result.TotalTokens = &total
	}
	result.Allocations = rows
	return result
}

func readTokenPlanPayload(input io.Reader, target any) error {
	decoder := json.NewDecoder(io.LimitReader(input, 256<<10))
	if err := decoder.Decode(target); err != nil {
		return err
	}
	if decoder.Decode(new(any)) != io.EOF {
		return errors.New("invalid token plan payload")
	}
	return nil
}

var tokenPlanProvider = regexp.MustCompile(`^[a-z][a-z0-9-]{0,63}$`)

func (s *Store) writeActiveTokenPlan(provider string, plan *tokenPlan) (bool, error) {
	if !tokenPlanProvider.MatchString(provider) {
		return false, errors.New("invalid token plan provider")
	}
	value := ""
	if plan != nil {
		if len(plan.ID) == 0 || len(plan.ID) > 128 || strings.TrimSpace(plan.Name) == "" || len(plan.Name) > 240 ||
			len(plan.Entries) == 0 || len(plan.Entries) > 250 {
			return false, errors.New("invalid token plan")
		}
		byPool := map[string][]tokenPlanEntry{}
		for _, entry := range plan.Entries {
			if len(entry.ModelID) > 256 || (entry.Pool != "" && entry.Pool != "gemini" && entry.Pool != "3p" && entry.Pool != "other") {
				return false, errors.New("invalid token plan entry")
			}
			byPool[entry.Pool] = append(byPool[entry.Pool], entry)
		}
		for _, entries := range byPool {
			if check := estimateTokenPlan(entries, tokenPlanScope{}); check.Error != "" {
				return false, errors.New(check.Error)
			}
		}
		data, err := json.Marshal(plan)
		if err != nil {
			return false, err
		}
		value = string(data)
	}
	if s.setting(tokenPlanKey+provider, "") == value {
		return false, nil
	}
	return true, s.set(tokenPlanKey+provider, value)
}

func (s *Store) activeTokenPlans() map[string]tokenPlan {
	plans := map[string]tokenPlan{}
	rows, err := s.db.Query(`SELECT k,v FROM settings WHERE k LIKE ? AND v!=''`, tokenPlanKey+"%")
	if err != nil {
		return plans
	}
	defer rows.Close()
	for rows.Next() {
		var key, value string
		var plan tokenPlan
		if rows.Scan(&key, &value) == nil && json.Unmarshal([]byte(value), &plan) == nil && plan.ID != "" {
			plans[strings.TrimPrefix(key, tokenPlanKey)] = plan
		}
	}
	return plans
}
