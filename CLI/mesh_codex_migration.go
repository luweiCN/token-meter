package main

import (
	"bytes"
	"cmp"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"slices"
)

type codexIdentObs struct {
	observed int64
	seq      int64
	hash     string
	email    string
	ref      [32]byte
}

type codexIdentMigration struct {
	oldHash  string
	newHash  string
	email    string
	observed int64
	oldSeq   int64
	newSeq   int64
	oldRef   [32]byte
	newRef   [32]byte
}

type codexIdentPlan struct {
	migrations    map[string]string
	minMigSeq     map[string]int64
	points        []codexIdentMigration
	identByOldRef map[[32]byte]int
	identByNewRef map[[32]byte]int
}

type codexQuotaRecord struct {
	ref           [32]byte
	oldHash       string
	oldSeq        int64
	oldDigest     []byte
	newHash       string
	firstNewSeq   int64
	newSeq        int64
	payloadDigest []byte
	windowID      string
	observed      int64
	finalDigest   []byte
	ambiguous     bool
}

func quotaPayloadDigest(row historyQuota) ([]byte, error) {
	row.AccountHash = ""
	return rowDigest(row)
}

// Strict monotonic state machine for a single Codex quota primary key:
// only oldHash+ followed by newHash+ with an invariant non-hash payload
// remains unambiguous. Any empty hash, third account, revert, or substantive
// edit (even if later reverted) taints the key permanently.
func (r *codexQuotaRecord) observe(seq int64, row historyQuota, payload, full []byte) {
	if r.oldSeq == 0 {
		r.oldSeq = seq
		r.oldHash = row.AccountHash
		r.oldDigest = full
		r.payloadDigest = payload
		r.windowID = row.WindowID
		r.observed = row.Observed
		r.finalDigest = full
		r.ambiguous = row.AccountHash == ""
		return
	}
	r.finalDigest = full
	if r.ambiguous {
		return
	}
	if !bytes.Equal(payload, r.payloadDigest) {
		r.ambiguous = true
		return
	}
	if r.newHash == "" {
		switch row.AccountHash {
		case r.oldHash:
			r.oldSeq = seq
		case "":
			r.ambiguous = true
		default:
			r.newHash = row.AccountHash
			r.firstNewSeq = seq
			r.newSeq = seq
		}
		return
	}
	if row.AccountHash == r.newHash {
		r.newSeq = seq
		return
	}
	r.ambiguous = true
}

func (r *codexQuotaRecord) validFor(migrations map[string]string, minMigSeq map[string]int64) bool {
	if r == nil || r.ambiguous || r.oldHash == "" || r.newHash == "" {
		return false
	}
	return migrations[r.oldHash] == r.newHash && r.oldSeq < r.firstNewSeq && minMigSeq[r.oldHash] < r.firstNewSeq
}

func hasCodexLedgerRows(tx *sql.Tx, origin string) (bool, error) {
	var has bool
	err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM quota_read WHERE provider='codex' AND device=?)
		OR EXISTS(SELECT 1 FROM account_identity WHERE provider='codex' AND device IN (?,'') AND account_hash<>'')`,
		origin, origin).Scan(&has)
	return has, err
}

func hasCodexProgress(tx *sql.Tx, origin string, cutoff, checked int64) (bool, error) {
	var ok bool
	err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM history_codex_progress WHERE origin=? AND cutoff=? AND checked=?)`,
		origin, cutoff, checked).Scan(&ok)
	if err != nil || ok || checked != 0 {
		return ok, err
	}
	// If an older binary initialized history_repair at checked=0, start
	// tracking immediately on the first audited page.
	for _, q := range []string{
		"DELETE FROM history_codex_ident WHERE origin=?",
		"DELETE FROM history_codex_quota WHERE origin=?",
	} {
		if _, err = tx.Exec(q, origin); err != nil {
			return false, err
		}
	}
	_, err = tx.Exec("INSERT OR REPLACE INTO history_codex_progress(origin,cutoff,checked) VALUES(?,?,0)", origin, cutoff)
	return err == nil, err
}

func codexSuffixProgress(tx *sql.Tx, origin string, cutoff, first int64) (int64, bool, bool, error) {
	var repairChecked int64
	err := tx.QueryRow("SELECT checked FROM history_repair WHERE origin=? AND cutoff=?", origin, cutoff).Scan(&repairChecked)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, false, false, nil
	}
	if err != nil {
		return 0, false, false, err
	}
	if repairChecked < first-1 || repairChecked >= cutoff {
		return 0, false, false, nil
	}
	var codexChecked int64
	err = tx.QueryRow("SELECT checked FROM history_codex_progress WHERE origin=? AND cutoff=?", origin, cutoff).Scan(&codexChecked)
	if errors.Is(err, sql.ErrNoRows) {
		if repairChecked == 0 && first == 1 {
			return 0, true, false, nil
		}
		if repairChecked > 0 {
			hasCodex, checkErr := hasCodexLedgerRows(tx, origin)
			return 0, false, hasCodex, checkErr
		}
		return 0, false, false, nil
	}
	if err != nil {
		return 0, false, false, err
	}
	if codexChecked != repairChecked {
		return 0, false, false, nil
	}
	return repairChecked, true, false, nil
}

