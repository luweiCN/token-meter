package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"math"

	"github.com/luweiCN/token-meter/internal/device"
)

// public=1 pages can be forwarded, 0 pages await reconciliation, -1
// pages only constrain a previously committed suffix (trusted_from).
// Ranges index all active receipts (tail=0) and usable pages (tail=1).
const meshSchema = `
CREATE TABLE IF NOT EXISTS history_pages(
  origin TEXT NOT NULL, first_seq INTEGER NOT NULL, last_seq INTEGER NOT NULL,
  envelope BLOB NOT NULL, public INTEGER NOT NULL, trusted_from INTEGER NOT NULL, digest BLOB NOT NULL, first_digest BLOB, PRIMARY KEY(origin,last_seq,first_seq));
CREATE INDEX IF NOT EXISTS history_public_pages ON history_pages(origin,last_seq,first_seq) WHERE public=1;
CREATE INDEX IF NOT EXISTS history_witnesses ON history_pages(origin,last_seq DESC,trusted_from)
  WHERE public<>1 AND trusted_from<=last_seq;
CREATE TABLE IF NOT EXISTS history_ranges(
  origin TEXT NOT NULL, tail INTEGER NOT NULL, first_seq INTEGER NOT NULL, last_seq INTEGER NOT NULL,
  PRIMARY KEY(origin,tail,first_seq)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS history_repair(
  origin TEXT PRIMARY KEY, cutoff INTEGER NOT NULL, checked INTEGER NOT NULL, expected INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS history_projection(
  origin TEXT NOT NULL, ref BLOB NOT NULL, state INTEGER NOT NULL,
  PRIMARY KEY(origin,ref)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS history_before(
  origin TEXT NOT NULL, ref BLOB NOT NULL, cutoff INTEGER NOT NULL, prior BLOB, matched INTEGER NOT NULL,
  PRIMARY KEY(origin,ref,cutoff)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS history_codex_progress(
  origin TEXT PRIMARY KEY, cutoff INTEGER NOT NULL, checked INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS history_codex_ident(
  origin TEXT NOT NULL, observed INTEGER NOT NULL, seq INTEGER NOT NULL,
  account_hash TEXT NOT NULL, email TEXT NOT NULL, ref BLOB NOT NULL,
  PRIMARY KEY(origin,observed,seq)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS history_codex_quota(
  origin TEXT NOT NULL, ref BLOB NOT NULL,
  old_hash TEXT NOT NULL, old_seq INTEGER NOT NULL, old_digest BLOB NOT NULL,
  new_hash TEXT NOT NULL, first_new_seq INTEGER NOT NULL, new_seq INTEGER NOT NULL,
  payload_digest BLOB NOT NULL, window_id TEXT NOT NULL, observed INTEGER NOT NULL,
  final_digest BLOB NOT NULL, ambiguous INTEGER NOT NULL,
  PRIMARY KEY(origin,ref)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS history_codex_migrated(
  origin TEXT NOT NULL, observed INTEGER NOT NULL, old_hash TEXT NOT NULL, new_hash TEXT NOT NULL,
  PRIMARY KEY(origin,observed,old_hash)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS history_codex_scan(
  origin TEXT PRIMARY KEY, checked INTEGER NOT NULL);`

const (
	maxHistoryRanges   = 8
	fixedHistoryRanges = maxHistoryRanges - 3 // Leave room for the two cursors and a rotating range.
)

type meshVersion struct {
	Revision  int64      `json:"revision,omitempty"`
	History   int64      `json:"history,omitempty"`
	Applied   int64      `json:"applied,omitempty"` // Only present while backfilling lost signatures.
	Pending   int64      `json:"pending,omitempty"`
	Ranges    [][2]int64 `json:"ranges,omitempty"`
	More      bool       `json:"more,omitempty"`
	Witnesses [][2]int64 `json:"witnesses,omitempty"` // Comparable, but no public page.
	Pages     [][2]int64 `json:"pages,omitempty"`     // Actual signed envelopes, not merged intervals.
	Need      uint8      `json:"need,omitempty"`      // Bits index the other side's offers for this origin.
	First     []byte     `json:"first,omitempty"`
	Hash      []byte     `json:"hash,omitempty"`
	Sample    []byte     `json:"sample,omitempty"`
	Tip       int64      `json:"tip,omitempty"`
	TipHash   []byte     `json:"tipHash,omitempty"`
	Spot      int64      `json:"spot,omitempty"`
	SpotHash  []byte     `json:"spotHash,omitempty"`
	Review    string     `json:"review,omitempty"` // Only for the authenticated peer on this connection.
}

