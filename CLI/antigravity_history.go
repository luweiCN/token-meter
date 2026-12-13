package main

import (
	"errors"
	"path/filepath"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
)

type antigravityHistoryFile struct {
	AccountHash   string   `json:"accountHash"`
	DeviceIDs     []string `json:"deviceIds"`
	Before        string   `json:"before"`
	OrcaDeviceIDs []string `json:"orcaDeviceIds"`
}

type antigravityHistory struct {
	hash    string
	devices map[string]bool
	before  time.Time
}

type antigravityOrcaRule struct {
	hash   string
	stopAt time.Time
}

func validDeviceIDSet(ids []string) (map[string]bool, bool) {
	devices := make(map[string]bool, len(ids))
	for _, id := range ids {
		if !device.ValidID(id) || devices[id] {
			return nil, false
		}
		devices[id] = true
	}
	return devices, true
}

func (s *Store) readAntigravityHistory(points []identityPoint) (antigravityHistory, error) {
	var rule *antigravityHistoryFile
	if err := loadOptional(filepath.Join(s.home, ".token-meter", "antigravity-history.json"), &rule); err != nil {
		return antigravityHistory{}, err
	}
	if rule == nil {
		return antigravityHistory{}, nil
	}
	if len(rule.OrcaDeviceIDs) > 0 {
		if !device.ValidID(rule.AccountHash) {
			return antigravityHistory{}, errors.New("无效的 Antigravity 历史归属规则")
		}
		if _, ok := validDeviceIDSet(rule.OrcaDeviceIDs); !ok {
			return antigravityHistory{}, errors.New("Antigravity 历史归属规则的设备 ID 无效或重复")
		}
	}
	if len(rule.DeviceIDs) == 0 && rule.Before == "" {
		if len(rule.OrcaDeviceIDs) > 0 {
			return antigravityHistory{}, nil
		}
		return antigravityHistory{}, errors.New("无效的 Antigravity 历史归属规则")
	}
	before, err := time.Parse(time.RFC3339Nano, rule.Before)
	if err != nil || !strings.HasSuffix(rule.Before, "Z") || before.Unix() <= 0 || before.After(time.Now()) ||
		!device.ValidID(rule.AccountHash) || len(rule.DeviceIDs) == 0 {
		return antigravityHistory{}, errors.New("无效的 Antigravity 历史归属规则")
	}
	devices, ok := validDeviceIDSet(rule.DeviceIDs)
	if !ok {
		return antigravityHistory{}, errors.New("Antigravity 历史归属规则的设备 ID 无效或重复")
	}
	for _, point := range points {
		if devices[point.device] && point.hash == rule.AccountHash {
			return antigravityHistory{hash: rule.AccountHash, before: before, devices: devices}, nil
		}
	}
	// The rule can be installed before the signed identity reaches this node.
	return antigravityHistory{}, nil
}

