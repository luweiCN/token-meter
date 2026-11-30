package main

import (
	"context"
	"database/sql"
	"encoding/binary"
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

func TestAntigravitySourcesIncludeDesktopAndCLIDatabases(t *testing.T) {
	t.Setenv("GEMINI_CLI_HOME", "")
	home := t.TempDir()
	cliID := "6c5ba0bd-6933-43cb-a100-000000000001.db"
	appID := "6c5ba0bd-6933-43cb-a100-000000000002.db"
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity-cli", "conversations", cliID), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", cliID), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", appID), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", "6c5ba0bd-6933-43cb-a100-000000000003.pb"), nil)
	writeTestFile(t, filepath.Join(home, ".gemini", "antigravity", "conversations", "conversation_summaries.db"), nil)

	sources, err := antigravitySources(home)
	check(t, err)
	if len(sources) != 2 {
		t.Fatalf("expected 2 deduplicated Antigravity SQLite databases, got %+v", sources)
	}
	if filepath.Base(sources[0].path) != cliID || filepath.Base(filepath.Dir(filepath.Dir(sources[0].path))) != "antigravity-cli" {
		t.Fatalf("unexpected first Antigravity source: %+v", sources[0])
	}
	if filepath.Base(sources[1].path) != appID || filepath.Base(filepath.Dir(filepath.Dir(sources[1].path))) != "antigravity" {
		t.Fatalf("unexpected second Antigravity source: %+v", sources[1])
	}
}
