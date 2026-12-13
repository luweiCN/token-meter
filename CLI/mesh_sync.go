package main

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math/rand/v2"
	"net/http"
	"slices"
	"strconv"

	"github.com/luweiCN/token-meter/internal/device"
)

const (
	maxMeshSteps = 32
	meshBudget   = 16 << 20 // Stop between pages; an individual envelope has its own hard limit.
)

type meshTransfer struct {
	origin   string
	push     bool
	revision int64
	meshHistoryRequest
	until                         int64
	live, probe, legacy, backfill bool
	check                         int64
	shared                        [][2]int64
}

func meshDeltas(source, target map[string]meshVersion, sender, receiver string, push bool, through pageCursor) []meshTransfer {
	var work []meshTransfer
	for id, have := range source {
		want := target[id]
		if have.Revision > want.Revision {
			work = append(work, meshTransfer{origin: id, push: push, revision: have.Revision})
		}
		if id == receiver || have.Review != "" || want.Review != "" {
			continue
		}
		// Only the sender needs a publishable envelope for the anchor.
		known := append(want.publicRanges(), want.Witnesses...)
		shared := intersectRanges(have.publicRanges(), known)
		appendPage := func(after, until, floor int64, live bool) {
			if until <= after {
				return
			}
			q := meshHistoryRequest{after: after, anchor: commonAnchor(shared, after), floor: floor}
			work = append(work, meshTransfer{origin: id, push: push, meshHistoryRequest: q, until: until, live: live, shared: shared,
				backfill: !live && want.Applied > after,
				probe:    floor != 0 || !have.holds(after+1)})
		}
		after := max(want.History, want.Pending)
		until := have.available(after)
		if want.Applied > after {
			appendPage(want.Applied, have.available(want.Applied), 0, true)
			until = min(until, want.Applied)
		}
		appendPage(after, until, 0, false)
		if id == sender {
			// The origin can supply its own log even without stored envelopes.
			if len(want.Witnesses) > 0 {
				start := want.Witnesses[rand.IntN(len(want.Witnesses))][0]
				if start <= have.History {
					appendPage(start-1, start, start-1, false)
				}
			}
			continue
		}
		for i, page := range have.Pages {
			if through.excludes(id, page) {
				break
			}
			if want.Need&(1<<i) == 0 || slices.Contains(want.Pages, page) {
				continue
			}
			after := page[0] - 1
			q := meshHistoryRequest{after: after, floor: after, end: page[1], anchor: commonAnchor(shared, after)}
			work = append(work, meshTransfer{origin: id, push: push, meshHistoryRequest: q})
		}
	}
	return work
}

func (s *Store) disagree(ctx context.Context, id string, a, b meshVersion, sample int64) (int64, error) {
	if a.History > 0 && b.History > 0 && !bytes.Equal(a.First, b.First) {
		return 1, nil
	}
	if a.History > 2 && a.History == b.History && !bytes.Equal(a.Sample, b.Sample) {
		return samplePosition(sample, a.History), nil
	}
	for _, left := range []struct {
		seq  int64
		hash []byte
	}{{a.History, a.Hash}, {a.Tip, a.TipHash}} {
		if left.seq > 0 && (left.seq == b.History && !bytes.Equal(left.hash, b.Hash) || left.seq == b.Tip && !bytes.Equal(left.hash, b.TipHash)) {
			return left.seq, nil
		}
	}
	// Sparse ranges have different boundaries on different routes. Compare
	// the sender's sample at its actual sequence, even if our tip differs.
	spot, digest := a.Spot, a.SpotHash
	if spot == 0 && a.History > 2 && a.History != b.History {
		spot, digest = samplePosition(sample, a.History), a.Sample
	}
	if spot > 0 && spot == b.Spot {
		if !bytes.Equal(digest, b.SpotHash) {
			return spot, nil
		}
	} else if spot > 0 && spot <= max(b.History, b.Applied) {
		local, err := s.anchorHash(ctx, id, spot)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return 0, err
		}
		if err == nil && !bytes.Equal(digest, local) {
			return spot, nil
		}
	}
	return 0, nil
}

