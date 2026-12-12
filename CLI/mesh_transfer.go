package main

import (
	"context"
	"io"
	"net/http"
	"time"
)

const (
	meshIdleTimeout = 30 * time.Second
	// 64 MiB at 256 KiB/s needs 256s, before TLS, request and validation.
	meshPageTimeout  = 6 * time.Minute
	meshRoundTimeout = 8 * time.Minute
)

// Only the replication client uses this transport. Observe bytes at the body
// boundary so invalid JSON, a partial read and the over-limit byte all count.
type meshTransport struct {
	http.RoundTripper
	read int
}

type meshBody struct {
	io.ReadCloser
	progress func(int)
	done     func()
}

func (b *meshBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if n > 0 {
		b.progress(n)
	}
	return n, err
}

func (b *meshBody) Close() error {
	if b.done != nil {
		b.done()
	}
	return b.ReadCloser.Close()
}

func (t *meshTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	ctx, cancel := context.WithCancel(req.Context())
	idle := time.AfterFunc(meshIdleTimeout, cancel)
	req = req.WithContext(ctx)
	if req.Body != nil && req.Body != http.NoBody {
		req.Body = &meshBody{ReadCloser: req.Body, progress: func(int) { idle.Reset(meshIdleTimeout) }}
	}
	response, err := t.RoundTripper.RoundTrip(req)
	if err != nil {
		idle.Stop()
		cancel()
		return nil, err
	}
	idle.Reset(meshIdleTimeout)
	response.Body = &meshBody{
		ReadCloser: response.Body,
		progress: func(n int) {
			t.read += n
			idle.Reset(meshIdleTimeout)
		},
		done: func() {
			idle.Stop()
			cancel()
		},
	}
	return response, nil
}

// Override the listener's short query deadlines only after the peer gate.
// No transfer can keep a slot indefinitely by trickling a few bytes at a time.
func readMeshBody(w http.ResponseWriter, r *http.Request, limit int64) ([]byte, error) {
	c := http.NewResponseController(w)
	stop := time.Now().Add(meshPageTimeout)
	renew := func(int) {
		next := time.Now().Add(meshIdleTimeout)
		if next.After(stop) {
			next = stop
		}
		c.SetReadDeadline(next)
		c.SetWriteDeadline(next)
	}
	renew(0)
	reader := &meshBody{ReadCloser: http.MaxBytesReader(w, r.Body, limit), progress: renew}
	return io.ReadAll(reader)
}

func writeMeshBody(w http.ResponseWriter, data []byte) {
	c := http.NewResponseController(w)
	stop := time.Now().Add(meshPageTimeout)
	for len(data) != 0 {
		next := time.Now().Add(meshIdleTimeout)
		if next.After(stop) {
			next = stop
		}
		c.SetWriteDeadline(next)
		n, err := w.Write(data[:min(len(data), 64<<10)])
		if err != nil {
			return
		}
		data = data[n:]
	}
}
