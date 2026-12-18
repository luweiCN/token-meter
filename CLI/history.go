package main

import (
	"context"
	"crypto/ed25519"
	"database/sql"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"math/big"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
	"github.com/luweiCN/token-meter/internal/windowusage"
)

const historyProtocol = 2
const historyPage = 2000

const historySchema = `
CREATE TABLE IF NOT EXISTS sample_minute(
  file TEXT NOT NULL, id TEXT NOT NULL, minute INTEGER NOT NULL, PRIMARY KEY(file, id));
CREATE INDEX IF NOT EXISTS sample_minute_bucket ON sample_minute(minute);
CREATE TABLE IF NOT EXISTS fine_usage(
  device TEXT NOT NULL, start INTEGER NOT NULL, agent TEXT NOT NULL, model TEXT NOT NULL,
  account_hash TEXT NOT NULL DEFAULT '', source TEXT NOT NULL,
  input INTEGER NOT NULL, output INTEGER NOT NULL, hit INTEGER NOT NULL, written INTEGER NOT NULL,
  cost INTEGER NOT NULL, unknown_cost INTEGER NOT NULL DEFAULT 0, events INTEGER NOT NULL, daily INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(device, start, agent, model, account_hash, source));
CREATE TABLE IF NOT EXISTS quota_read(
  provider TEXT NOT NULL, account_hash TEXT NOT NULL DEFAULT '', alias TEXT NOT NULL DEFAULT '',
  device TEXT NOT NULL, window_id TEXT NOT NULL, label TEXT NOT NULL DEFAULT '', observed INTEGER NOT NULL,
  used_percent REAL, remaining_percent REAL, reset_at INTEGER, duration_sec INTEGER,
  balance TEXT NOT NULL DEFAULT '', balance_unit TEXT NOT NULL DEFAULT '',
  PRIMARY KEY(provider, device, window_id, observed));
CREATE TABLE IF NOT EXISTS account_identity(
  provider TEXT NOT NULL, device TEXT NOT NULL DEFAULT '', account_hash TEXT NOT NULL, email TEXT NOT NULL DEFAULT '', observed INTEGER NOT NULL,
  PRIMARY KEY(provider, device, account_hash, observed));
CREATE TABLE IF NOT EXISTS history_log(
  seq INTEGER PRIMARY KEY, kind TEXT NOT NULL, body TEXT NOT NULL);
INSERT OR IGNORE INTO settings(k,v) VALUES('history.epoch', strftime('%s','now'));
PRAGMA user_version=4;`

const historySchemaV4 = `
ALTER TABLE fine_usage ADD COLUMN unknown_cost INTEGER NOT NULL DEFAULT 0;
ALTER TABLE account_identity RENAME TO account_identity_v3;
CREATE TABLE account_identity(
  provider TEXT NOT NULL, device TEXT NOT NULL DEFAULT '', account_hash TEXT NOT NULL, email TEXT NOT NULL DEFAULT '', observed INTEGER NOT NULL,
  PRIMARY KEY(provider, device, account_hash, observed));
INSERT OR IGNORE INTO account_identity(provider, device, account_hash, email, observed)
  SELECT provider, '', account_hash, email, observed FROM account_identity_v3;
DROP TABLE account_identity_v3;
PRAGMA user_version=4;`

type historyBatch struct {
	Protocol int        `json:"protocol"`
	Origin   string     `json:"origin"`
	Ops      historyOps `json:"ops"`
	proof    []byte
}

type historyOp struct {
	Seq  int64           `json:"seq"`
	Kind string          `json:"kind"`
	Body json.RawMessage `json:"body"`
}

type historyFine struct {
	Device      string `json:"device"`
	Start       int64  `json:"start"`
	Agent       string `json:"agent"`
	Model       string `json:"model"`
	AccountHash string `json:"accountHash"`
	Source      string `json:"source"`
	Input       int64  `json:"input"`
	Output      int64  `json:"output"`
	CacheRead   int64  `json:"cacheRead"`
	CacheWrite  int64  `json:"cacheWrite"`
	CostMicros  int64  `json:"costMicros"`
	UnknownCost int64  `json:"unknownCost,omitempty"`
	Events      int64  `json:"events"`
	Daily       bool   `json:"daily,omitempty"`
}

type historyQuota struct {
	Provider    string   `json:"provider"`
	AccountHash string   `json:"accountHash"`
	Alias       string   `json:"alias,omitempty"`
	Device      string   `json:"device"`
	WindowID    string   `json:"windowId"`
	Label       string   `json:"label"`
	Observed    int64    `json:"observed"`
	Used        *float64 `json:"usedPercent,omitempty"`
	Remaining   *float64 `json:"remainingPercent,omitempty"`
	ResetAt     *int64   `json:"resetAt,omitempty"`
	Duration    *int64   `json:"durationSec,omitempty"`
	Balance     string   `json:"balance,omitempty"`
	BalanceUnit string   `json:"balanceUnit,omitempty"`
}

type historyIdentity struct {
	Provider string `json:"provider"`
	Device   string `json:"device,omitempty"`
	Hash     string `json:"hash"`
	Email    string `json:"email,omitempty"`
	Observed int64  `json:"observed"`
}

type windowFilter struct {
	from, to             time.Time
	hasFrom, hasTo       bool
	fromDay, toDay       string
	subDay               bool
	device, model        string
	provider             string
	details              bool
	viewerQuotas         bool
	viewerDay            string
	viewerAGY            []Quota
	viewerCodex          []Quota
	viewerPlanner        bool
	viewerProviderModels bool
	viewerWindow         string
	viewerSavedPlans     bool
	missingUsage         []windowusage.UsageIssue
	verifiedHistory      map[string]bool
}

// Missing history can hide a prior window even when the current interval
// has complete usage. A daily total alone cannot establish its owner.
func (filter windowFilter) incompleteHistory(item windowusage.Account, window windowusage.Estimate) bool {
	for _, link := range item.Links {
		if !filter.verifiedHistory[link.ID] {
			return true
		}
	}
	for _, gap := range filter.missingUsage {
		if (gap.Provider == "" || gap.Provider == item.Provider) && (gap.From.IsZero() || gap.From.Before(window.ReadingAt)) &&
			(gap.Model == "" || windowusage.ModelMatchesWindow(item.Provider, window.ID, gap.Model)) &&
			slices.ContainsFunc(item.Links, func(link windowusage.DeviceLink) bool { return link.ID == gap.Device }) {
			return true
		}
	}
	return false
}

type windowReport struct {
	LocalDevice                string               `json:"localDevice"`
	Accounts                   []windowAccount      `json:"accounts"`
	Groups                     []windowAccount      `json:"groups"`
	Models                     []windowModel        `json:"models"`
	Prices                     []windowPrice        `json:"prices,omitempty"`
	ProviderPlans              []windowProviderPlan `json:"providerPlans,omitempty"`
	Note                       string               `json:"note,omitempty"`
	viewerReadings             []windowusage.Reading
	viewerCodexConflictDevices map[string]bool
	viewerCodexIdentityHashes  map[string]map[string]bool
	viewerModels               []plannerModel
}

type windowProviderPlan struct {
	Provider  string           `json:"provider"`
	Models    []plannerModel   `json:"models"`
	ModelPlan *tokenPlanResult `json:"modelPlan,omitempty"`
}

type windowAccount struct {
	Provider            string         `json:"provider"`
	Label               string         `json:"label"`
	Hash                string         `json:"hash,omitempty"`
	Devices             []windowDevice `json:"devices"`
	Windows             []windowView   `json:"windows"`
	Balances            []windowAmount `json:"balances,omitempty"`
	Tokens              int64          `json:"tokens"`
	CostMicros          int64          `json:"costMicros"`
	Input               int64          `json:"inputTokens,omitempty"`
	Output              int64          `json:"outputTokens,omitempty"`
	CacheRead           int64          `json:"cacheReadTokens,omitempty"`
	CacheWrite          int64          `json:"cacheWriteTokens,omitempty"`
	viewerUsage         *viewerQuotaUsage
	viewerPlannerModels []plannerModel
}

type windowDevice struct {
	ID      string `json:"id,omitempty"`
	Name    string `json:"name"`
	Account string `json:"account,omitempty"`
}

