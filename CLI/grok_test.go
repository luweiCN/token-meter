package main

import (
	"context"
	"fmt"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func TestLinuxGrokScanReplicatesCompletedTurn(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("standalone Grok uses the Linux collector")
	}
	t.Setenv("GROK_HOME", "")
	origin, receiver := testStore(t), testStore(t)
	at := time.Date(2026, 11, 29, 0, 1, 0, 0, time.Local)
	dir := filepath.Join(origin.home, ".grok", "sessions", "project", "session-1")
	completed := fmt.Sprintf(`{"timestamp":%d,"method":"_x.ai/session/update","params":{"sessionId":"session-1","update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":2183960,"outputTokens":20476,"cachedReadTokens":2046720,"reasoningTokens":11978,"totalTokens":2204436,"costUsdTicks":123,"modelUsage":{"grok-4.7-build":{}}}},"_meta":{"eventId":"e-1","agentTimestampMs":%d}}}`+"\n", at.Add(-time.Hour).Unix(), at.UnixMilli())
	progress := fmt.Sprintf(`{"params":{"sessionId":"session-1","update":{"sessionUpdate":"agent_message_chunk"}},"_meta":{"agentTimestampMs":%d,"totalTokens":2204436}}`+"\n", at.UnixMilli())
	writeTestFile(t, filepath.Join(dir, "updates.jsonl"), []byte(progress+completed))
	writeTestFile(t, filepath.Join(dir, "events.jsonl"), []byte(completed))
	writeTestFile(t, filepath.Join(origin.home, ".token-meter", "cache", "litellm-pricing-v2.json"),
		[]byte(`{"schemaVersion":2,"models":{"grok-4.7":{"inputPerMTok":2,"outputPerMTok":6,"cacheReadPerMTok":0.5}}}`))

	originServer, receiverServer := testPeerServer(t, origin), testPeerServer(t, receiver)
	check(t, origin.addPeer(receiver.id, receiverServer.Listener.Addr().String(), "peer"))
	check(t, receiver.addPeer(origin.id, originServer.Listener.Addr().String(), "peer"))
	for range 2 {
		check(t, origin.scan())
		check(t, receiver.sync(context.Background()))
		r, err := receiver.report(origin.id, day(at), day(at))
		check(t, err)
		want := Counts{Input: 137240, Output: 20476, CacheRead: 2046720, CostMicros: 1420696, Events: 1}
		if r.Tokens != 2204436 || len(r.Agents) != 1 || r.Agents[0].Agent != "grok" ||
			r.Agents[0].Model != "grok-4.7-build" || r.Agents[0].Counts != want {
			t.Fatalf("Grok usage did not replicate: %+v", r)
		}
	}
}

func TestLinuxGrokScanReplacesLegacyCounts(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("standalone Grok uses the Linux collector")
	}
	s := testStore(t)
	writeTestFile(t, pricingCachePath(s.home),
		[]byte(`{"schemaVersion":2,"models":{"grok-4.7-build-fast":{"inputPerMTok":4,"outputPerMTok":12,"cacheReadPerMTok":1}}}`))
	grokHome := t.TempDir()
	t.Setenv("GROK_HOME", grokHome)
	dir := filepath.Join(grokHome, "sessions", "project", "legacy")
	path := filepath.Join(dir, "updates.jsonl")
	at := time.Date(2026, 11, 29, 12, 0, 0, 0, time.Local)
	progress := fmt.Sprintf(`{"timestamp":%d,"params":{"update":{"sessionUpdate":"agent_message_chunk"}},"_meta":{"totalTokens":70}}`+"\n", at.Unix())
	writeTestFile(t, path, []byte(progress))
	check(t, s.scan())
	r, err := s.report("local", day(at), day(at))
	check(t, err)
	if r.Tokens != 70 || len(r.Agents) != 1 || r.Agents[0].Model != "unknown" {
		t.Fatalf("legacy Grok usage: %+v", r)
	}

	writeTestFile(t, filepath.Join(dir, "summary.json"), []byte(`{"current_model_id":"grok-4.7-build-fast"}`))
	check(t, s.scan())
	r, err = s.report("local", day(at), day(at))
	check(t, err)
	if r.Tokens != 70 || len(r.Agents) != 1 || r.Agents[0].Model != "grok-4.7-build-fast" {
		t.Fatalf("Grok summary-only update: %+v", r)
	}

	completed := fmt.Sprintf(`{"timestamp":%d,"params":{"update":{"sessionUpdate":"turn_completed","usage":{"input_tokens":22,"output_tokens":2,"cache_read_input_tokens":7}}}}`+"\n", at.UnixMilli())
	writeTestFile(t, path, []byte(progress+completed))
	check(t, s.scan())
	r, err = s.report("local", day(at), day(at))
	check(t, err)
	want := Counts{Input: 15, Output: 2, CacheRead: 7, CostMicros: 91, Events: 1}
	if r.Tokens != 24 || len(r.Agents) != 1 || r.Agents[0].Model != "grok-4.7-build-fast" || r.Agents[0].Counts != want {
		t.Fatalf("completed Grok turn should replace the legacy estimate: %+v", r)
	}

	const unpricedModel = "grok-unpriced-fixture"
	writeTestFile(t, filepath.Join(dir, "summary.json"), []byte(fmt.Sprintf(`{"current_model_id":%q}`, unpricedModel)))
	check(t, s.scan())
	r, err = s.report("local", day(at), day(at))
	check(t, err)
	want.CostMicros, want.UnknownCost = 0, 1
	if r.Tokens != 24 || len(r.Agents) != 1 || r.Agents[0].Model != unpricedModel || r.Agents[0].Counts != want {
		t.Fatalf("completed Grok turn without a price should retain the unknown cost: %+v", r)
	}
}
