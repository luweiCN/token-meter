package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
)

func samplePosition(sample, height int64) int64 {
	return 2 + sample%(height-2)
}

func (s *Store) anchorHash(ctx context.Context, id string, seq int64) ([]byte, error) {
	if id == s.id {
		batch, err := s.historyBatch(seq-1, 1)
		if err != nil {
			return nil, err
		}
		if len(batch.Ops) != 1 {
			return nil, errors.New("missing local history tip")
		}
		return operationHash(batch.Ops[0]), nil
	}
	// Project one operation from one indexed page. This is a scheduling
	// hint only; disagreement always fetches the original signed envelope.
	var raw string
	err := s.db.QueryRowContext(ctx, `SELECT json_extract(CAST(envelope AS TEXT),
		'$.data.ops[' || (?-first_seq) || ']') FROM history_pages WHERE origin=?
		AND trusted_from<=? AND last_seq BETWEEN ? AND ? LIMIT 1`, seq, id, seq, seq, pageEnd(seq-1)).Scan(&raw)
	if err != nil {
		return nil, err
	}
	var op historyOp
	if err = json.Unmarshal([]byte(raw), &op); err != nil || op.Seq != seq {
		return nil, errors.New("invalid stored anchor")
	}
	return operationHash(op), nil
}

// The inventory hashes only direct scheduling. Continuity is checked from
// origin-signed operations, even when a relay has different page boundaries.
type meshHistoryRequest struct {
	after, anchor, floor, end int64
	review                    string
}

func (q meshHistoryRequest) query() string {
	result := "?after=" + strconv.FormatInt(q.after, 10)
	if q.anchor > 0 {
		result += "&anchor=" + strconv.FormatInt(q.anchor, 10)
	}
	if q.floor > 0 {
		result += "&floor=" + strconv.FormatInt(q.floor, 10)
	}
	if q.end > 0 {
		result += "&end=" + strconv.FormatInt(q.end, 10)
	}
	if q.review != "" {
		result += "&review=" + q.review
	}
	return result
}

func historyRequest(r *http.Request) (meshHistoryRequest, error) {
	var q meshHistoryRequest
	values := r.URL.Query()
	q.after, _ = strconv.ParseInt(values.Get("after"), 10, 64)
	q.anchor, _ = strconv.ParseInt(values.Get("anchor"), 10, 64)
	q.floor, _ = strconv.ParseInt(values.Get("floor"), 10, 64)
	q.end, _ = strconv.ParseInt(values.Get("end"), 10, 64)
	q.review = values.Get("review")
	if q.after < 0 || q.after >= 1<<63-1 || q.floor < 0 || q.floor > q.after || q.anchor < 0 || q.anchor > q.after || q.query() != "?"+r.URL.RawQuery {
		return q, errors.New("invalid history request")
	}
	if q.end != 0 && (q.floor != q.after || !validPage([2]int64{q.after + 1, q.end})) {
		return q, errors.New("invalid history page boundaries")
	}
	if q.review != "" && (r.Method != http.MethodPost || q.floor != 0 || q.end != 0 || q.anchor != 0 || reviewPosition(q.review) != q.after+1) {
		return q, errors.New("invalid history review")
	}
	return q, nil
}

type meshHistoryPacket struct {
	Envelope
	Anchor *Envelope `json:"anchor,omitempty"`
}

func (q meshHistoryRequest) limit() int64 {
	if q.anchor == 0 {
		return maxHistoryBytes
	}
	return 2*maxHistoryBytes + 64
}

// A committed suffix is evidence for our own comparison even if the page
// containing it cannot be transferred until its prefix has been reconciled.
func witnessAt(ctx context.Context, db meshReader, origin string, seq int64) ([]byte, int64, error) {
	var raw []byte
	var trusted int64
	err := db.QueryRowContext(ctx, `SELECT envelope,trusted_from FROM history_pages WHERE origin=?
		AND trusted_from<=? AND last_seq BETWEEN ? AND ? ORDER BY public DESC,last_seq DESC LIMIT 1`,
		origin, seq, seq, pageEnd(seq-1)).Scan(&raw, &trusted)
	return raw, trusted, err
}

