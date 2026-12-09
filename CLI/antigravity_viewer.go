package main

import (
	"math"
	"slices"
	"strings"

	"github.com/luweiCN/token-meter/internal/windowusage"
)

func antigravityViewerReadings(readings []windowusage.Reading, identities []identityPoint) []windowusage.Reading {
	type second struct {
		device string
		at     int64
	}
	hashes := map[second]string{}
	for _, identity := range identities {
		if identity.hash == "" {
			continue
		}
		key := second{identity.device, identity.at}
		if known, ok := hashes[key]; ok && known != identity.hash {
			hashes[key] = ""
		} else {
			hashes[key] = identity.hash
		}
	}
	// History timestamps are whole seconds. A current snapshot from a
	// switch within that second can have the same values as the older login.
	return slices.DeleteFunc(slices.Clone(readings), func(reading windowusage.Reading) bool {
		hash, known := hashes[second{reading.Device, reading.At.Unix()}]
		return reading.Provider == "antigravity" && known && (hash == "" || hash != reading.AccountHash)
	})
}

func viewerAntigravityGroup(quota Quota, groups []windowAccount, readings []windowusage.Reading) int {
	origin := quota.origin
	if origin == "" {
		origin = quota.Account
	}
	at := quotaTime(quota.Observed)
	if at.IsZero() {
		return -1
	}
	match := -1
	for i, group := range groups {
		if group.Provider != quota.Provider || !slices.ContainsFunc(group.Devices, func(device windowDevice) bool { return device.ID == origin }) {
			continue
		}
		found := len(quota.Windows) > 0
		for _, window := range quota.Windows {
			if !slices.ContainsFunc(readings, func(reading windowusage.Reading) bool {
				if reading.Provider != quota.Provider || reading.Device != origin || reading.AccountHash != group.Hash ||
					reading.WindowID != window.ID || !reading.At.Equal(at) || !reading.ResetAt.Equal(quotaTime(window.ResetAt)) {
					return false
				}
				if window.Remaining != nil {
					return reading.HasPercent && math.Abs(reading.Remaining-*window.Remaining) < 1e-6
				}
				return reading.Balance != "" && reading.Balance == firstAmount(window.RemainingAmount, window.UsedAmount, window.TotalAmount) &&
					strings.EqualFold(reading.BalanceUnit, window.Unit)
			}) {
				found = false
				break
			}
		}
		if found {
			if match >= 0 {
				return -1
			}
			match = i
		}
	}
	return match
}