func verifyStoredPrefixOverlap(tx *sql.Tx, origin string, batch historyBatch, checked int64) (bool, error) {
	first := batch.Ops[0].Seq
	for next := first; next <= checked; {
		var raw []byte
		err := tx.QueryRow(`SELECT envelope FROM history_pages WHERE origin=? AND public>=0
			AND last_seq BETWEEN ? AND ? AND first_seq<=? ORDER BY last_seq DESC LIMIT 1`,
			origin, next, pageEnd(next-1), next).Scan(&raw)
		if errors.Is(err, sql.ErrNoRows) {
			return false, nil
		}
		if err != nil {
			return false, err
		}
		var env Envelope
		if err = json.Unmarshal(raw, &env); err != nil {
			return false, err
		}
		stored, err := verifyHistory(env)
		if err != nil {
			return false, err
		}
		if stored.Origin != origin || len(stored.Ops) == 0 || stored.Ops[0].Seq > next || stored.Ops[len(stored.Ops)-1].Seq < next {
			return false, errors.New("invalid stored repair page")
		}
		limit := min(checked, stored.Ops[len(stored.Ops)-1].Seq)
		for seq := next; seq <= limit; seq++ {
			x := stored.Ops[seq-stored.Ops[0].Seq]
			y := batch.Ops[seq-first]
			if x.Seq != seq || !sameOperation(x, y) {
				return false, nil
			}
		}
		next = limit + 1
	}
	return true, nil
}

func recordCodexAuditOp(tx *sql.Tx, origin string, op historyOp, m *historyMutation) error {
	switch op.Kind {
	case "identity":
		row := m.row.(historyIdentity)
		if row.Provider != "codex" || row.Hash == "" {
			return nil
		}
		_, err := tx.Exec(`INSERT OR REPLACE INTO history_codex_ident(origin,observed,seq,account_hash,email,ref)
			VALUES(?,?,?,?,?,?)`, origin, row.Observed, op.Seq, row.Hash, row.Email, m.ref[:])
		return err
	case "quota":
		row := m.row.(historyQuota)
		if row.Provider != "codex" {
			return nil
		}
		payload, err := quotaPayloadDigest(row)
		if err != nil {
			return err
		}
		full, err := rowDigest(row)
		if err != nil {
			return err
		}
		var rec codexQuotaRecord
		var ambig int
		err = tx.QueryRow(`SELECT old_hash,old_seq,old_digest,new_hash,first_new_seq,new_seq,
			payload_digest,window_id,observed,final_digest,ambiguous
			FROM history_codex_quota WHERE origin=? AND ref=?`, origin, m.ref[:]).
			Scan(&rec.oldHash, &rec.oldSeq, &rec.oldDigest, &rec.newHash, &rec.firstNewSeq, &rec.newSeq,
				&rec.payloadDigest, &rec.windowID, &rec.observed, &rec.finalDigest, &ambig)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		rec.ambiguous = ambig != 0
		rec.observe(op.Seq, row, payload, full)
		_, err = tx.Exec(`INSERT INTO history_codex_quota(
			origin,ref,old_hash,old_seq,old_digest,new_hash,first_new_seq,new_seq,
			payload_digest,window_id,observed,final_digest,ambiguous)
			VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
			ON CONFLICT(origin,ref) DO UPDATE SET
			old_hash=excluded.old_hash,old_seq=excluded.old_seq,old_digest=excluded.old_digest,
			new_hash=excluded.new_hash,first_new_seq=excluded.first_new_seq,new_seq=excluded.new_seq,
			payload_digest=excluded.payload_digest,window_id=excluded.window_id,observed=excluded.observed,
			final_digest=excluded.final_digest,ambiguous=excluded.ambiguous`,
			origin, m.ref[:], rec.oldHash, rec.oldSeq, rec.oldDigest, rec.newHash, rec.firstNewSeq, rec.newSeq,
			rec.payloadDigest, rec.windowID, rec.observed, rec.finalDigest, boolArg(rec.ambiguous))
		return err
	default:
		return nil
	}
}

func loadCodexIdentObs(tx *sql.Tx, origin string) ([]codexIdentObs, error) {
	rows, err := tx.Query(`SELECT observed,seq,account_hash,email,ref
		FROM history_codex_ident WHERE origin=? ORDER BY observed,seq`, origin)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var list []codexIdentObs
	for rows.Next() {
		var obs codexIdentObs
		var raw []byte
		if err = rows.Scan(&obs.observed, &obs.seq, &obs.hash, &obs.email, &raw); err != nil {
			return nil, err
		}
		if len(raw) != sha256.Size {
			return nil, errors.New("invalid stored codex identity ref")
		}
		copy(obs.ref[:], raw)
		list = append(list, obs)
	}
	return list, rows.Err()
}

func loadCodexQuotaRecords(tx *sql.Tx, origin string, migratedOnly bool) (map[[32]byte]*codexQuotaRecord, error) {
	q := `SELECT ref,old_hash,old_seq,old_digest,new_hash,first_new_seq,new_seq,
		payload_digest,window_id,observed,final_digest,ambiguous
		FROM history_codex_quota WHERE origin=?`
	if migratedOnly {
		q += " AND ambiguous=0 AND new_hash<>''"
	}
	rows, err := tx.Query(q, origin)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[[32]byte]*codexQuotaRecord{}
	for rows.Next() {
		var rec codexQuotaRecord
		var raw []byte
		var ambig int
		if err = rows.Scan(&raw, &rec.oldHash, &rec.oldSeq, &rec.oldDigest, &rec.newHash, &rec.firstNewSeq, &rec.newSeq,
			&rec.payloadDigest, &rec.windowID, &rec.observed, &rec.finalDigest, &ambig); err != nil {
			return nil, err
		}
		if len(raw) != sha256.Size {
			return nil, errors.New("invalid stored codex quota ref")
		}
		copy(rec.ref[:], raw)
		rec.ambiguous = ambig != 0
		out[rec.ref] = &rec
	}
	return out, rows.Err()
}

