package main

import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
)

var (
	errHistoryConflict   = errors.New("signed history conflicts with existing ledger")
	errCandidateConflict = fmt.Errorf("%w: unconfirmed backfill", errHistoryConflict)
)

// Only new operations and matching, previously committed operations can be
// trusted before the ledger audit. Walk overlapping proofs from right to left
// to extend that suffix, including witnesses on quarantined pages.
func checkOverlap(tx *sql.Tx, batch historyBatch, applied int64) (int64, bool, error) {
	first, last := batch.Ops[0].Seq, batch.Ops[len(batch.Ops)-1].Seq
	rows, err := tx.Query(`SELECT first_seq,last_seq,envelope,public,trusted_from FROM history_pages
		WHERE origin=? AND last_seq BETWEEN ? AND ? AND first_seq<=?
		ORDER BY last_seq DESC`, batch.Origin, first, pageEnd(last-1), last)
	if err != nil {
		return 0, false, err
	}
	defer rows.Close()
	trustedFrom := max(first, min(last, applied)+1)
	var tentative bool
	var samePage int64
	for rows.Next() {
		var lo, hi, trusted int64
		var status int
		var raw []byte
		if err = rows.Scan(&lo, &hi, &raw, &status, &trusted); err != nil {
			return 0, false, err
		}
		var env Envelope
		var old historyBatch
		if json.Unmarshal(raw, &env) != nil || json.Unmarshal(env.Data, &old) != nil || old.Origin != batch.Origin ||
			int64(len(old.Ops)) != hi-lo+1 {
			return 0, false, errors.New("invalid stored history proof")
		}
		for seq := max(first, lo); seq <= min(last, hi); seq++ {
			x, y := old.Ops[seq-lo], batch.Ops[seq-first]
			if !sameOperation(x, y) {
				if seq >= trusted {
					return 0, false, &confirmedMismatch{other: y}
				}
				tentative = tentative || status == 0
			}
		}
		if hi >= trustedFrom-1 {
			trustedFrom = max(first, min(trustedFrom, trusted))
		}
		// Either boundary can cross an unsigned gap on the next hop.
		if status >= 0 && lo == first && hi == last {
			samePage = min(last+1, trusted)
		}
	}
	if err := rows.Err(); err != nil {
		return 0, false, err
	}
	if tentative {
		return trustedFrom, false, errCandidateConflict
	}
	return trustedFrom, samePage > 0 && samePage <= trustedFrom, nil
}

func rowDigest(row any) ([]byte, error) {
	data, err := json.Marshal(row)
	if err != nil {
		return nil, err
	}
	sum := sha256.Sum256(data)
	return sum[:], nil
}

func (m *historyMutation) ledgerDigest(tx *sql.Tx) ([]byte, error) {
	var err error
	var value any
	shared := false
	switch row := m.row.(type) {
	case historyFine:
		err = tx.QueryRow(`SELECT input,output,hit,written,cost,unknown_cost,events,daily
			FROM fine_usage WHERE device=? AND start=? AND agent=? AND model=? AND account_hash=? AND source=?`,
			row.Device, row.Start, row.Agent, row.Model, row.AccountHash, row.Source).
			Scan(&row.Input, &row.Output, &row.CacheRead, &row.CacheWrite, &row.CostMicros, &row.UnknownCost, &row.Events, &row.Daily)
		value = row
	case historyQuota:
		err = tx.QueryRow(`SELECT account_hash,alias,label,used_percent,remaining_percent,reset_at,duration_sec,balance,balance_unit
			FROM quota_read WHERE provider=? AND device=? AND window_id=? AND observed=?`,
			row.Provider, row.Device, row.WindowID, row.Observed).
			Scan(&row.AccountHash, &row.Alias, &row.Label, &row.Used, &row.Remaining, &row.ResetAt, &row.Duration, &row.Balance, &row.BalanceUnit)
		value = row
	case historyIdentity:
		// A receiver upgraded from schema 3 retained these under device=''.
		err = tx.QueryRow(`SELECT email,device='' FROM account_identity WHERE provider=? AND device IN (?,'')
			AND account_hash=? AND observed=? ORDER BY device DESC LIMIT 1`,
			row.Provider, row.Device, row.Hash, row.Observed).Scan(&row.Email, &shared)
		value = row
	}
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	digest, err := rowDigest(value)
	if shared {
		digest = append(digest, 0)
	}
	return digest, err
}