func (s *Store) syncPeer(ctx context.Context, peer peerRoute) error {
	ctx, cancel := context.WithTimeout(ctx, meshRoundTimeout)
	defer cancel()
	if err := checkReplicationGrant(ctx, s.db, peer.ID); err != nil {
		return err
	}
	client, err := s.peerClient(peer, meshPageTimeout)
	if err != nil {
		return err
	}
	transport := &meshTransport{RoundTripper: client.Transport}
	if closer, ok := client.Transport.(interface{ CloseIdleConnections() }); ok {
		defer closer.CloseIdleConnections()
	}
	client.Transport = transport
	base := peer.BaseURL()
	var remote map[string]meshVersion
	sample := rand.Int64()
	cursorKey := "mesh.pages." + peer.ID
	cursor, err := parsePageCursor(s.setting(cursorKey, ""))
	if err != nil {
		return err
	}
	inventoryURL := base + meshPath + "?sample=" + strconv.FormatInt(sample, 10)
	if cursor.origin != "" {
		inventoryURL += "&cursor=" + cursor.String()
	}
	local, err := s.meshInventory(ctx, peer.ID, sample, cursor)
	if err != nil {
		return err
	}
	for id, v := range local {
		for _, span := range v.Pages {
			inventoryURL += "&offer=" + (pageCursor{id, span}).String()
		}
	}
	if err = checkReplicationGrant(ctx, s.db, peer.ID); err != nil {
		return err
	}
	err = device.FetchJSON(ctx, client, inventoryURL, 5<<20, &remote)
	legacy := errors.Is(err, device.HTTPStatusError(http.StatusNotFound))
	if legacy {
		if err = checkReplicationGrant(ctx, s.db, peer.ID); err != nil {
			return err
		}
		var versions map[string]int64
		if err = device.FetchJSON(ctx, client, base+"/v1/versions", 1<<20, &versions); err != nil {
			return err
		}
		if versions == nil || len(versions) > maxMeshOrigins {
			return errors.New("invalid snapshot inventory")
		}
		remote = make(map[string]meshVersion, len(versions))
		for id, rev := range versions {
			remote[id] = meshVersion{Revision: rev}
		}
	} else if err != nil {
		return err
	} else if _, ok := remote[peer.ID]; !ok {
		return errors.New("missing peer inventory")
	}
	if len(remote) > maxMeshOrigins {
		return errors.New("too many replication origins")
	}
	var errs []error
	for id, v := range remote {
		if !device.ValidID(id) || !v.valid() || (legacy && v.Revision == 0) {
			delete(remote, id)
			delete(local, id)
			if len(errs) == 0 {
				errs = append(errs, errors.New("invalid replication inventory entry"))
			}
		}
	}
	var work []meshTransfer
	var through pageCursor
	if !legacy {
		through, err = pageWindow(cursor, local, remote)
		if err != nil {
			return err
		}
		if err = s.requestPages(ctx, local, remote, through); err != nil {
			return err
		}
		// This is only a rotating catalogue position. It never acknowledges
		// receipt of a page or changes any origin's ledger progress.
		if through != cursor {
			_, err = s.db.ExecContext(ctx, `INSERT INTO settings(k,v)
				SELECT ?,? WHERE EXISTS(SELECT 1 FROM peers WHERE id=? AND role='peer')
				ON CONFLICT(k) DO UPDATE SET v=excluded.v`, cursorKey, through.String(), peer.ID)
			if err != nil {
				return err
			}
		}
		for id, v := range remote {
			// When both sides are isolated, satisfy the listener first.
			// Its ordinary GET becomes available for our check next round.
			if v.Review != "" || local[id].Review != "" {
				review := local[id].Review
				if v.Review != "" {
					review = v.Review
				}
				work = append(work, meshTransfer{origin: id, push: v.Review != "", check: reviewPosition(review),
					meshHistoryRequest: meshHistoryRequest{review: review}})
				continue
			}
			seq, err := s.disagree(ctx, id, v, local[id], sample)
			if err != nil {
				errs = append(errs, fmt.Errorf("origin %.12s: %w", id, err))
				delete(local, id)
				delete(remote, id)
			} else if seq > 0 {
				// A digest mismatch requests evidence; it is not itself a verdict.
				work = append(work, meshTransfer{origin: id, check: seq})
				delete(local, id)
				delete(remote, id)
			}
		}
		work = append(work, meshDeltas(local, remote, s.id, peer.ID, true, through)...)
	} else {
		review := local[peer.ID].Review
		work = append(work, meshTransfer{origin: peer.ID, legacy: true, live: true, check: reviewPosition(review),
			meshHistoryRequest: meshHistoryRequest{review: review}})
	}
	work = append(work, meshDeltas(remote, local, peer.ID, s.id, false, through)...)
	rand.Shuffle(len(work), func(i, j int) { work[i], work[j] = work[j], work[i] })
	blocked := map[string]bool{}
	sent := 0
	for i := 0; i < len(work) && i < maxMeshSteps && sent+transport.read < meshBudget; i++ {
		step := work[i]
		if blocked[step.origin] {
			continue
		}
		if err = checkReplicationGrant(ctx, s.db, peer.ID); err != nil {
			return errors.Join(append(errs, err)...)
		}
		n, err := s.transfer(ctx, client, peer, &step)
		sent += n
		if err != nil {
			errs = append(errs, fmt.Errorf("origin %.12s: %w", step.origin, err))
			if errors.Is(err, errHistoryConflict) {
				blocked[step.origin] = true
			}
			continue
		}
		if step.after < step.until {
			work = append(work, step)
		}
	}
	s.resumeCodexMigrationScans(ctx)
	if !legacy && len(errs) == 0 {
		_, err = s.pushReplica(ctx, client, peer.ID, base+meshCompletePath, nil)
		return err
	}
	return errors.Join(errs...)
}