func (v meshVersion) valid() bool {
	if v.Review != "" {
		if seq := reviewPosition(v.Review); seq == 0 || seq > max(v.History, v.Applied) {
			return false
		}
	}
	if v.Revision < 0 || v.History < 0 || v.History == math.MaxInt64 || len(v.Ranges) > maxHistoryRanges || len(v.Pages) > maxPageOffers ||
		(v.Applied != 0 && (v.Applied <= v.History || v.Applied == math.MaxInt64)) ||
		(v.Pending != 0 && (v.Pending <= v.History || v.Pending > v.Applied)) || len(v.Witnesses) > maxHistoryRanges ||
		(v.History != 0 && (len(v.Hash) != 32 || len(v.First) != 32)) || (v.History > 2 && len(v.Sample) != 32) || v.Tip < 0 || v.Tip > v.Applied ||
		(v.Tip > 0 && len(v.TipHash) != 32) || (v.More && len(v.Ranges) != maxHistoryRanges) {
		return false
	}
	for _, page := range v.Pages {
		if !validPage(page) || page[1] > max(v.History, v.Tip) {
			return false
		}
	}
	last := v.History
	for _, span := range v.Ranges {
		if span[0] <= last+1 || span[1] < span[0] || span[1] > v.Applied {
			return false
		}
		last = span[1]
	}
	for _, span := range v.Witnesses {
		if span[0] <= max(1, v.History) || span[1] < span[0] || span[1] > v.Applied || span[1]-span[0] >= historyPage {
			return false
		}
		for _, r := range v.Ranges {
			if span[0] <= r[1] && r[0] <= span[1] {
				return false
			}
		}
	}
	if len(v.Ranges) == 0 {
		return v.Tip == 0 && v.Spot == 0 && len(v.SpotHash) == 0
	}
	return v.Tip == last && v.Spot > v.History && v.holds(v.Spot) && len(v.SpotHash) == 32
}

func (v meshVersion) available(after int64) int64 {
	if end := v.availablePublic(after); end > after {
		return end
	}
	// Only probe an omitted interval at a concrete receiver cursor. A miss
	// returns no page, never permission to skip a sequence.
	if v.More && after >= v.Ranges[fixedHistoryRanges-1][1] && after < v.Tip {
		for _, span := range v.Witnesses {
			if span[0] <= after+1 && after < span[1] {
				return after
			}
		}
		return after + 1
	}
	return after
}

// The original cursor, receipt of signatures and permission to relay are
// independent while a pre-upgrade projection is being reconciled.
const meshInventoryRows = `
	SELECT id AS origin,revision,0 AS history,0 AS applied FROM replicas
	UNION ALL SELECT ?,0,coalesce(max(seq),0),0 FROM history_log
	UNION ALL SELECT origin,0,last_seq,0 FROM history_ranges WHERE tail=1 AND first_seq=1
	UNION ALL SELECT substr(k,9),0,0,CAST(v AS INTEGER) FROM settings WHERE k GLOB 'history.*' AND length(k)=72`

