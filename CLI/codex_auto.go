package main

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math"
	"slices"
	"strings"

	"github.com/luweiCN/token-meter/internal/device"
)

const (
	autoDomain       = "tokenmeter/codex-auto/1\x00"
	autoEnable       = "enabled"
	autoLead         = "leadMinutes"
	maxAutoComputers = 32
	maxAutoViewers   = 32
	maxAutoState     = 128 << 10
)

var errAutoConflict = errors.New("conflicting Codex auto settings")

func autoLeadValid(v int) bool {
	switch v {
	case 5, 10, 15, 30, 60:
		return true
	}
	return false
}

// Only closed, integer/string JSON types are signed. decodeReplica also
// requires an exact canonical wire encoding, including map order.
func autoBytes(v any) []byte {
	b, _ := json.Marshal(v)
	return b
}

func autoHash(v any) string {
	h := sha256.Sum256(autoBytes(v))
	return hex.EncodeToString(h[:])
}

type autoSigned[T any] struct {
	Data      T                `json:"data"`
	Signature replicaSignature `json:"signature"`
}

func signAuto[T any](s *Store, data T) autoSigned[T] {
	return autoSigned[T]{data, ed25519.Sign(s.key, append([]byte(autoDomain), autoBytes(data)...))}
}

func (a autoSigned[T]) valid(id string) bool {
	key, err := hex.DecodeString(id)
	return err == nil && len(key) == ed25519.PublicKeySize &&
		ed25519.Verify(key, append([]byte(autoDomain), autoBytes(a.Data)...), a.Signature)
}

type autoScope struct {
	Executor     string                   `json:"executor"`
	ExecutorName string                   `json:"executorName"`
	Account      string                   `json:"account"`
	AccountLabel string                   `json:"accountLabel"`
	Generation   uint64                   `json:"generation"`
	Group        string                   `json:"group"`
	Computers    []string                 `json:"computers"`
	Viewers      []string                 `json:"viewers"`
	Enabled      bool                     `json:"enabled"`
	Lead         int                      `json:"leadMinutes"`
	Revoked      []autoSigned[autoPermit] `json:"revoked,omitempty"`
}

func validAutoIDs(ids []string) bool {
	for i, id := range ids {
		if !device.ValidID(id) || (i > 0 && ids[i-1] >= id) {
			return false
		}
	}
	return true
}

func (g autoScope) valid() bool {
	if !device.ValidID(g.Account) || !device.ValidID(g.Group) || g.Generation == 0 ||
		!autoLeadValid(g.Lead) || g.Generation > 1 && g.Enabled ||
		!device.ValidPairName(g.ExecutorName) || strings.Contains(g.ExecutorName, "@") || device.ValidID(strings.ToLower(g.ExecutorName)) ||
		!device.ValidPairName(g.AccountLabel) || (g.AccountLabel != "Codex" && !strings.Contains(g.AccountLabel, "***@")) ||
		len(g.Computers)+len(g.Revoked) > maxAutoComputers || len(g.Viewers) > maxAutoViewers ||
		g.Generation > uint64(maxAutoComputers+maxAutoViewers+1-len(g.Computers)-len(g.Viewers)) ||
		!validAutoIDs(g.Computers) || !validAutoIDs(g.Viewers) || !slices.Contains(g.Computers, g.Executor) {
		return false
	}
	for _, id := range g.Viewers {
		if slices.Contains(g.Computers, id) {
			return false
		}
	}
	return g.validRevocations()
}

// One signed head per writer per field. Clock indexes are the immutable,
// sorted computer list in the grant. A new grant starts a separate epoch.
type autoEdit struct {
	Scope  string   `json:"scope"`
	Event  string   `json:"event"`
	Origin string   `json:"origin"`
	Actor  string   `json:"actor"`
	Field  string   `json:"field"`
	Value  int      `json:"value"`
	Clock  []uint64 `json:"clock"`
}

type autoField map[string]autoSigned[autoEdit]

func (f autoField) clock(g autoScope) []uint64 {
	clock := make([]uint64, len(g.Computers))
	for i, id := range g.Computers {
		if head, ok := f[id]; ok {
			clock[i] = head.Data.Clock[i]
		}
	}
	return clock
}

func (f autoField) set(s *Store, g autoScope, actor, changeID, field string, value int) error {
	i := slices.Index(g.Computers, s.id)
	clock := f.clock(g)
	if clock[i] == math.MaxUint64 {
		return errAutoConflict
	}
	clock[i]++
	f[s.id] = signAuto(s, autoEdit{autoHash(g), autoHash(changeID), s.id, actor, field, value, clock})
	return nil
}

func covers(clock, prior []uint64) bool {
	for i, n := range prior {
		if clock[i] < n {
			return false
		}
	}
	return true
}

