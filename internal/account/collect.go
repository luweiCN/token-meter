package account

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"modernc.org/sqlite"
)

type collector func(context.Context, Environment, Provider) (Snapshot, error)

var collectors = map[string]collector{
	"antigravity":    collectAntigravity,
	"claudeCode":     collectClaude,
	"codex":          collectCodex,
	"commandCode":    collectCommandCode,
	"grok":           collectGrok,
	"manual":         collectManual,
	"opencodeGo":     collectOpenCodeGo,
	"opencodeSQLite": collectOpenCodeSQLite,
	"qoder":          collectQoder,
	"quotaCache":     collectQuotaCache,
	"shellCommand":   collectShellCommand,
	"zhipu":          collectZhipu,
}

// Refresh immediately polls the configured accounts. An empty provider ID selects all enabled accounts.
func Refresh(ctx context.Context, home, only string) error {
	return refresh(ctx, home, only, true, collectors)
}

// RefreshDue applies the user's refresh interval per account, including failed attempts.
func RefreshDue(ctx context.Context, home string) error {
	return refresh(ctx, home, "", false, collectors)
}

const refreshLock = "account-refresh.sqlite"

// The lock databases are independent of the usage ledger. Forward cancellation
// only while acquiring the lock: database/sql otherwise rolls the transaction
// back while the caller may still be replacing files or publishing a reading.
func acquireAccountLock(ctx context.Context, home, name string) (*sql.Tx, func(), error) {
	if err := ctx.Err(); err != nil {
		return nil, nil, err
	}
	db, err := openAccountLock(ctx, home, name)
	if err != nil {
		return nil, nil, err
	}
	hold, cancel := context.WithCancel(context.Background())
	stop := context.AfterFunc(ctx, cancel)
	tx, err := beginAccountLock(hold, db)
	stop()
	release := func() {
		if tx != nil {
			tx.Rollback()
		}
		cancel()
		db.Close()
	}
	if waitErr := ctx.Err(); waitErr != nil {
		err = waitErr
	}
	if err != nil {
		release()
		return nil, nil, err
	}
	return tx, release, nil
}

func beginAccountLock(ctx context.Context, db *sql.DB) (*sql.Tx, error) {
	for {
		tx, err := db.BeginTx(ctx, nil)
		if err == nil {
			return tx, nil
		}
		var sq *sqlite.Error
		if !errors.As(err, &sq) || (sq.Code()&255 != 5 && sq.Code()&255 != 6) {
			return nil, err
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(75 * time.Millisecond):
		}
	}
}

// Closing any descriptor of a database can drop all this process's POSIX
// locks on it. O_EXCL never opens an existing file; serialize creation and
// close so no local SQLite connection can start between them. SQLite alone
// coordinates the actual transactions, including across processes.
var accountLockInit = make(chan struct{}, 1)

func initAccountLock(ctx context.Context, path string) error {
	select {
	case accountLockInit <- struct{}{}:
		defer func() { <-accountLockInit }()
	case <-ctx.Done():
		return ctx.Err()
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0600)
	if errors.Is(err, os.ErrExist) {
		return nil
	}
	if err != nil {
		return err
	}
	return f.Close()
}

func openAccountLock(ctx context.Context, home, name string) (*sql.DB, error) {
	cache := filepath.Join(home, ".token-meter", "cache")
	if err := os.MkdirAll(cache, 0700); err != nil {
		return nil, err
	}
	path := filepath.Join(cache, name)
	if err := initAccountLock(ctx, path); err != nil {
		return nil, err
	}
	return sql.Open("sqlite", sqliteFile(path)+"?mode=rw&_txlock=immediate&_pragma=busy_timeout(200)")
}

