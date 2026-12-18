// Package windowusage estimates what a provider subscription window is worth.
// Time progress is reported separately and is never the divisor.
package windowusage

import (
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
)

const (
	// ConflictPoints is the minimum cross-device discrepancy in percentage points.
	ConflictPoints            = 5
	minSpan                   = 1
	earlyResetMinShift        = 10 * time.Minute
	zeroResetMinShift         = time.Minute
	crossDeviceResetTolerance = time.Minute
	usageBucket               = 5 * time.Minute
	earlierComparisonCycles   = 2
)

// Usage is one device's tokens inside a bucket. Daily rows are account totals
// only; they are not inside a five-minute window span.
type Usage struct {
	Provider      string
	Device        string
	Name          string
	AccountHash   string
	Alias         string
	Agent         string
	Model         string
	Start         time.Time
	AccountingDay string // Origin's calendar date. Empty for an undated device bucket.
	Daily         bool
	Tokens        int64
	CostMicros    int64
	PricedZero    bool // A verified zero price, distinct from legacy buckets without a price.
	UnknownCost   int64
	Input         int64
	Output        int64
	CacheRead     int64
	CacheWrite    int64
}

// Reading is one successful quota observation in the provider's own units.
type Reading struct {
	Provider         string
	Device           string
	Name             string
	AccountHash      string
	Alias            string
	Email            string
	WindowID         string
	Label            string
	At               time.Time
	Used             float64
	Remaining        float64
	HasPercent       bool
	ResetAt          time.Time
	Duration         time.Duration
	Balance          string
	BalanceUnit      string
	IdentityConflict bool `json:"-"`
	// A historical projection must exclude usage after the visible observation.
	LimitUsageToReading bool `json:"-"`
	agyRebase           bool
	agyCoalesced        bool
	agyReviewedThrough  time.Time
}

func (r Reading) usageThrough(now time.Time) time.Time {
	if r.LimitUsageToReading && r.At.Before(now) {
		return r.At
	}
	return now
}

// Account is one login, or one unhashed alias or device.
type Account struct {
	Provider    string
	Hash        string
	Label       string
	Devices     []string
	Windows     []Estimate
	Balances    []Balance
	Links       []DeviceLink
	Tokens      int64
	CostMicros  int64
	Input       int64
	Output      int64
	CacheRead   int64
	CacheWrite  int64
	UnknownCost int64
	HasUsage    bool
}

// DeviceLink is one machine that contributed to an account.
type DeviceLink struct {
	ID   string
	Name string
}

// Balance holds an official amount and its optional usage-based valuation.
type Balance struct {
	Label     string
	Amount    string
	Unit      string
	At        time.Time
	IsCredit  bool
	Valuation *Valuation
	Models    []ModelUsage
}

// Estimate is one quota window segment.
type Estimate struct {
	ID                string
	Label             string
	Closed            bool
	TimeProgress      *float64
	OfficialUsed      *float64
	ObservedSpan      *float64
	PartialStart      bool
	Tokens            int64
	CostMicros        int64
	FullTokens        *int64
	FullCostMicros    *int64
	RemainTokens      *int64
	RemainCostMicros  *int64
	RemainingPercent  *float64
	Conflict          bool
	ReviewedThrough   time.Time `json:"-"`
	Coalesced         bool      `json:"-"`
	Incomplete        bool
	ReadingAt         time.Time
	ResetAt           time.Time
	Valuation         *Valuation
	EstimateContext   *EstimateContext
	Basis             *WindowBasis
	Models            []ModelUsage
	RecordedUsage     *WindowUsage
	WorthMedianMicros *int64
	WorthMeanMicros   *int64
	WorthSlices       int
	// WorthSpent is the recorded cost of the included quota once the meter
	// has reached 100%. Later spend belongs to the balance.
	WorthSpent bool
}

type WindowBasis struct {
	Current  WindowCycle          `json:"current"`
	Previous *WindowCycle         `json:"previous,omitempty"`
	Earlier  []WindowCycleSummary `json:"earlier,omitempty"`
}

type WindowCycle struct {
	Readings []WindowObservation `json:"readings"`
	Samples  []MeterSample       `json:"samples"`
}

type WindowCycleSummary struct {
	From    time.Time     `json:"from"`
	Through time.Time     `json:"through"`
	Samples []MeterSample `json:"samples,omitempty"`
}

type WindowObservation struct {
	At        time.Time `json:"at"`
	Remaining float64   `json:"remainingPercent"`
}

// ProviderForAgent maps a usage agent onto the quota provider it can belong to.
// Unmapped agents are not attributed to an official login.
func ProviderForAgent(agent string) string {
	switch agent {
	case "codex":
		return "codex"
	case "claude", "claude-code":
		return "claude-code"
	case "antigravity", "antigravity-cli":
		return "antigravity"
	case "grok":
		return "grok"
	default:
		return ""
	}
}

// Unattributed AGY usage prevents claims of first use but cannot contribute
// to any login's quota, even when a device has only one known login.
func (row Usage) canMeasure() bool {
	return !row.Daily && (row.AccountHash != "" || usageProvider(row) != "antigravity")
}

