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

// Only the bound executor can supply a confirmed, versioned policy.
type CodexAutoPolicy struct {
	Account, Version string
	Enabled          bool
	LeadMinutes      int
}

func (p CodexAutoPolicy) valid() bool {
	switch p.LeadMinutes {
	case 5, 10, 15, 30, 60:
		return p.Account != "" && strings.TrimSpace(p.Version) != ""
	}
	return false
}

func CodexAutoLogin(home string) (string, string) {
	hash, email := CodexLogin(home)
	if hash == "" {
		return "", ""
	}
	return hash, maskedCodexLabel(email)
}

// LegacyCodexAutoEnabled is for migration only. It never authorizes a claim.
func LegacyCodexAutoEnabled(ctx context.Context, home string) (bool, error) {
	path := filepath.Join(home, ".token-meter", "tokenmeter.sqlite")
	if _, err := os.Stat(path); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return false, nil
		}
		return false, err
	}
	db, err := sql.Open("sqlite", sqliteFile(path)+"?mode=ro&_pragma=query_only(1)&_pragma=busy_timeout(2500)")
	if err != nil {
		return false, err
	}
	defer db.Close()
	var exists bool
	if err = db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='settings')").Scan(&exists); err != nil || !exists {
		return false, err
	}
	var value string
	err = db.QueryRowContext(ctx, "SELECT value_json FROM settings WHERE key='codex.resetCredits.autoRedeemEnabled'").Scan(&value)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	return value == "1" || value == "true", err
}

type CodexResetResult struct {
	Status           string `json:"status"`
	Message          string `json:"message"`
	ExpiresAt        string `json:"expiresAt,omitempty"`
	WaitingForExpiry bool   `json:"waitingForExpiry,omitempty"`
	Consumed         bool   `json:"-"`
}

