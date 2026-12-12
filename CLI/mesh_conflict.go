package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
	"math/rand/v2"
	"strconv"
	"strings"
)

// Candidate conflicts and remote 409s share the public error code. Retain
// the actual signed operation for comparison with the pre-packet ledger.
type confirmedMismatch struct{ other historyOp }

func (e *confirmedMismatch) Error() string {
	return fmt.Sprintf("%v at sequence %d", errHistoryConflict, e.other.Seq)
}
func (e *confirmedMismatch) Unwrap() error { return errHistoryConflict }

func conflictPrefix(peerID string) string { return "mesh.conflict." + peerID + "." }

// Bind a response to this particular isolation, even if a second connection
// resolves it and observes another fork at the very same sequence.
func reviewPosition(review string) int64 {
	if review == "" || len(review) > 33 { // 19 decimal digits + separator + 13 base-36 digits.
		return 0
	}
	position, tag, _ := strings.Cut(review, ".")
	seq, err := strconv.ParseInt(position, 10, 64)
	if err != nil || seq < 1 || seq == math.MaxInt64 || strconv.FormatInt(seq, 10) != position {
		return 0
	}
	n, err := strconv.ParseUint(tag, 36, 64)
	if err != nil || strconv.FormatUint(n, 36) != tag {
		return 0
	}
	return seq
}

func (s *Store) checkSignedHistory(ctx context.Context, peerID, origin string, seq int64, env Envelope, review string) error {
	batch, err := verifyHistory(env)
	if err != nil {
		return err
	}
	if _, err = batch.mutations(); err != nil {
		return err
	}
	return s.verifyHistoryPoint(ctx, peerID, origin, seq, batch, review)
}

func requireReview(ctx context.Context, db meshReader, peerID, origin, expected string) error {
	var current string
	err := db.QueryRowContext(ctx, "SELECT coalesce((SELECT v FROM settings WHERE k=?),'')", conflictPrefix(peerID)+origin).Scan(&current)
	if err != nil {
		return err
	}
	if current != expected {
		return fmt.Errorf("%w: history review required or superseded", errHistoryConflict)
	}
	return nil
}

func checkConfirmedOverlap(tx *sql.Tx, page historyBatch) error {
	_, _, err := checkOverlap(tx, page, page.Ops[len(page.Ops)-1].Seq)
	if errors.Is(err, errCandidateConflict) {
		return nil
	}
	return err
}

// Re-read and verify the signed witness before a conflicting overlap can
// become durable. This also excludes any evidence rolled back with the page.
func confirmMismatch(ctx context.Context, tx *sql.Tx, peerID, origin string, mismatch *confirmedMismatch) error {
	op := mismatch.other
	local, _, err := storedWitness(ctx, tx, origin, op.Seq)
	if err != nil {
		return errors.Join(mismatch, err)
	}
	if sameOperation(local.Ops[op.Seq-local.Ops[0].Seq], op) {
		return mismatch
	}
	return rememberMismatch(tx, peerID, origin, mismatch)
}

func rememberMismatch(tx *sql.Tx, peerID, origin string, mismatch *confirmedMismatch) error {
	value := strconv.FormatInt(mismatch.other.Seq, 10) + "." + strconv.FormatUint(rand.Uint64(), 36)
	_, err := tx.Exec(`INSERT INTO settings(k,v) VALUES(?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v`,
		conflictPrefix(peerID)+origin, value)
	if err == nil {
		err = tx.Commit()
	}
	if err != nil {
		return errors.Join(mismatch, err)
	}
	return mismatch
}

// The caller has verified the origin signature and all operations. This
// transaction only compares proofs and manages the peer's isolation.
func (s *Store) verifyHistoryPoint(ctx context.Context, peerID, origin string, seq int64, other historyBatch, review string) error {
	if other.Origin != origin || len(other.proof) == 0 || len(other.Ops) == 0 || other.Ops[0].Seq > seq || other.Ops[len(other.Ops)-1].Seq < seq ||
		review != "" && reviewPosition(review) != seq {
		return errors.New("history witness misses the requested operation")
	}
	// Local history_log is append-only. Read it before reserving the writer.
	var local historyBatch
	var err error
	if origin == s.id {
		local, err = s.historyBatch(other.Ops[0].Seq-1, len(other.Ops))
		if err != nil {
			return err
		}
		if len(local.Ops) == 0 || local.Ops[0].Seq > seq || local.Ops[len(local.Ops)-1].Seq < seq {
			return errors.New("missing local history witness")
		}
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = checkReplicationGrant(ctx, tx, peerID); err != nil {
		return err
	}
	if err = requireReview(ctx, tx, peerID, origin, review); err != nil {
		return err
	}
	var trusted int64
	if origin != s.id {
		local, trusted, err = storedWitness(ctx, tx, origin, seq)
		if err != nil {
			return err
		}
	}
	// Do not replace an unresolved position with another difference in
	// the same page. Check the requested position first.
	x, y := local.Ops[seq-local.Ops[0].Seq], other.Ops[seq-other.Ops[0].Seq]
	if !sameOperation(x, y) {
		mismatch := &confirmedMismatch{y}
		if review != "" {
			return mismatch
		}
		return rememberMismatch(tx, peerID, origin, mismatch)
	}
	if op := differingOperation(local, other, trusted); op != nil {
		return rememberMismatch(tx, peerID, origin, &confirmedMismatch{*op})
	}
	// A signed page may extend beyond the selected witness on either side.
	// Check it now, even if the accompanying update is later rejected.
	if origin != s.id && (other.Ops[0].Seq < trusted || other.Ops[len(other.Ops)-1].Seq > local.Ops[len(local.Ops)-1].Seq) {
		err = checkConfirmedOverlap(tx, other)
		var mismatch *confirmedMismatch
		if errors.As(err, &mismatch) {
			return confirmMismatch(ctx, tx, peerID, origin, mismatch)
		}
		if err != nil {
			return err
		}
	}
	if review == "" {
		return nil
	}
	if _, err = tx.Exec("DELETE FROM settings WHERE k=? AND v=?", conflictPrefix(peerID)+origin, review); err != nil {
		return err
	}
	return tx.Commit()
}