func (s *Store) meshInventory(ctx context.Context, peerID string, sample int64, cursor pageCursor) (map[string]meshVersion, error) {
	if err := s.resumeRepairs(ctx); err != nil {
		return nil, err
	}
	// Read advertised ranges and their hashes in the same SQLite snapshot.
	// Later page replacement must not produce a stale tip with a missing hash.
	rows, err := s.db.QueryContext(ctx, `
		WITH inventory AS (
			SELECT origin,max(revision) revision,max(history) history,max(applied) applied
			FROM (`+meshInventoryRows+`) GROUP BY origin LIMIT ?
		), versions AS MATERIALIZED (
			SELECT i.*,
				coalesce((SELECT last_seq FROM history_ranges WHERE origin=i.origin AND tail=0 AND first_seq=1),0) pending,
				coalesce((SELECT last_seq FROM history_ranges WHERE origin=i.origin AND tail=1 ORDER BY first_seq DESC LIMIT 1),0) tip,
				(SELECT first_digest FROM history_pages WHERE origin=i.origin AND public=1 AND first_seq=1 AND last_seq<=? LIMIT 1) first_hash,
				(SELECT digest FROM history_pages WHERE origin=i.origin AND public=1 AND last_seq=i.history LIMIT 1) prefix_hash,
				(SELECT digest FROM history_pages WHERE origin=i.origin AND public=1 ORDER BY last_seq DESC LIMIT 1) tip_hash,
				coalesce((SELECT v FROM settings WHERE k=?||i.origin),'') review
			FROM inventory i
		)
		SELECT v.*,coalesce(r.first_seq,0),coalesce(r.last_seq,0)
		FROM versions v LEFT JOIN history_ranges r ON r.origin=v.origin AND r.tail=1 AND r.first_seq>1
			AND r.first_seq IN (
				SELECT first_seq FROM (SELECT first_seq FROM history_ranges WHERE origin=v.origin AND tail=1
					AND first_seq>1 ORDER BY first_seq LIMIT ?)
				UNION ALL SELECT max(first_seq) FROM history_ranges WHERE origin=v.origin AND tail=1
				UNION ALL SELECT max(first_seq) FROM history_ranges WHERE origin=v.origin AND tail=1 AND first_seq<=v.pending
				UNION ALL SELECT max(first_seq) FROM history_ranges WHERE origin=v.origin AND tail=1 AND first_seq<=1+?%v.tip)
		ORDER BY v.origin,r.first_seq`, s.id, maxMeshOrigins+1, historyPage, conflictPrefix(peerID), maxHistoryRanges+1, sample)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := make(map[string]meshVersion)
	for rows.Next() {
		var id string
		var v meshVersion
		var span [2]int64
		if err = rows.Scan(&id, &v.Revision, &v.History, &v.Applied, &v.Pending, &v.Tip, &v.First, &v.Hash, &v.TipHash, &v.Review, &span[0], &span[1]); err != nil {
			return nil, err
		}
		if prev, ok := result[id]; ok {
			v = prev
		} else {
			if v.Applied == v.History {
				v.Applied = 0
			}
			if v.Pending == v.History {
				v.Pending = 0
			}
			if v.Tip == v.History {
				v.Tip = 0
				v.TipHash = nil
			}
		}
		if span[0] > 0 {
			v.Ranges = append(v.Ranges, span)
			v.More = len(v.Ranges) > maxHistoryRanges
		}
		result[id] = v
	}
	if err = rows.Err(); err != nil {
		return nil, err
	}
	if len(result) > maxMeshOrigins {
		return nil, errors.New("too many replication origins")
	}
	for id, v := range result {
		if id == s.id && v.History > 0 {
			if v.First, err = s.anchorHash(ctx, id, 1); err != nil {
				return nil, err
			}
			if v.Hash, err = s.anchorHash(ctx, id, v.History); err != nil {
				return nil, err
			}
		}
		if v.History > 2 {
			if v.Sample, err = s.anchorHash(ctx, id, samplePosition(sample, v.History)); err != nil {
				return nil, err
			}
		}
		if v.Applied > 0 {
			if err = s.sparseEvidence(ctx, id, &v, sample); err != nil {
				return nil, err
			}
		}
		if !device.ValidID(id) || !v.valid() {
			return nil, errors.New("invalid local replication inventory")
		}
		result[id] = v
	}
	return result, s.listHistoryPages(ctx, result, cursor)
}

type meshReader interface {
	QueryRowContext(context.Context, string, ...any) *sql.Row
}

