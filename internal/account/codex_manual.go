package account

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"path/filepath"
	"strings"
	"time"
)

type CodexResetService struct {
	Home, Source, Requester string
	Node                    *sql.DB
	Permission              func(context.Context) string
	Publish                 func() error
	AutoPolicy              func(context.Context) (CodexAutoPolicy, error)
}

type CodexResetQuery struct {
	Action      string `json:"action"`
	Account     string `json:"account,omitempty"`
	OperationID string `json:"operationId,omitempty"`
	Refresh     bool   `json:"refresh,omitempty"`
}

type CodexResetSubmission struct {
	Account      string `json:"account"`
	OperationID  string `json:"operationId"`
	Confirmation string `json:"confirmation"`
	Confirmed    bool   `json:"confirmed"`
}

type CodexResetResponse struct {
	Status         string    `json:"status"`
	Account        string    `json:"account,omitempty"`
	AccountLabel   string    `json:"accountLabel,omitempty"`
	Snapshot       *Snapshot `json:"snapshot,omitempty"`
	OperationID    string    `json:"operationId,omitempty"`
	Confirmation   string    `json:"confirmation,omitempty"`
	ExpiresAt      string    `json:"expiresAt,omitempty"`
	ValidUntil     string    `json:"validUntil,omitempty"`
	RefreshPending bool      `json:"refreshPending,omitempty"`
}

func (v CodexResetResponse) withStatus(status string) CodexResetResponse {
	v.Status = status
	return v
}

type resetRejection string

func (e resetRejection) Error() string { return string(e) }

func resetFailure(err error) string {
	var rejection resetRejection
	switch {
	case errors.As(err, &rejection):
		return string(rejection)
	case errors.Is(err, errCodexChanged):
		return "accountChanged"
	case errors.Is(err, errCodexSchema):
		return "unsupportedCLI"
	case errors.Is(err, errCodexIneligible):
		return "noCredit"
	case errors.Is(err, errCodexQuotaChanged):
		return "quotaChanged"
	default:
		return "unavailable"
	}
}

type resetWindowEvidence struct {
	Used, Reset string
}

type resetEvidence struct {
	Journal string
	Windows map[string]resetWindowEvidence
}

func (s codexState) resetEvidence() resetEvidence {
	var main *codexLimit
	raw := s.limits.RateLimits
	if len(raw) != 0 && json.Unmarshal(raw, &main) != nil {
		return resetEvidence{}
	}
	bucket := s.limits.RateLimitsByLimitID["codex"]
	if bucket != nil && bucket.LimitID != "" && bucket.LimitID != "codex" {
		return resetEvidence{}
	}
	if main == nil || (main.LimitID != "" && main.LimitID != "codex") || (main.Primary == nil && main.Secondary == nil) {
		main = bucket
		if main == nil {
			return resetEvidence{}
		}
	} else if bucket != nil {
		// The displayed snapshot prefers the per-limit bucket. Do not confirm
		// one window while the other representation reports a different one.
		for _, pair := range [][2]*codexWindow{{main.Primary, bucket.Primary}, {main.Secondary, bucket.Secondary}} {
			a, _ := json.Marshal(pair[0])
			b, _ := json.Marshal(pair[1])
			if string(a) != string(b) {
				return resetEvidence{}
			}
		}
	}
	// Primary and secondary can swap or disappear. A duration must be
	// known and unique on both sides before it can attest an updated window.
	var evidence resetEvidence
	evidence.Windows = make(map[string]resetWindowEvidence)
	for _, w := range []*codexWindow{main.Primary, main.Secondary} {
		if w == nil {
			continue
		}
		used, ok := ccNumber(w.UsedPercent)
		if !ok {
			return resetEvidence{}
		}
		at, _ := ccNumber(w.ResetsAt)
		if at > 0 && at <= float64(time.Now().Unix()) {
			return resetEvidence{}
		}
		evidence.Journal = main.journalHash
		minutes, ok := ccNumber(w.WindowDurationMins)
		if !ok || minutes <= 0 || minutes != float64(int(minutes)) {
			continue
		}
		d, _ := json.Marshal(minutes)
		key := accountHash(d)
		if _, duplicate := evidence.Windows[key]; duplicate {
			delete(evidence.Windows, key)
			continue
		}
		b, _ := json.Marshal(used)
		point := resetWindowEvidence{Used: accountHash(b)}
		if at > 0 {
			t, _ := json.Marshal(at)
			point.Reset = accountHash(t)
		}
		evidence.Windows[key] = point
	}
	return evidence
}

