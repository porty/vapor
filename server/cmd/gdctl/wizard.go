package main

import (
	"archive/tar"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/charmbracelet/huh"
	"github.com/charmbracelet/x/term"
	"github.com/klauspost/compress/zstd"

	"github.com/shorty/game-distribution-app/server/internal/catalog"
)

// cmdWizard runs an interactive TUI that authors a complete entry in one pass: it collects
// title/version/os/arch, derives the id, packages a chosen game directory into a tar.zst
// artifact, records the executable's in-archive path, and writes (then validates) game.json.
//
// It is the friendlier counterpart to `gdctl new` + `gdctl add` + hand-editing the manifest.
func cmdWizard(args []string) error {
	fs := flag.NewFlagSet("wizard", flag.ContinueOnError)
	root := gamesRoot(fs)
	if err := fs.Parse(args); err != nil {
		return err
	}

	// --- metadata --------------------------------------------------------
	var title, version, osv, arch string
	meta := huh.NewForm(huh.NewGroup(
		huh.NewInput().Title("Title").Prompt("> ").
			Placeholder("SuperTux").Value(&title).Validate(required("title")),
		huh.NewInput().Title("Version").Prompt("> ").
			Placeholder("0.6.3").Value(&version).Validate(required("version")),
		huh.NewSelect[string]().Title("Operating system").
			Options(huh.NewOptions("windows", "macos", "linux")...).Value(&osv),
		huh.NewSelect[string]().Title("Architecture (Go GOARCH naming)").
			Options(huh.NewOptions("amd64", "arm64", "any")...).Value(&arch),
	))
	if err := runForm(meta); err != nil {
		return err
	}

	// --- identity (pre-filled, editable) ---------------------------------
	gameKey := slug(title)
	id := fmt.Sprintf("%s-%s-%s-%s", gameKey, slug(version), osv, arch)
	ident := huh.NewForm(huh.NewGroup(
		huh.NewInput().Title("Entry id").Prompt("> ").
			Description("lowercase, hyphenated; embeds os/arch (SPEC §10)").
			Value(&id).Validate(validID),
		huh.NewInput().Title("Game key").Prompt("> ").
			Description("groups OS variants of the same game; optional").
			Value(&gameKey),
	))
	if err := runForm(ident); err != nil {
		return err
	}

	dir := filepath.Join(*root, id)
	if _, err := os.Stat(dir); err == nil {
		return fmt.Errorf("%s already exists", dir)
	}

	// File-picker forms each fill the terminal so the browser has room to scroll.
	termH := terminalHeight()
	pickH := termH - 1
	if pickH < 10 {
		pickH = 10
	}

	// --- game directory --------------------------------------------------
	cwd, _ := os.Getwd()
	var gameDir string
	dirForm := huh.NewForm(huh.NewGroup(
		huh.NewFilePicker().Title("Game directory").
			Description("the unpacked game; its contents become the artifact").
			CurrentDirectory(cwd).DirAllowed(true).FileAllowed(false).
			Height(pickH).Value(&gameDir),
	)).WithHeight(termH)
	if err := runForm(dirForm); err != nil {
		return err
	}
	if info, err := os.Stat(gameDir); err != nil || !info.IsDir() {
		return fmt.Errorf("not a directory: %s", gameDir)
	}

	// --- executable (rooted at the chosen directory) ---------------------
	var execPath string
	exeForm := huh.NewForm(huh.NewGroup(
		huh.NewFilePicker().Title("Launch executable").
			Description("the binary to run, inside the game directory").
			CurrentDirectory(gameDir).DirAllowed(false).FileAllowed(true).
			Height(pickH).Value(&execPath).Validate(within(gameDir)),
	)).WithHeight(termH)
	if err := runForm(exeForm); err != nil {
		return err
	}

	// --- optional cover image --------------------------------------------
	var coverPath string
	coverForm := huh.NewForm(huh.NewGroup(
		huh.NewFilePicker().Title("Cover image (optional — press q to skip)").
			Description("PNG/JPEG, max 1920×1200").
			CurrentDirectory(cwd).DirAllowed(false).FileAllowed(true).
			Height(pickH).Value(&coverPath).Validate(optionalImage),
	)).WithHeight(termH)
	if err := runForm(coverForm); err != nil {
		return err
	}

	relExec, err := filepath.Rel(gameDir, execPath)
	if err != nil {
		return fmt.Errorf("executable not under game directory: %w", err)
	}

	// --- build artifact + manifest ---------------------------------------
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	artifactName := id + ".tar.zst"
	dest := filepath.Join(dir, artifactName)
	fmt.Printf("packaging %s → %s …\n", gameDir, artifactName)
	if err := packTarZst(gameDir, dest); err != nil {
		return err
	}
	sum, size, err := catalog.HashFile(dest)
	if err != nil {
		return err
	}

	e := catalog.Entry{
		ID:      id,
		GameKey: gameKey,
		Title:   title,
		Version: version,
		OS:      osv,
		Arch:    arch,
		Artifact: catalog.Artifact{
			Kind:      "archive", // raw tar.zst, no embedded game.json
			File:      artifactName,
			Format:    "tar.zst",
			SizeBytes: size,
			SHA256:    sum,
		},
		Install: catalog.Install{Strategy: "extract"},
		Launch:  catalog.Program{Executable: filepath.ToSlash(relExec)},
		Dir:     dir,
	}

	if coverPath != "" {
		mediaDir := filepath.Join(dir, "media")
		if err := os.MkdirAll(mediaDir, 0o755); err != nil {
			return err
		}
		base := filepath.Base(coverPath)
		if err := copyOrMove(coverPath, filepath.Join(mediaDir, base), false); err != nil {
			return err
		}
		e.CoverImage = "media/" + base
	}

	if err := catalog.WriteManifest(e); err != nil {
		return err
	}

	// --- report ----------------------------------------------------------
	fmt.Printf("\ncreated %s\n", filepath.Join(dir, catalog.ManifestName))
	fmt.Printf("  id        %s\n", id)
	fmt.Printf("  artifact  %s (%d bytes)\n", artifactName, size)
	fmt.Printf("  sha256    %s\n", sum)
	fmt.Printf("  launch    %s\n", e.Launch.Executable)
	if probs := validateEntry(dir, map[string]string{}); len(probs) > 0 {
		fmt.Printf("\nvalidate FAILED:\n")
		for _, p := range probs {
			fmt.Printf("  - %s\n", p)
		}
		return fmt.Errorf("%d validation problem(s)", len(probs))
	}
	fmt.Printf("\nvalidate ok. next: gdctl reload\n")
	return nil
}

