package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
)

func TestHistoryProjectionKeepsDesktopAndRemoteRowsApart(t *testing.T) {
	s := testStore(t)
	minute := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC).Unix()
	insertMinute(t, s, "openclaw.jsonl", "claw-1", "openclaw", "model", minute, 11)
	insertMinute(t, s, "codex.jsonl", "codex-1", "codex", "gpt", minute, 22)
	check(t, s.projectHistory())
	assertFine(t, s, "openclaw", "cli", 11)
	assertFine(t, s, "codex", "cli", 22)

	desktop := filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")
	writeDesktopLedger(t, desktop, minute*1000)
	check(t, s.projectHistory())
	assertFine(t, s, "openclaw", "cli", 11)
	if countFine(t, s, "codex", "cli") != 0 {
		t.Fatal("desktop ledger present: CLI codex minutes must not be projected again")
	}
	assertFine(t, s, "codex", "desktop", 7)

	_, err := s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,events,daily)
		VALUES('remote-peer',?,'codex','gpt','','cli',3,0,0,0,0,1,0)`, minute)
	check(t, err)
	_, err = s.db.Exec(`DELETE FROM samples WHERE file='openclaw.jsonl'; DELETE FROM sample_minute WHERE file='openclaw.jsonl'`)
	check(t, err)
	check(t, s.projectHistory())
	if countFine(t, s, "openclaw", "cli") != 0 {
		t.Fatal("removed local minute still projected")
	}
	var remote, deleted int
	check(t, s.db.QueryRow(`SELECT count(*) FROM fine_usage WHERE device='remote-peer'`).Scan(&remote))
	check(t, s.db.QueryRow(`SELECT count(*) FROM history_log WHERE kind='fine-delete'`).Scan(&deleted))
	if remote != 1 || deleted == 0 {
		t.Fatalf("remote=%d fine-delete=%d", remote, deleted)
	}
}

func TestHistoryLeavesPreEpochUsageUnstamped(t *testing.T) {
	s := testStore(t)
	minute := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC).Unix()
	check(t, s.set("history.epoch", "1893456000"))
	_, err := s.db.Exec(`INSERT INTO account_identity(provider, account_hash, email, observed) VALUES('codex','h1','person@example.com',?)`, minute-60)
	check(t, err)
	insertMinute(t, s, "codex.jsonl", "codex-1", "codex", "gpt", minute, 9)
	check(t, s.projectHistory())
	var hash string
	check(t, s.db.QueryRow(`SELECT account_hash FROM fine_usage WHERE agent='codex'`).Scan(&hash))
	if hash != "" {
		t.Fatalf("pre-epoch usage stamped with %q", hash)
	}
	check(t, s.set("history.epoch", "1"))
	check(t, s.projectHistory())
	check(t, s.db.QueryRow(`SELECT account_hash FROM fine_usage WHERE agent='codex'`).Scan(&hash))
	if hash != "h1" {
		t.Fatalf("post-epoch hash = %q", hash)
	}
}

func TestQuotaReadsIgnoreFailuresAndDuplicateSeconds(t *testing.T) {
	s := testStore(t)
	at := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	used, left := 10.0, 90.0
	snap := account.Snapshot{
		ProviderID: "codex", DisplayName: "Codex", Status: "error", FetchedAt: at.Format(time.RFC3339Nano),
		Groups: []account.Group{{Items: []account.Metric{{
			ID: "5h", Label: "5 小时", Kind: "quota", UsedPercent: &used, RemainingPercent: &left,
		}}}},
	}
	check(t, s.recordQuotaSnapshots([]account.Snapshot{snap}))
	if quotaRows(t, s) != 0 {
		t.Fatal("an error status wrote a quota reading")
	}
	check(t, account.RememberIdentity(s.home, "codex", "h1", "person@example.com", at.Add(-time.Minute)))
	snap.Status = "warning"
	check(t, s.recordQuotaSnapshots([]account.Snapshot{snap}))
	check(t, s.recordQuotaSnapshots([]account.Snapshot{snap}))
	var hash string
	var n, logged int
	check(t, s.db.QueryRow(`SELECT count(*), coalesce(max(account_hash),'') FROM quota_read`).Scan(&n, &hash))
	check(t, s.db.QueryRow(`SELECT count(*) FROM history_log WHERE kind='quota'`).Scan(&logged))
	if n != 1 || logged != 1 || hash != "h1" {
		t.Fatalf("rows=%d logged=%d hash=%q", n, logged, hash)
	}
	assertQuotaOmitsEmail(t, s)
}

func TestWindowReportKeepsBalanceAndIgnoresAccountFilters(t *testing.T) {
	s := testStore(t)
	now := time.Now().UTC().Truncate(time.Second)
	first := now.Add(-2 * time.Hour)
	last := now.Add(-time.Minute)
	reset := now.Add(3 * time.Hour)
	minutes := 300
	check(t, account.RememberIdentity(s.home, "codex", "h1", "person@example.com", first.Add(-time.Minute)))
	percent := func(at time.Time, used, left float64) account.Snapshot {
		return account.Snapshot{
			ProviderID: "codex", DisplayName: "Codex", Status: "ok", FetchedAt: at.Format(time.RFC3339Nano),
			Groups: []account.Group{{Title: "Codex", Items: []account.Metric{{
				ID: "5h", Label: "5 小时", Kind: "quota", UsedPercent: &used, RemainingPercent: &left,
				ResetAt: reset.Format(time.RFC3339Nano), WindowDurationMinutes: &minutes,
			}}}},
		}
	}
	check(t, s.recordQuotaSnapshots([]account.Snapshot{
		percent(first, 20, 80),
		percent(last, 50, 50),
		{
			ProviderID: "zhipu", DisplayName: "智谱", Status: "ok", FetchedAt: now.Format(time.RFC3339Nano),
			Groups: []account.Group{{Items: []account.Metric{{
				ID: "balance", Label: "余额", Kind: "balance", RemainingAmount: "12.50", Unit: "CNY",
			}}}},
		},
	}))
	_, err := s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,events,daily)
		VALUES(?,?, 'codex','gpt','h1','cli',300000,0,0,0,0,1,0)`, s.id, first.Unix()/300*300)
	check(t, err)
	report, err := s.windowReport(windowFilter{model: "other-model"})
	check(t, err)
	var codex, zhipu *windowAccount
	for i := range report.Accounts {
		switch report.Accounts[i].Provider {
		case "codex":
			codex = &report.Accounts[i]
		case "zhipu":
			zhipu = &report.Accounts[i]
		}
	}
	if codex == nil || codex.Label != "person@example.com" || codex.Tokens != 0 || len(codex.Windows) != 1 {
		t.Fatalf("codex account = %+v", codex)
	}
	window := codex.Windows[0]
	if !window.PartialStart || window.OfficialUsed == nil || *window.OfficialUsed != 50 || window.ObservedSpan == nil || *window.ObservedSpan != 30 {
		t.Fatalf("window span = %+v", window)
	}
	if window.Tokens != 300_000 || window.FullTokens == nil || *window.FullTokens != 1_000_000 {
		t.Fatalf("filter changed the window numerator: %+v", window)
	}
	if zhipu == nil || len(zhipu.Windows) != 0 || len(zhipu.Balances) != 1 || zhipu.Balances[0].Amount != "12.50" || zhipu.Balances[0].Unit != "CNY" {
		t.Fatalf("balance = %+v", zhipu)
	}
}

