package windowusage

import (
	"sort"
	"strings"
	"time"
)

type TokenMix struct {
	Input      int64 `json:"input"`
	Output     int64 `json:"output"`
	CacheRead  int64 `json:"cacheRead"`
	CacheWrite int64 `json:"cacheWrite"`
}

func (m TokenMix) Total() int64 {
	return m.Input + m.Output + m.CacheRead + m.CacheWrite
}

func (m *TokenMix) Add(other TokenMix) {
	m.Input += other.Input
	m.Output += other.Output
	m.CacheRead += other.CacheRead
	m.CacheWrite += other.CacheWrite
}

type ModelUsage struct {
	Model string
	Mix   TokenMix
}

func recentModelUsage(now time.Time, usage []Usage) []ModelUsage {
	const depth = 21 * 24 * time.Hour
	cutoff := now.Add(-depth)
	byModel := make(map[string]TokenMix)
	for _, row := range usage {
		model := strings.TrimSpace(row.Model)
		if row.Daily || model == "" || row.Start.Before(cutoff) || row.Start.After(now) {
			continue
		}
		mix := byModel[model]
		mix.Add(TokenMix{Input: row.Input, Output: row.Output, CacheRead: row.CacheRead, CacheWrite: row.CacheWrite})
		byModel[model] = mix
	}
	var out []ModelUsage
	for model, mix := range byModel {
		if mix.Total() > 0 {
			out = append(out, ModelUsage{Model: model, Mix: mix})
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Mix.Total() != out[j].Mix.Total() {
			return out[i].Mix.Total() > out[j].Mix.Total()
		}
		return out[i].Model < out[j].Model
	})
	return out
}