func (s *Store) transfer(ctx context.Context, client *http.Client, peer peerRoute, step *meshTransfer) (int, error) {
	base, origin := peer.BaseURL(), step.origin
	if step.revision != 0 {
		if step.push {
			body, err := s.snapshotEnvelope(ctx, origin)
			if err != nil {
				return 0, err
			}
			return s.pushReplica(ctx, client, peer.ID, base+meshSnapshotPath+origin, body)
		}
		var env Envelope
		if err := device.FetchJSON(ctx, client, base+"/v1/snapshots/"+origin, maxSnapshotBytes, &env); err != nil {
			return 0, err
		}
		return 0, s.acceptFrom(ctx, peer.ID, origin, step.revision, env)
	}
	url := base + meshHistoryPath + origin
	if step.push && step.review != "" {
		// This proof-only POST cannot release our own isolation, even on 204.
		q := meshHistoryRequest{after: step.check - 1, review: step.review}
		body, _, err := s.historyEnvelope(ctx, origin, q)
		if err != nil {
			return 0, err
		}
		return s.pushReplica(ctx, client, peer.ID, url+q.query(), body)
	}
	if err := requireReview(ctx, s.db, peer.ID, origin, step.review); err != nil {
		return 0, err
	}
	if step.legacy {
		if step.review == "" {
			return 0, s.pullHistory(ctx, client, origin, base, step)
		}
		url = base + "/v1/history"
	}
	if step.check != 0 {
		var proof Envelope
		if err := device.FetchJSON(ctx, client, url+meshHistoryRequest{after: step.check - 1}.query(), maxHistoryBytes, &proof); err != nil {
			return 0, err
		}
		if err := s.checkSignedHistory(ctx, peer.ID, origin, step.check, proof, step.review); err != nil || step.review != "" {
			return 0, err
		}
		return 0, errors.New("inventory digest disagrees with signed history")
	}
	q := step.meshHistoryRequest
	if !step.push && q.floor == 0 && q.end == 0 {
		covered, applied, err := historyProgress(ctx, s.db, origin)
		if err != nil {
			return 0, err
		}
		// Another route may have won since inventory exchange. Re-negotiate
		// that cursor's witness next round instead of reusing a stale one.
		if step.live {
			covered = applied
		}
		if covered != q.after {
			step.until = 0
			return 0, nil
		}
	}
	url += q.query()
	var last int64
	var err error
	n := 0
	if step.push {
		var body []byte
		body, last, err = s.historyPacket(ctx, origin, q)
		if err == nil {
			err = requireReview(ctx, s.db, peer.ID, origin, "")
		}
		if err == nil {
			n, err = s.pushReplica(ctx, client, peer.ID, url, body)
		}
	} else {
		var packet meshHistoryPacket
		err = device.FetchJSON(ctx, client, url, q.limit(), &packet)
		if err == nil {
			last, err = s.acceptPacket(ctx, peer.ID, origin, q, packet)
		}
	}
	if step.probe && (errors.Is(err, sql.ErrNoRows) || errors.Is(err, device.HTTPStatusError(http.StatusNotFound))) {
		step.until = 0
		return n, nil
	}
	if err == nil {
		step.after = last
		if step.backfill {
			step.anchor = commonAnchor(step.shared, last)
		} else {
			step.anchor = last
		}
	}
	return n, err
}

