package account

import (
	"cmp"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

type identityFile struct {
	Providers map[string][]identityRecord `json:"providers"`
	// One owner and collection second per provider, never an imported
	// login event or evidence of current access to a Codex account.
	LastReading map[string]identityRecord `json:"_lastCodexReading,omitempty"`
}

type identityRecord struct {
	Hash  string    `json:"hash,omitempty"`
	Email string    `json:"email,omitempty"`
	At    time.Time `json:"at"`
}

// IdentityPath is the local login timeline. It is not a quota cache: those
// files must not gain an email address.
func IdentityPath(home string) string {
	return filepath.Join(home, ".token-meter", "account-identity.json")
}

// RememberIdentity records a login when its hash or display email changes.
// The hash is the only match key. An empty hash with an email is display-only
// and must not be used to merge devices.
func RememberIdentity(home, provider, hash, email string, at time.Time) error {
	if home == "" || provider == "" || (hash == "" && email == "") {
		return nil
	}
	if at.IsZero() {
		at = time.Now()
	}
	_, err := updateIdentities(context.Background(), home, nil, func(doc *identityFile) (bool, error) {
		retained, err := doc.retainLegacyReading(home, provider)
		if err != nil {
			return false, err
		}
		added, err := doc.remember(provider, hash, email, at, false)
		return retained || added, err
	})
	return err
}

// All providers and hash migration replace the same file. Acquire this
// short lock after the refresh lock, never across a vendor call or import.
func updateIdentities(ctx context.Context, home string, snapshots []Snapshot, update func(*identityFile) (bool, error)) (bool, error) {
	wait, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	_, release, err := acquireAccountLock(wait, home, "account-identity-lock.sqlite")
	if err != nil {
		return false, err
	}
	defer release()
	path := IdentityPath(home)
	var doc identityFile
	if err := readIdentity(path, &doc); err != nil {
		return false, err
	}
	changed, err := update(&doc)
	if err != nil {
		return false, err
	}
	// Once either rename starts, finish the pair under both locks.
	if err := ctx.Err(); err != nil {
		return false, err
	}
	if changed {
		if err := writeIdentity(path, doc); err != nil {
			return false, err
		}
	}
	if snapshots != nil {
		return changed, saveSnapshots(snapshotPath(home), snapshots)
	}
	return changed, nil
}

// Only the official login can attest a card. Both sources can attest the
// owner of a window in the local history timeline.
func (s Snapshot) codexReadingOwner() string {
	return cmp.Or(s.codexAccount, s.hermesCodexAccount)
}

// A failed attempt may be cached for scheduling, but cannot carry windows,
// a wallet, cards or evidence of a login into the next publication.
func (s Snapshot) failedCodexReading() Snapshot {
	reason := errCodexRead
	if s.hermesCodexAccount != "" {
		reason = errHermesCodexIdentity
	}
	return Snapshot{ProviderID: s.ProviderID, DisplayName: s.DisplayName, FetchedAt: s.FetchedAt,
		Status: "error", Message: cmp.Or(s.Message, reason.Error()), Groups: []Group{}}
}

func (doc *identityFile) retainReading(provider, hash string, at time.Time) bool {
	at = at.UTC().Truncate(time.Second)
	if !at.After(doc.LastReading[provider].At) {
		return false
	}
	if doc.LastReading == nil {
		doc.LastReading = make(map[string]identityRecord)
	}
	doc.LastReading[provider] = identityRecord{Hash: hash, At: at}
	return true
}

// Older files can have a verified owner only in the display cache. Preserve
// it before a failed read or a settings change can replace that cache.
func (doc *identityFile) retainCachedReadings(previous []Snapshot) bool {
	changed := false
	for _, s := range previous {
		hash := s.codexReadingOwner()
		if hash == "" || (s.Status != "ok" && s.Status != "warning") {
			continue
		}
		if at, err := time.Parse(time.RFC3339, s.FetchedAt); err == nil && doc.retainReading(s.ProviderID, hash, at) {
			changed = true
		}
	}
	return changed
}

func (doc *identityFile) retainLegacyReading(home, provider string) (bool, error) {
	if provider != "codex" || doc.LastReading[provider].Hash != "" {
		return false, nil
	}
	previous, err := Read(home)
	if err != nil {
		return false, err
	}
	return doc.retainCachedReadings(previous), nil
}

type codexReading struct {
	index           int
	email           string
	isolateConflict bool
}

func saveReadings(ctx context.Context, home string, previous, snapshots []Snapshot, readings ...codexReading) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if len(readings) == 0 && !slices.ContainsFunc(previous, func(s Snapshot) bool { return s.codexReadingOwner() != "" }) {
		return saveSnapshots(snapshotPath(home), snapshots)
	}
	_, err := updateIdentities(ctx, home, snapshots, func(doc *identityFile) (bool, error) {
		changed := doc.retainCachedReadings(previous)
		for _, reading := range readings {
			s := snapshots[reading.index]
			hash := s.codexReadingOwner()
			at, err := time.Parse(time.RFC3339, s.FetchedAt)
			if err != nil || at.IsZero() || hash == "" {
				return false, errCodexChanged
			}
			added, err := doc.remember(s.ProviderID, hash, reading.email, at, true)
			if reading.isolateConflict && errors.Is(err, errCodexChanged) {
				snapshots[reading.index] = s.failedCodexReading()
				continue
			}
			if err != nil {
				return false, err
			}
			changed = changed || added
		}
		return changed, nil
	})
	return err
}

