package account

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/mail"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"

	"github.com/aymanbagabas/go-pty"
)

const agyQueryTimeout = 8 * time.Second

func agyUsage(ctx context.Context, e Environment, executable string) (*agyObservation, error) {
	query, cancel := context.WithTimeout(ctx, agyQueryTimeout)
	defer cancel()
	cmd := agyQueryCommand(query, e, executable, "usage", "--json")
	stdout, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return nil, agyUnavailable
	}
	data, readErr := readLimited(stdout, agyPayloadLimit)
	if readErr != nil {
		_ = cmd.Process.Kill()
	}
	if err := cmd.Wait(); err != nil || readErr != nil {
		return nil, agyQueryError(string(data), errors.Is(query.Err(), context.DeadlineExceeded))
	}
	return parseAGYUsage(data, time.Now())
}

var agyStatusUnsupported = errors.New("Antigravity CLI 不支持登录状态查询")

// Only an explicit parser diagnostic permits the legacy credential path.
var agyUnsupportedLoginOption = regexp.MustCompile(`(?im)^[ \t]*(?:error:[ \t]*)?(?:` +
	`(?:unknown|unrecognized|unsupported) (?:flag|option|argument)s?[ \t]*:?[ \t]*["']?(?:--?status|status)|` +
	`flag provided but not defined:[ \t]*["']?-status|` +
	`(?:unknown|unrecognized|invalid) (?:sub)?command[ \t]*:?[ \t]*["']?login)["']?(?:[ \t\r]|$)`)

func agyLoginStatus(ctx context.Context, e Environment, executable string) (hash, email string, err error) {
	query, cancel := context.WithTimeout(ctx, agyQueryTimeout)
	defer cancel()
	cmd := agyQueryCommand(query, e, executable, "login", "--status")
	cmd.WaitDelay = time.Second
	var stdout, stderr agyLoginOutput
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err = cmd.Run()
	defer clear(stdout.data)
	defer clear(stderr.data)
	if query.Err() != nil {
		if ctx.Err() != nil {
			return "", "", ctx.Err()
		}
		return "", "", agyTimeout
	}
	if stdout.overflow || stderr.overflow {
		return "", "", agyIdentityUnknown
	}
	if err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			if agyUnsupportedLoginOption.Match(stderr.data) || agyUnsupportedLoginOption.Match(stdout.data) {
				return "", "", agyStatusUnsupported
			}
			if exit.ExitCode() == 1 {
				return "", "", agySignIn
			}
		}
		return "", "", agyIdentityUnknown
	}
	line := strings.TrimSuffix(strings.TrimSuffix(string(stdout.data), "\n"), "\r")
	email, ok := strings.CutPrefix(line, "Signed in as ")
	if !ok {
		return "", "", agyIdentityUnknown
	}
	email, ok = strings.CutSuffix(email, " (Google OAuth).")
	if !ok || strings.ContainsAny(email, "\r\n") {
		return "", "", agyIdentityUnknown
	}
	address, err := mail.ParseAddress(email)
	if err != nil || address.Name != "" || address.Address != email {
		return "", "", agyIdentityUnknown
	}
	hash, email = agyEmailIdentity(email)
	if hash == "" {
		return "", "", agyIdentityUnknown
	}
	return hash, email, nil
}

// Bound both streams without blocking the child or retaining unexpected output.
type agyLoginOutput struct {
	data     []byte
	overflow bool
}

func (out *agyLoginOutput) Write(p []byte) (int, error) {
	const limit = 8 << 10
	n := min(len(p), limit-len(out.data))
	out.data = append(out.data, p[:n]...)
	out.overflow = out.overflow || n < len(p)
	return len(p), nil
}

func parseAGYUsage(data []byte, now time.Time) (*agyObservation, error) {
	var result struct {
		Status  string `json:"status"`
		Command struct {
			Name string `json:"name"`
			Data struct {
				Groups []struct {
					Buckets []json.RawMessage `json:"buckets"`
				} `json:"groups"`
			} `json:"data"`
		} `json:"command"`
	}
	if json.Unmarshal(data, &result) != nil || result.Status != "SUCCESS" || result.Command.Name != "usage" {
		return nil, agyQueryError(string(data), false)
	}
	quota := map[string]json.RawMessage{}
	for _, group := range result.Command.Data.Groups {
		for _, raw := range group.Buckets {
			var bucket struct {
				ID string `json:"id"`
			}
			if json.Unmarshal(raw, &bucket) == nil && bucket.ID != "" {
				quota[bucket.ID] = raw
			}
		}
	}
	buckets := agyBuckets(quota, now)
	if len(buckets) == 0 {
		return nil, agyUnavailable
	}
	return &agyObservation{ObservedAt: now.UTC(), Buckets: buckets}, nil
}

// Without an identified terminal (e.g. under launchd), AGY waits for a DEC
// secondary device-attributes reply before reading the keyring or publishing
// quota. Answer only DA2, never input at an interactive prompt.
func agyDrainTerminal(terminal io.ReadWriter) {
	var block [4096]byte
	state := 0
	for {
		n, err := terminal.Read(block[:])
		for _, b := range block[:n] {
			switch {
			case b == '\x1b':
				state = 1
			case state == 1 && b == '[':
				state = 2
			case state == 2 && b == '>':
				state = 3
			case state == 3 && b == '0':
				state = 4
			case (state == 3 || state == 4) && b == 'c':
				state = 0
				if _, writeErr := io.WriteString(terminal, "\x1b[>0;0;0c"); writeErr != nil {
					return
				}
			default:
				state = 0
			}
		}
		if err != nil {
			return
		}
	}
}

