package main

import (
	"cmp"
	"context"
	"errors"
	"math"
	"slices"
	"strconv"
	"strings"

	"github.com/luweiCN/token-meter/internal/device"
)

// One bounded scan across all origins, independent of the ledger cursors.
// Newer pages sort before older ones so an advancing origin cannot pin a scan.
const maxPageOffers = 8

type pageCursor struct {
	origin string
	span   [2]int64
}

func validPage(span [2]int64) bool {
	return span[0] > 0 && span[1] >= span[0] && span[1] < math.MaxInt64 && span[1]-span[0] < historyPage
}

func (p pageCursor) String() string {
	if p.origin == "" {
		return ""
	}
	return p.origin + "." + strconv.FormatInt(p.span[0], 10) + "." + strconv.FormatInt(p.span[1], 10)
}

func parsePageCursor(raw string) (pageCursor, error) {
	if raw == "" {
		return pageCursor{}, nil
	}
	var p pageCursor
	id, bounds, _ := strings.Cut(raw, ".")
	first, last, _ := strings.Cut(bounds, ".")
	p.origin = id
	p.span[0], _ = strconv.ParseInt(first, 10, 64)
	p.span[1], _ = strconv.ParseInt(last, 10, 64)
	if !device.ValidID(id) || !validPage(p.span) || p.String() != raw {
		return pageCursor{}, errors.New("invalid history page cursor")
	}
	return p, nil
}

func comparePages(a, b pageCursor) int {
	return cmp.Or(cmp.Compare(b.origin, a.origin), cmp.Compare(b.span[1], a.span[1]), cmp.Compare(b.span[0], a.span[0]))
}

func (p pageCursor) excludes(id string, span [2]int64) bool {
	return p.origin != "" && comparePages(pageCursor{id, span}, p) > 0
}

func (s *Store) listHistoryPages(ctx context.Context, versions map[string]meshVersion, cursor pageCursor) error {
	if cursor.origin == "" {
		cursor.origin = "~" // After every hexadecimal device ID.
	}
	rows, err := s.db.QueryContext(ctx, `SELECT origin,first_seq,last_seq FROM history_pages
		WHERE public=1 AND (origin,last_seq,first_seq)<(?,?,?)
		ORDER BY origin DESC,last_seq DESC,first_seq DESC LIMIT ?`,
		cursor.origin, cursor.span[1], cursor.span[0], maxPageOffers)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var p pageCursor
		if err = rows.Scan(&p.origin, &p.span[0], &p.span[1]); err != nil {
			return err
		}
		v := versions[p.origin]
		if p.span[1] > max(v.History, v.Tip) {
			continue // Became public after the inventory snapshot.
		}
		v.Pages = append(v.Pages, p.span)
		versions[p.origin] = v
	}
	return rows.Err()
}

// Limit comparisons to the first K distinct keys of the union. A missing
// key there cannot be an artefact of the other side's K-row limit.
func pageWindow(cursor pageCursor, local, remote map[string]meshVersion) (pageCursor, error) {
	var keys []pageCursor
	for _, inventory := range []map[string]meshVersion{local, remote} {
		n := 0
		for id, v := range inventory {
			n += len(v.Pages)
			if n > maxPageOffers {
				return pageCursor{}, errors.New("too many history page offers")
			}
			for i, span := range v.Pages {
				key := pageCursor{id, span}
				if !validPage(span) || cursor.origin != "" && comparePages(key, cursor) <= 0 ||
					i > 0 && comparePages(key, pageCursor{id, v.Pages[i-1]}) <= 0 {
					return pageCursor{}, errors.New("invalid history page offer")
				}
				keys = append(keys, key)
			}
		}
	}
	slices.SortFunc(keys, comparePages)
	keys = slices.Compact(keys)
	if len(keys) < maxPageOffers {
		return pageCursor{}, nil
	}
	return keys[maxPageOffers-1], nil
}

// A short inventory can omit some of the receiver's trusted intervals.
// Let each receiver identify the offers it can check in full, without
// asking the sender to infer that from the published ranges.
func (s *Store) requestPages(ctx context.Context, local, offers map[string]meshVersion, through pageCursor) error {
	for id, offered := range offers {
		v, exists := local[id]
		if !exists || id == s.id || v.Review != "" || offered.Review != "" || len(offered.Pages) == 0 {
			continue
		}
		for i, page := range offered.Pages {
			if through.excludes(id, page) {
				break
			}
			if page[1] > max(v.History, v.Applied) || slices.Contains(v.Pages, page) {
				continue
			}
			if page[1] > v.History {
				ok, err := s.canComparePage(ctx, id, page)
				if err != nil {
					return err
				}
				if !ok {
					continue
				}
			}
			v.Need |= 1 << i
		}
		local[id] = v
	}
	return nil
}

// At most two page lengths of distinct ends. Read only the metadata here.
// The writer compares the actual operations again before retaining the page.
func (s *Store) canComparePage(ctx context.Context, origin string, page [2]int64) (bool, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT last_seq,min(trusted_from) FROM history_pages
		WHERE origin=? AND last_seq BETWEEN ? AND ? AND trusted_from<=last_seq AND trusted_from<=?
		GROUP BY last_seq ORDER BY last_seq DESC`, origin, page[0], pageEnd(page[1]-1), page[1])
	if err != nil {
		return false, err
	}
	defer rows.Close()
	next := page[1]
	for rows.Next() {
		var last, first int64
		if err = rows.Scan(&last, &first); err != nil {
			return false, err
		}
		if last < next {
			break
		}
		next = min(next, first-1)
		if next < page[0] {
			return true, nil
		}
	}
	return false, rows.Err()
}