func (doc *identityFile) remember(provider, hash, email string, at time.Time, verified bool) (bool, error) {
	at = at.UTC().Truncate(time.Second)
	// Only a verified reading may precede a later login observation. Neither
	// kind of observation may reassign an already verified collection second.
	last := doc.LastReading[provider]
	if last.At.After(at) || (last.At.Equal(at) && last.Hash != hash) {
		if verified {
			return false, errCodexChanged
		}
		return false, nil
	}
	if doc.Providers == nil {
		doc.Providers = map[string][]identityRecord{}
	}
	list := doc.Providers[provider]
	n := len(list)
	if provider == "codex" || verified {
		// Compare with the identity effective at the reading, not the tail.
		// A scan can have recorded this same login one second later already.
		slices.SortStableFunc(list, func(a, b identityRecord) int { return a.At.Compare(b.At) })
		for i, record := range list {
			if record.At.After(at) {
				if !verified {
					return false, nil
				}
				n = i
				break
			}
			if record.At.Equal(at) && record.Hash != "" && record.Hash != hash {
				// History has one slot per second. A live login must never
				// reassign a reading already observed in that second.
				if verified {
					return false, errCodexChanged
				}
				return false, nil
			}
		}
	}
	retained := verified && doc.retainReading(provider, hash, at)
	if n > 0 && list[n-1].Hash == hash && (list[n-1].Email == email || (verified && email == "")) {
		return retained, nil
	}
	doc.Providers[provider] = slices.Insert(list, n, identityRecord{Hash: hash, Email: email, At: at})
	return true, nil
}

// MigrateIdentityHash rewrites local login timeline entries matching oldHash to
// newHash while preserving their earliest timestamps and deduplicating adjacent
// identical records. It reports whether the file changed.
func MigrateIdentityHash(home, provider, oldHash, newHash string) (bool, error) {
	if home == "" || provider == "" || oldHash == "" || newHash == "" || oldHash == newHash {
		return false, nil
	}
	return updateIdentities(context.Background(), home, nil, func(doc *identityFile) (bool, error) {
		// The caller reprojects history when a migration changes this file.
		// A cache observation alone is not a migration.
		if _, err := doc.retainLegacyReading(home, provider); err != nil {
			return false, err
		}
		migratedReading := false
		if last := doc.LastReading[provider]; last.Hash == oldHash {
			last.Hash = newHash
			doc.LastReading[provider] = last
			migratedReading = true
		}
		changed := false
		list := doc.Providers[provider]
		compacted := make([]identityRecord, 0, len(list))
		for _, rec := range list {
			if rec.Hash == oldHash {
				rec.Hash = newHash
				changed = true
			}
			if n := len(compacted); n > 0 && compacted[n-1].Hash == rec.Hash && compacted[n-1].Email == rec.Email {
				continue
			}
			compacted = append(compacted, rec)
		}
		if changed {
			doc.Providers[provider] = compacted
		}
		return changed || migratedReading, nil
	})
}