type windowView struct {
	ID                string                       `json:"id"`
	Label             string                       `json:"label"`
	TimeProgress      *float64                     `json:"timeProgress,omitempty"`
	OfficialUsed      *float64                     `json:"officialUsed,omitempty"`
	ObservedSpan      *float64                     `json:"observedSpan,omitempty"`
	PartialStart      bool                         `json:"partialStart,omitempty"`
	Tokens            int64                        `json:"tokens"`
	CostMicros        int64                        `json:"costMicros"`
	FullTokens        *int64                       `json:"fullTokens,omitempty"`
	FullCostMicros    *int64                       `json:"fullCostMicros,omitempty"`
	RemainTokens      *int64                       `json:"remainTokens,omitempty"`
	RemainCostMicros  *int64                       `json:"remainCostMicros,omitempty"`
	RemainingPercent  *float64                     `json:"remainingPercent,omitempty"`
	Conflict          bool                         `json:"conflict,omitempty"`
	Incomplete        bool                         `json:"incomplete,omitempty"`
	ReadingAt         string                       `json:"readingAt,omitempty"`
	WorthMedianMicros *int64                       `json:"worthMedianMicros,omitempty"`
	WorthMeanMicros   *int64                       `json:"worthMeanMicros,omitempty"`
	WorthSlices       int                          `json:"worthSlices,omitempty"`
	WorthSpent        bool                         `json:"worthSpent,omitempty"`
	ResetAt           string                       `json:"resetAt,omitempty"`
	Valuation         *windowusage.Valuation       `json:"valuation,omitempty"`
	EstimateContext   *windowusage.EstimateContext `json:"estimateContext,omitempty"`
	Basis             *windowusage.WindowBasis     `json:"basis,omitempty"`
	PlannerModels     []plannerModel               `json:"plannerModels,omitempty"`
	ModelPlan         *tokenPlanResult             `json:"modelPlan,omitempty"`
	RecordedUsage     *windowusage.WindowUsage     `json:"recordedUsage,omitempty"`
	reviewedThrough   time.Time
	Coalesced         bool `json:"coalesced,omitempty"`
}

type windowPrice struct {
	Model             string   `json:"model"`
	InputPerMTok      *float64 `json:"inputPerMTok,omitempty"`
	OutputPerMTok     *float64 `json:"outputPerMTok,omitempty"`
	CacheReadPerMTok  *float64 `json:"cacheReadPerMTok,omitempty"`
	CacheWritePerMTok *float64 `json:"cacheWritePerMTok,omitempty"`
}

type windowAmount struct {
	Label         string                 `json:"label"`
	Amount        string                 `json:"amount"`
	Unit          string                 `json:"unit,omitempty"`
	IsCredit      bool                   `json:"isCredit,omitempty"`
	ReadingAt     string                 `json:"readingAt,omitempty"`
	Valuation     *windowusage.Valuation `json:"valuation,omitempty"`
	PlannerModels []plannerModel         `json:"plannerModels,omitempty"`
	ModelPlan     *tokenPlanResult       `json:"modelPlan,omitempty"`
}

type windowModel struct {
	Model      string `json:"model"`
	DeviceID   string `json:"deviceId"`
	DeviceName string `json:"deviceName"`
	Tokens     int64  `json:"tokens"`
	CostMicros int64  `json:"costMicros"`
	Daily      bool   `json:"daily,omitempty"`
	Provider   string `json:"provider,omitempty"`
}

func (s sample) fineStart() int64 { return s.at.Unix() / 300 * 300 }

func noteSampleMinute(tx *sql.Tx, file string, sample sample) (bool, error) {
	if sample.at.IsZero() {
		return false, nil
	}
	res, err := tx.Exec(`INSERT INTO sample_minute(file,id,minute) VALUES(?,?,?)
		ON CONFLICT(file,id) DO UPDATE SET minute=excluded.minute WHERE minute!=excluded.minute`, file, sample.id, sample.fineStart())
	if err != nil {
		return false, err
	}
	n, err := res.RowsAffected()
	return n > 0, err
}

func (s *Store) observeQuotas() error {
	reconcile, err := s.captureQuotaHistory()
	if err != nil || !reconcile {
		return err
	}
	return s.projectHistory()
}

func (s *Store) captureQuotaHistory() (bool, error) {
	needsReconcile, err := s.migrateLegacyCodexIdentity()
	if err != nil {
		return false, err
	}
	hash, email := account.CodexLogin(s.home)
	if err := account.RememberIdentity(s.home, "codex", hash, email, time.Now()); err != nil {
		return false, err
	}
	snaps, err := account.Read(s.home)
	if err != nil {
		return false, err
	}
	return needsReconcile, s.recordQuotaSnapshots(snaps)
}

