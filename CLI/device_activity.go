package main

import (
	"context"
	"database/sql"
	"fmt"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

type ActivityGroup struct {
	Name          string `json:"name"`
	Conversations int    `json:"conversations"`
}

type DeviceActivity struct {
	From          string          `json:"from"`
	To            string          `json:"to"`
	Projects      int             `json:"projectCount"`
	Agents        int             `json:"agentCount"`
	Conversations int             `json:"conversationCount"`
	ByAgent       []ActivityGroup `json:"byAgent"`
	ByProject     []ActivityGroup `json:"byProject"`
	Partial       bool            `json:"partial,omitempty"`
}

// Activity identities stay on the source. Replicas receive only the counts and labels.
type activityMember struct {
	day, agent, conversation string
	project, projectName     string
}

const localActivitySchema = `
CREATE TABLE IF NOT EXISTS local_activity (
 file TEXT NOT NULL, id TEXT NOT NULL, day TEXT NOT NULL, conversation TEXT NOT NULL,
 project TEXT NOT NULL, label TEXT NOT NULL, PRIMARY KEY(file,id)
);
CREATE INDEX IF NOT EXISTS local_activity_day ON local_activity(day);
CREATE INDEX IF NOT EXISTS sample_day ON samples(day);
`

const saveLocalActivity = `INSERT INTO local_activity VALUES(?,?,?,?,?,?)
	ON CONFLICT(file,id) DO UPDATE SET (day,conversation,project,label)=
	(excluded.day,excluded.conversation,excluded.project,excluded.label)
	WHERE (day,conversation,project,label) IS NOT
	(excluded.day,excluded.conversation,excluded.project,excluded.label)`

type localActivityObservation struct {
	activityMember
	id, turn string
}

func localActivity(db *sql.DB, from, to string) ([]activityMember, map[string]bool, error) {
	rows, err := db.Query(`SELECT s.id,s.day,s.agent,coalesce(a.conversation,''),
		coalesce(a.project,''),coalesce(a.label,''),coalesce(i.turn, linked.turn, '')
	FROM samples s
	LEFT JOIN local_activity a ON a.file=s.file AND a.id=s.id AND a.day=s.day
	LEFT JOIN claw_evidence e ON e.file=s.file AND e.id=s.id
	LEFT JOIN claw_identities i ON i.id=s.id
	LEFT JOIN claw_identities linked ON linked.id=e.response AND e.response!=''
	WHERE s.day BETWEEN ? AND ? ORDER BY s.id,`+strings.ReplaceAll(samplePriority, "file", "s.file"), from, to)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	var selected []localActivityObservation
	aliases := make(map[string]string)
	turns := make(map[string]string)
	for rows.Next() {
		var row localActivityObservation
		if err := rows.Scan(&row.id, &row.day, &row.agent, &row.conversation, &row.project, &row.projectName, &row.turn); err != nil {
			return nil, nil, err
		}
		if len(selected) == 0 || selected[len(selected)-1].id != row.id {
			selected = append(selected, row)
		}
		if row.conversation != "" {
			recordActivityAlias(aliases, row.id, row.conversation)
			if row.turn != "" {
				recordActivityAlias(turns, row.turn, row.conversation)
			}
		}
	}
	if err := rows.Err(); err != nil {
		return nil, nil, err
	}
	missing := make(map[string]bool)
	var members []activityMember
	for _, row := range selected {
		conversation, knownTurn := turns[row.turn]
		if !knownTurn {
			conversation = aliases[row.id]
		}
		if conversation == "" {
			missing[row.day] = true
			continue
		}
		row.conversation = "native\x00" + conversation
		members = append(members, row.activityMember)
	}
	return members, missing, nil
}

func recordActivityAlias(aliases map[string]string, id, conversation string) {
	if existing, ok := aliases[id]; !ok {
		aliases[id] = conversation
	} else if existing != conversation {
		aliases[id] = ""
	}
}

func desktopActivity(ctx context.Context, db *sql.Tx, first, end time.Time) ([]activityMember, error) {
	sessionColumns, err := columns(db, "agent_sessions")
	if err != nil {
		return nil, err
	}
	conversation := "s.source_session_key"
	project := "s.project_id"
	root := ""
	if sessionColumns["root_session_key"] {
		conversation = "coalesce(nullif(s.root_session_key, ''), s.source_session_key)"
		project = "coalesce(parent.project_id, s.project_id)"
		root = `LEFT JOIN agent_sessions parent ON parent.source_kind = s.source_kind
			AND parent.source_session_key = s.root_session_key AND parent.status != 'deleted'`
	}
	rows, err := db.QueryContext(ctx, `
		SELECT DISTINCT date(e.observed_epoch_ms / 1000, 'unixepoch', 'localtime'),
			s.provider_id, s.source_kind, `+conversation+`,
			coalesce(p.canonical_path, ''), coalesce(p.display_name, '')
		FROM usage_events e
		JOIN agent_sessions s ON s.id = e.session_id
		`+root+`
		LEFT JOIN projects p ON p.id = `+project+`
		WHERE e.observed_epoch_ms >= ? AND e.observed_epoch_ms < ?
			AND s.status != 'deleted' AND s.provider_id NOT IN ('openclaw', 'hermes')`,
		first.UnixMilli(), end.UnixMilli())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var members []activityMember
	roots := map[string]string{}
	for rows.Next() {
		var member activityMember
		var kind, key string
		if err := rows.Scan(&member.day, &member.agent, &kind, &key, &member.project, &member.projectName); err != nil {
			return nil, err
		}
		member.conversation = kind + "\x00" + key
		if member.project != "" {
			root, ok := roots[member.project]
			if !ok {
				root = activityRepository(ctx, member.project)
				roots[member.project] = root
			}
			if root != "" {
				member.project = root
				member.projectName = filepath.Base(root)
			}
			member.project = digest("project", member.project)
		}
		members = append(members, member)
	}
	return members, rows.Err()
}

func activityRepository(ctx context.Context, path string) string {
	if !filepath.IsAbs(path) {
		return ""
	}
	// Git lists the main checkout first, including when invoked in a linked worktree.
	output, err := exec.CommandContext(ctx, "git", "-C", path, "worktree", "list", "--porcelain", "-z").Output()
	if err != nil {
		return ""
	}
	first, _, _ := strings.Cut(string(output), "\x00")
	root, found := strings.CutPrefix(first, "worktree ")
	if !found || !filepath.IsAbs(root) {
		return ""
	}
	return filepath.Clean(root)
}

func activityWindows(today time.Time, members []activityMember, buckets []Bucket, missing map[string]bool, incomplete bool) []DeviceActivity {
	result := make([]DeviceActivity, 0, 3)
	to := day(today)
	for _, days := range []int{1, 7, 30} {
		from := day(today.AddDate(0, 0, 1-days))
		result = append(result, summarizeActivity(from, to, members, buckets, missing, incomplete))
	}
	return result
}

func (s *Store) fillDeviceActivity(ctx context.Context, report *Report, from, to string) {
	if len(report.Devices) != 1 || report.Devices[0].Activity != nil {
		return
	}
	selected := &report.Devices[0]
	if !selected.Local {
		s.fetchPeerActivity(ctx, selected, from, to)
		return
	}
	start, end, precise := device.TimedRange(from, to)
	if !precise {
		first, last := from, to
		if first == "" {
			first = "0001-01-01"
		}
		if last == "" {
			last = day(time.Now())
		}
		var err error
		start, err = time.ParseInLocation(time.DateOnly, first, time.Local)
		if err != nil {
			return
		}
		end, err = time.ParseInLocation(time.DateOnly, last, time.Local)
		if err != nil {
			return
		}
		end = end.AddDate(0, 0, 1)
	}
	if !end.After(start) {
		return
	}
	firstFull := usageMidnight(start, time.Local)
	if firstFull.Before(start) {
		firstFull = firstFull.AddDate(0, 0, 1)
	}
	lastFull := usageMidnight(end, time.Local).AddDate(0, 0, -1)
	var members []activityMember
	var missing map[string]bool
	var nativeRead, desktopRead bool
	if !lastFull.Before(firstFull) {
		local, unknown, err := localActivity(s.db, day(firstFull), day(lastFull))
		if err == nil {
			nativeRead = true
			members, missing = local, unknown
		}
	}
	if db, err := readDB(filepath.Join(s.home, ".token-meter", "tokenmeter.sqlite")); err == nil {
		defer db.Close()
		if tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true}); err == nil {
			defer tx.Rollback()
			if desktop, err := desktopActivity(ctx, tx, start, end); err == nil {
				desktopRead = true
				members = append(members, desktop...)
			}
		}
	}
	if !nativeRead && !desktopRead {
		return
	}
	partial := selected.PartialSources > 0 || report.TimePrecision == "partial"
	activity := summarizeActivity(day(start.In(time.Local)), day(end.Add(-time.Nanosecond).In(time.Local)), members, report.Agents, missing, partial)
	activity.From, activity.To = from, to
	selected.Activity = &activity
}

