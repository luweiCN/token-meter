package account

import (
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

var agySessionID = regexp.MustCompile(`(?i)^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)

func agyConversationID(conversation, session string) string {
	if conversation == "" {
		conversation = session
	}
	if !agySessionID.MatchString(conversation) || (session != "" && !strings.EqualFold(session, conversation)) {
		return ""
	}
	return strings.ToLower(conversation)
}

type agySessionSpan struct {
	First time.Time `json:"first"`
	Last  time.Time `json:"last"`
	Hash  string    `json:"hash,omitempty"`
}

// AntigravitySession is local status-line evidence for one conversation.
type AntigravitySession struct{ spans []agySessionSpan }

func agySessionPath(home, conversation string) string {
	return filepath.Join(home, ".token-meter", "antigravity-sessions", accountHash([]byte(conversation))+".json")
}

func ReadAntigravitySession(home, conversation string) AntigravitySession {
	var result AntigravitySession
	if conversation := agyConversationID(conversation, ""); conversation != "" {
		if err := agyReadJSON(agySessionPath(home, conversation), &result.spans, agyStoredLimit); err != nil {
			return AntigravitySession{}
		}
	}
	return result
}

// Overlaps reports whether the period could contain an attributed event.
func (s AntigravitySession) Overlaps(first, last time.Time) bool {
	for _, span := range s.spans[s.index(first):] {
		if !span.First.Before(last) {
			break
		}
		if span.Hash != "" && span.First.Before(span.Last) {
			return true
		}
	}
	return false
}

// Hash returns identity only when one uninterrupted, observed login covers
// the whole event interval. An isolated callback cannot label earlier use.
func (s AntigravitySession) Hash(first, last time.Time) string {
	i := s.index(first)
	if i < len(s.spans) && !first.Before(s.spans[i].First) && !last.After(s.spans[i].Last) {
		return s.spans[i].Hash
	}
	return ""
}

// InvalidFor reports whether recorded session evidence shows another login,
// an authentication interruption, or a conflict at or before at (or anywhere in
// the session when at is zero).
func (s AntigravitySession) InvalidFor(targetHash string, at time.Time) bool {
	for _, span := range s.spans {
		if !at.IsZero() && span.First.After(at) {
			continue
		}
		if span.Hash == "" || span.Hash != targetHash {
			return true
		}
	}
	return false
}

func (s AntigravitySession) index(at time.Time) int {
	return sort.Search(len(s.spans), func(i int) bool { return !s.spans[i].Last.Before(at) })
}

// Called under the AGY capture lock. Keep gaps and unknown authentication as
// boundaries so a resumed conversation cannot inherit its previous login.
func rememberAGYSession(home string, obs *agyObservation, interrupted time.Time) error {
	if obs.conversation == "" {
		return nil
	}
	path := agySessionPath(home, obs.conversation)
	session := ReadAntigravitySession(home, obs.conversation)
	at, hash := obs.ObservedAt, obs.LoginHash
	if i := session.index(at); i < len(session.spans) {
		span := &session.spans[i]
		if span.Hash == "" || span.Hash == hash || at.Before(span.First) {
			return nil
		}
		// A conflicting callback in a proven span can arrive out of order.
		span.Hash = ""
	} else if n := len(session.spans); n > 0 && session.spans[n-1].Hash == hash &&
		!interrupted.After(session.spans[n-1].Last) && at.Sub(session.spans[n-1].Last) <= agyAccountRetry {
		session.spans[n-1].Last = at
	} else {
		session.spans = append(session.spans, agySessionSpan{First: at, Last: at, Hash: hash})
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	return agyWritePrivate(path, session.spans)
}
