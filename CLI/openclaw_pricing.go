package main

import "time"

func (s *Store) repriceOpenClaw(cat catalog) error {
	const key = "pricing.openclaw.retained"
	if s.setting(key, "") == cat.fingerprint {
		return nil
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	// Transcript retention can remove the source file while the ledger still
	// holds the request's original metering counts. Only fill missing amounts.
	rows, err := tx.Query(`SELECT file,id,model,input,output,hit,written FROM samples
		WHERE agent='openclaw' AND events=1 AND unknown_cost=1 AND cost=0`)
	if err != nil {
		return err
	}
	type update struct {
		file, id string
		cost     int64
	}
	var updates []update
	for rows.Next() {
		var row update
		var model string
		var counts Counts
		if err := rows.Scan(&row.file, &row.id, &model, &counts.Input, &counts.Output, &counts.CacheRead, &counts.CacheWrite); err != nil {
			rows.Close()
			return err
		}
		// Retained records can lack the timestamp needed to pick a time-of-day rate.
		price, ok := cat.modelPrice(model)
		if !ok || price.Tiered != nil {
			continue
		}
		if cost, ok := cat.estimate(model, time.Time{}, counts); ok {
			row.cost = cost
			updates = append(updates, row)
		}
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	if len(updates) > 0 {
		stmt, err := tx.Prepare("UPDATE samples SET cost=?,unknown_cost=0 WHERE file=? AND id=?")
		if err != nil {
			return err
		}
		defer stmt.Close()
		for _, row := range updates {
			if _, err := stmt.Exec(row.cost, row.file, row.id); err != nil {
				return err
			}
		}
		if _, err := tx.Exec("DELETE FROM local_aggregate WHERE id=1"); err != nil {
			return err
		}
	}
	if _, err := tx.Exec(`INSERT INTO settings(k,v) VALUES(?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v`, key, cat.fingerprint); err != nil {
		return err
	}
	return tx.Commit()
}
