package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func agyTestMessage(tag uint64, parts ...[]byte) []byte {
	var body []byte
	for _, p := range parts {
		body = append(body, p...)
	}
	wire := binary.AppendUvarint(nil, tag<<3|2)
	return append(binary.AppendUvarint(wire, uint64(len(body))), body...)
}

func agyTestInteger(tag, value uint64) []byte {
	return binary.AppendUvarint(binary.AppendUvarint(nil, tag<<3), value)
}

func TestLinuxAntigravityReplicatesCommittedUsage(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "windows" {
		t.Skip("standalone Antigravity uses the Linux/Windows collector")
	}
	t.Setenv("GEMINI_CLI_HOME", "")
	origin, receiver := testStore(t), testStore(t)
	path := filepath.Join(origin.home, ".gemini", "antigravity-cli", "conversations", "6c5ba0bd-6933-43cb-a100-000000000001.db")
	writeTestFile(t, path, nil)
	db, err := sql.Open("sqlite", sqlitePath(path))
	check(t, err)
	db.SetMaxOpenConns(1)
	defer db.Close()
	_, err = db.Exec(`PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
		CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB NOT NULL);
		CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER NOT NULL, metadata BLOB);
		CREATE TABLE trajectory_metadata_blob (id TEXT PRIMARY KEY, data BLOB NOT NULL);`)
	check(t, err)
	at := time.Date(2026, 11, 29, 0, 1, 0, 0, time.Local)
	before := agyTestMessage(2, agyTestInteger(1, uint64(at.Add(-time.Hour).Unix())))
	_, err = db.Exec("INSERT INTO trajectory_metadata_blob VALUES ('main', ?)", before)
	check(t, err)
	check(t, origin.scan())
	st, err := os.Stat(path)
	check(t, err)
	usage := agyTestMessage(4, agyTestInteger(2, 7), agyTestInteger(4, 1), agyTestInteger(5, 11),
		agyTestInteger(9, 2), agyTestInteger(10, 3), agyTestMessage(11, []byte("response-1")))
	generation := agyTestMessage(1, usage, agyTestMessage(19, []byte("gemini-4-neon-tiered-high")),
		agyTestMessage(21, []byte("Gemini 4 Neon (High)")))
	stamp := agyTestMessage(1, agyTestInteger(1, uint64(at.Unix())))
	step := append(stamp, agyTestMessage(9, agyTestMessage(11, []byte("response-1")))...)
	_, err = db.Exec("INSERT INTO gen_metadata VALUES (1, ?), (2, ?)", generation, generation)
	check(t, err)
	_, err = db.Exec("INSERT INTO steps VALUES (8, 15, ?)", step)
	check(t, err)
	after, err := os.Stat(path)
	check(t, err)
	if !st.ModTime().Equal(after.ModTime()) || st.Size() != after.Size() {
		t.Fatal("test requires generation to be committed in the WAL")
	}

	originServer, receiverServer := testPeerServer(t, origin), testPeerServer(t, receiver)
	check(t, origin.addPeer(receiver.id, receiverServer.Listener.Addr().String(), "peer"))
	check(t, receiver.addPeer(origin.id, originServer.Listener.Addr().String(), "peer"))
	for range 2 {
		check(t, origin.scan())
		check(t, receiver.sync(context.Background()))
		r, err := receiver.report(origin.id, day(at), day(at))
		check(t, err)
		if r.Tokens != 24 || len(r.Agents) != 1 || r.Agents[0].Agent != "antigravity-cli" || r.Agents[0].Model != "gemini-4-neon" {
			local, err := origin.report("local", "", "")
			check(t, err)
			t.Fatalf("Antigravity usage did not replicate: %+v; origin usage: %+v", r.Agents, local.Agents)
		}
		usage := r.Agents[0].Counts
		if usage.Input != 7 || usage.Output != 5 || usage.CacheRead != 11 || usage.CacheWrite != 1 || usage.Events != 1 {
			t.Fatalf("unexpected Antigravity generation: %+v", usage)
		}
	}
}

