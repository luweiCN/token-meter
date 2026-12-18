package account

import (
	"encoding/json"
	"errors"
	"math"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"time"
)

const maxSnapshotSize = 16 << 20

// Keep evidence with its snapshot in the same atomic write. Otherwise two
// logins can have identical public snapshots within one second.
type cachedSnapshot struct {
	Snapshot
	Antigravity        *agyQuotaEvidence `json:"_antigravityQuota,omitempty"`
	CodexAccount       string            `json:"_codexAccount,omitempty"`
	HermesCodexAccount string            `json:"_hermesCodexAccount,omitempty"`
}

func snapshotPath(home string) string {
	return filepath.Join(home, ".token-meter", "cache", "provider-snapshots.json")
}

// Read returns the latest local observations without contacting a vendor.
func Read(home string) ([]Snapshot, error) {
	snapshots, err := loadSnapshots(snapshotPath(home))
	if err != nil {
		return nil, err
	}
	state := readAGYAccount(home)
	return slices.DeleteFunc(snapshots, state.invalidatedSnapshot), nil
}

func loadSnapshots(path string) ([]Snapshot, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return []Snapshot{}, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := readLimited(f, maxSnapshotSize)
	if err != nil {
		return nil, err
	}
	var cached []cachedSnapshot
	err = json.Unmarshal(data, &cached)
	var snapshots []Snapshot
	if cached != nil {
		snapshots = make([]Snapshot, len(cached))
		for i, entry := range cached {
			snapshots[i] = entry.Snapshot
			snapshots[i].agyQuota = entry.Antigravity
			snapshots[i].codexAccount = entry.CodexAccount
			snapshots[i].hermesCodexAccount = entry.HermesCodexAccount
		}
	}
	return snapshots, err
}

func saveSnapshots(path string, snapshots []Snapshot) error {
	var cached []cachedSnapshot
	if snapshots != nil {
		cached = make([]cachedSnapshot, len(snapshots))
		for i, snapshot := range snapshots {
			cached[i] = cachedSnapshot{Snapshot: snapshot, Antigravity: snapshot.agyQuota,
				CodexAccount: snapshot.codexAccount, HermesCodexAccount: snapshot.hermesCodexAccount}
		}
	}
	data, err := json.Marshal(cached)
	if err != nil {
		return err
	}
	if len(data) > maxSnapshotSize {
		return errResponseSize
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".account-snapshots-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}

func usableQuota(s Snapshot) bool {
	for _, g := range s.Groups {
		for _, m := range g.Items {
			if m.UsedPercent != nil || m.RemainingPercent != nil || m.UsedAmount != "" || m.RemainingAmount != "" || m.TotalAmount != "" {
				return true
			}
		}
	}
	return false
}

// Wallet amounts can change when the local CLI signs in to a different account.
func withoutCachedWallet(s Snapshot) Snapshot {
	if len(s.AccountCredits) > 0 {
		s.Summary = ""
	}
	kept := make([]Group, 0, len(s.Groups))
	for _, g := range s.Groups {
		items := make([]Metric, 0, len(g.Items))
		for _, m := range g.Items {
			if m.Kind == "balance" {
				// Summary or group subtitle may contain the same amount in display text.
				s.Summary = ""
				g.Subtitle = ""
			} else {
				items = append(items, m)
			}
		}
		g.Items = items
		if len(items) > 0 {
			kept = append(kept, g)
		}
	}
	s.Groups = kept
	s.AccountCredits = nil
	return s
}

func mergeSnapshot(now time.Time, previous Snapshot, current Snapshot) Snapshot {
	if previous.ProviderID == "" || previous.hermesCodexAccount != "" || current.hermesCodexAccount != "" {
		return current
	}
	// A missing login also means an error response cannot inherit the last
	// login's windows or cards. Only the same verified Codex login can merge.
	if current.codexAccount != previous.codexAccount || (current.ProviderID == "codex" && current.codexAccount == "") {
		return current
	}
	if current.Status != "ok" && !usableQuota(current) {
		previous = withoutCachedWallet(previous)
		if usableQuota(previous) {
			// A failed account request may follow a switch of login. Only the current
			// response can vouch for the wallet; timestamp the windows with their last read.
			previous.Status = "warning"
			previous.Message = current.Message
			previous.AccountCredits = current.AccountCredits
			return previous
		}
		return current
	}
	if current.ResetCredits == nil && current.ProviderID != "codex" && current.codexAccount == "" {
		current.ResetCredits = previous.ResetCredits
	}
	primary := -1
	present := map[string]bool{}
	for i, g := range current.Groups {
		if primary < 0 && g.Title == current.DisplayName {
			primary = i
		}
		for _, m := range g.Items {
			present[m.ID] = true
		}
	}
	if primary < 0 {
		return current
	}
	items := current.Groups[primary].Items
	for _, g := range previous.Groups {
		if g.Title != previous.DisplayName {
			continue
		}
		for _, m := range g.Items {
			if m.Kind != "quota" || m.WindowDurationMinutes == nil || present[m.ID] {
				continue
			}
			if m.ResetAt != "" {
				end, err := time.Parse(time.RFC3339, m.ResetAt)
				if err != nil || !end.After(now) {
					continue
				}
			}
			items = append(items, m)
		}
		break
	}
	if len(items) != len(current.Groups[primary].Items) {
		duration := func(m Metric) int {
			if m.WindowDurationMinutes != nil {
				return *m.WindowDurationMinutes
			}
			return math.MaxInt
		}
		sort.SliceStable(items, func(i, j int) bool { return duration(items[i]) < duration(items[j]) })
		current.Groups[primary].Items = items
	}
	return current
}
