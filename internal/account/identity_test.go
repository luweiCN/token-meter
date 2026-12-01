package account

import (
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestCodexLoginHashIsStableAndOmitsRawIdentity(t *testing.T) {
	home := t.TempDir()
	header := base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"none"}`))
	payload := base64.RawURLEncoding.EncodeToString([]byte(`{"sub":"subject-1","email":"person@example.com"}`))
	body, err := json.Marshal(map[string]any{"tokens": map[string]string{
		"account_id": "acct-1",
		"id_token":   header + "." + payload + ".sig",
	}})
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(home, ".codex", "auth.json")
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(path, body, 0600); err != nil {
		t.Fatal(err)
	}
	hash, email := CodexLogin(home)
	again, emailAgain := CodexLogin(home)
	want := accountHash([]byte("acct-1\x00subject-1"))
	if hash == "" || hash != want || hash != again || email != "person@example.com" || emailAgain != email {
		t.Fatalf("hash=%q email=%q again=%q %q", hash, email, again, emailAgain)
	}
	at := time.Unix(1_700_000_000, 0)
	if err = RememberIdentity(home, "codex", hash, email, at); err != nil {
		t.Fatal(err)
	}
	if err = RememberIdentity(home, "codex", hash, email, at.Add(time.Hour)); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(IdentityPath(home))
	if err != nil {
		t.Fatal(err)
	}
	text := string(raw)
	if !strings.Contains(text, "person@example.com") || strings.Contains(text, "acct-1") || strings.Contains(text, "subject-1") || strings.Count(text, `"hash"`) != 1 {
		t.Fatalf("identity file = %s", text)
	}
	info, err := os.Stat(IdentityPath(home))
	if err != nil || !info.Mode().IsRegular() {
		t.Fatalf("stat = %v %v", info, err)
	}
	if runtime.GOOS != "windows" && info.Mode().Perm() != 0o600 {
		t.Fatalf("mode = %v", info.Mode().Perm())
	}
}

func writeTestCodexAuth(t *testing.T, home, accountID string, claims map[string]any) {
	t.Helper()
	header := base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"none"}`))
	rawClaims, err := json.Marshal(claims)
	if err != nil {
		t.Fatal(err)
	}
	payload := base64.RawURLEncoding.EncodeToString(rawClaims)
	body, err := json.Marshal(map[string]any{"tokens": map[string]string{
		"account_id": accountID,
		"id_token":   header + "." + payload + ".sig",
	}})
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(home, ".codex", "auth.json")
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(path, body, 0600); err != nil {
		t.Fatal(err)
	}
}

func TestCodexLoginCanonicalizesAcrossAuthMethods(t *testing.T) {
	auth0Home := t.TempDir()
	writeTestCodexAuth(t, auth0Home, "acct-1", map[string]any{
		"sub":   "auth0|password-subject",
		"email": "person@example.com",
		"https://api.openai.com/auth": map[string]string{
			"chatgpt_account_id": "acct-1",
			"chatgpt_user_id":    "user-canonical-1",
		},
	})
	googleHome := t.TempDir()
	writeTestCodexAuth(t, googleHome, "acct-1", map[string]any{
		"sub":   "google-oauth2|google-subject",
		"email": "person@example.com",
		"https://api.openai.com/auth": map[string]string{
			"chatgpt_account_id": "acct-1",
			"chatgpt_user_id":    "user-canonical-1",
		},
	})
	userIDFallbackHome := t.TempDir()
	writeTestCodexAuth(t, userIDFallbackHome, "acct-1", map[string]any{
		"sub":   "apple|apple-subject",
		"email": "person@example.com",
		"https://api.openai.com/auth": map[string]string{
			"user_id": "user-canonical-1",
		},
	})
	otherWorkspaceHome := t.TempDir()
	writeTestCodexAuth(t, otherWorkspaceHome, "acct-2", map[string]any{
		"sub":   "auth0|password-subject",
		"email": "person@example.com",
		"https://api.openai.com/auth": map[string]string{
			"chatgpt_account_id": "acct-2",
			"chatgpt_user_id":    "user-canonical-1",
		},
	})

	h1, leg1, e1 := CodexIdentity(auth0Home)
	h2, leg2, e2 := CodexIdentity(googleHome)
	h3, _, e3 := CodexIdentity(userIDFallbackHome)
	hOther, _, _ := CodexIdentity(otherWorkspaceHome)

	want := accountHash([]byte("acct-1\x00user-canonical-1"))
	if h1 != want || h2 != want || h3 != want {
		t.Fatalf("canonical mismatch: h1=%q h2=%q h3=%q want=%q", h1, h2, h3, want)
	}
	if leg1 != accountHash([]byte("acct-1\x00auth0|password-subject")) || leg2 != accountHash([]byte("acct-1\x00google-oauth2|google-subject")) || leg1 == leg2 {
		t.Fatalf("unexpected legacy hashes: leg1=%q leg2=%q", leg1, leg2)
	}
	if e1 != "person@example.com" || e2 != e1 || e3 != e1 {
		t.Fatalf("emails = %q %q %q", e1, e2, e3)
	}
	if hOther == want || hOther != accountHash([]byte("acct-2\x00user-canonical-1")) {
		t.Fatalf("different workspace must keep distinct hash: got %q", hOther)
	}
}

