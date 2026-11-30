package main

import (
	"math"
	"slices"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/windowusage"
)

type quotaPlannerCatalog struct {
	codexLogin string
	codex      []account.ModelChoice
	agyLogin   string
	agy        []account.ModelChoice
	local      string
	prices     catalog
	custom     map[string]customRate
}

type plannerModel struct {
	ID            string                `json:"id"`
	Label         string                `json:"label"`
	Mix           *windowusage.TokenMix `json:"mix,omitempty"`
	MixSource     string                `json:"mixSource,omitempty"`
	USDPerMillion *float64              `json:"usdPerMillion,omitempty"`
	Unavailable   string                `json:"unavailable,omitempty"`
}

func (p quotaPlannerCatalog) models(item windowusage.Account, window windowusage.Estimate) []plannerModel {
	return p.poolModels(item, windowusage.AntigravityWindowPool(window.ID), window.RecentModels)
}

func (p quotaPlannerCatalog) poolModels(item windowusage.Account, quotaPool string, usage []windowusage.ModelUsage) []plannerModel {
	recent := make(map[string]windowusage.TokenMix, len(usage))
	var pool windowusage.TokenMix
	var observedModels []account.ModelChoice
	for _, observed := range usage {
		id := observed.Model
		if item.Provider == "antigravity" {
			id = account.AntigravityBaseModel(id)
		}
		if _, exists := recent[id]; !exists {
			observedModels = append(observedModels, account.ModelChoice{ID: id})
		}
		mix := recent[id]
		mix.Add(observed.Mix)
		recent[id] = mix
		pool.Add(observed.Mix)
	}
	candidates := observedModels
	switch {
	case item.Provider == "codex" && item.Hash != "" && item.Hash == p.codexLogin && len(p.codex) > 0:
		candidates = p.codex
	case item.Provider == "antigravity" && quotaPool != "" && item.Hash == p.agyLogin &&
		slices.ContainsFunc(item.Links, func(l windowusage.DeviceLink) bool { return l.ID == p.local }):
		candidates = nil
		for _, model := range p.agy {
			if windowusage.AntigravityModelPool(model.ID) == quotaPool {
				candidates = append(candidates, model)
			}
		}
		candidates = append(candidates, observedModels...)
	}
	seen := make(map[string]bool, len(candidates))
	var out []plannerModel
	for _, candidate := range candidates {
		if seen[candidate.ID] {
			continue
		}
		seen[candidate.ID] = true
		model := plannerModel{ID: candidate.ID, Label: candidate.Label}
		if model.Label == "" {
			model.Label = model.ID
		}
		if mix, ok := recent[model.ID]; ok {
			model.Mix, model.MixSource = &mix, "model"
		} else if pool.Total() > 0 {
			model.Mix, model.MixSource = &pool, "pool"
		}
		price, ok := p.prices.quote(model.ID, p.custom)
		if !ok {
			model.Unavailable = "price"
		} else if model.Mix == nil {
			model.Unavailable = "usage"
		} else if value, ok := blendTokenRate(price, *model.Mix); ok {
			model.USDPerMillion = &value
		} else {
			model.Unavailable = "price"
		}
		out = append(out, model)
	}
	return out
}

func blendTokenRate(r rate, mix windowusage.TokenMix) (float64, bool) {
	total := mix.Total()
	if total <= 0 {
		return 0, false
	}
	var blended float64
	for _, part := range []struct {
		count int64
		rate  *float64
	}{
		{mix.Input, r.InputPerMTok},
		{mix.Output, r.OutputPerMTok},
		{mix.CacheRead, r.CacheReadPerMTok},
		{mix.CacheWrite, r.CacheWrite5mPerMTok},
	} {
		if part.count == 0 {
			continue
		}
		if part.count < 0 || part.rate == nil || *part.rate < 0 {
			return 0, false
		}
		blended += float64(part.count) / float64(total) * *part.rate
	}
	return blended, !math.IsNaN(blended) && !math.IsInf(blended, 0)
}
