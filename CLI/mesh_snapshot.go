package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
)

// Snapshot arrays contain objects only. Count them before decoding into slices:
// a wire-size limit alone permits millions of empty objects or nulls.
func (s *Snapshot) UnmarshalJSON(data []byte) error {
	if err := checkSnapshotShape(data); err != nil {
		return err
	}
	type plain Snapshot
	return json.Unmarshal(data, (*plain)(s))
}

func checkSnapshotShape(data []byte) error {
	if len(data) > maxSnapshotBytes {
		return errors.New("oversized snapshot")
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	var field string
	var levels [5]struct {
		left  int
		array bool
	}
	// Also bound expansion relative to the wire. Even a minimal window
	// includes both id and label in released snapshots.
	depth, budget := 0, min(96<<20, 12*len(data))
	for {
		token, err := decoder.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		if depth > 0 && levels[depth-1].array && token != json.Delim(']') {
			if token != json.Delim('{') || levels[depth-1].left == 0 {
				return errors.New("invalid snapshot array")
			}
			levels[depth-1].left--
			// Budget for the largest element struct plus the decoded strings below.
			budget -= 160
		}
		switch value := token.(type) {
		case string:
			field = value
			if len(value) > 4096 {
				return errors.New("oversized snapshot field")
			}
			budget -= len(value)
		case json.Delim:
			if value == '}' || value == ']' {
				depth--
				continue
			}
			if depth == len(levels) {
				return errors.New("snapshot nested too deeply")
			}
			level := &levels[depth]
			depth++
			level.array = value == '['
			if level.array {
				switch field {
				case "buckets", "splits":
					level.left = 400000
				case "quotas", "windows":
					level.left = 4096
				case "activity":
					level.left = 3
				case "byProject", "byAgent", "dayBounds":
					level.left = 65536
				default:
					return errors.New("unknown snapshot array")
				}
			}
		}
		if budget < 0 {
			return errors.New("snapshot exceeds decoded size limit")
		}
	}
	return nil
}
