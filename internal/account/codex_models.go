package account

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
)

type ModelChoice struct {
	ID    string `json:"id"`
	Label string `json:"label"`
}

// CodexModels reads the locally cached model picker for the current login.
func CodexModels(home string) []ModelChoice {
	f, err := os.Open(filepath.Join(codexAuthHome(home), "models_cache.json"))
	if err != nil {
		return nil
	}
	defer f.Close()
	data, err := readLimited(f, 4<<20)
	if err != nil {
		return nil
	}
	var cache struct {
		Models []struct {
			Slug        string `json:"slug"`
			DisplayName string `json:"display_name"`
			Visibility  string `json:"visibility"`
		} `json:"models"`
	}
	if json.Unmarshal(data, &cache) != nil {
		return nil
	}
	var models []ModelChoice
	for _, m := range cache.Models {
		id := strings.TrimSpace(m.Slug)
		if m.Visibility == "list" && id != "" {
			models = append(models, ModelChoice{ID: id, Label: strings.TrimSpace(m.DisplayName)})
		}
	}
	return models
}
