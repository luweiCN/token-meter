//go:build ios

package main

// #include <stdint.h>
import "C"

import (
	"context"
	"crypto/ed25519"
	"encoding/hex"
	"encoding/json"
	"errors"
	"sync"
	"sync/atomic"

	"github.com/luweiCN/token-meter/internal/device"
	"github.com/luweiCN/token-meter/internal/mobile"
)

type reply struct {
	Event   *device.PairEvent `json:"event,omitempty"`
	Payload json.RawMessage   `json:"payload,omitempty"`
	Error   string            `json:"error,omitempty"`
}

type operation struct {
	cancel context.CancelFunc
	events chan reply
}

var operations sync.Map
var nextID atomic.Uint64

func start(run func(context.Context, func(reply) error) reply) C.uint64_t {
	ctx, cancel := context.WithCancel(context.Background())
	op := &operation{cancel: cancel, events: make(chan reply, 4)}
	id := nextID.Add(1)
	operations.Store(id, op)
	go func() {
		defer close(op.events)
		defer cancel()
		send := func(value reply) error {
			select {
			case op.events <- value:
				return nil
			case <-ctx.Done():
				return ctx.Err()
			}
		}
		result := run(ctx, send)
		if result.Event != nil || len(result.Payload) > 0 || result.Error != "" {
			_ = send(result)
		}
	}()
	return C.uint64_t(id)
}

func keyFromSeed(value *C.char) (ed25519.PrivateKey, error) {
	seed, err := hex.DecodeString(C.GoString(value))
	defer clear(seed)
	if err != nil || len(seed) != ed25519.SeedSize {
		return nil, errors.New("invalid device seed")
	}
	return ed25519.NewKeyFromSeed(seed), nil
}

//export TMStartPair
func TMStartPair(directory, key, name, base, invitation *C.char) C.uint64_t {
	sources := mobile.Sources(C.GoString(directory))
	privateKey, keyErr := keyFromSeed(key)
	deviceName, relayURL, code := C.GoString(name), C.GoString(base), C.GoString(invitation)
	return start(func(ctx context.Context, send func(reply) error) reply {
		defer clear(privateKey)
		if keyErr != nil {
			return reply{Error: keyErr.Error()}
		}
		if relayURL == "" {
			relayURL = device.DefaultRelayURL
		}
		err := sources.Pair(ctx, privateKey, deviceName, relayURL, code, func(event device.PairEvent) error {
			return send(reply{Event: &event})
		})
		if err != nil {
			state, message := device.PairErrorState(err)
			return reply{Event: &device.PairEvent{State: state, Message: message}}
		}
		return reply{}
	})
}

//export TMStartReports
func TMStartReports(directory, key, source, host, ranges, pathPlan *C.char, includeQuotaEstimates C.int) C.uint64_t {
	sources := mobile.Sources(C.GoString(directory))
	privateKey, keyErr := keyFromSeed(key)
	sourceID, hostID, input := C.GoString(source), C.GoString(host), C.GoString(ranges)
	planInput := C.GoString(pathPlan)
	return start(func(ctx context.Context, _ func(reply) error) reply {
		defer clear(privateKey)
		if keyErr != nil {
			return reply{Error: keyErr.Error()}
		}
		var spans []mobile.UsageRange
		if err := json.Unmarshal([]byte(input), &spans); err != nil {
			return reply{Error: err.Error()}
		}
		var plan mobile.PathPlan
		if err := json.Unmarshal([]byte(planInput), &plan); err != nil {
			return reply{Error: err.Error()}
		}
		reports, err := sources.Reports(ctx, privateKey, sourceID, hostID, spans, includeQuotaEstimates != 0, plan)
		if err != nil {
			return reply{Error: err.Error()}
		}
		payload, err := json.Marshal(reports)
		if err != nil {
			return reply{Error: err.Error()}
		}
		return reply{Payload: payload}
	})
}

