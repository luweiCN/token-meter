// Package windowusage estimates what a provider subscription window is worth.
// Time progress is reported separately and is never the divisor.
package windowusage

import (
	"math"
	"sort"
	"strings"
	"time"
)

const (
	// ConflictPoints is the used-percent gap between devices of one login that
	// marks the readings as disagreeing. The newer device's own drop is then
	// the divisor.
	ConflictPoints = 5
	minSpan        = 1
)

// Usage is one device's tokens inside a bucket. Daily rows are account totals
// only; they are not inside a five-minute window span.
type Usage struct {
	Provider    string
	Device      string
	Name        string
	AccountHash string
	Alias       string
	Agent       string
	Model       string
	Start       time.Time
	Daily       bool
	Tokens      int64
	CostMicros  int64
	Input       int64
	Output      int64
	CacheRead   int64
	CacheWrite  int64
}

// Reading is one successful quota observation. Amount-only readings stay in
// their reported unit and are not extrapolated.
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
}

// Account is one login, or one unhashed alias or device.
type Account struct {
	Provider   string
	Hash       string
	Label      string
	Devices    []string
	Windows    []Estimate
	Balances   []Balance
	Links      []DeviceLink
	Tokens     int64
	CostMicros int64
	Input      int64
	Output     int64
	CacheRead  int64
	CacheWrite int64
}

// DeviceLink is one machine that contributed to an account.
type DeviceLink struct {
	ID   string
	Name string
}