// --- packaging -------------------------------------------------------------

// packTarZst writes the contents of srcDir (not the wrapping folder itself) into a tar.zst
// archive at dest. Because the wrapping folder is omitted, launch.executable is simply the
// path relative to srcDir and install.stripTopLevelDir stays false. File modes are preserved.
func packTarZst(srcDir, dest string) error {
	out, err := os.Create(dest)
	if err != nil {
		return err
	}
	zw, err := zstd.NewWriter(out)
	if err != nil {
		out.Close()
		return err
	}
	tw := tar.NewWriter(zw)

	walkErr := filepath.Walk(srcDir, func(p string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(srcDir, p)
		if err != nil {
			return err
		}
		if rel == "." {
			return nil // skip the root itself
		}
		var link string
		if info.Mode()&os.ModeSymlink != 0 {
			if link, err = os.Readlink(p); err != nil {
				return err
			}
		}
		h, err := tar.FileInfoHeader(info, link)
		if err != nil {
			return err
		}
		h.Name = filepath.ToSlash(rel)
		if info.IsDir() {
			h.Name += "/"
		}
		if err := tw.WriteHeader(h); err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			return nil
		}
		f, err := os.Open(p)
		if err != nil {
			return err
		}
		defer f.Close()
		_, err = io.Copy(tw, f)
		return err
	})

	// Close in order; surface the first error.
	cerr := tw.Close()
	if zerr := zw.Close(); cerr == nil {
		cerr = zerr
	}
	if oerr := out.Close(); cerr == nil {
		cerr = oerr
	}
	if walkErr != nil {
		os.Remove(dest)
		return walkErr
	}
	if cerr != nil {
		os.Remove(dest)
	}
	return cerr
}

// --- helpers ---------------------------------------------------------------

// terminalHeight returns the height (in rows) of the controlling terminal, or a sane
// fallback when stdout is not a TTY or the size can't be determined.
func terminalHeight() int {
	if _, h, err := term.GetSize(os.Stdout.Fd()); err == nil && h > 4 {
		return h
	}
	return 24
}

// runForm runs a huh form, treating a user abort (ctrl-c / esc) as a clean cancellation.
func runForm(f *huh.Form) error {
	if err := f.Run(); err != nil {
		if errors.Is(err, huh.ErrUserAborted) {
			return fmt.Errorf("cancelled")
		}
		return err
	}
	return nil
}

func required(field string) func(string) error {
	return func(s string) error {
		if strings.TrimSpace(s) == "" {
			return fmt.Errorf("%s is required", field)
		}
		return nil
	}
}

// validID rejects empty ids and ones containing path separators or whitespace.
func validID(s string) error {
	s = strings.TrimSpace(s)
	if s == "" {
		return fmt.Errorf("id is required")
	}
	if strings.ContainsAny(s, "/\\ \t") {
		return fmt.Errorf("id must not contain spaces or slashes")
	}
	return nil
}

// within validates that the picked path is a file beneath root.
func within(root string) func(string) error {
	return func(p string) error {
		rel, err := filepath.Rel(root, p)
		if err != nil || rel == "." || strings.HasPrefix(rel, "..") {
			return fmt.Errorf("must be inside %s", root)
		}
		return nil
	}
}

// optionalImage allows an empty selection, otherwise enforces the gdctl image rules.
func optionalImage(p string) error {
	if strings.TrimSpace(p) == "" {
		return nil
	}
	return validateImage(p)
}

// slug normalizes text into a lowercase hyphenated identifier segment.
func slug(s string) string {
	var b strings.Builder
	prevHyphen := false
	for _, r := range strings.ToLower(strings.TrimSpace(s)) {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			b.WriteRune(r)
			prevHyphen = false
		default:
			if !prevHyphen {
				b.WriteByte('-')
				prevHyphen = true
			}
		}
	}
	return strings.Trim(b.String(), "-")
}