// AGY publishes quota and login information through its status-line callback.
func agyBackground(ctx context.Context, e Environment, executable, helper string, timeout time.Duration) (*agyObservation, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	dir, err := os.MkdirTemp("", "tokenmeter-agy-*")
	if err != nil {
		return nil, agyUnavailable
	}
	defer os.RemoveAll(dir)
	output := filepath.Join(dir, "quota.json")
	logPath := filepath.Join(dir, "agy.log")
	command, err := agyCommand(helper, "antigravity-capture", "--observe")
	if err != nil {
		return nil, err
	}
	settings, _ := json.Marshal(map[string]any{"statusLine": map[string]any{"type": "command", "command": command, "enabled": true, "stack_with_default": false}})
	executable, args := agyNonInteractive(executable, "--log-file", logPath, "--settings", string(settings))
	terminal, err := pty.New()
	if err != nil {
		return nil, agyUnavailable
	}
	defer terminal.Close()
	if err = terminal.Resize(80, 24); err != nil {
		return nil, agyUnavailable
	}
	proc := terminal.Command(executable, args...)
	proc.Dir = e.Home
	proc.Env = agyEnvironment(e, map[string]string{"TERM": "xterm-256color", agyObservationEnv: output})
	if err = proc.Start(); err != nil {
		return nil, agyUnavailable
	}
	// Keeping a parent-side slave descriptor open prevents EOF on the master
	// after the CLI exits. ConPTY supplies separate pipes and closes them itself.
	if unixTTY, ok := terminal.(pty.UnixPty); ok {
		_ = unixTTY.Slave().Close()
	}
	stop, err := agyControlProcess(proc.Process)
	if err != nil {
		_ = proc.Process.Kill()
		_ = proc.Wait()
		return nil, agyUnavailable
	}
	done := make(chan struct{})
	go func() { _ = proc.Wait(); close(done) }()
	go agyDrainTerminal(terminal)
	defer func() {
		select {
		case <-done:
			stop(true)
		default:
			stop(false)
			<-done
		}
	}()
	query, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	tick := time.NewTicker(75 * time.Millisecond)
	defer tick.Stop()
	read := func() *agyObservation {
		var observed agyStatusTransfer
		if agyReadJSON(output, &observed, agyStoredLimit) == nil && !observed.ObservedAt.IsZero() {
			observed.email, observed.planTier = observed.Email, observed.PlanTier
			return &observed.agyObservation
		}
		return nil
	}
	finish := func(timedOut bool) (*agyObservation, error) {
		if result := read(); result != nil {
			if result.Authenticating {
				return nil, agySignIn
			}
			return result, nil
		}
		return nil, agyDiagnostic(logPath, timedOut)
	}
	var firstQuota time.Time
	for {
		select {
		case <-query.Done():
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			return finish(errors.Is(query.Err(), context.DeadlineExceeded))
		case <-done:
			return finish(false)
		case <-tick.C:
			if result := read(); result != nil && len(result.Buckets) > 0 {
				if firstQuota.IsZero() {
					firstQuota = time.Now()
				}
				// AGY can report the plan one callback after the first quota data.
				if (result.LoginHash != "" && result.planTier != "") || time.Since(firstQuota) >= time.Second {
					return result, nil
				}
			}
		}
	}
}

func agyQueryCommand(ctx context.Context, e Environment, executable string, args ...string) *exec.Cmd {
	// A one-shot query can report its own startup authentication to the user's status line.
	args = append([]string{"--settings", `{"statusLine":{"enabled":false}}`}, args...)
	path, args := agyNonInteractive(executable, args...)
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Dir = e.Home
	// Keep one-shot queries on the same profile as the local credential read.
	cmd.Env = agyEnvironment(e, map[string]string{"GEMINI_CLI_HOME": e.Home})
	return cmd
}

func agyNonInteractive(executable string, args ...string) (string, []string) {
	if runtime.GOOS == "darwin" {
		return "/usr/bin/sandbox-exec", append([]string{"-p", `(version 1)(allow default)(deny lsopen)(deny process-exec (literal "/usr/bin/open"))`, executable}, args...)
	}
	return executable, args
}

func agyEnvironment(e Environment, overrides map[string]string) []string {
	// Remote OAuth avoids opening the browser. SSH markers, however, can
	// cause AGY to ignore the local keyring even for an already signed-in user.
	env := map[string]string{
		"HOME": e.Home, "PATH": e.SearchPath(),
		"ANTIGRAVITY_REMOTE_OOB_AUTH": "true", "DISPLAY": "", "WAYLAND_DISPLAY": "",
	}
	if runtime.GOOS == "windows" {
		env["USERPROFILE"] = e.Home
		env["BROWSER"] = filepath.Join(os.Getenv("SystemRoot"), "System32", "where.exe")
	} else {
		env["BROWSER"] = "/bin/false"
	}
	for key, value := range overrides {
		env[key] = value
	}
	// ConPTY accepts the first spelling of each key, case-insensitively.
	var result []string
	for _, v := range os.Environ() {
		name, _, _ := strings.Cut(v, "=")
		name = strings.ToUpper(name)
		switch name {
		case "SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY":
			continue
		}
		if _, ok := env[name]; !ok {
			result = append(result, v)
		}
	}
	for key, val := range env {
		result = append(result, key+"="+val)
	}
	return result
}