//export TMStartQuotaPlan
func TMStartQuotaPlan(directory, key, source, input, pathPlan *C.char) C.uint64_t {
	sources := mobile.Sources(C.GoString(directory))
	privateKey, keyErr := keyFromSeed(key)
	sourceID, body, pathInput := C.GoString(source), C.GoString(input), C.GoString(pathPlan)
	return start(func(ctx context.Context, _ func(reply) error) reply {
		defer clear(privateKey)
		if keyErr != nil {
			return reply{Error: keyErr.Error()}
		}
		var plan mobile.PathPlan
		if err := json.Unmarshal([]byte(pathInput), &plan); err != nil {
			return reply{Error: err.Error()}
		}
		result, err := sources.PreviewQuotaPlan(ctx, privateKey, sourceID, []byte(body), plan)
		if err != nil {
			return reply{Error: err.Error()}
		}
		payload, err := json.Marshal(result)
		if err != nil {
			return reply{Error: err.Error()}
		}
		return reply{Payload: payload}
	})
}

//export TMStartCodexResetQuery
func TMStartCodexResetQuery(directory, key, source, input, pathPlan *C.char) C.uint64_t {
	return startCodex(directory, key, source, input, pathPlan, mobile.Sources.QueryCodexReset)
}

//export TMStartCodexResetSubmit
func TMStartCodexResetSubmit(directory, key, source, input, pathPlan *C.char) C.uint64_t {
	return startCodex(directory, key, source, input, pathPlan, mobile.Sources.SubmitCodexReset)
}

//export TMStartCodexAuto
func TMStartCodexAuto(directory, seed, source, input, pathPlan *C.char) C.uint64_t {
	return startCodex(directory, seed, source, input, pathPlan, mobile.Sources.CodexAuto)
}

func startCodex(directory, key, source, input, pathPlan *C.char,
	run func(mobile.Sources, context.Context, ed25519.PrivateKey, string, []byte, mobile.PathPlan) json.RawMessage) C.uint64_t {
	sources := mobile.Sources(C.GoString(directory))
	privateKey, keyErr := keyFromSeed(key)
	sourceID, body, pathInput := C.GoString(source), C.GoString(input), C.GoString(pathPlan)
	return start(func(ctx context.Context, _ func(reply) error) reply {
		defer clear(privateKey)
		var plan mobile.PathPlan
		if keyErr != nil || json.Unmarshal([]byte(pathInput), &plan) != nil {
			return reply{Payload: json.RawMessage(`{"status":"unavailable"}`)}
		}
		return reply{Payload: run(sources, ctx, privateKey, sourceID, []byte(body), plan)}
	})
}

//export TMCheckPaths
func TMCheckPaths(directory, key, source, paths *C.char) C.uint64_t {
	sources := mobile.Sources(C.GoString(directory))
	privateKey, keyErr := keyFromSeed(key)
	sourceID, input := C.GoString(source), C.GoString(paths)
	return start(func(ctx context.Context, _ func(reply) error) reply {
		defer clear(privateKey)
		if keyErr != nil {
			return reply{Error: keyErr.Error()}
		}
		var plan []mobile.Path
		if err := json.Unmarshal([]byte(input), &plan); err != nil {
			return reply{Error: err.Error()}
		}
		checks, err := sources.CheckPaths(ctx, privateKey, sourceID, plan)
		if err != nil {
			return reply{Error: err.Error()}
		}
		payload, err := json.Marshal(checks)
		if err != nil {
			return reply{Error: err.Error()}
		}
		return reply{Payload: payload}
	})
}

//export TMNext
func TMNext(id C.uint64_t) *C.char {
	op, ok := operations.Load(uint64(id))
	if !ok {
		return nil
	}
	value, ok := <-op.(*operation).events
	if !ok {
		return nil
	}
	return jsonReply(value)
}

//export TMClose
func TMClose(id C.uint64_t) {
	if op, ok := operations.LoadAndDelete(uint64(id)); ok {
		op.(*operation).cancel()
	}
}

//export TMListSources
func TMListSources(directory *C.char) *C.char {
	sources, err := mobile.Sources(C.GoString(directory)).List()
	if err != nil {
		return jsonReply(reply{Error: err.Error()})
	}
	return jsonReply(sources)
}

//export TMRemoveSource
func TMRemoveSource(directory, source *C.char) *C.char {
	err := mobile.Sources(C.GoString(directory)).Remove(C.GoString(source))
	if err != nil {
		return jsonReply(reply{Error: err.Error()})
	}
	return jsonReply(reply{})
}

func jsonReply(value any) *C.char {
	data, err := json.Marshal(value)
	if err != nil {
		return C.CString(`{"error":"could not encode mobile result"}`)
	}
	return C.CString(string(data))
}

func main() {}
