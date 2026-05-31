package catalog

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// ReadManifest reads and parses an entry's game.json from dir without rewriting media
// paths or validating. Dir is set on the returned Entry. Used by tooling (gdctl).
func ReadManifest(dir string) (Entry, error) {
	raw, err := os.ReadFile(filepath.Join(dir, ManifestName))
	if err != nil {
		return Entry{}, err
	}
	var e Entry
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&e); err != nil {
		return Entry{}, fmt.Errorf("parse %s: %w", ManifestName, err)
	}
	e.Dir = dir
	return e, nil
}

// WriteManifest writes e back to e.Dir/game.json as indented JSON.
func WriteManifest(e Entry) error {
	if e.Dir == "" {
		return fmt.Errorf("entry has no Dir")
	}
	b, err := json.MarshalIndent(e, "", "  ")
	if err != nil {
		return err
	}
	b = append(b, '\n')
	return os.WriteFile(filepath.Join(e.Dir, ManifestName), b, 0o644)
}

// ArtifactPath returns the absolute path to an entry's artifact file.
func ArtifactPath(e Entry) string {
	return filepath.Join(e.Dir, filepath.FromSlash(e.Artifact.File))
}

// HashFile returns the lowercase-hex SHA-256 and size in bytes of the file at path.
func HashFile(path string) (sum string, size int64, err error) {
	f, err := os.Open(path)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, f)
	if err != nil {
		return "", 0, err
	}
	return hex.EncodeToString(h.Sum(nil)), n, nil
}
