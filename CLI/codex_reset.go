package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
)

func (s *Store) resetService(peerID string) account.CodexResetService {
	return account.CodexResetService{
		Home: s.home, Node: s.db, Source: s.id, Requester: peerID, Publish: s.publishQuotas,
		Permission: func(ctx context.Context) string {
			if peerID != "" {
				var role string
				if err := s.db.QueryRowContext(ctx, "SELECT role FROM peers WHERE id=? AND role IN ('peer','viewer')", peerID).Scan(&role); err != nil {
					return "unauthorized"
				}
			}
			if _, err := os.Stat(filepath.Join(s.dir, "index-paused")); !os.IsNotExist(err) {
				return "paused"
			}
			return ""
		},
	}
}

func (s *Store) resetRequest(ctx context.Context, peerID string, submit bool, input io.Reader) account.CodexResetResponse {
	invalid := account.CodexResetResponse{Status: "unavailable"}
	body, err := io.ReadAll(io.LimitReader(input, device.MaxResetRequest+1))
	if err != nil || len(body) > device.MaxResetRequest {
		return invalid
	}
	decoder := json.NewDecoder(bytes.NewReader(body))
	decoder.DisallowUnknownFields()
	service := s.resetService(peerID)
	if submit {
		var req account.CodexResetSubmission
		if decoder.Decode(&req) != nil || decoder.Decode(new(any)) != io.EOF || !req.Confirmed ||
			!device.ValidID(req.Account) || len(req.OperationID) != 36 || len(req.Confirmation) != 36 {
			return invalid
		}
		// A confirmed attempt belongs to the source, independent of the
		// lifetime of the app, CLI pipe, or TLS connection that requested it.
		work, cancel := context.WithTimeout(context.WithoutCancel(ctx), 65*time.Second)
		defer cancel()
		return service.Submit(work, req)
	}
	var q account.CodexResetQuery
	if decoder.Decode(&q) != nil || decoder.Decode(new(any)) != io.EOF || (q.Account != "" && !device.ValidID(q.Account)) {
		return invalid
	}
	switch q.Action {
	case "read":
		if q.OperationID != "" {
			return invalid
		}
	case "prepare":
		if q.Account == "" || q.OperationID != "" || q.Refresh {
			return invalid
		}
	case "status":
		if q.Account == "" || len(q.OperationID) != 36 {
			return invalid
		}
	default:
		return invalid
	}
	work, cancel := context.WithTimeout(ctx, 40*time.Second)
	defer cancel()
	return service.Query(work, q)
}