func (row Usage) hasMeterUsage() bool {
	return !row.Daily && (row.Tokens > 0 || row.CostMicros > 0 || row.UnknownCost > 0)
}

// Project returns every segment, including windows that have already reset.
// segmentUsage is the numerator for extrapolation. totalUsage is the account
// total and may be filtered independently of the window span.
func Project(now time.Time, readings []Reading, segmentUsage, totalUsage []Usage, issues ...UsageIssue) []Account {
	groups := map[string]*accountGroup{}
	ensure := func(key string) *accountGroup {
		group := groups[key]
		if group == nil {
			group = &accountGroup{}
			groups[key] = group
		}
		return group
	}
	for _, reading := range readings {
		ensure(accountKey(reading.Provider, reading.AccountHash, reading.Alias, reading.Device)).addReading(reading)
	}
	for _, row := range segmentUsage {
		if !row.canMeasure() {
			continue
		}
		ensure(usageKey(row)).addSegment(row)
	}
	for _, row := range totalUsage {
		ensure(usageKey(row)).addTotal(row)
	}
	return projectGroups(now, groups, readings, segmentUsage, issues)
}

func projectGroups(now time.Time, groups map[string]*accountGroup, readings []Reading, usage []Usage, issues []UsageIssue) []Account {
	issues = slices.Clone(issues)
	for _, row := range usage {
		if row.AccountHash == "" && !row.Daily {
			issues = append(issues, UsageIssue{Kind: IssueUnassigned, Device: row.Device, Provider: usageProvider(row), Model: row.Model,
				From: row.Start, Through: row.Start.Add(usageBucket)})
		}
	}
	issueIndex := indexUsageIssues(issues)
	byLogin := map[string][]*accountGroup{}
	for _, group := range groups {
		if group.login != "" {
			byLogin[group.login] = append(byLogin[group.login], group)
		}
	}
	accounts := make([]Account, 0, len(groups))
	for _, group := range groups {
		item := group.account(now, byLogin[group.login], issueIndex)
		for _, window := range item.Windows {
			if c := window.EstimateContext; c != nil && c.Kind == EstimateFirst &&
				(item.Hash == "" || hasPriorEvidence(item, window, readings, usage)) {
				c.Kind = EstimateUnavailable
			}
		}
		accounts = append(accounts, item)
	}
	sort.Slice(accounts, func(i, j int) bool {
		if accounts[i].Provider != accounts[j].Provider {
			return accounts[i].Provider < accounts[j].Provider
		}
		if accounts[i].Label != accounts[j].Label {
			return accounts[i].Label < accounts[j].Label
		}
		return accounts[i].Hash < accounts[j].Hash
	})
	return accounts
}

// Current returns the open segment of each window.
func Current(now time.Time, readings []Reading, segmentUsage, totalUsage []Usage, issues ...UsageIssue) []Account {
	accounts := Project(now, readings, segmentUsage, totalUsage, issues...)
	out := make([]Account, 0, len(accounts))
	for _, account := range accounts {
		open := make([]Estimate, 0, len(account.Windows))
		for _, window := range account.Windows {
			if !window.Closed {
				open = append(open, window)
			}
		}
		account.Windows = open
		if len(account.Windows) == 0 && len(account.Balances) == 0 && account.Tokens == 0 && account.CostMicros == 0 {
			continue
		}
		out = append(out, account)
	}
	return out
}

type accountGroup struct {
	provider string
	hash     string
	login    string // Raw login key when Assign can split a login by label.
	alias    string
	email    string
	emailAt  time.Time
	devices  map[string]string
	readings []Reading
	segment  []Usage
	total    []Usage
	pinned   bool
	unlinked bool // Shared display group without a login or manual label.
}

func (g *accountGroup) addReading(reading Reading) {
	if !g.pinned {
		g.provider = reading.Provider
		g.hash = reading.AccountHash
		if g.alias == "" {
			g.alias = reading.Alias
		}
		if reading.Email != "" && (g.email == "" || !reading.At.Before(g.emailAt)) {
			g.email = reading.Email
			g.emailAt = reading.At
		}
	}
	g.remember(reading.Device, reading.Name)
	g.readings = append(g.readings, reading)
}

func (g *accountGroup) addSegment(row Usage) {
	g.noteUsage(row)
	g.segment = append(g.segment, row)
}

func (g *accountGroup) addTotal(row Usage) {
	g.noteUsage(row)
	g.total = append(g.total, row)
}

func (g *accountGroup) noteUsage(row Usage) {
	if !g.pinned {
		if g.provider == "" {
			g.provider = usageProvider(row)
		}
		if g.hash == "" {
			g.hash = row.AccountHash
		}
		if g.alias == "" {
			g.alias = row.Alias
		}
	} else if g.provider == "" {
		g.provider = usageProvider(row)
	}
	g.remember(row.Device, row.Name)
}

func (g *accountGroup) remember(id, name string) {
	if id == "" {
		return
	}
	if g.devices == nil {
		g.devices = map[string]string{}
	}
	if existing, ok := g.devices[id]; !ok || (name != "" && existing == "") {
		g.devices[id] = name
	}
}