// Capture the old effect once, before a newly received update can hide it.
// Multiple downgrade/upgrade cycles may leave more than one observed cutoff.
func (m *historyMutation) capture(tx *sql.Tx, origin string, cutoff int64) error {
	prior, err := m.ledgerDigest(tx)
	if err != nil {
		return err
	}
	_, err = tx.Exec(`INSERT OR IGNORE INTO history_before(origin,ref,cutoff,prior,matched)
		VALUES(?,?,?,?,?)`, origin, m.ref[:], cutoff, prior, len(prior) == 0)
	return err
}

func (m *historyMutation) compare(tx *sql.Tx, origin string, cutoff int64, op historyOp, audit bool) error {
	var prior, expected []byte
	err := tx.QueryRow("SELECT prior FROM history_before WHERE origin=? AND ref=? AND cutoff=?", origin, m.ref[:], cutoff).Scan(&prior)
	if errors.Is(err, sql.ErrNoRows) {
		prior, err = m.ledgerDigest(tx)
	}
	if err != nil {
		return err
	}
	if op.Kind != "fine-delete" {
		expected, err = rowDigest(m.row)
		if err != nil {
			return err
		}
	}
	// Shared v3 identities have no origin-owned row to add to the count.
	state := boolArg(len(expected) != 0)
	if len(prior) == sha256.Size+1 {
		prior = prior[:sha256.Size]
		state = 0
	}
	if !bytes.Equal(prior, expected) {
		if !audit {
			return errCandidateConflict
		}
		state = -1
	}
	if !audit {
		return nil
	}
	if _, err = tx.Exec(`UPDATE history_before SET matched=coalesce(substr(prior,1,32),x'')=coalesce(?,x'')
		WHERE origin=? AND ref=? AND cutoff>=? AND cutoff<?`, expected, origin, m.ref[:], op.Seq, cutoff); err != nil {
		return err
	}
	_, err = tx.Exec(`INSERT INTO history_projection(origin,ref,state) VALUES(?,?,?)
		ON CONFLICT(origin,ref) DO UPDATE SET state=excluded.state`, origin, m.ref[:], state)
	return err
}

// Never trust projection flags left over from before a legacy writer advanced
// the cursor. Rebuild in sequence from retained signatures, one bounded page
// per transaction. The actual ledger and all confirmed pages stay in place.
func startRepair(tx *sql.Tx, origin string, cutoff int64) error {
	for _, q := range []string{
		"DELETE FROM history_projection WHERE origin=?",
		"DELETE FROM history_codex_ident WHERE origin=?",
		"DELETE FROM history_codex_quota WHERE origin=?",
	} {
		if _, err := tx.Exec(q, origin); err != nil {
			return err
		}
	}
	if _, err := tx.Exec("UPDATE history_before SET matched=coalesce(length(prior),0)=0 WHERE origin=?", origin); err != nil {
		return err
	}
	if _, err := tx.Exec("INSERT OR REPLACE INTO history_codex_progress(origin,cutoff,checked) VALUES(?,?,0)", origin, cutoff); err != nil {
		return err
	}
	_, err := tx.Exec(`INSERT OR REPLACE INTO history_repair(origin,cutoff,checked,expected)
		VALUES(?,?,0,(SELECT count(*) FROM fine_usage WHERE device=?)+
			(SELECT count(*) FROM quota_read WHERE device=?)+
			(SELECT count(*) FROM account_identity WHERE device=?))`, origin, cutoff, origin, origin, origin)
	return err
}

func discardCandidates(tx *sql.Tx, origin string, applied int64) error {
	// Only tentative evidence can be replaced. Keep the signed suffix of
	// mixed pages as an overlap constraint, never as a public page.
	for _, q := range []string{
		"DELETE FROM history_pages WHERE origin=? AND public=0 AND trusted_from>last_seq",
		"UPDATE history_pages SET public=-1 WHERE origin=? AND public=0",
		"DELETE FROM history_ranges WHERE origin=? AND tail=0",
		"INSERT INTO history_ranges SELECT origin,0,first_seq,last_seq FROM history_ranges WHERE origin=? AND tail=1",
	} {
		if _, err := tx.Exec(q, origin); err != nil {
			return err
		}
	}
	return startRepair(tx, origin, applied)
}