func (s *Store) recordQuotaSnapshots(snaps []account.Snapshot) error {
	if err := s.importIdentityFile(); err != nil {
		return err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	hashes, err := loadDeviceIdentityTimeline(tx, s.id)
	if err != nil {
		return err
	}
	for _, snap := range snaps {
		if snap.ProviderID == "" || snap.FetchedAt == "" || snap.Status == "error" {
			continue
		}
		observed, err := time.Parse(time.RFC3339Nano, snap.FetchedAt)
		if err != nil {
			continue
		}
		alias := s.account(snap.ProviderID)
		if alias == s.id {
			alias = ""
		}
		var hash string
		if snap.ProviderID == "antigravity" {
			hash, alias = account.AntigravityQuotaHash(snap), ""
		} else {
			hash = hashAt(hashes, snap.ProviderID, observed.Unix(), 0)
		}
		for _, group := range snap.Groups {
			for _, metric := range group.Items {
				if metric.Kind == "tokens" || metric.ID == "" {
					continue
				}
				row := historyQuota{
					Provider: snap.ProviderID, AccountHash: hash, Alias: alias, Device: s.id,
					WindowID: metric.ID, Label: quotaLabel(snap, group, metric), Observed: observed.Unix(),
				}
				hasPercent := metric.UsedPercent != nil || metric.RemainingPercent != nil
				if hasPercent {
					row.Used, row.Remaining = metric.UsedPercent, metric.RemainingPercent
				}
				if balance, unit := metricBalance(metric, hasPercent); balance != "" {
					row.Balance, row.BalanceUnit = balance, unit
				}
				if !hasPercent && row.Balance == "" {
					continue
				}
				if metric.WindowDurationMinutes != nil && *metric.WindowDurationMinutes > 0 {
					seconds := int64(*metric.WindowDurationMinutes) * 60
					row.Duration = &seconds
				}
				if metric.ResetAt != "" {
					if reset, err := time.Parse(time.RFC3339Nano, metric.ResetAt); err == nil {
						unix := reset.Unix()
						row.ResetAt = &unix
					}
				}
				if err := insertQuota(tx, row); err != nil {
					return err
				}
			}
		}
		if balance, unit := readWallet(snap.AccountCredits); balance != "" {
			if err := insertQuota(tx, historyQuota{
				Provider: snap.ProviderID, AccountHash: hash, Alias: alias, Device: s.id,
				WindowID: "wallet", Label: "余额", Observed: observed.Unix(), Balance: balance, BalanceUnit: unit,
			}); err != nil {
				return err
			}
		}
	}
	return tx.Commit()
}

func quotaLabel(snap account.Snapshot, group account.Group, metric account.Metric) string {
	if len(snap.Groups) > 1 && group.Title != "" && group.Title != snap.DisplayName {
		return group.Title + " " + metric.Label
	}
	return metric.Label
}

func metricBalance(metric account.Metric, hasPercent bool) (string, string) {
	if hasPercent && !windowusage.IsCreditUnit(metric.Unit) {
		return "", ""
	}
	if metric.RemainingAmount != "" {
		return metric.RemainingAmount, metric.Unit
	}
	if hasPercent {
		if rem := remainingFromTotal(metric.TotalAmount, metric.UsedAmount); rem != "" {
			return rem, metric.Unit
		}
		if amount := firstAmount(metric.TotalAmount, metric.UsedAmount); amount != "" {
			return amount, metric.Unit
		}
		return "", ""
	}
	if amount := firstAmount(metric.UsedAmount, metric.TotalAmount); amount != "" {
		return amount, metric.Unit
	}
	return "", ""
}

func remainingFromTotal(totalStr, usedStr string) string {
	if totalStr == "" || usedStr == "" {
		return ""
	}
	total, okTotal := new(big.Rat).SetString(strings.ReplaceAll(strings.TrimSpace(totalStr), ",", ""))
	used, okUsed := new(big.Rat).SetString(strings.ReplaceAll(strings.TrimSpace(usedStr), ",", ""))
	if !okTotal || !okUsed {
		return ""
	}
	diff := new(big.Rat).Sub(total, used)
	if diff.Sign() < 0 {
		diff.SetInt64(0)
	}
	if diff.IsInt() {
		return diff.Num().String()
	}
	text := diff.FloatString(9)
	text = strings.TrimRight(text, "0")
	return strings.TrimRight(text, ".")
}

func firstAmount(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}

func insertQuota(tx *sql.Tx, row historyQuota) error {
	res, err := tx.Exec(`INSERT INTO quota_read(
		provider, account_hash, alias, device, window_id, label, observed,
		used_percent, remaining_percent, reset_at, duration_sec, balance, balance_unit)
		VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(provider, device, window_id, observed) DO UPDATE SET
		account_hash=excluded.account_hash, alias=excluded.alias, label=excluded.label,
		used_percent=excluded.used_percent, remaining_percent=excluded.remaining_percent,
		reset_at=excluded.reset_at, duration_sec=excluded.duration_sec,
		balance=excluded.balance, balance_unit=excluded.balance_unit
		WHERE quota_read.provider!='antigravity' AND
		(account_hash!=excluded.account_hash OR balance!=excluded.balance OR balance_unit!=excluded.balance_unit)`,
		row.Provider, row.AccountHash, row.Alias, row.Device, row.WindowID, row.Label, row.Observed,
		row.Used, row.Remaining, row.ResetAt, row.Duration, row.Balance, row.BalanceUnit)
	if err != nil {
		return err
	}
	n, err := res.RowsAffected()
	if err != nil || n == 0 {
		return err
	}
	return logHistory(tx, "quota", row)
}

func (s *Store) migrateLegacyCodexIdentity() (bool, error) {
	hash, legacy, _ := account.CodexIdentity(s.home)
	if hash == "" || legacy == "" || hash == legacy {
		return false, nil
	}
	fileChanged, err := account.MigrateIdentityHash(s.home, "codex", legacy, hash)
	if err != nil {
		return false, err
	}
	var legacyIdentCount, staleQuotaCount, staleFineCount int
	if err = s.db.QueryRow(`SELECT count(*) FROM account_identity WHERE provider='codex' AND device=? AND account_hash=?`, s.id, legacy).Scan(&legacyIdentCount); err != nil {
		return fileChanged, err
	}
	if err = s.db.QueryRow(`SELECT count(*) FROM quota_read WHERE provider='codex' AND device=? AND account_hash=?`, s.id, legacy).Scan(&staleQuotaCount); err != nil {
		return fileChanged, err
	}
	if err = s.db.QueryRow(`SELECT count(*) FROM fine_usage WHERE device=? AND agent='codex' AND account_hash=?`, s.id, legacy).Scan(&staleFineCount); err != nil {
		return fileChanged, err
	}
	dbChanged := false
	if legacyIdentCount > 0 {
		tx, err := s.db.Begin()
		if err != nil {
			return fileChanged, err
		}
		defer tx.Rollback()
		rows, err := tx.Query(`SELECT email, observed FROM account_identity WHERE provider='codex' AND device=? AND account_hash=? ORDER BY observed`, s.id, legacy)
		if err != nil {
			return fileChanged, err
		}
		type legacyPoint struct {
			email    string
			observed int64
		}
		var points []legacyPoint
		for rows.Next() {
			var p legacyPoint
			if err = rows.Scan(&p.email, &p.observed); err != nil {
				rows.Close()
				return fileChanged, err
			}
			points = append(points, p)
		}
		if err = rows.Err(); err != nil {
			rows.Close()
			return fileChanged, err
		}
		rows.Close()
		for _, p := range points {
			row := historyIdentity{Provider: "codex", Device: s.id, Hash: hash, Email: p.email, Observed: p.observed}
			res, err := tx.Exec(`INSERT OR IGNORE INTO account_identity(provider, device, account_hash, email, observed) VALUES(?,?,?,?,?)`,
				row.Provider, row.Device, row.Hash, row.Email, row.Observed)
			if err != nil {
				return fileChanged, err
			}
			n, err := res.RowsAffected()
			if err != nil {
				return fileChanged, err
			}
			if n > 0 {
				if err = logHistory(tx, "identity", row); err != nil {
					return fileChanged, err
				}
			}
		}
		if _, err = tx.Exec(`DELETE FROM account_identity WHERE provider='codex' AND device=? AND account_hash=?`, s.id, legacy); err != nil {
			return fileChanged, err
		}
		if err = tx.Commit(); err != nil {
			return fileChanged, err
		}
		dbChanged = true
	}
	return fileChanged || dbChanged || staleQuotaCount > 0 || staleFineCount > 0, nil
}

func (s *Store) importIdentityFile() error {
	if _, err := s.migrateLegacyCodexIdentity(); err != nil {
		return err
	}
	var doc struct {
		Providers map[string][]struct {
			Hash  string
			Email string
			At    time.Time
		}
	}
	f, err := os.Open(account.IdentityPath(s.home))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	defer f.Close()
	if err = json.NewDecoder(f).Decode(&doc); err != nil {
		return errors.New("account identity file is invalid")
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for provider, records := range doc.Providers {
		for _, record := range records {
			if provider == "" || record.At.IsZero() || (record.Hash == "" && record.Email == "") {
				continue
			}
			row := historyIdentity{Provider: provider, Device: s.id, Hash: record.Hash, Email: record.Email, Observed: record.At.Unix()}
			res, err := tx.Exec(`INSERT OR IGNORE INTO account_identity(provider, device, account_hash, email, observed) VALUES(?,?,?,?,?)`,
				row.Provider, row.Device, row.Hash, row.Email, row.Observed)
			if err != nil {
				return err
			}
			n, err := res.RowsAffected()
			if err != nil {
				return err
			}
			if n > 0 {
				if err = logHistory(tx, "identity", row); err != nil {
					return err
				}
			}
		}
	}
	return tx.Commit()
}

func (s *Store) projectHistory() error {
	unlock, err := lockScan(s.dir, 30*time.Second)
	if err != nil {
		return err
	}
	defer unlock()
	if err := s.importIdentityFile(); err != nil {
		return err
	}
	var desired map[fineKey]historyFine
	err = s.withDesktopLedger(func(desktop *sql.Tx) error {
		var err error
		desired, err = s.desiredFine(desktop, nil, nil)
		return err
	})
	if err != nil {
		return err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = s.applyLocalFine(tx, desired); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) applyLocalFine(tx *sql.Tx, desired map[fineKey]historyFine) error {
	localTimeline, err := loadDeviceIdentityTimeline(tx, s.id)
	if err != nil {
		return err
	}
	if err = reconcileLocalQuotaHashes(tx, s.id, localTimeline); err != nil {
		return err
	}
	current, err := localFine(tx, s.id)
	if err != nil {
		return err
	}
	// A change of model, time or account moves the primary key. A receiver
	// can disconnect between pages, so retire old keys before publishing new ones.
	for key, row := range current {
		if _, keep := desired[key]; keep {
			continue
		}
		if err = deleteFine(tx, row); err != nil {
			return err
		}
	}
	for key, row := range desired {
		if old, ok := current[key]; ok && old == row {
			continue
		}
		if err = upsertFine(tx, row); err != nil {
			return err
		}
	}
	return nil
}

func reconcileLocalQuotaHashes(tx *sql.Tx, deviceID string, timeline map[string][]identityPoint) error {
	rows, err := tx.Query(`SELECT provider, account_hash, alias, device, window_id, label, observed,
		used_percent, remaining_percent, reset_at, duration_sec, balance, balance_unit
		FROM quota_read WHERE device=? AND provider!='antigravity'`, deviceID)
	if err != nil {
		return err
	}
	var updates []historyQuota
	for rows.Next() {
		var row historyQuota
		var used, remaining sql.NullFloat64
		var reset, duration sql.NullInt64
		if err = rows.Scan(&row.Provider, &row.AccountHash, &row.Alias, &row.Device, &row.WindowID, &row.Label, &row.Observed,
			&used, &remaining, &reset, &duration, &row.Balance, &row.BalanceUnit); err != nil {
			rows.Close()
			return err
		}
		want := hashAt(timeline, row.Provider, row.Observed, 0)
		if row.AccountHash == want {
			continue
		}
		row.AccountHash = want
		if used.Valid {
			v := used.Float64
			row.Used = &v
		}
		if remaining.Valid {
			v := remaining.Float64
			row.Remaining = &v
		}
		if reset.Valid {
			v := reset.Int64
			row.ResetAt = &v
		}
		if duration.Valid {
			v := duration.Int64
			row.Duration = &v
		}
		updates = append(updates, row)
	}
	if err = rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()
	for _, row := range updates {
		if _, err = tx.Exec(`UPDATE quota_read SET account_hash=? WHERE provider=? AND device=? AND window_id=? AND observed=?`,
			row.AccountHash, row.Provider, row.Device, row.WindowID, row.Observed); err != nil {
			return err
		}
		if err = logHistory(tx, "quota", row); err != nil {
			return err
		}
	}
	return nil
}

type fineKey struct {
	start              int64
	agent, model, hash string
	source             string
}

func (row historyFine) key() fineKey {
	return fineKey{row.Start, row.Agent, row.Model, row.AccountHash, row.Source}
}

func (s *Store) withDesktopLedger(read func(*sql.Tx) error) error {
	path := filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")
	if _, err := os.Stat(path); os.IsNotExist(err) {
		return read(nil)
	} else if err != nil {
		return err
	}
	db, err := readDB(path)
	if err != nil {
		return err
	}
	defer db.Close()
	tx, err := db.BeginTx(context.Background(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return err
	}
	defer tx.Rollback()
	return read(tx)
}

func (s *Store) desiredFine(local *sql.Tx, recorded map[usageDayKey]Counts, rebuild bucketMap) (map[fineKey]historyFine, error) {
	epoch, err := s.historyEpoch()
	if err != nil {
		return nil, err
	}
	timeline, err := loadDeviceIdentityTimeline(s.db, s.id)
	if err != nil {
		return nil, err
	}
	orcaRule, err := s.readAntigravityOrcaRule(timeline["antigravity"])
	if err != nil {
		return nil, err
	}
	agy := newAntigravityFineProjection(s, epoch, timeline["antigravity"], orcaRule)
	rows := map[fineKey]historyFine{}
	add := func(row historyFine, date string) {
		if recorded != nil && date != "" {
			key := usageDayKey{date, row.Agent, row.Model}
			counts := recorded[key]
			counts.add(row.counts())
			recorded[key] = counts
		}
		row.Device = s.id
		if provider := windowusage.ProviderForAgent(row.Agent); provider != "antigravity" && row.Start >= epoch {
			row.AccountHash = hashAt(timeline, provider, row.Start, epoch)
		}
		key := row.key()
		if old, ok := rows[key]; ok {
			row.Input += old.Input
			row.Output += old.Output
			row.CacheRead += old.CacheRead
			row.CacheWrite += old.CacheWrite
			row.CostMicros += old.CostMicros
			row.UnknownCost += old.UnknownCost
			row.Events += old.Events
		}
		rows[key] = row
	}
	if local != nil {
		sessionColumns, err := columns(local, "agent_sessions")
		if err != nil {
			return nil, fmt.Errorf("desktop usage ledger: %w", err)
		}
		agySession := "''"
		active := ""
		if sessionColumns["status"] {
			active = " WHERE s.status != 'deleted'"
		}
		eventColumns, err := columns(local, "usage_events")
		if err != nil {
			return nil, fmt.Errorf("desktop usage ledger: %w", err)
		}
		unpriced := "e.cost_usd_micros IS NULL AND (e.tokens_input+e.tokens_output+e.tokens_cache_read+e.tokens_cache_write_5m+e.tokens_cache_write_1h)>0"
		if eventColumns["cost_source"] && eventColumns["tokens_reported"] && eventColumns["credits_picos"] {
			unpriced = desktopUnknownCost
		}
		fileColumns, err := columns(local, "source_files")
		if err != nil {
			return nil, fmt.Errorf("desktop usage ledger: %w", err)
		}
		agyFile := "''"
		sourceFileJoin := ""
		if eventColumns["source_file_id"] && fileColumns["id"] && fileColumns["canonical_path"] {
			sourceFileJoin = " LEFT JOIN source_files sf ON sf.id=e.source_file_id"
			agyFile = "CASE WHEN s.source_kind='antigravity_sqlite' THEN coalesce(sf.canonical_path,'') ELSE '' END"
		}
		// Swift can fall back to the session start for an undated generation.
		// The ledger records the start to the second and events to milliseconds.
		if sessionColumns["source_session_key"] && sessionColumns["session_started_at"] {
			agySession = `CASE WHEN s.source_kind='antigravity_sqlite'
				AND e.observed_epoch_ms/1000 != unixepoch(s.session_started_at) THEN coalesce(s.source_session_key,'') ELSE '' END`
		}
		queried, err := local.Query(`WITH entries AS (
			SELECT e.*, ` + agySession + ` AS agy_session, ` + agyFile + ` AS agy_file,
				coalesce(nullif(s.provider_id,''), s.source_kind) AS agent,
				coalesce(e.model_canonical,'') AS model
			FROM usage_events e JOIN agent_sessions s ON s.id=e.session_id` + sourceFileJoin + active + `)
			SELECT (observed_epoch_ms/1000/300)*300, agent, model,
			agy_session, agy_file, '', CASE WHEN agy_session!='' OR agy_file!='' THEN observed_epoch_ms ELSE 0 END,
			sum(e.tokens_input), sum(e.tokens_output), sum(e.tokens_cache_read),
			sum(e.tokens_cache_write_5m+e.tokens_cache_write_1h), sum(coalesce(e.cost_usd_micros,0)),
			sum(CASE WHEN ` + unpriced + ` THEN 1 ELSE 0 END), count(*), ''
			FROM entries e WHERE agent NOT IN ('openclaw','hermes')
			GROUP BY 1,2,3,4,5,7`)
		if err != nil {
			return nil, fmt.Errorf("desktop usage ledger: %w", err)
		}
		if err = scanFine(queried, "desktop", agy, add); err != nil {
			return nil, err
		}
	}
	priority := strings.ReplaceAll(samplePriority, "file", "s.file")
	queried, err := s.db.Query(`WITH ranked AS (
		SELECT m.minute AS start, s.file, s.id, s.day, s.agent, s.model, s.input, s.output, s.hit, s.written, s.cost, s.unknown_cost, s.events,
			row_number() OVER (PARTITION BY s.id ORDER BY `+priority+`) AS n
		FROM samples s LEFT JOIN sample_minute m ON s.file=m.file AND s.id=m.id
		WHERE (?=0 OR s.agent IN ('openclaw','hermes')) AND (s.agent='openclaw' OR m.minute IS NOT NULL)
			AND s.id NOT IN (`+groupedClawIDs+`))
		SELECT start, agent, model, CASE WHEN agent IN ('antigravity','antigravity-cli') THEN file ELSE '' END,
			CASE WHEN agent IN ('antigravity','antigravity-cli') THEN id ELSE '' END,
			CASE WHEN agent IN ('antigravity','antigravity-cli') THEN coalesce((SELECT fingerprint FROM indexed_sources WHERE file=ranked.file),'') ELSE '' END, 0,
			sum(input), sum(output), sum(hit), sum(written), sum(cost), sum(unknown_cost), sum(events), day
		FROM ranked WHERE n=1 AND start IS NOT NULL GROUP BY 1,2,3,4,5,6,day`, boolArg(local != nil))
	if err != nil {
		return nil, err
	}
	if err = scanFine(queried, "cli", agy, add); err != nil {
		return nil, err
	}
	// Select the requests and reconcile their costs before testing for a
	// timestamp. A timed completion cannot stand in for an undated winner.
	err = clawTurnUsage(s.db, "", func(r clawObservation) {
		if rebuild != nil {
			rebuild.addBucket(r.Bucket, 1)
		}
		if r.minute.Valid {
			add(historyFine{
				Start: r.minute.Int64, Agent: r.Agent, Model: r.Model, Source: "cli",
				Input: r.Input, Output: r.Output, CacheRead: r.CacheRead, CacheWrite: r.CacheWrite,
				CostMicros: r.CostMicros, UnknownCost: r.UnknownCost, Events: r.Events,
			}, r.Day)
		}
	})
	if err != nil {
		return nil, err
	}
	return rows, nil
}

func boolArg(value bool) int {
	if value {
		return 1
	}
	return 0
}

func scanFine(rows *sql.Rows, source string, agy *antigravityFineProjection, add func(historyFine, string)) error {
	defer rows.Close()
	for rows.Next() {
		var row historyFine
		var sessionOrFile, id, revision, date string
		var observedMillis int64
		if err := rows.Scan(&row.Start, &row.Agent, &row.Model, &sessionOrFile, &id, &revision, &observedMillis,
			&row.Input, &row.Output, &row.CacheRead, &row.CacheWrite, &row.CostMicros, &row.UnknownCost, &row.Events, &date); err != nil {
			return err
		}
		if windowusage.ProviderForAgent(row.Agent) == "antigravity" {
			if source == "desktop" {
				if sessionOrFile != "" || id != "" {
					row.AccountHash = agy.desktopHash(sessionOrFile, id, observedMillis)
				}
			} else if sessionOrFile != "" {
				row.AccountHash = agy.cliHash(sessionOrFile, id, revision, row.Start)
			}
		}
		row.Source = source
		add(row, date)
	}
	return rows.Err()
}

func localFine(tx *sql.Tx, deviceID string) (map[fineKey]historyFine, error) {
	rows, err := tx.Query(`SELECT start, agent, model, account_hash, source, input, output, hit, written, cost, unknown_cost, events, daily
		FROM fine_usage WHERE device=?`, deviceID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[fineKey]historyFine{}
	for rows.Next() {
		var row historyFine
		var daily int
		if err = rows.Scan(&row.Start, &row.Agent, &row.Model, &row.AccountHash, &row.Source, &row.Input, &row.Output, &row.CacheRead, &row.CacheWrite, &row.CostMicros, &row.UnknownCost, &row.Events, &daily); err != nil {
			return nil, err
		}
		row.Device = deviceID
		row.Daily = daily != 0
		out[row.key()] = row
	}
	return out, rows.Err()
}

func upsertFine(tx *sql.Tx, row historyFine) error {
	if err := writeFine(tx, row); err != nil {
		return err
	}
	return logHistory(tx, "fine", row)
}

func writeFine(tx *sql.Tx, row historyFine) error {
	daily := 0
	if row.Daily {
		daily = 1
	}
	_, err := tx.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,unknown_cost,events,daily)
		VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(device,start,agent,model,account_hash,source) DO UPDATE SET
		input=excluded.input, output=excluded.output, hit=excluded.hit, written=excluded.written,
		cost=excluded.cost, unknown_cost=excluded.unknown_cost, events=excluded.events, daily=excluded.daily`,
		row.Device, row.Start, row.Agent, row.Model, row.AccountHash, row.Source,
		row.Input, row.Output, row.CacheRead, row.CacheWrite, row.CostMicros, row.UnknownCost, row.Events, daily)
	return err
}

func deleteFine(tx *sql.Tx, row historyFine) error {
	if err := removeFine(tx, row); err != nil {
		return err
	}
	return logHistory(tx, "fine-delete", row)
}

func removeFine(tx *sql.Tx, row historyFine) error {
	_, err := tx.Exec(`DELETE FROM fine_usage WHERE device=? AND start=? AND agent=? AND model=? AND account_hash=? AND source=?`,
		row.Device, row.Start, row.Agent, row.Model, row.AccountHash, row.Source)
	return err
}

func logHistory(tx *sql.Tx, kind string, body any) error {
	raw, err := json.Marshal(body)
	if err != nil {
		return err
	}
	_, err = tx.Exec(`INSERT INTO history_log(kind, body) VALUES(?,?)`, kind, string(raw))
	return err
}

type identityPoint struct {
	device, hash, email string
	at                  int64
}

func loadDeviceIdentityTimeline(q interface {
	Query(string, ...any) (*sql.Rows, error)
}, deviceID string) (map[string][]identityPoint, error) {
	rows, err := q.Query(`SELECT provider, device, account_hash, email, observed FROM account_identity WHERE device=? ORDER BY observed`, deviceID)
	if err != nil {
		return nil, err
	}
	return scanIdentityTimeline(rows)
}

func loadIdentityTimeline(q interface {
	Query(string, ...any) (*sql.Rows, error)
}) (map[string][]identityPoint, error) {
	rows, err := q.Query(`SELECT provider, device, account_hash, email, observed FROM account_identity ORDER BY observed`)
	if err != nil {
		return nil, err
	}
	return scanIdentityTimeline(rows)
}

func scanIdentityTimeline(rows *sql.Rows) (map[string][]identityPoint, error) {
	defer rows.Close()
	out := map[string][]identityPoint{}
	for rows.Next() {
		var provider, deviceID, hash, email string
		var at int64
		if err := rows.Scan(&provider, &deviceID, &hash, &email, &at); err != nil {
			return nil, err
		}
		out[provider] = append(out[provider], identityPoint{device: deviceID, hash: hash, email: email, at: at})
	}
	return out, rows.Err()
}

func hashAt(timeline map[string][]identityPoint, provider string, minute, epoch int64) string {
	if provider == "" || (epoch > 0 && minute < epoch) {
		return ""
	}
	hash := ""
	for _, point := range timeline[provider] {
		if point.at > minute || point.hash == "" {
			continue
		}
		hash = point.hash
	}
	return hash
}

func (s *Store) historyEpoch() (int64, error) {
	value := s.setting("history.epoch", "")
	if value == "" {
		return 0, errors.New("history epoch is missing")
	}
	epoch, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		return 0, err
	}
	return epoch, nil
}

func (s *Store) signedHistory(after int64, limit int) (Envelope, error) {
	batch, err := s.historyBatch(after, limit)
	if err != nil {
		return Envelope{}, err
	}
	return s.signHistory(batch)
}

func (s *Store) signHistory(batch historyBatch) (Envelope, error) {
	if batch.Origin != s.id {
		return Envelope{}, errors.New("cannot sign another origin's history")
	}
	if _, err := batch.mutations(); err != nil {
		return Envelope{}, err
	}
	data, err := json.Marshal(batch)
	if err != nil {
		return Envelope{}, err
	}
	env := Envelope{Data: data, Signature: ed25519.Sign(s.key, data)}
	// Old readers interpret any short page as EOF, so never truncate this response.
	if body, err := json.Marshal(env); err != nil || len(body)+1 > maxHistoryBytes {
		return Envelope{}, errors.New("oversized history page")
	}
	return env, nil
}

func (s *Store) localHistoryPage(after int64, limit int) (Envelope, int64, error) {
	batch, err := s.historyBatch(after, limit)
	if err != nil {
		return Envelope{}, after, err
	}
	size := 0
	for i, op := range batch.Ops {
		size += len(op.Body) + 128
		if size > 1<<20 {
			if i == 0 {
				return Envelope{}, after, errors.New("oversized history record")
			}
			batch.Ops = batch.Ops[:i]
			break
		}
	}
	env, err := s.signHistory(batch)
	return env, after + int64(len(batch.Ops)), err
}

func (s *Store) historyBatch(after int64, limit int) (historyBatch, error) {
	if after < 0 {
		return historyBatch{}, errors.New("invalid history cursor")
	}
	if limit <= 0 || limit > historyPage {
		limit = historyPage
	}
	rows, err := s.db.Query(`SELECT seq, kind, body FROM history_log WHERE seq>? ORDER BY seq LIMIT ?`, after, limit)
	if err != nil {
		return historyBatch{}, err
	}
	defer rows.Close()
	batch := historyBatch{Protocol: historyProtocol, Origin: s.id, Ops: []historyOp{}}
	for rows.Next() {
		var op historyOp
		var body string
		if err = rows.Scan(&op.Seq, &op.Kind, &body); err != nil {
			return historyBatch{}, err
		}
		if op.Seq != after+1 {
			return historyBatch{}, errors.New("non-contiguous local history")
		}
		after = op.Seq
		op.Body = json.RawMessage(body)
		batch.Ops = append(batch.Ops, op)
	}
	return batch, rows.Err()
}

func (s *Store) windowsCommand(args []string, details bool) error {
	fs := flag.NewFlagSet("windows", flag.ContinueOnError)
	from := fs.String("from", "", "first instant or day")
	to := fs.String("to", "", "last instant or day")
	deviceID := fs.String("device", "", "device id")
	model := fs.String("model", "", "model id")
	provider := fs.String("provider", "", "provider id")
	asJSON := fs.Bool("json", false, "JSON output")
	if err := fs.Parse(args); err != nil || fs.NArg() != 0 {
		return errors.New("invalid windows arguments")
	}
	filter, err := parseWindowFilter(*from, *to, *deviceID, *model, *provider)
	if err != nil {
		return err
	}
	filter.details = details
	report, err := s.windowReport(filter)
	if err != nil {
		return err
	}
	if *asJSON || details {
		return printJSON(report)
	}
	for _, account := range report.Accounts {
		fmt.Printf("%s · %s  %d tokens\n", account.Provider, account.Label, account.Tokens)
		for _, window := range account.Windows {
			fmt.Printf("  %s", window.Label)
			if window.OfficialUsed != nil {
				fmt.Printf("  官方已用 %.0f%%", *window.OfficialUsed)
			}
			if !window.reviewedThrough.IsZero() {
				fmt.Printf("  读数待复核（上次可信读数 %s）", window.ReadingAt)
			}
			if window.FullTokens != nil {
				fmt.Printf("  整窗约 %d", *window.FullTokens)
			}
			if window.FullCostMicros != nil {
				fmt.Printf("  API 等值约 $%.2f", float64(*window.FullCostMicros)/1e6)
			}
			if window.RemainTokens != nil {
				fmt.Printf("  可用约 %d tokens", *window.RemainTokens)
			}
			if window.RemainCostMicros != nil {
				fmt.Printf("  可用 API 等值约 $%.2f", float64(*window.RemainCostMicros)/1e6)
			}
			if c := window.EstimateContext; c != nil {
				switch c.Kind {
				case windowusage.EstimateCurrent:
					if len(c.Issues) != 0 && c.Through != "" {
						fmt.Printf("  估值依据 %s – %s", c.From, c.Through)
					}
				case windowusage.EstimateHistorical:
					fmt.Printf("  历史估算 %s – %s", c.From, c.Through)
				case windowusage.EstimateReading:
					fmt.Printf("  历史读数 %s", c.Previous.At.Format(time.RFC3339))
					if c.Previous.RemainingPercent != nil {
						fmt.Printf("  剩余 %.0f%%", *c.Previous.RemainingPercent)
					}
				}
				for _, issue := range c.Issues {
					fmt.Printf("  %s", windowIssueLabel(issue))
				}
			}
			if value := window.Valuation; value != nil && value.SegmentComparison != nil {
				fmt.Printf("  较上个可信完整段 %+.1f%%", value.SegmentComparison.DeltaPercent)
			}
			fmt.Println()
		}
	}
	if report.Note != "" {
		fmt.Println(report.Note)
	}
	return nil
}

func windowIssueLabel(issue windowusage.Issue) string {
	switch issue {
	case windowusage.IssueSyncGap:
		return "同步不全"
	case windowusage.IssueScanFailed:
		return "来源扫描失败"
	case windowusage.IssueDayBoundary:
		return "记账日边界不明"
	case windowusage.IssueBucketBoundary:
		return "分段边缘有未能归属的五分钟用量"
	case windowusage.IssueUnassigned:
		return "账号归属不明"
	case windowusage.IssueMissingPrice:
		return "缺价"
	case windowusage.IssueMissingUsage:
		return "缺用量"
	case windowusage.IssueMultiStep:
		return "一次读数跨多段"
	case windowusage.IssueReadingConflict:
		return "额度待核对"
	default:
		return "用量待核对"
	}
}

func parseWindowFilter(from, to, deviceID, model, provider string) (windowFilter, error) {
	var filter windowFilter
	var err error
	if filter.from, filter.hasFrom, filter.subDay, err = parseWindowBound(from, false); err != nil {
		return filter, err
	}
	toTime, hasTo, subDay, err := parseWindowBound(to, true)
	if err != nil {
		return filter, err
	}
	filter.to, filter.hasTo = toTime, hasTo
	if filter.hasFrom && !filter.subDay {
		filter.fromDay = from
	}
	if filter.hasTo && !subDay {
		filter.toDay = to
	}
	filter.subDay = filter.subDay || subDay
	if deviceID != "" && !device.ValidID(deviceID) && deviceID != "local" {
		return filter, errors.New("invalid device")
	}
	filter.device, filter.model, filter.provider = deviceID, model, provider
	return filter, nil
}

func parseWindowBound(value string, end bool) (time.Time, bool, bool, error) {
	if value == "" {
		return time.Time{}, false, false, nil
	}
	if day, err := time.ParseInLocation(time.DateOnly, value, time.Local); err == nil {
		if end {
			return day.AddDate(0, 0, 1), true, false, nil
		}
		return day, true, false, nil
	}
	instant, err := time.Parse(time.RFC3339, value)
	if err != nil {
		return time.Time{}, false, false, errors.New("invalid window time")
	}
	return instant, true, true, nil
}

func withWindowCounts(usage windowusage.Usage, counts Counts) windowusage.Usage {
	usage.Tokens, usage.CostMicros, usage.UnknownCost = counts.tokens(), counts.CostMicros, counts.UnknownCost
	usage.Input, usage.Output = counts.Input, counts.Output
	usage.CacheRead, usage.CacheWrite = counts.CacheRead, counts.CacheWrite
	return usage
}

// Older fine_usage rows acquired unknown_cost=0 on migration. Only a
// reconciled local desktop projection can attest to a user-priced zero.
func (f fineObservation) localPricedZero(local string, book catalog, custom map[string]customRate) bool {
	if f.Device != local || f.Source != "desktop" || f.Events <= 0 || f.UnknownCost != 0 || f.CostMicros != 0 ||
		f.day == nil || !f.day.proven || f.day.partial || f.day.ambiguous || len(custom) == 0 {
		return false
	}
	entry, ok := customRateForModel(f.Model, custom)
	if !ok {
		return false
	}
	quoted, ok := book.quote(f.Model, custom)
	if !ok {
		return false
	}
	free := func(n int64, price *float64) bool { return n == 0 || price != nil && *price == 0 }
	return free(f.Input, quoted.InputPerMTok) && free(f.Output, quoted.OutputPerMTok) &&
		free(f.CacheRead, quoted.CacheReadPerMTok) && free(f.CacheWrite, quoted.CacheWrite5mPerMTok) &&
		free(f.CacheWrite, entry.CacheWrite1hPerMTok)
}

func (s *Store) windowReport(filter windowFilter) (windowReport, error) {
	ctx := context.Background()
	tx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return windowReport{}, err
	}
	defer tx.Rollback()
	report, err := s.windowReportTx(ctx, tx, filter)
	if err != nil {
		return windowReport{}, err
	}
	if err := tx.Commit(); err != nil {
		return windowReport{}, err
	}
	return report, nil
}

func (s *Store) windowReportTx(ctx context.Context, tx *sql.Tx, filter windowFilter) (windowReport, error) {
	names := map[string]string{}
	sources, err := s.usageSources(ctx, tx, "")
	if err != nil {
		return windowReport{}, err
	}
	hostname, _ := os.Hostname()
	names[s.id] = s.setting("name", hostname)
	for _, source := range sources {
		if source.Name != "" {
			names[source.Origin] = source.Name
		}
	}
	if names[s.id] == "" {
		names[s.id] = "本机"
	}
	aliases := map[string]string{}
	for _, provider := range []string{"codex", "claude-code", "grok"} {
		alias := s.account(provider)
		if alias != "" && alias != s.id {
			aliases[s.id+"\x00"+provider] = alias
		}
	}
	timeline, err := loadIdentityTimeline(tx)
	if err != nil {
		return windowReport{}, err
	}
	codexMigrated, err := loadConfirmedCodexMigrations(ctx, tx)
	if err != nil {
		return windowReport{}, err
	}
	effectiveTimeline := timeline
	if len(codexMigrated) > 0 && len(timeline["codex"]) > 0 {
		effectiveTimeline = make(map[string][]identityPoint, len(timeline))
		for k, v := range timeline {
			effectiveTimeline[k] = v
		}
		effectiveTimeline["codex"] = filterSupersededCodexTimeline(timeline["codex"], codexMigrated)
	}
	var agyHistory antigravityHistory
	if filter.provider == "" || filter.provider == "antigravity" {
		agyHistory, err = s.readAntigravityHistory(timeline["antigravity"])
		if err != nil {
			return windowReport{}, err
		}
	}
	emails := map[string]string{}
	localEmails := map[string]string{}
	for provider, points := range timeline {
		for _, point := range points {
			if point.email == "" {
				continue
			}
			if point.hash != "" {
				emails[provider+"\x00"+point.hash] = point.email
			} else if point.device == s.id && provider != "antigravity" {
				localEmails[provider] = point.email
			}
		}
	}
	rows, err := tx.QueryContext(ctx, `SELECT provider, account_hash, alias, device, window_id, label, observed,
		used_percent, remaining_percent, reset_at, duration_sec, balance, balance_unit FROM quota_read`)
	if err != nil {
		return windowReport{}, err
	}
	var readings []windowusage.Reading
	for rows.Next() {
		var row historyQuota
		var used, remaining sql.NullFloat64
		var reset, duration sql.NullInt64
		if err = rows.Scan(&row.Provider, &row.AccountHash, &row.Alias, &row.Device, &row.WindowID, &row.Label, &row.Observed,
			&used, &remaining, &reset, &duration, &row.Balance, &row.BalanceUnit); err != nil {
			rows.Close()
			return windowReport{}, err
		}
		at := time.Unix(row.Observed, 0).UTC()
		if row.Provider == "antigravity" {
			row.AccountHash, row.Alias = agyHistory.readingHash(row.Device, row.AccountHash, at), ""
		} else if row.Alias != "" && row.AccountHash == "" {
			aliases[row.Device+"\x00"+row.Provider] = row.Alias
		}
		reading := windowusage.Reading{
			Provider: row.Provider, Device: row.Device, Name: names[row.Device], AccountHash: row.AccountHash,
			Alias: row.Alias, Email: emails[row.Provider+"\x00"+row.AccountHash], WindowID: row.WindowID, Label: row.Label,
			At: at, HasPercent: used.Valid || remaining.Valid,
			Balance: row.Balance, BalanceUnit: row.BalanceUnit,
		}
		if row.AccountHash == "" && row.Device == s.id {
			reading.Email = localEmails[row.Provider]
		}
		if used.Valid {
			reading.Used = used.Float64
		}
		if remaining.Valid {
			reading.Remaining = remaining.Float64
		}
		if used.Valid && !remaining.Valid {
			reading.Remaining = 100 - reading.Used
		}
		if remaining.Valid && !used.Valid {
			reading.Used = 100 - reading.Remaining
		}
		if reset.Valid {
			reading.ResetAt = time.Unix(reset.Int64, 0).UTC()
		}
		if duration.Valid {
			reading.Duration = time.Duration(duration.Int64) * time.Second
		}
		readings = append(readings, reading)
	}
	if err = rows.Err(); err != nil {
		rows.Close()
		return windowReport{}, err
	}
	rows.Close()
	markIdentityConflicts(readings, effectiveTimeline)
	var segment, totals, plannerHistory []windowusage.Usage
	providerHistory := map[string][]windowusage.Usage{}
	priceBook, priceErr := prices(s.home)
	custom := customRates(s.home)
	desktopCustom := desktopRates(custom)
	partial := false
	knownSources := make(map[string]bool, len(sources))
	filter.verifiedHistory = map[string]bool{s.id: true}
	deviceID := filter.device
	if deviceID == "local" {
		deviceID = s.id
	}
	for _, source := range sources {
		c, err := source.coverage(ctx, tx, nil)
		if err != nil {
			return windowReport{}, err
		}
		device := source.Origin
		knownSources[device] = true
		if source.UsageProjection != nil && !c.behind {
			filter.verifiedHistory[device] = true
		}
		issues, err := s.windowCoverageIssues(ctx, tx, c)
		if err != nil {
			return windowReport{}, err
		}
		filter.missingUsage = append(filter.missingUsage, issues...)
		if deviceID == "" || deviceID == device {
			partial = partial || c.partial
		}
		var split map[*usageDay]bool
		if !filter.subDay && !filter.viewerQuotas {
			split = c.accountSplits(filter.fromDay, filter.toDay)
		}
		for _, f := range c.rows {
			if c.superseded(f) {
				continue
			}
			row := f.historyFine
			start := time.Unix(row.Start, 0).UTC()
			calendar := f.day == nil || !f.day.calendarOnly
			provider := windowusage.ProviderForAgent(row.Agent)
			if provider == "" {
				provider = row.Agent
			}
			if provider == "antigravity" {
				row.AccountHash = agyHistory.usageHash(row.Device, row.AccountHash, start.Add(5*time.Minute))
			}
			usage := withWindowCounts(windowusage.Usage{
				Provider: provider, Device: row.Device, Name: names[row.Device], AccountHash: row.AccountHash,
				Alias: aliases[row.Device+"\x00"+provider], Agent: row.Agent, Model: row.Model,
				Start: start, AccountingDay: f.date(),
			}, row.counts())
			allUnpriced := row.UnknownCost > 0 && row.UnknownCost == row.Events
			if priceErr == nil && row.CostMicros == 0 && (allUnpriced || row.UnknownCost == 0 && usage.Tokens > 0) {
				counts := Counts{Input: row.Input, Output: row.Output, CacheRead: row.CacheRead, CacheWrite: row.CacheWrite}
				if cost, ok := priceBook.estimateUnpricedBucket(row.Model, counts); ok {
					usage.PricedZero = cost == 0 && usage.Tokens > 0
					if allUnpriced {
						usage.CostMicros, usage.UnknownCost = cost, 0
					}
				}
				if !usage.PricedZero && !allUnpriced && !c.behind {
					usage.PricedZero = f.localPricedZero(s.id, priceBook, desktopCustom)
				}
			}
			segment = append(segment, usage)
			if calendar && filter.viewerProviderModels && provider == filter.provider {
				plannerHistory = append(plannerHistory, usage)
			}
			if calendar && filter.details && defaultPlanModels[provider] != nil {
				providerHistory[provider] = append(providerHistory[provider], usage)
			}
			if split[f.day] {
				// Reconcile the reported amounts, independently of segment estimates.
				usage.CostMicros, usage.UnknownCost = row.CostMicros, row.UnknownCost
			}
			if (calendar || filter.subDay || split[f.day]) && usageMatches(usage, filter, deviceID, f.first, f.last, start) {
				totals = append(totals, usage)
			}
		}
		for _, d := range c.days {
			bucket := d.Bucket
			bucket.Counts = d.calendarRemainder()
			provider := windowusage.ProviderForAgent(bucket.Agent)
			if provider == "" {
				provider = bucket.Agent
			}
			if filter.subDay {
				if d.ambiguous {
					partial = true
					continue
				}
				bucket.Counts = d.remainder
			}
			if bucket.Counts.fineFields() == (Counts{}) {
				continue
			}
			if filter.viewerPlanner && provider != filter.provider {
				continue
			}
			if filter.viewerQuotas && !filter.viewerProviderModels && provider != "antigravity" {
				continue
			}
			start, end := d.start, d.end
			if !d.bounded || filter.subDay {
				partial = true
			}
			usage := withWindowCounts(windowusage.Usage{
				Provider: provider, Device: device, Name: names[device], Alias: aliases[device+"\x00"+provider],
				Agent: bucket.Agent, Model: bucket.Model, Start: start, AccountingDay: bucket.Day, Daily: true,
			}, bucket.Counts)
			if provider == "antigravity" {
				usage.AccountHash = agyHistory.usageHash(device, "", end)
			}
			if filter.viewerProviderModels {
				plannerHistory = append(plannerHistory, usage)
				continue
			}
			if filter.viewerPlanner {
				continue
			}
			if filter.details && defaultPlanModels[provider] != nil {
				providerHistory[provider] = append(providerHistory[provider], usage)
			}
			if split[d] {
				if d.remainder.fineFields() == (Counts{}) {
					continue
				}
				usage = withWindowCounts(usage, d.remainder)
			}
			if !usageMatches(usage, filter, deviceID, bucket.Day, bucket.Day, end) {
				continue
			}
			totals = append(totals, usage)
		}
	}
	for _, reading := range readings {
		if reading.Device != "" && !knownSources[reading.Device] {
			filter.missingUsage = append(filter.missingUsage, windowusage.UsageIssue{Kind: windowusage.IssueSyncGap, Device: reading.Device})
			knownSources[reading.Device] = true
		}
	}
	note := ""
	if partial {
		note = "部分来源缺少记账日边界或分时数据与日汇总不一致，统计可能不完整。"
	}
	now := time.Now()
	labels := readWindowLabels(s.home)
	if filter.viewerQuotas {
		codexConflicts := map[string]bool{}
		for _, r := range readings {
			if r.Provider == "codex" && r.IdentityConflict && r.Device != "" {
				codexConflicts[r.Device] = true
			}
		}
		codexIdentities := map[string]map[string]bool{}
		for _, point := range effectiveTimeline["codex"] {
			if point.device == "" || point.hash == "" {
				continue
			}
			if codexIdentities[point.device] == nil {
				codexIdentities[point.device] = map[string]bool{}
			}
			codexIdentities[point.device][point.hash] = true
		}
		report := windowReport{
			Note: note,
			viewerReadings: slices.DeleteFunc(slices.Clone(readings), func(r windowusage.Reading) bool {
				return r.IdentityConflict
			}),
			viewerCodexConflictDevices: codexConflicts,
			viewerCodexIdentityHashes:  codexIdentities,
		}
		readings = publishedAntigravityReadings(readings, report.viewerReadings, filter.viewerAGY)
		readings = publishedCodexReadings(readings, report.viewerReadings, filter.viewerCodex)
		var planner *quotaPlannerCatalog
		var plans map[string]tokenPlan
		if filter.viewerSavedPlans {
			plans = s.activeTokenPlans()
		}
		if filter.viewerPlanner || len(plans) > 0 {
			planner = s.plannerCatalog(priceBook, custom, plans)
		}
		if filter.viewerProviderModels {
			report.viewerModels = planner.viewerModels(now, filter.provider, filter.viewerWindow, plannerHistory)
			planner = nil
		}
		for _, item := range windowusage.Assign(now, readings, segment, totals, labels, filter.missingUsage...) {
			if view, ok := windowAccountView(item, readings, names, labels, true, filter, planner); ok {
				if filter.viewerPlanner && item.Provider == "codex" && planner != nil && filter.viewerWindow != "" &&
					!slices.ContainsFunc(view.Windows, func(w windowView) bool { return w.ID == filter.viewerWindow }) {
					models := codexFallbackPlannerModels(item, readings, segment, filter.viewerWindow, now)
					view.viewerPlannerModels = planner.poolModels(item, filter.viewerWindow, models)
				}
				report.Groups = append(report.Groups, view)
			}
		}
		return report, nil
	}
	accounts := windowusage.Current(now, readings, segment, totals, filter.missingUsage...)
	grouped := windowusage.Assign(now, readings, segment, totals, labels, filter.missingUsage...)
	var planner *quotaPlannerCatalog
	if filter.details {
		planner = s.plannerCatalog(priceBook, custom, s.activeTokenPlans())
	}
	report := windowReport{LocalDevice: s.id, Accounts: []windowAccount{}, Groups: []windowAccount{}, Models: []windowModel{}, Note: note}
	for _, item := range accounts {
		if view, ok := windowAccountView(item, readings, names, nil, false, filter, nil); ok {
			report.Accounts = append(report.Accounts, view)
		}
	}
	for _, item := range grouped {
		if view, ok := windowAccountView(item, readings, names, labels, true, filter, planner); ok {
			report.Groups = append(report.Groups, view)
		}
	}
	if planner != nil {
		for _, provider := range planningProviders() {
			if (filter.provider != "" && provider != filter.provider) || slices.ContainsFunc(report.Groups, func(group windowAccount) bool {
				return group.Provider == provider && slices.ContainsFunc(group.Windows, func(window windowView) bool {
					return windowCurrent(window, now)
				})
			}) {
				continue
			}
			models := planner.viewerModels(now, provider, "", providerHistory[provider])
			plan := planner.plans[provider].result("", tokenPlanScope{Models: models})
			report.ProviderPlans = append(report.ProviderPlans, windowProviderPlan{Provider: provider, Models: models, ModelPlan: plan})
		}
	}
	type modelKey struct{ device, model string }
	combined := map[modelKey]windowModel{}
	var unknownCost int64
	for _, usage := range totals {
		if filter.provider != "" && usage.Provider != filter.provider {
			continue
		}
		unknownCost += usage.UnknownCost
		key := modelKey{usage.Device, usage.Model}
		row := combined[key]
		row.Model, row.DeviceID, row.DeviceName = usage.Model, usage.Device, displayName(names, usage.Device)
		row.Provider = usage.Provider
		row.Tokens += usage.Tokens
		row.CostMicros += usage.CostMicros
		row.Daily = row.Daily || usage.Daily
		combined[key] = row
	}
	if unknownCost > 0 {
		report.Note += fmt.Sprintf("本次统计范围内尚有 %d 笔用量未计价，合计费用仅包含已计价部分。", unknownCost)
	}
	for _, row := range combined {
		report.Models = append(report.Models, row)
	}
	sort.Slice(report.Models, func(i, j int) bool {
		if report.Models[i].Tokens != report.Models[j].Tokens {
			return report.Models[i].Tokens > report.Models[j].Tokens
		}
		return report.Models[i].DeviceID+report.Models[i].Model < report.Models[j].DeviceID+report.Models[j].Model
	})
	if priceErr == nil {
		seen := map[string]bool{}
		for _, model := range report.Models {
			if model.Model == "" || seen[model.Model] {
				continue
			}
			seen[model.Model] = true
			rate, ok := priceBook.quote(model.Model, custom)
			if !ok {
				continue
			}
			report.Prices = append(report.Prices, rate.windowPrice(model.Model))
		}
	}
	return report, nil
}

func windowAccountView(item windowusage.Account, readings []windowusage.Reading, names, labels map[string]string, grouped bool, filter windowFilter, planner *quotaPlannerCatalog) (windowAccount, bool) {
	if filter.provider != "" && item.Provider != filter.provider {
		return windowAccount{}, false
	}
	view := windowAccount{
		Provider: item.Provider, Label: item.Label, Hash: item.Hash, Tokens: item.Tokens, CostMicros: item.CostMicros,
		Input: item.Input, Output: item.Output, CacheRead: item.CacheRead, CacheWrite: item.CacheWrite,
		Devices: []windowDevice{}, Windows: []windowView{},
	}
	if filter.viewerQuotas && item.HasUsage {
		view.viewerUsage = &viewerQuotaUsage{Tokens: item.Tokens, CostMicros: item.CostMicros, UnknownCost: item.UnknownCost}
	}
	if grouped {
		for _, link := range item.Links {
			view.Devices = append(view.Devices, windowDevice{ID: link.ID, Name: link.Name, Account: labels[item.Provider+"\x00"+link.ID]})
		}
	} else {
		seen := map[string]bool{}
		for _, reading := range readings {
			if reading.Provider == item.Provider && reading.AccountHash == item.Hash && reading.AccountHash != "" && !seen[reading.Device] {
				seen[reading.Device] = true
				view.Devices = append(view.Devices, windowDevice{ID: reading.Device, Name: displayName(names, reading.Device)})
			}
		}
		if len(view.Devices) == 0 {
			for _, name := range item.Devices {
				view.Devices = append(view.Devices, windowDevice{Name: name})
			}
		}
	}
	for _, window := range item.Windows {
		// The page estimates the open window only. Closed segments stay in
		// Project for the library tests and are not a second card.
		if window.Closed {
			continue
		}
		row := windowView{
			ID: window.ID, Label: window.Label, TimeProgress: window.TimeProgress, OfficialUsed: window.OfficialUsed,
			ObservedSpan: window.ObservedSpan, PartialStart: window.PartialStart, Tokens: window.Tokens, CostMicros: window.CostMicros,
			FullTokens: window.FullTokens, FullCostMicros: window.FullCostMicros, RemainTokens: window.RemainTokens,
			RemainCostMicros: window.RemainCostMicros, RemainingPercent: window.RemainingPercent, Conflict: window.Conflict,
			Incomplete: window.Incomplete, ReadingAt: window.ReadingAt.UTC().Format(time.RFC3339),
			Valuation: window.Valuation, EstimateContext: window.EstimateContext,
			WorthMedianMicros: window.WorthMedianMicros, WorthMeanMicros: window.WorthMeanMicros, WorthSlices: window.WorthSlices, WorthSpent: window.WorthSpent,
			reviewedThrough: window.ReviewedThrough, Coalesced: window.Coalesced,
		}
		if row.EstimateContext != nil && row.EstimateContext.Kind == windowusage.EstimateFirst && filter.incompleteHistory(item, window) {
			row.EstimateContext = &windowusage.EstimateContext{Kind: windowusage.EstimateUnavailable}
		}
		if !window.ResetAt.IsZero() {
			row.ResetAt = window.ResetAt.UTC().Format(time.RFC3339)
		}
		if grouped && (filter.details || filter.viewerQuotas) {
			row.Basis = window.Basis
			row.RecordedUsage = window.RecordedUsage
			if planner != nil {
				row.PlannerModels = planner.models(item, window)
				pool := windowusage.AntigravityWindowPool(window.ID)
				if item.Provider == "antigravity" && pool == "" {
					pool = "other"
				}
				var budget *int64
				if window.Valuation != nil {
					budget = window.Valuation.FullCostMicros
				}
				plan := planner.plans[item.Provider]
				if !slices.ContainsFunc(plan.Entries, func(entry tokenPlanEntry) bool {
					return item.Provider == "claude-code" && !windowusage.ModelMatchesWindow(item.Provider, window.ID, entry.ModelID)
				}) {
					row.ModelPlan = plan.result(pool, tokenPlanScope{BudgetMicros: budget, Models: row.PlannerModels})
				}
			}
		}
		view.Windows = append(view.Windows, row)
	}
	for _, balance := range item.Balances {
		row := windowAmount{Label: balance.Label, Amount: balance.Amount, Unit: balance.Unit}
		if grouped && (filter.details || filter.viewerQuotas) {
			row.IsCredit = balance.IsCredit
			row.ReadingAt = balance.At.UTC().Format(time.RFC3339)
			row.Valuation = balance.Valuation
			if balance.IsCredit && planner != nil {
				row.PlannerModels = planner.poolModels(item, "", balance.Models)
				var budget *int64
				if balance.Valuation != nil {
					budget = balance.Valuation.CostMicros
				}
				row.ModelPlan = planner.plans[item.Provider].result("", tokenPlanScope{BudgetMicros: budget, Models: row.PlannerModels})
			}
		}
		view.Balances = append(view.Balances, row)
	}
	return view, true
}

func windowCurrent(window windowView, now time.Time) bool {
	if window.ResetAt == "" {
		return true
	}
	resetAt, err := time.Parse(time.RFC3339Nano, window.ResetAt)
	return err != nil || resetAt.After(now)
}

func readWindowLabels(home string) map[string]string {
	data, err := os.ReadFile(filepath.Join(home, ".token-meter", "window-accounts.json"))
	if err != nil {
		return nil
	}
	var file struct {
		DeviceAccounts map[string]map[string]string `json:"deviceAccounts"`
	}
	if json.Unmarshal(data, &file) != nil {
		return nil
	}
	labels := map[string]string{}
	for provider, devices := range file.DeviceAccounts {
		provider = strings.TrimSpace(provider)
		if provider == "" || len(provider) > 64 || strings.ContainsAny(provider, "\r\n") {
			continue
		}
		for device, name := range devices {
			device = strings.TrimSpace(device)
			name = strings.TrimSpace(name)
			if device == "" || len(device) > 128 || name == "" || len(name) > 80 {
				continue
			}
			if strings.ContainsAny(device, "\r\n") || strings.ContainsAny(name, "\r\n") {
				continue
			}
			labels[provider+"\x00"+device] = name
		}
	}
	if len(labels) == 0 {
		return nil
	}
	return labels
}

func usageMatches(usage windowusage.Usage, filter windowFilter, deviceID, first, last string, end time.Time) bool {
	if filter.viewerQuotas {
		return first != "" && first == last && first == filter.viewerDay
	}
	if deviceID != "" && usage.Device != deviceID {
		return false
	}
	if filter.model != "" && usage.Model != filter.model {
		return false
	}
	if filter.provider != "" && usage.Provider != filter.provider {
		return false
	}
	if !datesWithin(first, last, filter.fromDay, filter.toDay) {
		return false
	}
	if filter.fromDay == "" && filter.hasFrom && usage.Start.Before(filter.from) {
		return false
	}
	if filter.toDay != "" || !filter.hasTo {
		return true
	}
	if usage.Daily {
		return !end.After(filter.to)
	}
	return usage.Start.Before(filter.to)
}

func displayName(names map[string]string, id string) string {
	if name := names[id]; name != "" {
		return name
	}
	if id == "" {
		return "本机"
	}
	return id
}
