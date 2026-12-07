package main

import "testing"

func TestTokenPlanReservesFixedWorkAndEstimatesCacheOnSamePricedMix(t *testing.T) {
	models := []plannerModel{
		{ID: "a", Label: "A", USDPerMillion: new(0.05), CacheReadShare: new(0.8)},
		{ID: "b", Label: "B", USDPerMillion: new(0.5), CacheReadShare: new(0.6), MixSource: "pool"},
	}
	entries := []tokenPlanEntry{
		{ModelID: "a", Mode: "tokens", Quantity: new(int64(70_000_000_000))},
		{ModelID: "b", Mode: "share"},
	}
	for _, item := range []struct{ budget, shareTokens, difference int64 }{
		{10_000_000_000, 13_000_000_000, 0},
		{5_000_000_000, 3_000_000_000, 0},
		{2_000_000_000, 0, -1_500_000_000},
	} {
		result := estimateTokenPlan(entries, tokenPlanScope{BudgetMicros: &item.budget, Models: models})
		if result.Error != "" || result.DifferenceMicros == nil || *result.DifferenceMicros != item.difference || len(result.Allocations) != 2 {
			t.Fatalf("budget result: %+v", result)
		}
		fixed, share := result.Allocations[0], result.Allocations[1]
		if fixed.CacheReadTokens == nil || *fixed.CacheReadTokens != 56_000_000_000 || share.CacheReadTokens != nil ||
			share.Tokens == nil || *share.Tokens != item.shareTokens || result.TotalTokens == nil || *result.TotalTokens != 70_000_000_000+item.shareTokens {
			t.Fatalf("allocations: %+v, %+v", fixed, share)
		}
	}
	models[0].USDPerMillion, models[0].Unavailable = nil, "usage"
	pending := estimateTokenPlan(entries, tokenPlanScope{BudgetMicros: new(int64(10_000_000_000)), Models: models})
	if pending.Allocations[0].Issue != "暂无用量比例" || pending.Allocations[1].CostMicros != nil || pending.DifferenceMicros != nil {
		t.Fatalf("unpriced target must block allocating the rest: %+v", pending)
	}
}

func TestTokenPlanRequiresSharesToCoverBudget(t *testing.T) {
	entries := []tokenPlanEntry{
		{ModelID: "a", Mode: "share", Quantity: new(int64(2500))},
		{ModelID: "b", Mode: "share", Quantity: new(int64(7500))},
	}
	scope := tokenPlanScope{BudgetMicros: new(int64(101)), Models: []plannerModel{
		{ID: "a", Label: "A", USDPerMillion: new(0.5)}, {ID: "b", Label: "B", USDPerMillion: new(0.25)},
	}}
	result := estimateTokenPlan(entries, scope)
	if result.Error != "" || *result.Allocations[0].CostMicros != 25 || *result.Allocations[1].CostMicros != 76 ||
		*result.Allocations[0].Tokens != 50 || *result.Allocations[1].Tokens != 304 {
		t.Fatalf("remaining micros should land in the final share: %+v", result)
	}
	entries[1].Quantity = new(int64(7400))
	result = estimateTokenPlan(entries, scope)
	if result.Error != "预算比例合计需为 100%" || len(result.Allocations) != 0 {
		t.Fatalf("invalid shares: %+v", result)
	}
}