func (s *Store) historyPacket(ctx context.Context, origin string, q meshHistoryRequest) ([]byte, int64, error) {
	body, last, err := s.historyEnvelope(ctx, origin, q)
	if err != nil || q.anchor == 0 {
		return body, last, err
	}
	var packet meshHistoryPacket
	if err = json.Unmarshal(body, &packet); err != nil {
		return nil, 0, err
	}
	var batch historyBatch
	if err = json.Unmarshal(packet.Data, &batch); err != nil || len(batch.Ops) == 0 {
		return nil, 0, errors.New("invalid history page")
	}
	if batch.Ops[0].Seq <= q.anchor {
		return body, last, nil
	}
	var proof Envelope
	if origin == s.id {
		proof, err = s.signedHistory(q.anchor-1, 1)
	} else {
		var anchor []byte
		anchor, _, err = s.historyEnvelope(ctx, origin, meshHistoryRequest{after: q.anchor - 1})
		if err == nil {
			err = json.Unmarshal(anchor, &proof)
		}
	}
	if err != nil {
		return nil, 0, err
	}
	packet.Anchor = &proof
	body, err = json.Marshal(packet)
	return body, last, err
}

func storedWitness(ctx context.Context, db meshReader, origin string, seq int64) (historyBatch, int64, error) {
	body, trusted, err := witnessAt(ctx, db, origin, seq)
	var env Envelope
	if err == nil {
		err = json.Unmarshal(body, &env)
	}
	if err != nil {
		return historyBatch{}, 0, err
	}
	local, err := verifyHistory(env)
	if err == nil && (local.Origin != origin || len(local.Ops) == 0 || local.Ops[0].Seq > seq ||
		local.Ops[len(local.Ops)-1].Seq < seq || seq < trusted) {
		err = errors.New("missing local history witness")
	}
	return local, trusted, err
}

func sameOperation(x, y historyOp) bool {
	return x.Seq == y.Seq && x.Kind == y.Kind && bytes.Equal(x.Body, y.Body)
}

func differingOperation(local, other historyBatch, trusted int64) *historyOp {
	lo := max(local.Ops[0].Seq, other.Ops[0].Seq, trusted)
	hi := min(local.Ops[len(local.Ops)-1].Seq, other.Ops[len(other.Ops)-1].Seq)
	for i := lo; i <= hi; i++ {
		x, y := local.Ops[i-local.Ops[0].Seq], other.Ops[i-other.Ops[0].Seq]
		if !sameOperation(x, y) {
			return &y
		}
	}
	return nil
}

func (s *Store) acceptPacket(ctx context.Context, peerID, origin string, q meshHistoryRequest, packet meshHistoryPacket) (int64, error) {
	batch, err := verifyHistory(packet.Envelope)
	if err != nil {
		return q.after, err
	}
	if batch.Origin != origin || origin == s.id || len(batch.Ops) == 0 || batch.Ops[0].Seq <= q.floor ||
		batch.Ops[0].Seq > q.after+1 || batch.Ops[len(batch.Ops)-1].Seq <= q.after ||
		q.end > 0 && (batch.Ops[0].Seq != q.after+1 || batch.Ops[len(batch.Ops)-1].Seq != q.end) {
		return q.after, errors.New("history page does not cover requested sequence")
	}
	var anchor *historyBatch
	if q.anchor > 0 {
		proof := batch
		if packet.Anchor != nil {
			proof, err = verifyHistory(*packet.Anchor)
			if err != nil {
				return q.after, err
			}
		}
		if _, err = proof.mutations(); err != nil {
			return q.after, err
		}
		if err = s.verifyHistoryPoint(ctx, peerID, origin, q.anchor, proof, ""); err != nil {
			return q.after, err
		}
		if packet.Anchor != nil {
			anchor = &proof
		}
	} else if packet.Anchor != nil {
		return q.after, errors.New("unexpected history witness")
	}
	// The origin itself can always produce the preceding operation. A
	// forwarding peer may only have an isolated signed tail.
	if origin == peerID && q.after > 0 && q.anchor != q.after {
		if _, _, err = witnessAt(ctx, s.db, origin, q.after); err == nil {
			return q.after, errors.New("missing origin history witness")
		} else if !errors.Is(err, sql.ErrNoRows) {
			return q.after, err
		}
	}
	return batch.Ops[len(batch.Ops)-1].Seq, s.applyHistoryPacket(ctx, peerID, batch, anchor, q.end != 0)
}