func (s codexState) resetQuota() string {
	return s.resetEvidence().fingerprint()
}

func (evidence resetEvidence) fingerprint() string {
	if evidence.Journal == "" {
		return ""
	}
	b, _ := json.Marshal(evidence)
	return string(b)
}

// Called only for an authoritative success. Partial lists can omit a still
// available card, so absence alone is meaningful only in a complete list.
func (op resetOperation) readingsUpdated(state codexState) bool {
	cs := state.limits.ResetCredits
	count := *cs.AvailableCount
	seen := make(map[string]bool)
	for _, card := range cs.Credits {
		if card.Status == "available" && accountHash([]byte(card.ID)) == op.credit {
			return false
		}
		if !card.eligible(state.fetched) {
			continue
		}
		seen[card.ID] = true
	}
	if len(seen) > count {
		return false
	}
	if len(seen) == count || count < op.availableCount {
		return true
	}
	var before resetEvidence
	if json.Unmarshal([]byte(op.quota), &before) != nil {
		return false
	}
	for duration, current := range state.resetEvidence().Windows {
		prior, ok := before.Windows[duration]
		if ok && (prior.Used != current.Used || (prior.Reset != "" && current.Reset != "" && prior.Reset != current.Reset)) {
			return true
		}
	}
	return false
}

type codexHistoryWindow struct {
	used, remaining sql.NullFloat64
	reset, duration sql.NullInt64
}

// Match the values persisted by recordQuotaSnapshots. Wallet and card
// changes are independent of the percentage window's history key.
func codexHistoryWindows(s Snapshot) map[string]codexHistoryWindow {
	windows := make(map[string]codexHistoryWindow)
	for _, group := range s.Groups {
		for _, m := range group.Items {
			if m.ID == "" || m.Kind == "tokens" || (m.UsedPercent == nil && m.RemainingPercent == nil) {
				continue
			}
			var w codexHistoryWindow
			if m.UsedPercent != nil {
				w.used = sql.NullFloat64{Float64: *m.UsedPercent, Valid: true}
			}
			if m.RemainingPercent != nil {
				w.remaining = sql.NullFloat64{Float64: *m.RemainingPercent, Valid: true}
			}
			if reset, err := time.Parse(time.RFC3339Nano, m.ResetAt); err == nil {
				w.reset = sql.NullInt64{Int64: reset.Unix(), Valid: true}
			}
			if m.WindowDurationMinutes != nil && *m.WindowDurationMinutes > 0 {
				w.duration = sql.NullInt64{Int64: int64(*m.WindowDurationMinutes) * 60, Valid: true}
			}
			windows[m.ID] = w
		}
	}
	return windows
}

// An ordinary collector may already have saved the cache but still be
// waiting to import those values into history.
func (s Snapshot) conflictsWithCodexWindows(observed int64, windows map[string]codexHistoryWindow) bool {
	at, err := time.Parse(time.RFC3339Nano, s.FetchedAt)
	if err != nil || at.Unix() != observed || s.Status == "error" {
		return false
	}
	for id, prior := range codexHistoryWindows(s) {
		if next, ok := windows[id]; ok && prior != next {
			return true
		}
	}
	return false
}

