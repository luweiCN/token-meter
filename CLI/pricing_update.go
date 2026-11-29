package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

const pricingSnapshotURL = "https://github.com/luweiCN/token-meter/releases/download/pricing-data/litellm-pricing-v2.json"

func refreshPrices(ctx context.Context, client *http.Client, home string) error {
	checksum, err := downloadPricing(ctx, client, pricingSnapshotURL+".sha256", 4096)
	if err != nil {
		return err
	}
	fields := strings.Fields(string(checksum))
	if len(fields) == 0 {
		return errors.New("missing pricing checksum")
	}
	var expected [sha256.Size]byte
	if len(fields[0]) != hex.EncodedLen(len(expected)) {
		return errors.New("invalid pricing checksum")
	}
	if _, err := hex.Decode(expected[:], []byte(fields[0])); err != nil {
		return errors.New("invalid pricing checksum")
	}
	path := pricingCachePath(home)
	if cached, err := os.ReadFile(path); err == nil && sha256.Sum256(cached) == expected {
		return nil
	}
	data, err := downloadPricing(ctx, client, pricingSnapshotURL, 10<<20)
	if err != nil {
		return err
	}
	if sha256.Sum256(data) != expected {
		return errors.New("pricing snapshot SHA-256 mismatch")
	}
	catalog, err := decodeCatalog(data)
	if err != nil {
		return err
	}
	if catalog.Source != "litellm" || len(catalog.Models) < 300 {
		return errors.New("incomplete pricing snapshot")
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	return atomicWrite(path, func(w io.Writer) error {
		_, err := w.Write(data)
		return err
	})
}

func downloadPricing(ctx context.Context, client *http.Client, url string, limit int64) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("pricing download HTTP %d", res.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, limit+1))
	if int64(len(data)) > limit {
		return nil, errors.New("pricing download exceeds size limit")
	}
	return data, err
}