func (s *Store) fetchPeerActivity(ctx context.Context, selected *Device, from, to string) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	routes, err := s.peerRoutes(ctx, selected.ID, false)
	if err != nil || len(routes) != 1 {
		return
	}
	client, err := s.peerClient(routes[0], 3*time.Second)
	if err != nil {
		return
	}
	defer client.CloseIdleConnections()
	var remote Report
	if device.FetchUsage(ctx, client, routes[0], "local", from, to, device.UsageSummary, &remote) == nil &&
		len(remote.Devices) == 1 && remote.Devices[0].ID == selected.ID && remote.Devices[0].Local &&
		s.checkOutboundGrant(ctx, selected.ID, false) == nil {
		selected.Activity = remote.Devices[0].Activity
	}
}

func summarizeActivity(from, to string, members []activityMember, buckets []Bucket, missing map[string]bool, incomplete bool) DeviceActivity {
	inside := func(date string) bool { return date >= from && date <= to }
	conversations := map[string]bool{}
	agents := map[string]bool{}
	covered := map[[2]string]bool{}
	byAgent := map[string]map[string]bool{}
	byProject := map[string]map[string]bool{}
	projectNames := map[string]string{}
	for _, member := range members {
		if !inside(member.day) {
			continue
		}
		agents[member.agent] = true
		covered[[2]string{member.day, member.agent}] = true
		conversations[member.conversation] = true
		recordConversation(byAgent, member.agent, member.conversation)
		recordConversation(byProject, member.project, member.conversation)
		if member.project != "" {
			projectNames[member.project] = activityProjectName(member.projectName)
		}
	}
	partial := incomplete
	for date := range missing {
		if inside(date) {
			partial = true
		}
	}
	for _, bucket := range buckets {
		if (bucket.Day == "" || inside(bucket.Day)) && (bucket.Counts.hasUsage() || bucket.Events > 0) {
			agents[bucket.Agent] = true
			if bucket.Day == "" && len(byAgent[bucket.Agent]) == 0 || bucket.Day != "" && !covered[[2]string{bucket.Day, bucket.Agent}] {
				partial = true
			}
		}
	}
	labels := distinctProjectLabels(projectNames)
	labels[""] = "未归属项目"
	return DeviceActivity{
		From: from, To: to, Projects: len(projectNames), Agents: len(agents),
		Conversations: len(conversations), ByAgent: activityGroups(byAgent, nil),
		ByProject: activityGroups(byProject, labels), Partial: partial,
	}
}