func readIdentity(path string, doc *identityFile) error {
	f, err := os.Open(path)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	defer f.Close()
	if err = json.NewDecoder(io.LimitReader(f, 1<<20)).Decode(doc); err != nil {
		return errors.New("account identity file is invalid")
	}
	return nil
}

func writeIdentity(path string, doc identityFile) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(path), ".account-identity-*")
	if err != nil {
		return err
	}
	name := file.Name()
	defer os.Remove(name)
	if err = file.Chmod(0600); err != nil {
		file.Close()
		return err
	}
	enc := json.NewEncoder(file)
	enc.SetIndent("", "  ")
	err = enc.Encode(doc)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(name, path)
}

type codexLoginInfo struct {
	hash       string
	legacyHash string
	email      string
}

func loginInfoFromAuth(path string) codexLoginInfo {
	f, err := os.Open(path)
	if err != nil {
		return codexLoginInfo{}
	}
	defer f.Close()
	var auth struct {
		Tokens struct {
			AccountID string `json:"account_id"`
			IDToken   string `json:"id_token"`
		}
	}
	if json.NewDecoder(io.LimitReader(f, 2<<20)).Decode(&auth) != nil {
		return codexLoginInfo{}
	}
	return loginInfoFromToken(auth.Tokens.AccountID, auth.Tokens.IDToken)
}

func loginInfoFromToken(accountID, token string) codexLoginInfo {
	parts := strings.Split(token, ".")
	if len(parts) < 2 {
		return codexLoginInfo{}
	}
	data, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(parts[1], "="))
	if err != nil {
		return codexLoginInfo{}
	}
	var claim struct {
		Sub   string `json:"sub"`
		Email string `json:"email"`
		Auth  struct {
			ChatGPTAccountID string `json:"chatgpt_account_id"`
			ChatGPTUserID    string `json:"chatgpt_user_id"`
			UserID           string `json:"user_id"`
		} `json:"https://api.openai.com/auth"`
	}
	if json.Unmarshal(data, &claim) != nil {
		return codexLoginInfo{}
	}
	principalAccount := cmp.Or(accountID, claim.Auth.ChatGPTAccountID)
	subject := cmp.Or(claim.Auth.ChatGPTUserID, claim.Auth.UserID, claim.Sub)
	if principalAccount == "" || subject == "" {
		return codexLoginInfo{}
	}
	var info codexLoginInfo
	info.hash = accountHash([]byte(principalAccount + "\x00" + subject))
	if accountID != "" && claim.Sub != "" {
		if legacy := accountHash([]byte(accountID + "\x00" + claim.Sub)); legacy != info.hash {
			info.legacyHash = legacy
		}
	}
	if strings.Contains(claim.Email, "@") && !strings.ContainsAny(claim.Email, " \t\r\n") {
		info.email = claim.Email
	}
	return info
}

// CodexLogin reads the Codex login hash and, when the token carries one, the
// display email. The raw account id and subject are not returned.
func CodexLogin(home string) (hash, email string) {
	info := loginInfoFromAuth(filepath.Join(codexAuthHome(home), "auth.json"))
	return info.hash, info.email
}

// CodexIdentity returns the canonical Codex login hash, any legacy sub-based
// hash that preceded chatgpt_user_id canonicalization, and the display email.
func CodexIdentity(home string) (hash, legacyHash, email string) {
	info := loginInfoFromAuth(filepath.Join(codexAuthHome(home), "auth.json"))
	return info.hash, info.legacyHash, info.email
}

func codexAuthHome(home string) string {
	actual, _ := os.UserHomeDir()
	if filepath.Clean(actual) == filepath.Clean(home) {
		if env := os.Getenv("CODEX_HOME"); env != "" {
			return env
		}
	}
	return filepath.Join(home, ".codex")
}