func refresh(ctx context.Context, home, only string, force bool, plugins map[string]collector) error {
	if !filepath.IsAbs(home) {
		return errors.New("额度服务需要绝对的用户目录")
	}
	requested := time.Now()
	tx, release, err := acquireAccountLock(ctx, home, refreshLock)
	if err != nil {
		return err
	}
	defer release()
	if _, err = tx.ExecContext(ctx, "CREATE TABLE IF NOT EXISTS attempts(provider TEXT PRIMARY KEY, finished INTEGER NOT NULL, source_stamp INTEGER NOT NULL)"); err != nil {
		return err
	}
	config, err := readPreferences(ctx, home)
	if err != nil {
		return err
	}
	if err := reconcileAntigravity(home, only, config.providers); err != nil {
		// Terminal capture is optional and independent of active quota queries.
		log.Printf("Antigravity 终端状态栏接入失败: %v", err)
	}
	requestedProvider := only
	path := snapshotPath(home)
	previous, err := loadSnapshots(path)
	if err != nil {
		var syntax *json.SyntaxError
		var typeError *json.UnmarshalTypeError
		if !errors.As(err, &syntax) && !errors.As(err, &typeError) && !errors.Is(err, errResponseSize) {
			return err
		}
		// The cache is rebuildable. A damaged cache requires all enabled accounts
		// even when a single account originally requested a manual refresh.
		only = ""
		force = true
		previous = nil
	}
	byID := make(map[string]Snapshot, len(previous))
	for _, s := range previous {
		byID[s.ProviderID] = s
	}
	// Record the stamp before fetching. If another terminal writes a status line
	// while providers are in flight, the next tick will consume that newer input.
	stamps := make(map[string]int64)
	for _, p := range config.providers {
		if p.Type == "antigravity" && p.Enabled {
			if info, err := os.Stat(agyReadingPath(home)); err == nil {
				stamps[p.ID] = info.ModTime().UnixNano()
			}
		}
	}
	pending, err := config.dueProviders(ctx, tx, home, only, byID, stamps, requested, force)
	if err != nil {
		return err
	}
	results := collectPending(ctx, Environment{Home: home, Force: force}, pending, byID, plugins)
	if err := ctx.Err(); err != nil {
		return err
	}
	var requestedErr error
	freshCodex := make(map[string]bool)
	for i, s := range results {
		if pending[i].Type == "codex" {
			if s.Status == "ok" {
				freshCodex[s.ProviderID] = true
			} else if s.ProviderID == requestedProvider {
				requestedErr = errors.New(s.Message)
			}
		} else if pending[i].Type == "antigravity" && s.ProviderID == requestedProvider && s.Status != "ok" && s.Message != "" {
			requestedErr = errors.New(s.Message)
		}
		byID[s.ProviderID] = s
	}

	// An account can be disabled while its request is in flight.
	config, err = readPreferences(ctx, home)
	if err != nil {
		return err
	}
	current := make([]Snapshot, 0, len(config.providers))
	var readings []codexReading
	for _, p := range config.providers {
		s, ok := byID[p.ID]
		if !ok || !p.Enabled {
			continue
		}
		current = append(current, s)
		if !freshCodex[p.ID] {
			continue
		}
		reading := codexReading{index: len(current) - 1, isolateConflict: p.ID != requestedProvider}
		// Another provider may have taken longer. The current login
		// can supply display text only for its own official reading.
		if s.codexAccount != "" {
			if hash, email := CodexLogin(home); hash == s.codexAccount {
				reading.email = email
			}
		}
		readings = append(readings, reading)
	}
	if len(results) > 0 || len(current) != len(previous) {
		if err = saveReadings(ctx, home, previous, current, readings...); err != nil {
			return err
		}
	}
	now := time.Now().UnixNano()
	for _, s := range results {
		if _, err = tx.ExecContext(ctx, "INSERT INTO attempts(provider,finished,source_stamp) VALUES (?,?,?) ON CONFLICT(provider) DO UPDATE SET finished=excluded.finished,source_stamp=excluded.source_stamp", s.ProviderID, now, stamps[s.ProviderID]); err != nil {
			return err
		}
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	return requestedErr
}

func reconcileAntigravity(home, only string, providers []Provider) error {
	selected := only == ""
	enabled := false
	for _, p := range providers {
		if p.Type == "antigravity" {
			selected = selected || only == p.ID
			enabled = enabled || p.Enabled
		}
	}
	if !selected {
		return nil
	}
	// A refresh can maintain or remove an existing integration, but must
	// never take over a user's status line or guess a missing backup.
	if _, err := os.Stat(agyConnectionPath(home)); os.IsNotExist(err) {
		if enabled {
			return nil
		}
		// Active queries also create caches on machines without a hook.
		return agyWithLock(home, func() error {
			var cleanupErr error
			for _, path := range []string{agyReadingPath(home), agyAccountPath(home)} {
				if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
					cleanupErr = errors.Join(cleanupErr, err)
				}
			}
			return cleanupErr
		})
	} else if err != nil {
		return err
	}
	executable := ""
	if enabled {
		name := "token-meter"
		if runtime.GOOS == "windows" {
			name += ".exe"
		}
		executable = filepath.Join(home, ".token-meter", "node", "launcher", name)
		if info, err := os.Stat(executable); err != nil || !info.Mode().IsRegular() {
			executable, err = os.Executable()
			if err != nil {
				return err
			}
		}
	}
	return AntigravityHook(home, executable, enabled)
}