// insertQuota keeps the first same-account window in a second. The node
// may already hold an earlier reading than the latest cache, even if the
// redemption itself lives in the desktop database.
func (r CodexResetService) checkResetHistory(ctx context.Context, login codexLoginInfo, observed int64, windows map[string]codexHistoryWindow, published bool) error {
	for id, next := range windows {
		var owner string
		var stored codexHistoryWindow
		err := r.Node.QueryRowContext(ctx, `SELECT account_hash, used_percent, remaining_percent, reset_at, duration_sec
			FROM quota_read WHERE provider='codex' AND device=? AND window_id=? AND observed=?`,
			r.Source, id, observed).Scan(&owner, &stored.used, &stored.remaining, &stored.reset, &stored.duration)
		if !published && errors.Is(err, sql.ErrNoRows) {
			continue
		}
		if err != nil {
			return err
		}
		if owner != login.hash && (published || (owner != "" && owner != login.legacyHash)) {
			return errCodexChanged
		}
		if stored != next {
			return resetRejection("stale")
		}
	}
	return nil
}

func (r CodexResetService) access(ctx context.Context, expected string) (Provider, time.Duration, codexLoginInfo, string) {
	var login codexLoginInfo
	if status := r.Permission(ctx); status != "" {
		return Provider{}, 0, login, status
	}
	config, err := readPreferences(ctx, r.Home)
	if err != nil {
		return Provider{}, 0, login, "unavailable"
	}
	for _, p := range config.providers {
		if p.ID == "codex" && p.Type == "codex" && p.Enabled {
			login = loginInfoFromAuth(filepath.Join(codexAuthHome(r.Home), "auth.json"))
			if login.hash == "" {
				return p, config.interval, login, "needsLogin"
			}
			if expected != "" && expected != login.hash {
				return p, config.interval, login, "accountChanged"
			}
			return p, config.interval, login, ""
		}
	}
	return Provider{}, 0, login, "disabled"
}

func maskedCodexLabel(email string) string {
	name, domain, ok := strings.Cut(email, "@")
	if !ok || name == "" || domain == "" || strings.Contains(domain, "@") {
		return "Codex"
	}
	return string([]rune(name)[0]) + "***@" + domain
}

func cachedCodexSnapshot(home, account string) *Snapshot {
	snapshots, err := Read(home)
	if err != nil || account == "" {
		return nil
	}
	for _, s := range snapshots {
		if s.ProviderID == "codex" && s.codexAccount == account {
			s.Message = ""
			return &s
		}
	}
	return nil
}

func resetReadingStatus(s *Snapshot, interval time.Duration) string {
	if s == nil {
		return "missingReading"
	}
	at, err := time.Parse(time.RFC3339, s.FetchedAt)
	if err != nil || s.Status != "ok" || time.Since(at).Abs() > interval+time.Minute {
		return "stale"
	}
	cs := s.ResetCredits
	if cs == nil {
		return "missingReading"
	}
	if cs.AvailableCount == 0 {
		return "empty"
	}
	if len(cs.Credits) == 0 {
		return "missingDetails"
	}
	var window bool
	for _, group := range s.Groups {
		if group.ID != "codex" {
			continue
		}
		for _, item := range group.Items {
			if item.UsedPercent != nil {
				window = true
			}
			if at, err := time.Parse(time.RFC3339, item.ResetAt); err == nil && !at.After(time.Now()) {
				return "stale"
			}
		}
	}
	if !window {
		return "missingReading"
	}
	expires, err := time.Parse(time.RFC3339, cs.Credits[0].ExpiresAt)
	if err != nil || !expires.After(time.Now()) {
		return "stale"
	}
	return "ready"
}

