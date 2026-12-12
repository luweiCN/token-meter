package main

import (
	"context"
	"encoding/json"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
	"github.com/luweiCN/token-meter/internal/device"
	"github.com/luweiCN/token-meter/internal/windowusage"
)

func TestViewerQuotaEstimatesMatchDesktopAndKeepLegacyUsage(t *testing.T) {
	source, viewer := testStore(t), testStore(t)
	now := time.Now().UTC().Truncate(5 * time.Minute)
	first := now.Add(-25 * time.Minute)
	read := now.Add(-10 * time.Minute)
	reset := now.Add(4 * time.Hour)
	const login = "viewer-fixture-login"
	check(t, account.RememberIdentity(source.home, "codex", login, "viewer-fixture@example.com", first.Add(-time.Minute)))
	duration := 300
	sample := func(at time.Time, used float64) account.Snapshot {
		left := 100 - used
		return account.Snapshot{
			ProviderID: "codex", DisplayName: "Codex", Status: "ok", FetchedAt: at.Format(time.RFC3339),
			Groups: []account.Group{{Items: []account.Metric{{
				ID: "5h", Label: "5 小时", Kind: "quota", UsedPercent: &used, RemainingPercent: &left,
				ResetAt: reset.Format(time.RFC3339), WindowDurationMinutes: &duration,
			}}}},
		}
	}
	check(t, source.recordQuotaSnapshots([]account.Snapshot{sample(first, 60), sample(read, 65)}))
	_, err := source.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,unknown_cost,events,daily)
		VALUES(?,?, 'codex','gpt-5',?,'test',4000000,0,0,0,2000000,0,1,0)`, source.id, first.Add(5*time.Minute).Unix(), login)
	check(t, err)
	_, err = source.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,unknown_cost,events,daily)
		VALUES(?,?, 'codex','gpt-5',?,'historical',100,0,400,0,0,0,1,0)`, source.id, now.AddDate(0, 0, -35).Unix(), login)
	check(t, err)
	plan := tokenPlan{ID: "daily", Name: "日常开发", Entries: []tokenPlanEntry{{ModelID: "gpt-5", Mode: "share", Quantity: new(int64(10_000))}}}
	changed, err := source.writeActiveTokenPlan("codex", &plan)
	check(t, err)
	if !changed {
		t.Fatal("active plan was not persisted")
	}
	remaining := 35.0
	quota := Quota{Provider: "codex", Account: source.id, Observed: read.Format(time.RFC3339), Windows: []Window{
		{ID: "5h", Label: "5 小时", Remaining: &remaining, ResetAt: reset.Format(time.RFC3339)},
	}}
	check(t, source.publish(nil, []Quota{quota}, 0))
	server := testPeerServer(t, source)
	check(t, source.addPeer(viewer.id, "", "viewer"))

	route := device.Route{ID: source.id, Direct: server.Listener.Addr().String()}
	client, err := device.PeerClient(viewer.key, route, 5*time.Second)
	check(t, err)
	defer client.CloseIdleConnections()
	day := now.In(time.Local).Format(time.DateOnly)
	readReport := func(host, from, to string, optIn bool) Report {
		t.Helper()
		var report Report
		details := device.UsageSummary
		if optIn {
			details = device.UsageLegacyModelPlans
		}
		check(t, device.FetchUsage(context.Background(), client, route, host, from, to, details, &report))
		return report
	}

	if report := readReport("", day, day, false); report.QuotaDetails != nil || len(report.Quotas) != 1 {
		t.Fatalf("legacy report changed: %+v", report)
	}
	if report := readReport(source.id, day, day, true); report.QuotaDetails != nil {
		t.Fatal("device-filtered requests exposed whole-source estimates")
	}
	if report := readReport("", "", day, true); report.QuotaDetails != nil {
		t.Fatal("history requests calculated a latest quota estimate")
	}
	report := readReport("", day, day, true)
	if len(report.QuotaDetails) != 1 || len(report.QuotaDetails[0].Windows) != 1 {
		t.Fatalf("quota details: %+v", report.QuotaDetails)
	}
	got := report.QuotaDetails[0].Windows[0].Estimate
	desktop, err := source.windowReport(windowFilter{details: true})
	check(t, err)
	want := desktop.Groups[0].Windows[0].Valuation
	if got == nil || !reflect.DeepEqual(got, want) || got.FullTokens == nil || *got.FullTokens != 80_000_000 ||
		got.Tokens == nil || *got.Tokens != 28_000_000 || got.CostMicros == nil || *got.CostMicros != 14_000_000 {
		t.Fatalf("mobile estimate %+v, desktop estimate %+v", got, want)
	}
	gotPlan := report.QuotaDetails[0].Windows[0].ModelPlan
	wantPlan := desktop.Groups[0].Windows[0].ModelPlan
	if gotPlan == nil || !reflect.DeepEqual(gotPlan, wantPlan) || gotPlan.Name != "日常开发" ||
		gotPlan.TotalTokens == nil || len(gotPlan.Allocations) != 1 ||
		gotPlan.Allocations[0].APIPrice == nil || gotPlan.Allocations[0].USDPerMillion == nil ||
		gotPlan.Allocations[0].PromptCache == nil || *gotPlan.Allocations[0].PromptCache != (windowusage.PromptCacheHistory{MedianHitRate: 0.4, Days: 2}) {
		t.Fatalf("mobile plan %+v, desktop plan %+v", gotPlan, wantPlan)
	}
	var localPlans Report
	check(t, device.FetchUsage(t.Context(), client, route, "", day, day, device.UsageQuotaDetails, &localPlans))
	if len(localPlans.QuotaDetails) != 1 || localPlans.QuotaDetails[0].Windows[0].Estimate == nil ||
		localPlans.QuotaDetails[0].Windows[0].ModelPlan != nil {
		t.Fatal("a client that keeps plans locally should receive quota details without a desktop plan")
	}
	recorded := localPlans.QuotaDetails[0].Windows[0].RecordedUsage
	if recorded == nil || !recorded.From.Equal(reset.Add(-5*time.Hour)) || recorded.Partial || len(recorded.Models) != 1 {
		t.Fatalf("unexpected recorded usage: %+v", recorded)
	}
	model := recorded.Models[0]
	if model.Model != "gpt-5" || model.Tokens != 4_000_000 || model.CostMicros != 2_000_000 ||
		model.CacheHitRate == nil || *model.CacheHitRate != 0 {
		t.Fatalf("unexpected model usage: %+v", model)
	}
	desktopRecorded := desktop.Groups[0].Windows[0].RecordedUsage
	if desktopRecorded == nil || !desktopRecorded.From.Equal(recorded.From) ||
		desktopRecorded.Partial != recorded.Partial || !reflect.DeepEqual(desktopRecorded.Models, recorded.Models) {
		t.Fatalf("mobile recorded usage %+v, desktop recorded usage %+v", recorded, desktopRecorded)
	}
	data, err := json.Marshal(report.QuotaDetails)
	check(t, err)
	for _, key := range []string{`"devices"`, `"plannerModels"`, `"quantity"`, `"entries"`, `"mix"`, `"input"`, `"output"`} {
		if strings.Contains(string(data), key) {
			t.Fatalf("unexpected desktop-only field %s", key)
		}
	}
	_, err = source.writeActiveTokenPlan("codex", nil)
	check(t, err)
	if fresh := readReport("", day, day, true); fresh.QuotaDetails[0].Windows[0].ModelPlan != nil {
		t.Fatal("cleared plan remained on a fresh read of the same quota observation")
	}
	query := viewerPlanRequest{Provider: "codex", Account: login, Window: "5h"}
	body, err := json.Marshal(query)
	check(t, err)
	var choices viewerPlanResponse
	check(t, device.FetchQuotaPlan(t.Context(), client, route, body, &choices))
	if len(choices.Models) != 1 || choices.Models[0].ID != "gpt-5" || choices.Estimate != nil {
		t.Fatalf("unexpected model choices: %+v", choices)
	}
	query.Plan = &tokenPlan{ID: "local-draft", Name: "手机方案", Entries: []tokenPlanEntry{{
		ModelID: "gpt-5", Mode: "tokens", Quantity: new(int64(20_000_000)),
	}}}
	body, err = json.Marshal(query)
	check(t, err)
	var preview viewerPlanResponse
	check(t, device.FetchQuotaPlan(t.Context(), client, route, body, &preview))
	if preview.Estimate == nil || preview.Estimate.ID != "local-draft" || preview.Estimate.TotalTokens == nil ||
		*preview.Estimate.TotalTokens != 20_000_000 || preview.Estimate.Allocations[0].PromptCache == nil {
		t.Fatalf("draft was not calculated from the source ledger: %+v", preview.Estimate)
	}
	if len(source.activeTokenPlans()) != 0 {
		t.Fatal("the viewer changed saved balances or desktop plans")
	}

	// The weekly quota has an official reading but no matching estimation samples.
	quota.Windows = append(quota.Windows, Window{ID: "7d", Remaining: &remaining})
	check(t, source.publish([]Bucket{{
		Day:   now.AddDate(0, 0, -50).In(time.Local).Format(time.DateOnly),
		Agent: "codex", Model: "gpt-5-mini", Counts: Counts{Input: 20, CacheRead: 80},
	}}, []Quota{quota}, 0))
	readPlan := func(window string) viewerPlanResponse {
		t.Helper()
		query.Window = window
		query.Plan.Entries[0].ModelID = "gpt-5-mini"
		body, err := json.Marshal(query)
		check(t, err)
		var result viewerPlanResponse
		check(t, device.FetchQuotaPlan(t.Context(), client, route, body, &result))
		return result
	}
	short, week := readPlan("5h"), readPlan("7d")
	if !reflect.DeepEqual(short.Models, week.Models) || len(week.Models) != 2 {
		t.Fatalf("provider history must be available for both quota windows: %+v / %+v", short.Models, week.Models)
	}
	if week.Estimate == nil || week.Estimate.BudgetMicros != nil || len(week.Estimate.Allocations) != 1 ||
		week.Estimate.Allocations[0].CostMicros == nil || week.Estimate.Allocations[0].PromptCache == nil {
		t.Fatalf("fixed token estimate requires pricing and usage, not a window budget: %+v", week.Estimate)
	}

	_, err = source.db.Exec(`UPDATE fine_usage SET cost=2500000, hit=1000000
		WHERE device=? AND start=? AND agent='codex' AND model='gpt-5'`, source.id, first.Add(5*time.Minute).Unix())
	check(t, err)
	check(t, device.FetchUsage(t.Context(), client, route, "", day, day, device.UsageQuotaDetails, &localPlans))
	refreshed := localPlans.QuotaDetails[0].Windows[0]
	if refreshed.ObservedAt != read.Format(time.RFC3339) || refreshed.RecordedUsage == nil || len(refreshed.RecordedUsage.Models) != 1 {
		t.Fatalf("ledger corrections should not require a new quota reading: %+v", refreshed)
	}
	model = refreshed.RecordedUsage.Models[0]
	if model.Tokens != 5_000_000 || model.CostMicros != 2_500_000 || model.CacheHitRate == nil || *model.CacheHitRate != 0.2 {
		t.Fatalf("corrected usage was not returned: %+v", model)
	}

	resetStart := now.Add(-5 * time.Minute)
	reset = resetStart.Add(5 * time.Hour)
	check(t, source.recordQuotaSnapshots([]account.Snapshot{sample(resetStart, 0)}))
	quota.Observed = resetStart.Format(time.RFC3339)
	quota.Windows[0].Remaining = new(float64(100))
	quota.Windows[0].ResetAt = reset.Format(time.RFC3339)
	check(t, source.publish(nil, []Quota{quota}, 0))
	localPlans = Report{}
	check(t, device.FetchUsage(t.Context(), client, route, "", day, day, device.UsageQuotaDetails, &localPlans))
	newWindow := localPlans.QuotaDetails[0].Windows[0]
	if newWindow.Estimate != nil || newWindow.Basis == nil || newWindow.Basis.Previous == nil {
		t.Fatalf("the reset must clear the estimate and keep both cycles visible: %+v", newWindow)
	}
	current, previous := newWindow.Basis.Current, newWindow.Basis.Previous
	if !reflect.DeepEqual(current.Readings, []windowusage.WindowObservation{{At: resetStart, Remaining: 100}}) ||
		len(previous.Readings) != 2 || len(previous.Samples) != 1 || previous.Samples[0].Tokens == nil || *previous.Samples[0].Tokens != 5_000_000 {
		t.Fatalf("the comparison must come from current readings and the corrected previous ledger: %+v", newWindow.Basis)
	}

	quota.Windows[0].ResetAt = reset.Add(time.Hour).Format(time.RFC3339)
	check(t, source.publish(nil, []Quota{quota}, 0))
	localPlans = Report{}
	check(t, device.FetchUsage(t.Context(), client, route, "", day, day, device.UsageQuotaDetails, &localPlans))
	if mismatch := localPlans.QuotaDetails[0].Windows[0]; mismatch.Basis != nil {
		t.Fatalf("no basis should attach to an unmatched reset: %+v", mismatch)
	}
}