// readAntigravityOrcaRule loads the optional orcaDeviceIds fallback for the
// local source device only. Missing or invalid configuration disables the rule
// without interrupting normal ingestion.
func (s *Store) readAntigravityOrcaRule(identities []identityPoint) (antigravityOrcaRule, error) {
	var rule *antigravityHistoryFile
	if err := loadOptional(filepath.Join(s.home, ".token-meter", "antigravity-history.json"), &rule); err != nil || rule == nil {
		return antigravityOrcaRule{}, nil
	}
	if !device.ValidID(rule.AccountHash) || len(rule.OrcaDeviceIDs) == 0 {
		return antigravityOrcaRule{}, nil
	}
	devices, ok := validDeviceIDSet(rule.OrcaDeviceIDs)
	if !ok || !devices[s.id] {
		return antigravityOrcaRule{}, nil
	}

	targetHash := rule.AccountHash
	type observedHash struct {
		hash string
		at   int64
	}
	evidence := make([]observedHash, 0, len(identities))
	for _, point := range identities {
		if point.hash != "" && point.at > 0 {
			evidence = append(evidence, observedHash{hash: point.hash, at: point.at})
		}
	}
	rows, err := s.db.Query(`SELECT account_hash, observed FROM quota_read
		WHERE provider='antigravity' AND device=? AND account_hash!='' ORDER BY observed`, s.id)
	if err != nil {
		return antigravityOrcaRule{}, err
	}
	defer rows.Close()
	for rows.Next() {
		var hash string
		var observed int64
		if err := rows.Scan(&hash, &observed); err != nil {
			return antigravityOrcaRule{}, err
		}
		if hash != "" && observed > 0 {
			evidence = append(evidence, observedHash{hash: hash, at: observed})
		}
	}
	if err := rows.Err(); err != nil {
		return antigravityOrcaRule{}, err
	}

	var stopAt time.Time
	recordStop := func(at time.Time) {
		if at.IsZero() {
			return
		}
		at = at.UTC()
		if stopAt.IsZero() || at.Before(stopAt) {
			stopAt = at
		}
	}

	hashesBySecond := map[int64]string{}
	conflictSeconds := map[int64]bool{}
	for _, item := range evidence {
		if prev, seen := hashesBySecond[item.at]; seen && prev != item.hash {
			conflictSeconds[item.at] = true
			recordStop(time.Unix(item.at, 0).UTC())
		} else {
			hashesBySecond[item.at] = item.hash
		}
		if item.hash != targetHash {
			recordStop(time.Unix(item.at, 0).UTC())
		}
	}

	var firstTargetAt time.Time
	for _, item := range evidence {
		if item.hash != targetHash || conflictSeconds[item.at] {
			continue
		}
		at := time.Unix(item.at, 0).UTC()
		if firstTargetAt.IsZero() || at.Before(firstTargetAt) {
			firstTargetAt = at
		}
	}
	if firstTargetAt.IsZero() {
		return antigravityOrcaRule{}, nil
	}

	state := account.ReadAntigravityLocalState(s.home)
	if state.LoginHash != "" && state.LoginHash != targetHash {
		switch {
		case !state.CheckedAt.IsZero():
			recordStop(state.CheckedAt)
		case !state.InterruptedAt.IsZero():
			recordStop(state.InterruptedAt)
		default:
			return antigravityOrcaRule{}, nil
		}
	}
	if state.QuotaLoginHash != "" && state.QuotaLoginHash != targetHash {
		recordStop(state.QuotaObservedAt)
	}
	if !state.InterruptedAt.IsZero() && (state.LoginHash != targetHash || !state.CheckedAt.After(state.InterruptedAt)) {
		recordStop(state.InterruptedAt)
	}
	if state.Authenticating && !state.QuotaObservedAt.IsZero() {
		recordStop(state.QuotaObservedAt)
	}
	if !stopAt.IsZero() && !firstTargetAt.Before(stopAt) {
		return antigravityOrcaRule{}, nil
	}
	return antigravityOrcaRule{hash: targetHash, stopAt: stopAt}, nil
}

func (h antigravityHistory) readingHash(deviceID, hash string, observed time.Time) string {
	// Published quota history records whole seconds.
	if hash == "" && h.devices[deviceID] && !observed.Add(time.Second).After(h.before) {
		return h.hash
	}
	return hash
}

func (h antigravityHistory) usageHash(deviceID, hash string, until time.Time) string {
	if hash == "" && h.devices[deviceID] && !until.After(h.before) {
		return h.hash
	}
	return hash
}

// Daily snapshots contain the origin's date but no offset. For a remote
// calendar day, use the latest possible midnight anywhere on Earth.
func antigravityDayEnd(day time.Time, local bool) time.Time {
	if local {
		return day.AddDate(0, 0, 1)
	}
	return time.Date(day.Year(), day.Month(), day.Day()+1, 12, 0, 0, 0, time.UTC)
}