// Use the same writer lock as ordinary collection, but require a fresh
// app-server result for this login. A merged cache or Hermes cannot attest it.
func (r CodexResetService) fresh(ctx context.Context, db *sql.DB, expected string, publish bool, redeemed *resetOperation) (codexState, *Snapshot, error) {
	if publish {
		_, release, err := acquireAccountLock(ctx, r.Home, refreshLock)
		if err != nil {
			return codexState{}, nil, err
		}
		defer release()
		if redeemed != nil {
			// Another requester may have published this exact receipt while
			// we waited. Do not replay the read or return its old pending flag.
			if r.Permission(ctx) == "unauthorized" {
				return codexState{}, nil, resetRejection("unauthorized")
			}
			var pending bool
			err := db.QueryRowContext(ctx, `SELECT refresh_pending FROM codex_reset_operations
				WHERE operation_id=? AND account_hash=? AND source_id=? AND state='succeeded'`,
				redeemed.id, expected, r.Source).Scan(&pending)
			if err != nil {
				return codexState{}, nil, err
			}
			if !pending {
				return codexState{}, cachedCodexSnapshot(r.Home, expected), nil
			}
		}
	}
	provider, _, _, status := r.access(ctx, expected)
	if status != "" {
		return codexState{}, nil, resetRejection(status)
	}
	p, err := findCodex(Environment{Home: r.Home})
	if err != nil {
		return codexState{}, nil, err
	}
	if !publish {
		if err = p.verifyCreditSelection(ctx); err != nil {
			return codexState{}, nil, err
		}
	}
	state, err := p.read(ctx)
	if err != nil {
		return state, nil, err
	}
	_, _, login, status := r.access(ctx, expected)
	if status != "" {
		return state, nil, resetRejection(status)
	}
	if state.identity == "" {
		return state, nil, resetRejection("needsLogin")
	}
	if state.identity != expected {
		return state, nil, errCodexChanged
	}
	snapshot, err := state.snapshot(provider)
	if err != nil || state.resetQuota() == "" || snapshot.ResetCredits == nil || time.Since(state.fetched).Abs() > time.Minute {
		return state, nil, resetRejection("missingReading")
	}
	if publish {
		active, err := r.currentReset(ctx, db, login)
		if err != nil {
			return state, nil, err
		}
		if redeemed != nil {
			if active.id != redeemed.id || active.state != "succeeded" || !redeemed.readingsUpdated(state) {
				return state, nil, resetRejection("stale")
			}
		} else if active.state != "" {
			return state, nil, resetRejection("stale")
		}
		all, err := Read(r.Home)
		if err != nil {
			return state, nil, err
		}
		i := 0
		for i < len(all) && all[i].ProviderID != provider.ID {
			i++
		}
		var previous Snapshot
		if i == len(all) {
			all = append(all, snapshot)
		} else {
			previous = all[i]
			all[i] = snapshot
		}
		var windows map[string]codexHistoryWindow
		if redeemed != nil {
			windows = codexHistoryWindows(snapshot)
			if previous.conflictsWithCodexWindows(state.fetched.Unix(), windows) {
				return state, nil, resetRejection("stale")
			}
			if err := r.checkResetHistory(ctx, login, state.fetched.Unix(), windows, false); err != nil {
				return state, nil, err
			}
		}
		reading := codexReading{index: i, email: login.email}
		if err := saveReadings(ctx, r.Home, []Snapshot{previous}, all, reading); err != nil {
			return state, nil, err
		}
		if err := ctx.Err(); err != nil {
			return state, nil, err
		}
		if err := r.Publish(); err != nil {
			return state, nil, err
		}
		if redeemed != nil {
			// A history import already in flight can win the insert during
			// publication. Only acknowledge values actually recorded here.
			if err := r.checkResetHistory(ctx, login, state.fetched.Unix(), windows, true); err != nil {
				return state, nil, err
			}
			// Complete the receipt before releasing the cache writer lock, so
			// another source read cannot publish against the same old baseline.
			res, err := db.ExecContext(ctx, `UPDATE codex_reset_operations SET refresh_pending=0
				WHERE operation_id=? AND account_hash=? AND source_id=? AND state='succeeded' AND refresh_pending=1`,
				redeemed.id, redeemed.account, r.Source)
			if err != nil {
				return state, nil, err
			}
			if n, err := res.RowsAffected(); err != nil || n != 1 {
				return state, nil, resetRejection("stale")
			}
		}
	}
	return state, &snapshot, nil
}

