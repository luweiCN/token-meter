package main

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"time"

	"github.com/andybalholm/brotli"
)

// Codex's completion projects one observed response. Its message snapshot can
// be very large and contains conversations, so select only the metering fields.
func (c catalog) clawCompletions(tx *sql.Tx, emit emitSample) error {
	cols, err := columns(tx, "trajectory_runtime_events")
	if err != nil || !cols["event_json"] {
		return err
	}
	if err := c.clawJSONCompletions(tx, emit); err != nil || !cols["event_payload"] || !cols["event_codec"] {
		return err
	}
	return c.clawCompressedCompletions(tx, emit)
}

func (c catalog) clawJSONCompletions(tx *sql.Tx, emit emitSample) error {
	rows, err := tx.Query(`SELECT session_id, body->>'$.data.threadId', body->>'$.data.turnId',
		coalesce(body->>'$.modelId',''), body->>'$.ts', body->'$.data.usage'
		FROM (SELECT session_id,seq,nullif(event_json,'') AS body FROM trajectory_runtime_events)
		WHERE body->>'$.type'='model.completed' AND json_type(body,'$.data.threadId')='text'
		  AND json_type(body,'$.data.turnId')='text' AND json_type(body,'$.data.usage')='object'
		ORDER BY session_id,seq`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var session, thread, turn, model, stamp string
		var raw []byte
		if err := rows.Scan(&session, &thread, &turn, &model, &stamp, &raw); err != nil {
			return err
		}
		var u clawUsage
		if err := json.Unmarshal(raw, &u); err != nil {
			return err
		}
		if err := c.clawCompletion(session, thread, turn, model, stamp, u, emit); err != nil {
			return err
		}
	}
	return rows.Err()
}

func (c catalog) clawCompressedCompletions(tx *sql.Tx, emit emitSample) error {
	rows, err := tx.Query(`SELECT session_id,event_codec,event_payload FROM trajectory_runtime_events
		WHERE nullif(event_json,'') IS NULL AND event_payload IS NOT NULL ORDER BY session_id,seq`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var session, codec string
		var payload []byte
		if err := rows.Scan(&session, &codec, &payload); err != nil {
			return err
		}
		if codec != "br" {
			return errors.New("unsupported OpenClaw trajectory codec")
		}
		const maxTrajectoryBytes = 64 << 20
		data, err := io.ReadAll(io.LimitReader(brotli.NewReader(bytes.NewReader(payload)), maxTrajectoryBytes+1))
		if err != nil || len(data) > maxTrajectoryBytes {
			return errors.New("invalid compressed OpenClaw trajectory")
		}
		var event struct {
			Type, ModelID string
			Stamp         string `json:"ts"`
			Data          struct {
				ThreadID, TurnID string
				Usage            *clawUsage
			}
		}
		if err := json.Unmarshal(data, &event); err != nil {
			return err
		}
		if event.Type != "model.completed" || event.Data.Usage == nil {
			continue
		}
		if err := c.clawCompletion(session, event.Data.ThreadID, event.Data.TurnID, event.ModelID, event.Stamp, *event.Data.Usage, emit); err != nil {
			return err
		}
	}
	return rows.Err()
}

func (c catalog) clawCompletion(session, thread, turn, model, stamp string, usage clawUsage, emit emitSample) error {
	key := clawTurnKey(thread, turn)
	if key == "" {
		return nil
	}
	at, err := time.Parse(time.RFC3339Nano, stamp)
	if err != nil {
		return err
	}
	x, err := c.clawUsageSample(digest("openclaw-codex-completion", thread, turn), model, at, usage)
	if err != nil || (x.tokens() == 0 && x.CostMicros == 0) {
		return err
	}
	x.clawTurn, x.clawRank = key, clawTrace
	x.conversation = session
	return emit(x)
}
