package main

import (
	"context"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
	"github.com/luweiCN/token-meter/internal/windowusage"
	"modernc.org/sqlite"
)

type codexMeterKey struct {
	hash   string
	window string
}

type codexPeriodKey struct {
	hash     string
	window   string
	duration time.Duration
}

type codexDeviceWindowKey struct {
	device string
	window string
}

type codexDeviceOwner struct {
	hash string
	at   time.Time
}

type codexMatchedWindow struct {
	id       string
	duration time.Duration
}

type codexSnapshotMatch struct {
	device  string
	hash    string
	windows []codexMatchedWindow
}

func snapshotProviderQuotas(snaps []Snapshot, provider string) []Quota {
	var out []Quota
	for _, snap := range snaps {
		for _, q := range snap.Quotas {
			if q.Provider != provider {
				continue
			}
			perDevice := q
			perDevice.origin = snap.Origin
			out = append(out, perDevice)
		}
	}
	return out
}

// Automatic Codex reads enter quota_read before the next signed device snapshot.
// Restrict viewer estimates and plan previews to the snapshots fetched for this
// request, per origin, verified account, window/pool, and period, while keeping
// earlier contributions from devices with no current snapshot.
func publishedCodexReadings(readings, verified []windowusage.Reading, quotas []Quota) []windowusage.Reading {
	if len(quotas) == 0 {
		return readings
	}
	through := map[string]time.Time{}
	published := map[codexMeterKey]time.Time{}
	publishedPeriod := map[codexPeriodKey]time.Time{}
	deviceWindowOwner := map[codexDeviceWindowKey]codexDeviceOwner{}
	for _, q := range quotas {
		if q.Provider != "codex" {
			continue
		}
		at := quotaTime(q.Observed)
		if at.IsZero() {
			continue
		}
		if q.origin != "" {
			if at.After(through[q.origin]) {
				through[q.origin] = at
			}
		} else if device.ValidID(q.Account) {
			if at.After(through[q.Account]) {
				through[q.Account] = at
			}
		}
		matched, ok := matchCodexSnapshot(q, readings, verified)
		if !ok {
			continue
		}
		if q.origin == "" && matched.device != "" && at.After(through[matched.device]) {
			through[matched.device] = at
		}
		if matched.hash == "" {
			continue
		}
		for _, w := range matched.windows {
			key := codexMeterKey{matched.hash, w.id}
			if at.After(published[key]) {
				published[key] = at
			}
			if w.duration > 0 {
				pkey := codexPeriodKey{matched.hash, w.id, w.duration}
				if at.After(publishedPeriod[pkey]) {
					publishedPeriod[pkey] = at
				}
			}
			if matched.device != "" {
				dwKey := codexDeviceWindowKey{matched.device, w.id}
				if old, exists := deviceWindowOwner[dwKey]; !exists || !at.Before(old.at) {
					deviceWindowOwner[dwKey] = codexDeviceOwner{hash: matched.hash, at: at}
				}
			}
		}
	}
	ahead := map[codexMeterKey]bool{}
	aheadDevice := map[codexDeviceWindowKey]bool{}
	accountMaxAhead := map[string]time.Time{}
	deviceMaxAhead := map[string]time.Time{}
	noteAhead := func(hash, dev string, at time.Time) {
		if hash != "" && at.After(accountMaxAhead[hash]) {
			accountMaxAhead[hash] = at
		}
		if dev != "" && at.After(deviceMaxAhead[dev]) {
			deviceMaxAhead[dev] = at
		}
	}
	readings = slices.DeleteFunc(readings, func(r windowusage.Reading) bool {
		if r.Provider != "codex" {
			return false
		}
		// Keep older contributions from devices with no current snapshot.
		if r.AccountHash != "" {
			key := codexMeterKey{r.AccountHash, r.WindowID}
			if at, ok := published[key]; ok && r.At.After(at) {
				ahead[key] = true
				noteAhead(r.AccountHash, r.Device, r.At)
				return true
			}
			if r.Duration > 0 {
				pkey := codexPeriodKey{r.AccountHash, r.WindowID, r.Duration}
				if at, ok := publishedPeriod[pkey]; ok && r.At.After(at) {
					noteAhead(r.AccountHash, r.Device, r.At)
					return true
				}
			}
		}
		if at, ok := through[r.Device]; ok && r.At.After(at) {
			dwKey := codexDeviceWindowKey{r.Device, r.WindowID}
			aheadDevice[dwKey] = true
			ownerHash := r.AccountHash
			if owner, ok := deviceWindowOwner[dwKey]; ok && owner.hash != "" {
				ownerHash = owner.hash
				key := codexMeterKey{owner.hash, r.WindowID}
				if pub, ok := published[key]; ok && r.At.After(pub) {
					ahead[key] = true
				}
			}
			noteAhead(ownerHash, r.Device, r.At)
			return true
		}
		return false
	})
	accountMaxReading := map[string]time.Time{}
	for _, r := range readings {
		if r.Provider == "codex" && r.AccountHash != "" && r.At.After(accountMaxReading[r.AccountHash]) {
			accountMaxReading[r.AccountHash] = r.At
		}
	}
	for i, r := range readings {
		if r.Provider != "codex" {
			continue
		}
		if r.AccountHash != "" {
			key := codexMeterKey{r.AccountHash, r.WindowID}
			pub, ok := published[key]
			if !ok || !r.At.Equal(pub) {
				continue
			}
			if ahead[key] || (r.WindowID == "wallet" &&
				(accountMaxAhead[r.AccountHash].After(pub) || accountMaxReading[r.AccountHash].After(pub))) {
				readings[i].LimitUsageToReading = true
			}
			continue
		}
		pub, ok := through[r.Device]
		if !ok || !r.At.Equal(pub) {
			continue
		}
		if aheadDevice[codexDeviceWindowKey{r.Device, r.WindowID}] ||
			(r.WindowID == "wallet" && deviceMaxAhead[r.Device].After(pub)) {
			readings[i].LimitUsageToReading = true
		}
	}
	return readings
}

