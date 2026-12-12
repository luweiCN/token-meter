package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"slices"
	"strings"

	"github.com/google/uuid"
	"github.com/luweiCN/token-meter/internal/device"
)

type autoRequest struct {
	Action      string `json:"action"`
	Account     string `json:"account,omitempty"`
	Version     string `json:"version,omitempty"`
	ChangeID    string `json:"changeId,omitempty"`
	Enabled     *bool  `json:"enabled,omitempty"`
	LeadMinutes *int   `json:"leadMinutes,omitempty"`
}

// Exact keys, one object, no duplicates or nulls. In particular a second
// "enabled" cannot reverse an explicit false on a different JSON decoder.
func readAutoObject(input io.Reader, fields map[string]any) bool {
	body, err := io.ReadAll(io.LimitReader(input, device.MaxResetRequest+1))
	if err != nil || len(body) > device.MaxResetRequest {
		return false
	}
	d := json.NewDecoder(bytes.NewReader(body))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return false
	}
	for d.More() {
		k, err := d.Token()
		name, ok := k.(string)
		if err != nil || !ok || fields[name] == nil {
			return false
		}
		var raw json.RawMessage
		if d.Decode(&raw) != nil || string(raw) == "null" || json.Unmarshal(raw, fields[name]) != nil {
			return false
		}
		delete(fields, name)
	}
	t, err := d.Token()
	return err == nil && t == json.Delim('}') && d.Decode(new(any)) == io.EOF
}

func (q *autoRequest) parse(input io.Reader) bool {
	fields := map[string]any{
		"action": &q.Action, "account": &q.Account, "version": &q.Version, "changeId": &q.ChangeID,
		autoEnable: &q.Enabled, autoLead: &q.LeadMinutes,
	}
	if !readAutoObject(input, fields) {
		return false
	}
	if q.Action == "read" {
		return len(fields) == 5 || len(fields) == 4 && device.ValidID(q.Account)
	}
	id, err := uuid.Parse(q.ChangeID)
	if !device.ValidID(q.Account) || err != nil || id == uuid.Nil || id.String() != q.ChangeID {
		return false
	}
	if q.Action == "status" {
		return len(fields) == 3
	}
	return q.Action == "set"
}

type autoProgress struct {
	Group      string   `json:"group"`
	Generation uint64   `json:"generation"`
	Enabled    []uint64 `json:"enabled"`
	Lead       []uint64 `json:"lead"`
}

type autoView struct {
	autoSelection
	Account          string `json:"account"`
	AccountLabel     string `json:"accountLabel"`
	Executor         string `json:"executor"`
	ExecutorName     string `json:"executorName"`
	Version          string `json:"version"`
	EnabledConfirmed bool   `json:"enabledConfirmed"`
	LeadConfirmed    bool   `json:"leadConfirmed"`
	CheckedAt        string `json:"checkedAt,omitempty"`
	CheckStatus      string `json:"checkStatus,omitempty"`
	ExpiresAt        string `json:"expiresAt,omitempty"`
	WaitingForExpiry bool   `json:"waitingForExpiry,omitempty"`

	Progress *autoProgress `json:"progress,omitempty"`
}

type autoReply struct {
	Status   string `json:"status"`
	Source   string `json:"source,omitempty"`
	ChangeID string `json:"changeId,omitempty"`
	*autoView
}

func (a *autoState) view(s *Store, actor string) *autoView {
	g := a.Grant.Data
	v := &autoView{Account: g.Account, AccountLabel: g.AccountLabel, Executor: g.Executor, ExecutorName: g.ExecutorName}
	v.autoSelection = a.effective()
	e, l := v.writeEnabled, v.LeadVersion
	proof := signAuto(s, [3]string{actor, e, l})
	v.Version = e + "." + l + "." + base64.RawURLEncoding.EncodeToString(proof.Signature)
	if a.Check != nil {
		v.applyCheck(a.Check.Data)
	}
	return v
}

