package account

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAntigravitySessionEvidenceKeepsConcurrentAndSwitchedAccountsApart(t *testing.T) {
	home := t.TempDir()
	if err := AntigravityHook(home, filepath.Join(home, "token-meter"), true); err != nil {
		t.Fatal(err)
	}
	const conversation = "12345678-abcd-ef01-2345-6789abcdef01"
	const parallel = "12345678-abcd-ef01-2345-6789abcdef02"
	const late = "12345678-abcd-ef01-2345-6789abcdef03"
	start := time.Now().UTC().Truncate(time.Second)
	observation := func(after time.Duration, fields string) string {
		t.Helper()
		at := start.Add(after)
		obs, err := agyParse([]byte("{"+fields+"}"), at)
		if err != nil || obs == nil {
			t.Fatalf("parse status: %v, %v", obs, err)
		}
		if err = recordAGYAccount(home, obs, time.Time{}); err != nil {
			t.Fatal(err)
		}
		return obs.LoginHash
	}
	first := `"conversation_id":"` + conversation + `","email":"first@example.invalid"`
	second := `"conversation_id":"` + conversation + `","email":"second@example.invalid"`
	parallelPayload := `"session_id":"` + parallel + `","email":"first@example.invalid"`
	firstHash := observation(time.Second, first)
	observation(2*time.Second, parallelPayload)
	observation(5*time.Second, first)
	observation(6*time.Second, `"conversation_id":"`+conversation+`","agent_state":"authenticating","email":"first@example.invalid"`)
	secondHash := observation(7*time.Second, second)
	observation(10*time.Second, second)
	observation(11*time.Second, parallelPayload)
	observation(7*time.Minute, second)
	observation(7*time.Minute+time.Second, second)
	latePayload := `"conversation_id":"` + late + `","email":"late@example.invalid"`
	lateHash := observation(4*time.Second, latePayload)
	observation(6*time.Second, latePayload)
	if agyLogin(home) != lateHash || readAGYAccount(home).LoginHash != secondHash {
		t.Fatal("delayed identity was lost or replaced the last confirmed active account")
	}
	for _, test := range []struct {
		id   string
		at   time.Duration
		want string
	}{
		{conversation, 0, ""},
		{conversation, 3 * time.Second, firstHash},
		{conversation, 6 * time.Second, ""},
		{conversation, 8 * time.Second, secondHash},
		{conversation, 4 * time.Minute, ""},
		{conversation, 7*time.Minute + 500*time.Millisecond, secondHash},
		{parallel, 8 * time.Second, firstHash},
		{late, 5 * time.Second, lateHash},
		{"", 8 * time.Second, ""},
	} {
		at := start.Add(test.at)
		if got := ReadAntigravitySession(home, test.id).Hash(at, at.Add(time.Millisecond)); got != test.want {
			t.Errorf("session %s at %s: hash %q, want %q", test.id, test.at, got, test.want)
		}
	}
	file := agySessionPath(home, conversation)
	evidence, err := os.ReadFile(file)
	if err != nil || strings.Contains(string(evidence), "@") || strings.Contains(string(evidence), conversation) {
		t.Fatalf("session proof contains private provider identifiers: %s (%v)", evidence, err)
	}
}

func TestAntigravityQuotaHashRequiresSameObservationAndValues(t *testing.T) {
	start := time.Now().UTC().Truncate(time.Second).Add(125 * time.Millisecond)
	p := Provider{ID: "antigravity", Type: "antigravity"}
	makeSnapshot := func(obs *agyObservation) Snapshot {
		return collectAccount(t.Context(), Environment{}, p, Snapshot{}, func(context.Context, Environment, Provider) (Snapshot, error) {
			return agySnapshot(p, obs, start, nil), nil
		})
	}
	old, err := agyParse([]byte(`{"email":"first@example.invalid","quota":{"gemini-5h":{"remaining_fraction":0.8}}}`), start)
	if err != nil {
		t.Fatal(err)
	}
	snapshot := makeSnapshot(old)
	if got := AntigravityQuotaHash(snapshot); got != old.LoginHash {
		t.Fatalf("status-line quota hash = %q", got)
	}
	altered := makeSnapshot(old)
	altered.Groups[0].Items[0].RemainingPercent = new(float64(70))
	if got := AntigravityQuotaHash(altered); got != "" {
		t.Fatalf("different values obtained the cache's identity: %q", got)
	}
	next, err := agyParse([]byte(`{"email":"second@example.invalid","quota":{"gemini-5h":{"remaining_fraction":0.8}}}`), start.Add(time.Millisecond))
	if err != nil {
		t.Fatal(err)
	}
	altered = makeSnapshot(old)
	altered.agyQuota.LoginHash = next.LoginHash
	if got := AntigravityQuotaHash(altered); got != "" {
		t.Fatalf("altered proof reattached the reading to %q", got)
	}
	next.IdentityObserved = false
	if got := AntigravityQuotaHash(makeSnapshot(next)); got != "" {
		t.Fatalf("legacy cache treated its inherited login as proof: %q", got)
	}
}
