package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

type replicaSignature []byte

// A []byte field normally also accepts a JSON array of arbitrary length.
func (s *replicaSignature) UnmarshalJSON(data []byte) error {
	if len(data) != base64.StdEncoding.EncodedLen(ed25519.SignatureSize)+2 || data[0] != '"' {
		return errors.New("invalid signature encoding")
	}
	return json.Unmarshal(data, (*[]byte)(s))
}

// The original Go senders sign json.Marshal output. Reject extra or duplicate
// fields instead of retaining opaque, unvalidated data for the next hop.
func decodeReplica(data []byte, dst any) error {
	if err := json.Unmarshal(data, dst); err != nil {
		return errors.New("invalid replica payload")
	}
	canonical, err := json.Marshal(dst)
	if err != nil || !bytes.Equal(canonical, data) {
		return errors.New("unexpected replica fields or encoding")
	}
	return nil
}

func verifyReplica(env Envelope, dst any) error {
	var header struct{ Origin string }
	if json.Unmarshal(env.Data, &header) != nil || !device.ValidID(header.Origin) {
		return errors.New("invalid replica origin")
	}
	public, _ := hex.DecodeString(header.Origin)
	if !ed25519.Verify(public, env.Data, env.Signature) {
		return errors.New("invalid replica signature")
	}
	return decodeReplica(env.Data, dst)
}

type historyOps []historyOp

// Bound the allocation before decoding an array of potentially tiny entries.
func (ops *historyOps) UnmarshalJSON(data []byte) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	if token, err := decoder.Token(); err != nil || token != json.Delim('[') {
		return errors.New("expected history operations")
	}
	page := historyOps{}
	for decoder.More() {
		if len(page) == historyPage {
			return errors.New("too many history operations")
		}
		var op historyOp
		if err := decoder.Decode(&op); err != nil {
			return err
		}
		page = append(page, op)
	}
	*ops = page
	return nil
}

func verifyHistory(env Envelope) (historyBatch, error) {
	var batch historyBatch
	if len(env.Data) > maxHistoryBytes {
		return batch, errors.New("oversized signed history")
	}
	if err := verifyReplica(env, &batch); err != nil {
		return batch, err
	}
	if batch.Protocol != historyProtocol || batch.Ops == nil {
		return batch, errors.New("invalid history batch")
	}
	proof, err := json.Marshal(env)
	if err != nil || len(proof) > maxHistoryBytes {
		return batch, errors.New("invalid history envelope")
	}
	batch.proof = proof
	return batch, nil
}

type historyMutation struct {
	ref   [32]byte
	row   any
	write func(*sql.Tx) error
}

func historyChange(row any, write func(*sql.Tx) error, key ...any) *historyMutation {
	encoded, _ := json.Marshal(key) // Only primary-key strings and integers.
	return &historyMutation{sha256.Sum256(encoded), row, write}
}

// Validate the entire signed page, including any already-applied prefix, before
// acquiring SQLite's writer lock. Only the local projection appends history_log.
func (batch historyBatch) mutations() ([]*historyMutation, error) {
	changes := make([]*historyMutation, len(batch.Ops))
	for i, op := range batch.Ops {
		if op.Seq < 1 || op.Seq == math.MaxInt64 || (i > 0 && op.Seq != batch.Ops[i-1].Seq+1) {
			return nil, errors.New("non-contiguous history page")
		}
		change, err := op.mutation(batch.Origin)
		if err != nil {
			return nil, err
		}
		changes[i] = change
	}
	return changes, nil
}

func (op historyOp) mutation(origin string) (*historyMutation, error) {
	switch op.Kind {
	case "fine", "fine-delete":
		var row historyFine
		if err := decodeReplica(op.Body, &row); err != nil {
			return nil, err
		}
		if row.Device != origin || row.Start < 0 || row.Start > 253402300799 || row.Start%300 != 0 ||
			row.Agent == "" || !replicaText(row.Agent) || !replicaText(row.Model) || !row.counts().valid() ||
			(row.AccountHash != "" && !device.ValidID(row.AccountHash)) || (row.Source != "cli" && row.Source != "desktop") {
			return nil, errors.New("invalid fine usage record")
		}
		write := writeFine
		if op.Kind == "fine-delete" {
			write = removeFine
		}
		return historyChange(row, func(tx *sql.Tx) error { return write(tx, row) },
			"fine", row.Start, row.Agent, row.Model, row.AccountHash, row.Source), nil
	case "quota":
		var row historyQuota
		if err := decodeReplica(op.Body, &row); err != nil {
			return nil, err
		}
		if row.Device != origin || row.Observed < 1 || row.Observed > 253402300799 ||
			row.Provider == "" || !replicaText(row.Provider) || row.WindowID == "" || !replicaText(row.WindowID) ||
			!replicaText(row.Label) || !replicaText(row.Alias) || !replicaText(row.BalanceUnit) ||
			(row.AccountHash != "" && !device.ValidID(row.AccountHash)) ||
			(row.Balance != "unlimited" && !optionalAmount(row.Balance)) ||
			(row.Used == nil && row.Remaining == nil && row.Balance == "") ||
			(row.ResetAt != nil && (*row.ResetAt < 0 || *row.ResetAt > 253402300799)) ||
			(row.Duration != nil && (*row.Duration <= 0 || *row.Duration > math.MaxInt64/int64(time.Second))) {
			return nil, errors.New("invalid quota record")
		}
		return historyChange(row, func(tx *sql.Tx) error {
			_, err := tx.Exec(`INSERT INTO quota_read(
				provider, account_hash, alias, device, window_id, label, observed,
				used_percent, remaining_percent, reset_at, duration_sec, balance, balance_unit)
				VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
				ON CONFLICT(provider, device, window_id, observed) DO UPDATE SET
				account_hash=excluded.account_hash, alias=excluded.alias, label=excluded.label,
				used_percent=excluded.used_percent, remaining_percent=excluded.remaining_percent,
				reset_at=excluded.reset_at, duration_sec=excluded.duration_sec,
				balance=excluded.balance, balance_unit=excluded.balance_unit`,
				row.Provider, row.AccountHash, row.Alias, row.Device, row.WindowID, row.Label, row.Observed,
				row.Used, row.Remaining, row.ResetAt, row.Duration, row.Balance, row.BalanceUnit)
			return err
		}, "quota", row.Provider, row.WindowID, row.Observed), nil
	case "identity":
		var row historyIdentity
		if err := decodeReplica(op.Body, &row); err != nil {
			return nil, err
		}
		// The v3 ledger omitted device only for identity records.
		if (row.Device != "" && row.Device != origin) || row.Provider == "" || !replicaText(row.Provider) ||
			row.Observed < 1 || row.Observed > 253402300799 || !replicaText(row.Email) ||
			(row.Hash == "" && row.Email == "") || (row.Hash != "" && !device.ValidID(row.Hash)) {
			return nil, errors.New("invalid identity record")
		}
		row.Device = origin
		return historyChange(row, func(tx *sql.Tx) error {
			_, err := tx.Exec(`INSERT INTO account_identity(provider, device, account_hash, email, observed) VALUES(?,?,?,?,?)
				ON CONFLICT(provider,device,account_hash,observed) DO UPDATE SET email=excluded.email`,
				row.Provider, origin, row.Hash, row.Email, row.Observed)
			return err
		}, "identity", row.Provider, row.Hash, row.Observed), nil
	default:
		return nil, errors.New("unknown history operation")
	}
}
