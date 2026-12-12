package account

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"time"
)

// Standalone nodes have no desktop schema. Never create an empty desktop
// ledger: its presence tells the indexer that a desktop usage database exists.
const standaloneRedemptions = `CREATE TABLE IF NOT EXISTS codex_reset_redemptions (
	account_hash TEXT NOT NULL, credit_hash TEXT NOT NULL,
	idempotency_key TEXT NOT NULL CHECK(length(idempotency_key)>0),
	state TEXT NOT NULL CHECK(state IN ('pending','succeeded','nothingToReset','noCredit')),
	quota_hash TEXT NOT NULL, owner TEXT NOT NULL, lease_until REAL NOT NULL,
	updated_at REAL NOT NULL, PRIMARY KEY(account_hash,credit_hash))`

const resetOperations = `CREATE TABLE IF NOT EXISTS codex_reset_operations (
	operation_id TEXT PRIMARY KEY, source_id TEXT NOT NULL, requester TEXT NOT NULL,
	account_hash TEXT NOT NULL, credit_hash TEXT NOT NULL, quota_hash TEXT NOT NULL,
	available_count INTEGER NOT NULL,
	expires_at REAL NOT NULL, valid_until INTEGER NOT NULL, confirmation_hash TEXT NOT NULL,
	state TEXT NOT NULL, refresh_pending INTEGER NOT NULL DEFAULT 0)`

// Desktop requests use "" and paired devices use hexadecimal public keys.
const automaticRequester = "automatic"

type resetOperation struct {
	resetTarget
	id, source, requester, state string
	availableCount               int
	refreshPending               bool
	validUntil                   int64
}

func desktopResetDB(home string) (*sql.DB, error) {
	path := filepath.Join(home, ".token-meter", "tokenmeter.sqlite")
	return sql.Open("sqlite", sqliteFile(path)+"?mode=rw&_pragma=busy_timeout(4000)&_txlock=immediate")
}

const ledgerSetting = "codex.resetLedger"
const readLedgerSetting = "SELECT v FROM settings WHERE k=?"

func existingLedger(ctx context.Context, home string, desktop *sql.DB) (string, error) {
	if desktop == nil {
		if _, err := os.Stat(filepath.Join(home, ".token-meter", "tokenmeter.sqlite")); errors.Is(err, os.ErrNotExist) {
			return "node", nil
		} else if err != nil {
			return "", err
		}
		var err error
		desktop, err = desktopResetDB(home)
		if err != nil {
			return "", err
		}
		defer desktop.Close()
	}
	var found bool
	if err := desktop.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM sqlite_master
		WHERE type='table' AND name='codex_reset_redemptions')`).Scan(&found); err != nil {
		return "", err
	}
	if found {
		return "desktop", nil
	}
	return "node", nil
}

// The choice and standalone tables must survive a restart together. Never
// switch to a different ledger if the selected file becomes unavailable.
func (r CodexResetService) pinLedger(ctx context.Context, kind string) (string, error) {
	tx, err := r.Node.BeginTx(ctx, nil)
	if err != nil {
		return "", err
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, "INSERT OR IGNORE INTO settings(k,v) VALUES(?,?)", ledgerSetting, kind)
	if err != nil {
		return "", err
	}
	inserted, err := res.RowsAffected()
	if err != nil {
		return "", err
	}
	if err = tx.QueryRowContext(ctx, readLedgerSetting, ledgerSetting).Scan(&kind); err != nil {
		return "", err
	}
	if kind == "node" && inserted == 1 {
		if _, err = tx.ExecContext(ctx, standaloneRedemptions); err != nil {
			return "", err
		}
		if _, err = tx.ExecContext(ctx, resetOperations); err != nil {
			return "", err
		}
	}
	return kind, tx.Commit()
}

func (r CodexResetService) ledgerKind(ctx context.Context, initialize bool, desktop *sql.DB) (string, error) {
	var kind string
	err := r.Node.QueryRowContext(ctx, readLedgerSetting, ledgerSetting).Scan(&kind)
	if errors.Is(err, sql.ErrNoRows) {
		kind, err = existingLedger(ctx, r.Home, desktop)
		if err != nil {
			return "", err
		}
		if initialize {
			kind, err = r.pinLedger(ctx, kind)
		} else if kind == "node" {
			return "", nil
		}
	}
	if err == nil && kind != "desktop" && kind != "node" {
		return "", errors.New("invalid reset ledger")
	}
	return kind, err
}

func (r CodexResetService) ledger(ctx context.Context, initialize bool) (*sql.DB, error) {
	kind, err := r.ledgerKind(ctx, initialize, nil)
	if err != nil || kind == "" {
		return nil, err
	}
	if kind == "node" {
		return r.Node, nil
	}
	db, err := desktopResetDB(r.Home)
	if err != nil {
		return nil, err
	}
	if initialize {
		if _, err = db.ExecContext(ctx, resetOperations); err != nil {
			r.closeLedger(db)
			return nil, err
		}
	}
	return db, nil
}

func (r CodexResetService) closeLedger(db *sql.DB) {
	if db != nil && db != r.Node {
		db.Close()
	}
}

func hasResetOperations(ctx context.Context, tx *sql.Tx) (bool, error) {
	var exists bool
	err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM sqlite_master
		WHERE type='table' AND name='codex_reset_operations')`).Scan(&exists)
	return exists, err
}

