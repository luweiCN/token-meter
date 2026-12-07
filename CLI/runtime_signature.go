package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

func verifyRuntimeSignature(ctx context.Context, installed, candidate string) error {
	if runtime.GOOS != "darwin" || installed == candidate {
		return nil
	}
	if _, err := os.Stat(installed); errors.Is(err, os.ErrNotExist) {
		return nil
	} else if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/usr/bin/codesign", "--display", "--requirements", "-", installed).CombinedOutput()
	if err != nil {
		if strings.Contains(string(output), "code object is not signed at all") {
			return nil
		}
		return fmt.Errorf("read installed runtime signing requirement: %w", err)
	}
	for line := range strings.SplitSeq(string(output), "\n") {
		requirement, ok := strings.CutPrefix(strings.TrimPrefix(line, "# "), "designated => ")
		if !ok {
			continue
		}
		// An ad-hoc requirement identifies one build by hash. Legacy installations can adopt a signer.
		if strings.HasPrefix(requirement, "cdhash ") {
			return nil
		}
		cmd := exec.CommandContext(ctx, "/usr/bin/codesign", "--verify", "--strict", "--all-architectures", "-R", "="+requirement, candidate)
		if err := cmd.Run(); err != nil {
			return errors.New("replacement runtime does not match the installed code-signing identity")
		}
		return nil
	}
	return errors.New("installed runtime has no designated code-signing requirement")
}

func (s *Store) verifyRuntimeReplacement(ctx context.Context, active activeBuild, candidate string) error {
	launcher := filepath.Join(s.dir, "launcher", binaryName())
	if err := verifyRuntimeSignature(ctx, launcher, candidate); err != nil {
		return err
	}
	if active.Version == "" {
		return nil
	}
	return verifyRuntimeSignature(ctx, s.buildPath(active.Version), candidate)
}
