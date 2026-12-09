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
	if strings.Contains(payload.Email, "@") && !strings.ContainsAny(payload.Email, " \t\r\n") {
		email = payload.Email
		hash = accountHash([]byte("antigravity\x00email\x00" + strings.ToLower(email)))
	} else if id != "" {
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

func agyRead(home string) *agyObservation {
	var obs agyObservation
	if err := agyReadJSON(agyReadingPath(home), &obs, agyStoredLimit); err != nil || obs.ObservedAt.IsZero() || obs.Buckets == nil {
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

// AntigravityQuotaHash returns the identity of the callback that produced
// this snapshot. The live status-line cache can advance independently.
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
	return agyWithLock(home, func() error {
		if _, err := os.Stat(agyConnectionPath(home)); err != nil {
			if os.IsNotExist(err) {
				return nil
			}
			return err
		}
		if old := agyRead(home); old != nil {
			// Keep the original quota observation when the same verified login reports no windows.
			if len(obs.Buckets) == 0 && len(old.Buckets) > 0 && obs.LoginHash != "" && obs.LoginHash == old.LoginHash &&
				obs.IdentityObserved && old.IdentityObserved && !obs.Authenticating && !old.Authenticating {
				return nil
			}
			if old.ObservedAt.After(started) || (coalesce && obs.LoginHash == old.LoginHash &&
				obs.IdentityObserved == old.IdentityObserved && obs.Authenticating == old.Authenticating &&
				obs.ObservedAt.Sub(old.ObservedAt) < 5*time.Minute && reflect.DeepEqual(old.Buckets, obs.Buckets)) {
				return nil
			}
		}
		return agyWritePrivate(agyReadingPath(home), obs)
	})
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
	previous := agyRead(e.Home)
	account := readAGYAccount(e.Home)
	snapshot := agySnapshot(p, previous, started, nil)
	snapshot.Summary = account.planFor(previous)
	fresh := previous != nil && !previous.ObservedAt.After(started) && started.Sub(previous.ObservedAt) < 5*time.Minute
	if !e.Force && fresh && len(snapshot.Groups) > 0 && !account.needsCheck(previous, started) {
		if executable, err := e.LookPath("agy"); err == nil && previous.IdentityObserved {
			refreshAGYModels(ctx, e, executable)
		}
		return snapshot, nil
	}
	if _, err := os.Stat(agyConnectionPath(e.Home)); err != nil {
		return agySnapshot(p, previous, started, errors.New("AGY 额度接入尚未就绪，请检查 Antigravity 设置。")), nil
	}
	var onboarding struct {
		OnboardingComplete bool `json:"onboardingComplete"`
	}
	_ = agyReadJSON(filepath.Join(e.Home, ".gemini", "antigravity-cli", "cache", "onboarding.json"), &onboarding, 64<<10)
	if (previous == nil || len(previous.Buckets) == 0) && !onboarding.OnboardingComplete {
		if !e.Force && fresh {
			return snapshot, nil
		}
		return agySnapshot(p, previous, started, agySignIn), nil
	}
	executable, err := e.LookPath("agy")
	if err != nil {
		return agySnapshot(p, previous, started, agyMissing), nil
	}
	observation, err := agyUsage(ctx, e, executable)
	if ctx.Err() == nil && (err != nil || e.Force || time.Since(account.AttemptedAt) >= agyAccountRetry) {
		attempted := time.Now()
		var status *agyObservation
		helper, probeErr := os.Executable()
		if probeErr == nil {
			status, probeErr = agyBackground(ctx, e, executable, helper, 18*time.Second)
		}
		if ctx.Err() != nil {
			return Snapshot{}, ctx.Err()
		}
		if errors.Is(probeErr, agySignIn) || (errors.Is(err, agySignIn) && status == nil) {
			status = &agyObservation{ObservedAt: attempted.UTC(), Buckets: map[string]agyBucket{}, Authenticating: true}
			probeErr = agySignIn
		}
		if checkErr := recordAGYAccount(e.Home, status, attempted); checkErr != nil {
			return agySnapshot(p, agyRead(e.Home), time.Now(), agyUnavailable), nil
		}
		if status != nil && status.IdentityObserved && len(status.Buckets) > 0 {
			observation, err = status, nil
		} else if status != nil && status.IdentityObserved && previous != nil && status.LoginHash != previous.LoginHash {
			observation, err = nil, agyUnavailable
		} else if err != nil || (status != nil && status.Authenticating) {
			observation, err = status, probeErr
		}
	}
	if ctx.Err() != nil {
		return Snapshot{}, ctx.Err()
	}
	if err == nil && observation != nil && !observation.IdentityObserved && previous != nil && previous.IdentityObserved &&
		len(snapshot.Groups) > 0 && readAGYAccount(e.Home).LoginHash == previous.LoginHash {
		// Keep the last verified reading when a newer query cannot prove the login.
		observation, err = nil, agyUnavailable
	}
	if observation != nil && observation.Buckets != nil && (err == nil || observation.Authenticating) {
		if saveErr := agySave(e.Home, observation, started, false); saveErr != nil {
			err = agyUnavailable
		}
	}
	latest := agyRead(e.Home)
	if latest != nil && latest.ObservedAt.After(started) && !latest.Authenticating {
		err = nil
	}
	if err == nil && latest != nil && latest.IdentityObserved && len(latest.Buckets) > 0 {
		refreshAGYModels(ctx, e, executable)
	}
	snapshot = agySnapshot(p, latest, time.Now(), err)
	snapshot.Summary = readAGYAccount(e.Home).planFor(latest)
	return snapshot, nil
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