func (g *accountGroup) account(now time.Time, peers []*accountGroup, issues usageIssueIndex) Account {
	account := Account{Provider: g.provider, Hash: g.hash, Label: g.label()}
	type namedDevice struct{ id, name string }
	links := make([]namedDevice, 0, len(g.devices))
	for id, name := range g.devices {
		if name == "" {
			name = id
		}
		links = append(links, namedDevice{id, name})
	}
	sort.Slice(links, func(i, j int) bool {
		if links[i].name != links[j].name {
			return links[i].name < links[j].name
		}
		return links[i].id < links[j].id
	})
	for _, link := range links {
		account.Devices = append(account.Devices, link.name)
		account.Links = append(account.Links, DeviceLink{ID: link.id, Name: link.name})
	}
	for _, row := range g.total {
		account.HasUsage = true
		account.Tokens += row.Tokens
		account.CostMicros += row.CostMicros
		account.Input += row.Input
		account.Output += row.Output
		account.CacheRead += row.CacheRead
		account.CacheWrite += row.CacheWrite
		account.UnknownCost += row.UnknownCost
	}
	byWindow := map[string][]Reading{}
	amounts := map[string][]Reading{}
	var order []string
	balances := map[string][]Reading{}
	for _, reading := range g.readings {
		if reading.Balance != "" {
			key := reading.WindowID + "\x00" + reading.BalanceUnit
			balances[key] = append(balances[key], reading)
		}
		if isCreditBalance(reading) {
			continue
		}
		if !reading.HasPercent {
			if reading.Balance != "" {
				amounts[reading.WindowID] = append(amounts[reading.WindowID], reading)
			}
			continue
		}
		if _, ok := byWindow[reading.WindowID]; !ok {
			order = append(order, reading.WindowID)
		}
		byWindow[reading.WindowID] = append(byWindow[reading.WindowID], reading)
	}
	creditStreams := 0
	for _, history := range balances {
		if isCreditBalance(history[0]) {
			creditStreams++
		}
	}
	ambiguousQoder := g.provider == "qoder" && len(byWindow)+creditStreams > 1
	sort.Strings(order)
	if len(order) > 0 {
		slices.SortFunc(g.segment, func(a, b Usage) int { return a.Start.Compare(b.Start) })
	}
	for _, id := range order {
		windows := g.estimateWindows(now, splitSegments(byWindow[id]), amounts[id], peers, issues)
		if ambiguousQoder {
			for i := range windows {
				windows[i].Valuation = nil
				windows[i].EstimateContext = &EstimateContext{Kind: EstimateUnavailable}
				if basis := windows[i].Basis; basis != nil {
					basis.Current.Samples = []MeterSample{}
					if basis.Previous != nil {
						basis.Previous.Samples = []MeterSample{}
					}
					basis.Earlier = nil
				}
				windows[i].RecordedUsage = nil
				windows[i].FullTokens = nil
				windows[i].FullCostMicros = nil
				windows[i].RemainTokens = nil
				windows[i].RemainCostMicros = nil
				windows[i].WorthMedianMicros = nil
				windows[i].WorthMeanMicros = nil
				windows[i].WorthSlices = 0
				windows[i].WorthSpent = false
			}
		}
		account.Windows = append(account.Windows, windows...)
	}
	for _, history := range balances {
		latest := history[0]
		for _, r := range history[1:] {
			if r.At.After(latest.At) || (r.At.Equal(latest.At) && r.Device < latest.Device) {
				latest = r
			}
		}
		balance := Balance{Label: latest.Label, Amount: latest.Balance, Unit: latest.BalanceUnit, At: latest.At, IsCredit: isCreditBalance(latest)}
		if balance.IsCredit {
			usage := g.segment
			if g.hash == "" && (g.alias == "" || g.alias == "未指定") && len(g.devices) > 1 {
				usage = nil
				for _, row := range g.segment {
					if row.Device == latest.Device {
						usage = append(usage, row)
					}
				}
			}
			asOf := latest.usageThrough(now)
			var until time.Time
			if asOf.Before(now) {
				// A bucket straddling a published reading can contain later usage.
				until = time.Unix(bucketUnix(asOf), 0)
			}
			modelUsage := attributedUsage(usageForWindow(g.provider, "", usage, until), latest.AccountHash)
			balance.Models = PlannerModelUsage(asOf, g.provider, modelUsage)
			if creditStreams == 1 && !ambiguousQoder {
				balance.Valuation = creditValuation(latest, history, g.readings, usage)
			}
		}
		account.Balances = append(account.Balances, balance)
	}
	sort.Slice(account.Balances, func(i, j int) bool {
		if account.Balances[i].Label != account.Balances[j].Label {
			return account.Balances[i].Label < account.Balances[j].Label
		}
		return account.Balances[i].Unit < account.Balances[j].Unit
	})
	return account
}

