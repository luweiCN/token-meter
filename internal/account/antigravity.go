package account

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"math"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"sort"
	"strings"
	"time"
	"unicode"
)

const agyPayloadLimit = 512 << 10

// Normalized windows can be larger than the compact upstream JSON.
const agyStoredLimit = 4 * agyPayloadLimit

type agyBucket struct {
	Fraction *float64    `json:"fraction,omitempty"`
	Amount   json.Number `json:"amount,omitempty"`
	Unit     string      `json:"unit,omitempty"`
	ResetAt  string      `json:"resetAt,omitempty"`
}

type agyObservation struct {
	ObservedAt       time.Time            `json:"observedAt"`
	Buckets          map[string]agyBucket `json:"buckets"`
	LoginHash        string               `json:"loginHash,omitempty"`
	IdentityObserved bool                 `json:"identityObserved,omitempty"`
	Authenticating   bool                 `json:"authenticating,omitempty"`
	ActiveQuery      bool                 `json:"activeQuery,omitempty"`
	conversation     string
	email            string
	planTier         string
}

func agyCache(home string) string {
	return filepath.Join(home, ".token-meter", "cache")
}

func agyReadingPath(home string) string {
	return filepath.Join(agyCache(home), "antigravity-quota.json")
}

func agyOfficialReadingPath(home string) string {
	return filepath.Join(agyCache(home), "antigravity-usage.json")
}

func agyConnectionPath(home string) string {
	return filepath.Join(agyCache(home), "antigravity-statusline.json")
}

func agyReadJSON(path string, value any, limit int64) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	b, err := readLimited(f, limit)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, value)
}

func agyWritePrivate(path string, value any) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".tokenmeter-agy-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	enc := json.NewEncoder(file)
	enc.SetIndent("", "  ")
	err = enc.Encode(value)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

// agyIdentity reads the login identity supplied by the CLI status line.
func agyIdentity(data []byte) (hash, email string) {
	var payload struct {
		Email     string `json:"email"`
		AccountID string `json:"account_id"`
		UserID    string `json:"user_id"`
	}
	if json.Unmarshal(data, &payload) != nil {
		return "", ""
	}
	id := payload.AccountID
	if id == "" {
		id = payload.UserID
	}
	hash, email = agyEmailIdentity(payload.Email)
	if hash == "" && id != "" {
		hash = accountHash([]byte("antigravity\x00" + id))
	}
	return hash, email
}