func buildCodexIdentPlan(obsList []codexIdentObs) *codexIdentPlan {
	if len(obsList) < 2 {
		return nil
	}
	slices.SortFunc(obsList, func(a, b codexIdentObs) int {
		return cmp.Or(cmp.Compare(a.observed, b.observed), cmp.Compare(a.seq, b.seq))
	})
	ambiguous := map[string]bool{}
	candidates := map[string]string{}
	targets := map[string]bool{}
	var points []codexIdentMigration

	for i := 0; i < len(obsList); {
		j := i + 1
		for j < len(obsList) && obsList[j].observed == obsList[i].observed {
			j++
		}
		group := obsList[i:j]
		i = j

		var distinct []string
		for _, obs := range group {
			if !slices.Contains(distinct, obs.hash) {
				distinct = append(distinct, obs.hash)
			}
		}
		if len(distinct) < 2 {
			continue
		}
		if len(distinct) > 2 {
			for _, h := range distinct {
				ambiguous[h] = true
			}
			continue
		}
		oldHash, newHash := distinct[0], distinct[1]
		var oldSeq, newSeq int64
		var oldEmail, newEmail string
		var oldRef, newRef [32]byte
		valid := true
		for _, obs := range group {
			if obs.hash == oldHash {
				if newSeq != 0 || (oldSeq != 0 && oldEmail != obs.email) {
					valid = false
					break
				}
				oldSeq, oldEmail, oldRef = obs.seq, obs.email, obs.ref
			} else if newSeq == 0 {
				newSeq, newEmail, newRef = obs.seq, obs.email, obs.ref
			} else if newEmail != obs.email {
				valid = false
				break
			}
		}
		if !valid || oldSeq == 0 || newSeq == 0 || oldSeq >= newSeq || oldEmail != newEmail {
			ambiguous[oldHash] = true
			ambiguous[newHash] = true
			continue
		}
		targets[newHash] = true
		if prev, exists := candidates[oldHash]; exists && prev != newHash {
			ambiguous[oldHash] = true
			ambiguous[prev] = true
			ambiguous[newHash] = true
			continue
		}
		candidates[oldHash] = newHash
		points = append(points, codexIdentMigration{
			oldHash: oldHash, newHash: newHash, email: newEmail, observed: group[0].observed,
			oldSeq: oldSeq, newSeq: newSeq, oldRef: oldRef, newRef: newRef,
		})
	}
	// Reject chains or cycles: a hash cannot be both a legacy source and a canonical target.
	for oldHash, newHash := range candidates {
		if targets[oldHash] {
			ambiguous[oldHash] = true
			ambiguous[newHash] = true
		}
	}

	plan := &codexIdentPlan{
		migrations:    map[string]string{},
		minMigSeq:     map[string]int64{},
		identByOldRef: map[[32]byte]int{},
		identByNewRef: map[[32]byte]int{},
	}
	for _, pt := range points {
		if ambiguous[pt.oldHash] || ambiguous[pt.newHash] {
			continue
		}
		plan.migrations[pt.oldHash] = pt.newHash
		if prev := plan.minMigSeq[pt.oldHash]; prev == 0 || pt.newSeq < prev {
			plan.minMigSeq[pt.oldHash] = pt.newSeq
		}
		idx := len(plan.points)
		plan.points = append(plan.points, pt)
		plan.identByOldRef[pt.oldRef] = idx
		plan.identByNewRef[pt.newRef] = idx
	}
	if len(plan.migrations) == 0 {
		return nil
	}
	return plan
}

func priorAtCutoff(tx *sql.Tx, origin string, cutoff int64, m *historyMutation) ([]byte, bool, error) {
	var prior []byte
	err := tx.QueryRow("SELECT prior FROM history_before WHERE origin=? AND ref=? AND cutoff=?", origin, m.ref[:], cutoff).Scan(&prior)
	if err == nil {
		return prior, true, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return nil, false, err
	}
	prior, err = m.ledgerDigest(tx)
	return prior, false, err
}

func identityPriorMatches(prior []byte, row historyIdentity) (bool, error) {
	if len(prior) == sha256.Size+1 && prior[sha256.Size] == 0 {
		prior = prior[:sha256.Size]
	}
	expected, err := rowDigest(row)
	if err != nil {
		return false, err
	}
	return bytes.Equal(prior, expected), nil
}

func codexIdentityMutation(origin, hash, email string, observed int64) *historyMutation {
	row := historyIdentity{Provider: "codex", Device: origin, Hash: hash, Email: email, Observed: observed}
	return historyChange(row, nil, "identity", row.Provider, row.Hash, row.Observed)
}

func codexQuotaLookupMutation(origin, windowID string, observed int64) *historyMutation {
	row := historyQuota{Provider: "codex", Device: origin, WindowID: windowID, Observed: observed}
	return historyChange(row, nil, "quota", row.Provider, row.WindowID, row.Observed)
}