func TestMigrateIdentityHashRewritesAndCompactsTimeline(t *testing.T) {
	home := t.TempDir()
	t0 := time.Unix(1_700_000_000, 0).UTC()
	t1 := t0.Add(time.Hour)
	t2 := t1.Add(time.Hour)
	if err := RememberIdentity(home, "codex", "other-hash", "other@example.com", t0); err != nil {
		t.Fatal(err)
	}
	if err := RememberIdentity(home, "codex", "legacy-hash", "person@example.com", t1); err != nil {
		t.Fatal(err)
	}
	if err := RememberIdentity(home, "codex", "canonical-hash", "person@example.com", t2); err != nil {
		t.Fatal(err)
	}
	changed, err := MigrateIdentityHash(home, "codex", "legacy-hash", "canonical-hash")
	if err != nil || !changed {
		t.Fatalf("MigrateIdentityHash = (%v, %v), want (true, nil)", changed, err)
	}
	changedAgain, err := MigrateIdentityHash(home, "codex", "legacy-hash", "canonical-hash")
	if err != nil || changedAgain {
		t.Fatalf("second MigrateIdentityHash = (%v, %v), want (false, nil)", changedAgain, err)
	}
	var doc identityFile
	if err = readIdentity(IdentityPath(home), &doc); err != nil {
		t.Fatal(err)
	}
	got := doc.Providers["codex"]
	if len(got) != 2 {
		t.Fatalf("timeline len = %d (%+v), want 2", len(got), got)
	}
	if got[0].Hash != "other-hash" || !got[0].At.Equal(t0) {
		t.Fatalf("first entry = %+v", got[0])
	}
	if got[1].Hash != "canonical-hash" || got[1].Email != "person@example.com" || !got[1].At.Equal(t1) {
		t.Fatalf("migrated entry = %+v, want canonical-hash at %v", got[1], t1)
	}
}

func TestAntigravityCaptureKeepsEmailOutOfQuotaCache(t *testing.T) {
	home := t.TempDir()
	cache := filepath.Join(home, ".token-meter", "cache")
	if err := os.MkdirAll(cache, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(agyConnectionPath(home), []byte(`{}`), 0600); err != nil {
		t.Fatal(err)
	}
	payload := `{"email":"agy@example.com","account_id":"raw-agy-id","quota":{"gemini-5h":{"remaining_fraction":0.5}}}`
	if err := AntigravityCapture(home, []string{agyHookMarker}, strings.NewReader(payload), io.Discard); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(IdentityPath(home))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(raw), "agy@example.com") || strings.Contains(string(raw), "raw-agy-id") {
		t.Fatalf("identity = %s", raw)
	}
	cached, err := os.ReadFile(agyReadingPath(home))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(cached), "@") || strings.Contains(string(cached), "raw-agy-id") {
		t.Fatalf("quota cache = %s", cached)
	}
	observed := t.TempDir()
	if err := AntigravityCapture(observed, []string{"--observe"}, strings.NewReader(payload), io.Discard); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(IdentityPath(observed)); !os.IsNotExist(err) {
		t.Fatalf("observe wrote an identity: %v", err)
	}
}

func TestClaudeProfileRemembersOrgHashNotRawUUID(t *testing.T) {
	org := "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/oauth/profile":
			_, _ = w.Write([]byte(`{"email":"claude@example.com","organization":{"uuid":"` + strings.ToUpper(org) + `"}}`))
		case "/api/oauth/organizations/" + org + "/prepaid/credits":
			_, _ = w.Write([]byte(`{"amount":1,"currency":"usd"}`))
		default:
			w.WriteHeader(404)
		}
	}))
	defer srv.Close()
	home := t.TempDir()
	api := claudeAPI{srv.Client(), srv.URL + "/api/oauth/", "9.9.9", home}
	if api.prepaid(t.Context(), "token") == nil {
		t.Fatal("expected a prepaid balance")
	}
	raw, err := os.ReadFile(IdentityPath(home))
	if err != nil {
		t.Fatal(err)
	}
	text := string(raw)
	want := accountHash([]byte("claude\x00" + org))
	if !strings.Contains(text, "claude@example.com") || !strings.Contains(text, want) || strings.Contains(text, org) {
		t.Fatalf("identity = %s", text)
	}
}
