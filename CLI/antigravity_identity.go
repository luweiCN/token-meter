package main

import (
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/luweiCN/token-meter/internal/account"
)

type antigravityFineProjection struct {
	store    *Store
	epoch    int64
	hashes   map[string]bool
	sessions map[string]account.AntigravitySession
	times    map[string]map[string]time.Time
	orcaRule antigravityOrcaRule
	orca     *orcaSessionMatcher
}

func newAntigravityFineProjection(store *Store, epoch int64, identities []identityPoint, orcaRule antigravityOrcaRule) *antigravityFineProjection {
	result := &antigravityFineProjection{
		store: store, epoch: epoch, hashes: map[string]bool{}, sessions: map[string]account.AntigravitySession{},
		times: map[string]map[string]time.Time{}, orcaRule: orcaRule,
	}
	if orcaRule.hash != "" {
		result.orca = newOrcaSessionMatcher(store.home)
	}
	for _, point := range identities {
		if point.hash != "" {
			result.hashes[point.hash] = true
		}
	}
	return result
}

func (p *antigravityFineProjection) session(id string) account.AntigravitySession {
	if _, found := p.sessions[id]; !found {
		p.sessions[id] = account.ReadAntigravitySession(p.store.home, id)
	}
	return p.sessions[id]
}

func (p *antigravityFineProjection) isOrcaFile(file string) bool {
	if p.orcaRule.hash == "" || file == "" {
		return false
	}
	_, ok := p.orca.instanceDir(file)
	return ok
}

func (p *antigravityFineProjection) desktopHash(sessionID, file string, millis int64) string {
	if sessionID != "" && millis > 0 {
		if hash := p.eventHash(p.session(sessionID), time.UnixMilli(millis).UTC()); hash != "" {
			return hash
		}
	}
	if millis <= 0 || !p.isOrcaFile(file) {
		return ""
	}
	at := time.UnixMilli(millis).UTC()
	convID := sessionID
	if convID == "" {
		convID = strings.TrimSuffix(filepath.Base(file), ".db")
	}
	session := p.session(convID)
	if sessionID == "" {
		// Undated desktop generation fell back to session_started_at: refuse
		// attribution if the device or session has any conflict/stop boundary.
		if !p.orcaRule.stopAt.IsZero() || session.InvalidFor(p.orcaRule.hash, time.Time{}) {
			return ""
		}
		return p.orcaRule.hash
	}
	if !p.orcaRule.stopAt.IsZero() && !at.Before(p.orcaRule.stopAt) {
		return ""
	}
	if session.InvalidFor(p.orcaRule.hash, at) {
		return ""
	}
	return p.orcaRule.hash
}

func (p *antigravityFineProjection) eventHash(session account.AntigravitySession, at time.Time) string {
	if at.Unix() < p.epoch {
		return ""
	}
	// The desktop ledger stores milliseconds, so the full millisecond must be covered.
	at = at.Truncate(time.Millisecond)
	hash := session.Hash(at, at.Add(time.Millisecond))
	if p.hashes[hash] {
		return hash
	}
	return ""
}

func (p *antigravityFineProjection) cliHash(file, id, revision string, bucket int64) string {
	start := time.Unix(bucket, 0).UTC()
	end := start.Add(5 * time.Minute)
	session := p.session(strings.TrimSuffix(filepath.Base(file), ".db"))
	var exactAt time.Time
	exactLoaded := false
	loadExact := func() time.Time {
		if !exactLoaded {
			exactLoaded = true
			if revision != "" {
				if _, checked := p.times[file]; !checked {
					p.times[file] = p.store.antigravityTimes.load(file, revision)
				}
				exactAt = p.times[file][id]
			}
		}
		return exactAt
	}
	if revision != "" && session.Overlaps(start, end) {
		if at := loadExact(); !at.IsZero() && at.Unix()/300*300 == bucket {
			if hash := p.eventHash(session, at); hash != "" {
				return hash
			}
		}
	}
	if bucket <= 0 || !p.isOrcaFile(file) {
		return ""
	}
	if !p.orcaRule.stopAt.IsZero() {
		if !start.Before(p.orcaRule.stopAt) {
			return ""
		}
		if end.After(p.orcaRule.stopAt) {
			at := loadExact()
			if at.IsZero() || at.Unix()/300*300 != bucket || !at.Before(p.orcaRule.stopAt) {
				return ""
			}
		}
	}
	if session.InvalidFor(p.orcaRule.hash, end.Add(-time.Nanosecond)) {
		if session.InvalidFor(p.orcaRule.hash, start) {
			return ""
		}
		at := loadExact()
		if at.IsZero() || at.Unix()/300*300 != bucket || session.InvalidFor(p.orcaRule.hash, at) {
			return ""
		}
	}
	return p.orcaRule.hash
}

type antigravityIndexedTimes struct {
	revision string
	events   map[string]time.Time
}

type antigravityTimeCache struct {
	mu    sync.Mutex
	files map[string]antigravityIndexedTimes
}

func (c *antigravityTimeCache) remember(file, revision string, events map[string]time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.files == nil {
		c.files = make(map[string]antigravityIndexedTimes)
	}
	c.files[file] = antigravityIndexedTimes{revision: revision, events: events}
}

func (c *antigravityTimeCache) forget(file string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.files, file)
}

func (c *antigravityTimeCache) load(file, revision string) map[string]time.Time {
	c.mu.Lock()
	current := c.files[file]
	c.mu.Unlock()
	if current.revision == revision {
		return current.events
	}
	// A restarted collector needs exact times only for sources with a
	// witnessed conversation. Reuse the scanner's DB and WAL revision.
	stamp, err := fingerprint(file, "")
	if err != nil || !strings.HasSuffix(revision, stamp) {
		return nil
	}
	times := map[string]time.Time{}
	if err := (catalog{}).antigravityFile(file, func(row sample) error {
		if row.agyExactTime {
			times[row.id] = row.at
		}
		return nil
	}); err != nil {
		return nil
	}
	if current, err := fingerprint(file, ""); err != nil || current != stamp {
		return nil
	}
	c.remember(file, revision, times)
	return times
}