func (q autoRequest) apply(s *Store, a *autoState, actor string) (string, error) {
	if q.Version == "" || (q.Enabled == nil) == (q.LeadMinutes == nil) ||
		q.LeadMinutes != nil && !autoLeadValid(*q.LeadMinutes) {
		return "rejected", nil
	}
	// The source authenticates the whole read. Compare only the edited
	// field so concurrent edits to the other field can still commit.
	parts := strings.Split(q.Version, ".")
	if len(parts) != 3 || !device.ValidID(parts[0]) || !device.ValidID(parts[1]) {
		return "conflict", nil
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	proof := autoSigned[[3]string]{[3]string{actor, parts[0], parts[1]}, sig}
	if err != nil || base64.RawURLEncoding.EncodeToString(sig) != parts[2] || !proof.valid(s.id) {
		return "conflict", nil
	}
	scope := autoHash(a.Grant.Data)
	if q.Enabled != nil {
		if parts[0] != a.Enabled.version(scope, autoEnable) {
			return "conflict", nil
		}
		return "saved", a.Enabled.set(s, a.Grant.Data, actor, q.ChangeID, autoEnable, boolArg(*q.Enabled))
	}
	if parts[1] != a.Lead.version(scope, autoLead) {
		return "conflict", nil
	}
	return "saved", a.Lead.set(s, a.Grant.Data, actor, q.ChangeID, autoLead, *q.LeadMinutes)
}

func (s *Store) autoChange(ctx context.Context, tx *sql.Tx, a *autoState, actor string, q autoRequest) (string, error) {
	var owner, hash, status string
	err := tx.QueryRowContext(ctx, `SELECT account,request_hash,status FROM codex_auto_changes
        WHERE source=? AND actor=? AND change_id=?`, s.id, actor, q.ChangeID).Scan(&owner, &hash, &status)
	if err == nil {
		if owner != q.Account || q.Action == "set" && hash != autoHash(q) {
			return "rejected", nil
		}
		return status, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return "", err
	}
	if actor != s.id {
		// A viewer may submit arbitrary status IDs. Bound each viewer's
		// durable receipts without evicting a replay barrier or affecting
		// another viewer's ability to turn the policy off.
		const maxViewerChanges = 65536
		var full bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM codex_auto_changes
			WHERE source=? AND actor=? LIMIT 1 OFFSET ?)`, s.id, actor, maxViewerChanges-1).Scan(&full); err != nil {
			return "", err
		}
		if full {
			return "rejected", nil
		}
	}
	// Status and set compete for one row under BEGIN IMMEDIATE. A status
	// arriving first seals the ID against a delayed original submission.
	status = "rejected"
	if q.Action == "set" {
		status, err = q.apply(s, a, actor)
		if err != nil {
			return "", err
		}
		if status == "saved" {
			if err := a.save(ctx, tx); err != nil {
				return "", err
			}
		}
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO codex_auto_changes(source,actor,change_id,account,request_hash,status)
        VALUES(?,?,?,?,?,?)`, s.id, actor, q.ChangeID, q.Account, autoHash(q), status)
	return status, err
}

func (s *Store) codexAutoRequest(ctx context.Context, peerID string, input io.Reader) any {
	return s.autoResponse(ctx, peerID, input)
}

func (s *Store) autoResponse(ctx context.Context, peerID string, input io.Reader) autoReply {
	var q autoRequest
	if !q.parse(input) {
		return autoReply{Status: "rejected"}
	}
	failure := autoReply{Status: "unavailable", Source: s.id, ChangeID: q.ChangeID}
	if q.Action != "read" {
		failure.Status = "uncertain"
	}
	denied := autoReply{Status: "unauthorized"}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return failure
	}
	defer tx.Rollback()
	a, err := s.autoState(ctx, tx)
	if err != nil {
		if errors.Is(err, errAutoLeft) || peerID != "" && (errors.Is(err, sql.ErrNoRows) || errors.Is(err, errAutoDenied) || errors.Is(err, errAutoRemoved)) {
			return denied
		}
		return failure
	}
	g := a.Grant.Data
	actor := s.id
	if peerID != "" {
		role, err := autoRole(ctx, tx, peerID)
		if err != nil || role != "viewer" || !slices.Contains(g.Viewers, peerID) {
			return denied
		}
		actor = peerID
	}
	if q.Account != "" && q.Account != g.Account {
		return autoReply{Status: "sourceChanged", Source: s.id}
	}
	status := "ready"
	if q.Action != "read" {
		status, err = s.autoChange(ctx, tx, a, actor, q)
		if err != nil {
			return failure
		}
	}
	if err := tx.Commit(); err != nil {
		return failure
	}
	v := a.view(s, actor)
	if status == "ready" || status == "saved" {
		v.Progress = &autoProgress{
			Group:      autoHash(g.Group),
			Generation: g.Generation,
			Enabled:    a.Enabled.clock(g),
			Lead:       a.Lead.clock(g),
		}
	}
	return autoReply{Status: status, Source: s.id, ChangeID: q.ChangeID, autoView: v}
}