// Same-second identity records alone never prove a migration. Require at least
// one signed pure-account-hash Codex quota transition for oldHash -> newHash
// whose local cutoff state matches the signed old or migrated quota value.
func hasCodexQuotaEvidence(tx *sql.Tx, origin string, cutoff int64, quotas map[[32]byte]*codexQuotaRecord, plan *codexIdentPlan, oldHash string) (bool, error) {
	w, err := findCodexQuotaWitness(tx, origin, cutoff, quotas, plan, oldHash)
	return w != nil, err
}

// Validate mismatches on the pre-cutoff suffix of a straddling page using only
// the incrementally audited prefix state plus this single verified page.
func canHealLegacyCodexSuffix(tx *sql.Tx, origin string, cutoff int64, batch historyBatch, changes []*historyMutation, mismatched []int) (bool, bool, error) {
	for _, idx := range mismatched {
		op := batch.Ops[idx]
		switch op.Kind {
		case "quota":
			if changes[idx].row.(historyQuota).Provider != "codex" {
				return false, false, nil
			}
		case "identity":
			if changes[idx].row.(historyIdentity).Provider != "codex" {
				return false, false, nil
			}
		default:
			return false, false, nil
		}
	}
	first := batch.Ops[0].Seq
	checked, ready, restart, err := codexSuffixProgress(tx, origin, cutoff, first)
	if err != nil || !ready {
		return false, restart, err
	}
	if first <= checked {
		ok, err := verifyStoredPrefixOverlap(tx, origin, batch, checked)
		if err != nil || !ok {
			return false, false, err
		}
	}

	var identObs []codexIdentObs
	var quotas map[[32]byte]*codexQuotaRecord
	if checked > 0 {
		if identObs, err = loadCodexIdentObs(tx, origin); err != nil {
			return false, false, err
		}
		if quotas, err = loadCodexQuotaRecords(tx, origin, false); err != nil {
			return false, false, err
		}
	} else {
		quotas = map[[32]byte]*codexQuotaRecord{}
	}
	for i := int(checked + 1 - first); i <= int(cutoff-first); i++ {
		op, m := batch.Ops[i], changes[i]
		switch op.Kind {
		case "identity":
			row := m.row.(historyIdentity)
			if row.Provider == "codex" && row.Hash != "" {
				identObs = append(identObs, codexIdentObs{
					observed: row.Observed, seq: op.Seq, hash: row.Hash, email: row.Email, ref: m.ref,
				})
			}
		case "quota":
			row := m.row.(historyQuota)
			if row.Provider != "codex" {
				continue
			}
			payload, err := quotaPayloadDigest(row)
			if err != nil {
				return false, false, err
			}
			full, err := rowDigest(row)
			if err != nil {
				return false, false, err
			}
			rec := quotas[m.ref]
			if rec == nil {
				rec = &codexQuotaRecord{ref: m.ref}
				quotas[m.ref] = rec
			}
			rec.observe(op.Seq, row, payload, full)
		}
	}

	plan := buildCodexIdentPlan(identObs)
	if plan == nil {
		return false, false, nil
	}
	quotaEvidence := map[string]bool{}
	checkQuotaEvidence := func(oldHash string) (bool, error) {
		if ok, cached := quotaEvidence[oldHash]; cached {
			return ok, nil
		}
		ok, err := hasCodexQuotaEvidence(tx, origin, cutoff, quotas, plan, oldHash)
		if err == nil {
			quotaEvidence[oldHash] = ok
		}
		return ok, err
	}

	for _, idx := range mismatched {
		op, m := batch.Ops[idx], changes[idx]
		switch op.Kind {
		case "quota":
			rec := quotas[m.ref]
			if !rec.validFor(plan.migrations, plan.minMigSeq) {
				return false, false, nil
			}
			prior, _, err := priorAtCutoff(tx, origin, cutoff, m)
			if err != nil {
				return false, false, err
			}
			if !bytes.Equal(prior, rec.oldDigest) {
				return false, false, nil
			}
			quotaEvidence[rec.oldHash] = true
		case "identity":
			var pt codexIdentMigration
			var missingNew bool
			if ptIdx, ok := plan.identByNewRef[m.ref]; ok {
				pt, missingNew = plan.points[ptIdx], true
			} else if ptIdx, ok := plan.identByOldRef[m.ref]; ok {
				pt = plan.points[ptIdx]
			} else {
				return false, false, nil
			}
			if ok, err := checkQuotaEvidence(pt.oldHash); err != nil || !ok {
				return false, false, err
			}
			oldMut := codexIdentityMutation(origin, pt.oldHash, pt.email, pt.observed)
			newMut := codexIdentityMutation(origin, pt.newHash, pt.email, pt.observed)
			oldPrior, _, err := priorAtCutoff(tx, origin, cutoff, oldMut)
			if err != nil {
				return false, false, err
			}
			newPrior, _, err := priorAtCutoff(tx, origin, cutoff, newMut)
			if err != nil {
				return false, false, err
			}
			if missingNew {
				if len(newPrior) != 0 {
					return false, false, nil
				}
				if len(oldPrior) != 0 {
					matched, err := identityPriorMatches(oldPrior, oldMut.row.(historyIdentity))
					if err != nil || !matched {
						return false, false, err
					}
				}
			} else {
				if len(oldPrior) != 0 {
					return false, false, nil
				}
				if len(newPrior) != 0 {
					matched, err := identityPriorMatches(newPrior, newMut.row.(historyIdentity))
					if err != nil || !matched {
						return false, false, err
					}
				}
			}
		default:
			return false, false, nil
		}
	}
	return true, false, nil
}

