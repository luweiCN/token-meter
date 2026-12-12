package account

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"time"
)

const hermesCodexProvider = "openai-codex"

var (
	errHermesCodexNotConfigured = errors.New("Hermes 未配置 Codex 登录")
	errHermesCodexIdentity      = errors.New("无法确认 Hermes 的 Codex 额度所属账号，请检查 Hermes 登录")
	errHermesCodexUsage         = errors.New("Hermes 暂时无法读取 Codex 额度，请检查 Hermes 登录与网络")
)

func hermesCodexIdentity(home string) (string, error) {
	file, err := os.Open(filepath.Join(home, "auth.json"))
	if os.IsNotExist(err) {
		return "", errHermesCodexNotConfigured
	}
	if err != nil {
		return "", errHermesCodexIdentity
	}
	defer file.Close()
	type credential struct {
		AccessToken string `json:"access_token"`
		AccountID   string `json:"account_id"`
	}
	var auth struct {
		Providers map[string]struct{ Tokens credential } `json:"providers"`
		Pool      map[string][]credential                `json:"credential_pool"`
	}
	data, err := readLimited(file, 2<<20)
	if err != nil || json.Unmarshal(data, &auth) != nil {
		return "", errHermesCodexIdentity
	}
	candidates := auth.Pool[hermesCodexProvider]
	if single := auth.Providers[hermesCodexProvider].Tokens; single.AccessToken != "" {
		candidates = append(candidates, single)
	}
	if len(candidates) == 0 {
		return "", errHermesCodexNotConfigured
	}
	// The CLI selects the active credential. Every candidate must identify the same account.
	var hash string
	for _, candidate := range candidates {
		info := loginInfoFromToken(candidate.AccountID, candidate.AccessToken)
		if info.hash == "" || (hash != "" && hash != info.hash) {
			return "", errHermesCodexIdentity
		}
		hash = info.hash
	}
	return hash, nil
}

func collectHermesCodex(ctx context.Context, e Environment, p Provider) (Snapshot, error) {
	actualHome, _ := os.UserHomeDir()
	if filepath.Clean(actualHome) != filepath.Clean(e.Home) {
		return Snapshot{}, errHermesCodexNotConfigured
	}
	executable, err := e.LookPath("hermes")
	if err != nil {
		return Snapshot{}, errHermesCodexNotConfigured
	}
	home := os.Getenv("HERMES_HOME")
	if home == "" {
		home = filepath.Join(e.Home, ".hermes")
	}
	hash, err := hermesCodexIdentity(home)
	if err != nil {
		return Snapshot{}, err
	}
	query, cancel := context.WithTimeout(ctx, 40*time.Second)
	defer cancel()
	cmd := exec.CommandContext(query, executable, "usage", "--provider", hermesCodexProvider, "--json")
	cmd.Env = append(cmd.Environ(), "PATH="+e.SearchPath(), "HERMES_HOME="+home)
	cmd.WaitDelay = time.Second
	stdout, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return Snapshot{}, errHermesCodexUsage
	}
	stopReading := context.AfterFunc(query, func() { _ = stdout.Close() })
	data, readErr := readLimited(stdout, 1<<20)
	stopReading()
	if readErr != nil {
		_ = cmd.Process.Kill()
	}
	if cmd.Wait() != nil || readErr != nil {
		if query.Err() != nil {
			return Snapshot{}, query.Err()
		}
		return Snapshot{}, errHermesCodexUsage
	}
	snapshot, _, err := parseHermesCodexUsage(data, p)
	if err != nil {
		return Snapshot{}, err
	}
	if current, _ := hermesCodexIdentity(home); current != hash || codexIdentity(codexAuthHome(e.Home)) != "" {
		return Snapshot{}, errHermesCodexIdentity
	}
	// Register the verified owner with the cache write, never as a live
	// Codex login or a source of reset credits.
	snapshot.hermesCodexAccount = hash
	return snapshot, nil
}

func parseHermesCodexUsage(data []byte, p Provider) (Snapshot, time.Time, error) {
	var response struct {
		Provider  string    `json:"provider"`
		Source    string    `json:"source"`
		FetchedAt time.Time `json:"fetched_at"`
		Windows   []struct {
			Label    string    `json:"label"`
			Used     *float64  `json:"used_percent"`
			ResetsAt time.Time `json:"resets_at"`
		} `json:"windows"`
	}
	if json.Unmarshal(data, &response) != nil || response.Provider != hermesCodexProvider ||
		response.Source != "usage_api" || response.FetchedAt.IsZero() {
		return Snapshot{}, time.Time{}, errHermesCodexUsage
	}
	windows := make(map[string]Metric, 2)
	for _, window := range response.Windows {
		if window.Used == nil {
			continue
		}
		minutes := 0
		switch window.Label {
		case "Session":
			minutes = 5 * 60
		case "Weekly":
			minutes = 7 * 24 * 60
		default:
			continue
		}
		if _, exists := windows[window.Label]; exists {
			return Snapshot{}, time.Time{}, errHermesCodexUsage
		}
		windows[window.Label] = billingPercent("codex-primary", codexLabel(minutes), minutes, *window.Used, window.ResetsAt, response.FetchedAt)
	}
	group := Group{ID: "codex", Title: p.DisplayName}
	if session, ok := windows["Session"]; ok {
		group.Items = append(group.Items, session)
	}
	if weekly, ok := windows["Weekly"]; ok {
		if len(group.Items) > 0 {
			weekly.ID = "codex-secondary"
		}
		group.Items = append(group.Items, weekly)
	}
	if len(group.Items) == 0 {
		return Snapshot{}, time.Time{}, errHermesCodexUsage
	}
	out := NewSnapshot(p)
	out.FetchedAt = response.FetchedAt.UTC().Format(time.RFC3339)
	out.Groups = append(out.Groups, group)
	out.Summary = ccSummary(out.Groups)
	return out, response.FetchedAt, nil
}
