package main

import (
	"bytes"
	"slices"

	"github.com/luweiCN/token-meter/internal/device"
)

// The executor issues an independently signed authorization for each computer.
// A grant commitment covers the executor's signature, not guessable settings.
// An empty commitment is a withdrawal, valid only from its removal epoch on.
type autoPermit struct {
	Executor   string `json:"executor"`
	Group      string `json:"group"`
	Generation uint64 `json:"generation"`
	Subject    string `json:"subject"`
	Grant      string `json:"grant"`
}

func autoSubject(group, account, id string) string {
	return autoHash([3]string{group, account, id})
}

func (g autoScope) withdrawal(id string) autoPermit {
	return autoPermit{Executor: g.Executor, Group: g.Group, Generation: g.Generation, Subject: autoSubject(g.Group, g.Account, id)}
}

func (a *autoState) permit(id string) autoPermit {
	p := a.Grant.Data.withdrawal(id)
	p.Grant = autoHash(a.Grant.Signature)
	return p
}

func (a *autoState) validPermits() bool {
	g := a.Grant.Data
	if len(a.Permits) != len(g.Computers) {
		return false
	}
	for i, id := range g.Computers {
		p := autoSigned[autoPermit]{a.permit(id), a.Permits[i]}
		if !p.valid(g.Executor) {
			return false
		}
	}
	return true
}

func (g autoScope) validRevocations() bool {
	last := uint64(1)
	seen := make(map[string]bool)
	for _, id := range g.Computers {
		seen[autoSubject(g.Group, g.Account, id)] = true
	}
	for _, r := range g.Revoked {
		p := r.Data
		if p.Executor != g.Executor || p.Group != g.Group || p.Generation <= last || p.Generation > g.Generation ||
			p.Grant != "" || !device.ValidID(p.Subject) || seen[p.Subject] || !r.valid(g.Executor) {
			return false
		}
		seen[p.Subject] = true
		last = p.Generation
	}
	return true
}

func (g autoScope) narrows(old autoScope) bool {
	if g.Generation <= old.Generation || g.Group != old.Group || g.Executor != old.Executor ||
		g.Account != old.Account || g.AccountLabel != old.AccountLabel || g.ExecutorName != old.ExecutorName ||
		len(g.Computers)+len(g.Revoked) != len(old.Computers)+len(old.Revoked) ||
		g.Generation-old.Generation != uint64(len(old.Computers)+len(old.Viewers)-len(g.Computers)-len(g.Viewers)) {
		return false
	}
	for _, id := range g.Computers {
		if !slices.Contains(old.Computers, id) {
			return false
		}
	}
	for _, id := range g.Viewers {
		if !slices.Contains(old.Viewers, id) {
			return false
		}
	}
	for i, r := range old.Revoked {
		if !bytes.Equal(g.Revoked[i].Signature, r.Signature) {
			return false
		}
	}
	for _, r := range g.Revoked[len(old.Revoked):] {
		if r.Data.Generation <= old.Generation || !r.Data.forMember(old) {
			return false
		}
	}
	return true
}

func (p autoPermit) forMember(g autoScope) bool {
	return slices.ContainsFunc(g.Computers, func(id string) bool {
		return p.Subject == autoSubject(p.Group, g.Account, id)
	})
}

func (p autoPermit) sameRoot(q autoPermit) bool {
	return p.Executor == q.Executor && p.Group == q.Group
}

func (p autoPermit) conflicts(q autoPermit) bool {
	return !p.sameRoot(q) || p.Generation == q.Generation && p.Grant != q.Grant
}

// Only the two endpoint authorizations go in the header. Derive the sender's
// subject from the pinned TLS peer, so neither an account nor a roster travels.
type autoHello struct {
	To   autoSigned[autoPermit] `json:"to"`
	From replicaSignature       `json:"from,omitempty"`
}

// Preserve both endorsements of the original link, even after several hops.
// A single computer's self-authorization is not evidence of a second executor.
type autoEvidence struct {
	autoHello
	Sender string `json:"sender"`
}

func (w autoEvidence) valid(a *autoState) bool {
	g := a.Grant.Data
	p := w.To.Data
	if !p.conflicts(a.permit(g.Executor)) || !p.forMember(g) || !w.validPair(g, w.Sender) {
		return false
	}
	p.Subject = w.Sender
	return p.forMember(g)
}

func (a *autoState) hello(local, peer string) (autoHello, error) {
	g := a.Grant.Data
	if i := slices.Index(g.Computers, peer); i >= 0 {
		return autoHello{
			To:   autoSigned[autoPermit]{a.permit(peer), a.Permits[i]},
			From: a.Permits[slices.Index(g.Computers, local)],
		}, nil
	}
	for _, r := range g.Revoked {
		if r.Data.Subject == autoSubject(g.Group, g.Account, peer) {
			return autoHello{To: r}, nil
		}
	}
	return autoHello{}, errAutoDenied
}

func (h autoHello) valid(g autoScope, local, peer string) bool {
	p := h.To.Data
	if p.Subject != autoSubject(p.Group, g.Account, local) {
		return false
	}
	if p.Grant == "" {
		return len(h.From) == 0 && p.Group == g.Group && p.Executor == g.Executor &&
			local != g.Executor && p.Generation > g.Generation &&
			p.Generation-g.Generation < uint64(len(g.Computers)+len(g.Viewers)) && h.To.valid(g.Executor)
	}
	return h.validPair(g, autoSubject(p.Group, g.Account, peer))
}

func (h autoHello) validPair(g autoScope, from string) bool {
	p := h.To.Data
	if !device.ValidID(p.Group) || !device.ValidID(p.Grant) || p.Subject == from ||
		p.Generation == 0 || p.Generation >= maxAutoComputers+maxAutoViewers ||
		!slices.Contains(g.Computers, p.Executor) || !h.To.valid(p.Executor) {
		return false
	}
	p.Subject = from
	sender := autoSigned[autoPermit]{p, h.From}
	return sender.valid(p.Executor)
}
