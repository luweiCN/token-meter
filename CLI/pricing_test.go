package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	assets "github.com/luweiCN/token-meter"
)

func TestOfficialPriceKeysMatchUsageModels(t *testing.T) {
	home := t.TempDir()
	data := []byte(`{"schemaVersion":2,"models":{
		"gemini/gemini-4-neon":{"inputPerMTok":3,"outputPerMTok":15,"cacheReadPerMTok":0.15},
		"vertex_ai/gemini-4-neon":{"inputPerMTok":4,"outputPerMTok":20,"cacheReadPerMTok":0.20},
		"github_copilot/gemini-4-neon":{"inputPerMTok":12,"outputPerMTok":60,"cacheReadPerMTok":1},
		"azure_ai/private-model":{"inputPerMTok":12,"outputPerMTok":60},
		"xai/grok-4.7-build":{"inputPerMTok":2,"outputPerMTok":6,"cacheReadPerMTok":0.5}
	}}`)
	writeTestFile(t, filepath.Join(home, ".token-meter", "cache", "litellm-pricing-v2.json"), data)
	c, err := prices(home)
	check(t, err)
	v := Counts{Input: 7, Output: 5, CacheRead: 11}
	if cost, ok := c.estimate("gemini-4-neon", time.Now(), v); !ok || cost != 98 {
		t.Fatalf("Gemini Neon official price: %d, %v", cost, ok)
	}
	if cost, ok := c.estimate("grok-4.7-build", time.Now(), v); !ok || cost != 50 {
		t.Fatalf("Grok Build specific price: %d, %v", cost, ok)
	}
	if _, ok := c.estimate("private-model", time.Now(), Counts{Input: 10}); ok {
		t.Fatal("third-party price leaked onto a bare model name")
	}
}

func TestAntigravityClaudeEffortUsesBasePrice(t *testing.T) {
	c, err := decodeCatalog([]byte(`{"schemaVersion":2,"models":{
		"anthropic/claude-sonnet-5-5":{"inputPerMTok":2,"outputPerMTok":10,"cacheReadPerMTok":0.2,"cacheWrite5mPerMTok":2.5},
		"claude-opus-5-5":{"inputPerMTok":4,"outputPerMTok":20},
		"mistral":{"inputPerMTok":1,"outputPerMTok":5}
	}}`))
	check(t, err)
	counts := Counts{Input: 1000, Output: 500, CacheRead: 1000, CacheWrite: 100}
	for _, model := range []string{
		"claude-sonnet-5-5-low", "claude-sonnet-5-5-medium", "agy/claude-sonnet-5-5-high",
		"agy/claude-sonnet-5-5-tiered-medium", "antigravity/claude-sonnet-5-5-max",
	} {
		if cost, ok := c.estimate(model, time.Now(), counts); !ok || cost != 7450 {
			t.Errorf("%s: got %d (%v), want 7450", model, cost, ok)
		}
	}
	if cost, ok := c.estimate("agy/claude-opus-5-5-low", time.Now(), Counts{Input: 1000}); !ok || cost != 4000 {
		t.Errorf("Claude Opus effort: got %d (%v), want 4000", cost, ok)
	}
	if _, ok := c.estimate("mistral-medium", time.Now(), Counts{Input: 1000}); ok {
		t.Fatal("treated a different model as a reasoning setting")
	}
}

func TestPricingRefreshRetainsCacheUntilSnapshotVerified(t *testing.T) {
	home := t.TempDir()
	path := pricingCachePath(home)
	old := []byte(`{"schemaVersion":2,"models":{"old":{"inputPerMTok":1,"outputPerMTok":5}}}`)
	writeTestFile(t, path, old)
	checksum := fmt.Sprintf("%x  litellm-pricing-v2.json\n", sha256.Sum256(assets.BundledPricing))
	snapshot := []byte("incomplete download")
	downloads := 0
	client := &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		var data []byte
		switch r.URL.String() {
		case pricingSnapshotURL + ".sha256":
			data = []byte(checksum)
		case pricingSnapshotURL:
			downloads++
			data = snapshot
		default:
			return nil, fmt.Errorf("unexpected URL %q", r.URL)
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(bytes.NewReader(data))}, nil
	})}
	ctx := context.Background()
	if refreshPrices(ctx, client, home) == nil {
		t.Fatal("accepted damaged pricing snapshot")
	}
	if data, err := os.ReadFile(path); err != nil || !bytes.Equal(data, old) {
		t.Fatalf("damaged snapshot replaced the cache: %v", err)
	}
	snapshot = assets.BundledPricing
	check(t, refreshPrices(ctx, client, home))
	check(t, refreshPrices(ctx, client, home))
	data, err := os.ReadFile(path)
	check(t, err)
	if !bytes.Equal(data, snapshot) || downloads != 2 {
		t.Fatalf("verified snapshot was not reused: downloads=%d", downloads)
	}
}