func TestAntigravityRepricesAnUnchangedLogAndReplicatesTheCorrection(t *testing.T) {
	origin, receiver := testStore(t), testStore(t)
	at := time.Now().UTC().Truncate(5 * time.Minute)
	path := filepath.Join(origin.home, "6c5ba0bd-6933-43cb-a100-000000000019.db")
	writeTestFile(t, path, nil)
	log, err := sql.Open("sqlite", sqlitePath(path))
	check(t, err)
	defer log.Close()
	_, err = log.Exec(`CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB NOT NULL);
		CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER NOT NULL, metadata BLOB)`)
	check(t, err)
	const model = "claude-sonnet-5-5-medium"
	usage := agyTestMessage(4, agyTestInteger(2, 2_000_000), agyTestMessage(11, []byte("response")))
	generation := agyTestMessage(1, usage, agyTestMessage(19, []byte(model)))
	stamp := agyTestMessage(1, agyTestInteger(1, uint64(at.Unix())))
	step := append(stamp, agyTestMessage(9, agyTestMessage(11, []byte("response")))...)
	_, err = log.Exec("INSERT INTO gen_metadata VALUES (1, ?)", generation)
	check(t, err)
	_, err = log.Exec("INSERT INTO steps VALUES (1, 15, ?)", step)
	check(t, err)
	check(t, log.Close())
	_, err = origin.db.Exec(localActivitySchema)
	check(t, err)

	originServer, receiverServer := testPeerServer(t, origin), testPeerServer(t, receiver)
	check(t, origin.addPeer(receiver.id, receiverServer.Listener.Addr().String(), "peer"))
	check(t, receiver.addPeer(origin.id, originServer.Listener.Addr().String(), "peer"))
	priceCard := []byte(`{"schemaVersion":2,"models":{"claude-sonnet-5-5":{"inputPerMTok":2,"outputPerMTok":10}}}`)
	updated, err := decodeCatalog(priceCard)
	check(t, err)
	previous := catalog{Models: updated.Models, fingerprint: fmt.Sprintf("%x", sha256.Sum256(priceCard))}
	for _, pass := range []struct {
		catalog       catalog
		cost, unknown int64
	}{{previous, 0, 1}, {updated, 4_000_000, 0}, {updated, 4_000_000, 0}} {
		check(t, origin.index(source{path: path, kind: antigravityAgent}, pass.catalog, nil, day(at)))
		check(t, origin.projectHistory())
		check(t, receiver.sync(t.Context()))
		var input, cost, unknown, events int64
		check(t, receiver.db.QueryRow(`SELECT sum(input), sum(cost), sum(unknown_cost), sum(events)
			FROM fine_usage WHERE device=? AND model=?`, origin.id, model).Scan(&input, &cost, &unknown, &events))
		if input != 2_000_000 || events != 1 || cost != pass.cost || unknown != pass.unknown {
			t.Fatalf("replicated input=%d cost=%d unknown=%d events=%d, expected cost=%d unknown=%d",
				input, cost, unknown, events, pass.cost, pass.unknown)
		}
	}
}

func TestAntigravitySourcesIncludeDesktopAndCLIDatabases(t *testing.T) {
	t.Setenv("GEMINI_CLI_HOME", "")
	home := t.TempDir()
	cliID := "6c5ba0bd-6933-43cb-a100-000000000001.db"
	appID := "6c5ba0bd-6933-43cb-a100-000000000002.db"
	t3ID := "6c5ba0bd-6933-43cb-a100-000000000004.db"
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity-cli", "conversations", cliID), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", cliID), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", appID), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", "6c5ba0bd-6933-43cb-a100-000000000003.pb"), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", "conversation_summaries.db"), nil)
	writeTestFile(t, filepath.Join(home, ".t3", "userdata", "providers", "antigravity", "profile-hash-1", "antigravity-acp", "conversations", t3ID), nil)
	writeTestFile(t, filepath.Join(home, ".t3", "userdata", "providers", "antigravity", "profile-hash-1", "antigravity-acp", "conversation_summaries.db"), nil)

	sources, err := antigravitySources(home)
	check(t, err)
	if len(sources) != 4 {
		t.Fatalf("expected all 4 Antigravity SQLite databases across CLI, desktop, and T3 roots, got %+v", sources)
	}
	if filepath.Base(sources[0].path) != cliID || filepath.Base(filepath.Dir(filepath.Dir(sources[0].path))) != "antigravity-cli" {
		t.Fatalf("unexpected first Antigravity source: %+v", sources[0])
	}
	if filepath.Base(sources[1].path) != cliID || filepath.Base(filepath.Dir(filepath.Dir(sources[1].path))) != "antigravity" {
		t.Fatalf("unexpected second Antigravity source: %+v", sources[1])
	}
	if filepath.Base(sources[2].path) != appID || filepath.Base(filepath.Dir(filepath.Dir(sources[2].path))) != "antigravity" {
		t.Fatalf("unexpected third Antigravity source: %+v", sources[2])
	}
	if filepath.Base(sources[3].path) != t3ID || filepath.Base(filepath.Dir(filepath.Dir(sources[3].path))) != "antigravity-acp" {
		t.Fatalf("unexpected fourth Antigravity T3 source: %+v", sources[3])
	}
}

