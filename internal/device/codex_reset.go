package device

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
)

const (
	CodexResetQueryPath  = "/v1/codex-reset/query"
	CodexResetSubmitPath = "/v1/codex-reset/submit"
	MaxResetRequest      = 4 << 10
)

func FetchCodexReset(ctx context.Context, client *http.Client, route Route, body []byte) (json.RawMessage, error) {
	return resetPost(ctx, client, route, CodexResetQueryPath, body)
}

func SubmitCodexReset(ctx context.Context, client *http.Client, route Route, body []byte) (json.RawMessage, error) {
	return resetPost(ctx, client, route, CodexResetSubmitPath, body)
}

func resetPost(ctx context.Context, client *http.Client, route Route, path string, body []byte) (json.RawMessage, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, route.BaseURL()+path, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	// PeerClient rejects redirects. Do not let Transport reconstruct a POST
	// after a stale keep-alive connection or an interrupted write.
	req.GetBody = nil
	req.Header.Set("Content-Type", "application/json")
	var result json.RawMessage
	err = fetchJSON(client, req, 1<<20, &result)
	return result, err
}
