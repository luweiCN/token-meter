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
		at := time.Now()
		identityErr := RememberIdentity(e.Home, "antigravity", hash, email, at)
		state := readAGYAccount(e.Home)
		old := agyRead(e.Home)
		if state.LoginHash != "" && state.LoginHash != hash ||
			old != nil && old.LoginHash != "" && old.LoginHash != hash && old.ObservedAt.After(state.QuotaInvalidatedAt) {
			// Keep the switch boundary even if the following quota request fails.
			if err := agyWithLock(e.Home, func() error {
				state := readAGYAccount(e.Home)
				if at.Before(state.CheckedAt) {
					return nil
				}
				state.invalidateQuota(e.Home, &agyObservation{ObservedAt: at, LoginHash: hash, ActiveQuery: true})
				state.CheckedAt, state.LoginHash, state.PlanTier, state.Resets = at, hash, "", nil
				state.RecheckResets = nil
				return agyWritePrivate(agyAccountPath(e.Home), state)
			}); err != nil {
				return hash, email, agyUnavailable
			}
		}
		if identityErr != nil {
			return hash, email, agyUnavailable
		}
	}
	return hash, email, nil
}

// The login history owns hashes and email addresses. This cache tracks when
// the live CLI last confirmed the login and which quota windows it confirmed.
type agyAccountCheck struct {
	CheckedAt          time.Time         `json:"checkedAt,omitempty"`
	AttemptedAt        time.Time         `json:"attemptedAt,omitempty"`
	Interrupted        time.Time         `json:"interrupted,omitempty"`
	QuotaInvalidatedAt time.Time         `json:"quotaInvalidatedAt,omitempty"`
	InvalidationHintAt time.Time         `json:"invalidationHintAt,omitempty"`
	InvalidatedLogin   string            `json:"invalidatedLogin,omitempty"`
	VerifyAt           time.Time         `json:"verifyAt,omitempty"`
	LoginHash          string            `json:"loginHash,omitempty"`
	PlanTier           string            `json:"planTier,omitempty"`
	Resets             map[string]string `json:"resets,omitempty"`
	RecheckResets      map[string]string `json:"recheckResets,omitempty"`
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
	if obs := agyTrustedReading(home, account, ""); obs != nil {
		state.QuotaObservedAt = obs.ObservedAt
		state.QuotaLoginHash = obs.LoginHash
		state.Authenticating = obs.Authenticating
	} else if account.LoginHash == "" && !account.QuotaInvalidatedAt.IsZero() {
		state.QuotaObservedAt = account.QuotaInvalidatedAt
		state.Authenticating = true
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

func (a agyAccountCheck) refreshRequested() bool {
	return a.VerifyAt.After(a.AttemptedAt)
}

func (a agyAccountCheck) invalidatedSnapshot(s Snapshot) bool {
	if s.ProviderID != "antigravity" || a.QuotaInvalidatedAt.IsZero() || len(s.Groups) == 0 {
		return false
	}
	observed, _ := time.Parse(time.RFC3339Nano, s.FetchedAt)
	if AntigravityQuotaHash(s) != "" {
		observed = s.agyQuota.ObservedAt
	}
	return !observed.After(a.QuotaInvalidatedAt)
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
			account.invalidateQuota(home, obs)
			account.CheckedAt, account.LoginHash, account.PlanTier, account.Resets = time.Time{}, "", "", nil
		}
		changed = true
	}
	if obs != nil && obs.LoginHash != "" && !obs.ObservedAt.Before(account.CheckedAt) && obs.ObservedAt.After(account.Interrupted) {
		switched := account.LoginHash != obs.LoginHash
		tierChanged := obs.planTier != "" && obs.planTier != account.PlanTier
		if !attempted.IsZero() || switched || tierChanged || obs.ObservedAt.Sub(account.CheckedAt) >= agyAccountRetry {
			account.CheckedAt = obs.ObservedAt
			if switched {
				if !obs.ActiveQuery {
					account.invalidateQuota(home, obs)
				}
				account.LoginHash, account.PlanTier, account.Resets = obs.LoginHash, "", nil
				account.RecheckResets = nil
			}
			if obs.planTier != "" {
				account.PlanTier = obs.planTier
			}
			if !attempted.IsZero() && len(obs.Buckets) > 0 {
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
		if attempted.IsZero() && account.requestQuotaRecheck(home, obs) {
			changed = true
		}
	}
	if changed {
		return agyWritePrivate(agyAccountPath(home), account)
	}
	return nil
}

// Block publication on the observation boundary immediately. A callback may
// request one early query, but replaying the same interruption only invalidates
// the quota. Background retries and explicit refreshes keep their own cadence.
func (a *agyAccountCheck) invalidateQuota(home string, obs *agyObservation) {
	if !obs.ObservedAt.After(a.QuotaInvalidatedAt) {
		return
	}
	login := a.LoginHash
	if old := agyRead(home); old != nil {
		if old.Authenticating || old.LoginHash == obs.LoginHash || old.ObservedAt.Before(a.QuotaInvalidatedAt) ||
			!obs.ObservedAt.After(old.ObservedAt) {
			return
		}
		login = old.LoginHash
	} else if !a.QuotaInvalidatedAt.IsZero() {
		return
	}
	a.QuotaInvalidatedAt = obs.ObservedAt
	if obs.ActiveQuery {
		return
	}
	if login == a.InvalidatedLogin && obs.ObservedAt.Sub(a.InvalidationHintAt) < agyAccountRetry {
		return
	}
	a.InvalidatedLogin, a.InvalidationHintAt = login, obs.ObservedAt
	if obs.ObservedAt.After(a.VerifyAt) {
		a.VerifyAt = obs.ObservedAt
	}
}

func (a *agyAccountCheck) requestQuotaRecheck(home string, obs *agyObservation) bool {
	if obs.LoginHash == "" || obs.LoginHash != a.LoginHash || len(obs.Buckets) == 0 {
		return false
	}
	previous := agyTrustedReading(home, *a, obs.LoginHash)
	if previous == nil || !obs.ObservedAt.After(previous.ObservedAt) {
		return false
	}
	requested := false
	for _, id := range agyRecoveryBuckets(previous, obs) {
		reset := previous.Buckets[id]
		if agySameBucketReset(reset, agyBucket{ResetAt: a.RecheckResets[id]}, obs.ObservedAt) {
			continue
		}
		if a.RecheckResets == nil {
			a.RecheckResets = make(map[string]string)
		}
		a.RecheckResets[id] = reset.ResetAt
		requested = true
	}
	if requested && obs.ObservedAt.After(a.VerifyAt) {
		a.VerifyAt = obs.ObservedAt
	}
	return requested
}