func TestViewerPlanQuotesClaudeAndCodexWithoutAQuotaReading(t *testing.T) {
	source, viewer := testStore(t), testStore(t)
	server := testPeerServer(t, source)
	check(t, source.addPeer(viewer.id, "", "viewer"))
	route := device.Route{ID: source.id, Direct: server.Listener.Addr().String()}
	client, err := device.PeerClient(viewer.key, route, 5*time.Second)
	check(t, err)
	defer client.CloseIdleConnections()
	date := day(time.Now())
	check(t, source.publish([]Bucket{
		{Day: date, Agent: "claude-code", Model: "claude-sonnet-5-5", Counts: Counts{Input: 100, CacheRead: 900}},
		{Day: date, Agent: "codex", Model: "gpt-6.2-sol", Counts: Counts{Input: 100, CacheRead: 900}},
	}, nil, 0))
	var report Report
	check(t, device.FetchUsage(t.Context(), client, route, "", date, date, device.UsageQuotaDetails, &report))
	if len(report.Quotas) != 0 || !reflect.DeepEqual(report.PlanningProviders, []string{"claude-code", "codex"}) {
		t.Fatalf("model-only providers should be available without invented quotas: %+v", report)
	}
	for _, bucket := range report.Agents {
		query := viewerPlanRequest{Provider: bucket.Agent, Plan: &tokenPlan{ID: "estimate", Name: "用量方案",
			Entries: []tokenPlanEntry{{Mode: "tokens", ModelID: bucket.Model, Quantity: new(int64(1_000_000))}},
		}}
		body, err := json.Marshal(query)
		check(t, err)
		var result viewerPlanResponse
		check(t, device.FetchQuotaPlan(t.Context(), client, route, body, &result))
		if result.Estimate == nil || result.Estimate.BudgetMicros != nil || result.Estimate.TotalCostMicros == nil ||
			*result.Estimate.TotalCostMicros <= 0 || len(result.Estimate.Allocations) != 1 {
			t.Fatalf("%s estimate: %+v", bucket.Agent, result.Estimate)
		}
		row := result.Estimate.Allocations[0]
		if row.ModelID != bucket.Model || row.APIPrice == nil || row.APIPrice.InputPerMTok == nil ||
			row.USDPerMillion == nil || row.PromptCache == nil || row.PromptCache.MedianHitRate != 0.9 {
			t.Fatalf("%s API price and cache history: %+v", bucket.Agent, row)
		}
		_, err = source.writeActiveTokenPlan(query.Provider, query.Plan)
		check(t, err)
	}
	desktop, err := source.windowReport(windowFilter{details: true})
	check(t, err)
	if len(desktop.ProviderPlans) != 2 {
		t.Fatalf("model-only desktop plans: %+v", desktop.ProviderPlans)
	}
	for _, plan := range desktop.ProviderPlans {
		if plan.ModelPlan == nil || plan.ModelPlan.TotalCostMicros == nil || *plan.ModelPlan.TotalCostMicros <= 0 {
			t.Fatalf("desktop provider plan did not have an API estimate: %+v", plan)
		}
	}
}

