package main

import (
	"archive/tar"
	"archive/zip"
	"compress/gzip"
	"fmt"
	"io"
	"os"
	"path"
	"strings"

	"github.com/klauspost/compress/zstd"

	"github.com/shorty/game-distribution-app/server/internal/catalog"
)

// archiveFiles returns the set of regular-file paths (forward-slash, cleaned) contained in
// the archive. Supports zip, tar.gz and tar.zst.
func archiveFiles(archivePath, format string) (map[string]bool, error) {
	switch format {
	case "zip":
		return zipFiles(archivePath)
	case "tar.gz", "tar.zst":
		return tarFiles(archivePath, format)
	default:
		return nil, fmt.Errorf("unsupported format %q for entrypoint inspection", format)
	}
}

func zipFiles(p string) (map[string]bool, error) {
	zr, err := zip.OpenReader(p)
	if err != nil {
		return nil, err
	}
	defer zr.Close()
	out := map[string]bool{}
	for _, f := range zr.File {
		if f.FileInfo().IsDir() {
			continue
		}
		out[path.Clean(f.Name)] = true
	}
	return out, nil
}

func tarFiles(p, format string) (map[string]bool, error) {
	f, err := os.Open(p)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	var r io.Reader
	switch format {
	case "tar.gz":
		gz, err := gzip.NewReader(f)
		if err != nil {
			return nil, err
		}
		defer gz.Close()
		r = gz
	case "tar.zst":
		zd, err := zstd.NewReader(f)
		if err != nil {
			return nil, err
		}
		defer zd.Close()
		r = zd
	}

	tr := tar.NewReader(r)
	out := map[string]bool{}
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
		if h.Typeflag == tar.TypeReg {
			out[path.Clean(h.Name)] = true
		}
	}
	return out, nil
}

// entrypointProblems reports launch/setup paths that are not present in the artifact's file
// set, honoring install.stripTopLevelDir. Best-effort: macAppBundle is checked as a prefix.
func entrypointProblems(e catalog.Entry, files map[string]bool) []string {
	set := files
	if e.Install.StripTopLevelDir {
		set = stripTop(files)
	}

	var probs []string
	check := func(label string, p *catalog.Program) {
		if p == nil {
			return
		}
		if p.MacAppBundle != nil && *p.MacAppBundle != "" {
			if !hasPrefix(set, norm(*p.MacAppBundle)) {
				probs = append(probs, fmt.Sprintf("%s.macAppBundle %q not found in artifact", label, *p.MacAppBundle))
			}
			return
		}
		if p.Executable == "" {
			return
		}
		if !set[path.Clean(norm(p.Executable))] {
			probs = append(probs, fmt.Sprintf("%s.executable %q not found in artifact", label, p.Executable))
		}
	}
	check("launch", &e.Launch)
	check("setup", e.Setup)
	return probs
}

// stripTop drops the first path segment from every entry (mirrors stripTopLevelDir).
func stripTop(files map[string]bool) map[string]bool {
	out := map[string]bool{}
	for f := range files {
		if i := strings.IndexByte(f, '/'); i >= 0 {
			out[f[i+1:]] = true
		}
	}
	return out
}

func hasPrefix(files map[string]bool, prefix string) bool {
	prefix = strings.TrimSuffix(prefix, "/") + "/"
	for f := range files {
		if strings.HasPrefix(f, prefix) {
			return true
		}
	}
	return false
}

// norm converts a (possibly Windows-style) relative path to forward slashes.
func norm(p string) string { return strings.ReplaceAll(p, "\\", "/") }