func (config preferences) dueProviders(ctx context.Context, tx *sql.Tx, home, only string, byID map[string]Snapshot, stamps map[string]int64, requested time.Time, force bool) ([]Provider, error) {
	matched := only == ""
	var pending []Provider
	for _, p := range config.providers {
		if only != "" && p.ID != only {
			continue
		}
		matched = true
		if !p.Enabled {
			if only != "" {
				return nil, fmt.Errorf("供应商 %s 的额度查询已关闭", p.ID)
			}
			continue
		}
		var finished, sourceStamp int64
		err := tx.QueryRowContext(ctx, "SELECT finished,source_stamp FROM attempts WHERE provider=?", p.ID).Scan(&finished, &sourceStamp)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return nil, err
		}
		previous, cached := byID[p.ID]
		lastRefresh := time.Unix(0, finished)
		age := time.Since(lastRefresh)
		if cached && sourceStamp == stamps[p.ID] && age >= 0 {
			if !lastRefresh.Before(requested) {
				// Processes sharing this lock can have different CODEX_HOME
				// or Hermes logins. Re-read if the result cannot be matched.
				if only == "" || p.Type != "codex" || previous.canReuseCodexReading(home) {
					continue
				}
			} else if !force && age < config.interval &&
				(p.Type != "antigravity" || !readAGYAccount(home).checkBecameDue(lastRefresh, requested)) {
				continue
			}
		}
		pending = append(pending, p)
	}
	if !matched {
		return nil, fmt.Errorf("未知额度供应商 %q", only)
	}
	return pending, nil
}

func (s Snapshot) canReuseCodexReading(home string) bool {
	return s.Status == "ok" && s.codexAccount != "" && s.hermesCodexAccount == "" &&
		s.codexAccount == codexIdentity(codexAuthHome(home))
}

func collectPending(ctx context.Context, env Environment, pending []Provider, byID map[string]Snapshot, plugins map[string]collector) []Snapshot {
	results := make([]Snapshot, len(pending))
	var workers sync.WaitGroup
	work := make(chan int)
	for range min(4, len(pending)) {
		workers.Go(func() {
			for i := range work {
				p := pending[i]
				if ctx.Err() == nil {
					results[i] = collectAccount(ctx, env, p, byID[p.ID], plugins[p.Type])
				}
			}
		})
	}
	for i := range pending {
		work <- i
	}
	close(work)
	workers.Wait()
	return results
}

func collectAccount(ctx context.Context, env Environment, p Provider, previous Snapshot, fn collector) Snapshot {
	s := NewSnapshot(p)
	queryErr := errors.New("不支持的额度来源")
	if fn != nil {
		run, cancel := context.WithTimeout(ctx, 100*time.Second)
		s, queryErr = fn(run, env, p)
		cancel()
	}
	s.normalize(p)
	if queryErr != nil {
		if s.Status == "" || s.Status == "ok" {
			s.Status = "error"
		}
		if s.Message == "" {
			s.Message = accountError(p, queryErr)
		}
	} else if s.Status == "" {
		s.Status = "ok"
	}
	if p.Type == "codex" && (s.Status != "ok" || s.codexReadingOwner() == "") {
		return s.failedCodexReading()
	}
	if p.Type == "antigravity" {
		// This provider receives independent live status-line observations and expires
		// individual buckets itself, including when opening the upstream CLI fails.
		if s.agyQuota != nil {
			s.agyQuota.SnapshotDigest = agyQuotaDigest(s)
		}
		return s
	}
	return mergeSnapshot(time.Now(), previous, s)
}

func accountError(p Provider, err error) string {
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		return p.DisplayName + " 额度查询超时"
	case errors.Is(err, context.Canceled):
		return p.DisplayName + " 额度查询已取消"
	}
	// Commands and HTTP client errors can contain complete URLs or stderr. Only
	// explicit, single-line provider diagnostics should enter a user-visible file.
	msg := strings.TrimSpace(err.Error())
	if msg == "" || len(msg) > 480 || strings.ContainsAny(msg, "\r\n") ||
		strings.Contains(msg, "://") || strings.Contains(strings.ToLower(msg), "bearer ") {
		return p.DisplayName + " 暂时无法读取额度"
	}
	return msg
}
