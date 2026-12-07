package account

import (
	"encoding/base64"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestHermesCodexUsageKeepsNativeWindowIDs(t *testing.T) {
	const weekly = `{"label":"Weekly","used_percent":30,"resets_at":"2026-12-10T07:27:10+00:00"}`
	const session = `{"label":"Session","used_percent":0,"resets_at":null}`
	for _, tc := range []struct {
		name    string
		windows string
		items   int
		weekID  string
	}{
		{"weekly only", weekly, 1, "codex-primary"},
		{"session and weekly", weekly + "," + session, 2, "codex-secondary"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			raw := `{"provider":"openai-codex","source":"usage_api","fetched_at":"2026-12-05T01:14:12.207602+00:00","windows":[` + tc.windows + `]}`
			snapshot, _, err := parseHermesCodexUsage([]byte(raw), Provider{ID: "codex", DisplayName: "Codex"})
			if err != nil || snapshot.FetchedAt != "2026-12-05T01:14:12Z" || len(snapshot.Groups) != 1 {
				t.Fatalf("snapshot=%+v, error=%v", snapshot, err)
			}
			group := snapshot.Groups[0]
			if group.ID != "codex" || len(group.Items) != tc.items {
				t.Fatalf("group=%+v", group)
			}
			week := group.Items[tc.items-1]
			if week.ID != tc.weekID || week.Label != "7d" || week.ResetAt != "2026-12-10T07:27:10Z" ||
				week.RemainingPercent == nil || *week.RemainingPercent != 70 || len(snapshot.AccountCredits) != 0 {
				t.Fatalf("weekly window=%+v", week)
			}
			if tc.items == 2 {
				short := group.Items[0]
				if short.ID != "codex-primary" || short.Label != "5h" || short.ResetAt != "" ||
					short.RemainingPercent == nil || *short.RemainingPercent != 100 {
					t.Fatalf("session window=%+v", short)
				}
			}
		})
	}
}

func TestHermesCodexIdentityMatchesNativeAndRejectsMixedAccounts(t *testing.T) {
	// Login methods can put different values in sub for the same ChatGPT user.
	const claims = `"https://api.openai.com/auth":{"chatgpt_account_id":"acct-test","chatgpt_user_id":"shared-user"}`
	token := func(claims string) string {
		return "header." + base64.RawURLEncoding.EncodeToString([]byte(claims)) + ".signature"
	}
	native := loginInfoFromToken("acct-test", token(`{"sub":"native-user",`+claims+`}`)).hash
	hermes := token(`{"sub":"hermes-user",` + claims + `}`)
	other := token(`{"sub":"another-user","https://api.openai.com/auth":{"chatgpt_account_id":"acct-test"}}`)
	home := t.TempDir()
	writeAuth := func(pooled string) {
		t.Helper()
		const template = `{"providers":{"openai-codex":{"tokens":{"access_token":%q}}},"credential_pool":{"openai-codex":[{"access_token":%q}]}}`
		if err := os.WriteFile(filepath.Join(home, "auth.json"), []byte(fmt.Sprintf(template, hermes, pooled)), 0600); err != nil {
			t.Fatal(err)
		}
	}
	writeAuth(hermes)
	if hash, err := hermesCodexIdentity(home); err != nil || hash == "" || hash != native {
		t.Fatalf("Hermes and native identities should match, error=%v", err)
	}
	writeAuth(other)
	if hash, err := hermesCodexIdentity(home); !errors.Is(err, errHermesCodexIdentity) || hash != "" {
		t.Fatalf("mixed pool should have no verified identity, error=%v", err)
	}
}