// Antigravity reports separate quota pools for Gemini and Claude/GPT. Only
// known model families can contribute to a pool's API equivalent.
func usageForWindow(provider, windowID string, usage []Usage, until time.Time) []Usage {
	if provider != "antigravity" && provider != "claude-code" && until.IsZero() {
		return usage
	}
	var filtered []Usage
	for _, row := range usage {
		if !until.IsZero() && !row.Start.Before(until) {
			continue
		}
		if ModelMatchesWindow(provider, windowID, row.Model) {
			filtered = append(filtered, row)
		}
	}
	return filtered
}

func ModelMatchesWindow(provider, windowID, model string) bool {
	if provider == "antigravity" && windowID != "" {
		pool := AntigravityWindowPool(windowID)
		return pool != "" && AntigravityModelPool(model) == pool
	}
	if provider != "claude-code" {
		return true
	}
	base := account.AntigravityBaseModel(model)
	if family, ok := strings.CutPrefix(windowID, "claude-seven_day_"); ok {
		switch family {
		case "sonnet", "opus", "fable", "haiku":
			return strings.HasPrefix(base, "claude-"+family+"-")
		}
	}
	if label, ok := strings.CutPrefix(windowID, "claude-weekly-"); ok {
		label = strings.TrimPrefix(label, "claude-")
		for _, family := range []string{"sonnet", "opus", "fable", "haiku", "mythos"} {
			if label == family || strings.HasPrefix(label, family+"-") {
				return base == "claude-"+label || strings.HasPrefix(base, "claude-"+label+"-")
			}
		}
	}
	return true
}

func AntigravityWindowPool(windowID string) string {
	switch windowID {
	case "gemini-5h", "gemini-weekly":
		return "gemini"
	case "3p-5h", "3p-weekly":
		return "3p"
	default:
		return ""
	}
}

func AntigravityModelPool(model string) string {
	model = strings.ToLower(strings.TrimSpace(model))
	model = model[strings.LastIndexByte(model, '/')+1:]
	switch {
	case strings.HasPrefix(model, "gemini-"):
		return "gemini"
	case strings.HasPrefix(model, "claude-"), strings.HasPrefix(model, "gpt-"):
		return "3p"
	default:
		return ""
	}
}

func (g *accountGroup) label() string {
	if g.email != "" {
		return g.email
	}
	if g.hash != "" {
		return "已识别的登录"
	}
	if g.alias != "" {
		return g.alias
	}
	for id, name := range g.devices {
		if name != "" {
			return name
		}
		return id
	}
	return ""
}

// Rows are time-ordered within an account. Restrict each cycle to its own
// buckets so a long history is not scanned again for every meter movement.
func cycleUsage(rows []Usage, segments []quotaCycle, i int, asOf time.Time) ([]Usage, []UsageIssue) {
	cycle := segments[i]
	first, until := cycle.readings[0].At, cycle.last().At
	from := first
	if cycle.duration > 0 {
		if cycle.readings[0].Used == 0 {
			from = first.Truncate(usageBucket)
		}
		if start := cycle.latestReset.Add(-cycle.duration); start.After(from) {
			from = start
		}
	}
	if i > 0 {
		prior := segments[i-1]
		if prior.last().At.After(from) {
			from = prior.last().At
		}
		// Respect a natural boundary even with clock jitter. An early
		// reset, however, supersedes the old scheduled deadline.
		if prior.latestReset.After(from) && prior.latestReset.Sub(first) < crossDeviceResetTolerance {
			from = prior.latestReset
		}
	}
	if i+1 < len(segments) {
		if next := segments[i+1].readings[0].At; next.Before(until) {
			until = next
		}
	}
	if asOf.Before(until) {
		until = asOf
	}
	if !from.Before(until) {
		return nil, nil
	}
	overlapStart := sort.Search(len(rows), func(j int) bool { return rows[j].Start.Add(usageBucket).After(from) })
	overlapEnd := sort.Search(len(rows), func(j int) bool { return !rows[j].Start.Before(until) })
	lower := sort.Search(overlapEnd-overlapStart, func(j int) bool { return !rows[overlapStart+j].Start.Before(from) }) + overlapStart
	upper := sort.Search(overlapEnd-lower, func(j int) bool { return rows[lower+j].Start.Add(usageBucket).After(until) }) + lower
	var edges []UsageIssue
	for _, boundaryRows := range [][]Usage{rows[overlapStart:lower], rows[upper:overlapEnd]} {
		for _, row := range boundaryRows {
			if !row.hasMeterUsage() {
				continue
			}
			start, end := row.Start, row.Start.Add(usageBucket)
			if start.Before(from) {
				start = from
			}
			if end.After(until) {
				end = until
			}
			edges = append(edges, UsageIssue{Kind: IssueBucketBoundary, From: start, Through: end})
		}
	}
	return rows[lower:upper], edges
}

func attributedUsage(usage []Usage, hash string) []Usage {
	if hash == "" {
		return usage
	}
	unassigned := func(row Usage) bool { return row.AccountHash != hash }
	if !slices.ContainsFunc(usage, unassigned) {
		return usage
	}
	return slices.DeleteFunc(slices.Clone(usage), unassigned)
}

