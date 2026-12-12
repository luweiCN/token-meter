// Package windowusage estimates what a provider subscription window is worth.
// Time progress is reported separately and is never the divisor.
package windowusage

import (
	"math"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
)

const (
	// ConflictPoints is the used-percent gap between devices of one login that
	// marks the readings as disagreeing. The newer device's own drop is then
	// the divisor.
	ConflictPoints            = 5
	minSpan                   = 1
	agyRebaseDropPoints       = 10
	agyRebaseRatio            = 0.5
	earlyResetMinShift        = 10 * time.Minute
	zeroResetMinShift         = time.Minute
	crossDeviceResetTolerance = time.Minute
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
	UnknownCost   int64
	Input         int64
	Output        int64
	CacheRead     int64
	CacheWrite    int64
}

// Reading is one successful quota observation in the provider's own units.
type Reading struct {
	Provider    string
	Device      string
	Name        string
	AccountHash string
	Alias       string
	Email       string
	WindowID    string
	Label       string
	At          time.Time
	Used        float64
	Remaining   float64
	HasPercent  bool
	ResetAt     time.Time
	Duration    time.Duration
	Balance     string
	BalanceUnit string
	// A historical projection must exclude usage after the visible observation.
	LimitUsageToReading bool `json:"-"`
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
	Incomplete        bool
	ReadingAt         time.Time
	ResetAt           time.Time
	Valuation         *Valuation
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
	Samples  []MeterSample       `json:"samples,omitempty"`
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

// Project returns every segment, including windows that have already reset.
// segmentUsage is the numerator for extrapolation. totalUsage is the account
// total and may be filtered independently of the window span.
func Project(now time.Time, readings []Reading, segmentUsage, totalUsage []Usage) []Account {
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
		if row.Daily {
			continue
		}
		ensure(usageKey(row)).addSegment(row)
	}
	for _, row := range totalUsage {
		ensure(usageKey(row)).addTotal(row)
	}
	accounts := make([]Account, 0, len(groups))
	for _, group := range groups {
		accounts = append(accounts, group.account(now))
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
func Current(now time.Time, readings []Reading, segmentUsage, totalUsage []Usage) []Account {
	accounts := Project(now, readings, segmentUsage, totalUsage)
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
	alias    string
	email    string
	emailAt  time.Time
	devices  map[string]string
	readings []Reading
	segment  []Usage
	total    []Usage
	pinned   bool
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

func (g *accountGroup) account(now time.Time) Account {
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
	var order []string
	balances := map[string][]Reading{}
	for _, reading := range g.readings {
		if reading.Balance != "" {
			key := reading.WindowID + "\x00" + reading.BalanceUnit
			balances[key] = append(balances[key], reading)
		}
		if !reading.HasPercent || isCreditBalance(reading) {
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
	for _, id := range order {
		windows := estimateWindows(now, g.provider, splitSegments(byWindow[id]), g.segment, g.devices)
		if ambiguousQoder {
			for i := range windows {
				windows[i].Valuation = nil
				if basis := windows[i].Basis; basis != nil {
					basis.Current.Samples = nil
					if basis.Previous != nil {
						basis.Previous.Samples = nil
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
			balance.Models = PlannerModelUsage(now, g.provider, usage)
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
	if provider != "antigravity" && provider != "claude-code" {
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

func estimateWindows(now time.Time, provider string, segments [][]Reading, usage []Usage, linked map[string]string) []Estimate {
	last := len(segments) - 1
	current := segments[last]
	latest := current[len(current)-1]
	asOf := latest.usageThrough(now)
	var until time.Time
	if asOf.Before(now) {
		// A bucket straddling a published reading can contain later usage.
		until = time.Unix(bucketUnix(asOf), 0)
	}
	usage = usageForWindow(provider, latest.WindowID, usage, until)
	var previous *WindowCycle
	var earlier []WindowCycleSummary
	windows := make([]Estimate, 0, len(segments))
	var priorReadingAt time.Time
	for i, segment := range segments {
		closed := i < last
		window, measured := estimateSegment(now, segment, usage, linked, closed, priorReadingAt)
		priorReadingAt = segment[len(segment)-1].At
		switch {
		case !closed:
			if window.ResetAt.IsZero() || now.Before(window.ResetAt) {
				window.Valuation = currentWindowValuation(*window.RemainingPercent, measured)
			}
			slices.Reverse(earlier)
			window.Basis = &WindowBasis{Current: windowCycle(segment, measured), Previous: previous, Earlier: earlier}
			window.Models = PlannerModelUsage(asOf, provider, usage)
		case i == last-1:
			cycle := windowCycle(segment, measured)
			previous = &cycle
		case i >= last-1-earlierComparisonCycles:
			earlier = append(earlier, WindowCycleSummary{
				From: segment[0].At.UTC(), Through: priorReadingAt.UTC(), Samples: measured,
			})
		}
		windows = append(windows, window)
	}
	return windows
}

func windowCycle(segment []Reading, samples []MeterSample) WindowCycle {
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

func estimateSegment(now time.Time, readings []Reading, usage []Usage, linked map[string]string, closed bool, priorReadingAt time.Time) (Estimate, []MeterSample) {
	official := readings[0].Device
	officialAt := readings[0].At
	for _, reading := range readings[1:] {
		if reading.At.After(officialAt) {
			official, officialAt = reading.Device, reading.At
		}
	}
	var own []Reading
	latest := map[string]Reading{}
	for _, reading := range readings {
		if reading.Device == official {
			own = append(own, reading)
		}
		if previous, ok := latest[reading.Device]; !ok || reading.At.After(previous.At) {
			latest[reading.Device] = reading
		}
	}
	first, last := own[0], own[len(own)-1]
	span := last.Used - first.Used
	if span < 0 {
		span = 0
	}
	start, end := bucketUnix(first.At), bucketUnix(last.At)
	var tokens, cost int64
	hasUnknownCost := false
	seen := map[string]bool{}
	for _, row := range usage {
		sec := row.Start.UTC().Unix()
		if sec < start || sec > end {
			continue
		}
		tokens += row.Tokens
		cost += row.CostMicros
		hasUnknownCost = hasUnknownCost || row.UnknownCost > 0
		seen[row.Device] = true
	}
	minUsed, maxUsed := 0.0, 0.0
	firstDevice := true
	for _, reading := range latest {
		if firstDevice {
			minUsed, maxUsed = reading.Used, reading.Used
			firstDevice = false
			continue
		}
		minUsed = math.Min(minUsed, reading.Used)
		maxUsed = math.Max(maxUsed, reading.Used)
	}
	used, remaining, observed := last.Used, last.Remaining, span
	estimate := Estimate{
		ID: last.WindowID, Label: last.Label, Closed: closed,
		TimeProgress: timeProgress(now, last, closed), OfficialUsed: &used, ObservedSpan: &observed,
		PartialStart: first.Used >= minSpan, Tokens: tokens, CostMicros: cost,
		RemainingPercent: &remaining, Conflict: maxUsed-minUsed >= ConflictPoints, ReadingAt: last.At, ResetAt: last.ResetAt,
	}
	if !closed {
		estimate.RecordedUsage = recordedWindowUsage(now, readings[0], last, priorReadingAt, usage)
	}
	for device := range linked {
		if !seen[device] {
			estimate.Incomplete = true
			break
		}
	}
	if span >= minSpan {
		fullTokens := roundRatio(tokens, span)
		estimate.FullTokens = &fullTokens
		if !closed {
			remainTokens := roundRemain(fullTokens, remaining)
			estimate.RemainTokens = &remainTokens
		}
		if !hasUnknownCost {
			fullCost := roundRatio(cost, span)
			estimate.FullCostMicros = &fullCost
			if !closed {
				remainCost := roundRemain(fullCost, remaining)
				estimate.RemainCostMicros = &remainCost
			}
		}
	}
	samples := percentageSamples(readings, usage)
	costs := costsInSamples(completePercentageSamples(samples))
	if costs.count > 0 {
		estimate.WorthMedianMicros = roundedCount(costs.median * 100 / percentStep)
		estimate.WorthMeanMicros = roundedCount(costs.mean * 100 / percentStep)
		estimate.WorthSlices = costs.count
	}
	if spent, ok := spentWorth(readings, usage); ok {
		estimate.WorthMedianMicros = &spent
		estimate.WorthMeanMicros = nil
		estimate.WorthSlices = 0
		estimate.WorthSpent = true
	}
	return estimate, samples
}

type seenReading struct {
	reading Reading
	segment int
}

func segmentMatches(seg []Reading, reading Reading) bool {
	ref := seg[len(seg)-1]
	if ref.Duration > 0 && reading.Duration > 0 && ref.Duration != reading.Duration {
		return false
	}
	if !ref.ResetAt.IsZero() && !reading.ResetAt.IsZero() {
		delta := reading.ResetAt.Sub(ref.ResetAt)
		if delta < 0 {
			delta = -delta
		}
		if delta >= crossDeviceResetTolerance {
			return false
		}
	}
	return true
}

func insertSegment(segments [][]Reading, seen map[string]seenReading, reading Reading, minIdx int) ([][]Reading, int) {
	insertAt := len(segments)
	if !reading.ResetAt.IsZero() {
		for i := minIdx; i < len(segments); i++ {
			ref := segments[i][len(segments[i])-1]
			if !ref.ResetAt.IsZero() && ref.ResetAt.Sub(reading.ResetAt) >= crossDeviceResetTolerance {
				insertAt = i
				break
			}
		}
	}
	segments = append(segments, nil)
	copy(segments[insertAt+1:], segments[insertAt:])
	segments[insertAt] = []Reading{reading}
	for dev, state := range seen {
		if state.segment >= insertAt {
			state.segment++
			seen[dev] = state
		}
	}
	return segments, insertAt
}

func splitSegments(readings []Reading) [][]Reading {
	sorted := append([]Reading(nil), readings...)
	sortReadings(sorted)
	seen := map[string]seenReading{}
	var segments [][]Reading
	for i, reading := range sorted {
		previous, ok := seen[reading.Device]
		active := len(segments) - 1
		if active >= 0 && isolatedAntigravityReset(segments[active], reading, sorted[i+1:]) {
			continue
		}
		index := -1
		switch {
		case active == -1:
			segments = append(segments, []Reading{reading})
			index = 0
		case ok && !startsNewWindow(previous.reading, reading):
			index = previous.segment
			segments[index] = append(segments[index], reading)
		case ok && previous.segment == active:
			segments = append(segments, []Reading{reading})
			index = len(segments) - 1
		case ok:
			for i := active; i > previous.segment; i-- {
				if segmentMatches(segments[i], reading) {
					index = i
					segments[index] = append(segments[index], reading)
					break
				}
			}
			if index < 0 {
				segments, index = insertSegment(segments, seen, reading, previous.segment+1)
			}
		default:
			for i := active; i >= 0; i-- {
				if segmentMatches(segments[i], reading) {
					index = i
					segments[index] = append(segments[index], reading)
					break
				}
			}
			if index < 0 {
				segments, index = insertSegment(segments, seen, reading, 0)
			}
		}
		seen[reading.Device] = seenReading{reading: reading, segment: index}
	}
	return segments
}

// A waking device may have missed the current window. Use the latest
// account reading as the reference for a one-off full allowance.
func isolatedAntigravityReset(active []Reading, reading Reading, later []Reading) bool {
	previous := active[len(active)-1]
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
	if previous.Duration > 0 && next.Duration > 0 && previous.Duration != next.Duration {
		return true
	}
	if resetChanged(previous, next) || resetAdvancedWithDrop(previous, next) {
		return true
	}
	// Antigravity can revise remaining quota while the reset time remains
	// the same. Small corrections stay within the existing window, while a
	// large expansion drop (e.g. a mid-window plan upgrade) opens a new window.
	if next.Provider == "antigravity" && !previous.ResetAt.IsZero() && !next.ResetAt.IsZero() {
		const eps = 1e-6
		return previous.Used-next.Used >= agyRebaseDropPoints-eps && next.Used <= previous.Used*agyRebaseRatio+eps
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

func roundRatio(value int64, span float64) int64 {
	return int64(math.Round(float64(value) * 100 / span))
}

func roundRemain(full int64, remaining float64) int64 {
	return int64(math.Round(float64(full) * remaining / 100))
}

func bucketUnix(at time.Time) int64 {
	return at.UTC().Unix() / 300 * 300
}

// Assign groups machines for the provider page. Antigravity uses the account
// evidence supplied by the source or the report. Other providers can use saved
// labels and the single login observed on a device.
func Assign(now time.Time, readings []Reading, segmentUsage, totalUsage []Usage, labels map[string]string) []Account {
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
		}
		group := groups[key]
		if group == nil {
			group = &accountGroup{pinned: true, provider: provider, hash: groupHash, alias: alias, email: email}
			groups[key] = group
		}
		return group
	}
	for _, reading := range readings {
		ensure(reading.Provider, reading.Device, reading.AccountHash).addReading(reading)
	}
	for _, row := range segmentUsage {
		if row.Daily {
			continue
		}
		ensure(usageProvider(row), row.Device, row.AccountHash).addSegment(row)
	}
	for _, row := range totalUsage {
		ensure(usageProvider(row), row.Device, row.AccountHash).addTotal(row)
	}
	accounts := make([]Account, 0, len(groups))
	for _, group := range groups {
		accounts = append(accounts, group.account(now))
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

// spentWorth is the included quota once the meter has been seen reaching 100%.
// The amount is the recorded cost from the window start until the first full
// reading. Spend after that is the balance, and a bar that was already full
// when first observed is not priced from whatever happened earlier.
func spentWorth(readings []Reading, usage []Usage) (int64, bool) {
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
	if !found || filled.ResetAt.IsZero() || filled.Duration <= 0 {
		return 0, false
	}
	start := filled.ResetAt.Add(-filled.Duration)
	if !start.Before(filled.At) {
		return 0, false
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
