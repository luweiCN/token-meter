package windowusage

import (
	"slices"
	"sort"
	"time"
)

type Issue string

const (
	IssueSyncGap         Issue = "syncGap"
	IssueScanFailed      Issue = "scanFailed"
	IssueDayBoundary     Issue = "dayBoundary"
	IssueBucketBoundary  Issue = "bucketBoundary"
	IssueUnassigned      Issue = "unassigned"
	IssueMissingPrice    Issue = "missingPrice"
	IssueMissingUsage    Issue = "missingUsage"
	IssueMultiStep       Issue = "multiStep"
	IssueReadingConflict Issue = "readingConflict"
)

// UsageIssue scopes a coverage finding to its source, model and time. Empty
// fields describe an unknown scope. Model is matched against the window pool.
type UsageIssue struct {
	Kind                          Issue
	Device, Provider, Model, Hash string
	From, Through                 time.Time
	TokenOnly                     bool
}

func (issue UsageIssue) overlaps(from, through time.Time) bool {
	if !issue.Through.IsZero() && !from.Before(issue.Through) {
		return false
	}
	return issue.From.IsZero() || through.After(issue.From) || from.Equal(through) && through.Equal(issue.From)
}

func (issue UsageIssue) excludesCost() bool { return !issue.TokenOnly && issue.Kind.excludesCost() }

func (issue Issue) excludesCost() bool { return issue == IssueMissingPrice || issue.excludesTokens() }

func (issue Issue) excludesTokens() bool {
	switch issue {
	case IssueSyncGap, IssueScanFailed, IssueBucketBoundary, IssueUnassigned, IssueMissingUsage, IssueMultiStep, IssueReadingConflict:
		return true
	}
	return false
}

func addIssues(issues []Issue, extra ...Issue) []Issue {
	for _, issue := range extra {
		if !slices.Contains(issues, issue) {
			issues = append(issues, issue)
		}
	}
	slices.Sort(issues)
	return issues
}

func (sample *MeterSample) addIssue(issue Issue) {
	sample.Issues = addIssues(sample.Issues, issue)
	sample.CostExcluded = sample.CostExcluded || issue.excludesCost()
	sample.TokenExcluded = sample.TokenExcluded || issue.excludesTokens()
}

type usageIssueIndex struct {
	bounded, open []UsageIssue
	latestEnd     []time.Time
}

func indexUsageIssues(issues []UsageIssue) usageIssueIndex {
	var index usageIssueIndex
	for _, issue := range issues {
		if issue.From.IsZero() || issue.Through.IsZero() {
			index.open = append(index.open, issue)
		} else {
			index.bounded = append(index.bounded, issue)
		}
	}
	slices.SortFunc(index.bounded, func(a, b UsageIssue) int { return a.From.Compare(b.From) })
	var end time.Time
	for _, issue := range index.bounded {
		if issue.Through.After(end) {
			end = issue.Through
		}
		index.latestEnd = append(index.latestEnd, end)
	}
	return index
}

func (c quotaCycle) issuesFor(latest Reading, prior time.Time, devices map[string]bool, index usageIssueIndex) []UsageIssue {
	from := c.readings[0].At
	if !latest.ResetAt.IsZero() && latest.Duration > 0 {
		if start := latest.ResetAt.Add(-latest.Duration); start.Before(from) && !start.Before(prior) {
			from = start
		}
	}
	var out []UsageIssue
	add := func(issue UsageIssue) {
		if (issue.Device == "" || devices[issue.Device]) && (issue.Provider == "" || issue.Provider == latest.Provider) &&
			(issue.Hash == "" || issue.Hash == latest.AccountHash) && issue.overlaps(from, latest.At) &&
			(issue.Model == "" || ModelMatchesWindow(latest.Provider, latest.WindowID, issue.Model)) {
			out = append(out, issue)
		}
	}
	for _, issue := range index.open {
		add(issue)
	}
	start := sort.Search(len(index.latestEnd), func(i int) bool { return index.latestEnd[i].After(from) })
	for i := start; i < len(index.bounded) && !index.bounded[i].From.After(latest.At); i++ {
		add(index.bounded[i])
	}
	return out
}
