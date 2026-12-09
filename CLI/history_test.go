package main

import (
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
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
	_, err := s.db.Exec(`INSERT INTO account_identity(provider, device, account_hash, email, observed) VALUES('codex',?,'h1','person@example.com',?)`, s.id, minute-60)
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
	_, err = db.Exec(`CREATE TABLE agent_sessions(id INTEGER PRIMARY KEY, provider_id TEXT, source_kind TEXT, source_session_key TEXT, session_started_at TEXT);
		CREATE TABLE usage_events(session_id INTEGER, observed_epoch_ms INTEGER, model_canonical TEXT,
			tokens_input INTEGER, tokens_output INTEGER, tokens_cache_read INTEGER,
			tokens_cache_write_5m INTEGER, tokens_cache_write_1h INTEGER, cost_usd_micros INTEGER);
		INSERT INTO agent_sessions VALUES(1,'codex','codex','codex-session',NULL);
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

func TestPeerIdentityDoesNotOverwriteLocalAttributionAndRepairsV3(t *testing.T) {
	local, peer := testStore(t), testStore(t)
	check(t, local.set("history.epoch", "1"))
	check(t, peer.set("history.epoch", "1"))

	t0 := time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)
	t1 := t0.Add(10 * time.Minute)
	t2 := t0.Add(20 * time.Minute)
	check(t, account.RememberIdentity(local.home, "codex", "local-hash", "local@example.com", t0))
	check(t, account.RememberIdentity(peer.home, "codex", "peer-hash", "peer@example.com", t1))
	check(t, local.importIdentityFile())
	check(t, peer.importIdentityFile())

	// Sync peer's newer login into local.
	env, err := peer.signedHistory(0, 100)
	check(t, err)
	batch, err := verifyHistory(env)
	check(t, err)
	check(t, local.applyHistory(context.Background(), peer.id, batch))

	// Local records a new quota reading and local fine usage after peer's login timestamp.
	used, left := 20.0, 80.0
	check(t, local.recordQuotaSnapshots([]account.Snapshot{{
		ProviderID: "codex", DisplayName: "Codex", Status: "ok", FetchedAt: t2.Format(time.RFC3339Nano),
		Groups: []account.Group{{Items: []account.Metric{{
			ID: "5h", Label: "5 小时", Kind: "quota", UsedPercent: &used, RemainingPercent: &left,
		}}}},
	}}))
	insertMinute(t, local, "codex.jsonl", "local-1", "codex", "gpt-5", t2.Unix()/300*300, 100)
	check(t, local.projectHistory())

	var quotaHash, fineHash string
	check(t, local.db.QueryRow(`SELECT account_hash FROM quota_read WHERE device=? AND window_id='5h'`, local.id).Scan(&quotaHash))
	check(t, local.db.QueryRow(`SELECT account_hash FROM fine_usage WHERE device=? AND agent='codex'`, local.id).Scan(&fineHash))
	if quotaHash != "local-hash" || fineHash != "local-hash" {
		t.Fatalf("peer identity polluted local rows: quotaHash=%q fineHash=%q", quotaHash, fineHash)
	}

	// Simulate an upgraded v3 database whose local rows were previously polluted with peer-hash.
	_, err = local.db.Exec(`UPDATE quota_read SET account_hash='peer-hash' WHERE device=?`, local.id)
	check(t, err)
	_, err = local.db.Exec(`UPDATE fine_usage SET account_hash='peer-hash' WHERE device=?`, local.id)
	check(t, err)
	check(t, local.projectHistory())
	check(t, local.db.QueryRow(`SELECT account_hash FROM quota_read WHERE device=? AND window_id='5h'`, local.id).Scan(&quotaHash))
	check(t, local.db.QueryRow(`SELECT account_hash FROM fine_usage WHERE device=? AND agent='codex'`, local.id).Scan(&fineHash))
	if quotaHash != "local-hash" || fineHash != "local-hash" {
		t.Fatalf("repair failed: quotaHash=%q fineHash=%q", quotaHash, fineHash)
	}

	// Verify the repaired quota row replicates and overwrites the stale row on peer.
	localEnv, err := local.signedHistory(0, 100)
	check(t, err)
	localBatch, err := verifyHistory(localEnv)
	check(t, err)
	check(t, peer.applyHistory(context.Background(), local.id, localBatch))
	var peerCopyHash string
	check(t, peer.db.QueryRow(`SELECT account_hash FROM quota_read WHERE device=? AND window_id='5h'`, local.id).Scan(&peerCopyHash))
	if peerCopyHash != "local-hash" {
		t.Fatalf("peer copy quota hash = %q, want local-hash", peerCopyHash)
	}
}

func TestFineUsageOnlySuppressesMatchingDailyDayAgentModel(t *testing.T) {
	s := testStore(t)
	peer := testStore(t)
	check(t, peer.publish([]Bucket{
		{Day: "2026-11-27", Agent: "codex", Model: "gpt-5", Counts: Counts{Input: 500, CostMicros: 2_000_000, Events: 1}},
		{Day: "2026-11-30", Agent: "hermes", Model: "m1", Counts: Counts{Input: 100, CostMicros: 500_000, Events: 1}},
	}, nil, 0))
	var rev int64
	var rawEnv []byte
	check(t, peer.db.QueryRow(`SELECT revision, body FROM replicas WHERE id=?`, peer.id).Scan(&rev, &rawEnv))
	_, err := s.db.Exec(`INSERT INTO replicas(id, revision, body) VALUES(?, ?, ?)`, peer.id, rev, rawEnv)
	check(t, err)

	fineAt := time.Date(2026, 11, 30, 12, 0, 0, 0, time.Local).UTC().Unix() / 300 * 300
	_, err = s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,unknown_cost,events,daily)
		VALUES(?,?, 'hermes','m1','','cli',120,0,0,0,600000,0,1,0)`, peer.id, fineAt)
	check(t, err)

	report, err := s.windowReport(windowFilter{})
	check(t, err)
	gotModels := map[string]int64{}
	for _, m := range report.Models {
		if m.DeviceID == peer.id {
			gotModels[m.Model] = m.Tokens
		}
	}
	if gotModels["gpt-5"] != 500 {
		t.Fatalf("older codex daily snapshot was hidden by unrelated fine row: models=%+v", report.Models)
	}
	if gotModels["m1"] != 120 {
		t.Fatalf("covered daily snapshot was double-counted or dropped: models=%+v", report.Models)
	}
}