func (f autoField) valid(g autoScope, field string) bool {
	if f == nil || len(f) > len(g.Computers) {
		return false
	}
	scope := autoHash(g)
	for id, h := range f {
		v := h.Data
		i := slices.Index(g.Computers, id)
		if i < 0 || id != v.Origin || v.Scope != scope || v.Field != field || !device.ValidID(v.Event) ||
			v.Actor != id && !slices.Contains(g.Viewers, v.Actor) ||
			len(v.Clock) != len(g.Computers) || v.Clock[i] == 0 ||
			(field == autoEnable && v.Value != 0 && v.Value != 1) ||
			(field == autoLead && !autoLeadValid(v.Value)) || !h.valid(id) {
			return false
		}
	}

	// A relay cannot drop the signed evidence for a writer or introduce a
	// cycle by interleaving unrelated cuts of the same field.
	latest := f.clock(g)
	for id, h := range f {
		for i, n := range h.Data.Clock {
			if n > latest[i] {
				return false
			}
			if other := g.Computers[i]; other != id && n != 0 && n == latest[i] {
				seen := f[other].Data.Clock
				if !covers(h.Data.Clock, seen) || slices.Equal(h.Data.Clock, seen) {
					return false
				}
			}
		}
	}
	return true
}

func (f autoField) merge(g autoScope, local string, other autoField) error {
	latest := f.clock(g)
	for i, id := range g.Computers {
		h, ok := other[id]
		if !ok {
			continue
		}
		n := h.Data.Clock[i]
		switch {
		case n == latest[i]:
			if !slices.Equal(h.Signature, f[id].Signature) {
				return errAutoConflict
			}
		case n > latest[i]:
			// A future local signature indicates a restored or cloned node.
			if id == local || !covers(h.Data.Clock, f[id].Data.Clock) {
				return errAutoConflict
			}
			f[id] = h
		default:
			if !covers(f[id].Data.Clock, h.Data.Clock) {
				return errAutoConflict
			}
		}
	}
	return nil
}

func (f autoField) maximal(i int, id string) bool {
	h, ok := f[id]
	if !ok {
		return false
	}
	for other, p := range f {
		if id != other && p.Data.Clock[i] >= h.Data.Clock[i] {
			return false
		}
	}
	return true
}

type autoState struct {
	Grant   autoSigned[autoScope]  `json:"grant"`
	Permits []replicaSignature     `json:"permits"`
	Enabled autoField              `json:"enabled"`
	Lead    autoField              `json:"leadMinutes"`
	Check   *autoSigned[autoCheck] `json:"check,omitempty"`
}

func newAutoState(s *Store, g autoScope) autoState {
	a := autoState{Grant: signAuto(s, g), Enabled: autoField{}, Lead: autoField{}}
	for _, id := range g.Computers {
		a.Permits = append(a.Permits, signAuto(s, a.permit(id)).Signature)
	}
	return a
}

func decodeAutoState(body []byte) (*autoState, error) {
	var a autoState
	if len(body) > maxAutoState || decodeReplica(body, &a) != nil {
		return nil, errors.New("invalid Codex auto settings")
	}
	g := a.Grant.Data
	if !g.valid() || !a.Grant.valid(g.Executor) || !a.validPermits() ||
		!a.Enabled.valid(g, autoEnable) || !a.Lead.valid(g, autoLead) ||
		a.Check != nil && (!a.Check.valid(g.Executor) || !a.Check.Data.valid(g)) {
		return nil, errors.New("unverified Codex auto settings")
	}
	return &a, nil
}

// Optimistic writes and pre-consume checks cover the full signed history
// frontier, including losing writes.
func (f autoField) version(scope, field string) string {
	return autoHash([3]string{scope, field, autoHash(f)})
}

type autoSelection struct {
	Enabled        bool   `json:"enabled"`
	LeadMinutes    int    `json:"leadMinutes"`
	EnabledVersion string `json:"enabledVersion"`
	LeadVersion    string `json:"leadVersion"`
	writeEnabled   string
}

// A concurrent enable must neither win nor rename an outstanding disable.
// Include every concurrent disable, so one old acknowledgement cannot prove
// two independent closes. For time, break ties in public-key order.
func (a *autoState) effective() autoSelection {
	g := a.Grant.Data
	scope := autoHash(g)
	selection := autoSelection{Enabled: len(a.Enabled) > 0 || g.Enabled, LeadMinutes: g.Lead,
		writeEnabled: a.Enabled.version(scope, autoEnable), LeadVersion: a.Lead.version(scope, autoLead)}
	selection.EnabledVersion = selection.writeEnabled
	off := autoField{}
	found := false
	for i, id := range g.Computers {
		if a.Enabled.maximal(i, id) && a.Enabled[id].Data.Value == 0 {
			off[id] = a.Enabled[id]
		}
		if !found && a.Lead.maximal(i, id) {
			selection.LeadMinutes = a.Lead[id].Data.Value
			found = true
		}
	}
	if len(off) > 0 {
		selection.Enabled = false
		selection.EnabledVersion = off.version(scope, autoEnable)
	}
	return selection
}

func (a *autoState) merge(local string, other *autoState) error {
	g := a.Grant.Data
	if err := a.Enabled.merge(g, local, other.Enabled); err != nil {
		return err
	}
	if err := a.Lead.merge(g, local, other.Lead); err != nil {
		return err
	}
	if h := other.Check; h != nil {
		switch {
		case a.Check == nil || h.Data.Sequence > a.Check.Data.Sequence:
			if local == g.Executor {
				return errAutoConflict
			}
			a.Check = h
		case h.Data.Sequence == a.Check.Data.Sequence && !slices.Equal(h.Signature, a.Check.Signature):
			return errAutoConflict
		}
	}
	return nil
}