func (g *accountGroup) estimateWindows(now time.Time, segments []quotaCycle, amounts []Reading, peers []*accountGroup, issues usageIssueIndex) []Estimate {
	last := len(segments) - 1
	latest := segments[last].last()
	asOf := latest.usageThrough(now)
	var until time.Time
	if asOf.Before(now) {
		// A bucket straddling a published reading can contain later usage.
		until = time.Unix(bucketUnix(asOf), 0)
	}
	usage := usageForWindow(g.provider, latest.WindowID, g.segment, until)
	// Leave the straddling bucket visible to the estimator as coverage
	// evidence. Its amounts are only used if a cycle can contain it safely.
	meterUsage := attributedUsage(usageForWindow(g.provider, latest.WindowID, g.segment, time.Time{}), latest.AccountHash)
	windows := make([]Estimate, len(segments))
	open := &windows[last]
	basis := &WindowBasis{}
	devices := make(map[string]bool, len(g.devices))
	for device := range g.devices {
		devices[device] = true
	}
	measureCycles(asOf, segments, meterUsage, g.unlinked, devices, issues)
	for i := last; i >= 0; i-- {
		segment := segments[i].readings
		measured := segments[i].samples
		var priorReadingAt time.Time
		if i > 0 {
			priorReadingAt = segments[i-1].last().At
		}
		window := estimateSegment(now, segments[i], usage, meterUsage, i < last, priorReadingAt)
		windows[i] = window
		switch {
		case i == last:
			basis.Current = windowCycle(segment, measured)
			open.Basis = basis
			open.Models = PlannerModelUsage(asOf, g.provider, attributedUsage(usage, latest.AccountHash))
		case i == last-1:
			cycle := windowCycle(segment, measured)
			basis.Previous = &cycle
		case i >= last-1-earlierComparisonCycles:
			basis.Earlier = append(basis.Earlier, WindowCycleSummary{
				From: segment[0].At.UTC(), Through: window.ReadingAt.UTC(), Samples: measured,
			})
		}
	}
	open.estimate(now, segments, amounts, peers, issues)
	if value := open.Valuation; value != nil {
		open.FullTokens, open.FullCostMicros = value.FullTokens, value.FullCostMicros
		open.RemainTokens, open.RemainCostMicros = value.Tokens, value.CostMicros
	}
	return windows
}

func windowCycle(segment []Reading, samples []MeterSample) WindowCycle {
	// An explicit empty list prevents legacy clients from falling back to
	// valuation.samples when this cycle has no movement of its own.
	if samples == nil {
		samples = []MeterSample{}
	}
	cycle := WindowCycle{Readings: make([]WindowObservation, 0, len(segment)), Samples: samples}
	seen := make(map[WindowObservation]bool, len(segment))
	for _, reading := range segment {
		point := WindowObservation{At: reading.At.UTC(), Remaining: reading.Remaining}
		if !seen[point] {
			cycle.Readings = append(cycle.Readings, point)
			seen[point] = true
		}
	}
	return cycle
}

func estimateSegment(now time.Time, cycle quotaCycle, usage, meterUsage []Usage, closed bool, priorReadingAt time.Time) Estimate {
	readings := cycle.readings
	official := readings[0].Device
	officialAt := readings[0].At
	for _, reading := range readings[1:] {
		if reading.At.After(officialAt) {
			official, officialAt = reading.Device, reading.At
		}
	}
	var own []Reading
	for _, reading := range readings {
		if reading.Device == official {
			own = append(own, reading)
		}
	}
	first, last := own[0], own[len(own)-1]
	span := last.Used - first.Used
	if span < 0 {
		span = 0
	}
	start := bucketUnix(first.At)
	through := last.At
	if now.Before(through) {
		through = now
	}
	var tokens, cost int64
	for _, row := range usage {
		sec := row.Start.UTC().Unix()
		if sec < start || row.Start.Add(usageBucket).After(through) {
			continue
		}
		tokens += row.Tokens
		cost += row.CostMicros
	}
	used, remaining, observed := last.Used, last.Remaining, span
	estimate := Estimate{
		ID: last.WindowID, Label: last.Label, Closed: closed,
		TimeProgress: timeProgress(now, last, closed), OfficialUsed: &used, ObservedSpan: &observed,
		PartialStart: first.Used >= minSpan, Tokens: tokens, CostMicros: cost,
		RemainingPercent: &remaining, Conflict: cycle.conflict, ReviewedThrough: cycle.last().agyReviewedThrough,
		Coalesced: last.agyCoalesced,
		ReadingAt: last.At, ResetAt: last.ResetAt,
	}
	if !closed {
		estimate.RecordedUsage = recordedWindowUsage(now, readings[0], last, priorReadingAt, usage)
		for _, issue := range cycle.usageIssues {
			if issue.Kind.excludesTokens() {
				estimate.Incomplete = true
				if estimate.RecordedUsage != nil && issue.overlaps(estimate.RecordedUsage.From, estimate.RecordedUsage.Through) {
					estimate.RecordedUsage.Partial = true
				}
			}
		}
	}
	if !cycle.conflict {
		if value := currentWindowValuation(remaining, cycle.samples); value != nil {
			if closed {
				estimate.FullTokens, estimate.FullCostMicros = value.FullTokens, value.FullCostMicros
			}
			estimate.WorthMedianMicros = value.FullCostMicros
			for _, sample := range completePercentageSamples(cycle.samples) {
				if percentageCost(sample) != nil {
					estimate.WorthSlices++
				}
			}
		}
	}
	if spent, ok := spentWorth(through, readings, meterUsage, cycle.usageIssues...); ok && !cycle.conflict && verifiedCycle(last, readings) {
		estimate.WorthMedianMicros = &spent
		estimate.WorthMeanMicros = nil
		estimate.WorthSlices = 0
		estimate.WorthSpent = true
	}
	return estimate
}

