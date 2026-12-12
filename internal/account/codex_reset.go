package account

import (
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

type CodexResetResult struct {
	Status   string `json:"status"`
	Message  string `json:"message"`
	Consumed bool   `json:"-"`
}

func resetResult(status string) CodexResetResult {
	messages := map[string]string{
		"disabled": "自动使用已关闭", "paused": "已暂停自动使用", "waiting": "等待重置卡进入到期前 1 小时",
		"checking": "正在检查重置卡", "needsLogin": "需要有效的本机 Codex 登录状态", "missingDetails": "无法取得卡片明细，请更新 Codex CLI",
		"succeeded": "已自动使用重置卡", "nothingToReset": "当前用量暂时无需重置", "noCredit": "目标重置卡已不可用",
		"uncertain": "使用结果待确认，将核对同一次请求", "unavailable": "暂时无法检查，请确认网络与登录状态", "unsupportedCLI": "请更新 Codex CLI，当前版本不支持指定重置卡",
	}
	return CodexResetResult{Status: status, Message: messages[status]}
}
func quotaHash(raw json.RawMessage) string {
	// Match the sorted JSON fingerprint already stored by the desktop journal.
	var data map[string]any
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	_ = dec.Decode(&data)
	filtered := map[string]any{}
	for _, k := range []string{"primary", "secondary", "rateLimitReachedType"} {
		if value, ok := data[k]; ok {
			filtered[k] = value
		}
	}
	b, _ := json.Marshal(filtered)
	return accountHash(b)
}
func resetUUID() string {
	id := [16]byte{}
	rand.Read(id[:])
	id[6] = id[6]&0x0f | 0x40
	id[8] = id[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", id[:4], id[4:6], id[6:8], id[8:10], id[10:])
}

type codexResetClaim struct {
	account, credit, owner, key string
}

const manualOwner = "manual:"
const unsubmittedAuto = "auto:unsubmitted"

func claimCodex(ctx context.Context, db *sql.DB, identity, credit, quota string, now time.Time, check ...func() error) (*codexResetClaim, error) {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	target := resetTarget{account: identity, credit: accountHash([]byte(credit)), quota: quota, mode: automaticReset}
	claim, _, err := claimResetTx(ctx, tx, target, "", resetUUID(), now)
	if err != nil || claim == nil {
		return nil, err
	}
	for _, verify := range check {
		if err = verify(); err != nil {
			return nil, err
		}
	}
	if err = tx.Commit(); err != nil {
		return nil, err
	}
	return claim, nil
}

func pendingRedemption(ctx context.Context, tx *sql.Tx, account, legacy, retryCredit string) (bool, error) {
	// Only an automatic retry of the same automatic attempt can reuse its key.
	// An expired lease never proves that a pending request was unsent.
	var blocked bool
	err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM codex_reset_redemptions
		WHERE account_hash IN (?,?) AND state='pending' AND owner<>? AND (owner LIKE ? OR ?='' OR credit_hash<>?))`,
		account, legacy, unsubmittedAuto, manualOwner+"%", retryCredit, retryCredit).Scan(&blocked)
	return blocked, err
}

func claimResetTx(ctx context.Context, tx *sql.Tx, target resetTarget, legacy, owner string, now time.Time) (*codexResetClaim, string, error) {
	var retryCredit, except string
	if target.mode == automaticReset {
		retryCredit = target.credit
	} else {
		except = strings.TrimPrefix(owner, manualOwner)
	}
	exists, err := hasResetOperations(ctx, tx)
	if err != nil {
		return nil, "", err
	}
	if exists {
		op, err := activeOperation(ctx, tx, "", target.account, except, now.Unix())
		if err != nil || op.state != "" {
			return nil, "quotaChanged", err
		}
	}
	blocked, err := pendingRedemption(ctx, tx, target.account, legacy, retryCredit)
	if err != nil || blocked {
		return nil, "quotaChanged", err
	}
	var state, oldKey, oldQuota, oldOwner string
	var lease, updated float64
	err = tx.QueryRowContext(ctx, `SELECT state, idempotency_key, quota_hash, owner, lease_until, updated_at
		FROM codex_reset_redemptions WHERE account_hash IN (?,?) AND credit_hash=?
		ORDER BY account_hash=? DESC LIMIT 1`, target.account, legacy, target.credit, target.account).Scan(&state, &oldKey, &oldQuota, &oldOwner, &lease, &updated)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, "", err
	}
	t := float64(now.UnixNano()) / 1e9
	switch {
	case state == "succeeded" || state == "noCredit":
		return nil, "noCredit", nil
	case state == "nothingToReset" && oldQuota == target.quota:
		return nil, "nothingToReset", nil
	case lease > t || (state != "" && oldOwner != unsubmittedAuto && updated+60 > t):
		return nil, "quotaChanged", nil
	}
	key := oldKey
	if state != "pending" || key == "" {
		key = resetUUID()
	}
	if exists {
		if err = expireSelections(ctx, tx, target.account, now.Unix()); err != nil {
			return nil, "", err
		}
		// A later confirmation must not survive another claim, even when
		// that claim completes and its readings refresh before it arrives.
		if _, err = tx.ExecContext(ctx, `UPDATE codex_reset_operations SET state='quotaChanged', confirmation_hash=''
			WHERE account_hash=? AND state='prepared'`, target.account); err != nil {
			return nil, "", err
		}
	}
	claim := &codexResetClaim{account: target.account, credit: target.credit, owner: owner, key: key}
	_, err = tx.ExecContext(ctx, `INSERT INTO codex_reset_redemptions(account_hash,credit_hash,idempotency_key,state,quota_hash,owner,lease_until,updated_at)
		VALUES(?,?,?,'pending',?,?,?,?) ON CONFLICT(account_hash,credit_hash) DO UPDATE SET
		idempotency_key=excluded.idempotency_key,state='pending',quota_hash=excluded.quota_hash,owner=excluded.owner,lease_until=excluded.lease_until,updated_at=excluded.updated_at`, claim.account, claim.credit, key, target.quota, claim.owner, t+120, t)
	return claim, "", err
}

func redemptionState(outcome string) string {
	switch outcome {
	case "reset", "alreadyRedeemed":
		return "succeeded"
	case "nothingToReset", "noCredit":
		return outcome
	default:
		return "pending"
	}
}

func finishCodex(ctx context.Context, db interface {
	ExecContext(context.Context, string, ...any) (sql.Result, error)
}, claim *codexResetClaim, outcome string, now time.Time) error {
	state := redemptionState(outcome)
	result, err := db.ExecContext(ctx, "UPDATE codex_reset_redemptions SET state=?, lease_until=0, updated_at=? WHERE account_hash=? AND credit_hash=? AND idempotency_key=? AND owner=?", state, float64(now.UnixNano())/1e9, claim.account, claim.credit, claim.key, claim.owner)
	if err != nil {
		return err
	}
	n, err := result.RowsAffected()
	if err == nil && n != 1 {
		return errors.New("重置卡处理权已变化")
	}
	return err
}

type resetAccountClient interface {
	read(context.Context) (codexState, error)
	consume(ctx context.Context, identity, credit, key string, enabled func() bool) (string, error)
}

func runCodexReset(ctx context.Context, db *sql.DB, client resetAccountClient, allowed func() bool, clock func() time.Time) (CodexResetResult, error) {
	if !allowed() || ctx.Err() != nil {
		return resetResult("paused"), nil
	}
	state, err := client.read(ctx)
	if err != nil {
		return resetResult("unavailable"), err
	}
	if !allowed() || ctx.Err() != nil {
		return resetResult("paused"), nil
	}
	now := clock()
	if now.Sub(state.fetched).Abs() > time.Minute {
		return resetResult("unavailable"), nil
	}
	if state.identity == "" {
		return resetResult("needsLogin"), nil
	}
	cs := state.limits.ResetCredits
	if cs == nil || cs.Credits == nil {
		return resetResult("missingDetails"), nil
	}
	cards := cs.available(now, automaticReset)
	if len(cards) == 0 {
		var last, owner string
		err = db.QueryRowContext(ctx, "SELECT state,owner FROM codex_reset_redemptions WHERE account_hash=? ORDER BY updated_at DESC LIMIT 1", state.identity).Scan(&last, &owner)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return resetResult("unavailable"), err
		}
		if last == "succeeded" && !strings.HasPrefix(owner, manualOwner) {
			return resetResult("succeeded"), nil
		}
		return resetResult("waiting"), nil
	}
	selected := cards[0]
	var claim *codexResetClaim
	var busy bool
	authorize := func(latest codexState, check func() error) (string, error) {
		quota := latest.resetEvidence().Journal
		if quota == "" {
			return "", resetRejection("missingReading")
		}
		var err error
		claim, err = claimCodex(ctx, db, state.identity, selected.ID, quota, clock(), func() error {
			if !allowed() || ctx.Err() != nil {
				return context.Canceled
			}
			if !selected.eligible(clock(), automaticReset) {
				return errCodexIneligible
			}
			return check()
		})
		if err != nil {
			return "", err
		}
		if claim == nil {
			busy = true
			return "", errCodexIneligible
		}
		return claim.key, nil
	}
	var outcome string
	var reqErr error
	if p, ok := client.(interface {
		consumeSelected(context.Context, resetTarget, resetAuthorization) (string, error)
	}); ok {
		// Schema probing and the last account/card read are entirely outside
		// the journal. A crash there cannot create an ambiguous redemption.
		target := resetTarget{account: state.identity, credit: accountHash([]byte(selected.ID)), mode: automaticReset}
		outcome, reqErr = p.consumeSelected(ctx, target, authorize)
	} else {
		// A client with only consume can send as soon as it gets the key.
		var key string
		key, reqErr = authorize(state, ctx.Err)
		if reqErr == nil {
			outcome, reqErr = client.consume(ctx, state.identity, selected.ID, key, allowed)
		}
	}
	if busy {
		var existing, owner string
		err = db.QueryRowContext(ctx, "SELECT state,owner FROM codex_reset_redemptions WHERE account_hash=? AND credit_hash=?", state.identity, accountHash([]byte(selected.ID))).Scan(&existing, &owner)
		if errors.Is(err, sql.ErrNoRows) || strings.HasPrefix(owner, manualOwner) {
			return resetResult("waiting"), nil
		}
		switch existing {
		case "succeeded", "nothingToReset", "noCredit":
			return resetResult(existing), err
		}
		return resetResult("waiting"), err
	}
	if claim == nil {
		switch {
		case !allowed() || errors.Is(reqErr, context.Canceled):
			return resetResult("paused"), nil
		case errors.Is(reqErr, errCodexSchema):
			return resetResult("unsupportedCLI"), nil
		case errors.Is(reqErr, errCodexChanged):
			return resetResult("needsLogin"), nil
		case errors.Is(reqErr, errCodexIneligible):
			return resetResult("waiting"), nil
		default:
			return resetResult("unavailable"), reqErr
		}
	}
	// After the claim commits even cancellation may have lost a reply.
	saveCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 4*time.Second)
	defer cancel()
	if err = finishCodex(saveCtx, db, claim, outcome, clock()); err != nil {
		return resetResult("uncertain"), err
	}
	if redemptionState(outcome) == "pending" {
		return resetResult("uncertain"), reqErr
	}
	if outcome == "reset" || outcome == "alreadyRedeemed" {
		result := resetResult("succeeded")
		result.Consumed = true
		return result, nil
	}
	return resetResult(outcome), nil
}

// CheckCodexReset is called only by the resident CLI. A fresh provider reading,
// the original SQLite journal and a last-moment permission check govern each
// request. Optionally supply the running node's pause predicate for a custom state directory.
func CheckCodexReset(ctx context.Context, home string, permitted ...func() bool) (CodexResetResult, error) {
	return checkCodexReset(ctx, home, nil, permitted...)
}

func (r CodexResetService) CheckAutomatic(ctx context.Context) (CodexResetResult, error) {
	return checkCodexReset(ctx, r.Home, r.Node, func() bool { return r.Permission(ctx) == "" })
}

func checkCodexReset(ctx context.Context, home string, node *sql.DB, permitted ...func() bool) (CodexResetResult, error) {
	path := filepath.Join(home, ".token-meter", "tokenmeter.sqlite")
	if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
		return resetResult("disabled"), nil
	} else if err != nil {
		return resetResult("unavailable"), err
	}
	db, err := desktopResetDB(home)
	if err != nil {
		return resetResult("unavailable"), err
	}
	defer db.Close()
	var hasSettings bool
	if err := db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='settings')").Scan(&hasSettings); err != nil {
		return resetResult("unavailable"), err
	}
	if !hasSettings {
		return resetResult("disabled"), nil
	}
	enabled := func() (bool, error) {
		var value string
		err := db.QueryRowContext(ctx, "SELECT value_json FROM settings WHERE key='codex.resetCredits.autoRedeemEnabled'").Scan(&value)
		if errors.Is(err, sql.ErrNoRows) {
			return false, nil
		}
		return value == "1" || value == "true", err
	}
	on, err := enabled()
	if err != nil {
		return resetResult("unavailable"), err
	}
	if !on {
		return resetResult("disabled"), nil
	}
	allowed := func() bool {
		if ctx.Err() != nil {
			return false
		}
		if len(permitted) > 0 {
			if !permitted[0]() {
				return false
			}
		} else if _, err := os.Stat(filepath.Join(home, ".token-meter", "node", "index-paused")); !errors.Is(err, os.ErrNotExist) {
			return false
		}
		on, err := enabled()
		if err != nil || !on {
			return false
		}
		ps, err := Providers(home)
		if err != nil {
			return false
		}
		for _, p := range ps {
			if p.ID == "codex" && p.Type == "codex" && p.Enabled {
				return true
			}
		}
		return false
	}
	if !allowed() {
		return resetResult("paused"), nil
	}
	c, err := findCodex(Environment{Home: home})
	if err != nil {
		return resetResult("unavailable"), err
	}
	// The compatibility entry point has no Store handle. It may use only
	// the existing default node's selection, never a second, unpinned ledger.
	if node == nil {
		path := filepath.Join(home, ".token-meter", "node", "node.sqlite")
		node, err = sql.Open("sqlite", sqliteFile(path)+"?mode=rw&_pragma=busy_timeout(4000)&_txlock=immediate")
		if err != nil {
			return resetResult("unavailable"), err
		}
		defer node.Close()
	}
	service := CodexResetService{Home: home, Node: node}
	kind, err := service.ledgerKind(ctx, true, db)
	if err != nil {
		return resetResult("unavailable"), err
	}
	journal := db
	if kind == "node" {
		journal = node
	}
	if info := loginInfoFromAuth(filepath.Join(c.home, "auth.json")); info.hash != "" && info.legacyHash != "" && info.legacyHash != info.hash {
		if err := migrateCodexResetRedemptions(ctx, journal, info.legacyHash, info.hash); err != nil {
			return resetResult("unavailable"), err
		}
	}
	return runCodexReset(ctx, journal, c, allowed, time.Now)
}

func migrateCodexResetRedemptions(ctx context.Context, db *sql.DB, oldHash, newHash string) error {
	if oldHash == "" || newHash == "" || oldHash == newHash {
		return nil
	}
	var count int
	if err := db.QueryRowContext(ctx, "SELECT count(*) FROM codex_reset_redemptions WHERE account_hash=?", oldHash).Scan(&count); err != nil || count == 0 {
		return err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `INSERT OR IGNORE INTO codex_reset_redemptions(
		account_hash, credit_hash, idempotency_key, state, quota_hash, owner, lease_until, updated_at)
		SELECT ?, credit_hash, idempotency_key, state, quota_hash, owner, lease_until, updated_at
		FROM codex_reset_redemptions WHERE account_hash=?`, newHash, oldHash); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM codex_reset_redemptions WHERE account_hash=?", oldHash); err != nil {
		return err
	}
	return tx.Commit()
}
