package main

import (
	"testing"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/windowusage"
)

func TestPlannerReusesCatalogAndScopedObservedMix(t *testing.T) {
	input, output, hit := 2.0, 10.0, 0.1
	p := quotaPlannerCatalog{
		codexLogin: "same-login",
		codex: []account.ModelChoice{
			{ID: "gpt-first", Label: "First"},
			{ID: "gpt-second", Label: "Second"},
		},
		prices: catalog{Models: map[string]price{
			"gpt-first":  {rate: rate{InputPerMTok: &input, OutputPerMTok: &output, CacheReadPerMTok: &hit}},
			"gpt-second": {rate: rate{InputPerMTok: &input, OutputPerMTok: &output}},
			"gpt-old":    {rate: rate{InputPerMTok: &input, OutputPerMTok: &output}},
		}},
	}
	window := windowusage.Estimate{Models: []windowusage.ModelUsage{
		{Model: "gpt-first", RecentMix: windowusage.TokenMix{Input: 100, CacheRead: 100},
			PromptCache: &windowusage.PromptCacheHistory{MedianHitRate: 0.65, Days: 10}},
		{Model: "gpt-old", RecentMix: windowusage.TokenMix{Output: 100}},
	}}
	models := p.models(windowusage.Account{Provider: "codex", Hash: "same-login"}, window)
	if len(models) != 2 || models[0].Label != "First" || models[0].MixSource != "model" ||
		models[0].USDPerMillion == nil || *models[0].USDPerMillion != 1.05 || models[0].PromptCache == nil || models[0].PromptCache.Days != 10 ||
		models[0].CacheReadShare == nil || *models[0].CacheReadShare != 0.5 {
		t.Fatalf("wrong cached picker or model price: %+v", models)
	}
	if models[1].MixSource != "pool" || models[1].Mix.Output != 100 || models[1].USDPerMillion != nil ||
		models[1].Unavailable != "price" || models[1].PromptCache != nil {
		t.Fatalf("missing cache price was not surfaced: %+v", models[1])
	}
	other := p.models(windowusage.Account{Provider: "codex", Hash: "other-login"}, window)
	if len(other) != 2 || other[1].ID != "gpt-old" {
		t.Fatalf("picker for another account was reused: %+v", other)
	}
}

func TestPlannerOffersOfficialAGYModelsBeforeUsage(t *testing.T) {
	p := quotaPlannerCatalog{
		local: "local",
		agy: []account.ModelChoice{
			{ID: "gemini-4-neon", Label: "Gemini 4 Neon"},
			{ID: "claude-opus-5-5", Label: "Claude Opus 5.5"},
		},
	}
	input, output := 3.0, 15.0
	p.prices = catalog{Models: map[string]price{
		"claude-opus-5-5": {rate: rate{InputPerMTok: &input, OutputPerMTok: &output}},
	}}
	account := windowusage.Account{Provider: "antigravity", Links: []windowusage.DeviceLink{{ID: "local"}}}
	window := windowusage.Estimate{ID: "3p-weekly"}
	models := p.models(account, window)
	if len(models) != 1 || models[0].ID != "claude-opus-5-5" || models[0].Unavailable != "usage" || models[0].USDPerMillion != nil {
		t.Fatalf("wrong third-party options before usage: %+v", models)
	}
	window.Models = []windowusage.ModelUsage{{Model: "claude-opus-5-5", HistoricalMix: windowusage.TokenMix{Input: 1, Output: 1}}}
	models = p.models(account, window)
	if len(models) != 1 || models[0].MixSource != "history" || models[0].USDPerMillion == nil || *models[0].USDPerMillion != 9 {
		t.Fatalf("third-party usage was not associated with the base model: %+v", models)
	}
}