type seenReading struct {
	reading Reading
	segment int
}

// Keep the known period across missing fields. Clock jitter narrows the
// interval of buckets that can safely be assigned to this cycle.
type quotaCycle struct {
	readings                   []Reading
	duration                   time.Duration
	earliestReset, latestReset time.Time
	samples                    []MeterSample
	conflict                   bool
	usageIssues                []UsageIssue
}

func (c quotaCycle) last() Reading { return c.readings[len(c.readings)-1] }

func (c *quotaCycle) add(r Reading) {
	c.readings = append(c.readings, r)
	if r.Duration > 0 {
		c.duration = r.Duration
	}
	if !r.ResetAt.IsZero() {
		if c.earliestReset.IsZero() || r.ResetAt.Before(c.earliestReset) {
			c.earliestReset = r.ResetAt
		}
		if r.ResetAt.After(c.latestReset) {
			c.latestReset = r.ResetAt
		}
	}
}

func (c quotaCycle) fits(r Reading) bool {
	if c.duration > 0 && r.Duration > 0 && c.duration != r.Duration {
		return false
	}
	if !c.earliestReset.IsZero() && !r.At.Before(c.earliestReset) {
		return false
	}
	duration := max(c.duration, r.Duration)
	if duration <= 0 {
		return true
	}
	first := c.readings[0]
	if r.At.Sub(first.At) >= duration {
		return false
	}
	reset := c.latestReset
	if r.ResetAt.After(reset) {
		reset = r.ResetAt
	}
	if !first.ResetAt.IsZero() && MatchingReset(first.ResetAt, reset) {
		reset = first.ResetAt
	}
	return reset.IsZero() || !first.At.Before(reset.Add(-duration))
}

// MatchingReset tolerates the sub-minute jitter between device observations.
func MatchingReset(a, b time.Time) bool {
	return a.Sub(b).Abs() < crossDeviceResetTolerance
}

func segmentMatches(seg quotaCycle, reading Reading) bool {
	return seg.fits(reading) && (seg.latestReset.IsZero() || reading.ResetAt.IsZero() || MatchingReset(seg.latestReset, reading.ResetAt))
}

func insertSegment(segments []quotaCycle, seen map[string]seenReading, reading Reading, minIdx int) ([]quotaCycle, int) {
	insertAt := len(segments)
	if !reading.ResetAt.IsZero() {
		for i := minIdx; i < len(segments); i++ {
			reset := segments[i].latestReset
			if !reset.IsZero() && reset.Sub(reading.ResetAt) >= crossDeviceResetTolerance {
				insertAt = i
				break
			}
		}
	}
	segments = append(segments, quotaCycle{})
	copy(segments[insertAt+1:], segments[insertAt:])
	segments[insertAt] = quotaCycle{}
	for dev, state := range seen {
		if state.segment >= insertAt {
			state.segment++
			seen[dev] = state
		}
	}
	return segments, insertAt
}

func splitSegments(readings []Reading) []quotaCycle {
	sorted := append([]Reading(nil), readings...)
	sortReadings(sorted)
	sorted = reviewAntigravityReadings(sorted)
	sorted = mergeAntigravitySecond(sorted)
	seen := map[string]seenReading{}
	var segments []quotaCycle
	var period time.Duration
	periodStart := 0
	for i, reading := range sorted {
		active := len(segments) - 1
		if active >= 0 && isolatedAntigravityReset(segments[active], reading, sorted[i+1:]) {
			continue
		}
		// A returning device must not reconnect two equal periods across an
		// intervening change observed on another device.
		if reading.Duration > 0 {
			if reading.agyRebase || period > 0 && period != reading.Duration {
				periodStart = len(segments)
				clear(seen)
			}
			period = reading.Duration
		}
		previous, ok := seen[reading.Device]
		index := -1
		if ok && segments[previous.segment].fits(reading) &&
			(sameAntigravityWindow(previous.reading, reading) || !startsNewWindow(previous.reading, reading)) {
			index = previous.segment
		} else {
			first := periodStart
			if ok {
				first = previous.segment + 1
			}
			for i := active; i >= first; i-- {
				if segmentMatches(segments[i], reading) {
					index = i
					break
				}
			}
			if index < 0 {
				segments, index = insertSegment(segments, seen, reading, first)
			}
		}
		segments[index].add(reading)
		seen[reading.Device] = seenReading{reading: reading, segment: index}
	}
	return segments
}

