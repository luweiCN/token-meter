package main

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"math/rand/v2"
	"slices"
)

// Public intervals are usable in either direction. A witness interval can
// only be compared locally, until a whole independently signed page arrives.
func (v meshVersion) publicRanges() [][2]int64 {
	spans := slices.Clone(v.Ranges)
	if v.History > 0 {
		spans = append(spans, [2]int64{1, v.History})
	}
	return append(spans, v.Pages...)
}

func (v meshVersion) holds(seq int64) bool {
	return seq > 0 && v.availablePublic(seq-1) > seq-1
}

func (v meshVersion) availablePublic(after int64) int64 {
	if after < v.History {
		return v.History
	}
	for _, span := range v.Ranges {
		if span[0] <= after+1 && after < span[1] {
			return span[1]
		}
	}
	return after
}

func intersectRanges(left, right [][2]int64) [][2]int64 {
	var shared [][2]int64
	for _, a := range left {
		for _, b := range right {
			lo, hi := max(a[0], b[0]), min(a[1], b[1])
			if lo <= hi {
				shared = append(shared, [2]int64{lo, hi})
			}
		}
	}
	return shared
}

// Select the nearest shared operation, even when neither tip is shared.
func commonAnchor(shared [][2]int64, after int64) int64 {
	var seq int64
	for _, span := range shared {
		if span[0] <= after {
			seq = max(seq, min(after, span[1]))
		}
	}
	return seq
}

// Reserve slots for the latest public range, the receipt cursor and a
// rotating range. Omitted ranges can still be probed at an exact cursor.
func (s *Store) sparseEvidence(ctx context.Context, origin string, v *meshVersion, sample int64) error {
	rng := rand.New(rand.NewPCG(uint64(sample), uint64(v.Applied)))
	if v.More {
		chosen := slices.Clone(v.Ranges[:fixedHistoryRanges])
		for _, pivot := range []int64{v.Tip, v.Pending, 1 + sample%v.Tip} {
			for i := len(v.Ranges) - 1; i >= fixedHistoryRanges; i-- {
				span := v.Ranges[i]
				if span[0] <= pivot {
					if !slices.Contains(chosen, span) {
						chosen = append(chosen, span)
					}
					break
				}
			}
		}
		for _, span := range v.Ranges {
			if len(chosen) < maxHistoryRanges && !slices.Contains(chosen, span) {
				chosen = append(chosen, span)
			}
		}
		slices.SortFunc(chosen, func(a, b [2]int64) int { return cmp.Compare(a[0], b[0]) })
		v.Ranges = chosen
	}
	if len(v.Ranges) > 0 {
		span := v.Ranges[rng.IntN(len(v.Ranges))]
		v.Spot = span[0] + rng.Int64N(span[1]-span[0]+1)
		if v.Spot == v.Tip {
			v.SpotHash = v.TipHash
		} else {
			var err error
			if v.SpotHash, err = s.anchorHash(ctx, origin, v.Spot); err != nil {
				return err
			}
		}
	}
	// The only witness needed on an isolated route is the recorded
	// position. Keep public page offers in the shared catalogue rotation.
	if v.Review != "" {
		return nil
	}
	return s.witnessRanges(ctx, origin, v, rng)
}

func (s *Store) witnessRanges(ctx context.Context, origin string, v *meshVersion, rng *rand.Rand) error {
	// Derive witnesses from retained pages, never from the current repair
	// cutoff. Both a legacy write and candidate replacement can move it.
	var gaps [][2]int64
	before := func(pivot, ceiling int64) (int64, error) {
		var span [2]int64
		err := s.db.QueryRowContext(ctx, `SELECT trusted_from,last_seq FROM history_pages
			WHERE origin=? AND public<>1 AND trusted_from<=last_seq AND trusted_from<=? AND last_seq<=?
			ORDER BY last_seq DESC,trusted_from LIMIT 1`, origin, pivot, min(v.Applied, pageEnd(pivot-1))).Scan(&span[0], &span[1])
		if errors.Is(err, sql.ErrNoRows) {
			return 0, nil
		}
		if err != nil {
			return 0, err
		}
		span[1] = min(span[1], ceiling)
		missing, err := s.unpublished(ctx, origin, span)
		gaps = append(gaps, missing...)
		return span[0] - 1, err
	}
	end := v.Applied
	for i := 0; i < maxHistoryRanges && end > v.History; i++ {
		var err error
		if end, err = before(end, end); err != nil {
			return err
		}
	}
	if end > v.History {
		for _, pivot := range []int64{v.Pending, end - rng.Int64N(end-v.History)} {
			if pivot > v.History && pivot <= end {
				if _, err := before(pivot, end); err != nil {
					return err
				}
			}
		}
	}
	// Always include a comparable cursor. Rotate the remaining gaps even
	// if one mixed page contains many separate public islands.
	for _, gap := range gaps {
		if gap[0] <= v.Pending && v.Pending <= gap[1] || gap[1] == v.Applied {
			if !slices.Contains(v.Witnesses, gap) {
				v.Witnesses = append(v.Witnesses, gap)
			}
		}
	}
	rng.Shuffle(len(gaps), func(i, j int) { gaps[i], gaps[j] = gaps[j], gaps[i] })
	for _, gap := range gaps {
		if len(v.Witnesses) == maxHistoryRanges {
			break
		}
		if !slices.Contains(v.Witnesses, gap) {
			v.Witnesses = append(v.Witnesses, gap)
		}
	}
	return nil
}

// Subtract the real public ranges, including those omitted from the wire.
// The input is at most one signed page and the ranges are disjoint.
func (s *Store) unpublished(ctx context.Context, origin string, span [2]int64) ([][2]int64, error) {
	lo, hi := span[0], span[1]
	rows, err := s.db.QueryContext(ctx, `SELECT first_seq,last_seq FROM history_ranges
		WHERE origin=? AND tail=1 AND first_seq<=? ORDER BY first_seq DESC LIMIT ?`, origin, hi, historyPage+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var gaps [][2]int64
	for hi >= lo && rows.Next() {
		var first, last int64
		if err = rows.Scan(&first, &last); err != nil {
			return nil, err
		}
		if last < hi {
			gaps = append(gaps, [2]int64{max(lo, last+1), hi})
		}
		hi = first - 1
	}
	if hi >= lo {
		gaps = append(gaps, [2]int64{lo, hi})
	}
	return gaps, rows.Err()
}
