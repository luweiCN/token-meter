package main

import (
	"errors"
	"path/filepath"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

type antigravityHistory struct {
	hash    string
	devices map[string]bool
	before  time.Time
}

func (s *Store) readAntigravityHistory(points []identityPoint) (antigravityHistory, error) {
	var rule *struct {
		AccountHash string   `json:"accountHash"`
		DeviceIDs   []string `json:"deviceIds"`
		Before      string   `json:"before"`
	}
	if err := loadOptional(filepath.Join(s.home, ".token-meter", "antigravity-history.json"), &rule); err != nil {
		return antigravityHistory{}, err
	}
	if rule == nil {
		return antigravityHistory{}, nil
	}
	before, err := time.Parse(time.RFC3339Nano, rule.Before)
	if err != nil || !strings.HasSuffix(rule.Before, "Z") || before.Unix() <= 0 || before.After(time.Now()) ||
		!device.ValidID(rule.AccountHash) || len(rule.DeviceIDs) == 0 {
		return antigravityHistory{}, errors.New("无效的 Antigravity 历史归属规则")
	}
	devices := make(map[string]bool, len(rule.DeviceIDs))
	for _, id := range rule.DeviceIDs {
		if !device.ValidID(id) || devices[id] {
			return antigravityHistory{}, errors.New("Antigravity 历史归属规则的设备 ID 无效或重复")
		}
		devices[id] = true
	}
	for _, point := range points {
		if devices[point.device] && point.hash == rule.AccountHash {
			return antigravityHistory{hash: rule.AccountHash, before: before, devices: devices}, nil
		}
	}
	// The rule can be installed before the signed identity reaches this node.
	return antigravityHistory{}, nil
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