func TestQuoteOverlaysCustomRate(t *testing.T) {
	catalog, err := decodeCatalog([]byte(`{"schemaVersion":2,"models":{"gpt":{"inputPerMTok":2,"outputPerMTok":8,"cacheReadPerMTok":0.5}}}`))
	check(t, err)
	input := 4.0
	got, ok := catalog.quote("gpt", map[string]customRate{"gpt": {InputPerMTok: &input}})
	if !ok || got.InputPerMTok == nil || *got.InputPerMTok != 4 || got.OutputPerMTok == nil || *got.OutputPerMTok != 8 || got.CacheReadPerMTok == nil || *got.CacheReadPerMTok != 0.5 {
		t.Fatalf("quote = %+v ok=%v", got, ok)
	}
	if _, ok = catalog.quote("missing", nil); ok {
		t.Fatal("missing model was quoted")
	}
	grok, err := decodeCatalog([]byte(`{"schemaVersion":2,"models":{"grok-4.6":{"inputPerMTok":2,"outputPerMTok":6,"cacheReadPerMTok":0.5,"cacheWrite5mPerMTok":0}}}`))
	check(t, err)
	got, ok = grok.quote("grok-4.6-build", nil)
	if !ok || got.InputPerMTok == nil || *got.InputPerMTok != 2 || got.OutputPerMTok == nil || *got.OutputPerMTok != 6 {
		t.Fatalf("build alias = %+v ok=%v", got, ok)
	}
	if _, ok = grok.quote("grok-4.7-build-fast", nil); ok {
		t.Fatal("fast was quoted from the base card")
	}
}

