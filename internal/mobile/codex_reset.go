package mobile

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

func (s Sources) QueryCodexReset(ctx context.Context, key ed25519.PrivateKey, id string, body []byte, plan PathPlan) json.RawMessage {
	return s.codexRequest(ctx, key, id, body, plan, device.FetchCodexReset, 45*time.Second, false)
}

func (s Sources) SubmitCodexReset(ctx context.Context, key ed25519.PrivateKey, id string, body []byte, plan PathPlan) json.RawMessage {
	return s.codexRequest(ctx, key, id, body, plan, device.SubmitCodexReset, 75*time.Second, true)
}

func (s Sources) CodexAuto(ctx context.Context, key ed25519.PrivateKey, id string, body []byte, plan PathPlan) json.RawMessage {
	var request struct{ Action string }
	if len(body) > device.MaxResetRequest || json.Unmarshal(body, &request) != nil ||
		(request.Action != "read" && request.Action != "set" && request.Action != "status") {
		return json.RawMessage(`{"status":"unavailable"}`)
	}
	ctx, cancel := context.WithTimeout(ctx, device.CodexAutoTimeout)
	defer cancel()
	return s.codexRequest(ctx, key, id, body, plan, device.CodexAuto, device.CodexAutoTimeout, request.Action != "read")
}

// Only /v1/status probes may race. Once a path has been selected, never pass
// a reset request to readBatch's fallback loop.
func (s Sources) codexRequest(ctx context.Context, key ed25519.PrivateKey, id string, body []byte, plan PathPlan,
	post func(context.Context, *http.Client, device.Route, []byte) (json.RawMessage, error), timeout time.Duration, needsReceipt bool) json.RawMessage {
	unavailable := json.RawMessage(`{"status":"unavailable"}`)
	changed := json.RawMessage(`{"status":"sourceChanged"}`)
	offline := json.RawMessage(`{"status":"offline"}`)
	unknown := json.RawMessage(`{"status":"uncertain"}`)
	source, err := s.read(id)
	if err != nil {
		return changed
	}
	plan = source.paths(plan)
	if len(body) == 0 || len(body) > device.MaxResetRequest || validatePaths(plan.Paths) != nil {
		return unavailable
	}
	stillPaired := func() bool {
		current, err := s.read(id)
		return err == nil && current == source
	}
	ctx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	link, _, err := selectLink(ctx, key, source, plan, plan.Paths)
	if link.client == nil {
		if errors.Is(err, device.ErrUnexpectedPeer) {
			return codexFailure(err, changed)
		}
		return codexFailure(err, offline)
	}
	defer link.close()
	route, _, err := link.check.Path.route(source)
	if err != nil || !stillPaired() {
		return changed
	}
	if ctx.Err() != nil {
		return offline
	}
	link.client.Timeout = timeout
	result, err := post(ctx, link.client, route, body)
	if !stillPaired() {
		if needsReceipt {
			return unknown
		}
		return changed
	}
	if err == nil {
		return result
	}
	if needsReceipt {
		return codexFailure(err, unknown)
	}
	return codexFailure(err, unavailable)
}

func codexFailure(err error, fallback json.RawMessage) json.RawMessage {
	switch {
	case errors.Is(err, device.HTTPStatusError(http.StatusForbidden)):
		return json.RawMessage(`{"status":"unauthorized"}`)
	case errors.Is(err, device.HTTPStatusError(http.StatusNotFound)), errors.Is(err, device.HTTPStatusError(http.StatusMethodNotAllowed)):
		return json.RawMessage(`{"status":"unsupportedSource"}`)
	default:
		return fallback
	}
}