// RefreshPending runs after the minute check, including while automatic use
// is off. It can only refresh a confirmed receipt for this source and login.
func (r CodexResetService) RefreshPending(ctx context.Context) error {
	_, _, login, status := r.access(ctx, "")
	if status != "" {
		return nil
	}
	db, err := r.ledger(ctx, false)
	if err != nil || db == nil {
		return err
	}
	defer r.closeLedger(db)
	op, err := r.currentReset(ctx, db, login)
	if err != nil || op.state != "succeeded" || !op.refreshPending {
		return err
	}
	_, _, err = r.fresh(ctx, db, login.hash, true, &op)
	return err
}

func (r CodexResetService) Query(ctx context.Context, q CodexResetQuery) CodexResetResponse {
	if q.Action == "status" {
		return r.status(ctx, q)
	}
	result := CodexResetResponse{}
	_, interval, login, status := r.access(ctx, q.Account)
	if status != "" {
		return result.withStatus(status)
	}
	result.Account, result.AccountLabel = login.hash, maskedCodexLabel(login.email)
	result.Snapshot = cachedCodexSnapshot(r.Home, login.hash)
	prepare := q.Action == "prepare"
	db, err := r.ledger(ctx, prepare)
	if err != nil {
		return result.withStatus("unavailable")
	}
	defer r.closeLedger(db)
	if db != nil {
		op, err := r.currentReset(ctx, db, login)
		if err != nil {
			return result.withStatus("unavailable")
		}
		if op.state != "" {
			return r.receipt(ctx, db, result, op, !prepare && q.Refresh)
		}
	}
	var state codexState
	started := time.Now()
	if prepare || q.Refresh {
		var snapshot *Snapshot
		state, snapshot, err = r.fresh(ctx, db, login.hash, !prepare, nil)
		if err != nil {
			switch failure := resetFailure(err); failure {
			case "unauthorized", "accountChanged", "needsLogin", "disabled", "paused":
				return CodexResetResponse{Status: failure}
			}
		}
		// A provider read can outlive a concurrent submit. Never replace
		// its receipt with the result of that earlier read.
		active, lookupErr := r.currentReset(ctx, db, login)
		if lookupErr != nil {
			return result.withStatus("unavailable")
		}
		if active.state != "" {
			return r.operationResponse(result, active)
		}
		if err != nil {
			return result.withStatus(resetFailure(err))
		}
		result.Snapshot = snapshot
	}
	status = resetReadingStatus(result.Snapshot, interval)
	if !prepare || status != "ready" {
		return result.withStatus(status)
	}
	cards := state.limits.ResetCredits.available(state.fetched)
	if len(cards) == 0 || !cards[0].eligible(time.Now()) {
		return result.withStatus("noCredit")
	}
	target := resetTarget{account: login.hash, credit: accountHash([]byte(cards[0].ID)), expires: cards[0].ExpiresAt,
		quota: state.resetQuota(), mode: manualReset}
	return r.prepare(ctx, db, login, target, started, result)
}

func (r CodexResetService) Submit(ctx context.Context, request CodexResetSubmission) CodexResetResponse {
	unknown := CodexResetResponse{Status: "uncertain", Account: request.Account}
	if !request.Confirmed || request.Account == "" || request.Confirmation == "" || request.OperationID == "" {
		return unknown
	}
	db, err := r.ledger(ctx, false)
	if err != nil || db == nil {
		return unknown
	}
	defer r.closeLedger(db)
	login := loginInfoFromAuth(filepath.Join(codexAuthHome(r.Home), "auth.json"))
	if login.hash != request.Account {
		login = codexLoginInfo{hash: request.Account}
	}
	op, err := r.beginSubmission(ctx, db, request, login)
	if errors.Is(err, sql.ErrNoRows) {
		return r.status(ctx, CodexResetQuery{Account: request.Account, OperationID: request.OperationID})
	}
	if err != nil {
		return unknown
	}
	if op.state != "checking" {
		return r.receipt(ctx, db, CodexResetResponse{}, op, false)
	}
	unknown.OperationID, unknown.ExpiresAt = op.id, ccEpoch(op.expires)
	claim, outcome, err := r.redeem(ctx, db, op)
	status := redemptionState(outcome)
	if claim == nil || claim.unsent {
		status = resetFailure(err)
	} else if status == "pending" {
		return unknown
	}
	save, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
	defer cancel()
	if op.finish(save, db, claim, status) != nil {
		return r.status(save, CodexResetQuery{Account: op.account, OperationID: op.id})
	}
	if status != "succeeded" {
		return unknown.withStatus(status)
	}
	op.state, op.refreshPending = status, true
	return r.receipt(ctx, db, CodexResetResponse{}, op, true)
}

