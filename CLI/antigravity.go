package main

import (
	"cmp"
	"database/sql"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/luweiCN/token-meter/internal/protowire"
)

const antigravityAgent = "antigravity-cli"

var antigravitySessionDB = regexp.MustCompile(`^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}\.db$`)
var errAntigravityFormat = errors.New("unsupported Antigravity conversation format")

func antigravitySources(home string) ([]source, error) {
	gemini := filepath.Join(rootDir("GEMINI_CLI_HOME", home), ".gemini")
	var roots []string
	for _, dir := range []string{"antigravity-cli", "antigravity"} {
		roots = append(roots, filepath.Join(gemini, dir, "conversations"))
	}
	t3Roots, err := t3AntigravityConversationDirs(home)
	if err != nil {
		return nil, err
	}
	roots = append(roots, t3Roots...)
	orcaRoots, err := orcaAntigravityConversationDirs(home)
	if err != nil {
		return nil, err
	}
	roots = append(roots, orcaRoots...)

	var sources []source
	seenDirs := map[string]bool{}
	for _, root := range roots {
		canonical := filepath.Clean(root)
		if realRoot, err := filepath.EvalSymlinks(root); err == nil {
			canonical = realRoot
		} else if !os.IsNotExist(err) && !isNotDirErr(err) {
			return nil, err
		}
		if seenDirs[canonical] {
			continue
		}
		entries, err := os.ReadDir(root)
		if os.IsNotExist(err) || isNotDirErr(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		seenDirs[canonical] = true
		for _, entry := range entries {
			name := entry.Name()
			if entry.Type().IsRegular() && antigravitySessionDB.MatchString(name) {
				sources = append(sources, source{filepath.Join(root, name), antigravityAgent})
			}
		}
	}
	return sources, nil
}

type orcaAntigravityRoot struct {
	anchor string
	base   string
}

func orcaAntigravityRoots(home string) []orcaAntigravityRoot {
	return orcaAntigravityRootsForOS(home, runtime.GOOS)
}

func orcaAntigravityRootsForOS(home, goos string) []orcaAntigravityRoot {
	if home == "" {
		return nil
	}
	cleanHome := filepath.Clean(home)
	roots := []orcaAntigravityRoot{
		{anchor: cleanHome, base: filepath.Join(cleanHome, ".orca", "agy-sessions")},
	}
	appendUnique := func(candidate orcaAntigravityRoot) {
		if !slices.ContainsFunc(roots, func(existing orcaAntigravityRoot) bool {
			return samePath(existing.base, candidate.base)
		}) {
			roots = append(roots, candidate)
		}
	}
	switch goos {
	case "darwin":
		appSupport := filepath.Join(cleanHome, "Library", "Application Support")
		appendUnique(orcaAntigravityRoot{anchor: cleanHome, base: filepath.Join(appSupport, "orca", "agy-sessions")})
		appendUnique(orcaAntigravityRoot{anchor: cleanHome, base: filepath.Join(appSupport, "Orca", "agy-sessions")})
	case "windows":
		appendUnique(orcaScopedConfigRoot(cleanHome, "APPDATA", filepath.Join(cleanHome, "AppData", "Roaming")))
	default:
		appendUnique(orcaScopedConfigRoot(cleanHome, "XDG_CONFIG_HOME", filepath.Join(cleanHome, ".config")))
	}
	return roots
}

func orcaScopedConfigRoot(cleanHome, envName, fallback string) orcaAntigravityRoot {
	cfg, explicit := scopedEnvDir(cleanHome, envName, fallback)
	anchor := cleanHome
	if explicit {
		anchor = cfg
	}
	return orcaAntigravityRoot{anchor: anchor, base: filepath.Join(cfg, "orca", "agy-sessions")}
}

func scopedEnvDir(cleanHome, envName, fallback string) (string, bool) {
	dir := os.Getenv(envName)
	if !filepath.IsAbs(dir) {
		return fallback, false
	}
	dir = filepath.Clean(dir)
	if currentHome, err := os.UserHomeDir(); err == nil && sameDirOnDisk(cleanHome, currentHome) {
		return dir, true
	}
	absHome := cleanHome
	if !filepath.IsAbs(absHome) {
		if abs, err := filepath.Abs(absHome); err == nil {
			absHome = abs
		}
	}
	if isSubPath(absHome, dir) {
		return dir, true
	}
	if realHome, err := filepath.EvalSymlinks(absHome); err == nil {
		if realDir, err := filepath.EvalSymlinks(dir); err == nil && isSubPath(realHome, realDir) {
			return dir, true
		}
	}
	return fallback, false
}

func isSubPath(base, target string) bool {
	rel, err := filepath.Rel(base, target)
	return err == nil && filepath.IsLocal(rel)
}

func samePath(a, b string) bool {
	a, b = filepath.Clean(a), filepath.Clean(b)
	if runtime.GOOS == "windows" {
		return strings.EqualFold(a, b)
	}
	return a == b
}

func sameDirOnDisk(a, b string) bool {
	if samePath(a, b) {
		return true
	}
	sa, errA := os.Stat(a)
	sb, errB := os.Stat(b)
	return errA == nil && errB == nil && os.SameFile(sa, sb)
}

func isNotDirErr(err error) bool {
	return errors.Is(err, syscall.ENOTDIR)
}

// resolveLocalDir verifies that dir exists as a non-symlink directory whose
// canonical path stays within anchor, blocking symlink escapes at intermediate
// path components.
func resolveLocalDir(anchor, dir string) (realAnchor, realDir string, info os.FileInfo, ok bool, err error) {
	info, err = os.Lstat(dir)
	if os.IsNotExist(err) || isNotDirErr(err) {
		return "", "", nil, false, nil
	}
	if err != nil {
		return "", "", nil, false, err
	}
	if info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
		return "", "", nil, false, nil
	}
	realAnchor, err = filepath.EvalSymlinks(anchor)
	if os.IsNotExist(err) || isNotDirErr(err) {
		return "", "", nil, false, nil
	}
	if err != nil {
		return "", "", nil, false, err
	}
	realDir, err = filepath.EvalSymlinks(dir)
	if os.IsNotExist(err) || isNotDirErr(err) {
		return "", "", nil, false, nil
	}
	if err != nil {
		return "", "", nil, false, err
	}
	if !isSubPath(realAnchor, realDir) {
		return "", "", nil, false, nil
	}
	return realAnchor, realDir, info, true, nil
}

