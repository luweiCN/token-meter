package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"math"
	"slices"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
)

// Local provisioning is the only trust bootstrap. An indirect member's pin
// must be independently checked by the operator on an actual paired device.
func (s *Store) installAuto(ctx context.Context, a autoState, legacyAccount string) error {
	g := a.Grant.Data
	if !g.valid() || !slices.Contains(g.Computers, s.id) {
		return errAutoDenied
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = s.autoState(ctx, tx); !errors.Is(err, sql.ErrNoRows) {
		if err == nil {
			return errors.New("Codex auto settings already bound")
		}
		return err
	}
	connected := len(g.Computers) == 1
	for _, id := range slices.Concat(g.Computers, g.Viewers) {
		if id == s.id {
			continue
		}
		role, err := autoRole(ctx, tx, id)
		if errors.Is(err, sql.ErrNoRows) {
			continue
		}
		if err != nil {
			return err
		}
		if slices.Contains(g.Computers, id) {
			if role != "peer" {
				return errAutoDenied
			}
			connected = true
		} else if role != "viewer" {
			return errAutoDenied
		}
	}
	if !connected {
		return errors.New("no paired Codex auto member")
	}
	legacy, err := account.LegacyCodexAutoEnabled(ctx, s.home)
	if err != nil {
		return err
	}
	activate := func() error {
		if g.Executor == s.id {
			if current, _ := account.CodexAutoLogin(s.home); current != g.Account {
				return errAutoDenied
			}
			g.Enabled = legacy
			a = newAutoState(s, g)
		}
		if err := a.installGrant(ctx, tx); err != nil {
			return err
		}
		return tx.Commit()
	}
	if !legacy {
		return activate()
	}
	if g.Executor != s.id || legacyAccount != g.Account {
		return errors.New("cannot verify ownership of the legacy Codex auto setting")
	}
	release, err := s.lockDeviceService()
	if err != nil {
		return fmt.Errorf("stop the original device service before migrating Codex auto settings: %w", err)
	}
	defer release()
	return account.RetireLegacyCodexAuto(ctx, s.home, legacyAccount, activate)
}

func (s *Store) bindAuto(ctx context.Context, input io.Reader) error {
	var g autoScope
	var legacy string
	if !readAutoObject(input, map[string]any{
		"executor": &g.Executor, "executorName": &g.ExecutorName, "account": &g.Account,
		"peers": &g.Computers, "viewers": &g.Viewers, "legacyAccount": &legacy,
	}) || g.Executor != s.id || !device.ValidID(g.Account) || legacy != "" && legacy != g.Account {
		return errAutoDenied
	}
	id, label := account.CodexAutoLogin(s.home)
	if id != g.Account {
		return errors.New("the bound account must match the official Codex login")
	}
	g.AccountLabel = label
	g.Generation = 1
	group := [32]byte{}
	rand.Read(group[:])
	g.Group = hex.EncodeToString(group[:])
	g.Computers = append(g.Computers, s.id)
	slices.Sort(g.Computers)
	slices.Sort(g.Viewers)
	g.Lead = 60
	return s.installAuto(ctx, autoState{Grant: autoSigned[autoScope]{Data: g}}, legacy)
}

func (s *Store) exportAuto(ctx context.Context) error {
	a, err := s.autoState(ctx, s.db)
	if err != nil {
		return err
	}
	if a.Grant.Data.Executor != s.id {
		return errAutoDenied
	}
	return printJSON(signAuto(s, *a))
}

func (s *Store) importAuto(ctx context.Context, executor string, input io.Reader) error {
	if executor == s.id || !device.ValidID(executor) {
		return errAutoDenied
	}
	body, err := io.ReadAll(io.LimitReader(input, maxAutoState+1))
	if err != nil {
		return err
	}
	var export autoSigned[autoState]
	if len(body) > maxAutoState || decodeReplica(bytes.TrimSpace(body), &export) != nil ||
		!export.valid(executor) || export.Data.Grant.Data.Executor != executor {
		return errAutoDenied
	}
	a, err := decodeAutoState(autoBytes(export.Data))
	if err != nil {
		return err
	}
	return s.installAuto(ctx, *a, "")
}

func (s *Store) revokeAuto(ctx context.Context, id string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	a, err := s.autoState(ctx, tx)
	if err != nil && !errors.Is(err, errAutoRemoved) {
		return err
	}
	g := a.Grant.Data
	if id == s.id || g.Executor != s.id || g.Generation == math.MaxUint64 {
		return errAutoDenied
	}
	// Never carry an unconfirmed enable across a membership change. Old
	// signatures (including in-flight edits) cannot be used in the new scope.
	g.Lead = a.effective().LeadMinutes
	g.Generation++
	g.Enabled = false
	if i := slices.Index(g.Computers, id); i >= 0 {
		g.Revoked = append(g.Revoked, signAuto(s, g.withdrawal(id)))
		g.Computers = slices.Delete(g.Computers, i, i+1)
	} else if i := slices.Index(g.Viewers, id); i >= 0 {
		g.Viewers = slices.Delete(g.Viewers, i, i+1)
	} else {
		return errAutoDenied
	}
	next := newAutoState(s, g)
	if err := next.installGrant(ctx, tx); err != nil {
		return err
	}
	return tx.Commit()
}

// Unlike an unpaired peer, the local identity can never disappear in a
// narrower grant that still authorizes this machine.
func (s *Store) disableAutoMembership(ctx context.Context, tx *sql.Tx) error {
	_, err := tx.ExecContext(ctx, "INSERT OR IGNORE INTO codex_auto_removed(id) VALUES(?)", s.id)
	return err
}

func (s *Store) leaveAuto(ctx context.Context) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	a, err := s.autoState(ctx, tx)
	if errors.Is(err, errAutoLeft) {
		return nil
	}
	if a == nil {
		return err
	}
	if a.Grant.Data.Executor == s.id {
		return errors.New("the executor cannot leave; revoke members on the executor")
	}
	if err := s.disableAutoMembership(ctx, tx); err != nil {
		return err
	}
	return tx.Commit()
}