func TestWindowReportGroupsMachinesBySavedAccount(t *testing.T) {
	s := testStore(t)
	minute := time.Now().UTC().Truncate(time.Second).Unix() / 300 * 300
	for _, row := range []struct {
		device string
		tokens int
	}{{"machine-a", 10}, {"machine-b", 20}, {"machine-c", 30}} {
		_, err := s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,events,daily)
			VALUES(?,?, 'codex','gpt','','cli',?,0,0,0,0,1,0)`, row.device, minute, row.tokens)
		check(t, err)
	}
	check(t, os.MkdirAll(filepath.Join(s.home, ".token-meter"), 0o700))
	check(t, os.WriteFile(filepath.Join(s.home, ".token-meter", "window-accounts.json"),
		[]byte(`{"deviceAccounts":{"codex":{"machine-a":"家里","machine-b":"家里"}}}`), 0o600))
	report, err := s.windowReport(windowFilter{})
	check(t, err)
	var home, shared *windowAccount
	for i := range report.Groups {
		switch report.Groups[i].Label {
		case "家里":
			home = &report.Groups[i]
		case "未指定":
			shared = &report.Groups[i]
		}
	}
	if home == nil || home.Tokens != 30 || len(home.Devices) != 2 || home.Input != 30 {
		t.Fatalf("labeled group = %+v", home)
	}
	if shared == nil || shared.Tokens != 30 || len(shared.Devices) != 1 {
		t.Fatalf("shared group = %+v", shared)
	}
}

func TestHistorySignatureIsSeparateFromDailySnapshots(t *testing.T) {
	s := testStore(t)
	check(t, s.publish([]Bucket{{Day: "2026-11-30", Agent: "codex", Model: "gpt", Counts: Counts{Input: 7}}}, nil, 0))
	before := replicaSnapshot(t, s)
	insertMinute(t, s, "codex.jsonl", "codex-1", "codex", "gpt", time.Now().Unix()/300*300, 4)
	check(t, s.projectHistory())
	after := replicaSnapshot(t, s)
	if after.Buckets[0].Input != 7 || after.Revision != before.Revision {
		t.Fatalf("history rewrote the daily snapshot: before=%+v after=%+v", before.Buckets, after.Buckets)
	}
	env, err := s.signedHistory(0, 10)
	check(t, err)
	if _, err = verify(env); err == nil {
		t.Fatal("history envelope passed the daily snapshot verifier")
	}
	batch, err := verifyHistory(env)
	check(t, err)
	if batch.Protocol != 2 || batch.Origin != s.id || len(batch.Ops) == 0 {
		t.Fatalf("batch = %+v", batch)
	}
	other := testStore(t)
	check(t, other.applyHistory(context.Background(), s.id, batch))
	var input int64
	check(t, other.db.QueryRow(`SELECT input FROM fine_usage`).Scan(&input))
	if input != 4 {
		t.Fatalf("applied input = %d", input)
	}
	var peerBuckets int
	check(t, other.db.QueryRow(`SELECT count(*) FROM replicas`).Scan(&peerBuckets))
	if peerBuckets != 0 {
		t.Fatal("applying history created a daily snapshot")
	}
}

func TestOldPeerHistory404DoesNotFail(t *testing.T) {
	s := testStore(t)
	peer := testStore(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/history" {
			http.NotFound(w, r)
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()
	if err := s.pullHistory(context.Background(), srv.Client(), peer.id, srv.URL+"/v1/"); err != nil {
		t.Fatal(err)
	}
}

func insertMinute(t *testing.T, s *Store, file, id, agent, model string, minute, input int64) {
	t.Helper()
	_, err := s.db.Exec(`INSERT INTO samples(file,id,day,agent,model,input,output,hit,written,cost,unknown_cost,events)
		VALUES(?,?, '2026-11-30',?,?, ?,0,0,0,0,0,1)`, file, id, agent, model, input)
	check(t, err)
	_, err = s.db.Exec(`INSERT INTO sample_minute(file,id,minute) VALUES(?,?,?)`, file, id, minute)
	check(t, err)
}

func writeDesktopLedger(t *testing.T, path string, observedMs int64) {
	t.Helper()
	check(t, os.MkdirAll(filepath.Dir(path), 0700))
	db, err := sql.Open("sqlite", sqlitePath(path))
	check(t, err)
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE agent_sessions(id INTEGER PRIMARY KEY, provider_id TEXT, source_kind TEXT);
		CREATE TABLE usage_events(session_id INTEGER, observed_epoch_ms INTEGER, model_canonical TEXT,
			tokens_input INTEGER, tokens_output INTEGER, tokens_cache_read INTEGER,
			tokens_cache_write_5m INTEGER, tokens_cache_write_1h INTEGER, cost_usd_micros INTEGER);
		INSERT INTO agent_sessions VALUES(1,'codex','codex');
		INSERT INTO usage_events VALUES(1,?, 'gpt', 7,0,0,0,0,0)`, observedMs)
	check(t, err)
}