// Attempt to idempotently heal a receiver ledger whose derived Codex rows
// stayed on a legacy sub-based account hash after the origin migrated to
// chatgpt_user_id. Uses only incrementally verified per-page audit records and
// rolls back inside a savepoint if any mismatch remains unexplained.
func reconcileLegacyCodexMigration(tx *sql.Tx, origin string, cutoff, expected int64) (bool, error) {
	hasCodex, err := hasCodexLedgerRows(tx, origin)
	if err != nil || !hasCodex {
		return false, err
	}

	var mismatchedRefs [][32]byte
	rows, err := tx.Query("SELECT ref FROM history_projection WHERE origin=? AND state<0", origin)
	if err != nil {
		return false, err
	}
	for rows.Next() {
		var raw []byte
		if err = rows.Scan(&raw); err != nil {
			rows.Close()
			return false, err
		}
		if len(raw) != sha256.Size {
			rows.Close()
			return false, nil
		}
		var ref [32]byte
		copy(ref[:], raw)
		mismatchedRefs = append(mismatchedRefs, ref)
	}
	if err = rows.Err(); err != nil {
		rows.Close()
		return false, err
	}
	rows.Close()

	type unmatchedBeforeRow struct {
		ref    [32]byte
		cutoff int64
		prior  []byte
	}
	var unmatchedBefore []unmatchedBeforeRow
	brows, err := tx.Query("SELECT ref,cutoff,prior FROM history_before WHERE origin=? AND cutoff<? AND matched=0", origin, cutoff)
	if err != nil {
		return false, err
	}
	for brows.Next() {
		var raw, prior []byte
		var c int64
		if err = brows.Scan(&raw, &c, &prior); err != nil {
			brows.Close()
			return false, err
		}
		if len(raw) != sha256.Size {
			brows.Close()
			return false, nil
		}
		var ref [32]byte
		copy(ref[:], raw)
		unmatchedBefore = append(unmatchedBefore, unmatchedBeforeRow{ref: ref, cutoff: c, prior: prior})
	}
	if err = brows.Err(); err != nil {
		brows.Close()
		return false, err
	}
	brows.Close()

	if len(mismatchedRefs) == 0 && len(unmatchedBefore) == 0 {
		return false, nil
	}

	identObs, err := loadCodexIdentObs(tx, origin)
	if err != nil {
		return false, err
	}
	plan := buildCodexIdentPlan(identObs)
	if plan == nil {
		return false, nil
	}
	quotas, err := loadCodexQuotaRecords(tx, origin, true)
	if err != nil {
		return false, err
	}
	for _, ref := range mismatchedRefs {
		_, isQuota := quotas[ref]
		_, isOldIdent := plan.identByOldRef[ref]
		_, isNewIdent := plan.identByNewRef[ref]
		if !isQuota && !isOldIdent && !isNewIdent {
			return false, nil
		}
	}

	if _, err = tx.Exec("SAVEPOINT codex_migration_heal"); err != nil {
		return false, err
	}
	rollbackHeal := func(retErr error) (bool, error) {
		if _, rbErr := tx.Exec("ROLLBACK TO codex_migration_heal"); rbErr != nil {
			return false, errors.Join(retErr, rbErr)
		}
		if _, relErr := tx.Exec("RELEASE codex_migration_heal"); relErr != nil {
			return false, errors.Join(retErr, relErr)
		}
		return false, retErr
	}

	quotaProof := map[string]bool{}
	healedQuotas := 0
	for _, ref := range mismatchedRefs {
		rec, ok := quotas[ref]
		if !ok {
			continue
		}
		if !rec.validFor(plan.migrations, plan.minMigSeq) {
			return rollbackHeal(nil)
		}
		prior, captured, err := priorAtCutoff(tx, origin, cutoff, codexQuotaLookupMutation(origin, rec.windowID, rec.observed))
		if err != nil {
			return rollbackHeal(err)
		}
		if !bytes.Equal(prior, rec.oldDigest) {
			return rollbackHeal(nil)
		}
		if !captured {
			res, err := tx.Exec(`UPDATE quota_read SET account_hash=?
				WHERE provider='codex' AND device=? AND window_id=? AND observed=? AND account_hash=?`,
				rec.newHash, origin, rec.windowID, rec.observed, rec.oldHash)
			if err != nil {
				return rollbackHeal(err)
			}
			n, err := res.RowsAffected()
			if err != nil {
				return rollbackHeal(err)
			}
			if n != 1 {
				return rollbackHeal(nil)
			}
			healedQuotas++
		}
		if _, err = tx.Exec("UPDATE history_projection SET state=1 WHERE origin=? AND ref=?", origin, ref[:]); err != nil {
			return rollbackHeal(err)
		}
		quotaProof[rec.oldHash] = true
	}

	ensureQuotaProof := func(oldHash string) (bool, error) {
		if ok, cached := quotaProof[oldHash]; cached {
			return ok, nil
		}
		ok, err := hasCodexQuotaEvidence(tx, origin, cutoff, quotas, plan, oldHash)
		if err == nil {
			quotaProof[oldHash] = ok
		}
		return ok, err
	}

	identProven := map[string]bool{}
	var expectedDelta int64
	healedIdents := 0
	for _, pt := range plan.points {
		var oldState, newState int
		if err = tx.QueryRow("SELECT state FROM history_projection WHERE origin=? AND ref=?", origin, pt.oldRef[:]).Scan(&oldState); err != nil {
			return rollbackHeal(err)
		}
		if err = tx.QueryRow("SELECT state FROM history_projection WHERE origin=? AND ref=?", origin, pt.newRef[:]).Scan(&newState); err != nil {
			return rollbackHeal(err)
		}
		hasProof, err := ensureQuotaProof(pt.oldHash)
		if err != nil {
			return rollbackHeal(err)
		}
		if oldState >= 0 && newState >= 0 {
			if hasProof {
				identProven[pt.oldHash] = true
			}
			continue
		}
		if !hasProof {
			return rollbackHeal(nil)
		}
		oldMut := codexIdentityMutation(origin, pt.oldHash, pt.email, pt.observed)
		newMut := codexIdentityMutation(origin, pt.newHash, pt.email, pt.observed)
		oldPrior, _, err := priorAtCutoff(tx, origin, cutoff, oldMut)
		if err != nil {
			return rollbackHeal(err)
		}
		newPrior, newCaptured, err := priorAtCutoff(tx, origin, cutoff, newMut)
		if err != nil {
			return rollbackHeal(err)
		}
		if oldState < 0 {
			if len(oldPrior) != 0 {
				return rollbackHeal(nil)
			}
			if _, err = tx.Exec("UPDATE history_projection SET state=0 WHERE origin=? AND ref=?", origin, pt.oldRef[:]); err != nil {
				return rollbackHeal(err)
			}
		}
		if newState < 0 {
			if len(newPrior) != 0 {
				return rollbackHeal(nil)
			}
			if !newCaptured {
				res, err := tx.Exec(`INSERT INTO account_identity(provider, device, account_hash, email, observed) VALUES('codex',?,?,?,?)`,
					origin, pt.newHash, pt.email, pt.observed)
				if err != nil {
					return rollbackHeal(err)
				}
				n, err := res.RowsAffected()
				if err != nil {
					return rollbackHeal(err)
				}
				if n != 1 {
					return rollbackHeal(nil)
				}
				expectedDelta++
				healedIdents++
				if _, err = tx.Exec("UPDATE history_projection SET state=1 WHERE origin=? AND ref=?", origin, pt.newRef[:]); err != nil {
					return rollbackHeal(err)
				}
			} else {
				if _, err = tx.Exec("UPDATE history_projection SET state=0 WHERE origin=? AND ref=?", origin, pt.newRef[:]); err != nil {
					return rollbackHeal(err)
				}
			}
		}
		identProven[pt.oldHash] = true
	}

	for _, ub := range unmatchedBefore {
		if rec, ok := quotas[ub.ref]; ok && rec.validFor(plan.migrations, plan.minMigSeq) &&
			rec.firstNewSeq <= ub.cutoff && bytes.Equal(ub.prior, rec.oldDigest) {
			if _, err = tx.Exec("UPDATE history_before SET matched=1 WHERE origin=? AND ref=? AND cutoff=?",
				origin, ub.ref[:], ub.cutoff); err != nil {
				return rollbackHeal(err)
			}
			continue
		}
		if idx, ok := plan.identByNewRef[ub.ref]; ok {
			pt := plan.points[idx]
			if identProven[pt.oldHash] && pt.newSeq <= ub.cutoff && len(ub.prior) == 0 {
				if _, err = tx.Exec("UPDATE history_before SET matched=1 WHERE origin=? AND ref=? AND cutoff=?",
					origin, ub.ref[:], ub.cutoff); err != nil {
					return rollbackHeal(err)
				}
				continue
			}
		}
		if idx, ok := plan.identByOldRef[ub.ref]; ok {
			pt := plan.points[idx]
			if identProven[pt.oldHash] && pt.oldSeq <= ub.cutoff && pt.newSeq <= ub.cutoff && len(ub.prior) == 0 {
				if _, err = tx.Exec("UPDATE history_before SET matched=1 WHERE origin=? AND ref=? AND cutoff=?",
					origin, ub.ref[:], ub.cutoff); err != nil {
					return rollbackHeal(err)
				}
				continue
			}
		}
		return rollbackHeal(nil)
	}

	var matches bool
	if err = tx.QueryRow(`SELECT min(state)>=0 AND sum(state)=? AND
		NOT EXISTS(SELECT 1 FROM history_before WHERE origin=? AND cutoff<? AND matched=0)
		FROM history_projection WHERE origin=?`, expected+expectedDelta, origin, cutoff, origin).Scan(&matches); err != nil {
		return rollbackHeal(err)
	}
	if !matches {
		return rollbackHeal(nil)
	}
	for _, pt := range plan.points {
		if !identProven[pt.oldHash] {
			continue
		}
		if err = saveConfirmedCodexMigration(tx, origin, pt); err != nil {
			return rollbackHeal(err)
		}
	}
	if err = markCodexMigrationScanned(tx, origin, cutoff); err != nil {
		return rollbackHeal(err)
	}
	if _, err = tx.Exec("RELEASE codex_migration_heal"); err != nil {
		return false, err
	}
	if healedQuotas > 0 || healedIdents > 0 {
		log.Printf("history %.12s: reconciled %d legacy Codex quota and %d identity records", origin, healedQuotas, healedIdents)
	}
	return true, nil
}

