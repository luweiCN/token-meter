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
}

func newAntigravityFineProjection(store *Store, epoch int64, identities []identityPoint) *antigravityFineProjection {
	result := &antigravityFineProjection{
		store: store, epoch: epoch, hashes: map[string]bool{}, sessions: map[string]account.AntigravitySession{},
		times: map[string]map[string]time.Time{},
	}
	for _, point := range identities {
		result.hashes[point.hash] = true
	}
	return result
}

func (p *antigravityFineProjection) session(id string) account.AntigravitySession {
	if _, found := p.sessions[id]; !found {
		p.sessions[id] = account.ReadAntigravitySession(p.store.home, id)
	}
	return p.sessions[id]
}

func (p *antigravityFineProjection) desktopHash(session string, millis int64) string {
	return p.eventHash(p.session(session), time.UnixMilli(millis).UTC())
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
	session := p.session(strings.TrimSuffix(filepath.Base(file), ".db"))
	if revision == "" || !session.Overlaps(start, start.Add(5*time.Minute)) {
		return ""
	}
	if _, checked := p.times[file]; !checked {
		p.times[file] = p.store.antigravityTimes.load(file, revision)
	}
	at := p.times[file][id]
	if at.IsZero() || at.Unix()/300*300 != bucket {
		return ""
	}
	return p.eventHash(session, at)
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
