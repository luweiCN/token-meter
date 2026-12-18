package windowusage

import (
	"sort"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
)

type TokenMix struct {
	Input      int64 `json:"input"`
	Output     int64 `json:"output"`
	CacheRead  int64 `json:"cacheRead"`
	CacheWrite int64 `json:"cacheWrite"`
}

func (m TokenMix) Total() int64 {
	return m.PromptTotal() + m.Output
}

func (m TokenMix) PromptTotal() int64 {
	return m.Input + m.CacheRead + m.CacheWrite
}

func (m *TokenMix) Add(other TokenMix) {
	m.Input += other.Input
	m.Output += other.Output
	m.CacheRead += other.CacheRead
	m.CacheWrite += other.CacheWrite
}

type ModelUsage struct {
	Model         string
	RecentMix     TokenMix
	HistoricalMix TokenMix
	PromptCache   *PromptCacheHistory
}

type PromptCacheHistory struct {
	MedianHitRate float64 `json:"medianHitRate"`
	Days          int     `json:"days"`
}

type WindowUsage struct {
	From    time.Time          `json:"from"`
	Through time.Time          `json:"through"`
	Partial bool               `json:"partial,omitempty"`
	Models  []WindowModelUsage `json:"models"`
}

type WindowModelUsage struct {
	Model        string   `json:"model"`
	Tokens       int64    `json:"tokens"`
	CostMicros   int64    `json:"costMicros"`
	UnknownCost  int64    `json:"unknownCost,omitempty"`
	CacheHitRate *float64 `json:"cacheHitRate,omitempty"`
}

func recordedWindowUsage(now time.Time, first, latest Reading, priorReadingAt time.Time, usage []Usage) *WindowUsage {
	from, through := first.At, latest.usageThrough(now)
	partial := true
	if latest.ResetAt.After(latest.At) {
		if latest.ResetAt.Before(through) {
			through = latest.ResetAt
		}
		if start := latest.ResetAt.Add(-latest.Duration); latest.Duration > 0 && !start.After(latest.At) && start.After(priorReadingAt) {
			from, partial = start, false
		}
	} else if latest.At.Before(through) {
		through = latest.At
	}
	if from.After(through) {
		return nil
	}
	until := through
	if through.Before(now) {
		until = time.Unix(bucketUnix(through), 0)
	}
	type totals struct {
		row WindowModelUsage
		mix TokenMix
	}
	byModel := make(map[string]*totals)
	for _, row := range usage {
		if row.Daily || row.Start.Before(from) || !row.Start.Before(until) || (row.Tokens <= 0 && row.CostMicros <= 0 && row.UnknownCost == 0) {
			continue
		}
		model := usageModelName(latest.Provider, row.Model)
		if model == "" {
			model = "unknown"
		}
		item := byModel[model]
		if item == nil {
			item = &totals{row: WindowModelUsage{Model: model}}
			byModel[model] = item
		}
		item.row.Tokens += row.Tokens
		item.row.CostMicros += row.CostMicros
		item.row.UnknownCost += row.UnknownCost
		item.mix.Add(row.tokenMix())
	}
	// An unused allowance may have no scheduled reset until its first use.
	if latest.ResetAt.IsZero() && latest.Used == 0 && len(byModel) == 0 {
		partial = false
	}
	result := &WindowUsage{From: from, Through: through, Partial: partial, Models: make([]WindowModelUsage, 0, len(byModel))}
	for _, item := range byModel {
		if prompt := item.mix.PromptTotal(); prompt > 0 {
			hit := float64(item.mix.CacheRead) / float64(prompt)
			item.row.CacheHitRate = &hit
		}
		result.Models = append(result.Models, item.row)
	}
	sort.Slice(result.Models, func(i, j int) bool {
		a, b := result.Models[i], result.Models[j]
		if a.Tokens != b.Tokens {
			return a.Tokens > b.Tokens
		}
		return a.Model < b.Model
	})
	return result
}

func usageModelName(provider, model string) string {
	if provider == "antigravity" {
		return account.AntigravityBaseModel(model)
	}
	return strings.TrimSpace(model)
}

func (row Usage) tokenMix() TokenMix {
	return TokenMix{Input: row.Input, Output: row.Output, CacheRead: row.CacheRead, CacheWrite: row.CacheWrite}
}

func PlannerModelUsage(now time.Time, provider string, usage []Usage) []ModelUsage {
	const depth = 21 * 24 * time.Hour
	cutoff := now.Add(-depth)
	type prompt struct{ total, hit int64 }
	type history struct {
		model ModelUsage
		days  map[string]prompt
	}
	byModel := make(map[string]*history)
	for _, row := range usage {
		model, mix := usageModelName(provider, row.Model), row.tokenMix()
		if model == "" || strings.EqualFold(model, "unknown") || row.Start.After(now) || mix.Total() <= 0 {
			continue
		}
		observed := byModel[model]
		if observed == nil {
			observed = &history{model: ModelUsage{Model: model}, days: make(map[string]prompt)}
			byModel[model] = observed
		}
		observed.model.HistoricalMix.Add(mix)
		if !row.Start.Before(cutoff) {
			observed.model.RecentMix.Add(mix)
		}
		day := row.AccountingDay
		if day == "" && row.Device == "" {
			day = row.Start.Format(time.DateOnly)
		}
		if input := mix.PromptTotal(); input > 0 && day != "" {
			counts := observed.days[day]
			counts.total += input
			counts.hit += mix.CacheRead
			observed.days[day] = counts
		}
	}
	out := make([]ModelUsage, 0, len(byModel))
	for _, observed := range byModel {
		rates := make([]float64, 0, len(observed.days))
		for _, counts := range observed.days {
			rates = append(rates, float64(counts.hit)/float64(counts.total))
		}
		if len(rates) > 0 {
			observed.model.PromptCache = &PromptCacheHistory{MedianHitRate: median(rates), Days: len(rates)}
		}
		out = append(out, observed.model)
	}
	sort.Slice(out, func(i, j int) bool {
		if left, right := out[i].RecentMix.Total(), out[j].RecentMix.Total(); left != right {
			return left > right
		}
		if left, right := out[i].HistoricalMix.Total(), out[j].HistoricalMix.Total(); left != right {
			return left > right
		}
		return out[i].Model < out[j].Model
	})
	return out
}