const operationColumns = `operation_id, source_id, requester, account_hash, credit_hash, quota_hash, available_count,
	expires_at, state, refresh_pending, valid_until`

func scanOperation(row *sql.Row) (resetOperation, error) {
	var op resetOperation
	err := row.Scan(&op.id, &op.source, &op.requester, &op.account, &op.credit, &op.quota, &op.availableCount,
		&op.expires, &op.state, &op.refreshPending, &op.validUntil)
	if op.requester != automaticRequester {
		op.mode = manualReset
	}
	return op, err
}

// Only states that precede the send transaction can expire. Retain the
// receipt even when the client saved its ID but never reached this source.
func expireSelections(ctx context.Context, tx *sql.Tx, account string, now int64) error {
	_, err := tx.ExecContext(ctx, `UPDATE codex_reset_operations SET state='expired', confirmation_hash=''
		WHERE account_hash=? AND state IN ('prepared','checking') AND valid_until<=?`, account, now)
	return err
}

// A source can have several unconfirmed selections. Only one may advance
// through checking, provider submission and the subsequent official refresh.
func activeOperation(ctx context.Context, tx *sql.Tx, source, account, except string, now int64, includePrepared bool) (resetOperation, error) {
	op, err := scanOperation(tx.QueryRowContext(ctx, `SELECT `+operationColumns+` FROM codex_reset_operations
		WHERE account_hash=? AND (?='' OR source_id=?) AND operation_id<>?
		AND (((state='checking' OR (? AND state='prepared')) AND valid_until>?) OR state='uncertain' OR (state='succeeded' AND refresh_pending=1))
		ORDER BY state='succeeded' LIMIT 1`, account, source, source, except, includePrepared, now))
	if errors.Is(err, sql.ErrNoRows) {
		return resetOperation{}, nil
	}
	return op, err
}

func (r CodexResetService) blocker(ctx context.Context, tx *sql.Tx, login codexLoginInfo) (resetOperation, error) {
	exists, err := hasResetOperations(ctx, tx)
	if err != nil {
		return resetOperation{}, err
	}
	if exists {
		op, err := activeOperation(ctx, tx, r.Source, login.hash, "", time.Now().Unix(), false)
		if err != nil || op.id != "" {
			return op, err
		}
	}
	blocked, err := pendingRedemption(ctx, tx, login.hash, login.legacyHash, "")
	if blocked {
		return resetOperation{state: "uncertain", resetTarget: resetTarget{account: login.hash}}, nil
	}
	return resetOperation{}, err
}