func matchCodexSnapshot(quota Quota, all, verified []windowusage.Reading) (codexSnapshotMatch, bool) {
	at := quotaTime(quota.Observed)
	if quota.Provider != "codex" || at.IsZero() || (len(quota.Windows) == 0 && quota.Balance == "") {
		return codexSnapshotMatch{}, false
	}
	matchesOrigin := func(r windowusage.Reading) bool {
		if quota.origin != "" {
			return r.Device == quota.origin
		}
		return r.Device == quota.Account || (r.Alias != "" && r.Alias == quota.Account)
	}
	var matchedDevice, matchedHash string
	foundAny := false
	recordOwner := func(r windowusage.Reading) bool {
		if !foundAny {
			matchedDevice, matchedHash, foundAny = r.Device, r.AccountHash, true
			return true
		}
		return r.Device == matchedDevice && r.AccountHash == matchedHash
	}
	var windows []codexMatchedWindow
	for _, window := range quota.Windows {
		reset := quotaTime(window.ResetAt)
		matched := false
		var duration time.Duration
		for _, r := range verified {
			if r.Provider != "codex" || !matchesOrigin(r) || r.WindowID != window.ID || !r.At.Equal(at) {
				continue
			}
			if !r.ResetAt.Equal(reset) || !matchesQuotaWindowValue(window, r) {
				continue
			}
			if !recordOwner(r) || (matched && duration != r.Duration) {
				return codexSnapshotMatch{}, false
			}
			duration, matched = r.Duration, true
		}
		if matched {
			windows = append(windows, codexMatchedWindow{id: window.ID, duration: duration})
		}
	}
	if quota.Balance != "" {
		matched := false
		for _, r := range verified {
			if r.Provider != "codex" || !matchesOrigin(r) || r.WindowID != "wallet" || !r.At.Equal(at) {
				continue
			}
			if r.Balance != quota.Balance || !strings.EqualFold(r.BalanceUnit, quota.BalanceUnit) {
				continue
			}
			if !recordOwner(r) {
				return codexSnapshotMatch{}, false
			}
			matched = true
		}
		if matched {
			windows = append(windows, codexMatchedWindow{id: "wallet"})
		}
	}
	if !foundAny || len(windows) == 0 {
		return codexSnapshotMatch{}, false
	}
	// Reject the snapshot if any Codex reading at the same observation second on
	// this origin contradicts the snapshot or had a same-second identity switch.
	for _, r := range all {
		if r.Provider != "codex" || r.Device != matchedDevice || !r.At.Equal(at) {
			continue
		}
		if r.IdentityConflict || r.AccountHash != matchedHash {
			return codexSnapshotMatch{}, false
		}
		if r.WindowID == "wallet" {
			if quota.Balance != "" && (r.Balance != quota.Balance || !strings.EqualFold(r.BalanceUnit, quota.BalanceUnit)) {
				return codexSnapshotMatch{}, false
			}
			continue
		}
		for _, window := range quota.Windows {
			if window.ID != r.WindowID {
				continue
			}
			if !r.ResetAt.Equal(quotaTime(window.ResetAt)) || !matchesQuotaWindowValue(window, r) {
				return codexSnapshotMatch{}, false
			}
		}
	}
	return codexSnapshotMatch{device: matchedDevice, hash: matchedHash, windows: windows}, true
}