// orcaAntigravityConversationDirs probes only the fixed-depth Orca standalone
// Antigravity layout: <root>/<instance>/conversations/.
func orcaAntigravityConversationDirs(home string) ([]string, error) {
	var dirs []string
	var seenBases, seenConvs []os.FileInfo
	for _, root := range orcaAntigravityRoots(home) {
		_, realBase, baseInfo, ok, err := resolveLocalDir(root.anchor, root.base)
		if err != nil {
			return nil, err
		}
		if !ok || slices.ContainsFunc(seenBases, func(seen os.FileInfo) bool { return os.SameFile(seen, baseInfo) }) {
			continue
		}
		seenBases = append(seenBases, baseInfo)
		instances, err := os.ReadDir(root.base)
		if os.IsNotExist(err) || isNotDirErr(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		for _, instance := range instances {
			if !instance.Type().IsDir() {
				continue
			}
			convDir := filepath.Join(root.base, instance.Name(), "conversations")
			_, _, convInfo, ok, err := resolveLocalDir(realBase, convDir)
			if err != nil {
				return nil, err
			}
			if !ok || slices.ContainsFunc(seenConvs, func(seen os.FileInfo) bool { return os.SameFile(seen, convInfo) }) {
				continue
			}
			seenConvs = append(seenConvs, convInfo)
			dirs = append(dirs, convDir)
		}
	}
	return dirs, nil
}

type orcaResolvedRoot struct {
	base         string
	anchoredBase string
	realBase     string
	info         os.FileInfo
	ok           bool
}

type orcaSessionMatcher struct {
	roots []orcaResolvedRoot
	dirs  map[string]bool
	files map[string]bool
}

func newOrcaSessionMatcher(home string) *orcaSessionMatcher {
	rawRoots := orcaAntigravityRoots(home)
	roots := make([]orcaResolvedRoot, 0, len(rawRoots))
	for _, root := range rawRoots {
		realAnchor, realBase, info, ok, err := resolveLocalDir(root.anchor, root.base)
		if err != nil {
			continue
		}
		anchoredBase := root.base
		if ok {
			if rel, relErr := filepath.Rel(root.anchor, root.base); relErr == nil && filepath.IsLocal(rel) {
				anchoredBase = filepath.Join(realAnchor, rel)
			}
		} else if realA, aErr := filepath.EvalSymlinks(root.anchor); aErr == nil {
			if rel, relErr := filepath.Rel(root.anchor, root.base); relErr == nil && filepath.IsLocal(rel) {
				anchoredBase = filepath.Join(realA, rel)
			}
		}
		roots = append(roots, orcaResolvedRoot{
			base:         root.base,
			anchoredBase: anchoredBase,
			realBase:     realBase,
			info:         info,
			ok:           ok,
		})
	}
	return &orcaSessionMatcher{
		roots: roots,
		dirs:  map[string]bool{},
		files: map[string]bool{},
	}
}

func (m *orcaSessionMatcher) instanceDir(path string) (string, bool) {
	if m == nil || len(m.roots) == 0 || path == "" {
		return "", false
	}
	cleanPath := filepath.Clean(path)
	if !antigravitySessionDB.MatchString(filepath.Base(cleanPath)) {
		return "", false
	}
	convDir := filepath.Dir(cleanPath)
	if filepath.Base(convDir) != "conversations" {
		return "", false
	}
	instanceDir := filepath.Dir(convDir)
	instanceName := filepath.Base(instanceDir)
	if instanceName == "" || instanceName == "." || instanceName == ".." || instanceName == string(filepath.Separator) {
		return "", false
	}
	if matched, seen := m.files[cleanPath]; seen {
		if matched {
			return instanceDir, true
		}
		return "", false
	}
	matched := m.matchConvDir(convDir, instanceDir)
	if matched {
		if fileInfo, err := os.Lstat(cleanPath); err == nil && !fileInfo.Mode().IsRegular() {
			matched = false
		}
	}
	m.files[cleanPath] = matched
	if !matched {
		return "", false
	}
	return instanceDir, true
}

func (m *orcaSessionMatcher) matchConvDir(convDir, instanceDir string) bool {
	if matched, seen := m.dirs[convDir]; seen {
		return matched
	}
	matched := m.checkConvDir(convDir, instanceDir)
	m.dirs[convDir] = matched
	return matched
}

func (m *orcaSessionMatcher) checkConvDir(convDir, instanceDir string) bool {
	baseDir := filepath.Dir(instanceDir)
	for _, root := range m.roots {
		if root.ok {
			if !samePath(root.base, baseDir) && !samePath(root.anchoredBase, baseDir) && !samePath(root.realBase, baseDir) {
				continue
			}
			baseInfo, err := os.Lstat(baseDir)
			if err != nil || baseInfo.Mode()&os.ModeSymlink != 0 || !baseInfo.IsDir() || !os.SameFile(root.info, baseInfo) {
				continue
			}
			if instInfo, err := os.Lstat(instanceDir); err == nil && (instInfo.Mode()&os.ModeSymlink != 0 || !instInfo.IsDir()) {
				return false
			}
			if convInfo, err := os.Lstat(convDir); err == nil {
				if convInfo.Mode()&os.ModeSymlink != 0 || !convInfo.IsDir() {
					return false
				}
				if _, _, _, convOK, err := resolveLocalDir(root.realBase, convDir); err != nil || !convOK {
					return false
				}
			}
			return true
		}
		if _, err := os.Lstat(baseDir); err == nil {
			continue
		}
		if samePath(root.base, baseDir) || samePath(root.anchoredBase, baseDir) {
			return true
		}
	}
	return false
}

// orcaAntigravityInstanceDir reports whether path is a fixed-depth Orca
// standalone Antigravity session DB (<root>/<instance>/conversations/<uuid>.db)
// and returns the owning <root>/<instance> directory.
func orcaAntigravityInstanceDir(home, path string) (string, bool) {
	return newOrcaSessionMatcher(home).instanceDir(path)
}

// T3 Code launches `agy acp --gemini-dir ~/.t3/userdata/providers/antigravity/<profile> --app-data-dir antigravity-acp`,
// writing identical SQLite session DBs under `<profile>/<app-data-dir>/conversations/<uuid>.db`.
func t3AntigravityConversationDirs(home string) ([]string, error) {
	base := filepath.Join(home, ".t3", "userdata", "providers", "antigravity")
	profiles, err := os.ReadDir(base)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var dirs []string
	for _, profile := range profiles {
		if !profile.IsDir() {
			continue
		}
		profileDir := filepath.Join(base, profile.Name())
		children, err := os.ReadDir(profileDir)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		for _, child := range children {
			if !child.IsDir() {
				continue
			}
			childPath := filepath.Join(profileDir, child.Name())
			if child.Name() == "conversations" {
				dirs = append(dirs, childPath)
				continue
			}
			convDir := filepath.Join(childPath, "conversations")
			if info, err := os.Stat(convDir); err == nil && info.IsDir() {
				dirs = append(dirs, convDir)
			}
		}
	}
	return dirs, nil
}

func (c catalog) antigravityFile(path string, emit emitSample) error {
	db, err := readDB(path)
	if err != nil {
		return err
	}
	defer db.Close()
	// A response and its step timestamp must come from the same committed WAL view.
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	hasGenerations, err := tableExists(tx, "gen_metadata")
	if err != nil {
		return err
	}
	var present int
	if !hasGenerations {
		err := tx.QueryRow("SELECT 1 FROM sqlite_master WHERE type = 'table' LIMIT 1").Scan(&present)
		if errors.Is(err, sql.ErrNoRows) {
			return nil
		}
		return errors.Join(err, errAntigravityFormat)
	}
	if err := tx.QueryRow("SELECT 1 FROM gen_metadata LIMIT 1").Scan(&present); errors.Is(err, sql.ErrNoRows) {
		return nil
	} else if err != nil {
		return err
	}
	times, err := antigravityTimestamps(tx)
	if err != nil {
		return err
	}
	session := strings.TrimSuffix(filepath.Base(path), ".db")
	return antigravityMetadata(tx, "SELECT idx, data FROM gen_metadata WHERE data IS NOT NULL ORDER BY idx", 1,
		func(index int64, record protowire.Fields) error {
			chat, err := record.Message(1, 21)
			if err != nil {
				return err
			}
			usage, err := chat.Message(4, 11)
			if err != nil || usage == nil {
				return err
			}
			counts, err := antigravityCounts(usage)
			if err != nil || counts.tokens() == 0 {
				return err
			}
			response := usage.Text(11)
			observed := cmp.Or(times.responses[response], times.generations[index])
			if observed.IsZero() {
				generation, err := chat.Message(9, 4)
				if err != nil {
					return err
				}
				stamp, err := antigravityTimestamp(generation, 4)
				if err != nil {
					return err
				}
				observed = stamp
			}
			exactTime := !observed.IsZero()
			observed = cmp.Or(observed, times.created)
			if observed.IsZero() {
				return errAntigravityFormat
			}
			model := antigravityModel(chat.Text(19), chat.Text(21))
			if cost, ok := c.estimate(model, observed, counts); ok {
				counts.CostMicros = cost
			} else {
				counts.UnknownCost = 1
			}
			basis, identity := "response", response
			if identity == "" {
				basis, identity = "generation", strconv.FormatInt(index, 10)
			}
			return emit(sample{id: digest(antigravityAgent, session, basis, identity), day: day(observed), agent: antigravityAgent,
				model: model, at: observed, Counts: counts, agyExactTime: exactTime})
		})
}

type antigravityTimes struct {
	created     time.Time
	responses   map[string]time.Time
	generations map[int64]time.Time
}

func antigravityTimestamps(tx *sql.Tx) (antigravityTimes, error) {
	times := antigravityTimes{responses: map[string]time.Time{}, generations: map[int64]time.Time{}}
	if exists, err := tableExists(tx, "trajectory_metadata_blob"); err != nil {
		return times, err
	} else if exists {
		err := antigravityMetadata(tx, "SELECT 0, data FROM trajectory_metadata_blob WHERE id = 'main' AND data IS NOT NULL", 2,
			func(_ int64, record protowire.Fields) error {
				var err error
				times.created, err = antigravityTimestamp(record, 2)
				return err
			})
		if err != nil {
			return times, err
		}
	}
	exists, err := tableExists(tx, "steps")
	if err != nil || !exists {
		return times, err
	}
	// Step type 15 links the response timestamp to the generation by ID or index.
	err = antigravityMetadata(tx, "SELECT idx, metadata FROM steps WHERE step_type = 15 AND metadata IS NOT NULL ORDER BY idx", 20,
		func(_ int64, record protowire.Fields) error {
			stamp, err := antigravityTimestamp(record, 1)
			if err != nil || stamp.IsZero() {
				return err
			}
			usage, err := record.Message(9, 11)
			if err != nil {
				return err
			}
			if id := usage.Text(11); id != "" {
				times.responses[id] = stamp
			}
			ref, err := record.Message(20, 3)
			if err != nil || ref == nil {
				return err
			}
			index, err := antigravityCount(ref, 3)
			if err == nil {
				times.generations[index] = stamp
			}
			return err
		})
	return times, err
}

func antigravityMetadata(tx *sql.Tx, query string, lastTag uint64, use func(int64, protowire.Fields) error) error {
	rows, err := tx.Query(query)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var index int64
		var data []byte
		if err := rows.Scan(&index, &data); err != nil {
			return err
		}
		fields, err := protowire.Decode(data, lastTag)
		if err == nil {
			err = use(index, fields)
		}
		if err != nil {
			return fmt.Errorf("Antigravity metadata row %d: %w", index, err)
		}
	}
	return rows.Err()
}

