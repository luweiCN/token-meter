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