func TestAntigravitySameUUIDMergesPartiallyOverlappingResponses(t *testing.T) {
	t.Setenv("GEMINI_CLI_HOME", "")
	s := testStore(t)
	uuidDB := "6c5ba0bd-6933-43cb-a100-000000000099.db"
	cliPath := filepath.Join(s.home, ".gemini", "antigravity-cli", "conversations", uuidDB)
	appPath := filepath.Join(s.home, ".gemini", "antigravity", "conversations", uuidDB)
	at := time.Date(2026, 11, 29, 12, 0, 0, 0, time.Local)

	writeSession := func(path string, responses []struct {
		id    string
		input uint64
	}) {
		writeTestFile(t, path, nil)
		db, err := sql.Open("sqlite", sqlitePath(path))
		check(t, err)
		defer db.Close()
		_, err = db.Exec(`CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB NOT NULL);
			CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER NOT NULL, metadata BLOB);`)
		check(t, err)
		for i, r := range responses {
			usage := agyTestMessage(4, agyTestInteger(2, r.input), agyTestMessage(11, []byte(r.id)))
			generation := agyTestMessage(1, usage, agyTestMessage(19, []byte("gemini-4-neon-tiered-high")),
				agyTestMessage(21, []byte("Gemini 4 Neon (High)")))
			stamp := agyTestMessage(1, agyTestInteger(1, uint64(at.Add(time.Duration(i)*time.Minute).Unix())))
			step := append(stamp, agyTestMessage(9, agyTestMessage(11, []byte(r.id)))...)
			_, err = db.Exec("INSERT INTO gen_metadata VALUES (?, ?)", i+1, generation)
			check(t, err)
			_, err = db.Exec("INSERT INTO steps VALUES (?, 15, ?)", i+1, step)
			check(t, err)
		}
	}

	writeSession(cliPath, []struct {
		id    string
		input uint64
	}{{"resp-shared", 10}, {"resp-cli-only", 20}})
	writeSession(appPath, []struct {
		id    string
		input uint64
	}{{"resp-shared", 10}, {"resp-desktop-only", 30}})

	sources, err := antigravitySources(s.home)
	check(t, err)
	if len(sources) != 2 {
		t.Fatalf("expected 2 sources for same UUID across both directories, got %+v", sources)
	}
	_, err = s.db.Exec(localActivitySchema)
	check(t, err)
	for _, src := range sources {
		check(t, s.index(src, catalog{}, nil, day(at)))
	}
	buckets, err := bucketRows(s.db, `WITH unique_events AS (SELECT *,row_number() OVER (PARTITION BY id ORDER BY `+samplePriority+`) AS n FROM samples)
		SELECT day,agent,model,sum(input),sum(output),sum(hit),sum(written),sum(cost),sum(unknown_cost),0,sum(events),0 FROM unique_events WHERE n=1 GROUP BY day,agent,model`)
	check(t, err)
	if len(buckets) != 1 || buckets[0].Input != 60 || buckets[0].Events != 3 {
		t.Fatalf("expected 3 deduplicated responses totaling 60 input tokens, got %+v", buckets)
	}
	check(t, s.projectHistory())
	var fineInput, fineEvents int64
	check(t, s.db.QueryRow(`SELECT sum(input), sum(events) FROM fine_usage WHERE agent=?`, antigravityAgent).Scan(&fineInput, &fineEvents))
	if fineInput != 60 || fineEvents != 3 {
		t.Fatalf("fine_usage input=%d events=%d, want 60 / 3", fineInput, fineEvents)
	}
}
