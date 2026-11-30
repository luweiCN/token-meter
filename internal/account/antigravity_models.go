package account

import (
	"context"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const agyModelCacheLimit = 64 << 10

type agyModelCache struct {
	FetchedAt time.Time     `json:"fetchedAt"`
	Hash      string        `json:"hash,omitempty"`
	Models    []ModelChoice `json:"models"`
}

func agyModelsPath(home string) string {
	return filepath.Join(agyCache(home), "antigravity-models.json")
}

func agyLogin(home string) string {
	var identities identityFile
	if readIdentity(IdentityPath(home), &identities) != nil {
		return ""
	}
	records := identities.Providers["antigravity"]
	if len(records) == 0 {
		return ""
	}
	return records[len(records)-1].Hash
}

// AntigravityModels reads the documented agy models picker from the quota cache.
func AntigravityModels(home string) ([]ModelChoice, string) {
	if observed := agyRead(home); observed == nil || len(observed.Buckets) == 0 {
		return nil, ""
	}
	hash := agyLogin(home)
	return readAGYModels(home, hash).Models, hash
}

func readAGYModels(home, hash string) agyModelCache {
	var cache agyModelCache
	if agyReadJSON(agyModelsPath(home), &cache, agyModelCacheLimit) != nil || cache.Hash != hash {
		return agyModelCache{}
	}
	return cache
}

func refreshAGYModels(ctx context.Context, e Environment, executable string) {
	now := time.Now()
	hash := agyLogin(e.Home)
	cache := readAGYModels(e.Home, hash)
	if age := now.Sub(cache.FetchedAt); !e.Force && len(cache.Models) > 0 && age >= 0 && age < 6*time.Hour {
		return
	}
	query, cancel := context.WithTimeout(ctx, 7*time.Second)
	defer cancel()
	path, args := agyNonInteractive(executable, "models")
	cmd := exec.CommandContext(query, path, args...)
	cmd.Dir = e.Home
	cmd.Env = agyEnvironment(e, nil)
	stdout, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return
	}
	data, readErr := readLimited(stdout, agyModelCacheLimit)
	if readErr != nil {
		_ = cmd.Process.Kill()
	}
	if cmd.Wait() != nil || readErr != nil || agyLogin(e.Home) != hash {
		return
	}
	models := parseAGYModels(string(data))
	if len(models) > 0 {
		_ = agyWritePrivate(agyModelsPath(e.Home), agyModelCache{FetchedAt: now.UTC(), Hash: hash, Models: models})
	}
}

var agyModelLine = regexp.MustCompile(`^([a-z0-9][a-z0-9.-]{0,127})(?:\t| {2,})`)

func parseAGYModels(output string) []ModelChoice {
	var result []ModelChoice
	seen := map[string]bool{}
	for _, line := range strings.Split(output, "\n") {
		line = strings.TrimSpace(line)
		match := agyModelLine.FindStringSubmatch(line)
		if match == nil {
			continue
		}
		label := strings.TrimSpace(line[len(match[0]):])
		id := match[1]
		base := AntigravityBaseModel(id)
		if label == "" || seen[base] || strings.HasPrefix(base, "gemini-pro-orchestrator") {
			continue
		}
		if base != id && strings.HasSuffix(label, ")") {
			if open := strings.LastIndex(label, " ("); open >= 0 {
				label = label[:open]
			}
		}
		seen[base] = true
		result = append(result, ModelChoice{ID: base, Label: label})
	}
	return result
}

// The picker lists reasoning levels separately, while they share a price card.
func AntigravityBaseModel(id string) string {
	id = strings.ToLower(strings.TrimSpace(id))
	id = id[strings.LastIndexByte(id, '/')+1:]
	for _, effort := range []string{"-low", "-medium", "-high", "-xhigh", "-max"} {
		if base, ok := strings.CutSuffix(id, effort); ok {
			return strings.TrimSuffix(base, "-tiered")
		}
	}
	return id
}
