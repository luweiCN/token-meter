package main

import (
	"context"
	"crypto/tls"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

func (s *Store) tlsConfig(expected string) (*tls.Config, error) {
	return device.TLSConfig(s.key, expected, func(id string) error {
		if s.inboundRole(context.Background(), id) == "" {
			return errors.New("unpaired device")
		}
		return nil
	})
}

func (s *Store) inboundRole(ctx context.Context, id string) string {
	var role string
	if id == "" || s.db.QueryRowContext(ctx, "SELECT role FROM peers WHERE id=? AND role IN ('peer','viewer')", id).Scan(&role) != nil {
		return ""
	}
	return role
}

func (s *Store) versions() (map[string]int64, error) {
	rows, e := s.db.Query("SELECT id,revision FROM replicas")
	if e != nil {
		return nil, e
	}
	defer rows.Close()
	v := map[string]int64{}
	for rows.Next() {
		var id string
		var rev int64
		if e = rows.Scan(&id, &rev); e != nil {
			return nil, e
		}
		v[id] = rev
	}
	return v, rows.Err()
}
func (s *Store) handler() http.Handler {
	slots := make(chan struct{}, maxParallelPeers)
	autoSlots := make(chan struct{}, maxParallelPeers)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		planPreview := r.Method == http.MethodPost && r.URL.Path == device.QuotaPlanPath
		reset := r.Method == http.MethodPost && (r.URL.Path == device.CodexResetQueryPath || r.URL.Path == device.CodexResetSubmitPath)
		auto := r.URL.Path == device.CodexAutoPath || r.URL.Path == device.CodexAutoSyncPath
		if auto && r.Method != http.MethodPost {
			http.Error(w, "POST required", http.StatusMethodNotAllowed)
			return
		}
		meshPost := r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, meshPath+"/")
		if r.Method != http.MethodGet && !planPreview && !reset && !auto && !meshPost {
			http.Error(w, "GET required", 405)
			return
		}
		if r.TLS == nil {
			http.Error(w, "TLS required", 403)
			return
		}
		peerID := device.RemoteID(*r.TLS)
		role := s.inboundRole(r.Context(), peerID)
		if role == "" {
			http.Error(w, "unpaired", 403)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		if auto {
			s.serveCodexAuto(w, r, peerID, role, autoSlots)
			return
		}
		if reset {
			http.NewResponseController(w).SetWriteDeadline(time.Now().Add(75 * time.Second))
			json.NewEncoder(w).Encode(s.resetRequest(r.Context(), peerID, r.URL.Path == device.CodexResetSubmitPath, r.Body))
			return
		}
		if planPreview {
			s.previewViewerPlan(w, r)
			return
		}
		if r.URL.Path == "/v1/status" {
			json.NewEncoder(w).Encode(map[string]any{"protocol": 1, "id": s.id, "version": version})
			return
		}
		if r.URL.Path == "/v1/usage" {
			q := r.URL.Query()
			from, to := q.Get("from"), q.Get("to")
			if start, end, ok := device.TimedRange(from, to); ok {
				v, err := s.reportBetween(r.Context(), q.Get("host"), start, end)
				if errors.Is(err, errUnknownUsageHost) {
					http.Error(w, "unknown host", 404)
					return
				}
				if err != nil {
					http.Error(w, "usage unavailable", 503)
					return
				}
				if q.Get("host") != "" {
					s.fillDeviceActivity(r.Context(), &v, from, to)
				}
				json.NewEncoder(w).Encode(v)
				return
			}
			if !device.ValidRange(from, to) {
				http.Error(w, "invalid date range", 400)
				return
			}
			if q.Get("include") == "quota-estimates" && q.Get("host") == "" && from != "" && from == to {
				v, err := s.viewerUsageReport(r.Context(), from, to, q.Get("exclude") != "model-plans")
				if err != nil {
					if r.Context().Err() == nil {
						log.Printf("viewer quota estimates: %v", err)
					}
					http.Error(w, "usage unavailable", http.StatusServiceUnavailable)
					return
				}
				json.NewEncoder(w).Encode(v)
				return
			}
			v, e := s.report(q.Get("host"), from, to)
			if e != nil {
				http.Error(w, "unknown host or unavailable", 404)
				return
			}
			if q.Get("host") != "" {
				s.fillDeviceActivity(r.Context(), &v, from, to)
			}
			json.NewEncoder(w).Encode(v)
			return
		}
		if role != "peer" {
			http.Error(w, "replication requires peer access", 403)
			return
		}
		select {
		case slots <- struct{}{}:
			defer func() { <-slots }()
		default:
			http.Error(w, "replication busy", http.StatusServiceUnavailable)
			return
		}
		if r.URL.Path == meshPath || strings.HasPrefix(r.URL.Path, meshPath+"/") {
			s.serveMesh(w, r, peerID)
			return
		}
		if r.URL.Path == "/v1/history" {
			after, err := historyAfter(r)
			if err != nil {
				http.Error(w, "invalid history cursor", 400)
				return
			}
			canServeHistory := func() bool {
				err := requireReview(r.Context(), s.db, peerID, s.id, "")
				if errors.Is(err, errHistoryConflict) {
					http.Error(w, "history review required", http.StatusConflict)
				} else if err != nil {
					http.Error(w, "storage unavailable", http.StatusInternalServerError)
				}
				return err == nil
			}
			if !canServeHistory() {
				return
			}
			env, err := s.signedHistory(after, historyPage)
			if err != nil {
				http.Error(w, "storage unavailable", 500)
				return
			}
			body, err := json.Marshal(env)
			if err != nil {
				http.Error(w, "history unavailable", 500)
				return
			}
			if !canServeHistory() {
				return
			}
			writeMeshBody(w, append(body, '\n'))
			return
		}
		if r.URL.Path == "/v1/versions" {
			v, e := s.versions()
			if e != nil {
				http.Error(w, "storage unavailable", 500)
				return
			}
			json.NewEncoder(w).Encode(v)
			return
		}
		id, ok := strings.CutPrefix(r.URL.Path, "/v1/snapshots/")
		if !ok || !device.ValidID(id) {
			http.NotFound(w, r)
			return
		}
		data, e := s.snapshotEnvelope(r.Context(), id)
		if errors.Is(e, sql.ErrNoRows) {
			http.NotFound(w, r)
			return
		}
		if e != nil {
			http.Error(w, "storage unavailable", 500)
			return
		}
		writeMeshBody(w, data)
	})
}
func forEachPeer(ctx context.Context, peers []peerRoute, visit func(int, peerRoute)) {
	indices := make(chan int, len(peers))
	for i := range peers {
		indices <- i
	}
	close(indices)
	var workers sync.WaitGroup
	for range min(len(peers), maxParallelPeers) {
		workers.Go(func() {
			for i := range indices {
				if ctx.Err() != nil {
					return
				}
				visit(i, peers[i])
			}
		})
	}
	workers.Wait()
}

