package main

import (
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
)

func TestAntigravityQuotaHistoryKeepsTheIdentityFromItsOwnObservation(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("POSIX agy command fixture")
	}
	s := testStore(t)
	base := filepath.Join(s.home, ".token-meter")
	config := filepath.Join(base, "config.json")
	writeTestFile(t, config, []byte(`{"providers":[{"id":"antigravity","type":"antigravity","displayName":"Antigravity","enabled":true}]}`))
	t.Setenv("TOKENMETER_CONFIG", config)
	writeTestFile(t, filepath.Join(s.home, ".gemini", "antigravity-cli", "cache", "onboarding.json"),
		[]byte(`{"onboardingComplete":true}`))
	agy := filepath.Join(s.home, "bin", "agy")
	writeTestFile(t, agy, []byte(`#!/bin/sh
if [ "$1" = "--settings" ]; then
	shift 2
fi
case "$1" in
	usage) printf '%s\n' '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","remaining_fraction":0.8}]}]}}}' ;;
	models) printf 'gemini-test\tGemini test\n' ;;
	--log-file) /bin/cat "$TOKENMETER_TEST_AGY_TRANSFER" > "$TOKENMETER_AGY_OBSERVATION" ;;
	*) exit 1 ;;
esac
`))
	check(t, os.Chmod(agy, 0700))
	t.Setenv("PATH", filepath.Dir(agy)+string(os.PathListSeparator)+os.Getenv("PATH"))
	transfer := filepath.Join(base, "callback.json")
	t.Setenv("TOKENMETER_TEST_AGY_TRANSFER", transfer)
	second := time.Now().UTC().Add(-time.Minute).Truncate(time.Second)
	observe := func(email string, at time.Time) string {
		t.Helper()
		hash := fmt.Sprintf("%x", sha256.Sum256([]byte("antigravity\x00email\x00"+email)))
		check(t, atomicJSON(transfer, map[string]any{
			"observedAt": at, "loginHash": hash, "identityObserved": true, "email": email,
			"buckets": map[string]any{"gemini-5h": map[string]any{"fraction": 0.8}},
		}))
		return hash
	}
	read := func() account.Snapshot {
		t.Helper()
		snapshots, err := account.Read(s.home)
		check(t, err)
		if len(snapshots) != 1 || snapshots[0].Status != "ok" || snapshots[0].FetchedAt != second.Format(time.RFC3339) {
			t.Fatalf("failed to read the normalized provider snapshot: %+v", snapshots)
		}
		return snapshots[0]
	}
	history := func(want ...string) {
		t.Helper()
		signed, err := s.signedHistory(0, 0)
		check(t, err)
		batch, err := verifyHistory(signed)
		check(t, err)
		var got []string
		for _, op := range batch.Ops {
			if op.Kind == "quota" {
				var reading historyQuota
				check(t, json.Unmarshal(op.Body, &reading))
				if reading.Provider == "antigravity" && reading.Remaining != nil && *reading.Remaining == 80 {
					got = append(got, reading.AccountHash)
				}
			}
		}
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("signed quota hashes = %q, want %q", got, want)
		}
	}
	firstHash := observe("first@example.invalid", second.Add(125*time.Millisecond))
	check(t, s.command(t.Context(), []string{"quota-refresh", "antigravity"}))
	first := read()
	history(firstHash)

	secondHash := observe("second@example.invalid", second.Add(750*time.Millisecond))
	check(t, account.Refresh(t.Context(), s.home, "antigravity"))
	check(t, account.AntigravityCapture(s.home, nil, strings.NewReader(
		`{"email":"concurrent@example.invalid","quota":{"gemini-5h":{"remaining_fraction":0.8}}}`), io.Discard))
	var live struct{ LoginHash string }
	check(t, loadOptional(filepath.Join(base, "cache", "antigravity-quota.json"), &live))
	if live.LoginHash == "" || live.LoginHash == firstHash || live.LoginHash == secondHash {
		t.Fatalf("the raw status-line cache did not advance to the concurrent login: %q", live.LoginHash)
	}
	latest := read()
	if got := account.AntigravityQuotaHash(first); got != firstHash {
		t.Fatalf("after a same-second switch the previous snapshot has hash %q, want %q", got, firstHash)
	}
	if got := account.AntigravityQuotaHash(latest); got != secondHash {
		t.Fatalf("after a same-second switch the new snapshot has hash %q, want %q", got, secondHash)
	}
	public, err := json.Marshal(latest)
	check(t, err)
	firstPublic, err := json.Marshal(first)
	check(t, err)
	if string(firstPublic) != string(public) {
		t.Fatal("the same-second test must produce identical public snapshots")
	}
	if strings.Contains(string(public), secondHash) {
		t.Fatal("private identity evidence leaked into the public snapshot")
	}
	var plain account.Snapshot
	check(t, json.Unmarshal(public, &plain))
	if hash := account.AntigravityQuotaHash(plain); hash != "" {
		t.Fatalf("a public snapshot borrowed the current account hash %q", hash)
	}
	plain.FetchedAt = second.Add(time.Second).Format(time.RFC3339)
	check(t, s.recordQuotaSnapshots([]account.Snapshot{latest, plain}))
	check(t, s.projectHistory())
	history(firstHash, "")
}

