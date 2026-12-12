package main

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"slices"
)

// Pair deletion and permission changes must remain effective even if an old
// CLI removes and re-adds the same key before the next daemon tick.
const codexAutoRevokeSQL = `
    INSERT OR IGNORE INTO codex_auto_removed(id)
    SELECT OLD.id FROM codex_auto_state
    WHERE OLD.id IN (SELECT value FROM json_each(CAST(body AS TEXT),'$.grant.data.computers')
                     UNION ALL SELECT value FROM json_each(CAST(body AS TEXT),'$.grant.data.viewers'));
END;`

const codexAutoSchema = `
CREATE TABLE IF NOT EXISTS codex_auto_state(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    body BLOB NOT NULL, conflicted INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS codex_auto_removed(id TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS codex_auto_conflict(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1), proof BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS codex_auto_changes(
    source TEXT NOT NULL, actor TEXT NOT NULL, change_id TEXT NOT NULL,
    account TEXT NOT NULL, request_hash TEXT NOT NULL, status TEXT NOT NULL,
    PRIMARY KEY(source,actor,change_id)) WITHOUT ROWID;
CREATE TRIGGER IF NOT EXISTS codex_auto_unpair AFTER DELETE ON peers BEGIN ` + codexAutoRevokeSQL + `
CREATE TRIGGER IF NOT EXISTS codex_auto_role AFTER UPDATE OF role ON peers WHEN OLD.role<>NEW.role BEGIN ` + codexAutoRevokeSQL

var (
	errAutoDenied  = errors.New("Codex auto settings not authorized")
	errAutoLeft    = errors.New("local Codex auto membership disabled")
	errAutoRemoved = errors.New("Codex auto member unpaired; revoke the member on the executor")
)

// One statement also works inside the automatic claim's final permission
// callback while another connection owns the node WAL writer transaction.
func (s *Store) autoState(ctx context.Context, db meshReader) (*autoState, error) {
	var raw []byte
	var conflict, removed, left bool
	err := db.QueryRowContext(ctx, `SELECT body,conflicted,EXISTS(SELECT 1 FROM codex_auto_removed),
        EXISTS(SELECT 1 FROM codex_auto_removed WHERE id=?)
        FROM codex_auto_state WHERE singleton=1`, s.id).Scan(&raw, &conflict, &removed, &left)
	if err != nil {
		return nil, err
	}
	if left {
		return nil, errAutoLeft
	}
	a, err := decodeAutoState(raw)
	if err != nil {
		return nil, err
	}
	if !slices.Contains(a.Grant.Data.Computers, s.id) {
		return nil, errAutoDenied
	}
	if conflict {
		return a, errAutoConflict
	}
	if removed {
		return a, errAutoRemoved
	}
	return a, nil
}

func (a *autoState) save(ctx context.Context, tx *sql.Tx) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO codex_auto_state(singleton,body) VALUES(1,?)
        ON CONFLICT(singleton) DO UPDATE SET body=excluded.body`, autoBytes(a))
	return err
}

func (a *autoState) installGrant(ctx context.Context, tx *sql.Tx) error {
	if err := a.save(ctx, tx); err != nil {
		return err
	}
	g := a.Grant.Data
	members := slices.Concat(g.Computers, g.Viewers)
	_, err := tx.ExecContext(ctx, `DELETE FROM codex_auto_removed WHERE id NOT IN (SELECT value FROM json_each(?))`, string(autoBytes(members)))
	return err
}

func autoRole(ctx context.Context, tx *sql.Tx, peerID string) (string, error) {
	var role string
	err := tx.QueryRowContext(ctx, `SELECT role FROM peers WHERE id=?`, peerID).Scan(&role)
	return role, err
}

func quarantineAuto(ctx context.Context, tx *sql.Tx, witness *autoEvidence) error {
	if _, err := tx.ExecContext(ctx, `UPDATE codex_auto_state SET conflicted=1 WHERE conflicted=0`); err != nil {
		return err
	}
	if witness != nil {
		_, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO codex_auto_conflict(singleton,proof) VALUES(1,?)`, autoBytes(witness))
		return err
	}
	return nil
}

func autoWitness(ctx context.Context, tx *sql.Tx, a *autoState) (*autoEvidence, error) {
	var body []byte
	err := tx.QueryRowContext(ctx, "SELECT proof FROM codex_auto_conflict WHERE singleton=1").Scan(&body)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var proof autoEvidence
	if decodeReplica(body, &proof) != nil || !proof.valid(a) {
		return nil, errAutoDenied
	}
	return &proof, nil
}