func recordConversation(groups map[string]map[string]bool, group, conversation string) {
	if groups[group] == nil {
		groups[group] = map[string]bool{}
	}
	groups[group][conversation] = true
}

func activityProjectName(value string) string {
	name := filepath.Base(strings.ReplaceAll(strings.TrimSpace(value), "\\", "/"))
	if name == "." || name == "/" || name == "" || !replicaText(name) {
		return "项目"
	}
	return name
}

func distinctProjectLabels(projects map[string]string) map[string]string {
	ids := make([]string, 0, len(projects))
	used := map[string]int{"未归属项目": 1}
	for id, name := range projects {
		ids = append(ids, id)
		used[name]++
	}
	sort.Strings(ids)
	labels := make(map[string]string, len(projects))
	for _, id := range ids {
		name := projects[id]
		label := name
		if used[name] > 1 {
			for ordinal := 1; ; ordinal++ {
				label = fmt.Sprintf("%s (%d)", name, ordinal)
				if used[label] == 0 {
					used[label] = 1
					break
				}
			}
		}
		labels[id] = label
	}
	return labels
}

func activityGroups(groups map[string]map[string]bool, labels map[string]string) []ActivityGroup {
	rows := make([]ActivityGroup, 0, len(groups))
	for group, conversations := range groups {
		name := group
		if labels != nil {
			name = labels[group]
		}
		rows = append(rows, ActivityGroup{Name: name, Conversations: len(conversations)})
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Conversations != rows[j].Conversations {
			return rows[i].Conversations > rows[j].Conversations
		}
		return rows[i].Name < rows[j].Name
	})
	return rows
}

func (a DeviceActivity) valid() bool {
	from, err := time.Parse(time.DateOnly, a.From)
	if err != nil {
		return false
	}
	to, err := time.Parse(time.DateOnly, a.To)
	if err != nil {
		return false
	}
	days := int(to.Sub(from)/(24*time.Hour)) + 1
	if (days != 1 && days != 7 && days != 30) || a.Projects < 0 || a.Agents < 0 || a.Conversations < 0 ||
		a.ByAgent == nil || a.ByProject == nil {
		return false
	}
	for _, groups := range [][]ActivityGroup{a.ByAgent, a.ByProject} {
		seen := map[string]bool{}
		for _, group := range groups {
			if group.Name == "" || !replicaText(group.Name) || group.Conversations <= 0 ||
				group.Conversations > a.Conversations || seen[group.Name] {
				return false
			}
			seen[group.Name] = true
		}
	}
	projects := len(a.ByProject)
	for _, group := range a.ByProject {
		if group.Name == "未归属项目" {
			projects--
		}
	}
	return len(a.ByAgent) <= a.Agents && projects == a.Projects
}