func assertFine(t *testing.T, s *Store, agent, source string, input int64) {
	t.Helper()
	var got int64
	err := s.db.QueryRow(`SELECT input FROM fine_usage WHERE agent=? AND source=?`, agent, source).Scan(&got)
	if err != nil || got != input {
		t.Fatalf("%s/%s input = %d (%v)", agent, source, got, err)
	}
}

func countFine(t *testing.T, s *Store, agent, source string) int {
	t.Helper()
	var n int
	check(t, s.db.QueryRow(`SELECT count(*) FROM fine_usage WHERE agent=? AND source=?`, agent, source).Scan(&n))
	return n
}

func quotaRows(t *testing.T, s *Store) int {
	t.Helper()
	var n int
	check(t, s.db.QueryRow(`SELECT count(*) FROM quota_read`).Scan(&n))
	return n
}

func replicaSnapshot(t *testing.T, s *Store) Snapshot {
	t.Helper()
	var body []byte
	check(t, s.db.QueryRow(`SELECT body FROM replicas WHERE id=?`, s.id).Scan(&body))
	var env Envelope
	check(t, json.Unmarshal(body, &env))
	snap, err := verify(env)
	check(t, err)
	return snap
}

func assertQuotaOmitsEmail(t *testing.T, s *Store) {
	t.Helper()
	rows, err := s.db.Query(`SELECT provider, account_hash, alias, window_id, label, balance, balance_unit FROM quota_read`)
	check(t, err)
	defer rows.Close()
	for rows.Next() {
		var provider, hash, alias, windowID, label, balance, unit string
		check(t, rows.Scan(&provider, &hash, &alias, &windowID, &label, &balance, &unit))
		joined := strings.Join([]string{provider, hash, alias, windowID, label, balance, unit}, " ")
		if strings.Contains(joined, "@") {
			t.Fatalf("quota reading contains an email: %s", joined)
		}
	}
	check(t, rows.Err())
}