func TestDesktopQuotaReportExportsGeminiUsageAndSamples(t *testing.T) {
	s := testStore(t)
	now := time.Now().UTC().Truncate(5 * time.Minute)
	first, last := now.Add(-30*time.Minute), now.Add(-10*time.Minute)
	period := 7 * 24 * time.Hour
	reset := first.Add(period)
	const login = "agy-login"
	_, err := s.db.Exec(`INSERT INTO quota_read(provider,account_hash,device,window_id,observed,used_percent,remaining_percent,reset_at,duration_sec)
		VALUES ('antigravity',?,?,'gemini-weekly',?,0,100,?,?),
		       ('antigravity',?,'replica','gemini-weekly',?,10,90,?,?)`,
		login, s.id, first.Unix(), reset.Unix(), period/time.Second,
		login, last.Unix(), reset.Unix(), period/time.Second)
	check(t, err)
	at := first.Add(5 * time.Minute).Unix()
	_, err = s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,events)
		VALUES (?,?,'antigravity-cli','agy/gemini-4-neon-low',?,'cli',30,50,70,0,1000,1),
		       ('replica',?,'antigravity-cli','google/gemini-4-neon-tiered-high',?,'replica',90,150,10,100,2000,1),
		       ('replica',?,'antigravity-cli','anthropic/claude-sonnet-5-5',?,'replica',500,0,0,0,5000,1),
		       ('replica',?,'antigravity-cli','gemini-4-neon','other-login','replica',500,0,0,0,5000,1),
		       (?,?,'antigravity-cli','gemini-4-neon',?,'cli',35,0,65,0,600,1)`,
		s.id, at, login, at, login, at, login, at, s.id, now.Add(-5*time.Minute).Unix(), login)
	check(t, err)

	report, err := s.windowReport(windowFilter{details: true})
	check(t, err)
	data, err := json.Marshal(report)
	check(t, err)
	if strings.Count(string(data), `"recordedUsage"`) != 1 {
		t.Fatalf("expected recorded usage only on the grouped Gemini window, got %s", data)
	}
	type sampleList struct {
		Samples []struct {
			CacheHitRate *float64                       `json:"cacheHitRate"`
			Models       []windowusage.WindowModelUsage `json:"models"`
		} `json:"samples"`
	}
	var exported struct {
		Groups []struct {
			Hash    string `json:"hash"`
			Windows []struct {
				ID            string                   `json:"id"`
				RecordedUsage *windowusage.WindowUsage `json:"recordedUsage"`
				Valuation     sampleList               `json:"valuation"`
				Basis         struct {
					Current sampleList `json:"current"`
				} `json:"basis"`
			} `json:"windows"`
		} `json:"groups"`
	}
	check(t, json.Unmarshal(data, &exported))
	for _, group := range exported.Groups {
		if group.Hash != login {
			continue
		}
		if len(group.Windows) != 1 || group.Windows[0].ID != "gemini-weekly" {
			t.Fatalf("unexpected windows in quota report: %+v", group.Windows)
		}
		window := group.Windows[0]
		recorded := window.RecordedUsage
		wantRecorded := []windowusage.WindowModelUsage{{
			Model: "gemini-4-neon", Tokens: 600, CostMicros: 3600, CacheHitRate: new(float64(145.0 / 400)),
		}}
		if recorded == nil || recorded.Partial || !recorded.From.Equal(first) || !reflect.DeepEqual(recorded.Models, wantRecorded) {
			t.Fatalf("recorded weekly Gemini usage = %+v, want models %+v", recorded, wantRecorded)
		}
		const hit = 80.0 / 300
		wantSample := []windowusage.WindowModelUsage{{
			Model: "gemini-4-neon", Tokens: 250, CostMicros: 1500, CacheHitRate: new(float64(hit)),
		}}
		for path, block := range map[string]sampleList{"valuation": window.Valuation, "basis.current": window.Basis.Current} {
			if len(block.Samples) != 2 {
				t.Fatalf("%s.samples = %+v, want two 5-point samples", path, block.Samples)
			}
			for i, sample := range block.Samples {
				if sample.CacheHitRate == nil || *sample.CacheHitRate != hit || !reflect.DeepEqual(sample.Models, wantSample) {
					t.Errorf("%s.samples[%d] = %+v, want cache hit rate %v and models %+v", path, i, sample, hit, wantSample)
				}
			}
		}
		summary, err := s.windowReport(windowFilter{})
		check(t, err)
		data, err := json.Marshal(summary)
		check(t, err)
		if strings.Contains(string(data), `"recordedUsage"`) {
			t.Fatal("the regular window report included detailed recorded usage")
		}
		return
	}
	t.Fatal("missing Gemini quota group in desktop JSON")
}

func TestViewerKeepsLatestAntigravityWeeklyEstimateAfterOneDeviceReportsATransientReset(t *testing.T) {
	for _, tc := range []struct {
		latest float64
		cost   int64
		jitter time.Duration
	}{{65, 26_000, 0}, {64.99, 25_996, 0}, {64.99, 25_996, time.Second}} {
		s := testStore(t)
		start := time.Now().UTC().Truncate(5 * time.Minute).Add(-time.Hour)
		reset := start.Add(24 * time.Hour)
		read := func(device, hash string, minute int, left float64, end time.Time) Quota {
			t.Helper()
			at := start.Add(time.Duration(minute) * time.Minute)
			_, err := s.db.Exec(`INSERT INTO quota_read(provider,account_hash,device,window_id,observed,used_percent,remaining_percent,reset_at,duration_sec)
				VALUES ('antigravity',?,?,'gemini-weekly',?,?,?,?,604800)`, hash, device, at.Unix(), 100-left, left, end.Unix())
			check(t, err)
			return Quota{Provider: "antigravity", Account: device, Observed: at.Format(time.RFC3339),
				Windows: []Window{{ID: "gemini-weekly", Remaining: &left, ResetAt: end.Format(time.RFC3339)}}}
		}
		read("a", "login", 0, 70, reset)
		read("b", "login", 1, 70, reset)
		read("a", "login", 7, 100, reset.AddDate(0, 0, 6))
		read("b", "login", 8, 69, reset.Add(tc.jitter))
		older := read("a", "login", 13, 65, reset)
		newer := read("b", "login", 14, tc.latest, reset)
		other := read("c", "separate", 15, tc.latest, reset)
		_, err := s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,events)
			VALUES ('a',?,'antigravity-cli','gemini-4-neon','login','cli',100,0,0,0,2000,1)`, start.Add(5*time.Minute).Unix())
		check(t, err)
		report, err := s.windowReport(windowFilter{viewerQuotas: true, viewerDay: day(start)})
		check(t, err)
		rows := assembleViewerQuotas([]Quota{older, newer, other}, report)
		if len(rows) != 2 || rows[0].Account != "login" || rows[1].Account != "separate" {
			t.Fatalf("wrong weekly accounts: %+v", rows)
		}
		got := rows[0].Windows[0]
		if got.ObservedAt != newer.Observed || got.Remaining == nil || *got.Remaining != tc.latest {
			t.Fatalf("lost latest reading of %.2f%% at %s: %+v", tc.latest, newer.Observed, got)
		}
		if got.RecordedUsage == nil || got.Basis == nil || got.Basis.Previous != nil || len(got.Basis.Current.Readings) != 5 {
			t.Fatalf("lost or split the shared window: %+v", got.Basis)
		}
		if got.Estimate == nil || len(got.Estimate.Samples) != 1 || got.Estimate.CostMicros == nil || *got.Estimate.CostMicros != tc.cost {
			t.Fatalf("latest %.2f%% should be worth %d micros: %+v", tc.latest, tc.cost, got.Estimate)
		}
		if separate := rows[1].Windows[0]; separate.Estimate != nil || separate.Status != "insufficient" ||
			separate.Basis == nil || len(separate.Basis.Current.Readings) != 1 {
			t.Fatalf("another account inherited the estimate: %+v", separate)
		}
	}
}

