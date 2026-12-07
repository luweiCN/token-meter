package main

import (
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestOpenClawReadsColdTranscriptStubsAndCompressedCompletions(t *testing.T) {
	s := testStore(t)
	path := filepath.Join(s.home, ".openclaw", "agents", "main", "agent", "openclaw-agent.sqlite")
	check(t, os.MkdirAll(filepath.Dir(path), 0700))
	db, err := sql.Open("sqlite", sqlitePath(path))
	check(t, err)
	defer db.Close()
	_, err = db.Exec(`CREATE TABLE transcript_events(session_id TEXT,seq INTEGER,event_json TEXT,event_zstd BLOB);
CREATE TABLE session_transcript_cold_archives(session_id TEXT,last_seq INTEGER,archive_name TEXT,archive_sha256 TEXT,archive_blob BLOB);
CREATE TABLE trajectory_runtime_events(session_id TEXT,seq INTEGER,event_json TEXT,event_payload BLOB,event_codec TEXT);
INSERT INTO transcript_events VALUES('cold',1,NULL,NULL)`)
	check(t, err)
	_, err = db.Exec(`INSERT INTO session_transcript_cold_archives VALUES('cold',1,'cold.jsonl',?,?)`, fmt.Sprintf("%x", sha256.Sum256([]byte(record))), []byte(record))
	check(t, err)
	// OpenClaw stores large model.completed rows as Brotli payloads with an empty event_json.
	payload, err := hex.DecodeString("1ba200008cd4624d99ee04ffb92df597817d60036768769359b38123ddae58743e5dd6a2109a8d6e33c16828c94368d71b3e0eb957930de6682f42d722dd81feaf97d8b70cd822bf1559b570bb759c523fa0e5d2b92d6126708901d8ecc0d099ed659d897f5b644fac7ae888a4bc2a6a232202")
	check(t, err)
	_, err = db.Exec(`INSERT INTO trajectory_runtime_events VALUES('active',1,'',?,'br')`, payload)
	check(t, err)
	check(t, s.scan())
	r, err := s.report("local", "", "")
	check(t, err)
	if r.Tokens != 33 || r.CostMicros != 38_000 || r.Devices[0].PartialSources != 0 {
		t.Fatalf("cold and compressed usage: %+v", r)
	}
	_, err = db.Exec(`INSERT INTO transcript_events VALUES('cold',2,NULL,NULL)`)
	check(t, err)
	if err := s.scan(); err == nil {
		t.Fatal("an uncovered transcript stub should still be reported")
	}
}

func TestOpenClawRestoreDuringScanReadsOneSnapshot(t *testing.T) {
	path := filepath.Join(t.TempDir(), "openclaw-agent.sqlite")
	writer, err := sql.Open("sqlite", sqlitePath(path))
	check(t, err)
	defer writer.Close()
	_, err = writer.Exec(`PRAGMA journal_mode=WAL;
		CREATE TABLE transcript_events(session_id TEXT, seq INTEGER, event_json TEXT);
		INSERT INTO transcript_events VALUES('live', 1, ?)`, record)
	check(t, err)
	tables := []string{"session_transcript_archives", "session_transcript_cold_archives", "session_transcript_cold_archive_chunks"}
	for _, table := range tables {
		raw := []byte(strings.Replace(record, `"abc"`, `"`+table+`"`, 1))
		_, err = writer.Exec("CREATE TABLE " + table + " (session_id TEXT, archive_name TEXT, archive_sha256 TEXT, archive_blob BLOB)")
		check(t, err)
		_, err = writer.Exec("INSERT INTO "+table+" VALUES(?,?,?,?)", table, table+".jsonl", fmt.Sprintf("%x", sha256.Sum256(raw)), raw)
		check(t, err)
	}

	for scan := 0; scan < 2; scan++ {
		seen := map[string]int{}
		err = (catalog{}).clawFile(path, func(x sample) error {
			seen[x.id]++
			if scan != 0 || len(seen) != 1 {
				return nil
			}
			// Restore each archive and retire its table while the live cursor is open.
			tx, err := writer.Begin()
			if err != nil {
				return err
			}
			defer tx.Rollback()
			for _, table := range tables {
				if _, err := tx.Exec("INSERT INTO transcript_events SELECT session_id, 1, CAST(archive_blob AS TEXT) FROM " + table); err != nil {
					return err
				}
				if _, err := tx.Exec("DROP TABLE " + table); err != nil {
					return err
				}
			}
			return tx.Commit()
		}, nil)
		check(t, err)
		for _, response := range append([]string{"abc"}, tables...) {
			if n := seen[digest("openclaw", "provider", response)]; n != 1 {
				t.Fatalf("scan %d observed %s %d times, want once", scan, response, n)
			}
		}
	}
}