func checkReplicationGrant(ctx context.Context, db meshReader, peerID string) error {
	var allowed int
	err := db.QueryRowContext(ctx, "SELECT 1 FROM peers WHERE id=? AND role='peer'", peerID).Scan(&allowed)
	if errors.Is(err, sql.ErrNoRows) {
		return errors.New("peer no longer authorized to replicate")
	}
	return err
}

func (s *Store) authorizeReplica(ctx context.Context, tx *sql.Tx, peerID, origin string) error {
	if err := checkReplicationGrant(ctx, tx, peerID); err != nil {
		return err
	}
	// Staggered uploads from multiple peers must not grow the next inventory
	// past its wire limit. Existing origins can still advance at capacity.
	var allowed bool
	err := tx.QueryRowContext(ctx, `SELECT CASE WHEN ?=? OR EXISTS(SELECT 1 FROM replicas WHERE id=?)
		OR EXISTS(SELECT 1 FROM settings WHERE k=?) THEN 1
		ELSE (SELECT count(DISTINCT origin) FROM (`+meshInventoryRows+`))<? END`,
		origin, s.id, origin, "history."+origin, s.id, maxMeshOrigins).Scan(&allowed)
	if err == nil && !allowed {
		return errors.New("too many replication origins")
	}
	return err
}

func historyProgress(ctx context.Context, db meshReader, origin string) (covered, applied int64, err error) {
	err = db.QueryRowContext(ctx, `SELECT
		coalesce((SELECT last_seq FROM history_ranges WHERE origin=? AND tail=0 AND first_seq=1),0),
		coalesce((SELECT v FROM settings WHERE k=?),0)`, origin, "history."+origin).Scan(&covered, &applied)
	if err == nil && (covered < 0 || applied < covered || applied == math.MaxInt64) {
		err = errors.New("invalid history progress")
	}
	return
}

// Select the original signed page spanning the next missing operation. The
// requested cursor may fall in the middle of a page received via another path.
func (s *Store) historyEnvelope(ctx context.Context, origin string, q meshHistoryRequest) ([]byte, int64, error) {
	after := q.after
	if q.end > 0 {
		// An exact request can only retrieve an existing public proof.
		var body []byte
		err := s.db.QueryRowContext(ctx, `SELECT envelope FROM history_pages
			WHERE origin=? AND last_seq=? AND first_seq=? AND public=1`, origin, q.end, after+1).Scan(&body)
		return body, q.end, err
	}
	if origin == s.id {
		limit := historyPage
		if q.review != "" {
			limit = 1
		}
		env, last, err := s.localHistoryPage(after, limit)
		if err != nil {
			return nil, 0, err
		}
		if last == after {
			return nil, 0, sql.ErrNoRows
		}
		body, err := json.Marshal(env)
		return body, last, err
	}
	var body []byte
	var last int64
	err := s.db.QueryRowContext(ctx, `SELECT p.envelope,p.last_seq FROM history_pages p
		WHERE p.origin=? AND p.last_seq>? AND p.first_seq<=? AND p.last_seq<=?
			AND p.public=1 AND p.first_seq>?
		ORDER BY p.last_seq DESC,p.first_seq DESC LIMIT 1`, origin, after, after+1, pageEnd(after), q.floor).Scan(&body, &last)
	return body, last, err
}

func pageEnd(after int64) int64 {
	return min(after, math.MaxInt64-historyPage) + historyPage
}

// Index all receipts and, during a repair, separately the usable live pages.
func mergeHistoryRange(tx *sql.Tx, origin string, tail int, first, last int64) error {
	var start, end int64
	err := tx.QueryRow(`SELECT coalesce(min(first_seq),?),coalesce(max(last_seq),?)
		FROM history_ranges WHERE origin=? AND tail=? AND first_seq<=? AND last_seq>=?`,
		first, last, origin, tail, last+1, first-1).Scan(&start, &end)
	if err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM history_ranges WHERE origin=? AND tail=? AND first_seq<=? AND last_seq>=?",
		origin, tail, last+1, first-1); err != nil {
		return err
	}
	_, err = tx.Exec("INSERT INTO history_ranges(origin,tail,first_seq,last_seq) VALUES(?,?,?,?)",
		origin, tail, min(start, first), max(end, last))
	return err
}