type codexMigrationKey struct {
	device   string
	observed int64
	oldHash  string
}

func saveConfirmedCodexMigration(tx *sql.Tx, origin string, pt codexIdentMigration) error {
	_, err := tx.Exec(`INSERT INTO history_codex_migrated(origin,observed,old_hash,new_hash)
		VALUES(?,?,?,?) ON CONFLICT(origin,observed,old_hash) DO UPDATE SET new_hash=excluded.new_hash`,
		origin, pt.observed, pt.oldHash, pt.newHash)
	return err
}

func markCodexMigrationScanned(tx *sql.Tx, origin string, through int64) error {
	_, err := tx.Exec(`INSERT INTO history_codex_scan(origin,checked) VALUES(?,?)
		ON CONFLICT(origin) DO UPDATE SET checked=max(checked,excluded.checked)`, origin, through)
	return err
}

// Persist confirmed Codex identity migrations from incrementally verified
// audit tables even when the ledger already held the migrated values.
func recordConfirmedCodexMigrations(tx *sql.Tx, origin string, cutoff int64) error {
	identObs, err := loadCodexIdentObs(tx, origin)
	if err != nil {
		return err
	}
	plan := buildCodexIdentPlan(identObs)
	if plan == nil {
		return markCodexMigrationScanned(tx, origin, cutoff)
	}
	quotas, err := loadCodexQuotaRecords(tx, origin, true)
	if err != nil {
		return err
	}
	checkedProof := map[string]bool{}
	for _, pt := range plan.points {
		ok, cached := checkedProof[pt.oldHash]
		if !cached {
			ok, err = hasCodexQuotaEvidence(tx, origin, cutoff, quotas, plan, pt.oldHash)
			if err != nil {
				return err
			}
			checkedProof[pt.oldHash] = ok
		}
		if !ok {
			continue
		}
		if err = saveConfirmedCodexMigration(tx, origin, pt); err != nil {
			return err
		}
	}
	return markCodexMigrationScanned(tx, origin, cutoff)
}

