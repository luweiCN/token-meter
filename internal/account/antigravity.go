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
	var obs agyObservation
	if err := agyReadJSON(agyReadingPath(home), &obs, agyStoredLimit); err != nil || obs.ObservedAt.IsZero() || obs.Buckets == nil || !obs.cacheable() {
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

// Session callbacks can arrive while a background query is still running or after opt-out.
func agySave(home string, obs *agyObservation, started time.Time, coalesce bool) error {
	return agyWithConnection(home, func(time.Time) error {
		if !obs.shouldSave(home, started, coalesce) {
			return nil
		}
		return agyWritePrivate(agyReadingPath(home), obs)
	})
}

// Called under the capture lock for both callbacks and active queries.
func (obs *agyObservation) shouldSave(home string, started time.Time, coalesce bool) bool {
	if !obs.cacheable() {
		return false
	}
	if old := agyRead(home); old != nil {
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
	}
	return true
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
	if obs != nil && obs.IdentityObserved && !obs.Authenticating && obs.LoginHash != "" && len(result.Groups) > 0 {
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
	agyMissing     = errors.New("找不到 Antigravity CLI（agy）。")
	agySignIn      = errors.New("请在终端打开 agy，完成 Google 账号登录。")
	agyTimeout     = errors.New("Google 额度查询超时，稍后会自动重试。")
	agyUnavailable = errors.New("暂时无法读取 AGY 额度，稍后会自动重试。")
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
	beforeHash, _, identityErr := observeAGYCredential(ctx, e)
	if err := ctx.Err(); err != nil {
		return Snapshot{}, err
	}
	previous := agyRead(e.Home)
	now := time.Now()
	if identityErr != nil {
		return agySnapshot(p, previous, now, identityErr), nil
	}
	fresh := previous != nil && !previous.ObservedAt.After(now) && now.Sub(previous.ObservedAt) < 5*time.Minute
	if !e.Force && fresh && previous.IdentityObserved && beforeHash == previous.LoginHash {
		snapshot := agySnapshot(p, previous, now, nil)
		if len(snapshot.Groups) > 0 {
			snapshot.Summary = readAGYAccount(e.Home).planFor(previous)
			if lookupErr == nil {
				refreshAGYModels(ctx, e, executable)
			}
			return snapshot, nil
		}
	}
	if lookupErr != nil {
		return agySnapshot(p, previous, now, agyMissing), nil
	}

	obs, err := agyVerifiedUsage(ctx, e, executable, beforeHash)
	if ctx.Err() != nil {
		return Snapshot{}, ctx.Err()
	}
	if errors.Is(err, agySignIn) {
		obs = &agyObservation{ObservedAt: time.Now().UTC(), Buckets: map[string]agyBucket{}, Authenticating: true}
	}
	if obs != nil {
		// Active queries are authorized by the provider preference, independently
		// of status-line capture. Publish both caches under the same capture lock.
		saveErr := agyWithLock(e.Home, func() error {
			// A newer callback may have arrived during the second credential read.
			if !obs.shouldSave(e.Home, obs.ObservedAt, false) {
				return nil
			}
			if err := recordAGYAccountLocked(e.Home, obs, started, time.Time{}); err != nil {
				return err
			}
			return agyWritePrivate(agyReadingPath(e.Home), obs)
		})
		if saveErr != nil {
			if obs.Authenticating {
				return agySnapshot(p, obs, time.Now(), agySignIn), nil
			}
			err = agyUnavailable
		}
	}
	latest := agyRead(e.Home)
	if err == nil && latest != nil && latest.IdentityObserved && len(latest.Buckets) > 0 {
		refreshAGYModels(ctx, e, executable)
	}
	snapshot := agySnapshot(p, latest, time.Now(), err)
	snapshot.Summary = readAGYAccount(e.Home).planFor(latest)
	return snapshot, nil
}

// The first credential read also checks whether the five-minute cache is reusable.
func agyVerifiedUsage(ctx context.Context, e Environment, executable, beforeHash string) (*agyObservation, error) {
	for attempt := range 2 {
		if attempt > 0 {
			var err error
			beforeHash, _, err = observeAGYCredential(ctx, e)
			if err != nil {
				return nil, err
			}
		}
		obs, usageErr := agyUsage(ctx, e, executable)
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		afterHash, afterEmail, err := observeAGYCredential(ctx, e)
		if err != nil {
			return nil, err
		}
		if errors.Is(usageErr, agySignIn) {
			// A switch can briefly look like a logout to the CLI.
			if attempt == 0 && afterHash != "" && afterHash != beforeHash {
				continue
			}
			return nil, agySignIn
		}
		if beforeHash == "" {
			return nil, errors.New("无法确认 Antigravity 登录账号，请检查 agy 登录状态和本机凭据。")
		}
		if usageErr != nil {
			return nil, usageErr
		}
		if beforeHash == afterHash {
			obs.LoginHash, obs.email, obs.IdentityObserved = afterHash, afterEmail, true
			return obs, nil
		}
	}
	return nil, errors.New("Antigravity 登录账号在刷新期间变化或无法确认，请稍后重试。")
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