func (s *Store) sync(ctx context.Context) error {
	peers, err := s.peerRoutes(ctx, "", false)
	if err != nil {
		return err
	}
	errs := make([]error, len(peers))
	forEachPeer(ctx, peers, func(i int, peer peerRoute) {
		err := s.syncPeer(ctx, peer)
		if err != nil {
			err = fmt.Errorf("sync %.12s: %w", peer.ID, err)
		}
		errs[i] = errors.Join(err, s.recordPeerAttempt(ctx, peer.ID, err))
	})
	if err := ctx.Err(); err != nil {
		return err
	}
	return errors.Join(append(errs, s.writeReport())...)
}
func (s *Store) serve(ctx context.Context) error {
	release, err := s.lockDeviceService()
	if err != nil {
		return err
	}
	defer release()
	addr := s.setting("listen", defaultPeerListen)
	conf, e := s.tlsConfig("")
	if e != nil {
		return e
	}
	ln, missingAddress, e := listenPeerTCP(addr, conf)
	if e != nil {
		return e
	}
	ctx, cancel := context.WithCancel(ctx)
	var workers sync.WaitGroup
	defer func() { cancel(); workers.Wait() }()
	workers.Go(func() { s.maintainPeerListeners(ctx, conf, missingAddress) })
	start := func(interval time.Duration, name string, fn func() error) {
		workers.Go(func() { periodic(ctx, interval, name, fn) })
	}
	start(15*time.Second, "activation", func() error {
		a, err := s.active()
		if err == nil && newer(a.Version, version) {
			cancel()
		}
		return err
	})
	workers.Go(func() { s.nativeLoop(ctx) })
	if runtime.GOOS == "linux" || runtime.GOOS == "windows" {
		client := &http.Client{Timeout: 2 * time.Minute}
		start(time.Hour, "pricing", func() error { return refreshPrices(ctx, client, s.home) })
	}
	start(time.Minute, "accounts", func() error { return s.refreshAccounts(ctx, "", false) })
	workers.Go(func() { codexMinuteLoop(ctx, "Codex reset cards", s.checkResetCards) })
	start(time.Minute, "scan", s.scan)
	start(time.Minute, "sync", func() error { return s.sync(ctx) })
	workers.Go(func() { codexMinuteLoop(ctx, "Codex auto settings", s.syncCodexAuto) })
	start(30*time.Minute, "quota", func() error { return s.refreshClawQuota(ctx) })
	start(6*time.Hour, "update", func() error {
		if s.setting("auto-update", "true") != "true" {
			return nil
		}
		updated, e := s.update(ctx)
		if e == nil && updated {
			cancel()
		}
		return e
	})
	log.Printf("TokenMeter %s listening on %s", version, ln.Addr())
	return s.servePeerListener(ctx, ln)
}

func codexMinuteLoop(ctx context.Context, name string, run func(context.Context) error) {
	// Start the clock before the first check. A slow check can leave at most
	// one tick pending, without shifting the cadence or overlapping another run.
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	for ctx.Err() == nil {
		if err := run(ctx); err != nil && ctx.Err() == nil {
			log.Printf("%s: %v", name, err)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func periodic(ctx context.Context, interval time.Duration, name string, fn func() error) {
	for ctx.Err() == nil {
		if e := fn(); e != nil {
			log.Printf("%s: %v", name, e)
		}
		timer := time.NewTimer(interval)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
		}
	}
}
