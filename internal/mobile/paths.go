package mobile

import (
	"context"
	"crypto/ed25519"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/luweiCN/token-meter/internal/device"
)

const maxPaths = 8

type Path struct {
	ID      string `json:"id"`
	Kind    string `json:"kind"`
	Address string `json:"address"`
	Name    string `json:"name,omitempty"`
}

type PathPlan struct {
	Mode      string `json:"mode"`
	Paths     []Path `json:"paths"`
	Preferred string `json:"preferred,omitempty"`
}

type PathCheck struct {
	Path
	Status       string `json:"status"`
	Milliseconds *int64 `json:"milliseconds,omitempty"`
}

func (p Path) route(source Source) (device.Route, string, error) {
	route := device.Route{ID: source.ID}
	if p.Kind == "relay" {
		if source.Relay == "" {
			return route, "", errors.New("source has no paired relay")
		}
		route.Relay = source.Relay
		return route, source.Relay, nil
	}
	if p.Kind == "paired" && p.Address != "" && p.Address == source.Address {
		route.Direct = source.Address
		return route, source.Address, nil
	}
	host, port, err := net.SplitHostPort(strings.TrimSpace(p.Address))
	number, portErr := strconv.Atoi(port)
	if err != nil || portErr != nil || number < 1 || number > 65535 || strings.Trim(port, "0123456789") != "" {
		return route, "", errors.New("invalid address or port")
	}
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	address, ipErr := netip.ParseAddr(host)
	switch p.Kind {
	case "direct":
		if ipErr == nil {
			host = address.String()
		} else if !validPathHostname(host) {
			return route, "", errors.New("invalid host name")
		}
	case "lan", "tailip":
		if ipErr != nil || address.Zone() != "" {
			return route, "", errors.New("path requires an IP address")
		}
		host = address.String()
	case "taildns", "ddns":
		if ipErr == nil || !validPathHostname(host) {
			return route, "", errors.New("path requires a domain name")
		}
	default:
		return route, "", errors.New("unknown path type")
	}
	route.Direct = net.JoinHostPort(host, strconv.Itoa(number))
	return route, route.Direct, nil
}

func validPathHostname(host string) bool {
	if len(host) > 253 {
		return false
	}
	for _, label := range strings.Split(host, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' ||
			strings.Trim(label, "abcdefghijklmnopqrstuvwxyz0123456789-") != "" {
			return false
		}
	}
	return true
}

func validatePaths(paths []Path) error {
	if len(paths) == 0 || len(paths) > maxPaths {
		return errors.New("invalid number of paths")
	}
	ids := map[string]bool{}
	for _, path := range paths {
		if path.ID == "" || ids[path.ID] {
			return errors.New("duplicate or missing path id")
		}
		ids[path.ID] = true
	}
	return nil
}

type pathLink struct {
	check  PathCheck
	client *http.Client
	err    error
}

func (link pathLink) close() {
	if link.client != nil {
		link.client.CloseIdleConnections()
	}
}

func probePath(ctx context.Context, key ed25519.PrivateKey, source Source, path Path) pathLink {
	result := pathLink{check: PathCheck{Path: path}}
	route, address, err := path.route(source)
	if err != nil {
		result.check.Status, result.err = "invalid", err
		return result
	}
	result.check.Address = address
	// The HTTP transport can finish a cancelled handshake after the bridge returns.
	client, err := device.PeerClient(slices.Clone(key), route, 15*time.Second)
	if err != nil {
		result.check.Status, result.err = "unreachable", err
		return result
	}
	timeout := 3 * time.Second
	if route.Relay != "" {
		timeout = 6 * time.Second
	}
	probe, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	var status struct{ ID string }
	start := time.Now()
	err = device.FetchJSON(probe, client, route.BaseURL()+"/v1/status", 16<<10, &status)
	if err == nil && status.ID != source.ID {
		err = device.ErrUnexpectedPeer
	}
	if err != nil {
		client.CloseIdleConnections()
		result.err = err
		switch {
		case errors.Is(err, device.ErrUnexpectedPeer):
			result.check.Status = "mismatch"
		case errors.Is(err, device.HTTPStatusError(http.StatusForbidden)):
			result.check.Status = "unauthorized"
		default:
			result.check.Status = "unreachable"
		}
		return result
	}
	ms := max(1, time.Since(start).Round(time.Millisecond).Milliseconds())
	result.check.Status, result.check.Milliseconds = "available", &ms
	result.client = client
	return result
}

func probePaths(ctx context.Context, key ed25519.PrivateKey, source Source, paths []Path) (<-chan pathLink, func()) {
	results := make(chan pathLink)
	var running sync.WaitGroup
	running.Add(len(paths))
	for _, path := range paths {
		go func() {
			defer running.Done()
			link := probePath(ctx, key, source, path)
			select {
			case results <- link:
			case <-ctx.Done():
				link.close()
			}
		}()
	}
	return results, running.Wait
}

func (s Sources) CheckPaths(ctx context.Context, key ed25519.PrivateKey, id string, paths []Path) ([]PathCheck, error) {
	if err := validatePaths(paths); err != nil {
		return nil, err
	}
	source, err := s.read(id)
	if err != nil {
		return nil, err
	}
	checks := make([]PathCheck, 0, len(paths))
	results, wait := probePaths(ctx, key, source, paths)
	defer wait()
	for range paths {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case link := <-results:
			link.close()
			checks = append(checks, link.check)
		}
	}
	current, err := s.read(id)
	if err != nil || current != source {
		return nil, errors.New("source authorization changed")
	}
	return checks, nil
}

func selectLink(ctx context.Context, key ed25519.PrivateKey, source Source, plan PathPlan, paths []Path) (pathLink, []PathCheck, error) {
	var checks []PathCheck
	var failure error
	if plan.Mode == "ordered" {
		for _, path := range paths {
			link := probePath(ctx, key, source, path)
			checks = append(checks, link.check)
			if link.err == nil {
				return link, checks, nil
			}
			failure = errors.Join(failure, link.err)
		}
		return pathLink{}, checks, failure
	}
	if index := slices.IndexFunc(paths, func(path Path) bool { return path.ID == plan.Preferred }); index >= 0 {
		link := probePath(ctx, key, source, paths[index])
		checks = append(checks, link.check)
		if link.err == nil {
			return link, checks, nil
		}
		failure = link.err
		paths = slices.Delete(slices.Clone(paths), index, index+1)
	}
	race, stop := context.WithCancel(ctx)
	results, wait := probePaths(race, key, source, paths)
	defer wait()
	defer stop()
	for range paths {
		select {
		case <-ctx.Done():
			return pathLink{}, checks, ctx.Err()
		case link := <-results:
			checks = append(checks, link.check)
			if link.err == nil {
				return link, checks, nil
			}
			failure = errors.Join(failure, link.err)
		}
	}
	return pathLink{}, checks, failure
}