func TestAntigravityProjectsExactEventsBeforeMergingFiveMinuteBuckets(t *testing.T) {
	for _, projection := range []string{"cli", "desktop"} {
		t.Run(projection, func(t *testing.T) {
			s := testStore(t)
			const session = "6c5ba0bd-6933-43cb-a100-000000000001"
			const unobserved = "6c5ba0bd-6933-43cb-a100-000000000002"
			start := time.Date(2026, 11, 1, 8, 0, 0, 0, time.UTC)
			check(t, s.set("history.epoch", "1"))
			check(t, account.RememberIdentity(s.home, "antigravity", "a", "a@example.invalid", start.Add(5*time.Second)))
			check(t, account.RememberIdentity(s.home, "antigravity", "b", "b@example.invalid", start.Add(25*time.Second)))
			type span struct {
				First, Last time.Time
				Hash        string
			}
			path := filepath.Join(s.home, ".token-meter", "antigravity-sessions", fmt.Sprintf("%x.json", sha256.Sum256([]byte(session))))
			check(t, os.MkdirAll(filepath.Dir(path), 0700))
			check(t, atomicJSON(path, []span{
				{start.Add(5 * time.Second), start.Add(15 * time.Second), "a"},
				{start.Add(16 * time.Second), start.Add(24 * time.Second), ""},
				{start.Add(25 * time.Second), start.Add(30 * time.Second), "b"},
			}))
			var raw string
			want := map[string]int64{"a": 10, "b": 30, "": 60}
			if projection == "desktop" {
				path := filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")
				writeDesktopLedger(t, path, start.UnixMilli())
				db, err := sql.Open("sqlite", sqlitePath(path))
				check(t, err)
				defer db.Close()
				started := start.Add(7 * time.Second)
				_, err = db.Exec(`INSERT INTO agent_sessions VALUES (2,'antigravity-cli','antigravity_sqlite',?,?), (3,'antigravity-cli','antigravity_sqlite',?,?)`,
					session, started.Format(time.RFC3339), unobserved, started.Format(time.RFC3339))
				check(t, err)
				_, err = db.Exec(`INSERT INTO usage_events VALUES
						(2,?,'gemini-4-neon',10,0,0,0,0,10), (2,?,'gemini-4-neon',20,0,0,0,0,20),
						(2,?,'gemini-4-neon',30,0,0,0,0,30), (3,?,'gemini-4-neon',40,0,0,0,0,40),
						(2,?,'gemini-4-neon',8,0,0,0,0,8)`,
					start.Add(10*time.Second).UnixMilli(), start.Add(20*time.Second).UnixMilli(), start.Add(27*time.Second).UnixMilli(),
					start.Add(27*time.Second).UnixMilli(), started.Add(500*time.Millisecond).UnixMilli())
				check(t, err)
				want[""] += 8
			} else {
				_, err := s.db.Exec(localActivitySchema)
				check(t, err)
				writeSource := func(id string, events map[int]int) string {
					t.Helper()
					file := filepath.Join(s.home, id+".db")
					db, err := sql.Open("sqlite", sqlitePath(file))
					check(t, err)
					_, err = db.Exec(`CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY,data BLOB); CREATE TABLE steps(idx INTEGER PRIMARY KEY,step_type INTEGER,metadata BLOB);`)
					check(t, err)
					for after, tokens := range events {
						response := []byte(fmt.Sprintf("response-%d", after))
						generation := agyTestMessage(1, agyTestMessage(4, agyTestInteger(2, uint64(tokens)), agyTestMessage(11, response)),
							agyTestMessage(19, []byte("gemini-4-neon")))
						stamp := agyTestMessage(1, agyTestInteger(1, uint64(start.Add(time.Duration(after)*time.Second).Unix())))
						step := append(stamp, agyTestMessage(9, agyTestMessage(11, response))...)
						_, err := db.Exec(`INSERT INTO gen_metadata VALUES(?,?)`, after, generation)
						check(t, err)
						_, err = db.Exec(`INSERT INTO steps VALUES(?,15,?)`, after, step)
						check(t, err)
					}
					check(t, db.Close())
					check(t, s.index(source{path: file, kind: antigravityAgent}, catalog{}, nil, day(start)))
					return file
				}
				raw = writeSource(session, map[int]int{10: 10, 20: 20, 27: 30})
				writeSource(unobserved, map[int]int{27: 40})
			}
			for i := range 3 {
				check(t, s.projectHistory())
				rows, err := s.db.Query(`SELECT account_hash,input,start FROM fine_usage WHERE agent='antigravity-cli'`)
				check(t, err)
				got := map[string]int64{}
				for rows.Next() {
					var hash string
					var counts, bucket int64
					check(t, rows.Scan(&hash, &counts, &bucket))
					if bucket != start.Unix() {
						t.Fatalf("request escaped its five-minute bucket: %d", bucket)
					}
					got[hash] += counts
				}
				check(t, rows.Err())
				check(t, rows.Close())
				if !reflect.DeepEqual(got, want) {
					t.Fatalf("account attribution during same bucket switch = %+v", got)
				}
				if raw != "" {
					switch i {
					case 0:
						// Restart with the same indexed source revision.
						s.antigravityTimes.forget(raw)
					case 1:
						// The unchanged projection reuses the recovered times.
						check(t, os.Remove(raw))
					}
				}
			}
		})
	}
}