// Balance is an official amount copied as reported.
type Balance struct {
	Label  string
	Amount string
	Unit   string
	At     time.Time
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
	WorthMedianMicros *int64
	WorthMeanMicros   *int64
	WorthSlices       int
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
		account.Tokens += row.Tokens
		account.CostMicros += row.CostMicros
		account.Input += row.Input
		account.Output += row.Output
		account.CacheRead += row.CacheRead
		account.CacheWrite += row.CacheWrite
	}
	byWindow := map[string][]Reading{}
	var order []string
	balances := map[string]Balance{}
	for _, reading := range g.readings {
		if reading.Balance != "" {
			key := reading.WindowID + "\x00" + reading.BalanceUnit
			old, ok := balances[key]
			if !ok || reading.At.After(old.At) {
				balances[key] = Balance{Label: reading.Label, Amount: reading.Balance, Unit: reading.BalanceUnit, At: reading.At}
			}
		}
		if !reading.HasPercent {
			continue
		}
		if _, ok := byWindow[reading.WindowID]; !ok {
			order = append(order, reading.WindowID)
		}
		byWindow[reading.WindowID] = append(byWindow[reading.WindowID], reading)
	}
	sort.Strings(order)
	for _, id := range order {
		segments := splitSegments(byWindow[id])
		for i, segment := range segments {
			account.Windows = append(account.Windows, estimateSegment(now, segment, g.segment, g.devices, i < len(segments)-1))
		}
	}
	for _, balance := range balances {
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

func estimateSegment(now time.Time, readings []Reading, usage []Usage, linked map[string]string, closed bool) Estimate {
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
	seen := map[string]bool{}
	for _, row := range usage {
		sec := row.Start.UTC().Unix()
		if sec < start || sec > end {
			continue
		}
		tokens += row.Tokens
		cost += row.CostMicros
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
		RemainingPercent: &remaining, Conflict: maxUsed-minUsed >= ConflictPoints, ReadingAt: last.At,
	}
	for device := range linked {
		if !seen[device] {
			estimate.Incomplete = true
			break
		}
	}
	if span >= minSpan {
		fullTokens := roundRatio(tokens, span)
		fullCost := roundRatio(cost, span)
		estimate.FullTokens = &fullTokens
		estimate.FullCostMicros = &fullCost
		if !closed {
			remainTokens := roundRemain(fullTokens, remaining)
			remainCost := roundRemain(fullCost, remaining)
			estimate.RemainTokens = &remainTokens
			estimate.RemainCostMicros = &remainCost
		}
	}
	median, mean, slices := sliceWorth(readings, usage)
	estimate.WorthMedianMicros = median
	estimate.WorthMeanMicros = mean
	estimate.WorthSlices = slices
	return estimate
}

func splitSegments(readings []Reading) [][]Reading {
	sorted := append([]Reading(nil), readings...)
	sort.SliceStable(sorted, func(i, j int) bool {
		if !sorted[i].At.Equal(sorted[j].At) {
			return sorted[i].At.Before(sorted[j].At)
		}
		return sorted[i].Device < sorted[j].Device
	})
	type seenReading struct {
		reading Reading
		segment int
	}
	seen := map[string]seenReading{}
	var segments [][]Reading
	for _, reading := range sorted {
		previous, ok := seen[reading.Device]
		split := ok && (reading.Used < previous.reading.Used-0.5 || resetChanged(previous.reading, reading))
		index := len(segments) - 1
		switch {
		case len(segments) == 0 || split:
			segments = append(segments, nil)
			index = len(segments) - 1
		case ok:
			index = previous.segment
		}
		segments[index] = append(segments[index], reading)
		seen[reading.Device] = seenReading{reading: reading, segment: index}
	}
	return segments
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

// Assign groups machines for the provider page. A saved label wins. A row that
// already has a login hash stays on that login. A row with no hash joins the
// latest login observed on that same machine. Machines with neither a hash nor
// a label share one group per provider. A wrong label only changes this estimate.
func Assign(now time.Time, readings []Reading, segmentUsage, totalUsage []Usage, labels map[string]string) []Account {
	latest := map[string]struct {
		hash string
		at   time.Time
	}{}
	rememberLogin := func(provider, device, hash string, at time.Time) {
		if provider == "" || device == "" || hash == "" {
			return
		}
		key := provider + "\x00" + device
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
		var key, groupHash, alias, email string
		switch {
		case label != "":
			key, alias = provider+"\x00u:"+label, label
		default:
			if hash == "" {
				hash = latest[provider+"\x00"+device].hash
			}
			if hash != "" {
				key, groupHash = provider+"\x00h:"+hash, hash
				email = emails[provider+"\x00"+hash].email
			} else {
				key, alias = provider+"\x00shared", "未指定"
			}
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

// sliceWorth prices a window from each 5-point run of official consumption.
// Cost inside a run is spread evenly across it. A leftover under 5 points is
// not an estimate. A run with no recorded cost is skipped, so a missing log
// cannot price the window at zero.
func sliceWorth(readings []Reading, usage []Usage) (median, mean *int64, n int) {
	series := make([]Reading, 0, len(readings))
	for _, reading := range readings {
		if reading.HasPercent {
			series = append(series, reading)
		}
	}
	if len(series) < 2 {
		return nil, nil, 0
	}
	sort.SliceStable(series, func(i, j int) bool {
		if !series[i].At.Equal(series[j].At) {
			return series[i].At.Before(series[j].At)
		}
		return series[i].Device < series[j].Device
	})
	const slicePoints = 5.0
	var points, pending float64
	var estimates []float64
	includeStart := true
	for i := 1; i < len(series); i++ {
		prev, next := series[i-1], series[i]
		if next.Used < prev.Used-0.5 {
			points, pending = 0, 0
			includeStart = true
			continue
		}
		delta := next.Used - prev.Used
		if delta <= 0 {
			continue
		}
		pending += float64(costBetween(prev.At, next.At, usage, includeStart))
		includeStart = false
		points += delta
		for points >= slicePoints-1e-6 {
			take := pending * (slicePoints / points)
			if take >= 1 {
				estimates = append(estimates, take/slicePoints*100)
			}
			pending -= take
			points -= slicePoints
			if points < 0 {
				points = 0
			}
		}
	}
	if len(estimates) == 0 {
		return nil, nil, 0
	}
	sort.Float64s(estimates)
	n = len(estimates)
	mid := estimates[n/2]
	if n%2 == 0 {
		mid = (estimates[n/2-1] + estimates[n/2]) / 2
	}
	med := int64(math.Round(mid))
	var sum float64
	for _, value := range estimates {
		sum += value
	}
	avg := int64(math.Round(sum / float64(n)))
	return &med, &avg, n
}

func costBetween(prev, next time.Time, usage []Usage, includeStart bool) int64 {
	start, end := bucketUnix(prev), bucketUnix(next)
	var cost int64
	for _, row := range usage {
		sec := row.Start.UTC().Unix()
		if sec > end {
			continue
		}
		if includeStart {
			if sec < start {
				continue
			}
		} else if sec <= start {
			continue
		}
		cost += row.CostMicros
	}
	return cost
}

func accountKey(provider, hash, alias, device string) string {
	switch {
	case hash != "":
		return provider + "\x00h:" + hash
	case alias != "":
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
