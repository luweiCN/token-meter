package main

import (
	"context"
	"database/sql"
	"errors"
	"math"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
)

type autoCheck struct {
	Scope            string `json:"scope"`
	Sequence         uint64 `json:"sequence"`
	Policy           string `json:"policy"`
	Enabled          string `json:"enabledVersion"`
	Lead             string `json:"leadVersion"`
	At               string `json:"checkedAt"`
	Status           string `json:"checkStatus"`
	ExpiresAt        string `json:"expiresAt,omitempty"`
	WaitingForExpiry bool   `json:"waitingForExpiry,omitempty"`
}

func (c autoCheck) valid(g autoScope) bool {
	if c.Scope != autoHash(g) || c.Sequence == 0 || !device.ValidID(c.Policy) || !device.ValidID(c.Enabled) || !device.ValidID(c.Lead) {
		return false
	}
	switch c.Status {
	case "disabled", "paused", "waiting", "needsLogin", "missingDetails", "succeeded", "nothingToReset", "noCredit", "uncertain", "unavailable", "unsupportedCLI":
	default:
		return false
	}
	at, err := time.Parse(time.RFC3339, c.At)
	if err != nil {
		return false
	}
	if c.ExpiresAt == "" {
		return !c.WaitingForExpiry
	}
	expires, err := time.Parse(time.RFC3339, c.ExpiresAt)
	return err == nil && expires.After(at) && (!c.WaitingForExpiry || c.Status == "waiting")
}

func (v autoSelection) policy(id string) account.CodexAutoPolicy {
	return account.CodexAutoPolicy{Account: id, Version: autoHash([2]string{v.writeEnabled, v.LeadVersion}), Enabled: v.Enabled, LeadMinutes: v.LeadMinutes}
}

// The policy names the bound account, never the currently logged-in one.
// CheckAutomatic checks the live login against it, including before submission.
func (s *Store) codexAutoPolicy(ctx context.Context) (account.CodexAutoPolicy, error) {
	a, err := s.autoState(ctx, s.db)
	if errors.Is(err, sql.ErrNoRows) || errors.Is(err, errAutoLeft) || err == nil && a.Grant.Data.Executor != s.id {
		return account.CodexAutoPolicy{}, nil
	}
	if err != nil {
		return account.CodexAutoPolicy{}, err
	}
	return a.effective().policy(a.Grant.Data.Account), nil
}

func (s *Store) recordAutoCheck(ctx context.Context, p account.CodexAutoPolicy, result account.CodexResetResult) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	a, err := s.autoState(ctx, tx)
	if err != nil {
		return err
	}
	g := a.Grant.Data
	if g.Executor != s.id {
		return errAutoDenied
	}
	current := a.effective()
	if current.policy(g.Account) != p {
		return nil
	}
	if p.Enabled == (result.Status == "disabled") {
		return errors.New("inconsistent Codex auto check")
	}
	now := time.Now().UTC()
	check := autoCheck{Scope: autoHash(g), Sequence: 1, Policy: p.Version, At: now.Format(time.RFC3339), Status: result.Status,
		Enabled: current.EnabledVersion, Lead: current.LeadVersion}
	if a.Check != nil {
		if a.Check.Data.Sequence == math.MaxUint64 {
			return errAutoConflict
		}
		check.Sequence = a.Check.Data.Sequence + 1
	}
	if expires, err := time.Parse(time.RFC3339, result.ExpiresAt); err == nil && expires.After(now) {
		check.ExpiresAt = result.ExpiresAt
		check.WaitingForExpiry = p.Enabled && result.WaitingForExpiry && result.Status == "waiting" &&
			expires.Sub(now) > time.Duration(p.LeadMinutes)*time.Minute
	}
	if !check.valid(g) {
		return errors.New("invalid Codex auto check")
	}
	proof := signAuto(s, check)
	a.Check = &proof
	if err := a.save(ctx, tx); err != nil {
		return err
	}
	return tx.Commit()
}

func (v *autoView) applyCheck(c autoCheck) {
	v.EnabledConfirmed = v.EnabledVersion == c.Enabled
	v.LeadConfirmed = v.LeadVersion == c.Lead
	if !v.EnabledConfirmed || !v.LeadConfirmed || c.Policy != v.policy(v.Account).Version {
		return
	}
	v.CheckedAt, v.CheckStatus = c.At, c.Status
	expires, err := time.Parse(time.RFC3339, c.ExpiresAt)
	checked, _ := time.Parse(time.RFC3339, c.At)
	now := time.Now()
	if err != nil || now.Before(checked) || !expires.After(now) {
		return
	}
	v.ExpiresAt = c.ExpiresAt
	v.WaitingForExpiry = c.WaitingForExpiry && expires.Sub(now) > time.Duration(v.LeadMinutes)*time.Minute
}
