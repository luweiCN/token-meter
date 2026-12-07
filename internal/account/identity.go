package account

import (
	"cmp"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type identityFile struct {
	Providers map[string][]identityRecord `json:"providers"`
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

// RememberIdentity appends a login when its hash or display email changes.
// The hash is the only match key. An empty hash with an email is display-only
// and must not be used to merge devices.
func RememberIdentity(home, provider, hash, email string, at time.Time) error {
	if home == "" || provider == "" || (hash == "" && email == "") {
		return nil
	}
	if at.IsZero() {
		at = time.Now()
	}
	at = at.UTC().Truncate(time.Second)
	path := IdentityPath(home)
	var doc identityFile
	if err := readIdentity(path, &doc); err != nil {
		return err
	}
	if doc.Providers == nil {
		doc.Providers = map[string][]identityRecord{}
	}
	list := doc.Providers[provider]
	if n := len(list); n > 0 && list[n-1].Hash == hash && list[n-1].Email == email {
		return nil
	}
	doc.Providers[provider] = append(list, identityRecord{Hash: hash, Email: email, At: at})
	return writeIdentity(path, doc)
}

// MigrateIdentityHash rewrites local login timeline entries matching oldHash to
// newHash while preserving their earliest timestamps and deduplicating adjacent
// identical records. It reports whether the file changed.
func MigrateIdentityHash(home, provider, oldHash, newHash string) (bool, error) {
	if home == "" || provider == "" || oldHash == "" || newHash == "" || oldHash == newHash {
		return false, nil
	}
	path := IdentityPath(home)
	var doc identityFile
	if err := readIdentity(path, &doc); err != nil {
		return false, err
	}
	list := doc.Providers[provider]
	if len(list) == 0 {
		return false, nil
	}
	changed := false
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
	if !changed {
		return false, nil
	}
	doc.Providers[provider] = compacted
	return true, writeIdentity(path, doc)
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
