package main

import (
	"math"
	"slices"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

// Automatic reads enter quota history before the next signed device snapshot.
// Use the snapshots from this request, even if a newer scan has since finished.
func publishedAntigravityReadings(readings, verified []windowusage.Reading, quotas []Quota) []windowusage.Reading {
	if len(quotas) == 0 {
		return readings
	}
	type meter struct{ hash, window string }
	through := map[string]time.Time{}
	published := map[meter]time.Time{}
	for _, q := range quotas {
		at := quotaTime(q.Observed)
		through[q.antigravityOrigin()] = at
		hash, ok := antigravitySnapshotAccount(q, verified)
		if !ok || hash == "" {
			continue
		}
		for _, w := range q.Windows {
			key := meter{hash, w.ID}
			if at.After(published[key]) {
				published[key] = at
			}
		}
	}
	ahead := map[meter]bool{}
	readings = slices.DeleteFunc(readings, func(r windowusage.Reading) bool {
		if r.Provider != "antigravity" {
			return false
		}
		// Keep older contributions from devices with no current snapshot.
		key := meter{r.AccountHash, r.WindowID}
		if at, ok := published[key]; ok && r.At.After(at) {
			ahead[key] = true
			return true
		}
		at, ok := through[r.Device]
		return ok && r.At.After(at)
	})
	if len(ahead) > 0 {
		for i, r := range readings {
			key := meter{r.AccountHash, r.WindowID}
			if r.Provider == "antigravity" && ahead[key] && r.At.Equal(published[key]) {
				readings[i].LimitUsageToReading = true
			}
		}
	}
	return readings
}

func markIdentityConflicts(readings []windowusage.Reading, timeline map[string][]identityPoint) {
	type second struct {
		provider, device string
		at               int64
	}
	hashes := map[second]string{}
	for provider, identities := range timeline {
		for _, identity := range identities {
			if identity.hash == "" {
				continue
			}
			key := second{provider, identity.device, identity.at}
			if known, ok := hashes[key]; ok && known != identity.hash {
				hashes[key] = ""
			} else {
				hashes[key] = identity.hash
			}
		}
	}
	// History timestamps are whole seconds. A current snapshot from a
	// switch within that second can have the same values as the older login.
	for i, reading := range readings {
		hash, known := hashes[second{reading.Provider, reading.Device, reading.At.Unix()}]
		readings[i].IdentityConflict = known && (hash == "" || hash != reading.AccountHash)
	}
}

func (q Quota) antigravityOrigin() string {
	if q.origin != "" {
		return q.origin
	}
	return q.Account
}

func antigravitySnapshotAccount(quota Quota, readings []windowusage.Reading) (string, bool) {
	origin, at := quota.antigravityOrigin(), quotaTime(quota.Observed)
	if at.IsZero() || len(quota.Windows) == 0 {
		return "", false
	}
	var hash string
	for i, window := range quota.Windows {
		reset := quotaTime(window.ResetAt)
		matched := false
		for _, r := range readings {
			if r.Provider != quota.Provider || r.Device != origin || r.WindowID != window.ID || !r.At.Equal(at) || !r.ResetAt.Equal(reset) {
				continue
			}
			if !matchesAntigravityValue(window, r) {
				continue
			}
			if (i > 0 || matched) && hash != r.AccountHash {
				return "", false
			}
			hash, matched = r.AccountHash, true
		}
		if !matched {
			return "", false
		}
	}
	return hash, true
}

func matchesAntigravityValue(window Window, r windowusage.Reading) bool {
	if window.Remaining != nil {
		return r.HasPercent && math.Abs(r.Remaining-*window.Remaining) < 1e-6
	}
	return r.Balance != "" && r.Balance == firstAmount(window.RemainingAmount, window.UsedAmount, window.TotalAmount) &&
		strings.EqualFold(r.BalanceUnit, window.Unit)
}

func viewerAntigravityGroup(quota Quota, groups []windowAccount, readings []windowusage.Reading) int {
	hash, ok := antigravitySnapshotAccount(quota, readings)
	if !ok {
		return -1
	}
	origin := quota.antigravityOrigin()
	match := -1
	for i, group := range groups {
		if group.Provider != quota.Provider || group.Hash != hash ||
			!slices.ContainsFunc(group.Devices, func(device windowDevice) bool { return device.ID == origin }) {
			continue
		}
		if match >= 0 {
			return -1
		}
		match = i
	}
	return match
}