func TestFiveMinutePartialUnpricedUsageSkipsCostValuationButKeepsTokens(t *testing.T) {
	s := testStore(t)
	check(t, s.set("history.epoch", "1"))
	now := time.Now().UTC().Truncate(5 * time.Minute)
	t0 := now.Add(-20 * time.Minute)
	t1 := now.Add(-10 * time.Minute)
	reset := now.Add(4 * time.Hour)
	mins := 300
	check(t, account.RememberIdentity(s.home, "codex", "h1", "person@example.com", t0.Add(-time.Minute)))
	mkSnap := func(at time.Time, used, left float64) account.Snapshot {
		return account.Snapshot{
			ProviderID: "codex", DisplayName: "Codex", Status: "ok", FetchedAt: at.Format(time.RFC3339Nano),
			Groups: []account.Group{{Items: []account.Metric{{
				ID: "5h", Label: "5 小时", Kind: "quota", UsedPercent: &used, RemainingPercent: &left,
				ResetAt: reset.Format(time.RFC3339Nano), WindowDurationMinutes: &mins,
			}}}},
		}
	}
	check(t, s.recordQuotaSnapshots([]account.Snapshot{mkSnap(t0, 0, 100), mkSnap(t1, 5, 95)}))

	// Same 5-min bucket with 100 priced tokens ($1) + 50 unpriced tokens (cost_usd_micros IS NULL) in desktop ledger.
	bucket := t0.Add(5 * time.Minute).Unix()
	desktop := filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")
	check(t, os.MkdirAll(filepath.Dir(desktop), 0o700))
	db, err := sql.Open("sqlite", sqlitePath(desktop))
	check(t, err)
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE agent_sessions(id INTEGER PRIMARY KEY, provider_id TEXT, source_kind TEXT, source_session_key TEXT, session_started_at TEXT);
		CREATE TABLE usage_events(session_id INTEGER, observed_epoch_ms INTEGER, model_canonical TEXT,
			tokens_input INTEGER, tokens_output INTEGER, tokens_cache_read INTEGER,
			tokens_cache_write_5m INTEGER, tokens_cache_write_1h INTEGER, cost_usd_micros INTEGER);
		INSERT INTO agent_sessions VALUES(1,'codex','codex','codex-session',NULL);
		INSERT INTO usage_events VALUES(1,?, 'gpt-5', 100,0,0,0,0,1000000),
			(1,?, 'gpt-5', 50,0,0,0,0,NULL)`, bucket*1000, (bucket+60)*1000)
	check(t, err)

	check(t, s.projectHistory())
	report, err := s.windowReport(windowFilter{details: true})
	check(t, err)
	var codex *windowAccount
	for i := range report.Groups {
		if report.Groups[i].Provider == "codex" {
			codex = &report.Groups[i]
		}
	}
	if codex == nil || len(codex.Windows) != 1 {
		t.Fatalf("codex group = %+v", codex)
	}
	w := codex.Windows[0]
	if w.Valuation == nil || w.Valuation.FullCostMicros != nil || w.WorthMedianMicros != nil || w.FullCostMicros != nil {
		t.Fatalf("partial unpriced bucket produced a cost estimate: %+v val=%+v", w, w.Valuation)
	}
	if w.Valuation.FullTokens == nil || *w.Valuation.FullTokens != 3_000 {
		t.Fatalf("tokens should still be estimated as 3000, got %+v", w.Valuation)
	}
}

func TestQoderPreservesCreditsAlongsidePercentAndProtectsMultiStream(t *testing.T) {
	s := testStore(t)
	check(t, s.set("history.epoch", "1"))
	t0 := time.Now().UTC().Truncate(5 * time.Minute).Add(-30 * time.Minute)
	t1 := t0.Add(15 * time.Minute)
	uPlan0, rPlan0 := 4.0, 96.0
	uPlan1, rPlan1 := 10.0, 90.0
	uAddon0, rAddon0 := 20.0, 80.0
	uAddon1, rAddon1 := 30.0, 70.0
	check(t, s.recordQuotaSnapshots([]account.Snapshot{
		{
			ProviderID: "qoder", DisplayName: "Qoder", Status: "ok", FetchedAt: t0.Format(time.RFC3339Nano),
			Groups: []account.Group{{Title: "Qoder", Items: []account.Metric{
				{ID: "qoder-plan", Label: "套餐", Kind: "quota", UsedPercent: &uPlan0, RemainingPercent: &rPlan0, RemainingAmount: "288", UsedAmount: "12", TotalAmount: "300", Unit: "Credits"},
				{ID: "qoder-addon", Label: "加购", Kind: "quota", UsedPercent: &uAddon0, RemainingPercent: &rAddon0, RemainingAmount: "80", UsedAmount: "20", TotalAmount: "100", Unit: "Credits"},
			}}},
		},
		{
			ProviderID: "qoder", DisplayName: "Qoder", Status: "ok", FetchedAt: t1.Format(time.RFC3339Nano),
			Groups: []account.Group{{Title: "Qoder", Items: []account.Metric{
				{ID: "qoder-plan", Label: "套餐", Kind: "quota", UsedPercent: &uPlan1, RemainingPercent: &rPlan1, RemainingAmount: "270", UsedAmount: "30", TotalAmount: "300", Unit: "Credits"},
				{ID: "qoder-addon", Label: "加购", Kind: "quota", UsedPercent: &uAddon1, RemainingPercent: &rAddon1, RemainingAmount: "70", UsedAmount: "30", TotalAmount: "100", Unit: "Credits"},
			}}},
		},
	}))
	_, err := s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,unknown_cost,events,daily)
		VALUES(?,?, 'qoder','qoder-model','','cli',5000,0,0,0,5000000,0,1,0)`, s.id, t0.Add(5*time.Minute).Unix())
	check(t, err)

	report, err := s.windowReport(windowFilter{details: true})
	check(t, err)
	var qoder *windowAccount
	for i := range report.Groups {
		if report.Groups[i].Provider == "qoder" {
			qoder = &report.Groups[i]
		}
	}
	if qoder == nil {
		t.Fatalf("missing qoder group in %+v", report.Groups)
	}
	if len(qoder.Windows) != 0 {
		t.Fatalf("credit-backed qoder pools should not leak into percentage windows: %+v", qoder.Windows)
	}
	if len(qoder.Balances) != 2 {
		t.Fatalf("expected 2 raw Qoder credit balances, got %+v", qoder.Balances)
	}
	for _, bal := range qoder.Balances {
		if !bal.IsCredit || bal.Unit != "Credits" || bal.Valuation != nil {
			t.Fatalf("multi-stream Qoder balance must preserve raw Credits without valuation: %+v", bal)
		}
	}
}

