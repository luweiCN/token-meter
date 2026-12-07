package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

func seedDesktopActivity(t *testing.T, s *Store, now time.Time) {
	t.Helper()
	db, err := sql.Open("sqlite", sqlitePath(filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")))
	check(t, err)
	defer db.Close()
	_, err = db.Exec(`
	CREATE TABLE projects(id INTEGER PRIMARY KEY, display_name TEXT, canonical_path TEXT NOT NULL);
	CREATE TABLE agent_sessions(id INTEGER PRIMARY KEY, source_kind TEXT, source_session_key TEXT, root_session_key TEXT,
		project_id INTEGER, provider_id TEXT, status TEXT);
	CREATE TABLE usage_events(session_id INTEGER, observed_epoch_ms INTEGER, model_canonical TEXT,
		tokens_input INTEGER DEFAULT 0, tokens_output INTEGER DEFAULT 0, tokens_cache_read INTEGER DEFAULT 0,
		tokens_cache_write_5m INTEGER DEFAULT 0, tokens_cache_write_1h INTEGER DEFAULT 0, cost_usd_micros INTEGER);
	CREATE TABLE daily_rollup(usage_date TEXT, provider_id TEXT, model_canonical TEXT, tokens_input INTEGER,
		tokens_output INTEGER DEFAULT 0, tokens_cache_read INTEGER DEFAULT 0, tokens_cache_write_5m INTEGER DEFAULT 0,
		tokens_cache_write_1h INTEGER DEFAULT 0, cost_usd_micros INTEGER DEFAULT 0, cost_unknown_events INTEGER DEFAULT 0,
		token_unreported_events INTEGER DEFAULT 0, events_count INTEGER DEFAULT 1, credits_picos INTEGER DEFAULT 0);
	INSERT INTO projects VALUES
		(1,'/private/client-a/TokenMeter','/private/client-a/TokenMeter'),
		(2,'/private/client-b/TokenMeter','/private/client-b/TokenMeter');
	INSERT INTO agent_sessions VALUES
		(1,'codex-jsonl','root-id',NULL,1,'codex','active'),
		(2,'codex-jsonl','child-id','root-id',2,'codex','active'),
		(3,'claude-jsonl','root-id',NULL,2,'claude-code','active'),
		(4,'codex-jsonl','older-id',NULL,1,'codex','closed'),
		(5,'codex-jsonl','deleted-id',NULL,NULL,'codex','deleted');
	`)
	check(t, err)
	today, yesterday := now.UnixMilli(), now.AddDate(0, 0, -1).UnixMilli()
	_, err = db.Exec("INSERT INTO usage_events(session_id,observed_epoch_ms,model_canonical) VALUES(1,?,'m1'),(1,?,'m2'),(2,?,'m2'),(3,?,'m3'),(4,?,'m1'),(5,?,'m1')",
		today, today, today, today, yesterday, today)
	check(t, err)
	_, err = db.Exec("INSERT INTO daily_rollup(usage_date,provider_id,model_canonical,tokens_input) VALUES(?,?,?,?),(?,?,?,?)",
		day(now), "codex", "m1", 100, day(now), "claude-code", "m3", 50)
	check(t, err)
}

func TestDeviceActivityThroughPairedReplica(t *testing.T) {
	origin, replica, viewer := testStore(t), testStore(t), testStore(t)
	now := time.Now()
	today := day(now)
	seedDesktopActivity(t, origin, now)
	check(t, origin.scan())
	host := testPeerServer(t, origin)
	replicaServer := testPeerServer(t, replica)
	check(t, replica.addPeer(origin.id, host.Listener.Addr().String(), "peer"))
	check(t, origin.addPeer(replica.id, replicaServer.Listener.Addr().String(), "peer"))
	check(t, replica.sync(t.Context()))

	check(t, replica.addPeer(viewer.id, "", "viewer"))
	tlsConfig, err := viewer.tlsConfig(replica.id)
	check(t, err)
	client := &http.Client{Transport: &http.Transport{TLSClientConfig: tlsConfig}, Timeout: 3 * time.Second}
	defer client.CloseIdleConnections()

	request := func(path string) Report {
		t.Helper()
		var report Report
		check(t, device.FetchJSON(t.Context(), client, replicaServer.URL+path, 1<<20, &report))
		if len(report.Devices) != 1 {
			t.Fatalf("unexpected devices: %+v", report.Devices)
		}
		return report
	}
	report := request("/v1/usage?host=" + origin.id + "&from=" + today + "&to=" + today)
	act := report.Devices[0].Activity
	if act == nil || act.Agents != 2 || act.Projects != 2 || act.Conversations != 2 || act.Partial ||
		len(act.ByProject) != 2 || act.ByProject[0] != (ActivityGroup{"TokenMeter (1)", 1}) ||
		act.ByProject[1] != (ActivityGroup{"TokenMeter (2)", 1}) || report.Tokens != 150 {
		t.Fatalf("today activity: %+v, tokens: %d", act, report.Tokens)
	}
	wire, err := json.Marshal(report)
	check(t, err)
	for _, secret := range []string{"/private/", "root-id", "child-id", "deleted-id"} {
		if strings.Contains(string(wire), secret) {
			t.Fatal("an activity identity or path escaped its source")
		}
	}

	from := day(now.AddDate(0, 0, -6))
	weekly := request("/v1/usage?host=" + origin.id + "&from=" + from + "&to=" + today).Devices[0].Activity
	if weekly == nil || weekly.Conversations != 3 || weekly.ByAgent[0] != (ActivityGroup{"codex", 2}) {
		t.Fatalf("weekly activity: %+v", weekly)
	}
	all := request("/v1/usage?host=" + origin.id + "&to=" + today).Devices[0].Activity
	if all == nil || all.Conversations != 3 || all.Projects != 2 {
		t.Fatalf("all-time activity through an authorized peer: %+v", all)
	}
	if request("/v1/usage?from=" + today + "&to=" + today).Devices[0].Activity != nil {
		t.Fatal("unscoped usage included project labels")
	}
}

func TestPairedSourceReadsDesktopActivityWithoutSnapshotStats(t *testing.T) {
	source, viewer := testStore(t), testStore(t)
	now := time.Now()
	seedDesktopActivity(t, source, now)
	check(t, source.writeSnapshot(func(snapshot *Snapshot) error { return nil }))
	server := testPeerServer(t, source)
	check(t, source.addPeer(viewer.id, "", "viewer"))
	var report Report
	route := device.Route{ID: source.id, Direct: server.Listener.Addr().String()}
	check(t, device.QueryUsage(t.Context(), viewer.key, route, source.id, day(now), day(now), &report))
	if len(report.Devices) != 1 || report.Devices[0].Activity == nil {
		t.Fatalf("desktop activity was unavailable: %+v", report.Devices)
	}
	activity := report.Devices[0].Activity
	if activity.Projects != 2 || activity.Conversations != 2 || activity.ByProject[0].Name != "TokenMeter (1)" {
		t.Fatalf("wrong desktop activity: %+v", activity)
	}
}

func TestDeviceActivityGroupsLinkedWorktreeWithItsRepository(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("Git is required to create a linked worktree")
	}
	repo := filepath.Join(t.TempDir(), "TokenMeter")
	worktree := filepath.Join(t.TempDir(), "mobile-distribution")
	check(t, os.Mkdir(repo, 0700))
	git := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", repo, "-c", "core.hooksPath=" + os.DevNull}, args...)...)
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %s: %s (%v)", args[0], output, err)
		}
	}
	git("init", "--quiet", "--template=")
	git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.com", "-c", "commit.gpgSign=false",
		"commit", "--quiet", "--allow-empty", "-m", "start")
	git("worktree", "add", "--quiet", "--detach", worktree)
	subdirectory := filepath.Join(worktree, "Apple")
	check(t, os.Mkdir(subdirectory, 0700))

	source := testStore(t)
	now := time.Now()
	seedDesktopActivity(t, source, now)
	db, err := sql.Open("sqlite", sqlitePath(filepath.Join(source.home, ".token-meter", "tokenmeter.sqlite")))
	check(t, err)
	_, err = db.Exec(`UPDATE projects SET canonical_path=CASE id WHEN 1 THEN ? ELSE ? END,
		display_name=CASE id WHEN 1 THEN 'TokenMeter' ELSE 'Apple' END`, repo, subdirectory)
	check(t, err)
	check(t, db.Close())
	check(t, source.writeSnapshot(func(*Snapshot) error { return nil }))

	report, err := source.report("local", day(now), day(now))
	check(t, err)
	source.fillDeviceActivity(t.Context(), &report, day(now), day(now))
	if len(report.Devices) != 1 {
		t.Fatalf("expected one device: %+v", report.Devices)
	}
	activity := report.Devices[0].Activity
	if activity == nil || activity.Projects != 1 || len(activity.ByProject) != 1 ||
		activity.ByProject[0] != (ActivityGroup{"TokenMeter", 2}) {
		t.Fatalf("linked paths should be grouped under the main repository: %+v", activity)
	}
}

