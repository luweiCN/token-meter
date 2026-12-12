package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

const (
	meshPath         = "/v1/mesh"
	meshCompletePath = meshPath + "/complete"
	meshHistoryPath  = meshPath + "/history/"
	meshSnapshotPath = meshPath + "/snapshots/"
	maxMeshOrigins   = 4096
	maxParallelPeers = 4
	maxHistoryBytes  = 32 << 20
	maxSnapshotBytes = 64 << 20
)

func historyAfter(r *http.Request) (int64, error) {
	if r.URL.Path == "/v1/history" && r.URL.RawQuery == "" {
		return 0, nil
	}
	raw, ok := strings.CutPrefix(r.URL.RawQuery, "after=")
	after, err := strconv.ParseInt(raw, 10, 64)
	if !ok || err != nil || after < 0 || after == math.MaxInt64 {
		return 0, errors.New("invalid history cursor")
	}
	return after, nil
}

func (s *Store) snapshotEnvelope(ctx context.Context, origin string) ([]byte, error) {
	var body []byte
	if err := s.db.QueryRowContext(ctx, "SELECT body FROM replicas WHERE id=?", origin).Scan(&body); err != nil {
		return nil, err
	}
	// Pre-upgrade replicas may have been received by a less strict decoder.
	var env Envelope
	if len(body) > maxSnapshotBytes || decodeReplica(body, &env) != nil {
		return nil, errors.New("invalid stored snapshot")
	}
	snap, err := verify(env)
	if err != nil || snap.Origin != origin {
		return nil, errors.New("invalid stored snapshot proof")
	}
	return body, nil
}

func (s *Store) serveMesh(w http.ResponseWriter, r *http.Request, peerID string) {
	ctx := r.Context()
	if r.URL.Path == meshCompletePath && r.Method == http.MethodPost {
		if r.ContentLength != 0 || r.URL.RawQuery != "" {
			http.Error(w, "unexpected completion payload", http.StatusBadRequest)
			return
		}
		// A single receipt per successful round. Keep any outbound route error.
		result, err := s.db.ExecContext(ctx, "UPDATE peers SET last_ok=max(last_ok,?) WHERE id=? AND role='peer'", time.Now().Unix(), peerID)
		if err != nil {
			http.Error(w, "contact unavailable", http.StatusInternalServerError)
			return
		}
		if n, err := result.RowsAffected(); err != nil || n == 0 {
			http.Error(w, "unpaired", http.StatusForbidden)
			return
		}
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if r.URL.Path == meshPath && r.Method == http.MethodGet {
		if len(r.URL.RawQuery) > 2<<10 {
			http.Error(w, "inventory query too long", http.StatusBadRequest)
			return
		}
		values := r.URL.Query()
		var sample int64
		if r.URL.RawQuery != "" {
			var err error
			sample, err = strconv.ParseInt(values.Get("sample"), 10, 64)
			if err != nil || sample < 0 {
				http.Error(w, "invalid sample", http.StatusBadRequest)
				return
			}
		}
		cursor, err := parsePageCursor(values.Get("cursor"))
		if err != nil || len(values["offer"]) > maxPageOffers || len(values["cursor"]) > 1 || len(values["sample"]) > 1 {
			http.Error(w, "invalid page cursor", http.StatusBadRequest)
			return
		}
		offers := make(map[string]meshVersion)
		for _, raw := range values["offer"] {
			p, err := parsePageCursor(raw)
			if err != nil || p.origin == "" {
				http.Error(w, "invalid page offer", http.StatusBadRequest)
				return
			}
			v := offers[p.origin]
			v.Pages = append(v.Pages, p.span)
			offers[p.origin] = v
		}
		inventory, err := s.meshInventory(ctx, peerID, sample, cursor)
		if err == nil {
			through, windowErr := pageWindow(cursor, inventory, offers)
			if windowErr != nil {
				http.Error(w, "invalid page window", http.StatusBadRequest)
				return
			}
			err = s.requestPages(ctx, inventory, offers, through)
		}
		if err != nil {
			http.Error(w, "inventory unavailable", http.StatusInternalServerError)
			return
		}
		json.NewEncoder(w).Encode(inventory)
		return
	}
	origin, history := strings.CutPrefix(r.URL.Path, meshHistoryPath)
	if !history {
		origin = strings.TrimPrefix(r.URL.Path, meshSnapshotPath)
	}
	if !device.ValidID(origin) || (!history && r.Method != http.MethodPost) {
		http.NotFound(w, r)
		return
	}
	var q meshHistoryRequest
	limit := int64(maxSnapshotBytes)
	if history {
		var err error
		q, err = historyRequest(r)
		if err != nil {
			http.Error(w, "invalid history cursor", http.StatusBadRequest)
			return
		}
		if err = requireReview(ctx, s.db, peerID, origin, q.review); err != nil {
			http.Error(w, "history review required or superseded", http.StatusConflict)
			return
		}
		if r.Method == http.MethodGet {
			body, _, err := s.historyPacket(ctx, origin, q)
			if errors.Is(err, sql.ErrNoRows) {
				http.NotFound(w, r)
			} else if err != nil {
				http.Error(w, "history unavailable", http.StatusInternalServerError)
			} else if err = requireReview(ctx, s.db, peerID, origin, ""); err != nil {
				http.Error(w, "history review required", http.StatusConflict)
			} else {
				writeMeshBody(w, body)
			}
			return
		}
		limit = q.limit()
	}

	body, err := readMeshBody(w, r, limit)
	if err != nil {
		http.Error(w, "invalid replication body", http.StatusRequestEntityTooLarge)
		return
	}
	if q.review != "" {
		// A review can only compare the requested proof. In particular it
		// cannot import later operations from the same signed envelope.
		var env Envelope
		if err = decodeReplica(body, &env); err == nil {
			err = s.checkSignedHistory(ctx, peerID, origin, q.after+1, env, q.review)
		}
	} else if history {
		var packet meshHistoryPacket
		if err = json.Unmarshal(body, &packet); err == nil {
			_, err = s.acceptPacket(ctx, peerID, origin, q, packet)
		}
	} else {
		var env Envelope
		if err = json.Unmarshal(body, &env); err == nil {
			err = s.acceptFrom(ctx, peerID, origin, 1, env)
		}
	}
	if err != nil {
		if errors.Is(err, errHistoryConflict) {
			http.Error(w, errHistoryConflict.Error(), http.StatusConflict)
			return
		}
		http.Error(w, "replication rejected", http.StatusUnprocessableEntity)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func postReplica(ctx context.Context, client *http.Client, url string, body []byte) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := client.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusConflict {
		return errHistoryConflict
	}
	if res.StatusCode != http.StatusNoContent {
		return device.HTTPStatusError(res.StatusCode)
	}
	return nil
}