func TestHistoryV3ToV4MigrationPreservesRowsAndRepairsAttribution(t *testing.T) {
	s := testStore(t)
	t0 := time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)
	t1 := t0.Add(20 * time.Minute)
	check(t, account.RememberIdentity(s.home, "codex", "local-hash", "local@example.com", t0))

	// Downgrade schema to exact v3 layout with a polluted local quota row and peer identity row.
	_, err := s.db.Exec(`
		DROP TABLE fine_usage;
		CREATE TABLE fine_usage(
		  device TEXT NOT NULL, start INTEGER NOT NULL, agent TEXT NOT NULL, model TEXT NOT NULL,
		  account_hash TEXT NOT NULL DEFAULT '', source TEXT NOT NULL,
		  input INTEGER NOT NULL, output INTEGER NOT NULL, hit INTEGER NOT NULL, written INTEGER NOT NULL,
		  cost INTEGER NOT NULL, events INTEGER NOT NULL, daily INTEGER NOT NULL DEFAULT 0,
		  PRIMARY KEY(device, start, agent, model, account_hash, source));
		DROP TABLE account_identity;
		CREATE TABLE account_identity(
		  provider TEXT NOT NULL, account_hash TEXT NOT NULL, email TEXT NOT NULL DEFAULT '', observed INTEGER NOT NULL,
		  PRIMARY KEY(provider, account_hash, observed));
		PRAGMA user_version=3;`)
	check(t, err)
	_, err = s.db.Exec(`INSERT INTO account_identity(provider, account_hash, email, observed) VALUES('codex', 'peer-hash', 'peer@example.com', ?)`, t0.Add(5*time.Minute).Unix())
	check(t, err)
	_, err = s.db.Exec(`INSERT INTO quota_read(provider, account_hash, alias, device, window_id, label, observed, used_percent, remaining_percent)
		VALUES('codex', 'peer-hash', '', ?, '5h', '5h', ?, 15, 85)`, s.id, t1.Unix())
	check(t, err)
	check(t, s.db.Close())

	reopened, err := openStore(s.dir, s.home)
	check(t, err)
	defer reopened.db.Close()
	var version int
	check(t, reopened.db.QueryRow(`PRAGMA user_version`).Scan(&version))
	if version != 4 {
		t.Fatalf("user_version = %d, want 4", version)
	}
	check(t, reopened.projectHistory())
	var gotHash string
	check(t, reopened.db.QueryRow(`SELECT account_hash FROM quota_read WHERE device=? AND window_id='5h'`, reopened.id).Scan(&gotHash))
	if gotHash != "local-hash" {
		t.Fatalf("v3->v4 migration failed to repair local quota attribution: got %q, want local-hash", gotHash)
	}
}