func agyParse(data []byte, now time.Time) (*agyObservation, error) {
	var payload struct {
		Quota          map[string]json.RawMessage `json:"quota"`
		AgentState     string                     `json:"agent_state"`
		PlanTier       string                     `json:"plan_tier"`
		ConversationID string                     `json:"conversation_id"`
		SessionID      string                     `json:"session_id"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	result := &agyObservation{ObservedAt: now.UTC(), Buckets: map[string]agyBucket{}}
	result.conversation = agyConversationID(payload.ConversationID, payload.SessionID)
	if payload.AgentState == "authenticating" {
		result.Authenticating = true
		return result, nil
	}
	result.LoginHash, result.email = agyIdentity(data)
	result.IdentityObserved = result.LoginHash != ""
	if tier := strings.TrimSpace(payload.PlanTier); result.LoginHash != "" && len(tier) <= 80 && strings.IndexFunc(tier, unicode.IsControl) < 0 {
		result.planTier = tier
	}
	if payload.Quota == nil || (len(payload.Quota) == 0 && payload.AgentState == "initializing") {
		if result.LoginHash != "" || result.conversation != "" {
			result.Buckets = nil
			return result, nil
		}
		return nil, nil
	}
	result.Buckets = agyBuckets(payload.Quota, now)
	return result, nil
}

func agyBuckets(quota map[string]json.RawMessage, now time.Time) map[string]agyBucket {
	result := make(map[string]agyBucket, len(quota))
	for key, raw := range quota {
		var row struct {
			Fraction *float64        `json:"remaining_fraction"`
			Amount   json.Number     `json:"remaining_amount"`
			Unit     json.RawMessage `json:"unit"`
			ResetAt  string          `json:"reset_time"`
			Seconds  float64         `json:"reset_in_seconds"`
			Disabled bool            `json:"disabled"`
		}
		if key == "" || len(key) > 128 || json.Unmarshal(raw, &row) != nil || row.Disabled {
			continue
		}
		if row.Fraction != nil && (*row.Fraction < 0 || *row.Fraction > 1) {
			row.Fraction = nil
		}
		if strings.HasPrefix(row.Amount.String(), "-") || len(row.Amount.String()) > 128 {
			row.Amount = ""
		}
		if row.Fraction == nil && row.Amount == "" {
			continue
		}
		reset, err := time.Parse(time.RFC3339Nano, row.ResetAt)
		if err != nil || reset.Unix() <= 0 {
			reset = time.Time{}
			if row.Seconds > 0 && row.Seconds < float64(math.MaxInt64/int64(time.Second)) {
				reset = now.Add(time.Duration(row.Seconds * float64(time.Second)))
			}
		}
		bucket := agyBucket{Fraction: row.Fraction, Amount: row.Amount}
		if row.Amount != "" {
			var unit string
			_ = json.Unmarshal(row.Unit, &unit)
			unit = strings.TrimSpace(unit)
			if len(unit) <= 48 && strings.IndexFunc(unit, func(r rune) bool {
				return !unicode.IsLetter(r) && !unicode.IsDigit(r) && !strings.ContainsRune(" /._%-", r) && !unicode.Is(unicode.Sc, r)
			}) == -1 {
				bucket.Unit = unit
			}
		}
		if !reset.IsZero() {
			bucket.ResetAt = reset.UTC().Format(time.RFC3339)
		}
		result[key] = bucket
	}
	return result
}

// A legacy reading may have inherited a hash without observing the login.
func (obs *agyObservation) cacheable() bool {
	if obs.Authenticating {
		return len(obs.Buckets) == 0
	}
	return obs.IdentityObserved && obs.LoginHash != ""
}

func agyRead(home string) *agyObservation {
	if obs := agyReadObservation(agyOfficialReadingPath(home)); obs != nil {
		return obs
	}
	return agyReadObservation(agyReadingPath(home))
}

func agyReadObservation(path string) *agyObservation {
	var obs agyObservation
	if err := agyReadJSON(path, &obs, agyStoredLimit); err != nil || obs.ObservedAt.IsZero() || obs.Buckets == nil || !obs.cacheable() {
		return nil
	}
	return &obs
}

type agyQuotaEvidence struct {
	ObservedAt     time.Time `json:"observedAt"`
	LoginHash      string    `json:"loginHash"`
	SnapshotDigest string    `json:"snapshotDigest"`
}

func agyQuotaDigest(snapshot Snapshot) string {
	proof := snapshot.agyQuota
	data, err := json.Marshal(struct {
		Snapshot   Snapshot
		ObservedAt time.Time
		LoginHash  string
	}{snapshot, proof.ObservedAt, proof.LoginHash})
	if err != nil {
		return ""
	}
	return accountHash(data)
}

// AntigravityQuotaHash returns the verified login for this exact snapshot.
// The live quota cache can advance independently.
func AntigravityQuotaHash(snapshot Snapshot) string {
	proof := snapshot.agyQuota
	if snapshot.ProviderID != "antigravity" || proof == nil || proof.ObservedAt.IsZero() || proof.LoginHash == "" ||
		proof.ObservedAt.UTC().Format(time.RFC3339) != snapshot.FetchedAt ||
		proof.SnapshotDigest == "" || agyQuotaDigest(snapshot) != proof.SnapshotDigest {
		return ""
	}
	return proof.LoginHash
}

func agySave(home string, obs *agyObservation, started time.Time, coalesce bool) error {
	save := func() error {
		if !obs.shouldSave(home, started, coalesce) {
			return nil
		}
		path := agyReadingPath(home)
		if obs.ActiveQuery {
			path = agyOfficialReadingPath(home)
			state := readAGYAccount(home)
			if state.QuotaInvalidatedAt.After(obs.ObservedAt) && (obs.Authenticating || state.LoginHash != obs.LoginHash) {
				return agyUnavailable
			}
			if err := recordAGYAccountLocked(home, obs, started, time.Time{}); err != nil {
				return err
			}
		}
		return agyWritePrivate(path, obs)
	}
	if obs.ActiveQuery {
		return agyWithLock(home, save)
	}
	return agyWithConnection(home, func(time.Time) error { return save() })
}

func (obs *agyObservation) shouldSave(home string, started time.Time, coalesce bool) bool {
	if !obs.cacheable() {
		return false
	}
	if old := agyRead(home); old != nil && old.ActiveQuery == obs.ActiveQuery {
		// Keep the original quota observation when the same verified login reports no windows.
		if len(obs.Buckets) == 0 && len(old.Buckets) > 0 && obs.LoginHash != "" && obs.LoginHash == old.LoginHash &&
			obs.IdentityObserved && old.IdentityObserved && !obs.Authenticating && !old.Authenticating {
			return false
		}
		if old.ObservedAt.After(started) || (coalesce && obs.LoginHash == old.LoginHash &&
			obs.IdentityObserved == old.IdentityObserved && obs.Authenticating == old.Authenticating &&
			obs.ObservedAt.Sub(old.ObservedAt) < 5*time.Minute && reflect.DeepEqual(old.Buckets, obs.Buckets)) {
			return false
		}
	} else if old != nil && old.ActiveQuery {
		return false
	}
	return true
}

func agyTrustedReading(home string, state agyAccountCheck, hash string) *agyObservation {
	obs := agyReadObservation(agyOfficialReadingPath(home))
	if obs == nil || !obs.ActiveQuery || obs.ObservedAt.Before(state.QuotaInvalidatedAt) ||
		(hash != "" && obs.LoginHash != hash) {
		return nil
	}
	return obs
}

// AntigravityAllowanceDrop identifies a possible expansion in a single reset
// window. Used values are percentage points.
func AntigravityAllowanceDrop(before, after float64) bool {
	const minimumDrop = 10
	const expansionRatio = 0.5
	const epsilon = 1e-6
	return before-after >= minimumDrop-epsilon && after <= before*expansionRatio+epsilon
}

func agySameBucketReset(a, b agyBucket, at time.Time) bool {
	left, _ := time.Parse(time.RFC3339, a.ResetAt)
	right, _ := time.Parse(time.RFC3339, b.ResetAt)
	return left.After(at) && right.After(at) && left.Sub(right).Abs() < time.Minute
}

func agyRecheckAgrees(first, second agyBucket, at time.Time) bool {
	if first.Fraction == nil || second.Fraction == nil {
		return false
	}
	if agySameBucketReset(first, second, at) {
		return math.Abs(*first.Fraction-*second.Fraction) < 0.05
	}
	before, _ := time.Parse(time.RFC3339, first.ResetAt)
	after, _ := time.Parse(time.RFC3339, second.ResetAt)
	return !before.IsZero() && !before.After(at) && after.After(at)
}

func agyRecheckConfirmed(previous, first, second *agyObservation, suspect []string) bool {
	for _, id := range agyRecoveryBuckets(previous, second) {
		if !slices.Contains(suspect, id) {
			return false
		}
	}
	for _, id := range suspect {
		if !agyRecheckAgrees(first.Buckets[id], second.Buckets[id], second.ObservedAt) {
			return false
		}
	}
	return true
}

func agyRecoveryBuckets(previous, next *agyObservation) []string {
	if previous == nil || next == nil || next.LoginHash == "" || previous.LoginHash != next.LoginHash {
		return nil
	}
	var suspect []string
	for id, bucket := range next.Buckets {
		old := previous.Buckets[id]
		if old.Fraction != nil && bucket.Fraction != nil && agySameBucketReset(old, bucket, next.ObservedAt) &&
			AntigravityAllowanceDrop(100*(1-*old.Fraction), 100*(1-*bucket.Fraction)) {
			suspect = append(suspect, id)
		}
	}
	return suspect
}

func agySnapshot(p Provider, obs *agyObservation, now time.Time, failure error) Snapshot {
	result := NewSnapshot(p)
	if result.DisplayName == "Antigravity" {
		result.DisplayName = "AGY"
	}
	grouped := map[string][]Metric{}
	if obs != nil {
		result.FetchedAt = obs.ObservedAt.UTC().Format(time.RFC3339Nano)
		for key, b := range obs.Buckets {
			item := Metric{ID: key, Label: key, Kind: "quota", Status: "ok"}
			if reset, err := time.Parse(time.RFC3339Nano, b.ResetAt); err == nil && reset.Unix() > 0 {
				if !reset.After(now) {
					continue
				}
				item.ResetAt = reset.UTC().Format(time.RFC3339)
				item.ResetText = resetCountdown(reset, now)
			}
			group := key
			switch {
			case strings.HasSuffix(key, "-5h"):
				mins := 300
				group, item.Label, item.WindowDurationMinutes = strings.TrimSuffix(key, "-5h"), "5 小时", &mins
			case strings.HasSuffix(key, "-weekly"):
				mins := 10080
				group, item.Label, item.WindowDurationMinutes = strings.TrimSuffix(key, "-weekly"), "每周", &mins
			}
			if b.Fraction != nil && *b.Fraction >= 0 && *b.Fraction <= 1 {
				left := *b.Fraction * 100
				used := 100 - left
				item.RemainingPercent, item.UsedPercent = &left, &used
				if left == 0 {
					item.Status = "warning"
				}
			}
			if b.Amount != "" && !strings.HasPrefix(b.Amount.String(), "-") {
				item.RemainingAmount, item.Unit = b.Amount.String(), b.Unit
				if item.RemainingPercent == nil {
					item.Detail = strings.TrimSpace("剩余 " + item.RemainingAmount + " " + item.Unit)
				}
			}
			if item.RemainingPercent == nil && item.RemainingAmount == "" {
				continue
			}
			grouped[group] = append(grouped[group], item)
		}
	}
	for group, items := range grouped {
		title := map[string]string{"gemini": "Antigravity", "3p": "Claude/GPT", "gemini-argon-wtu": "Gemini Argon WTU"}[group]
		if title == "" {
			title = group
		}
		sort.Slice(items, func(i, j int) bool {
			a, b := items[i].WindowDurationMinutes, items[j].WindowDurationMinutes
			if a != nil && (b == nil || *a != *b) {
				return b == nil || *a < *b
			}
			if a == nil && b != nil {
				return false
			}
			return items[i].ID < items[j].ID
		})
		result.Groups = append(result.Groups, Group{ID: group, Title: title, Items: items})
	}
	priority := func(id string) int {
		if id == "gemini" {
			return 0
		}
		if id == "3p" {
			return 1
		}
		return 2
	}
	sort.Slice(result.Groups, func(i, j int) bool {
		a, b := result.Groups[i].ID, result.Groups[j].ID
		if priority(a) != priority(b) {
			return priority(a) < priority(b)
		}
		return a < b
	})
	if obs != nil && obs.ActiveQuery && obs.IdentityObserved && !obs.Authenticating && obs.LoginHash != "" && len(result.Groups) > 0 {
		result.agyQuota = &agyQuotaEvidence{ObservedAt: obs.ObservedAt, LoginHash: obs.LoginHash}
	}
	if failure != nil {
		result.Status = "warning"
		if len(result.Groups) == 0 {
			result.Status = "error"
		}
		result.Message = failure.Error()
	} else if len(result.Groups) == 0 {
		result.Status = "warning"
		result.Message = "等待 AGY 提供账户额度。"
	}
	return result
}

var (
	agyMissing         = errors.New("找不到 Antigravity CLI（agy）。")
	agySignIn          = errors.New("请在终端打开 agy，完成 Google 账号登录。")
	agyTimeout         = errors.New("Google 额度查询超时，稍后会自动重试。")
	agyUnavailable     = errors.New("暂时无法读取 AGY 额度，稍后会自动重试。")
	agyUnconfirmed     = errors.New("Google 返回的额度变化暂未确认，保留上次查询结果。")
	agyIdentityUnknown = errors.New("无法确认 Antigravity 的 Google 登录账号，请检查 agy 登录状态。")
)

func agyQueryError(log string, timedOut bool) error {
	text := strings.ToLower(log)
	switch {
	case strings.Contains(text, "invalid_grant"):
		return agySignIn
	case strings.Contains(text, "token refresh failed due to network error"):
		return errors.New("暂时无法连接 Google 续期登录，稍后会自动重试。")
	case strings.Contains(text, "not currently available in your location"):
		return errors.New("Google 提示当前地区不支持 Antigravity。")
	case strings.Contains(text, "not eligible") || strings.Contains(text, "account ineligible:"):
		return errors.New("Google 提示当前账号暂不具备 Antigravity 使用资格。")
	case strings.Contains(text, "triggering interactive oauth") || strings.Contains(text, "authentication required") || strings.Contains(text, "not authenticated") || strings.Contains(text, "please sign in"):
		return agySignIn
	case timedOut:
		return agyTimeout
	default:
		return agyUnavailable
	}
}

func collectAntigravity(ctx context.Context, e Environment, p Provider) (Snapshot, error) {
	started := time.Now()
	executable, lookupErr := e.LookPath("agy")
	login := agyLoginReader{environment: e, executable: executable}
	var beforeHash string
	identityErr := agyMissing
	if lookupErr == nil {
		beforeHash, _, identityErr = login.observe(ctx)
	}
	if err := ctx.Err(); err != nil {
		return Snapshot{}, err
	}
	if errors.Is(identityErr, agySignIn) {
		return agySignedOutSnapshot(e.Home, p), nil
	}
	state := readAGYAccount(e.Home)
	previous := agyTrustedReading(e.Home, state, beforeHash)
	now := time.Now()
	fresh := previous != nil && !previous.ObservedAt.After(now) && now.Sub(previous.ObservedAt) < 5*time.Minute
	if identityErr == nil && !e.Force && !state.refreshRequested() && fresh && previous.IdentityObserved && beforeHash == previous.LoginHash {
		snapshot := agySnapshot(p, previous, now, nil)
		if len(snapshot.Groups) > 0 {
			snapshot.Summary = state.planFor(previous)
			if lookupErr == nil {
				refreshAGYModels(ctx, e, executable)
			}
			return snapshot, nil
		}
	}
	// Consume the hint even when credentials or the executable are unavailable.
	if saveErr := agyWithLock(e.Home, func() error {
		return recordAGYAccountLocked(e.Home, nil, now, time.Time{})
	}); saveErr != nil {
		return agySnapshot(p, previous, now, agyUnavailable), nil
	}
	if identityErr != nil {
		return agySnapshot(p, previous, now, identityErr), nil
	}
	obs, seenHash, err := login.verifiedUsage(ctx, beforeHash)
	if suspect := agyRecoveryBuckets(previous, obs); len(suspect) > 0 {
		first := obs
		obs, seenHash, err = login.verifiedUsage(ctx, first.LoginHash)
		if err == nil && obs.LoginHash == first.LoginHash && !agyRecheckConfirmed(previous, first, obs, suspect) {
			obs, err = nil, agyUnconfirmed
		}
	}
	if ctx.Err() != nil {
		return Snapshot{}, ctx.Err()
	}
	if errors.Is(err, agySignIn) {
		return agySignedOutSnapshot(e.Home, p), nil
	}
	if obs != nil {
		obs.ActiveQuery = true
		if saveErr := agySave(e.Home, obs, started, false); saveErr != nil {
			err = agyUnavailable
		}
	}
	state = readAGYAccount(e.Home)
	latest := agyTrustedReading(e.Home, state, seenHash)
	if err == nil && latest != nil && latest.IdentityObserved && len(latest.Buckets) > 0 {
		refreshAGYModels(ctx, e, executable)
	}
	snapshot := agySnapshot(p, latest, time.Now(), err)
	snapshot.Summary = state.planFor(latest)
	return snapshot, nil
}

func agySignedOutSnapshot(home string, p Provider) Snapshot {
	now := time.Now()
	obs := &agyObservation{
		ObservedAt: now.UTC(), Buckets: map[string]agyBucket{}, Authenticating: true, ActiveQuery: true,
	}
	_ = agySave(home, obs, now, false)
	return agySnapshot(p, obs, now, agySignIn)
}

// On a switch, the just-observed login is the starting identity for the retry.
func (r *agyLoginReader) verifiedUsage(ctx context.Context, beforeHash string) (*agyObservation, string, error) {
	seenHash := beforeHash
	for attempt := range 2 {
		obs, usageErr := agyUsage(ctx, r.environment, r.executable)
		if err := ctx.Err(); err != nil {
			return nil, seenHash, err
		}
		afterHash, afterEmail, err := r.observe(ctx)
		if ctxErr := ctx.Err(); ctxErr != nil {
			return nil, seenHash, ctxErr
		}
		if afterHash != "" {
			seenHash = afterHash
		}
		if err != nil {
			if errors.Is(usageErr, agySignIn) {
				return nil, seenHash, agySignIn
			}
			return nil, seenHash, err
		}
		if afterHash != beforeHash {
			if attempt > 0 {
				break
			}
			beforeHash = afterHash
			continue
		}
		if usageErr != nil {
			return nil, seenHash, usageErr
		}
		obs.LoginHash, obs.email, obs.IdentityObserved = afterHash, afterEmail, true
		return obs, seenHash, nil
	}
	return nil, seenHash, errors.New("Antigravity 登录账号在刷新期间变化或无法确认，请稍后重试。")
}

func agyDiagnostic(logPath string, timedOut bool) error {
	f, err := os.Open(logPath)
	if err != nil {
		return agyQueryError("", timedOut)
	}
	defer f.Close()
	log, _ := io.ReadAll(io.LimitReader(f, 128<<10))
	return agyQueryError(string(log), timedOut)
}
