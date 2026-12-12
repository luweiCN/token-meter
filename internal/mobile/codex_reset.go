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
	return s.resetRequest(ctx, key, id, body, plan, false)
}

func (s Sources) SubmitCodexReset(ctx context.Context, key ed25519.PrivateKey, id string, body []byte, plan PathPlan) json.RawMessage {
	return s.resetRequest(ctx, key, id, body, plan, true)
}

// Only /v1/status probes may race. Once a path has been selected, never pass
// a reset request to readBatch's fallback loop.
func (s Sources) resetRequest(ctx context.Context, key ed25519.PrivateKey, id string, body []byte, plan PathPlan, submit bool) json.RawMessage {
	unavailable := json.RawMessage(`{"status":"unavailable"}`)
	changed := json.RawMessage(`{"status":"sourceChanged"}`)
	denied := json.RawMessage(`{"status":"unauthorized"}`)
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
		switch {
		case errors.Is(err, device.HTTPStatusError(http.StatusForbidden)):
			return denied
		case errors.Is(err, device.ErrUnexpectedPeer):
			return changed
		default:
			return json.RawMessage(`{"status":"offline"}`)
		}
	}
	defer link.close()
	route, _, err := link.check.Path.route(source)
	if err != nil || !stillPaired() || ctx.Err() != nil {
		return changed
	}
	var result json.RawMessage
	if submit {
		link.client.Timeout = 75 * time.Second
		result, err = device.SubmitCodexReset(ctx, link.client, route, body)
	} else {
		link.client.Timeout = 45 * time.Second
		result, err = device.FetchCodexReset(ctx, link.client, route, body)
	}
	if !stillPaired() {
		if submit {
			return unknown
		}
		return changed
	}
	switch {
	case err == nil:
		return result
	case errors.Is(err, device.HTTPStatusError(http.StatusForbidden)):
		return denied
	case errors.Is(err, device.HTTPStatusError(http.StatusNotFound)), errors.Is(err, device.HTTPStatusError(http.StatusMethodNotAllowed)):
		return json.RawMessage(`{"status":"unsupportedSource"}`)
	case submit:
		return unknown
	default:
		return unavailable
	}
}
