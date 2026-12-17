package account

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
	"unicode"
)

const (
	agyAccountInterval = 30 * time.Minute
	agyAccountRetry    = 5 * time.Minute
	agyCredentialLimit = 256 << 10
)

func agyEmailIdentity(email string) (string, string) {
	if !strings.Contains(email, "@") || strings.ContainsAny(email, " \t\r\n") || strings.ContainsFunc(email, unicode.IsControl) {
		return "", ""
	}
	return accountHash([]byte("antigravity\x00email\x00" + strings.ToLower(email))), email
}

// Only the official ID token email identifies the login.
func agyCredentialEmail(data []byte, err error) (hash, email string) {
	defer clear(data)
	var identity struct {
		IDTokenEmail string `json:"id_token_email"`
	}
	if err != nil || len(data) > agyCredentialLimit || json.Unmarshal(data, &identity) != nil {
		return "", ""
	}
	return agyEmailIdentity(identity.IDTokenEmail)
}

func agyCredentialIdentity(ctx context.Context, e Environment) (hash, email string) {
	actualHome, err := os.UserHomeDir()
	if runtime.GOOS == "darwin" && err == nil && filepath.Clean(e.Home) == filepath.Clean(actualHome) {
		run, cancel := context.WithTimeout(ctx, 5*time.Second)
		cmd := exec.CommandContext(run, "/usr/bin/security", "find-generic-password", "-s", "gemini", "-a", "antigravity", "-w")
		hash, email = agyCredentialEmail(cmd.Output())
		cancel()
		if hash != "" {
			return hash, email
		}
	}
	f, err := os.Open(filepath.Join(e.Home, ".gemini", "antigravity-cli", "antigravity-oauth-token"))
	if err != nil {
		return "", ""
	}
	defer f.Close()
	return agyCredentialEmail(readLimited(f, agyCredentialLimit))
}

// A switch stops Orca's single-account attribution even when the quota
// query fails or has to be discarded. Record each login at observation time.
func observeAGYCredential(ctx context.Context, e Environment) (hash, email string, err error) {
	hash, email = agyCredentialIdentity(ctx, e)
	if hash != "" {
		if err := RememberIdentity(e.Home, "antigravity", hash, email, time.Now()); err != nil {
			return "", "", agyUnavailable
		}
	}
	return hash, email, nil
}

// The login history owns hashes and email addresses. This cache tracks when
// the live CLI last confirmed the login and which quota windows it confirmed.
type agyAccountCheck struct {
	CheckedAt   time.Time         `json:"checkedAt,omitempty"`
	AttemptedAt time.Time         `json:"attemptedAt,omitempty"`
	Interrupted time.Time         `json:"interrupted,omitempty"`
	LoginHash   string            `json:"loginHash,omitempty"`
	PlanTier    string            `json:"planTier,omitempty"`
	Resets      map[string]string `json:"resets,omitempty"`
}

func agyAccountPath(home string) string {
	return filepath.Join(agyCache(home), "antigravity-account.json")
}

func readAGYAccount(home string) agyAccountCheck {
	var account agyAccountCheck
	if err := agyReadJSON(agyAccountPath(home), &account, 64<<10); err != nil {
		return agyAccountCheck{}
	}
	return account
}

// AntigravityLocalState summarizes the local CLI's last verified login and any
// active authentication interruption without running external commands.
type AntigravityLocalState struct {
	CheckedAt       time.Time
	InterruptedAt   time.Time
	LoginHash       string
	QuotaObservedAt time.Time
	QuotaLoginHash  string
	Authenticating  bool
}

func ReadAntigravityLocalState(home string) AntigravityLocalState {
	account := readAGYAccount(home)
	state := AntigravityLocalState{
		CheckedAt:     account.CheckedAt,
		InterruptedAt: account.Interrupted,
		LoginHash:     account.LoginHash,
	}
	var obs agyObservation
	if err := agyReadJSON(agyReadingPath(home), &obs, agyStoredLimit); err == nil && !obs.ObservedAt.IsZero() {
		state.QuotaObservedAt = obs.ObservedAt
		state.QuotaLoginHash = obs.LoginHash
		state.Authenticating = obs.Authenticating
	}
	return state
}

func (a agyAccountCheck) planFor(obs *agyObservation) string {
	if obs == nil || len(obs.Buckets) == 0 || obs.LoginHash != a.LoginHash {
		return ""
	}
	return a.PlanTier
}

