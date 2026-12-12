// Package mobile stores source grants for the Apple app. Device keys are
// supplied by the app from Keychain and are never written to this directory.
package mobile

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
	"github.com/luweiCN/token-meter/internal/relay"
)

type Source struct {
	device.PairIdentity
	Relay string `json:"relay"`
}

type Sources string

func (s Sources) path(id string) string {
	return filepath.Join(string(s), id+".json")
}

func (s Sources) List() ([]Source, error) {
	sources := []Source{}
	files, err := os.ReadDir(string(s))
	if errors.Is(err, os.ErrNotExist) {
		return sources, nil
	}
	if err != nil {
		return nil, err
	}
	for _, file := range files {
		id, ok := strings.CutSuffix(file.Name(), ".json")
		if !ok || !device.ValidID(id) {
			continue
		}
		source, err := s.read(id)
		if err != nil {
			return nil, err
		}
		sources = append(sources, source)
	}
	return sources, nil
}

func (s Sources) read(id string) (Source, error) {
	var peer Source
	if !device.ValidID(id) {
		return peer, errors.New("invalid source ID")
	}
	raw, err := os.ReadFile(s.path(id))
	if err != nil {
		return peer, err
	}
	if err := json.Unmarshal(raw, &peer); err != nil {
		return peer, err
	}
	if peer.ID != id || !device.ValidPairName(peer.Name) {
		return peer, errors.New("invalid saved source")
	}
	return peer, nil
}