func TestQuotaReportPricesUnpricedAntigravityHistoryAtReadTime(t *testing.T) {
	s := testStore(t)
	now := time.Now().UTC().Truncate(5 * time.Minute)
	first, last, reset := now.Add(-30*time.Minute), now.Add(-15*time.Minute), now.Add(3*time.Hour)
	writeTestFile(t, pricingCachePath(s.home), []byte(`{"schemaVersion":2,"models":{
		"claude-sonnet-5-5":{"inputPerMTok":2,"outputPerMTok":10,"cacheReadPerMTok":0.1}
	}}`))
	for index, at := range []time.Time{first, last} {
		used := 20.0 + float64(5*index)
		_, err := s.db.Exec(`INSERT INTO quota_read(provider,account_hash,device,window_id,observed,used_percent,remaining_percent,reset_at,duration_sec)
			VALUES('antigravity','agy-login',?,'3p-5h',?,?,?,?,18000)`, s.id, at.Unix(), used, 100-used, reset.Unix())
		check(t, err)
	}
	_, err := s.db.Exec(`INSERT INTO fine_usage(device,start,agent,model,account_hash,source,input,output,hit,written,cost,unknown_cost,events)
		VALUES(?,?,'antigravity-cli','agy/claude-sonnet-5-5-medium','agy-login','replica',1000000,200000,1000000,0,0,2,2)`,
		s.id, first.Add(5*time.Minute).Unix())
	check(t, err)
	report, err := s.windowReport(windowFilter{viewerQuotas: true, viewerDay: day(now)})
	check(t, err)
	if len(report.Groups) != 1 || len(report.Groups[0].Windows) != 1 {
		t.Fatalf("missing Antigravity window: %+v", report.Groups)
	}
	window := report.Groups[0].Windows[0]
	if window.Valuation == nil || window.Valuation.FullCostMicros == nil || *window.Valuation.FullCostMicros != 82_000_000 {
		t.Fatalf("missing API budget for known Claude rate: %+v", window.Valuation)
	}
	usage := window.RecordedUsage
	if usage == nil || len(usage.Models) != 1 || usage.Models[0].Model != "claude-sonnet-5-5" ||
		usage.Models[0].CostMicros != 4_100_000 || usage.Models[0].UnknownCost != 0 || usage.Models[0].Tokens != 2_200_000 {
		t.Fatalf("model total did not use the same price match: %+v", usage)
	}
	var cost, unknown int64
	check(t, s.db.QueryRow("SELECT cost, unknown_cost FROM fine_usage").Scan(&cost, &unknown))
	if cost != 0 || unknown != 2 {
		t.Fatal("the report changed replicated ledger rows")
	}
}

