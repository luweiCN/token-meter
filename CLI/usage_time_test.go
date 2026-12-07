package main

import (
	"database/sql"
	"net/http"
	"net/url"
	"path/filepath"
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

func TestViewerUsageWithSecondBounds(t *testing.T) {
	s, viewer := testStore(t), testStore(t)
	server := testPeerServer(t, s)
	check(t, s.addPeer(viewer.id, "", "viewer"))
	route := device.Route{ID: s.id, Direct: server.Listener.Addr().String()}
	client, err := device.PeerClient(viewer.key, route, 3*time.Second)
	check(t, err)
	defer client.CloseIdleConnections()

	start := time.Date(2026, 12, 3, 12, 0, 17, 0, time.Local)
	db, err := sql.Open("sqlite", sqlitePath(filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")))
	check(t, err)
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE agent_sessions(id INTEGER PRIMARY KEY, provider_id TEXT, status TEXT);
		INSERT INTO agent_sessions VALUES(1,'codex','active'), (2,'codex','deleted');
		CREATE TABLE usage_events(session_id INTEGER, observed_epoch_ms INTEGER, model_canonical TEXT,
			tokens_input INTEGER, tokens_output INTEGER DEFAULT 0, tokens_cache_read INTEGER DEFAULT 0,
			tokens_cache_write_5m INTEGER DEFAULT 0, tokens_cache_write_1h INTEGER DEFAULT 0,
			cost_usd_micros INTEGER DEFAULT 101, cost_source TEXT DEFAULT 'computed',
			tokens_reported INTEGER DEFAULT 1, credits_picos INTEGER DEFAULT 0);
		INSERT INTO usage_events(session_id,observed_epoch_ms,model_canonical,tokens_input) VALUES
			(1,?,'gpt',4),(1,?,'gpt',10),(1,?,'gpt',20),(1,?,'gpt',40),(2,?,'gpt',80)`,
		start.UnixMilli()-1, start.UnixMilli(), start.UnixMilli()+2999, start.UnixMilli()+3000, start.UnixMilli())
	check(t, err)
	check(t, s.writeSnapshot(func(snapshot *Snapshot) error {
		snapshot.Buckets = []Bucket{{Day: day(start), Agent: "codex", Model: "gpt", Counts: Counts{Input: 74}}}
		return nil
	}))
	from, to := start.Format(time.RFC3339), start.Add(2*time.Second).UTC().Format(time.RFC3339)
	var got Report
	check(t, device.FetchUsage(t.Context(), client, route, s.id, from, to, device.UsageSummary, &got))
	if got.Tokens != 30 || got.CostMicros != 202 || got.TimePrecision != "second" || len(got.Agents) != 1 {
		t.Fatalf("wrong second-level total: %+v", got)
	}
	check(t, device.FetchUsage(t.Context(), client, route, "", from, from, device.UsageSummary, &got))
	if got.Tokens != 10 {
		t.Fatalf("single second returned %d tokens, want 10", got.Tokens)
	}
	got = Report{}
	check(t, device.FetchUsage(t.Context(), client, route, "", day(start), day(start), device.UsageSummary, &got))
	if got.Tokens != 74 || got.TimePrecision != "" {
		t.Fatalf("date query changed: %+v", got)
	}
	for path, want := range map[string]int{
		"/v1/usage?" + url.Values{"from": {from}, "to": {day(start)}}.Encode(): http.StatusBadRequest,
		"/v1/usage?" + url.Values{"from": {to}, "to": {from}}.Encode():         http.StatusBadRequest,
		"/v1/history": http.StatusForbidden,
	} {
		response, err := client.Get(route.BaseURL() + path)
		check(t, err)
		response.Body.Close()
		if response.StatusCode != want {
			t.Fatalf("%s: status %d, want %d", path, response.StatusCode, want)
		}
	}
}

func TestTimedUsageKeepsWholeDaysAndOnlyCompleteBuckets(t *testing.T) {
	s := testStore(t)
	start := time.Date(2026, 12, 1, 12, 0, 1, 0, time.Local)
	middle := start.AddDate(0, 0, 1)
	end := start.AddDate(0, 0, 2)
	check(t, s.writeSnapshot(func(snapshot *Snapshot) error {
		snapshot.Buckets = []Bucket{
			{Day: day(start), Agent: "hermes", Model: "h1", Counts: Counts{Input: 150}},
			{Day: day(middle), Agent: "hermes", Model: "h1", Counts: Counts{Input: 200}},
			{Day: day(end), Agent: "hermes", Model: "h1", Counts: Counts{Input: 300}},
		}
		return nil
	}))
	for i, at := range []time.Time{start.Truncate(5 * time.Minute), start.Truncate(5 * time.Minute).Add(5 * time.Minute), middle.Truncate(5 * time.Minute), end.Truncate(5 * time.Minute)} {
		_, err := s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,source,input,output,hit,written,cost,events)
			VALUES(?,?,'hermes','h1','cli',?,0,0,0,0,1)`, s.id, at.Unix(), (i+1)*10)
		check(t, err)
	}
	got, err := s.reportBetween(t.Context(), "local", start, end)
	check(t, err)
	if got.Tokens != 220 || got.TimePrecision != "partial" || len(got.Devices) != 1 || got.Devices[0].Tokens != 220 {
		t.Fatalf("wrong mix of complete days and aligned bins: %+v", got)
	}
}