func TestCodexLegacyIdentityMigrationUnifiesCrossDeviceReports(t *testing.T) {
	writeAuth := func(home, accountID, sub, userID, email string) {
		t.Helper()
		header := base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"none"}`))
		raw, err := json.Marshal(map[string]any{
			"sub":   sub,
			"email": email,
			"https://api.openai.com/auth": map[string]string{
				"chatgpt_account_id": accountID,
				"chatgpt_user_id":    userID,
			},
		})
		check(t, err)
		body, err := json.Marshal(map[string]any{"tokens": map[string]string{
			"account_id": accountID,
			"id_token":   header + "." + base64.RawURLEncoding.EncodeToString(raw) + ".sig",
		}})
		check(t, err)
		path := filepath.Join(home, ".codex", "auth.json")
		check(t, os.MkdirAll(filepath.Dir(path), 0o700))
		check(t, os.WriteFile(path, body, 0o600))
	}

	auth0Node := testStore(t)
	googleNode := testStore(t)
	writeAuth(auth0Node.home, "acct-shared", "auth0|user-a", "user-shared", "shared@example.com")
	writeAuth(googleNode.home, "acct-shared", "google-oauth2|user-b", "user-shared", "shared@example.com")

	canonical, legacyAuth0, email := account.CodexIdentity(auth0Node.home)
	canonical2, legacyGoogle, _ := account.CodexIdentity(googleNode.home)
	if canonical == "" || canonical != canonical2 || legacyAuth0 == "" || legacyGoogle == "" || legacyAuth0 == legacyGoogle {
		t.Fatalf("unexpected identities: (%q,%q) vs (%q,%q)", canonical, legacyAuth0, canonical2, legacyGoogle)
	}

	now := time.Now().UTC().Truncate(time.Minute)
	t0 := now.Add(-2 * time.Hour)
	t1 := now.Add(-30 * time.Minute)
	reset := now.Add(3 * time.Hour)
	dayStr := t1.In(time.Local).Format(time.DateOnly)
	bucket := t1.Unix() / 300 * 300

	seedLegacy := func(s *Store, name, legacy string, tokens int64) {
		t.Helper()
		check(t, s.set("name", name))
		check(t, s.set("history.epoch", strconv.FormatInt(t0.Add(-time.Hour).Unix(), 10)))
		check(t, account.RememberIdentity(s.home, "codex", legacy, email, t0))
		_, err := s.db.Exec(`INSERT INTO account_identity(provider, device, account_hash, email, observed) VALUES('codex', ?, ?, ?, ?)`,
			s.id, legacy, email, t0.Unix())
		check(t, err)
		_, err = s.db.Exec(`INSERT INTO quota_read(provider, account_hash, alias, device, window_id, label, observed, used_percent, remaining_percent, reset_at, duration_sec)
			VALUES('codex', ?, '', ?, 'codex-secondary', '7 天', ?, 40, 60, ?, 604800)`,
			legacy, s.id, t1.Unix(), reset.Unix())
		check(t, err)
		_, err = s.db.Exec(`INSERT INTO samples(file, id, day, agent, model, input, output, hit, written, cost, unknown_cost, events)
			VALUES('f1', 's1', ?, 'codex', 'gpt-5', ?, 0, 0, 0, 1000000, 0, 1)`, dayStr, tokens)
		check(t, err)
		_, err = s.db.Exec(`INSERT INTO sample_minute(file, id, minute) VALUES('f1', 's1', ?)`, bucket)
		check(t, err)
		_, err = s.db.Exec(`INSERT INTO fine_usage(device, start, agent, model, account_hash, source, input, output, hit, written, cost, unknown_cost, events, daily)
			VALUES(?, ?, 'codex', 'gpt-5', ?, 'cli', ?, 0, 0, 0, 1000000, 0, 1, 0)`, s.id, bucket, legacy, tokens)
		check(t, err)
	}

	seedLegacy(auth0Node, "MacStudio", legacyAuth0, 1000)
	seedLegacy(googleNode, "dev-forge", legacyGoogle, 2000)

	// Simulate pre-upgrade cross-device state where auth0Node already held googleNode's legacy rows.
	_, err := auth0Node.db.Exec(`INSERT INTO quota_read(provider, account_hash, alias, device, window_id, label, observed, used_percent, remaining_percent, reset_at, duration_sec)
		VALUES('codex', ?, '', ?, 'codex-secondary', '7 天', ?, 40, 60, ?, 604800)`,
		legacyGoogle, googleNode.id, t1.Unix(), reset.Unix())
	check(t, err)
	_, err = auth0Node.db.Exec(`INSERT INTO fine_usage(device, start, agent, model, account_hash, source, input, output, hit, written, cost, unknown_cost, events, daily)
		VALUES(?, ?, 'codex', 'gpt-5', ?, 'cli', 2000, 0, 0, 0, 1000000, 0, 1, 0)`, googleNode.id, bucket, legacyGoogle)
	check(t, err)

	// Upgrade runs projectHistory on both nodes and syncs googleNode's log into auth0Node.
	check(t, auth0Node.projectHistory())
	check(t, googleNode.projectHistory())
	batch, err := googleNode.historyBatch(0, historyPage)
	check(t, err)
	check(t, auth0Node.applyHistory(context.Background(), googleNode.id, batch))

	var staleLocalIdent, staleQuotas, staleFines int
	check(t, auth0Node.db.QueryRow(`SELECT count(*) FROM account_identity WHERE provider='codex' AND device=? AND account_hash=?`, auth0Node.id, legacyAuth0).Scan(&staleLocalIdent))
	check(t, auth0Node.db.QueryRow(`SELECT count(*) FROM quota_read WHERE provider='codex' AND account_hash IN (?,?)`, legacyAuth0, legacyGoogle).Scan(&staleQuotas))
	check(t, auth0Node.db.QueryRow(`SELECT count(*) FROM fine_usage WHERE agent='codex' AND account_hash IN (?,?)`, legacyAuth0, legacyGoogle).Scan(&staleFines))
	if staleLocalIdent != 0 || staleQuotas != 0 || staleFines != 0 {
		t.Fatalf("legacy rows survived migration: ident=%d quota=%d fine=%d", staleLocalIdent, staleQuotas, staleFines)
	}

	report, err := auth0Node.windowReport(windowFilter{provider: "codex", details: true})
	check(t, err)
	if len(report.Groups) != 1 {
		t.Fatalf("expected 1 unified codex group, got %d: %+v", len(report.Groups), report.Groups)
	}
	group := report.Groups[0]
	if group.Hash != canonical || group.Label != email || len(group.Devices) != 2 || group.Tokens != 3000 {
		t.Fatalf("unexpected unified group: %+v", group)
	}
}
