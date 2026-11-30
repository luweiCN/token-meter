package account

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCodexModelsReadsVisibleEntriesOnly(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, ".codex")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	data := []byte(`{"models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list"},{"slug":"internal","visibility":"hide"}]}`)
	if err := os.WriteFile(filepath.Join(dir, "models_cache.json"), data, 0o600); err != nil {
		t.Fatal(err)
	}
	models := CodexModels(home)
	if len(models) != 1 || models[0] != (ModelChoice{ID: "gpt-6.2-sol", Label: "GPT-6.2-Sol"}) {
		t.Fatalf("unexpected picker: %+v", models)
	}
}