// codexFallbackPlannerModels builds planner model history when a Codex quota
// snapshot lists a window that has no matching quota_read yet. It uses only
// explicitly attributed records for the account (never guessing an account for
// empty account_hash rows) and respects any LimitUsageToReading cutoff.
func codexFallbackPlannerModels(item windowusage.Account, readings []windowusage.Reading, segment []windowusage.Usage, windowID string, now time.Time) []windowusage.ModelUsage {
	hash := item.Hash
	if hash == "" {
		for _, r := range readings {
			if r.Provider != "codex" || r.AccountHash == "" ||
				!slices.ContainsFunc(item.Links, func(l windowusage.DeviceLink) bool { return l.ID == r.Device }) {
				continue
			}
			if hash != "" && hash != r.AccountHash {
				hash = ""
				break
			}
			hash = r.AccountHash
		}
	}
	asOf := now
	var until time.Time
	for _, r := range readings {
		if r.Provider != "codex" || !r.LimitUsageToReading || !r.At.Before(now) {
			continue
		}
		if hash != "" {
			if r.AccountHash != hash {
				continue
			}
		} else if !slices.ContainsFunc(item.Links, func(l windowusage.DeviceLink) bool { return l.ID == r.Device }) {
			continue
		}
		if asOf.Equal(now) || r.At.After(asOf) {
			asOf = r.At
		}
	}
	if asOf.Before(now) {
		until = asOf.Truncate(5 * time.Minute)
	}
	var scoped []windowusage.Usage
	switch {
	case hash != "":
		for _, row := range segment {
			if row.Daily || row.Provider != "codex" || row.AccountHash != hash {
				continue
			}
			if !until.IsZero() && !row.Start.Before(until) {
				continue
			}
			if windowusage.ModelMatchesWindow("codex", windowID, row.Model) {
				scoped = append(scoped, row)
			}
		}
	case len(item.Links) == 1 && (item.Label == "" || item.Label == "未指定"):
		dev := item.Links[0].ID
		for _, row := range segment {
			if row.Daily || row.Provider != "codex" || row.AccountHash != "" || row.Device != dev {
				continue
			}
			if !until.IsZero() && !row.Start.Before(until) {
				continue
			}
			if windowusage.ModelMatchesWindow("codex", windowID, row.Model) {
				scoped = append(scoped, row)
			}
		}
	}
	return windowusage.PlannerModelUsage(asOf, "codex", scoped)
}

func isTransientReadError(err error) bool {
	if err == nil {
		return false
	}
	var sq *sqlite.Error
	if errors.As(err, &sq) && (sq.Code()&255 == 5 || sq.Code()&255 == 6) {
		return true
	}
	lower := strings.ToLower(err.Error())
	return strings.Contains(lower, "database is locked") || strings.Contains(lower, "database table is locked") ||
		strings.Contains(lower, "sqlite_busy") || strings.Contains(lower, "sqlite_locked")
}

func retryReadOnly[T any](ctx context.Context, fn func(context.Context) (T, error)) (T, error) {
	backoffs := [...]time.Duration{50 * time.Millisecond, 150 * time.Millisecond}
	var zero T
	for attempt := 0; ; attempt++ {
		result, err := fn(ctx)
		if err == nil || ctx.Err() != nil || !isTransientReadError(err) || attempt >= len(backoffs) {
			return result, err
		}
		timer := time.NewTimer(backoffs[attempt])
		select {
		case <-ctx.Done():
			timer.Stop()
			return zero, ctx.Err()
		case <-timer.C:
		}
	}
}