func (s *Store) pushReplica(ctx context.Context, client *http.Client, peerID, url string, body []byte) (int, error) {
	if err := checkReplicationGrant(ctx, s.db, peerID); err != nil {
		return 0, err
	}
	return len(body), postReplica(ctx, client, url, body)
}

// A legacy origin can sign an overlapping page itself. Request the
// previous operation too, including when the two cursors appear equal.
func (s *Store) pullHistory(ctx context.Context, client *http.Client, origin, base string, step *meshTransfer) error {
	covered, applied, err := historyProgress(ctx, s.db, origin)
	if err != nil {
		return err
	}
	probe := step.live && applied > covered
	step.live = false
	position := covered
	if probe {
		position = applied
	}
	after := position
	if position > 0 {
		if _, _, err = witnessAt(ctx, s.db, origin, position); err == nil {
			after--
		} else if !errors.Is(err, sql.ErrNoRows) {
			return err
		} else if probe && step.check == 0 {
			// A downgrade can leave an unsigned gap after a confirmed tip.
			// Check that earlier common operation before probing past the gap.
			if err = s.db.QueryRowContext(ctx, `SELECT coalesce(max(last_seq),0) FROM history_pages
				WHERE origin=? AND last_seq<? AND trusted_from<=last_seq`, origin, position).Scan(&step.check); err != nil {
				return err
			}
			if step.check > 0 {
				position, after = step.check, step.check-1
				step.live = true
			}
		}
	}
	var env Envelope
	err = device.FetchJSON(ctx, client, base+"/v1/history?after="+strconv.FormatInt(after, 10), maxHistoryBytes, &env)
	step.until = 0
	if errors.Is(err, device.HTTPStatusError(http.StatusNotFound)) {
		return nil
	}
	if err != nil {
		return err
	}
	batch, err := verifyHistory(env)
	if err != nil {
		return err
	}
	if batch.Origin != origin || origin == s.id {
		return errors.New("history origin does not match peer")
	}
	if after < position && len(batch.Ops) == 0 {
		return errors.New("legacy source no longer has the confirmed history tip")
	}
	if len(batch.Ops) > 0 {
		if batch.Ops[0].Seq != after+1 {
			return errors.New("legacy history skips requested sequence")
		}
		if after < position {
			if _, err = batch.mutations(); err != nil {
				return err
			}
			if err = s.verifyHistoryPoint(ctx, origin, origin, position, batch, ""); err != nil {
				return err
			}
		}
		last := batch.Ops[len(batch.Ops)-1].Seq
		var independent bool
		if probe && last == position && position == applied && after < position {
			err = s.db.QueryRowContext(ctx, `SELECT NOT EXISTS(SELECT 1 FROM history_ranges
				WHERE origin=? AND tail=1 AND first_seq<=? AND last_seq>=?)`,
				origin, position, position).Scan(&independent)
			if err != nil {
				return err
			}
		}
		if independent || last > position && (after <= covered || last > applied) {
			if err = s.applyHistory(ctx, origin, batch); err != nil {
				return err
			}
		}
		if last >= applied {
			step.live = false
		}
	}
	if probe || len(batch.Ops) == historyPage {
		step.until = 1
	}
	return nil
}
