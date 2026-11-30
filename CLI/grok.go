package main

import (
	"bufio"
	"cmp"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type grokMetadata struct {
	EventID   string      `json:"eventId"`
	Timestamp json.Number `json:"agentTimestampMs"`
	Total     json.Number `json:"totalTokens"`
}

type grokUpdate struct {
	Timestamp json.Number
	Meta      grokMetadata `json:"_meta"`
	Params    struct {
		SessionID string       `json:"sessionId"`
		Meta      grokMetadata `json:"_meta"`
		Update    struct {
			Kind  string `json:"sessionUpdate"`
			Usage grokUsage
		}
	}
}

func (r grokUpdate) observedAt() time.Time {
	for _, stamp := range []json.Number{r.Params.Meta.Timestamp, r.Meta.Timestamp} {
		if ms, err := stamp.Int64(); err == nil && ms > 0 {
			return time.UnixMilli(ms)
		}
	}
	n, err := r.Timestamp.Int64()
	if err != nil || n <= 0 {
		return time.Time{}
	}
	if n >= 1_000_000_000_000 {
		return time.UnixMilli(n)
	}
	return time.Unix(n, 0)
}

func (r grokUpdate) cumulativeTokens() (int64, bool) {
	for _, count := range []json.Number{r.Params.Meta.Total, r.Meta.Total} {
		if n, err := count.Int64(); err == nil {
			return n, n >= 0
		}
	}
	return 0, false
}

type grokUsage map[string]json.RawMessage

func (u grokUsage) count(keys ...string) int64 {
	for _, key := range keys {
		var v json.Number
		if err := json.Unmarshal(u[key], &v); err == nil {
			if n, err := v.Int64(); err == nil {
				return max(0, n)
			}
		}
	}
	return 0
}

func (u grokUsage) counts() Counts {
	input := u.count("inputTokens", "input_tokens", "promptTokens")
	hit := u.count("cachedReadTokens", "cacheReadTokens", "cached_read_tokens", "cache_read_input_tokens")
	return Counts{
		Input:      max(0, input-hit),
		Output:     u.count("outputTokens", "output_tokens", "completionTokens"),
		CacheRead:  hit,
		CacheWrite: u.count("cacheCreationTokens", "cacheWriteTokens", "cache_creation_tokens", "cache_creation_input_tokens"),
		Events:     1,
	}
}

func (u grokUsage) model() string {
	var models map[string]json.RawMessage
	if json.Unmarshal(u["modelUsage"], &models) == nil && len(models) == 1 {
		for model := range models {
			return model
		}
	}
	return ""
}

func grokSummaryPath(updates string) string {
	return filepath.Join(filepath.Dir(updates), "summary.json")
}

func grokSummaryModel(updates string) string {
	var summary struct {
		Model string `json:"current_model_id"`
	}
	if data, err := os.ReadFile(grokSummaryPath(updates)); err == nil {
		if json.Unmarshal(data, &summary) == nil {
			return summary.Model
		}
	}
	return ""
}

var grokDateSuffix = regexp.MustCompile(`-[0-9]{8}$`)

func grokModelID(raw string) string {
	name := grokDateSuffix.ReplaceAllString(strings.ToLower(raw[strings.LastIndexByte(raw, '/')+1:]), "")
	for _, suffix := range []string{"-xhigh", "-high"} {
		if base, ok := strings.CutSuffix(name, suffix); ok {
			name = base
			break
		}
	}
	return cmp.Or(name, "unknown")
}

type grokTurn struct {
	at        time.Time
	id, model string
	counts    Counts
}

func (c catalog) grokFile(path string, emit emitSample) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	reader := bufio.NewReaderSize(f, 64*1024)
	session := filepath.Base(filepath.Dir(path))
	var turns []grokTurn
	var sawUsage bool
	var legacy grokTurn
	var total, baseline int64
	flushLegacy := func() {
		if legacy.counts.Input > 0 && !legacy.at.IsZero() {
			turns = append(turns, legacy)
		}
		legacy = grokTurn{}
		baseline = total
	}
	for offset := int64(0); ; {
		line, err := reader.ReadBytes('\n')
		if err != nil && err != io.EOF {
			return err
		}
		if len(line) == 0 {
			break
		}
		position := offset
		offset += int64(len(line))
		var row grokUpdate
		if json.Unmarshal(line, &row) != nil {
			continue
		}
		session = cmp.Or(row.Params.SessionID, session)
		at := row.observedAt()
		if usage := row.Params.Update.Usage; usage != nil {
			if !sawUsage {
				turns = nil
				sawUsage = true
			}
			counts := usage.counts()
			if !at.IsZero() && counts.valid() && counts.tokens() > 0 {
				event := cmp.Or(row.Params.Meta.EventID, row.Meta.EventID)
				id := digest("grok", session, "usage", event, strconv.FormatInt(position, 10))
				turns = append(turns, grokTurn{at: at, id: id, model: usage.model(), counts: counts})
			}
			continue
		}
		if sawUsage {
			continue
		}
		if row.Params.Update.Kind == "user_message_chunk" {
			flushLegacy()
			legacy.at = at
		}
		if n, ok := row.cumulativeTokens(); ok && n > total {
			total = n
			legacy.counts = Counts{Input: total - baseline, Events: 1}
			legacy.id = digest("grok", session, "delta", strconv.FormatInt(position, 10))
			if !at.IsZero() {
				legacy.at = at
			}
		}
	}
	if !sawUsage {
		flushLegacy()
	}
	summary := grokSummaryModel(path)
	for _, turn := range turns {
		model := grokModelID(cmp.Or(turn.model, summary))
		priceModel := model
		if _, ok := c.modelPrice(model); !ok && strings.HasPrefix(model, "grok-") && model != "grok-build" {
			priceModel = strings.TrimSuffix(model, "-build")
		}
		if cost, ok := c.estimate(priceModel, turn.at, turn.counts); ok {
			turn.counts.CostMicros = cost
		} else {
			turn.counts.UnknownCost = 1
		}
		if err := emit(sample{id: turn.id, day: day(turn.at), agent: "grok", model: model, at: turn.at, Counts: turn.counts}); err != nil {
			return err
		}
	}
	return nil
}