type autoPacket struct {
	autoHello
	Witness *autoEvidence `json:"witness,omitempty"`
	State   *autoState    `json:"state,omitempty"`
}

func (s *Store) codexAutoExchange(ctx context.Context, peerID string, incoming []byte) ([]byte, error) {
	if peerID == "" || peerID == s.id {
		return nil, errAutoDenied
	}
	var in *autoPacket
	if incoming != nil {
		in = &autoPacket{}
		if len(incoming) > maxAutoState || decodeReplica(incoming, in) != nil || in.Witness != nil && in.State != nil {
			return nil, errAutoDenied
		}
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if checkReplicationGrant(ctx, tx, peerID) != nil {
		return nil, errAutoDenied
	}
	out, err := s.exchangeAutoPacket(ctx, tx, peerID, in)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	if out == nil {
		return nil, nil
	}
	return autoBytes(out), nil
}

func (s *Store) exchangeAutoPacket(ctx context.Context, tx *sql.Tx, peer string, in *autoPacket) (*autoPacket, error) {
	a, status := s.autoState(ctx, tx)
	if a == nil {
		return nil, status
	}
	g := a.Grant.Data
	hello, err := a.hello(s.id, peer)
	if err != nil {
		return nil, err
	}
	out := &autoPacket{autoHello: hello}
	local := hello.To.Data
	if local.Grant == "" {
		// Never examine a removed peer's offer or return the replacement grant.
		return out, nil
	}
	if status != nil {
		var removed bool
		if err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM codex_auto_removed WHERE id=?)", peer).Scan(&removed); err != nil || removed {
			return nil, errAutoDenied
		}
	}
	if in != nil {
		if !in.valid(g, s.id, peer) {
			return nil, errAutoDenied
		}
		remote := in.To.Data
		switch {
		case remote.Grant == "":
			return nil, s.disableAutoMembership(ctx, tx)
		case remote.conflicts(local):
			// Both executors signed membership for these endpoints. Reply
			// with just our half of the proof, even on a one-way connection.
			witness := autoEvidence{in.autoHello, autoSubject(remote.Group, g.Account, peer)}
			return out, quarantineAuto(ctx, tx, &witness)
		case in.Witness != nil:
			if !in.Witness.valid(a) {
				return nil, errAutoDenied
			}
			return out, quarantineAuto(ctx, tx, in.Witness)
		case status != errAutoConflict && in.State != nil:
			if err := s.mergeAutoPacket(ctx, tx, peer, a, in, status); err != nil {
				return nil, err
			}
			return s.exchangeAutoPacket(ctx, tx, peer, nil)
		case status != errAutoConflict && remote.Generation > g.Generation:
			// The other side must prove a valid contraction before we
			// disclose anything beyond its own original authorization.
			return out, nil
		}
	}
	switch status {
	case errAutoConflict:
		out.Witness, err = autoWitness(ctx, tx, a)
	case nil:
		out.State = a
	}
	return out, err
}

func (s *Store) mergeAutoPacket(ctx context.Context, tx *sql.Tx, peer string, a *autoState, in *autoPacket, status error) error {
	other, err := decodeAutoState(autoBytes(in.State))
	if err != nil {
		return err
	}
	g, h := a.Grant.Data, other.Grant.Data
	if h.Account != g.Account || !slices.Contains(h.Computers, peer) || !slices.Contains(h.Computers, s.id) ||
		in.To.Data != other.permit(s.id) {
		return errAutoDenied
	}
	switch {
	case h.narrows(g):
		// A valid contraction is not a competing grant. Only the signer
		// itself must stop if its own durable sequence has gone backwards.
		if s.id == g.Executor {
			return quarantineAuto(ctx, tx, nil)
		}
		return other.installGrant(ctx, tx)
	case g.narrows(h):
		return nil
	case !bytes.Equal(a.Grant.Signature, other.Grant.Signature):
		return quarantineAuto(ctx, tx, nil)
	case status == nil:
		before := autoBytes(a)
		if err := a.merge(s.id, other); err != nil {
			return quarantineAuto(ctx, tx, nil)
		}
		if !bytes.Equal(before, autoBytes(a)) {
			return a.save(ctx, tx)
		}
	}
	return nil
}
