package account

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"testing"
	"time"
)

func TestAGYModelsUseOfficialBaseModelIDs(t *testing.T) {
	output := "Fetching available models...\n" +
		"gemini-4-neon-high\tGemini 4 Neon (High)\n" +
		"gemini-4-neon-xhigh    Gemini 4 Neon (XHigh)\n" +
		"gemini-pro-orchestrator\tOrchestrator (Carbon)\n" +
		"claude-opus-5-5-low\tClaude Opus 5.5 (Low)\n" +
		"claude-opus-5-5-medium\tClaude Opus 5.5 (Medium)\n" +
		"gpt-oss-120b-medium\tGPT-OSS 120B (Medium)\n"
	got := parseAGYModels(output)
	want := []ModelChoice{
		{ID: "gemini-4-neon", Label: "Gemini 4 Neon"},
		{ID: "claude-opus-5-5", Label: "Claude Opus 5.5"},
		{ID: "gpt-oss-120b", Label: "GPT-OSS 120B"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("unexpected model picker: %+v", got)
	}
}

func TestAGYModelsForceRefreshBypassesCache(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("shell script fixture")
	}
	home := t.TempDir()
	if err := os.MkdirAll(agyCache(home), 0700); err != nil {
		t.Fatal(err)
	}
	cached := agyModelCache{
		FetchedAt: time.Now().UTC().Add(-time.Minute),
		Models:    []ModelChoice{{ID: "gemini-4-pro", Label: "Gemini 4 Pro"}},
	}
	if err := agyWritePrivate(agyModelsPath(home), cached); err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(home, "fake-agy")
	body := "#!/bin/sh\necho 'gemini-4-neon-xhigh\tGemini 4 Neon (XHigh)'\n"
	if err := os.WriteFile(script, []byte(body), 0755); err != nil {
		t.Fatal(err)
	}

	refreshAGYModels(context.Background(), Environment{Home: home, Force: false}, script)
	if got := readAGYModels(home, "").Models; len(got) != 1 || got[0].ID != "gemini-4-pro" {
		t.Fatalf("non-forced refresh should keep fresh cache, got %+v", got)
	}

	refreshAGYModels(context.Background(), Environment{Home: home, Force: true}, script)
	if got := readAGYModels(home, "").Models; len(got) != 1 || got[0].ID != "gemini-4-neon" {
		t.Fatalf("forced refresh should bypass 6h cache, got %+v", got)
	}
}
