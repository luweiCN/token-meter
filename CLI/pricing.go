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