func resetResult(status string) CodexResetResult {
	messages := map[string]string{
		"disabled": "自动使用已关闭", "paused": "已暂停自动使用", "waiting": "等待下次检查",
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
	previous                    redemptionRecord
	unsent                      bool
}

type redemptionRecord struct {
	account, state, key, quota, owner string
	lease, updated                    float64
}

func (r redemptionRecord) busy(now float64) bool {
	return r.lease > now || (r.state != "" && r.owner != unsubmittedAuto && r.updated+60 > now)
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
	claim, status, err := claimResetTx(ctx, tx, target, "", resetUUID(), now)
	if err != nil {
		return nil, err
	}
	if claim == nil {
		if status == "nothingToReset" {
			return nil, resetRejection(status)
		}
		return nil, nil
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
		op, err := activeOperation(ctx, tx, "", target.account, except, now.Unix(), target.mode == automaticReset)
		if err != nil || op.state != "" {
			return nil, "quotaChanged", err
		}
	}
	blocked, err := pendingRedemption(ctx, tx, target.account, legacy, retryCredit)
	if err != nil || blocked {
		return nil, "quotaChanged", err
	}
	var old redemptionRecord
	err = tx.QueryRowContext(ctx, `SELECT account_hash, state, idempotency_key, quota_hash, owner, lease_until, updated_at
		FROM codex_reset_redemptions WHERE account_hash IN (?,?) AND credit_hash=?
		ORDER BY account_hash=? DESC LIMIT 1`, target.account, legacy, target.credit, target.account).Scan(
		&old.account, &old.state, &old.key, &old.quota, &old.owner, &old.lease, &old.updated)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, "", err
	}
	t := float64(now.UnixNano()) / 1e9
	switch {
	case old.state == "succeeded" || old.state == "noCredit":
		return nil, "noCredit", nil
	case old.state == "nothingToReset" && old.quota == target.quota:
		return nil, "nothingToReset", nil
	case old.busy(t):
		return nil, "quotaChanged", nil
	}
	key := old.key
	if old.state != "pending" || key == "" {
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
	claim := &codexResetClaim{account: target.account, credit: target.credit, owner: owner, key: key, previous: old}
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

func finishCodex(ctx context.Context, tx *sql.Tx, claim *codexResetClaim, status string, now time.Time) error {
	// A failed pre-write check cannot resolve a previous ambiguous attempt.
	// Restore exactly that row, or release just this new, provably unsent claim.
	const owned = " WHERE account_hash=? AND credit_hash=? AND idempotency_key=? AND owner=? AND state='pending'"
	var result sql.Result
	var err error
	old := claim.previous
	switch {
	case !claim.unsent:
		result, err = tx.ExecContext(ctx, "UPDATE codex_reset_redemptions SET state=?, lease_until=0, updated_at=?"+owned,
			status, float64(now.UnixNano())/1e9, claim.account, claim.credit, claim.key, claim.owner)
	case old.account == claim.account:
		result, err = tx.ExecContext(ctx, `UPDATE codex_reset_redemptions SET
			state=?, idempotency_key=?, quota_hash=?, owner=?, lease_until=?, updated_at=?`+owned,
			old.state, old.key, old.quota, old.owner, old.lease, old.updated, claim.account, claim.credit, claim.key, claim.owner)
	default:
		result, err = tx.ExecContext(ctx, "DELETE FROM codex_reset_redemptions"+owned, claim.account, claim.credit, claim.key, claim.owner)
	}
	if err != nil {
		return err
	}
	n, err := result.RowsAffected()
	if err == nil && n != 1 {
		return errors.New("重置卡处理权已变化")
	}
	return err
}

// During the initial read only a retry of a prior automatic attempt is
// possible. While waiting, any pending request precludes expiry evidence.
// After claiming, the sole pending row must still be ours.
func automaticBlocked(ctx context.Context, db *sql.DB, account, waitingCredit string, held *codexResetClaim, now time.Time) (bool, error) {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	op, err := activeOperation(ctx, tx, "", account, "", now.Unix(), true)
	if err != nil || op.state != "" {
		return true, err
	}
	rows, err := tx.QueryContext(ctx, `SELECT credit_hash, state, owner, idempotency_key, lease_until, updated_at
		FROM codex_reset_redemptions WHERE account_hash=? AND owner<>? AND
		(state='pending' OR credit_hash=?) LIMIT 2`, account, unsubmittedAuto, waitingCredit)
	if err != nil {
		return false, err
	}
	defer rows.Close()
	t := float64(now.UnixNano()) / 1e9
	var found bool
	for rows.Next() {
		var record redemptionRecord
		var credit string
		if err = rows.Scan(&credit, &record.state, &record.owner, &record.key, &record.lease, &record.updated); err != nil {
			return false, err
		}
		if found || waitingCredit != "" || strings.HasPrefix(record.owner, manualOwner) {
			return true, nil
		}
		found = true
		if held == nil {
			if record.busy(t) {
				return true, nil
			}
		} else if credit != held.credit || record.owner != held.owner || record.key != held.key || record.lease <= t {
			return true, nil
		}
	}
	return held != nil && !found, rows.Err()
}

type resetAccountClient interface {
	read(context.Context) (codexState, error)
}

type automaticExecutor struct {
	codexProgram
	source string
	policy CodexAutoPolicy
}

func (p automaticExecutor) target(c codexCredit) resetTarget {
	return resetTarget{account: p.policy.Account, credit: accountHash([]byte(c.ID)), expires: c.ExpiresAt, mode: automaticReset, policy: p.policy}
}

func runCodexReset(ctx context.Context, db *sql.DB, client resetAccountClient, allowed func() bool, clock func() time.Time) (CodexResetResult, error) {
	p, ok := client.(automaticExecutor)
	if !ok || p.source == "" || !p.policy.valid() || !p.policy.Enabled {
		return resetResult("paused"), nil
	}
	policy := p.policy
	if blocked, err := automaticBlocked(ctx, db, policy.Account, "", nil, clock()); err != nil {
		return resetResult("unavailable"), err
	} else if blocked {
		return resetResult("waiting"), nil
	}
	if !allowed() || ctx.Err() != nil {
		return resetResult("paused"), nil
	}
	state, err := client.read(ctx)
	if err != nil {
		return resetResult("unavailable"), err
	}
	if state.identity != policy.Account {
		return resetResult("needsLogin"), nil
	}
	if !allowed() || ctx.Err() != nil {
		return resetResult("paused"), nil
	}
	now := clock()
	if now.Sub(state.fetched).Abs() > time.Minute {
		return resetResult("unavailable"), nil
	}
	cs := state.limits.ResetCredits
	if cs == nil || cs.AvailableCount == nil || *cs.AvailableCount < 0 || (*cs.AvailableCount > 0 && len(cs.Credits) == 0) {
		return resetResult("missingDetails"), nil
	}
	cards := cs.available(now)
	if len(cards) == 0 {
		return resetResult("waiting"), nil
	}
	selected := cards[0]
	target := p.target(selected)
	if !target.accepts(selected, now) {
		result := resetResult("waiting")
		if state.resetEvidence().Journal == "" {
			return resetResult("unavailable"), nil
		}
		if err := p.verifyCreditSelection(ctx); errors.Is(err, errCodexSchema) {
			return resetResult("unsupportedCLI"), nil
		} else if err != nil {
			return resetResult("unavailable"), err
		}
		if blocked, err := automaticBlocked(ctx, db, policy.Account, target.credit, nil, clock()); err != nil {
			return resetResult("unavailable"), err
		} else if blocked {
			return result, nil
		}
		if !allowed() || ctx.Err() != nil {
			return resetResult("paused"), nil
		}
		now = clock()
		if selected.eligible(now) && !target.accepts(selected, now) && now.Sub(state.fetched).Abs() <= time.Minute {
			result.ExpiresAt, result.WaitingForExpiry = ccEpoch(selected.ExpiresAt), true
		}
		return result, nil
	}
	var claim *codexResetClaim
	var op resetOperation
	// The policy may live in this very database. Never read it from
	// inside the immediate transaction that claims the credit.
	authorize := func(latest codexState, check func() error) (string, error) {
		evidence := latest.resetEvidence()
		if evidence.Journal == "" {
			return "", resetRejection("missingReading")
		}
		if !allowed() || ctx.Err() != nil {
			return "", context.Canceled
		}
		op = resetOperation{resetTarget: target, source: p.source, requester: automaticRequester,
			availableCount: *latest.limits.ResetCredits.AvailableCount}
		op.quota = evidence.fingerprint()
		var err error
		claim, err = claimCodex(ctx, db, target.account, selected.ID, evidence.Journal, clock(), check)
		if err != nil {
			return "", err
		}
		if claim == nil {
			return "", errCodexIneligible
		}
		return claim.key, nil
	}
	beforeSend := func(ctx context.Context) error {
		blocked, err := automaticBlocked(ctx, db, target.account, "", claim, clock())
		if err != nil {
			return err
		}
		if blocked {
			return errCodexIneligible
		}
		if !allowed() {
			return context.Canceled
		}
		return ctx.Err()
	}
	outcome, replacement, reqErr := p.consumeSelected(ctx, target, authorize, beforeSend)
	// A partial list may reveal an earlier card on the final read. Start
	// over once with that card, never follow a moving list across sessions.
	if claim == nil && replacement != nil && errors.Is(reqErr, errCodexIneligible) {
		selected = *replacement
		target = p.target(selected)
		if blocked, err := automaticBlocked(ctx, db, policy.Account, "", nil, clock()); err != nil {
			return resetResult("unavailable"), err
		} else if blocked || !target.accepts(selected, clock()) {
			return resetResult("waiting"), nil
		}
		if !allowed() || ctx.Err() != nil {
			return resetResult("paused"), nil
		}
		outcome, _, reqErr = p.consumeSelected(ctx, target, authorize, beforeSend)
	}
	status := redemptionState(outcome)
	if claim != nil {
		claim.unsent = errors.Is(reqErr, errCodexNotSent)
		saveCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 4*time.Second)
		defer cancel()
		if err = op.finish(saveCtx, db, claim, status); err != nil {
			if claim.unsent {
				return resetResult("unavailable"), err
			}
			return resetResult("uncertain"), err
		}
	}
	if claim == nil || claim.unsent {
		switch {
		case errors.Is(reqErr, resetRejection("nothingToReset")):
			status = "nothingToReset"
		case errors.Is(reqErr, context.Canceled):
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
	switch status {
	case "pending":
		return resetResult("uncertain"), reqErr
	case "succeeded":
		result := resetResult("succeeded")
		result.Consumed = true
		return result, nil
	}
	result := resetResult(status)
	if status == "nothingToReset" && selected.eligible(clock()) {
		result.ExpiresAt = ccEpoch(selected.ExpiresAt)
	}
	return result, nil
}

// CheckCodexReset has no executor binding. A legacy caller cannot authorize
// consumption with a desktop switch or a pause predicate alone.
func CheckCodexReset(ctx context.Context, home string, permitted ...func() bool) (CodexResetResult, error) {
	return CodexResetService{Home: home}.CheckAutomatic(ctx)
}

func (r CodexResetService) CheckAutomatic(ctx context.Context, initial ...CodexAutoPolicy) (CodexResetResult, error) {
	if len(initial) != 1 || !initial[0].valid() || r.AutoPolicy == nil || r.Node == nil || r.Permission == nil {
		return resetResult("unavailable"), nil
	}
	policy := initial[0]
	_, interval, login, status := r.access(ctx, policy.Account)
	if !policy.Enabled {
		result := resetResult("disabled")
		if status != "" {
			return result, nil
		}
		var err error
		result.ExpiresAt, err = r.cachedAutoExpiry(ctx, login, interval)
		return result, err
	}
	if status != "" {
		return autoAccessFailure(status), nil
	}
	p, err := findCodex(Environment{Home: r.Home})
	if err != nil {
		return resetResult("unavailable"), err
	}
	journal, err := r.ledger(ctx, true)
	if err != nil {
		return resetResult("unavailable"), err
	}
	defer r.closeLedger(journal)
	if err := migrateCodexResetRedemptions(ctx, journal, login.legacyHash, login.hash); err != nil {
		return resetResult("unavailable"), err
	}
	var denied string
	var policyErr error
	allowed := func() bool {
		_, _, _, denied = r.access(ctx, policy.Account)
		if denied != "" {
			return false
		}
		var current CodexAutoPolicy
		current, policyErr = r.AutoPolicy(ctx)
		return policyErr == nil && current == policy && ctx.Err() == nil
	}
	executor := automaticExecutor{codexProgram: p, source: r.Source, policy: policy}
	result, err := runCodexReset(ctx, journal, executor, allowed, time.Now)
	if policyErr != nil {
		return resetResult("unavailable"), errors.Join(err, policyErr)
	}
	if denied != "" && err == nil {
		return autoAccessFailure(denied), nil
	}
	return result, err
}

func (r CodexResetService) cachedAutoExpiry(ctx context.Context, login codexLoginInfo, interval time.Duration) (string, error) {
	s := cachedCodexSnapshot(r.Home, login.hash)
	if s == nil || s.hermesCodexAccount != "" || s.ResetCredits == nil || s.ResetCredits.AvailableCount <= 0 {
		return "", nil
	}
	// The official cache is ordered by expiry. A card can expire between polls.
	for len(s.ResetCredits.Credits) > 0 {
		at, err := time.Parse(time.RFC3339, s.ResetCredits.Credits[0].ExpiresAt)
		if err == nil && at.After(time.Now()) {
			break
		}
		s.ResetCredits.Credits = s.ResetCredits.Credits[1:]
	}
	if resetReadingStatus(s, interval) != "ready" {
		return "", nil
	}
	db, err := r.ledger(ctx, false)
	if err != nil {
		return "", err
	}
	if db != nil {
		defer r.closeLedger(db)
		active, err := r.currentReset(ctx, db, login)
		if err != nil || active.state != "" {
			return "", err
		}
		// Cached snapshots contain no credit IDs. A newer redemption may
		// have invalidated this card even when the refresh failed.
		fetched, _ := time.Parse(time.RFC3339, s.FetchedAt)
		var stale bool
		err = db.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM codex_reset_redemptions
			WHERE account_hash IN (?,?) AND owner<>? AND state IN ('succeeded','noCredit') AND updated_at>=?)`,
			login.hash, login.legacyHash, unsubmittedAuto, fetched.Unix()).Scan(&stale)
		if err != nil || stale {
			return "", err
		}
	}
	if resetReadingStatus(s, interval) != "ready" || codexIdentity(codexAuthHome(r.Home)) != login.hash {
		return "", nil
	}
	return s.ResetCredits.Credits[0].ExpiresAt, nil
}

func autoAccessFailure(status string) CodexResetResult {
	switch status {
	case "needsLogin", "accountChanged":
		return resetResult("needsLogin")
	case "disabled", "paused":
		return resetResult("paused")
	}
	return resetResult("unavailable")
}

func migrateCodexResetRedemptions(ctx context.Context, db *sql.DB, oldHash, newHash string) error {
	if oldHash == "" || newHash == "" || oldHash == newHash {
		return nil
	}
	var count int
	if err := db.QueryRowContext(ctx, "SELECT count(*) FROM codex_reset_redemptions WHERE account_hash=?", oldHash).Scan(&count); err != nil || count == 0 {
		return err
	}
	// A key collision must leave both records intact. Discarding either
	// could erase the only evidence of an in-flight or completed redemption.
	_, err := db.ExecContext(ctx, "UPDATE codex_reset_redemptions SET account_hash=? WHERE account_hash=?", newHash, oldHash)
	return err
}
