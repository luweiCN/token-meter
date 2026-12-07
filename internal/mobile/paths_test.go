package mobile

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/luweiCN/token-meter/internal/device"
)

func newTestKey(t *testing.T) ed25519.PrivateKey {
	t.Helper()
	_, key, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	return key
}

func pathEndpoint(t *testing.T, key, viewer ed25519.PrivateKey, handleUsage http.HandlerFunc) string {
	t.Helper()
	id := device.ID(key)
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/status":
			err := json.NewEncoder(w).Encode(map[string]string{"id": id})
			if err != nil {
				t.Error(err)
			}
		case "/v1/usage":
			handleUsage(w, r)
		default:
			http.NotFound(w, r)
		}
	}))
	config, err := device.TLSConfig(key, "", func(id string) error {
		if id == device.ID(viewer) {
			return nil
		}
		return errors.New("viewer not authorized")
	})
	if err != nil {
		t.Fatal(err)
	}
	server.TLS = config
	server.StartTLS()
	t.Cleanup(server.Close)
	return server.Listener.Addr().String()
}

func TestPathVerificationAndUsageFailover(t *testing.T) {
	ctx := context.Background()
	sourceKey, viewer := newTestKey(t), newTestKey(t)
	first := pathEndpoint(t, sourceKey, viewer, func(w http.ResponseWriter, _ *http.Request) {
		connection, _, err := w.(http.Hijacker).Hijack()
		if err == nil {
			connection.Close()
		}
	})
	second := pathEndpoint(t, sourceKey, viewer, func(w http.ResponseWriter, _ *http.Request) {
		w.Write([]byte(`{"tokens":28540000}`))
	})
	different := pathEndpoint(t, newTestKey(t), viewer, http.NotFound)
	id := device.ID(sourceKey)
	sources := Sources(t.TempDir())
	body, err := json.Marshal(Source{PairIdentity: device.PairIdentity{ID: id, Name: "Studio", Address: first}})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(string(sources), id+".json"), body, 0600); err != nil {
		t.Fatal(err)
	}
	paths := []Path{
		{ID: "first", Kind: "lan", Address: first},
		{ID: "different", Kind: "lan", Address: different},
		{ID: "second", Kind: "direct", Address: second, Name: "书房"},
	}
	checks, err := sources.CheckPaths(ctx, viewer, id, paths)
	if err != nil {
		t.Fatal(err)
	}
	result := map[string]string{}
	for _, check := range checks {
		result[check.ID] = check.Status
		if check.ID == "second" && check.Name != "书房" {
			t.Fatalf("path name was lost: %+v", check)
		}
	}
	if result["first"] != "available" || result["different"] != "mismatch" || result["second"] != "available" {
		t.Fatalf("path checks: %+v", checks)
	}
	ranges := []UsageRange{{From: "2026-12-02", To: "2026-12-02"}}
	batch, err := sources.Reports(ctx, viewer, id, "", ranges, false, PathPlan{Mode: "ordered", Paths: paths})
	if err != nil || batch.Error != "" || batch.Active != "second" || len(batch.Reports) != 1 ||
		string(batch.Reports[0]) != `{"tokens":28540000}` {
		t.Fatalf("usage did not survive the first path failing: %+v, %v", batch, err)
	}
	batch, err = sources.Reports(ctx, viewer, id, "", ranges, false, PathPlan{Mode: "auto", Paths: paths, Preferred: "first"})
	if err != nil || batch.Error != "" || batch.Active != "second" {
		t.Fatalf("automatic fallback failed: %+v, %v", batch, err)
	}
	if err := sources.Remove(id); err != nil {
		t.Fatal(err)
	}
	if _, err := sources.CheckPaths(ctx, viewer, id, paths[:1]); err == nil {
		t.Fatal("path probe bypassed the local authorization")
	}
}

func TestPathAddressValidation(t *testing.T) {
	for _, item := range []struct{ kind, address, want string }{
		{"ddns", " MAC.Example.NET.:00443 ", "mac.example.net:443"},
		{"direct", " Mac-Studio:00443 ", "mac-studio:443"},
		{"direct", "[2001:db8::1]:47732", "[2001:db8::1]:47732"},
		{"lan", "[2001:db8:0:1:0:0:0:1]:47732", "[2001:db8:0:1::1]:47732"},
		{"ddns", "https://mac.example.net:443", ""},
		{"lan", "mac.example.net:443", ""},
		{"tailip", "100.101.24.8:65536", ""},
		{"relay", "https://elsewhere.example.com", "https://paired.example.com"},
	} {
		_, normalized, err := (Path{Kind: item.kind, Address: item.address}).route(Source{Relay: "https://paired.example.com"})
		if normalized != item.want || (err != nil) != (item.want == "") {
			t.Errorf("%q (%s) normalized as %q with %v", item.address, item.kind, normalized, err)
		}
	}
}