// A waking device may have missed the current window. Use the latest
// account reading as the reference for a one-off full allowance.
func isolatedAntigravityReset(active quotaCycle, reading Reading, later []Reading) bool {
	previous := active.last()
	if reading.Provider != "antigravity" || reading.AccountHash == "" || reading.AccountHash != previous.AccountHash ||
		reading.Duration != previous.Duration || reading.Used != 0 || !resetAdvancedWithDrop(previous, reading) {
		return false
	}
	for _, next := range later {
		if !next.At.Before(previous.ResetAt) || next.ResetAt.IsZero() || !segmentMatches(active, next) {
			return false
		}
		// When the two tolerance ranges overlap, a tie cannot rule out a real reset.
		if next.ResetAt.Sub(previous.ResetAt).Abs() >= next.ResetAt.Sub(reading.ResetAt).Abs() {
			return false
		}
		if next.Device == reading.Device {
			return next.AccountHash == reading.AccountHash && next.Used > 0 && !startsNewWindow(previous, next)
		}
	}
	return false
}

func startsNewWindow(previous, next Reading) bool {
	if differentPeriod(previous, next) {
		return true
	}
	if resetChanged(previous, next) || resetAdvancedWithDrop(previous, next) {
		return true
	}
	// Antigravity can revise remaining quota while the reset time remains
	// the same. Small corrections stay within the existing window, while a
	// large expansion drop (e.g. a mid-window plan upgrade) opens a new window.
	if next.Provider == "antigravity" && !previous.ResetAt.IsZero() && !next.ResetAt.IsZero() {
		return account.AntigravityAllowanceDrop(previous.Used, next.Used)
	}
	return next.Used < previous.Used-0.5
}

// resetAdvancedWithDrop catches an early reset or mid-window plan upgrade
// whose new reset timestamp shifts forward by less than half a period while
// reported usage simultaneously resets or drops.
func resetAdvancedWithDrop(previous, next Reading) bool {
	if previous.ResetAt.IsZero() || next.ResetAt.IsZero() {
		return false
	}
	advance := next.ResetAt.Sub(previous.ResetAt)
	if advance <= 0 {
		return false
	}
	if advance >= zeroResetMinShift && previous.Used >= 1 && next.Used <= 0.5 {
		return true
	}
	return advance >= earlyResetMinShift && next.Used < previous.Used-0.5
}

// resetChanged reports a new window. Official reset timestamps jitter by
// seconds, and some meters recompute them on every poll. A real reset moves
// the timestamp by about one full period, so a shift under half a period
// stays in the same window.
func resetChanged(previous, next Reading) bool {
	if previous.ResetAt.IsZero() || next.ResetAt.IsZero() {
		return false
	}
	delta := next.ResetAt.Sub(previous.ResetAt)
	if delta < 0 {
		delta = -delta
	}
	duration := previous.Duration
	if next.Duration > 0 && (duration <= 0 || next.Duration < duration) {
		duration = next.Duration
	}
	if duration <= 0 {
		return delta >= time.Hour
	}
	return delta*2 >= duration
}

func timeProgress(now time.Time, official Reading, closed bool) *float64 {
	full := 100.0
	if closed || (!official.ResetAt.IsZero() && !now.Before(official.ResetAt)) {
		return &full
	}
	if official.Duration <= 0 || official.ResetAt.IsZero() {
		return nil
	}
	elapsed := now.Sub(official.ResetAt.Add(-official.Duration))
	if elapsed < 0 {
		elapsed = 0
	}
	progress := float64(elapsed) / float64(official.Duration) * 100
	if progress > 100 {
		progress = 100
	}
	return &progress
}

func bucketUnix(at time.Time) int64 {
	return at.Truncate(usageBucket).Unix()
}

