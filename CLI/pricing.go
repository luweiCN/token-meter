package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"maps"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	assets "github.com/luweiCN/token-meter"
)

type rate struct{ InputPerMTok, OutputPerMTok, CacheReadPerMTok, CacheWrite5mPerMTok *float64 }
type price struct {
	rate
	LongContext []struct {
		ThresholdTokens int64
		Rate            rate
	}
	Tiered *struct {
		EffectiveAfter time.Time
		PeakHoursUTC   []int
		WeekdaysOnly   bool
		Holidays       []struct{ Year, Month, Day int }
		Peak, OffPeak  rate
	}
}
type catalog struct {
	Models        map[string]price
	SchemaVersion int
	Source        string
	fingerprint   string
	aliases       map[string]price
}

func pricingCachePath(home string) string {
	return filepath.Join(home, ".token-meter", "cache", "litellm-pricing-v2.json")
}

func prices(home string) (catalog, error) {
	data, e := os.ReadFile(pricingCachePath(home))
	if os.IsNotExist(e) {
		data = assets.BundledPricing
	} else if e != nil {
		return catalog{}, e
	}
	return decodeCatalog(data)
}

// The generator and the macOS calculator use the same official price prefixes.
var pricingKeyPrefixes = []string{
	"vertex_ai/", "bedrock/", "anthropic/", "openai/", "openai-codex/", "zai/",
	"deepseek/", "gemini/", "meta/", "xai/",
	"omniroute/", "9router/", "cx/", "opencode-go/", "ocg/",
	"glm-cn/", "glm/", "antigravity/", "google-antigravity/", "zhipu-coding-plan/",
}

var pricingModelDateSuffix = regexp.MustCompile(`-[0-9]{8}$`)

func canonicalPriceKey(key string) string {
	key = strings.ToLower(key)
	for {
		prefix, _, hasProvider := strings.Cut(key, "/")
		if !hasProvider || !slices.Contains(pricingKeyPrefixes, prefix+"/") {
			break
		}
		key = key[len(prefix)+1:]
	}
	key = pricingModelDateSuffix.ReplaceAllString(key, "")
	for _, suffix := range []string{"-xhigh", "-high"} {
		if key, removed := strings.CutSuffix(key, suffix); removed {
			return key
		}
	}
	return key
}

func decodeCatalog(data []byte) (catalog, error) {
	var c catalog
	if err := json.Unmarshal(data, &c); err != nil {
		return c, err
	}
	if c.SchemaVersion != 2 || len(c.Models) == 0 {
		return c, fmt.Errorf("unsupported pricing catalog")
	}
	// Reprice cached sources when upgrading the model-key matching rule.
	c.fingerprint = fmt.Sprintf("model-keys:%x", sha256.Sum256(data))
	c.aliases = make(map[string]price, len(c.Models))
	for _, key := range slices.Sorted(maps.Keys(c.Models)) {
		canonical := canonicalPriceKey(key)
		if _, exists := c.aliases[canonical]; !exists {
			c.aliases[canonical] = c.Models[key]
		}
	}
	return c, nil
}

func (c catalog) modelPrice(model string) (price, bool) {
	key := strings.ToLower(model)
	if p, ok := c.Models[key]; ok {
		return p, true
	}
	if _, suffix, found := strings.Cut(key, "/"); found {
		if p, ok := c.Models[suffix]; ok {
			return p, true
		}
	}
	p, ok := c.aliases[canonicalPriceKey(key)]
	return p, ok
}

func (c catalog) estimate(m string, t time.Time, v Counts) (int64, bool) {
	p, ok := c.modelPrice(m)
	if !ok {
		return 0, false
	}
	r := p.rate
	if tier := p.Tiered; tier != nil {
		if !t.Before(tier.EffectiveAfter) {
			d := t.In(time.FixedZone("CST", 8*3600))
			peak := slices.Contains(tier.PeakHoursUTC, t.UTC().Hour())
			if tier.WeekdaysOnly {
				peak = peak && d.Weekday() != time.Saturday && d.Weekday() != time.Sunday
				for _, h := range tier.Holidays {
					if h.Year == d.Year() && h.Month == int(d.Month()) && h.Day == d.Day() {
						peak = false
					}
				}
			}
			if peak {
				r = tier.Peak
			} else {
				r = tier.OffPeak
			}
		}
	} else {
		for _, tier := range p.LongContext {
			if v.Input+v.CacheRead+v.CacheWrite > tier.ThresholdTokens {
				r = tier.Rate
			}
		}
	}
	var cost float64
	for _, x := range []struct {
		n int64
		p *float64
	}{{v.Input, r.InputPerMTok}, {v.Output, r.OutputPerMTok}, {v.CacheRead, r.CacheReadPerMTok}, {v.CacheWrite, r.CacheWrite5mPerMTok}} {
		if x.n == 0 {
			continue
		}
		if x.n < 0 || x.p == nil || *x.p < 0 {
			return 0, false
		}
		cost += float64(x.n) * (*x.p)
	}
	if cost >= float64(math.MaxInt64) {
		return 0, false
	}
	return int64(math.Round(cost)), true
}

type customRate struct {
	InputPerMTok        *float64 `json:"inputPerMTok"`
	OutputPerMTok       *float64 `json:"outputPerMTok"`
	CacheReadPerMTok    *float64 `json:"cacheReadPerMTok"`
	CacheWrite5mPerMTok *float64 `json:"cacheWrite5mPerMTok"`
}

func customRates(home string) map[string]customRate {
	data, err := os.ReadFile(filepath.Join(home, ".token-meter", "custom-pricing.json"))
	if err != nil {
		return nil
	}
	var entries map[string]customRate
	if json.Unmarshal(data, &entries) != nil {
		return nil
	}
	return entries
}

// quote is the base card plus an explicit custom-pricing overlay. Missing
// input or output means this model cannot price a forward estimate. Long-context
// tiers stay out of that estimate; everyday use is the base card.
func (c catalog) quote(model string, custom map[string]customRate) (rate, bool) {
	base, ok := c.modelPrice(model)
	// Grok Build records grok-4.x-build, which has no card of its own. Costing
	// already uses the base card; the estimator has to do the same. A -fast
	// id is a different product and stays unpriced.
	if !ok && strings.HasPrefix(model, "grok-") && model != "grok-build" {
		if trimmed, cut := strings.CutSuffix(model, "-build"); cut {
			base, ok = c.modelPrice(trimmed)
		}
	}
	entry, has := custom[model]
	if !has {
		if canonical, found := custom[canonicalPriceKey(model)]; found {
			entry, has = canonical, true
		}
	}
	if !has {
		if !ok {
			return rate{}, false
		}
		return base.rate, true
	}
	merge := func(over, fallback *float64) *float64 {
		if over != nil {
			return over
		}
		return fallback
	}
	var fallback rate
	if ok {
		fallback = base.rate
	}
	out := rate{
		InputPerMTok:        merge(entry.InputPerMTok, fallback.InputPerMTok),
		OutputPerMTok:       merge(entry.OutputPerMTok, fallback.OutputPerMTok),
		CacheReadPerMTok:    merge(entry.CacheReadPerMTok, fallback.CacheReadPerMTok),
		CacheWrite5mPerMTok: merge(entry.CacheWrite5mPerMTok, fallback.CacheWrite5mPerMTok),
	}
	if out.InputPerMTok == nil || out.OutputPerMTok == nil || *out.InputPerMTok < 0 || *out.OutputPerMTok < 0 {
		return rate{}, false
	}
	return out, true
}
