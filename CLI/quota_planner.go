package main

import (
	"maps"
	"math"
	"slices"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/windowusage"
)

var defaultPlanModels = map[string][]account.ModelChoice{
	"claude-code": {
		{ID: "claude-sonnet-5-5", Label: "Claude Sonnet 5.5"},
		{ID: "claude-opus-5-5", Label: "Claude Opus 5.5"},
		{ID: "claude-haiku-5-5", Label: "Claude Haiku 5.5"},
		{ID: "claude-fable-5-2", Label: "Claude Fable 5.2"},
	},
	"codex": {
		{ID: "gpt-6.2-sol", Label: "GPT-6.2 Sol"},
		{ID: "gpt-6.2-astra", Label: "GPT-6.2 Astra"},
		{ID: "gpt-6.1-terra", Label: "GPT-6.1 Terra"},
	},
}

func planningProviders() []string {
	return slices.Sorted(maps.Keys(defaultPlanModels))
}

type quotaPlannerCatalog struct {
	codexLogin string
	codex      []account.ModelChoice
	agyLogin   string
	agy        []account.ModelChoice
	local      string
	prices     catalog
	custom     map[string]customRate
	plans      map[string]tokenPlan
}

func (s *Store) plannerCatalog(priceBook catalog, custom map[string]customRate, plans map[string]tokenPlan) *quotaPlannerCatalog {
	login, _ := account.CodexLogin(s.home)
	agy, agyLogin := account.AntigravityModels(s.home)
	return &quotaPlannerCatalog{
		codexLogin: login, codex: account.CodexModels(s.home), prices: priceBook, custom: custom,
		agy: agy, agyLogin: agyLogin, local: s.id, plans: plans,
	}
}

type plannerModel struct {
	ID             string                          `json:"id"`
	Label          string                          `json:"label"`
	Mix            *windowusage.TokenMix           `json:"mix,omitempty"`
	MixSource      string                          `json:"mixSource,omitempty"`
	PromptCache    *windowusage.PromptCacheHistory `json:"promptCache,omitempty"`
	CacheReadShare *float64                        `json:"cacheReadShare,omitempty"`
	USDPerMillion  *float64                        `json:"usdPerMillion,omitempty"`
	APIPrice       *windowPrice                    `json:"apiPrice,omitempty"`
	Unavailable    string                          `json:"unavailable,omitempty"`
}

func (p quotaPlannerCatalog) models(item windowusage.Account, window windowusage.Estimate) []plannerModel {
	return p.poolModels(item, window.ID, window.Models)
}

func (p quotaPlannerCatalog) poolModels(item windowusage.Account, window string, usage []windowusage.ModelUsage) []plannerModel {
	observedModels := make([]account.ModelChoice, 0, len(usage))
	for _, observed := range usage {
		observedModels = append(observedModels, account.ModelChoice{ID: observed.Model})
	}
	var published []account.ModelChoice
	switch {
	case item.Provider == "codex" && item.Hash != "" && item.Hash == p.codexLogin && len(p.codex) > 0:
		return p.rateModels(p.codex, usage)
	case item.Provider == "antigravity" && window != "" && item.Hash == p.agyLogin &&
		slices.ContainsFunc(item.Links, func(l windowusage.DeviceLink) bool { return l.ID == p.local }):
		published = p.agy
	case item.Provider == "claude-code" || len(observedModels) == 0:
		published = defaultPlanModels[item.Provider]
	}
	return p.rateModels(planChoices(item.Provider, window, published, observedModels), usage)
}

func (p quotaPlannerCatalog) viewerModels(now time.Time, provider, window string, rows []windowusage.Usage) []plannerModel {
	scoped := make([]windowusage.Usage, 0, len(rows))
	for _, row := range rows {
		if windowusage.ModelMatchesWindow(provider, window, row.Model) {
			scoped = append(scoped, row)
		}
	}
	history := windowusage.PlannerModelUsage(now, provider, scoped)
	published := defaultPlanModels[provider]
	switch provider {
	case "codex":
		if len(p.codex) != 0 || len(history) != 0 {
			published = p.codex
		}
	case "antigravity":
		published = p.agy
	}
	observed := make([]account.ModelChoice, 0, len(history))
	for _, model := range history {
		observed = append(observed, account.ModelChoice{ID: model.Model})
	}
	return p.rateModels(planChoices(provider, window, published, observed), history)
}

func planChoices(provider, window string, published, observed []account.ModelChoice) []account.ModelChoice {
	choices := make([]account.ModelChoice, 0, len(published)+len(observed))
	for _, models := range [][]account.ModelChoice{published, observed} {
		for _, model := range models {
			if provider == "claude-code" && !strings.HasPrefix(account.AntigravityBaseModel(model.ID), "claude-") {
				continue
			}
			if windowusage.ModelMatchesWindow(provider, window, model.ID) {
				choices = append(choices, model)
			}
		}
	}
	return choices
}

func (p quotaPlannerCatalog) rateModels(candidates []account.ModelChoice, usage []windowusage.ModelUsage) []plannerModel {
	history := make(map[string]windowusage.ModelUsage, len(usage))
	var pool windowusage.TokenMix
	for _, observed := range usage {
		history[observed.Model] = observed
		pool.Add(observed.RecentMix)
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
		observed := history[model.ID]
		model.PromptCache = observed.PromptCache
		switch {
		case observed.RecentMix.Total() > 0:
			model.Mix, model.MixSource = &observed.RecentMix, "model"
		case observed.HistoricalMix.Total() > 0:
			model.Mix, model.MixSource = &observed.HistoricalMix, "history"
		case pool.Total() > 0:
			model.Mix, model.MixSource = &pool, "pool"
		}
		if model.Mix != nil {
			share := float64(model.Mix.CacheRead) / float64(model.Mix.Total())
			model.CacheReadShare = &share
		}
		price, ok := p.prices.quote(model.ID, p.custom)
		if ok {
			card := price.windowPrice(model.ID)
			model.APIPrice = &card
		}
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
