package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
)

func TestAntigravityHistoryRuleSurvivesSwitchAndLateSync(t *testing.T) {
	a, b, viewer := testStore(t), testStore(t), testStore(t)
	serverA, serverB := testPeerServer(t, a), testPeerServer(t, b)
	check(t, a.addPeer(b.id, serverB.Listener.Addr().String(), "peer"))
	check(t, b.addPeer(a.id, serverA.Listener.Addr().String(), "peer"))
	check(t, a.addPeer(viewer.id, "", "viewer"))
	now := time.Now().UTC().Truncate(5 * time.Minute)
	before := now.Add(-28 * time.Minute)
	start := now.Add(-time.Hour)
	reset := start.Add(5 * time.Hour)
	first, second := strings.Repeat("a", 64), strings.Repeat("b", 64)
	const model, secondModel = "gemini-2.5-pro", "gemini-3.1-pro-preview"
	check(t, account.RememberIdentity(a.home, "antigravity", first, "first@example.invalid", start))
	check(t, a.importIdentityFile())
	readQuota := func(s *Store, hash string, at time.Time, percent float64) Quota {
		t.Helper()
		left := 100 - percent
		tx, err := s.db.Begin()
		check(t, err)
		defer tx.Rollback()
		check(t, insertQuota(tx, historyQuota{Provider: "antigravity", Device: s.id, Alias: "shared", AccountHash: hash,
			WindowID: "gemini-5h", Observed: at.Unix(), Remaining: &left, Used: &percent, ResetAt: new(reset.Unix()), Duration: new(int64(18000))}))
		check(t, tx.Commit())
		return Quota{Provider: "antigravity", Account: "shared", Observed: at.Format(time.RFC3339),
			Windows: []Window{{ID: "gemini-5h", Remaining: &left, ResetAt: reset.Format(time.RFC3339)}}}
	}
	addUsage := func(s *Store, hash string, at time.Time, tokens int64) {
		t.Helper()
		usedModel := model
		if hash == second {
			usedModel = secondModel
		}
		tx, err := s.db.Begin()
		check(t, err)
		defer tx.Rollback()
		check(t, upsertFine(tx, historyFine{Device: s.id, AccountHash: hash, Start: at.Unix(), Source: "cli",
			Agent: antigravityAgent, Model: usedModel, Input: tokens, Events: 1, CostMicros: tokens * 100}))
		check(t, tx.Commit())
	}
	readQuota(a, first, start, 0)
	readQuota(b, "", start.Add(10*time.Minute), 3)
	aQuota := readQuota(a, first, now.Add(-10*time.Minute), 10)
	check(t, a.publish(nil, []Quota{aQuota}, 0))
	addUsage(a, first, start.Add(5*time.Minute), 100)
	addUsage(b, "", start.Add(5*time.Minute), 20)
	addUsage(b, "", now.Add(-30*time.Minute), 7) // Five minutes crosses the cutoff.
	addUsage(b, second, start.Add(10*time.Minute), 11)
	check(t, b.publish([]Bucket{
		{Day: day(start.Add(5 * time.Minute)), Agent: antigravityAgent, Model: model, Counts: Counts{Input: 20, Events: 1}},
		{Day: day(now.AddDate(0, 0, -4)), Agent: antigravityAgent, Model: model, Counts: Counts{Input: 60, Events: 1}},
		{Day: before.Format(time.DateOnly), Agent: antigravityAgent, Model: "day-crossing", Counts: Counts{Input: 13, Events: 1}},
	}, nil, 0))
	check(t, a.sync(t.Context()))
	check(t, atomicJSON(filepath.Join(a.home, ".token-meter", "window-accounts.json"), map[string]any{
		"deviceAccounts": map[string]any{"antigravity": map[string]string{a.id: "shared", b.id: "shared"}},
	}))
	config := filepath.Join(a.home, ".token-meter", "antigravity-history.json")
	check(t, atomicJSON(config, map[string]any{"accountHash": first, "before": before.Format(time.RFC3339), "deviceIds": []string{a.id, b.id}}))

	groupTokens := func(report windowReport) map[string]int64 {
		result := map[string]int64{}
		for _, group := range report.Groups {
			result[group.Hash] += group.Tokens
		}
		return result
	}
	report := runAntigravityQuotaReport(t, a)
	if got := groupTokens(report); !reflect.DeepEqual(got, map[string]int64{first: 180, second: 11, "": 20}) {
		t.Fatalf("first account history = %+v", got)
	}

	// B reconnects after the rule was installed. Only the old unassigned packet
	// is covered, even though the same publication contains a different login.
	check(t, account.RememberIdentity(b.home, "antigravity", second, "second@example.invalid", now.Add(-25*time.Minute)))
	check(t, b.importIdentityFile())
	readQuota(b, second, now.Add(-25*time.Minute), 0)
	bQuota := readQuota(b, second, now.Add(-5*time.Minute), 5)
	addUsage(b, "", start.Add(20*time.Minute), 30)
	addUsage(b, second, now.Add(-20*time.Minute), 40)
	addUsage(b, "", now.Add(-15*time.Minute), 50)
	check(t, b.writeSnapshot(func(snapshot *Snapshot) error { snapshot.Quotas = []Quota{bQuota}; return nil }))
	check(t, a.sync(t.Context()))
	check(t, a.sync(t.Context()))
	var frozen []byte
	check(t, a.db.QueryRow(`SELECT body FROM replicas WHERE id=?`, b.id).Scan(&frozen))
	report = runAntigravityQuotaReport(t, a)
	if got := groupTokens(report); !reflect.DeepEqual(got, map[string]int64{first: 210, second: 51, "": 70}) {
		t.Fatalf("accounts after late sync and switch = %+v", got)
	}
	var unassigned int
	check(t, a.db.QueryRow(`SELECT count(*) FROM fine_usage WHERE device=? AND account_hash=''`, b.id).Scan(&unassigned))
	if unassigned != 4 {
		t.Fatalf("rule rewrote %d of B's four unsigned-identity rows", 4-unassigned)
	}
	var after []byte
	check(t, a.db.QueryRow(`SELECT body FROM replicas WHERE id=?`, b.id).Scan(&after))
	if !bytes.Equal(after, frozen) {
		t.Fatal("report altered the signed daily snapshot")
	}

	route := device.Route{ID: a.id, Direct: serverA.Listener.Addr().String()}
	client, err := device.PeerClient(viewer.key, route, 5*time.Second)
	check(t, err)
	defer client.CloseIdleConnections()
	var response Report
	check(t, device.FetchUsage(t.Context(), client, route, "", day(now), day(now), device.UsageLegacyModelPlans, &response))
	if len(response.Quotas) != 1 || response.Quotas[0].Account != "shared" || len(response.QuotaDetails) != 2 {
		t.Fatalf("legacy quotas or viewer account separation changed: %+v", response)
	}
	for _, hash := range []string{first, second} {
		groupIdx := slices.IndexFunc(report.Groups, func(group windowAccount) bool { return group.Hash == hash })
		viewerIdx := slices.IndexFunc(response.QuotaDetails, func(group viewerQuota) bool { return group.Account == hash })
		if groupIdx < 0 || viewerIdx < 0 || len(report.Groups[groupIdx].Windows) != 1 || len(response.QuotaDetails[viewerIdx].Windows) != 1 {
			t.Fatalf("missing matching desktop and viewer windows for %q", hash)
		}
		if len(response.QuotaDetails[viewerIdx].LegacyAccounts) != 0 {
			t.Fatalf("an unverified alias could restore a previous account's windows for %q", hash)
		}
		left, right := report.Groups[groupIdx].Windows[0], response.QuotaDetails[viewerIdx].Windows[0]
		if left.Valuation == nil || left.RecordedUsage == nil || right.RecordedUsage == nil || !reflect.DeepEqual(left.Valuation, right.Estimate) {
			t.Fatalf("desktop and viewer used different samples for %q: %+v / %+v", hash, left, right)
		}
		desktopUsage, viewerUsage := *left.RecordedUsage, *right.RecordedUsage
		// Each command measures an open window through its own invocation time.
		desktopUsage.Through, viewerUsage.Through = time.Time{}, time.Time{}
		if !reflect.DeepEqual(desktopUsage, viewerUsage) {
			t.Fatalf("desktop and viewer recorded different usage: %+v / %+v", desktopUsage, viewerUsage)
		}
		usedModel := model
		if hash == second {
			usedModel = secondModel
		}
		plan := &tokenPlan{ID: "draft", Name: "Draft", Entries: []tokenPlanEntry{{ModelID: usedModel, Mode: "tokens", Quantity: new(int64(100_000))}}}
		query, err := json.Marshal(viewerPlanRequest{Provider: "antigravity", Account: hash, Window: left.ID, Plan: plan})
		check(t, err)
		var preview viewerPlanResponse
		check(t, device.FetchQuotaPlan(t.Context(), client, route, query, &preview))
		if len(preview.Models) != 1 || preview.Models[0].ID != usedModel ||
			!reflect.DeepEqual(preview.Estimate, plan.result("", tokenPlanScope{BudgetMicros: left.Valuation.FullCostMicros, Models: left.PlannerModels})) {
			t.Fatalf("mobile preview for %q used another account's models or budget: %+v", hash, preview)
		}
	}
	query, err := json.Marshal(viewerPlanRequest{Provider: "antigravity", Account: "shared", Window: "gemini-5h"})
	check(t, err)
	if err := device.FetchQuotaPlan(t.Context(), client, route, query, new(viewerPlanResponse)); err == nil {
		t.Fatal("an ambiguous legacy alias selected a quota account")
	}

	check(t, os.Remove(config))
	if got := groupTokens(runAntigravityQuotaReport(t, a)); !reflect.DeepEqual(got, map[string]int64{first: 100, second: 51, "": 180}) {
		t.Fatalf("offline rule rollback = %+v", got)
	}
}