// Assign groups machines for the provider page. Antigravity uses the account
// evidence supplied by the source or the report. Other providers can use saved
// labels and the single login observed on a device.
func Assign(now time.Time, readings []Reading, segmentUsage, totalUsage []Usage, labels map[string]string, issues ...UsageIssue) []Account {
	latest := map[string]struct {
		hash string
		at   time.Time
	}{}
	deviceHashes := map[string]map[string]bool{}
	labelHashes := map[string]map[string]bool{}
	rememberLabelHash := func(provider, device, hash string) {
		if provider == "" || hash == "" || labels == nil {
			return
		}
		label := strings.TrimSpace(labels[provider+"\x00"+device])
		if label == "" {
			return
		}
		lkey := provider + "\x00" + label
		if labelHashes[lkey] == nil {
			labelHashes[lkey] = map[string]bool{}
		}
		labelHashes[lkey][hash] = true
	}
	rememberLogin := func(provider, device, hash string, at time.Time) {
		if provider == "" || device == "" || hash == "" {
			return
		}
		key := provider + "\x00" + device
		if deviceHashes[key] == nil {
			deviceHashes[key] = map[string]bool{}
		}
		deviceHashes[key][hash] = true
		rememberLabelHash(provider, device, hash)
		old, ok := latest[key]
		if ok && !at.After(old.at) {
			return
		}
		latest[key] = struct {
			hash string
			at   time.Time
		}{hash, at}
	}
	emails := map[string]struct {
		email string
		at    time.Time
	}{}
	for _, reading := range readings {
		rememberLogin(reading.Provider, reading.Device, reading.AccountHash, reading.At)
		if reading.AccountHash == "" || reading.Email == "" {
			continue
		}
		key := reading.Provider + "\x00" + reading.AccountHash
		old, ok := emails[key]
		if ok && !reading.At.After(old.at) {
			continue
		}
		emails[key] = struct {
			email string
			at    time.Time
		}{reading.Email, reading.At}
	}
	for _, row := range segmentUsage {
		rememberLogin(usageProvider(row), row.Device, row.AccountHash, time.Time{})
	}
	for _, row := range totalUsage {
		rememberLogin(usageProvider(row), row.Device, row.AccountHash, time.Time{})
	}
	groups := map[string]*accountGroup{}
	ensure := func(provider, device, hash string) *accountGroup {
		label := ""
		if labels != nil {
			label = strings.TrimSpace(labels[provider+"\x00"+device])
		}
		effHash := hash
		if provider != "antigravity" && effHash == "" && len(deviceHashes[provider+"\x00"+device]) == 1 {
			effHash = latest[provider+"\x00"+device].hash
		}
		var key, groupHash, alias, email string
		var unlinked bool
		switch {
		case effHash != "":
			if provider != "antigravity" && label != "" && len(labelHashes[provider+"\x00"+label]) == 1 {
				key, alias = provider+"\x00u:"+label, label
			} else {
				key, groupHash = provider+"\x00h:"+effHash, effHash
				email = emails[provider+"\x00"+effHash].email
			}
		case provider == "antigravity":
			key, alias = accountKey(provider, "", "", device), "未指定"
		case label != "":
			key, alias = provider+"\x00u:"+label, label
		default:
			key, alias = provider+"\x00shared", "未指定"
			unlinked = true
		}
		group := groups[key]
		if group == nil {
			group = &accountGroup{pinned: true, provider: provider, hash: groupHash, alias: alias, email: email, unlinked: unlinked}
			groups[key] = group
		}
		if hash != "" && group.login == "" {
			group.login = accountKey(provider, hash, "", "")
		}
		return group
	}
	for _, reading := range readings {
		ensure(reading.Provider, reading.Device, reading.AccountHash).addReading(reading)
	}
	for _, row := range segmentUsage {
		if !row.canMeasure() {
			continue
		}
		ensure(usageProvider(row), row.Device, row.AccountHash).addSegment(row)
	}
	for _, row := range totalUsage {
		ensure(usageProvider(row), row.Device, row.AccountHash).addTotal(row)
	}
	return projectGroups(now, groups, readings, segmentUsage, issues)
}

// spentWorth is the included quota once the meter has been seen reaching 100%.
// The amount is the recorded cost from the window start until the first full
// reading. Spend after that is the balance, and a bar that was already full
// when first observed is not priced from whatever happened earlier.
func spentWorth(asOf time.Time, readings []Reading, usage []Usage, issues ...UsageIssue) (int64, bool) {
	series := make([]Reading, 0, len(readings))
	for _, reading := range readings {
		if reading.HasPercent {
			series = append(series, reading)
		}
	}
	if len(series) < 2 {
		return 0, false
	}
	sortReadings(series)
	high := -1.0
	var filled Reading
	found := false
	for _, reading := range series {
		if reading.Used <= high {
			continue
		}
		if high >= 0 && high < exhaustedPercent && reading.Used >= exhaustedPercent {
			filled = reading
			found = true
			break
		}
		high = reading.Used
	}
	if !found || filled.At.After(asOf) || filled.ResetAt.IsZero() || filled.Duration <= 0 {
		return 0, false
	}
	start := filled.ResetAt.Add(-filled.Duration)
	if !start.Before(filled.At) {
		return 0, false
	}
	for _, issue := range issues {
		if issue.excludesCost() && issue.overlaps(start, filled.At) {
			return 0, false
		}
	}
	for _, row := range usage {
		end := row.Start.Add(usageBucket)
		if row.hasMeterUsage() && row.Start.Before(filled.At) && end.After(start) &&
			(row.Start.Before(start) || end.After(filled.At)) {
			return 0, false
		}
	}
	measured := usageBetween(start, filled.At, usage, true)
	if measured.unpriced || measured.cost < 1 {
		return 0, false
	}
	return measured.cost, true
}

func accountKey(provider, hash, alias, device string) string {
	switch {
	case hash != "":
		return provider + "\x00h:" + hash
	case provider != "antigravity" && alias != "":
		return provider + "\x00a:" + alias
	default:
		return provider + "\x00d:" + device
	}
}

func usageKey(row Usage) string {
	return accountKey(usageProvider(row), row.AccountHash, row.Alias, row.Device)
}

func usageProvider(row Usage) string {
	if row.Provider != "" {
		return row.Provider
	}
	if provider := ProviderForAgent(row.Agent); provider != "" {
		return provider
	}
	return row.Agent
}