func (s Sources) Remove(id string) error {
	if !device.ValidID(id) {
		return errors.New("invalid source ID")
	}
	err := os.Remove(s.path(id))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

func (s Sources) Pair(ctx context.Context, key ed25519.PrivateKey, name, base, invitation string, emit func(device.PairEvent) error) error {
	if strings.TrimSpace(invitation) == "" {
		return errors.New("请输入配对码或邀请链接")
	}
	base, err := relay.NormalizeBase(base)
	if err != nil {
		return err
	}
	pairing := device.Pairing{
		Key: key, Name: name, Prepare: s.prepare,
	}
	return pairing.Run(ctx, base, invitation, "viewer", device.PairInteraction{Emit: emit})
}

type UsageRange struct {
	From string `json:"from"`
	To   string `json:"to"`
}

type ReportBatch struct {
	Reports []json.RawMessage `json:"reports,omitempty"`
	Checks  []PathCheck       `json:"checks,omitempty"`
	Active  string            `json:"active,omitempty"`
	Error   string            `json:"error,omitempty"`
}

func (s Sources) Reports(ctx context.Context, key ed25519.PrivateKey, id, host string, ranges []UsageRange, quotaEstimates bool, plan PathPlan) (ReportBatch, error) {
	if len(ranges) == 0 || len(ranges) > 9 {
		return ReportBatch{}, errors.New("invalid number of usage ranges")
	}
	details := device.UsageSummary
	if quotaEstimates {
		details = device.UsageQuotaDetails
	}
	return s.readBatch(ctx, key, id, plan, len(ranges), func(ctx context.Context, client *http.Client, route device.Route, i int, result *json.RawMessage) error {
		span := ranges[i]
		return device.FetchUsage(ctx, client, route, host, span.From, span.To, details, result)
	})
}

func (s Sources) PreviewQuotaPlan(ctx context.Context, key ed25519.PrivateKey, id string, body []byte, plan PathPlan) (ReportBatch, error) {
	return s.readBatch(ctx, key, id, plan, 1, func(ctx context.Context, client *http.Client, route device.Route, _ int, result *json.RawMessage) error {
		return device.FetchQuotaPlan(ctx, client, route, body, result)
	})
}

func (source Source) paths(plan PathPlan) PathPlan {
	if plan.Paths == nil {
		if source.Address != "" {
			plan.Paths = append(plan.Paths, Path{ID: "paired", Kind: "paired", Address: source.Address})
		}
		if source.Relay != "" {
			plan.Paths = append(plan.Paths, Path{ID: "relay", Kind: "relay"})
		}
	}
	return plan
}

func (s Sources) readBatch(ctx context.Context, key ed25519.PrivateKey, id string, plan PathPlan, count int,
	fetch func(context.Context, *http.Client, device.Route, int, *json.RawMessage) error) (ReportBatch, error) {
	ctx, cancel := context.WithTimeout(ctx, 42*time.Second)
	defer cancel()
	source, err := s.read(id)
	if err != nil {
		return ReportBatch{}, err
	}
	plan = source.paths(plan)
	if err := validatePaths(plan.Paths); err != nil {
		return ReportBatch{}, err
	}

	stillAuthorized := func() bool {
		current, err := s.read(id)
		return err == nil && current == source
	}
	result := ReportBatch{}
	reports := make([]json.RawMessage, count)
	paths := slices.Clone(plan.Paths)
	var link pathLink
	defer func() { link.close() }()
	totalBytes := 0
	retriedRelay := false
	for i := range count {
		for {
			if !stillAuthorized() {
				return ReportBatch{}, errors.New("source authorization changed")
			}
			if err := ctx.Err(); err != nil {
				return ReportBatch{}, err
			}
			if link.client == nil {
				var checked []PathCheck
				link, checked, err = selectLink(ctx, key, source, plan, paths)
				result.Checks = append(result.Checks, checked...)
				if link.client == nil {
					if !retriedRelay && i == 0 && errors.Is(err, relay.ErrOffline) {
						// A new viewer grant can take one daemon poll to open its relay.
						retriedRelay = true
						select {
						case <-ctx.Done():
							return ReportBatch{}, ctx.Err()
						case <-time.After(3 * time.Second):
							continue
						}
					}
					result.Active = ""
					result.Error = "同一设备的连接路径均不可用。"
					return result, nil
				}
				result.Active = link.check.ID
			}
			route, _, _ := link.check.Path.route(source)
			err = fetch(ctx, link.client, route, i, &reports[i])
			if err == nil {
				break
			}
			var status device.HTTPStatusError
			if errors.As(err, &status) {
				result.Error = err.Error()
				return result, nil
			}
			failedID := link.check.ID
			failed := link.check
			failed.Status, failed.Milliseconds = "unreachable", nil
			result.Checks = append(result.Checks, failed)
			paths = slices.DeleteFunc(paths, func(path Path) bool { return path.ID == failedID })
			link.close()
			link = pathLink{}
		}
		totalBytes += len(reports[i])
		if totalBytes > 16<<20 {
			return ReportBatch{}, errors.New("usage results exceed size limit")
		}
	}
	if !stillAuthorized() {
		return ReportBatch{}, errors.New("source authorization changed")
	}
	result.Reports = reports
	return result, nil
}

type stagedSource struct {
	temp string
	path string
}

func (s stagedSource) Commit() error   { return os.Rename(s.temp, s.path) }
func (s stagedSource) Rollback() error { return os.Remove(s.temp) }

func (s Sources) prepare(peer device.PairIdentity, role, base string) (device.PreparedGrant, error) {
	if role != "source" {
		return nil, errors.New("mobile pairing can only receive a read-only grant")
	}
	if err := os.MkdirAll(string(s), 0700); err != nil {
		return nil, err
	}
	file, err := os.CreateTemp(string(s), ".pairing-*")
	if err != nil {
		return nil, err
	}
	staged := stagedSource{temp: file.Name(), path: s.path(peer.ID)}
	writeErr := json.NewEncoder(file).Encode(Source{PairIdentity: peer, Relay: base})
	syncErr := file.Sync()
	if err := errors.Join(writeErr, syncErr, file.Close()); err != nil {
		_ = staged.Rollback()
		return nil, err
	}
	return staged, nil
}
