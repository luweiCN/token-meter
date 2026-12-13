package account

import (
	"os"
	"path/filepath"
	"time"
)

const (
	agyAccountInterval = 30 * time.Minute
	agyAccountRetry    = 5 * time.Minute
)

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

func recordAGYAccount(home string, obs *agyObservation, attempted time.Time) error {
	return agyWithLock(home, func() error {
		connection, err := os.Stat(agyConnectionPath(home))
		if err != nil {
			if os.IsNotExist(err) {
				return nil
			}
			return err
		}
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
		if obs != nil && obs.LoginHash != "" {
			if obs.email != "" || obs.LoginHash != agyLogin(home) {
				if err := RememberIdentity(home, "antigravity", obs.LoginHash, obs.email, obs.ObservedAt); err != nil {
					return err
				}
			}
		}
		if obs != nil && obs.LoginHash != "" && !obs.ObservedAt.Before(account.CheckedAt) && obs.ObservedAt.After(account.Interrupted) {
			switched := account.LoginHash != obs.LoginHash
			tierChanged := obs.planTier != "" && obs.planTier != account.PlanTier
			if switched || tierChanged || account.windowChanged(obs) || obs.ObservedAt.Sub(account.CheckedAt) >= agyAccountRetry {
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
			if connection.ModTime().After(interrupted) {
				interrupted = connection.ModTime()
			}
			if err := rememberAGYSession(home, obs, interrupted); err != nil {
				return err
			}
			if obs.IdentityObserved && len(obs.Buckets) == 0 {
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
	})
}