func runAntigravityQuotaReport(t *testing.T, store *Store) windowReport {
	t.Helper()
	exe, err := os.Executable()
	check(t, err)
	cmd := exec.CommandContext(t.Context(), exe, "-test.run=^TestAntigravityQuotaCLIEntry$", "--",
		"--home", store.home, "--state", store.dir, "_quota-report", "--json", "--provider", "antigravity")
	data, err := cmd.Output()
	if err != nil {
		if exit, ok := err.(*exec.ExitError); ok {
			t.Fatalf("_quota-report: %v\n%s", err, exit.Stderr)
		}
		t.Fatal(err)
	}
	var result windowReport
	check(t, json.Unmarshal(data, &result))
	return result
}

func TestAntigravityQuotaCLIEntry(t *testing.T) {
	if i := slices.Index(os.Args, "--"); i >= 0 {
		os.Args = append(os.Args[:1], os.Args[i+1:]...)
		if err := entry(); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		os.Exit(0)
	}
}

func TestAntigravityHistoryCutoffRequiresVerifiedIdentityAndCompleteRemoteDay(t *testing.T) {
	s := testStore(t)
	other := testStore(t)
	date := time.Date(2026, 10, 1, 0, 0, 0, 0, time.UTC)
	before := date.Add(36 * time.Hour)
	hash := strings.Repeat("a", 64)
	check(t, atomicJSON(filepath.Join(s.home, ".token-meter", "antigravity-history.json"), map[string]any{
		"accountHash": hash, "before": before.Format(time.RFC3339), "deviceIds": []string{s.id},
	}))
	unknown, err := s.readAntigravityHistory([]identityPoint{{device: other.id, hash: hash}})
	check(t, err)
	if unknown.usageHash(s.id, "", date) != "" {
		t.Fatal("a rule used an account that none of its devices verified")
	}
	rule, err := s.readAntigravityHistory([]identityPoint{{device: s.id, hash: hash}})
	check(t, err)
	if rule.usageHash(s.id, "", antigravityDayEnd(date, false)) != hash ||
		rule.usageHash(s.id, "", antigravityDayEnd(date.AddDate(0, 0, 1), false)) != "" ||
		rule.readingHash(s.id, "", before) != "" || rule.usageHash(other.id, "", date) != "" ||
		rule.usageHash(s.id, "different-official-hash", date) != "different-official-hash" {
		t.Fatal("historical attribution crossed the account, device or UTC boundary")
	}
}