func (a agyAccountCheck) needsCheck(obs *agyObservation, now time.Time) bool {
	if now.Sub(a.AttemptedAt) < agyAccountRetry {
		return false
	}
	return now.Sub(a.CheckedAt) >= agyAccountInterval || a.windowChanged(obs)
}

// Advance the scheduled refresh once per deadline. If the CLI cannot run, the regular refresh cadence handles the retry.
func (a agyAccountCheck) checkBecameDue(lastRefresh, now time.Time) bool {
	return !a.CheckedAt.IsZero() && !a.needsCheck(nil, lastRefresh) && a.needsCheck(nil, now)
}

func (a agyAccountCheck) windowChanged(obs *agyObservation) bool {
	if obs == nil {
		return false
	}
	for id, bucket := range obs.Buckets {
		previous := a.Resets[id]
		if bucket.ResetAt == previous {
			continue
		}
		oldReset, _ := time.Parse(time.RFC3339, previous)
		newReset, _ := time.Parse(time.RFC3339, bucket.ResetAt)
		if newReset.After(obs.ObservedAt) && newReset.Sub(oldReset).Abs() > time.Minute {
			return true
		}
		if newReset.IsZero() && !oldReset.IsZero() && !oldReset.After(obs.ObservedAt) &&
			bucket.Fraction != nil && *bucket.Fraction == 1 {
			return true
		}
	}
	return false
}

// Old terminals can keep sending callbacks after the integration is disabled.
func agyWithConnection(home string, use func(time.Time) error) error {
	return agyWithLock(home, func() error {
		connection, err := os.Stat(agyConnectionPath(home))
		if err != nil {
			if os.IsNotExist(err) {
				return nil
			}
			return err
		}
		return use(connection.ModTime())
	})
}

func recordAGYAccount(home string, obs *agyObservation, attempted time.Time) error {
	return agyWithConnection(home, func(connected time.Time) error {
		// Active queries record credentials separately on each side of the query.
		if obs != nil && obs.LoginHash != "" && (obs.email != "" || obs.LoginHash != agyLogin(home)) {
			if err := RememberIdentity(home, "antigravity", obs.LoginHash, obs.email, obs.ObservedAt); err != nil {
				return err
			}
		}
		return recordAGYAccountLocked(home, obs, attempted, connected)
	})
}

func recordAGYAccountLocked(home string, obs *agyObservation, attempted, connected time.Time) error {
	account := readAGYAccount(home)
	changed := attempted.After(account.AttemptedAt)
	if changed {
		account.AttemptedAt = attempted
	}
	if obs != nil && obs.Authenticating && obs.ObservedAt.After(account.Interrupted) {
		if obs.conversation == "" {
			account.Interrupted = obs.ObservedAt
		}
		if !obs.ObservedAt.Before(account.CheckedAt) {
			account.CheckedAt, account.LoginHash, account.PlanTier, account.Resets = time.Time{}, "", "", nil
		}
		changed = true
	}
	if obs != nil && obs.LoginHash != "" && !obs.ObservedAt.Before(account.CheckedAt) && obs.ObservedAt.After(account.Interrupted) {
		switched := account.LoginHash != obs.LoginHash
		tierChanged := obs.planTier != "" && obs.planTier != account.PlanTier
		if !attempted.IsZero() || switched || tierChanged || account.windowChanged(obs) || obs.ObservedAt.Sub(account.CheckedAt) >= agyAccountRetry {
			account.CheckedAt = obs.ObservedAt
			if switched {
				account.LoginHash, account.PlanTier, account.Resets = obs.LoginHash, "", nil
			}
			if obs.planTier != "" {
				account.PlanTier = obs.planTier
			}
			if len(obs.Buckets) > 0 {
				account.Resets = make(map[string]string, len(obs.Buckets))
				for id, bucket := range obs.Buckets {
					account.Resets[id] = bucket.ResetAt
				}
			}
			changed = true
		}
	}
	if obs != nil {
		interrupted := account.Interrupted
		if connected.After(interrupted) {
			interrupted = connected
		}
		if err := rememberAGYSession(home, obs, interrupted); err != nil {
			return err
		}
		if obs.IdentityObserved && obs.LoginHash != "" && len(obs.Buckets) == 0 {
			if old := agyRead(home); old != nil && old.LoginHash != obs.LoginHash && old.ObservedAt.Before(obs.ObservedAt) {
				cleared := *obs
				cleared.Buckets = map[string]agyBucket{}
				if err := agyWritePrivate(agyReadingPath(home), &cleared); err != nil {
					return err
				}
			}
		}
	}
	if changed {
		return agyWritePrivate(agyAccountPath(home), account)
	}
	return nil
}