func antigravityCount(fields protowire.Fields, tag uint64) (int64, error) {
	f, found := fields[tag]
	if found && (f.Type != protowire.Varint || f.Number > math.MaxUint32) {
		return 0, errAntigravityFormat
	}
	return int64(f.Number), nil
}

func antigravityTimestamp(fields protowire.Fields, tag uint64) (time.Time, error) {
	stamp, err := fields.Message(tag, 2)
	if err != nil {
		return time.Time{}, err
	}
	seconds, secErr := antigravityCount(stamp, 1)
	nanos, nanoErr := antigravityCount(stamp, 2)
	if seconds == 0 || nanos >= int64(time.Second) || secErr != nil || nanoErr != nil {
		return time.Time{}, errors.Join(secErr, nanoErr)
	}
	return time.Unix(seconds, nanos), nil
}

func antigravityCounts(usage protowire.Fields) (Counts, error) {
	var values [11]int64
	tags := []uint64{2, 3, 4, 5}
	_, hasOutput := usage[3]
	if !hasOutput {
		tags = append(tags, 9, 10)
	}
	for _, tag := range tags {
		value, err := antigravityCount(usage, tag)
		if err != nil {
			return Counts{}, err
		}
		values[tag] = value
	}
	return Counts{Input: values[2], Output: values[3] + values[9] + values[10], CacheWrite: values[4], CacheRead: values[5], Events: 1}, nil
}

func antigravityModel(id, label string) string {
	if open := strings.LastIndex(label, " ("); open >= 0 && strings.HasPrefix(label, "Gemini ") && strings.HasSuffix(label, ")") {
		model := strings.ReplaceAll(strings.ToLower(label[:open]), " ", "-")
		effort := strings.ToLower(label[open+2 : len(label)-1])
		if id == model+"-tiered-"+effort || id == model+"-n" {
			return model
		}
	}
	return cmp.Or(strings.ToLower(id[strings.LastIndexByte(id, '/')+1:]), "unknown")
}