func TestDeviceActivityForNativeSourcesAndRetainedRequests(t *testing.T) {
	s := testStore(t)
	now := time.Now()
	today := day(now)
	recordToday := strings.ReplaceAll(record, "2026-01-02T08:00:00Z", now.Format(time.RFC3339Nano))
	secondModel := strings.ReplaceAll(strings.ReplaceAll(recordToday, "abc", "def"), "test", "other-model")
	activityFile := filepath.Join(s.home, ".openclaw", "agents", "main", "sessions", "source-session.jsonl")
	writeTestFile(t, activityFile, []byte(recordToday+"\n"+secondModel+"\n"))
	archive := activityFile + ".reset.2026"
	writeTestFile(t, archive, []byte(recordToday+"\n"))
	hermes := filepath.Join(s.home, ".hermes", "state.db")
	check(t, os.MkdirAll(filepath.Dir(hermes), 0700))
	db, err := sql.Open("sqlite", sqlitePath(hermes))
	check(t, err)
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE sessions(id TEXT PRIMARY KEY,started_at REAL,model TEXT,input_tokens INTEGER,output_tokens INTEGER,api_call_count INTEGER);
		CREATE TABLE session_model_usage(session_id TEXT,model TEXT,input_tokens INTEGER,output_tokens INTEGER,api_call_count INTEGER);
		INSERT INTO session_model_usage VALUES('h-session','other-model',2,1,1);`)
	check(t, err)
	_, err = db.Exec("INSERT INTO sessions VALUES('h-session',?,'m',5,2,2)", now.Unix())
	check(t, err)
	check(t, s.scan())
	verifyCounts := func(conversations int, partial bool) {
		t.Helper()
		report, err := s.report("local", today, today)
		check(t, err)
		act := report.Devices[0].Activity
		if act == nil || act.Conversations != conversations || act.Agents != 2 || act.Projects != 0 || act.Partial != partial {
			t.Fatalf("unexpected native activity: %+v", act)
		}
	}
	verifyCounts(2, false)
	_, err = s.db.Exec("DELETE FROM local_activity")
	check(t, err)
	check(t, s.scan())
	verifyCounts(2, false)
	check(t, os.Remove(activityFile))
	check(t, s.scan())
	verifyCounts(2, false)
	// An older build could retain billed usage from a transcript it no longer has.
	_, err = s.db.Exec("DELETE FROM local_activity WHERE file=?", activityFile)
	check(t, err)
	check(t, s.scan())
	verifyCounts(2, true)
}