func (r CodexResetService) currentReset(ctx context.Context, db *sql.DB, login codexLoginInfo) (resetOperation, error) {
	if db == nil {
		// A concurrent first preparation may have pinned a standalone ledger
		// while this request was waiting for the provider.
		var err error
		db, err = r.ledger(ctx, false)
		if err != nil || db == nil {
			return resetOperation{}, err
		}
		defer r.closeLedger(db)
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return resetOperation{}, err
	}
	defer tx.Rollback()
	return r.blocker(ctx, tx, login)
}

func (r CodexResetService) prepare(ctx context.Context, db *sql.DB, login codexLoginInfo, target resetTarget, started time.Time, response CodexResetResponse) CodexResetResponse {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return response.withStatus("unavailable")
	}
	defer tx.Rollback()
	now := time.Now()
	if err = expireSelections(ctx, tx, target.account, now.Unix()); err != nil {
		return response.withStatus("unavailable")
	}
	op, err := r.blocker(ctx, tx, login)
	if err != nil {
		return response.withStatus("unavailable")
	}
	if op.state != "" {
		if err = tx.Commit(); err != nil {
			return response.withStatus("unavailable")
		}
		return r.operationResponse(response, op)
	}
	// Another claim may have completed, including its refresh, during the
	// provider read. Do not issue a confirmation from that overlapping read.
	var changed bool
	err = tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM codex_reset_redemptions
		WHERE account_hash IN (?,?) AND ((credit_hash=? AND state IN ('succeeded','noCredit'))
		OR (state='succeeded' AND updated_at>=?)))`,
		target.account, login.legacyHash, target.credit, float64(started.UnixNano())/1e9).Scan(&changed)
	if err != nil {
		return response.withStatus("unavailable")
	}
	if changed {
		if err = tx.Commit(); err != nil {
			return response.withStatus("unavailable")
		}
		return response.withStatus("quotaChanged")
	}
	id, secret := resetUUID(), resetUUID()
	validUntil := now.Add(2 * time.Minute).Unix()
	_, err = tx.ExecContext(ctx, `INSERT INTO codex_reset_operations
		(operation_id, source_id, requester, account_hash, credit_hash, quota_hash, available_count, expires_at, valid_until, confirmation_hash, state)
		VALUES (?,?,?,?,?,?,?,?,?,?,'prepared')`, id, r.Source, r.Requester, target.account, target.credit, target.quota,
		response.Snapshot.ResetCredits.AvailableCount, target.expires, validUntil, accountHash([]byte(secret)))
	if err != nil || tx.Commit() != nil {
		return response.withStatus("unavailable")
	}
	response.OperationID, response.Confirmation = id, secret
	response.ExpiresAt, response.ValidUntil = ccEpoch(target.expires), ccEpoch(float64(validUntil))
	return response.withStatus("prepared")
}

func (r CodexResetService) ownOperation(ctx context.Context, tx *sql.Tx, account, id string) (resetOperation, error) {
	return scanOperation(tx.QueryRowContext(ctx, `SELECT `+operationColumns+` FROM codex_reset_operations
		WHERE operation_id=? AND account_hash=? AND source_id=? AND requester=?`, id, account, r.Source, r.Requester))
}

func (r CodexResetService) operation(ctx context.Context, db *sql.DB, account, id string) (resetOperation, error) {
	// Expiry and the last pre-send claim must be mutually exclusive.
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return resetOperation{}, err
	}
	defer tx.Rollback()
	if err = expireSelections(ctx, tx, account, time.Now().Unix()); err != nil {
		return resetOperation{}, err
	}
	op, err := r.ownOperation(ctx, tx, account, id)
	if err != nil {
		return resetOperation{}, err
	}
	return op, tx.Commit()
}

// Claim the confirmation in the transaction that checks for competing
// attempts. A rejected selection gets its own definite, unsent receipt.
func (r CodexResetService) beginSubmission(ctx context.Context, db *sql.DB, request CodexResetSubmission, login codexLoginInfo) (resetOperation, error) {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return resetOperation{}, err
	}
	defer tx.Rollback()
	now := time.Now().Unix()
	if err = expireSelections(ctx, tx, request.Account, now); err != nil {
		return resetOperation{}, err
	}
	active, err := r.blocker(ctx, tx, login)
	if err != nil {
		return resetOperation{}, err
	}
	next := "checking"
	if active.state != "" {
		next = "quotaChanged"
	}
	result, err := tx.ExecContext(ctx, `UPDATE codex_reset_operations SET state=?, confirmation_hash=''
		WHERE operation_id=? AND account_hash=? AND source_id=? AND requester=? AND state='prepared'
		AND valid_until>? AND confirmation_hash=?`, next, request.OperationID, request.Account, r.Source, r.Requester,
		now, accountHash([]byte(request.Confirmation)))
	if err != nil {
		return resetOperation{}, err
	}
	if n, err := result.RowsAffected(); err != nil || n != 1 {
		return resetOperation{}, sql.ErrNoRows
	}
	op, err := r.ownOperation(ctx, tx, request.Account, request.OperationID)
	if err != nil {
		return resetOperation{}, err
	}
	return op, tx.Commit()
}

func (op resetOperation) claim(ctx context.Context, db *sql.DB, legacy string, check func() error) (*codexResetClaim, error) {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	claim, status, err := claimResetTx(ctx, tx, op.resetTarget, legacy, manualOwner+op.id, time.Now())
	if err != nil {
		return nil, err
	}
	if claim == nil {
		return nil, resetRejection(status)
	}
	if err = check(); err != nil {
		return nil, err
	}
	// This transition and the original lease must become durable together,
	// before the first byte of the provider request can be written.
	result, err := tx.ExecContext(ctx, `UPDATE codex_reset_operations SET state='uncertain'
		WHERE operation_id=? AND state='checking' AND valid_until>?`, op.id, time.Now().Unix())
	if err != nil {
		return nil, err
	}
	if n, err := result.RowsAffected(); err != nil || n != 1 {
		return nil, resetRejection("expired")
	}
	if err = tx.Commit(); err != nil {
		return nil, err
	}
	return claim, nil
}

func (op resetOperation) finish(ctx context.Context, db *sql.DB, claim *codexResetClaim, status string) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	expected := "checking"
	if claim != nil {
		expected = "uncertain"
		if err := finishCodex(ctx, tx, claim, status, time.Now()); err != nil {
			return err
		}
	}
	var result sql.Result
	if op.mode == manualReset || claim == nil {
		result, err = tx.ExecContext(ctx, `UPDATE codex_reset_operations SET state=?, refresh_pending=?
			WHERE operation_id=? AND state=?`, status, status == "succeeded", op.id, expected)
	} else {
		// Pending automatic attempts retry via the existing journal and key.
		// Only an acknowledged use needs a durable, account-wide refresh gate.
		if claim.unsent || status != "succeeded" {
			return tx.Commit()
		}
		result, err = tx.ExecContext(ctx, `INSERT INTO codex_reset_operations
			(operation_id, source_id, requester, account_hash, credit_hash, quota_hash, available_count,
			 expires_at, valid_until, confirmation_hash, state, refresh_pending)
			VALUES (?,?,?,?,?,?,?,?,0,'','succeeded',1)`, claim.owner, op.source, op.requester,
			claim.account, claim.credit, op.quota, op.availableCount, op.expires)
	}
	if err != nil {
		return err
	}
	if n, err := result.RowsAffected(); err != nil || n != 1 {
		return errors.New("reset operation changed")
	}
	return tx.Commit()
}
