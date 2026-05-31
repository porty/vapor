package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestSlug(t *testing.T) {
	cases := map[string]string{
		"SuperTux":        "supertux",
		"  Hello World!  ": "hello-world",
		"Doom (1993)":     "doom-1993",
		"a---b":           "a-b",
		"0.6.3":           "0-6-3",
	}
	for in, want := range cases {
		if got := slug(in); got != want {
			t.Errorf("slug(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestPackTarZstRoundTrip(t *testing.T) {
	src := t.TempDir()
	mustWrite(t, filepath.Join(src, "bin", "game"), "#!/bin/sh\n")
	mustWrite(t, filepath.Join(src, "data", "level1.txt"), "level\n")

	dest := filepath.Join(t.TempDir(), "out.tar.zst")
	if err := packTarZst(src, dest); err != nil {
		t.Fatalf("packTarZst: %v", err)
	}

	// Reuse the validator's archive reader to confirm the layout (no wrapping dir).
	files, err := archiveFiles(dest, "tar.zst")
	if err != nil {
		t.Fatalf("archiveFiles: %v", err)
	}
	for _, want := range []string{"bin/game", "data/level1.txt"} {
		if !files[want] {
			t.Errorf("archive missing %q; got %v", want, files)
		}
	}
}

func mustWrite(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
}