func findCodexQuotaWitness(tx *sql.Tx, origin string, cutoff int64, quotas map[[32]byte]*codexQuotaRecord, plan *codexIdentPlan, oldHash string) (*codexQuotaRecord, error) {
	for _, rec := range quotas {
		if !rec.validFor(plan.migrations, plan.minMigSeq) || rec.oldHash != oldHash {
			continue
		}
		prior, _, err := priorAtCutoff(tx, origin, cutoff, codexQuotaLookupMutation(origin, rec.windowID, rec.observed))
		if err != nil {
			return nil, err
		}
		if len(prior) == 0 {
			continue
		}
		if bytes.Equal(prior, rec.oldDigest) || bytes.Equal(prior, rec.finalDigest) {
			return rec, nil
		}
	}
	return nil, nil
}

// Reconstruct confirmed Codex identity migrations for origins that already
// hold public signed history (from live/first-time sync or pre-upgrade sync)
// and have an unresolved same-second, same-email Codex identity pair.
func (s *Store) resumeCodexMigrationScans(ctx context.Context) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT r.origin
		FROM history_ranges r
		LEFT JOIN history_codex_scan sc ON sc.origin=r.origin
		WHERE r.tail=1 AND r.first_seq=1 AND r.origin<>?
			AND r.last_seq>coalesce(sc.checked,0)
			AND NOT EXISTS(SELECT 1 FROM history_repair hr WHERE hr.origin=r.origin)
			AND EXISTS(
				SELECT 1 FROM account_identity a
				JOIN account_identity b
					ON a.provider='codex' AND b.provider='codex'
					AND a.device=r.origin AND b.device=r.origin
					AND a.observed=b.observed AND a.email=b.email
					AND a.account_hash<>'' AND b.account_hash<>''
					AND a.account_hash<b.account_hash
				WHERE NOT EXISTS(
					SELECT 1 FROM history_codex_migrated m
					WHERE m.origin=r.origin AND m.observed=a.observed
						AND ((m.old_hash=a.account_hash AND m.new_hash=b.account_hash)
							OR (m.old_hash=b.account_hash AND m.new_hash=a.account_hash))
				)
			)
		LIMIT 4`, s.id)
	if err != nil {
		log.Printf("codex migration scan: %v", err)
		return
	}
	var origins []string
	for rows.Next() {
		var origin string
		if err = rows.Scan(&origin); err != nil {
			rows.Close()
			log.Printf("codex migration scan: %v", err)
			return
		}
		origins = append(origins, origin)
	}
	rows.Close()
	if err = rows.Err(); err != nil {
		log.Printf("codex migration scan: %v", err)
		return
	}
	for _, origin := range origins {
		if ctx.Err() != nil {
			return
		}
		if err = s.scanConfirmedCodexMigrations(ctx, origin); err != nil {
			log.Printf("codex migration scan %.12s: %v", origin, err)
		}
	}
}

// Verify contiguous public signed history in a read-only transaction (holding
// no write lock), then commit only the re-verified migration rows in a tiny
// write transaction.
func (s *Store) scanConfirmedCodexMigrations(ctx context.Context, origin string) error {
	rtx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return err
	}
	defer rtx.Rollback()

	var limit int64
	if err = rtx.QueryRowContext(ctx, `SELECT coalesce((SELECT last_seq FROM history_ranges
		WHERE origin=? AND tail=1 AND first_seq=1),0)`, origin).Scan(&limit); err != nil || limit == 0 {
		return err
	}
	var identObs []codexIdentObs
	quotas := map[[32]byte]*codexQuotaRecord{}
	for next := int64(1); next <= limit; {
		if err = ctx.Err(); err != nil {
			return err
		}
		var raw []byte
		err = rtx.QueryRowContext(ctx, `SELECT envelope FROM history_pages WHERE origin=? AND public=1
			AND last_seq BETWEEN ? AND ? AND first_seq<=? ORDER BY last_seq DESC LIMIT 1`,
			origin, next, pageEnd(next-1), next).Scan(&raw)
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
		if batch.Origin != origin || len(batch.Ops) == 0 || batch.Ops[0].Seq > next || batch.Ops[len(batch.Ops)-1].Seq < next {
			return errors.New("invalid stored public history page")
		}
		for _, op := range batch.Ops {
			if op.Seq < next {
				continue
			}
			if op.Seq > limit {
				break
			}
			if op.Seq != next {
				return errors.New("invalid stored history order")
			}
			switch op.Kind {
			case "identity":
				m, err := op.mutation(origin)
				if err != nil {
					return err
				}
				row := m.row.(historyIdentity)
				if row.Provider == "codex" && row.Hash != "" {
					identObs = append(identObs, codexIdentObs{
						observed: row.Observed, seq: op.Seq, hash: row.Hash, email: row.Email, ref: m.ref,
					})
				}
			case "quota":
				m, err := op.mutation(origin)
				if err != nil {
					return err
				}
				row := m.row.(historyQuota)
				if row.Provider != "codex" {
					break
				}
				payload, err := quotaPayloadDigest(row)
				if err != nil {
					return err
				}
				full, err := rowDigest(row)
				if err != nil {
					return err
				}
				rec := quotas[m.ref]
				if rec == nil {
					rec = &codexQuotaRecord{ref: m.ref}
					quotas[m.ref] = rec
				}
				rec.observe(op.Seq, row, payload, full)
			}
			next = op.Seq + 1
		}
	}

	type provenMigration struct {
		point   codexIdentMigration
		witness *codexQuotaRecord
	}
	var proven []provenMigration
	if plan := buildCodexIdentPlan(identObs); plan != nil {
		witnesses := map[string]*codexQuotaRecord{}
		for _, pt := range plan.points {
			w, cached := witnesses[pt.oldHash]
			if !cached {
				w, err = findCodexQuotaWitness(rtx, origin, limit, quotas, plan, pt.oldHash)
				if err != nil {
					return err
				}
				witnesses[pt.oldHash] = w
			}
			if w != nil {
				proven = append(proven, provenMigration{point: pt, witness: w})
			}
		}
	}
	rtx.Rollback()

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var repairing bool
	if err = tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM history_repair WHERE origin=?)", origin).Scan(&repairing); err != nil || repairing {
		return err
	}
	var currentPublic int64
	if err = tx.QueryRowContext(ctx, `SELECT coalesce((SELECT last_seq FROM history_ranges
		WHERE origin=? AND tail=1 AND first_seq=1),0)`, origin).Scan(&currentPublic); err != nil || currentPublic < limit {
		return err
	}
	for _, item := range proven {
		prior, err := codexQuotaLookupMutation(origin, item.witness.windowID, item.witness.observed).ledgerDigest(tx)
		if err != nil {
			return err
		}
		if !bytes.Equal(prior, item.witness.oldDigest) && !bytes.Equal(prior, item.witness.finalDigest) {
			continue
		}
		if err = saveConfirmedCodexMigration(tx, origin, item.point); err != nil {
			return err
		}
	}
	if err = markCodexMigrationScanned(tx, origin, limit); err != nil {
		return err
	}
	return tx.Commit()
}

func loadConfirmedCodexMigrations(ctx context.Context, tx *sql.Tx) (map[codexMigrationKey]string, error) {
	rows, err := tx.QueryContext(ctx, "SELECT origin,observed,old_hash,new_hash FROM history_codex_migrated")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out map[codexMigrationKey]string
	for rows.Next() {
		var key codexMigrationKey
		var newHash string
		if err = rows.Scan(&key.device, &key.observed, &key.oldHash, &newHash); err != nil {
			return nil, err
		}
		if out == nil {
			out = map[codexMigrationKey]string{}
		}
		out[key] = newHash
	}
	return out, rows.Err()
}

// Exclude only the proven superseded legacy identity observation at a slot
// where its exact canonical hash is present and no third hash also occupies
// that second. Real same-second switches and unproven duplicates stay intact.
func filterSupersededCodexTimeline(points []identityPoint, migrated map[codexMigrationKey]string) []identityPoint {
	if len(migrated) == 0 || len(points) == 0 {
		return points
	}
	type slot struct {
		device   string
		observed int64
	}
	bySlot := map[slot]map[string]bool{}
	for _, pt := range points {
		if pt.device == "" || pt.hash == "" {
			continue
		}
		key := slot{pt.device, pt.at}
		if bySlot[key] == nil {
			bySlot[key] = map[string]bool{}
		}
		bySlot[key][pt.hash] = true
	}
	out := make([]identityPoint, 0, len(points))
	for _, pt := range points {
		if pt.device != "" && pt.hash != "" {
			if newHash, ok := migrated[codexMigrationKey{pt.device, pt.at, pt.hash}]; ok {
				hashes := bySlot[slot{pt.device, pt.at}]
				if hashes[newHash] && len(hashes) == 2 {
					continue
				}
			}
		}
		out = append(out, pt)
	}
	return out
}