func TestViewerQuotaUsesHistoricalIdentityForOlderLinkedReading(t *testing.T) {
	at := time.Now().UTC().Truncate(time.Second)
	remaining := 40.0
	quota := Quota{Provider: "codex", Account: "other-device", Observed: at.Format(time.RFC3339),
		Windows: []Window{{ID: "5h", Remaining: &remaining}}}
	groups := []windowAccount{
		{Provider: "codex", Hash: "same-login", Devices: []windowDevice{{ID: "other-device"}}},
		{Provider: "codex", Hash: "different-login", Devices: []windowDevice{{ID: "other-device"}}},
	}
	readings := []windowusage.Reading{
		{Provider: "codex", Device: "other-device", AccountHash: "same-login", At: at, WindowID: "5h", Remaining: remaining, HasPercent: true},
	}
	if got := viewerQuotaGroup(quota, groups, readings); got != 0 {
		t.Fatalf("older reading resolved to group %d", got)
	}
	readings = append(readings, windowusage.Reading{
		Provider: "codex", Device: "other-device", AccountHash: "different-login", At: at, WindowID: "5h",
		Remaining: remaining, HasPercent: true,
	})
	if got := viewerQuotaGroup(quota, groups, readings); got != -1 {
		t.Fatalf("ambiguous reading attached to group %d", got)
	}
}

func TestViewerQuotaOmitsAnOlderUnassignedCodexReplicaOnly(t *testing.T) {
	now := time.Date(2026, 12, 2, 12, 0, 0, 0, time.UTC)
	current := windowAccount{Provider: "codex", Hash: "verified-login", Windows: []windowView{{
		ID: "codex-primary", ReadingAt: now.Format(time.RFC3339), ResetAt: now.AddDate(0, 0, 7).Format(time.RFC3339),
	}}}
	old := Quota{Provider: "codex", Account: "older-laptop", Observed: now.Add(-72 * time.Hour).Format(time.RFC3339),
		Windows: []Window{{ID: "codex-primary", ResetAt: now.AddDate(0, 0, 3).Format(time.RFC3339)}}}
	if !olderUnassignedCodex(old, current, nil) {
		t.Fatal("the older, unassigned copy of the verified window should not be rendered")
	}
	if olderUnassignedCodex(old, current, []windowusage.Reading{{
		Provider: "codex", Device: old.Account, AccountHash: "different-login",
	}}) {
		t.Fatal("a separately identified account must retain its own window")
	}
	old.Provider = "grok"
	if olderUnassignedCodex(old, current, nil) {
		t.Fatal("the Codex fallback must not conflate Grok accounts")
	}
}
