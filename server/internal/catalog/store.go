package catalog

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

// ManifestName is the per-entry manifest filename.
const ManifestName = "game.json"

// ReloadResult summarizes a catalog (re)scan.
type ReloadResult struct {
	EntryCount int      `json:"entryCount"`
	Deep       bool     `json:"deep"`
	Errors     []string `json:"errors"`
}

// Store is a concurrency-safe in-memory catalog backed by a games directory.
type Store struct {
	root string

	mu      sync.RWMutex
	entries []Entry
	byID    map[string]Entry
}

// New returns a Store rooted at the given games directory. Call Reload to populate it.
func New(root string) *Store {
	return &Store{root: root, byID: map[string]Entry{}}
}

// Reload rescans the games directory. When deep is true it additionally verifies each
// artifact's SHA-256 against the manifest. Per-entry problems are collected in the
// returned Errors slice; a broken entry is skipped rather than failing the whole reload.
func (s *Store) Reload(deep bool) (ReloadResult, error) {
	res := ReloadResult{Deep: deep, Errors: []string{}}

	dirEntries, err := os.ReadDir(s.root)
	if err != nil {
		return res, fmt.Errorf("read games root %q: %w", s.root, err)
	}

	var entries []Entry
	byID := map[string]Entry{}

	for _, de := range dirEntries {
		if !de.IsDir() {
			continue
		}
		dir := filepath.Join(s.root, de.Name())
		manifest := filepath.Join(dir, ManifestName)
		if _, err := os.Stat(manifest); err != nil {
			continue // not a game folder
		}

		e, err := loadEntry(dir, manifest)
		if err != nil {
			res.Errors = append(res.Errors, fmt.Sprintf("%s: %v", de.Name(), err))
			continue
		}
		if _, dup := byID[e.ID]; dup {
			res.Errors = append(res.Errors, fmt.Sprintf("%s: duplicate id %q", de.Name(), e.ID))
			continue
		}
		if deep {
			if err := verifyArtifact(e); err != nil {
				res.Errors = append(res.Errors, fmt.Sprintf("%s: %v", e.ID, err))
				continue
			}
		}

		entries = append(entries, e)
		byID[e.ID] = e
	}

	sort.Slice(entries, func(i, j int) bool { return entries[i].ID < entries[j].ID })
	res.EntryCount = len(entries)

	s.mu.Lock()
	s.entries = entries
	s.byID = byID
	s.mu.Unlock()

	return res, nil
}

// All returns a snapshot of all entries.
func (s *Store) All() []Entry {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]Entry, len(s.entries))
	copy(out, s.entries)
	return out
}

// Get returns the entry with the given id.
func (s *Store) Get(id string) (Entry, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	e, ok := s.byID[id]
	return e, ok
}

// Filter returns entries matching the (all optional) criteria. Empty args match anything.
func (s *Store) Filter(osFilter, archFilter, q, category string) []Entry {
	q = strings.ToLower(strings.TrimSpace(q))
	var out []Entry
	for _, e := range s.All() {
		if osFilter != "" && e.OS != osFilter {
			continue
		}
		if archFilter != "" && e.Arch != archFilter {
			continue
		}
		if category != "" && !contains(e.Categories, category) {
			continue
		}
		if q != "" && !matchesText(e, q) {
			continue
		}
		out = append(out, e)
	}
	return out
}

// loadEntry reads and validates a single manifest, rewriting media paths so they are
// servable via GET /media/{path}.
func loadEntry(dir, manifest string) (Entry, error) {
	raw, err := os.ReadFile(manifest)
	if err != nil {
		return Entry{}, err
	}
	var e Entry
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&e); err != nil {
		return Entry{}, fmt.Errorf("parse %s: %w", ManifestName, err)
	}
	if err := Validate(e); err != nil {
		return Entry{}, err
	}
	e.Dir = dir

	// Rewrite folder-relative media paths into /media/{path} space: "<id>/<relpath>".
	if e.CoverImage != "" {
		e.CoverImage = path.Join(e.ID, e.CoverImage)
	}
	for i, ss := range e.Screenshots {
		e.Screenshots[i] = path.Join(e.ID, ss)
	}
	return e, nil
}

// Validate checks the minimal required-field/enum constraints. It mirrors game.schema.json
// but is intentionally lightweight (no full JSON Schema engine in the skeleton).
func Validate(e Entry) error {
	switch {
	case e.ID == "":
		return fmt.Errorf("missing id")
	case e.Title == "":
		return fmt.Errorf("missing title")
	case e.Version == "":
		return fmt.Errorf("missing version")
	case !oneOf(e.OS, "windows", "macos", "linux"):
		return fmt.Errorf("invalid os %q", e.OS)
	case !oneOf(e.Arch, "amd64", "arm64", "any"):
		return fmt.Errorf("invalid arch %q", e.Arch)
	case !oneOf(e.Artifact.Kind, "package", "archive"):
		return fmt.Errorf("invalid artifact.kind %q", e.Artifact.Kind)
	case e.Artifact.File == "":
		return fmt.Errorf("missing artifact.file")
	case !oneOf(e.Artifact.Format, "zip", "tar.gz", "tar.zst"):
		return fmt.Errorf("invalid artifact.format %q", e.Artifact.Format)
	case len(e.Artifact.SHA256) != 64:
		return fmt.Errorf("artifact.sha256 must be 64 hex chars")
	case e.Install.Strategy != "extract":
		return fmt.Errorf("invalid install.strategy %q (only \"extract\")", e.Install.Strategy)
	case e.Launch.Executable == "":
		return fmt.Errorf("missing launch.executable")
	}
	return nil
}

// verifyArtifact recomputes the artifact's SHA-256 and compares it to the manifest.
func verifyArtifact(e Entry) error {
	got, _, err := HashFile(ArtifactPath(e))
	if err != nil {
		return fmt.Errorf("hash artifact: %w", err)
	}
	if !strings.EqualFold(got, e.Artifact.SHA256) {
		return fmt.Errorf("sha256 mismatch: manifest=%s actual=%s", e.Artifact.SHA256, got)
	}
	return nil
}

func matchesText(e Entry, q string) bool {
	return strings.Contains(strings.ToLower(e.Title), q) ||
		strings.Contains(strings.ToLower(e.Summary), q) ||
		strings.Contains(strings.ToLower(e.Description), q)
}

func contains(ss []string, want string) bool {
	for _, s := range ss {
		if s == want {
			return true
		}
	}
	return false
}

func oneOf(v string, allowed ...string) bool { return contains(allowed, v) }