func auditPage(tx *sql.Tx, origin string, cutoff int64) error {
	var checked, expected int64
	if err := tx.QueryRow("SELECT checked,expected FROM history_repair WHERE origin=?", origin).Scan(&checked, &expected); err != nil {
		return err
	}
	trackCodex, err := hasCodexProgress(tx, origin, cutoff, checked)
	if err != nil {
		return err
	}
	var raw []byte
	err = tx.QueryRow(`SELECT envelope FROM history_pages WHERE origin=? AND public>=0
		AND last_seq BETWEEN ? AND ? AND first_seq<=? ORDER BY last_seq DESC LIMIT 1`, origin, checked+1, pageEnd(checked), checked+1).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	var env Envelope
	if err = json.Unmarshal(raw, &env); err != nil {
		return err
	}
	batch, err := verifyHistory(env)
	if err != nil {
		return err
	}
	if batch.Origin != origin || len(batch.Ops) == 0 || batch.Ops[0].Seq > checked+1 {
		return errors.New("invalid stored repair page")
	}
	for _, op := range batch.Ops {
		if op.Seq <= checked {
			continue
		}
		if op.Seq > cutoff {
			break
		}
		if op.Seq != checked+1 {
			return errors.New("invalid stored history order")
		}
		m, err := op.mutation(origin)
		if err != nil {
			return err
		}
		if err = m.compare(tx, origin, cutoff, op, true); err != nil {
			return err
		}
		if trackCodex {
			if err = recordCodexAuditOp(tx, origin, op, m); err != nil {
				return err
			}
		}
		checked = op.Seq
	}
	if trackCodex {
		if _, err = tx.Exec("UPDATE history_codex_progress SET checked=? WHERE origin=? AND cutoff=?", checked, origin, cutoff); err != nil {
			return err
		}
	}
	if checked < cutoff {
		_, err = tx.Exec("UPDATE history_repair SET checked=? WHERE origin=?", checked, origin)
		return err
	}
	var matches bool
	err = tx.QueryRow(`SELECT min(state)>=0 AND sum(state)=? AND
		NOT EXISTS(SELECT 1 FROM history_before WHERE origin=? AND cutoff<? AND matched=0)
		FROM history_projection WHERE origin=?`, expected, origin, cutoff, origin).Scan(&matches)
	if err != nil {
		return err
	}
	if !matches {
		if !trackCodex {
			// An older binary audited earlier pages without recording Codex
			// migration evidence. Restart the per-page audit over retained pages.
			var hasCodex bool
			if hasCodex, err = hasCodexLedgerRows(tx, origin); err != nil {
				return err
			}
			if hasCodex {
				return startRepair(tx, origin, cutoff)
			}
			return errCandidateConflict
		}
		var healed bool
		healed, err = reconcileLegacyCodexMigration(tx, origin, cutoff, expected)
		if err != nil {
			return err
		}
		if !healed {
			return errCandidateConflict
		}
	} else if trackCodex {
		if err = recordConfirmedCodexMigrations(tx, origin, cutoff); err != nil {
			return err
		}
	}
	// Promote only pages included in the verified contiguous projection.
	for _, q := range []string{
		"DELETE FROM history_pages WHERE origin=? AND public<0",
		"UPDATE history_pages SET public=1,trusted_from=first_seq WHERE origin=? AND public=0",
		"DELETE FROM history_ranges WHERE origin=? AND tail=1",
		"INSERT INTO history_ranges SELECT origin,1,first_seq,last_seq FROM history_ranges WHERE origin=? AND tail=0",
		"DELETE FROM history_projection WHERE origin=?",
		"DELETE FROM history_before WHERE origin=?",
		"DELETE FROM history_repair WHERE origin=?",
		"DELETE FROM history_codex_ident WHERE origin=?",
		"DELETE FROM history_codex_quota WHERE origin=?",
		"DELETE FROM history_codex_progress WHERE origin=?",
	} {
		if _, err = tx.Exec(q, origin); err != nil {
			return err
		}
	}
	return nil
}
