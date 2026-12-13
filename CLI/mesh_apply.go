package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
)

func operationHash(op historyOp) []byte {
	data, _ := json.Marshal(op)
	sum := sha256.Sum256(data)
	return sum[:]
}

// A released collector may have moved the applied cursor without retaining
// any new evidence, even in the middle of a previous repair.
func repairCutoff(tx *sql.Tx, origin string, applied int64) (int64, error) {
	var cutoff, last int64
	err := tx.QueryRow(`SELECT coalesce((SELECT cutoff FROM history_repair WHERE origin=?),0),
		coalesce((SELECT max(last_seq) FROM history_ranges WHERE origin=? AND tail=0),0)`, origin, origin).Scan(&cutoff, &last)
	if err == nil && applied > max(cutoff, last) {
		cutoff = applied
		err = startRepair(tx, origin, cutoff)
	}
	return cutoff, err
}

func (s *Store) applyHistory(ctx context.Context, peerID string, batch historyBatch) error {
	return s.applyHistoryPacket(ctx, peerID, batch, nil, false)
}

func (s *Store) applyHistoryPacket(ctx context.Context, peerID string, batch historyBatch, anchor *historyBatch, evidenceOnly bool) error {
	origin := batch.Origin
	if origin == s.id || len(batch.proof) == 0 || len(batch.Ops) == 0 {
		return errors.New("invalid history source or proof")
	}
	changes, err := batch.mutations()
	if err != nil {
		return err
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = s.authorizeReplica(ctx, tx, peerID, origin); err != nil {
		return err
	}
	if err = requireReview(ctx, tx, peerID, origin, ""); err != nil {
		return err
	}
	if _, err = tx.Exec("SAVEPOINT incoming_history"); err != nil {
		return err
	}
	err = applySignedHistory(ctx, tx, batch, changes, anchor, evidenceOnly)
	var mismatch *confirmedMismatch
	if !errors.As(err, &mismatch) {
		return err
	}
	// The attached anchor may have been checked against evidence promoted
	// by this very packet. Only the pre-packet ledger can isolate a route.
	if _, rollbackErr := tx.Exec("ROLLBACK TO incoming_history"); rollbackErr != nil {
		return errors.Join(err, rollbackErr)
	}
	return confirmMismatch(ctx, tx, peerID, origin, mismatch)
}

func applySignedHistory(ctx context.Context, tx *sql.Tx, batch historyBatch, changes []*historyMutation, anchor *historyBatch, evidenceOnly bool) error {
	origin := batch.Origin
	covered, applied, err := historyProgress(ctx, tx, origin)
	if err != nil {
		return err
	}
	first, last := batch.Ops[0].Seq, batch.Ops[len(batch.Ops)-1].Seq
	if first > applied+1 || evidenceOnly && last > applied {
		return errors.New("history page skips unapplied operations")
	}
	if anchor != nil {
		if op := differingOperation(*anchor, batch, 0); op != nil {
			// Two incoming signatures can disagree at a position we have
			// never seen. Only a conflict with our own evidence is durable.
			for _, page := range []historyBatch{batch, *anchor} {
				if err := checkConfirmedOverlap(tx, page); err != nil {
					return err
				}
			}
			return fmt.Errorf("%w between incoming pages at sequence %d", errHistoryConflict, op.Seq)
		}
	}
	if evidenceOnly {
		ok, err := retainConfirmedPage(tx, batch)
		if err != nil {
			return err
		}
		if !ok {
			return errors.New("history proof crosses an unconfirmed operation")
		}
		return commitHistory(tx, anchor)
	}
	cutoff, err := repairCutoff(tx, origin, applied)
	if err != nil {
		return err
	}
	trusted, duplicate, err := checkOverlap(tx, batch, applied)
	if err != nil && !errors.Is(err, errCandidateConflict) {
		return err
	}
	if first > covered+1 && last <= cutoff && trusted != first {
		return errors.New("history page skips missing evidence")
	}
	if errors.Is(err, errCandidateConflict) {
		// No committed operation disagreed. Start over from the verified
		// ranges, accepting a replacement prefix in this transaction if possible.
		if err = discardCandidates(tx, origin, applied); err != nil {
			return err
		}
		covered, _, err = historyProgress(ctx, tx, origin)
		if err != nil {
			return err
		}
		if first > covered+1 && trusted != first {
			if err = tx.Commit(); err != nil {
				return err
			}
			return errCandidateConflict
		}
		cutoff = applied
		log.Printf("history %.12s: replacing conflicting unconfirmed evidence", origin)
		trusted, duplicate, err = checkOverlap(tx, batch, applied)
	}
	if err != nil {
		return err
	}
	if duplicate {
		return commitHistory(tx, anchor)
	}
	if first <= cutoff && last > cutoff {
		// The last effect in this suffix can no longer be corrected within
		// the old ledger. Check it before applying a live update to the same key.
		seen := map[[32]byte]bool{}
		var mismatched []int
		for i := int(cutoff - first); i >= 0; i-- {
			m := changes[i]
			if !seen[m.ref] {
				if err = m.compare(tx, origin, cutoff, batch.Ops[i], false); err != nil {
					if !errors.Is(err, errCandidateConflict) {
						return err
					}
					mismatched = append(mismatched, i)
				}
				seen[m.ref] = true
			}
		}
		if len(mismatched) > 0 {
			ok, restart, err := canHealLegacyCodexSuffix(tx, origin, cutoff, batch, changes, mismatched)
			if err != nil {
				return err
			}
			if restart {
				if err = startRepair(tx, origin, cutoff); err != nil {
					return err
				}
				if err = tx.Commit(); err != nil {
					return err
				}
				return errCandidateConflict
			}
			if !ok {
				return errCandidateConflict
			}
		}
	}
	if _, err = tx.Exec("SAVEPOINT received_page"); err != nil {
		return err
	}
	for i, op := range batch.Ops {
		if op.Seq <= applied {
			continue
		}
		m := changes[i]
		if cutoff > 0 {
			if err = m.capture(tx, origin, cutoff); err != nil {
				return err
			}
		}
		if err = m.write(tx); err != nil {
			return err
		}
	}
	if last > applied {
		if _, err = tx.Exec(`INSERT INTO settings(k,v) VALUES(?,?)
			ON CONFLICT(k) DO UPDATE SET v=excluded.v`, "history."+origin, last); err != nil {
			return err
		}
	}
	if err = saveHistoryProof(tx, batch, trusted); err != nil {
		return err
	}
	if cutoff > 0 {
		err = auditPage(tx, origin, cutoff)
		if errors.Is(err, errCandidateConflict) {
			if _, err = tx.Exec("ROLLBACK TO received_page"); err != nil {
				return err
			}
			if err = discardCandidates(tx, origin, applied); err != nil {
				return err
			}
			if err = tx.Commit(); err != nil {
				return err
			}
			return errCandidateConflict
		}
		if err != nil {
			return err
		}
	}
	return commitHistory(tx, anchor)
}

// Treat the entire page as a replay. Only matching evidence in this
// transaction can establish its contents, never the applied cursor alone.
func retainConfirmedPage(tx *sql.Tx, batch historyBatch) (bool, error) {
	trusted, duplicate, err := checkOverlap(tx, batch, batch.Ops[len(batch.Ops)-1].Seq)
	if err != nil || trusted != batch.Ops[0].Seq {
		return false, err
	}
	if !duplicate {
		err = saveHistoryProof(tx, batch, trusted)
	}
	return true, err
}

func commitHistory(tx *sql.Tx, anchor *historyBatch) error {
	if anchor != nil {
		// The primary page may have just confirmed more of the anchor.
		// A partial witness can authenticate the join but cannot be relayed.
		if _, err := retainConfirmedPage(tx, *anchor); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func saveHistoryProof(tx *sql.Tx, batch historyBatch, trusted int64) error {
	origin := batch.Origin
	first, last := batch.Ops[0].Seq, batch.Ops[len(batch.Ops)-1].Seq
	public := trusted == first
	var firstHash []byte
	if first == 1 {
		firstHash = operationHash(batch.Ops[0])
	}
	_, err := tx.Exec(`INSERT INTO history_pages(origin,first_seq,last_seq,envelope,public,trusted_from,digest,first_digest)
		VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(origin,last_seq,first_seq) DO UPDATE SET
		envelope=excluded.envelope,public=excluded.public,trusted_from=excluded.trusted_from,
		digest=excluded.digest,first_digest=excluded.first_digest`,
		origin, first, last, batch.proof, public, trusted, operationHash(batch.Ops[len(batch.Ops)-1]), firstHash)
	if err != nil {
		return err
	}
	if public {
		if err = mergeHistoryRange(tx, origin, 1, first, last); err != nil {
			return err
		}
	}
	return mergeHistoryRange(tx, origin, 0, first, last)
}

// A legacy write or a candidate replacement can require revisiting already
// stored pages. Keep that local work bounded even when there is no network delta.
func (s *Store) resumeRepairs(ctx context.Context) error {
	rows, err := s.db.QueryContext(ctx, `SELECT a.origin FROM history_repair a JOIN history_ranges r
		ON r.origin=a.origin AND r.tail=0 AND r.first_seq=1 AND r.last_seq>a.checked
		ORDER BY random() LIMIT 4`)
	if err != nil {
		return err
	}
	var origins []string
	for rows.Next() {
		var origin string
		if err = rows.Scan(&origin); err != nil {
			rows.Close()
			return err
		}
		origins = append(origins, origin)
	}
	rows.Close()
	if err = rows.Err(); err != nil {
		return err
	}
	for _, origin := range origins {
		if err = s.resumeRepair(ctx, origin); err != nil {
			log.Printf("history repair %.12s: %v", origin, err)
		}
	}
	s.resumeCodexMigrationScans(ctx)
	return nil
}

func (s *Store) resumeRepair(ctx context.Context, origin string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	_, applied, err := historyProgress(ctx, tx, origin)
	if err != nil {
		return err
	}
	cutoff, err := repairCutoff(tx, origin, applied)
	if err != nil || cutoff == 0 {
		return err
	}
	err = auditPage(tx, origin, cutoff)
	if errors.Is(err, errCandidateConflict) {
		if err = discardCandidates(tx, origin, applied); err != nil {
			return err
		}
		if err = tx.Commit(); err != nil {
			return err
		}
		return errCandidateConflict
	}
	if err != nil {
		return err
	}
	return tx.Commit()
}
