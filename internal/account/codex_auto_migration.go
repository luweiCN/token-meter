package account

import (
	"context"
	"errors"
	"fmt"
)

// The caller holds the original node's daemon lock and binding transaction.
// Commit the desktop change first: a crash may leave both policies off, but
// an old supervisor must never restart with a second live authorization.
func RetireLegacyCodexAuto(ctx context.Context, home, owner string, activate func() error) error {
	db, err := desktopResetDB(home)
	if err != nil {
		return err
	}
	defer db.Close()
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if id, _ := CodexAutoLogin(home); owner == "" || id != owner {
		return errors.New("legacy Codex auto owner does not match the official login")
	}
	const key = "codex.resetCredits.autoRedeemEnabled"
	var version int64
	err = tx.QueryRowContext(ctx, `UPDATE settings SET value_json='0',value_type='int',
		version=(SELECT max(version)+1 FROM settings),updated_at=CURRENT_TIMESTAMP,updated_by='migrator'
		WHERE key=? AND value_json IN ('1','true') RETURNING version`, key).Scan(&version)
	if err != nil {
		return fmt.Errorf("cannot retire the enabled legacy Codex auto setting: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("cannot confirm legacy Codex auto shutdown: %w", err)
	}

	// Hold BEGIN IMMEDIATE again through the node commit, including the
	// readback. A concurrent change to the old switch invalidates migration.
	guard, err := db.BeginTx(ctx, nil)
	if err == nil {
		defer guard.Rollback()
		var off bool
		err = guard.QueryRowContext(ctx, `SELECT value_json='0' AND value_type='int' AND version=?
			FROM settings WHERE key=?`, version, key).Scan(&off)
		if err == nil && !off {
			err = errors.New("legacy Codex auto setting changed during migration")
		}
		if err == nil {
			err = activate()
		}
	}
	if err != nil {
		return fmt.Errorf("legacy shutdown committed; keep the service stopped and verify both settings: %w", err)
	}
	return nil
}