func (r CodexResetService) redeem(ctx context.Context, db *sql.DB, op resetOperation) (*codexResetClaim, string, error) {
	_, _, login, status := r.access(ctx, op.account)
	if status != "" {
		return nil, "", resetRejection(status)
	}
	p, err := findCodex(Environment{Home: r.Home})
	if err != nil {
		return nil, "", err
	}
	var claim *codexResetClaim
	permission := func(ctx context.Context) error {
		if _, _, _, status := r.access(ctx, op.account); status != "" {
			return resetRejection(status)
		}
		if time.Now().Unix() >= op.validUntil {
			return resetRejection("expired")
		}
		return ctx.Err()
	}
	outcome, _, err := p.consumeSelected(ctx, op.resetTarget, func(latest codexState, check func() error) (string, error) {
		// A reduction before this send cannot prove that the later reading
		// reflects this redemption. Require a new confirmation instead.
		if *latest.limits.ResetCredits.AvailableCount != op.availableCount {
			return "", errCodexQuotaChanged
		}
		var err error
		// Keep the existing redemption journal's quota fingerprint. The
		// operation itself compares the two displayed windows separately.
		op.quota = latest.resetEvidence().Journal
		if op.quota == "" {
			return "", resetRejection("missingReading")
		}
		if err = permission(ctx); err != nil {
			return "", err
		}
		claim, err = op.claim(ctx, db, login.legacyHash, check)
		if err != nil {
			return "", err
		}
		return claim.key, nil
	}, permission)
	if claim != nil {
		claim.unsent = errors.Is(err, errCodexNotSent)
	}
	return claim, outcome, err
}

func (r CodexResetService) status(ctx context.Context, q CodexResetQuery) CodexResetResponse {
	unknown := CodexResetResponse{Status: "uncertain", Account: q.Account}
	if r.Permission(ctx) == "unauthorized" {
		return unknown.withStatus("unauthorized")
	}
	db, err := r.ledger(ctx, false)
	if err != nil || db == nil {
		return unknown
	}
	defer r.closeLedger(db)
	op, err := r.operation(ctx, db, q.Account, q.OperationID)
	if err != nil {
		return unknown
	}
	return r.receipt(ctx, db, CodexResetResponse{}, op, q.Refresh)
}

func (r CodexResetService) operationResponse(v CodexResetResponse, op resetOperation) CodexResetResponse {
	v.Account, v.Status, v.RefreshPending = op.account, op.state, op.refreshPending
	if op.mode == manualReset && op.id != "" && op.requester == r.Requester {
		v.OperationID, v.ExpiresAt = op.id, ccEpoch(op.expires)
	}
	if op.state == "checking" || op.state == "prepared" {
		v.Status = "uncertain"
	}
	return v
}

func (r CodexResetService) receipt(ctx context.Context, db *sql.DB, base CodexResetResponse, op resetOperation, refresh bool) CodexResetResponse {
	v := r.operationResponse(base, op)
	if op.state != "succeeded" {
		return v
	}
	if !op.refreshPending {
		v.Snapshot = cachedCodexSnapshot(r.Home, op.account)
	} else if refresh {
		if _, snap, err := r.fresh(ctx, db, op.account, true, &op); err == nil {
			v.Snapshot, v.RefreshPending = snap, false
		}
	}
	return v
}
