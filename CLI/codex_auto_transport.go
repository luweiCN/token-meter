package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"

	"github.com/luweiCN/token-meter/internal/device"
)

const maxCodexAutoSync = device.MaxResetResponse

func (s *Store) serveCodexAuto(w http.ResponseWriter, r *http.Request, peerID, role string, slots chan struct{}) {
	exchange := r.URL.Path == device.CodexAutoSyncPath
	if exchange && role != "peer" || !exchange && role != "viewer" {
		http.Error(w, "access denied", http.StatusForbidden)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), device.CodexAutoTimeout)
	defer cancel()
	deadline, _ := ctx.Deadline()
	controller := http.NewResponseController(w)
	controller.SetReadDeadline(deadline)
	controller.SetWriteDeadline(deadline)
	var response []byte
	var err error
	if exchange {
		select {
		case slots <- struct{}{}:
			defer func() { <-slots }()
		default:
			http.Error(w, "exchange busy", http.StatusServiceUnavailable)
			return
		}
		response, err = s.serveAutoExchange(ctx, w, r, peerID)
		if err != nil {
			http.Error(w, "exchange rejected", http.StatusForbidden)
			return
		}
	} else {
		body, readErr := io.ReadAll(http.MaxBytesReader(w, r.Body, device.MaxResetRequest))
		if readErr != nil {
			http.Error(w, "invalid request body", http.StatusRequestEntityTooLarge)
			return
		}
		response, err = json.Marshal(s.codexAutoRequest(ctx, peerID, bytes.NewReader(body)))
	}
	if err != nil || len(response) > device.MaxResetResponse || s.inboundRole(ctx, peerID) != role {
		http.Error(w, "response unavailable", http.StatusServiceUnavailable)
		return
	}
	w.Write(response)
}

func (s *Store) serveAutoExchange(ctx context.Context, w http.ResponseWriter, r *http.Request, peer string) ([]byte, error) {
	values := r.Header.Values(device.CodexAutoProofHeader)
	if len(values) != 1 || len(values[0]) > base64.RawURLEncoding.EncodedLen(device.MaxCodexAutoProof) {
		return nil, errAutoDenied
	}
	proof, err := base64.RawURLEncoding.DecodeString(values[0])
	var hello autoHello
	if err != nil || decodeReplica(proof, &hello) != nil {
		return nil, errAutoDenied
	}
	// A withdrawal or competing grant is already conclusive before the
	// first body read (100 Continue). Return the signed answer on this POST.
	response, err := s.codexAutoExchange(ctx, peer, proof)
	if err != nil || len(response) == 0 || r.ContentLength == 0 {
		return response, err
	}
	var reply autoPacket
	if json.Unmarshal(response, &reply) != nil {
		return nil, errAutoDenied
	}
	if reply.To.Data.Grant == "" || reply.To.Data.conflicts(hello.To.Data) || reply.Witness != nil {
		return response, nil
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxCodexAutoSync))
	var packet autoPacket
	if err != nil || len(body) > maxAutoState || json.Unmarshal(body, &packet) != nil ||
		!bytes.Equal(proof, autoBytes(packet.autoHello)) {
		return nil, errAutoDenied
	}
	return s.codexAutoExchange(ctx, peer, body)
}

// History may spend several minutes on one page. Keep a separate worker pool,
// connection and deadline, without changing the peer's history progress or error.
func (s *Store) syncCodexAuto(ctx context.Context) error {
	peers, err := s.peerRoutes(ctx, "", false)
	if err != nil {
		return err
	}
	forEachPeer(ctx, peers, func(_ int, peer peerRoute) {
		s.syncCodexAutoPeer(ctx, peer)
	})
	return ctx.Err()
}

func (s *Store) syncCodexAutoPeer(ctx context.Context, peer peerRoute) {
	ctx, cancel := context.WithTimeout(ctx, device.CodexAutoTimeout)
	defer cancel()
	// Skip untrusted peers before opening a connection. The paired route and
	// account grant may still change during direct and relay handshakes.
	initial, err := s.codexAutoExchange(ctx, peer.ID, nil)
	var local autoPacket
	if err != nil || json.Unmarshal(initial, &local) != nil {
		return
	}
	client, err := s.peerClient(peer, device.CodexAutoTimeout)
	if err != nil {
		return
	}
	defer client.CloseIdleConnections()
	// Probe without settings. Only a verified reply from this same root
	// can authorize an upload. Most rounds end here with identical state.
	header := autoBytes(local.autoHello)
	var body io.Reader
	if local.Witness != nil {
		body = &codexAutoOffer{store: s, ctx: ctx, peerID: peer.ID, header: header, witness: true}
	}
	incoming, err := device.ExchangeCodexAuto(ctx, client, peer, header, body)
	if err != nil || len(incoming) == 0 {
		return
	}
	merged, err := s.codexAutoExchange(ctx, peer.ID, incoming)
	var next, remote autoPacket
	if err != nil || len(merged) == 0 || json.Unmarshal(merged, &next) != nil || next.State == nil ||
		json.Unmarshal(incoming, &remote) != nil {
		return
	}
	ours, theirs := next.To.Data, remote.To.Data
	if !ours.sameRoot(theirs) || ours.Generation < theirs.Generation {
		return
	}
	if ours.Generation == theirs.Generation && (remote.State == nil || bytes.Equal(autoBytes(next.State), autoBytes(remote.State))) {
		return
	}
	header = autoBytes(next.autoHello)
	body = &codexAutoOffer{store: s, ctx: ctx, peerID: peer.ID, header: header}
	if reply, err := device.ExchangeCodexAuto(ctx, client, peer, header, body); err == nil && len(reply) > 0 {
		_, _ = s.codexAutoExchange(ctx, peer.ID, reply)
	}
}

// Export the actual bytes only when the pinned connection is ready. No
// settings transaction stays open while waiting for the network.
type codexAutoOffer struct {
	store   *Store
	ctx     context.Context
	peerID  string
	header  []byte
	witness bool
	reader  *bytes.Reader
}

func (o *codexAutoOffer) Read(p []byte) (int, error) {
	if o.reader == nil {
		data, err := o.store.codexAutoExchange(o.ctx, o.peerID, nil)
		if err != nil {
			return 0, err
		}
		var packet autoPacket
		if len(data) > maxCodexAutoSync || json.Unmarshal(data, &packet) != nil ||
			!bytes.Equal(o.header, autoBytes(packet.autoHello)) ||
			o.witness && packet.Witness == nil || !o.witness && packet.State == nil {
			return 0, errAutoDenied
		}
		o.reader = bytes.NewReader(data)
	}
	return o.reader.Read(p)
}
