package device

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"time"
)

const (
	CodexResetQueryPath  = "/v1/codex-reset/query"
	CodexResetSubmitPath = "/v1/codex-reset/submit"
	CodexAutoPath        = "/v1/codex-auto"
	CodexAutoSyncPath    = CodexAutoPath + "/sync"
	CodexAutoProofHeader = "X-TokenMeter-Auto-Proof"
	MaxCodexAutoProof    = 2 << 10
	CodexAutoTimeout     = 15 * time.Second
	MaxResetRequest      = 4 << 10
	MaxResetResponse     = 1 << 20
)

func FetchCodexReset(ctx context.Context, client *http.Client, route Route, body []byte) (json.RawMessage, error) {
	return codexPost(ctx, client, route, CodexResetQueryPath, body)
}

func SubmitCodexReset(ctx context.Context, client *http.Client, route Route, body []byte) (json.RawMessage, error) {
	return codexPost(ctx, client, route, CodexResetSubmitPath, body)
}

func CodexAuto(ctx context.Context, client *http.Client, route Route, body []byte) (json.RawMessage, error) {
	result, err := codexPost(ctx, client, route, CodexAutoPath, body)
	if err != nil {
		return nil, err
	}
	var reply struct{ Status, Source string }
	if json.Unmarshal(result, &reply) != nil || reply.Status == "" {
		return nil, errors.New("invalid settings response")
	}
	if reply.Source != "" && reply.Source != route.ID {
		return nil, ErrUnexpectedPeer
	}
	return result, nil
}

func ExchangeCodexAuto(ctx context.Context, client *http.Client, route Route, proof []byte, offer io.Reader) ([]byte, error) {
	if len(proof) == 0 || len(proof) > MaxCodexAutoProof {
		return nil, errors.New("invalid settings authorization header")
	}
	req, err := newCodexPost(ctx, route, CodexAutoSyncPath, offer)
	if err != nil {
		return nil, err
	}
	req.Header.Set(CodexAutoProofHeader, base64.RawURLEncoding.EncodeToString(proof))
	// Preserve the exact signed bytes, including an empty response.
	return fetchBody(client, req, MaxResetResponse)
}

func codexPost(ctx context.Context, client *http.Client, route Route, path string, body []byte) (json.RawMessage, error) {
	req, err := newCodexPost(ctx, route, path, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	var result json.RawMessage
	err = fetchJSON(client, req, MaxResetResponse, &result)
	return result, err
}

func newCodexPost(ctx context.Context, route Route, path string, body io.Reader) (*http.Request, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, route.BaseURL()+path, body)
	if err != nil {
		return nil, err
	}
	// PeerClient rejects redirects. Do not let Transport reconstruct a POST
	// after a stale keep-alive connection or an interrupted write.
	req.GetBody = nil
	if path == CodexAutoPath || path == CodexAutoSyncPath {
		// On a final rejection (including an older node's 405), do not
		// send the body just to keep this connection reusable.
		req.Close = true
		req.Header.Set("Expect", "100-continue")
	}
	req.Header.Set("Content-Type", "application/json")
	return req, nil
}
