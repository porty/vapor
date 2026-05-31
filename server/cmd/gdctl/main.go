// Command gdctl is the operator-side publishing CLI for the game-distribution server.
// It authors and validates game.json entries under a games directory (see SPEC.md §12).
//
// Subcommands:
//
//	gdctl wizard    (interactive TUI: prompts + packages a game dir into an entry)
//	gdctl new       --game-key K --title T --version V --os OS --arch ARCH [--id ID]
//	gdctl add       <archive> --id ID [--move] [--kind package|archive]
//	gdctl media     <image>   --id ID [--cover | --screenshot]
//	gdctl checksum  <id>
//	gdctl validate  [<id>]
//	gdctl reload    [--deep] [--server URL] [--admin-token TOKEN]
package main

import (
	"flag"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/shorty/game-distribution-app/server/internal/catalog"
)

const (
	maxImageWidth  = 1920
	maxImageHeight = 1200
)

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}
	cmd, args := os.Args[1], os.Args[2:]

	var err error
	switch cmd {
	case "wizard":
		err = cmdWizard(args)
	case "new":
		err = cmdNew(args)
	case "add":
		err = cmdAdd(args)
	case "media":
		err = cmdMedia(args)
	case "checksum":
		err = cmdChecksum(args)
	case "validate":
		err = cmdValidate(args)
	case "reload":
		err = cmdReload(args)
	case "help", "-h", "--help":
		usage()
		return
	default:
		fmt.Fprintf(os.Stderr, "gdctl: unknown command %q\n\n", cmd)
		usage()
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "gdctl %s: %v\n", cmd, err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprint(os.Stderr, `gdctl - publish game.json entries

usage:
  gdctl wizard    (interactive: prompts, packages a game dir, writes + validates game.json)
  gdctl new       --game-key K --title T --version V --os OS --arch ARCH [--id ID]
  gdctl add       <archive> --id ID [--move] [--kind package|archive]
  gdctl media     <image>   --id ID [--cover|--screenshot]
  gdctl checksum  <id>
  gdctl validate  [<id>]
  gdctl reload    [--deep]

common flags: --games-root (env GDS_GAMES_ROOT, default ./games)
`)
}

// --- new -------------------------------------------------------------------

func cmdNew(args []string) error {
	fs := flag.NewFlagSet("new", flag.ContinueOnError)
	root := gamesRoot(fs)
	gameKey := fs.String("game-key", "", "game key, e.g. supertux (required)")
	title := fs.String("title", "", "display title (required)")
	version := fs.String("version", "", "version string (required)")
	osv := fs.String("os", "", "windows|macos|linux (required)")
	arch := fs.String("arch", "", "amd64|arm64|any (required)")
	id := fs.String("id", "", "entry id (default <game-key>-<version>-<os>-<arch>)")
	summary := fs.String("summary", "", "short summary")
	desc := fs.String("description", "", "longer description")
	kind := fs.String("kind", "package", "artifact kind: package|archive")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *gameKey == "" || *title == "" || *version == "" || *osv == "" || *arch == "" {
		return fmt.Errorf("--game-key, --title, --version, --os and --arch are required")
	}
	if *id == "" {
		*id = fmt.Sprintf("%s-%s-%s-%s", *gameKey, *version, *osv, *arch)
	}

	dir := filepath.Join(*root, *id)
	if _, err := os.Stat(dir); err == nil {
		return fmt.Errorf("%s already exists", dir)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}

	e := catalog.Entry{
		ID:          *id,
		GameKey:     *gameKey,
		Title:       *title,
		Version:     *version,
		OS:          *osv,
		Arch:        *arch,
		Summary:     *summary,
		Description: *desc,
		Artifact:    catalog.Artifact{Kind: *kind},
		Install:     catalog.Install{Strategy: "extract"},
		Launch:      catalog.Program{Executable: "REPLACE_ME"},
		Dir:         dir,
	}
	if err := catalog.WriteManifest(e); err != nil {
		return err
	}
	fmt.Printf("created %s\n", filepath.Join(dir, catalog.ManifestName))
	fmt.Printf("next: gdctl add <archive> --id %s   (fills artifact)\n", *id)
	fmt.Printf("      edit launch.executable, then: gdctl validate %s\n", *id)
	return nil
}

// --- add -------------------------------------------------------------------

func cmdAdd(args []string) error {
	fs := flag.NewFlagSet("add", flag.ContinueOnError)
	root := gamesRoot(fs)
	id := fs.String("id", "", "target entry id (required)")
	move := fs.Bool("move", false, "move the archive instead of copying")
	kind := fs.String("kind", "", "override artifact kind: package|archive")
	archive, rest := splitLeadingPositional(args)
	if err := fs.Parse(rest); err != nil {
		return err
	}
	if archive == "" {
		archive = fs.Arg(0)
	}
	if archive == "" || *id == "" {
		return fmt.Errorf("usage: gdctl add <archive> --id ID")
	}
	format, err := detectFormat(archive)
	if err != nil {
		return err
	}

	dir := filepath.Join(*root, *id)
	e, err := catalog.ReadManifest(dir)
	if err != nil {
		return err
	}

	base := filepath.Base(archive)
	dest := filepath.Join(dir, base)
	if err := copyOrMove(archive, dest, *move); err != nil {
		return err
	}

	sum, size, err := catalog.HashFile(dest)
	if err != nil {
		return err
	}
	e.Artifact.File = base
	e.Artifact.Format = format
	e.Artifact.SizeBytes = size
	e.Artifact.SHA256 = sum
	switch {
	case *kind != "":
		e.Artifact.Kind = *kind
	case e.Artifact.Kind == "":
		e.Artifact.Kind = "package"
	}
	if err := catalog.WriteManifest(e); err != nil {
		return err
	}
	fmt.Printf("artifact %s (%s, %d bytes)\n  sha256 %s\n", base, format, size, sum)
	return nil
}

// --- media -----------------------------------------------------------------

func cmdMedia(args []string) error {
	fs := flag.NewFlagSet("media", flag.ContinueOnError)
	root := gamesRoot(fs)
	id := fs.String("id", "", "target entry id (required)")
	cover := fs.Bool("cover", false, "set as cover image (default)")
	screenshot := fs.Bool("screenshot", false, "append as a screenshot")
	img, rest := splitLeadingPositional(args)
	if err := fs.Parse(rest); err != nil {
		return err
	}
	if img == "" {
		img = fs.Arg(0)
	}
	if img == "" || *id == "" {
		return fmt.Errorf("usage: gdctl media <image> --id ID [--cover|--screenshot]")
	}
	if !*cover && !*screenshot {
		*cover = true
	}
	if err := validateImage(img); err != nil {
		return err
	}

	dir := filepath.Join(*root, *id)
	e, err := catalog.ReadManifest(dir)
	if err != nil {
		return err
	}
	mediaDir := filepath.Join(dir, "media")
	if err := os.MkdirAll(mediaDir, 0o755); err != nil {
		return err
	}
	base := filepath.Base(img)
	if err := copyOrMove(img, filepath.Join(mediaDir, base), false); err != nil {
		return err
	}

	rel := "media/" + base
	if *cover {
		e.CoverImage = rel
	} else {
		e.Screenshots = append(e.Screenshots, rel)
	}
	if err := catalog.WriteManifest(e); err != nil {
		return err
	}
	fmt.Printf("added media %s\n", rel)
	return nil
}

// validateImage enforces JPEG/PNG only and a max of 1920x1200.
func validateImage(p string) error {
	f, err := os.Open(p)
	if err != nil {
		return err
	}
	defer f.Close()
	cfg, format, err := image.DecodeConfig(f)
	if err != nil {
		return fmt.Errorf("not a decodable image: %w", err)
	}
	if format != "png" && format != "jpeg" {
		return fmt.Errorf("unsupported image format %q (jpeg or png only)", format)
	}
	if cfg.Width > maxImageWidth || cfg.Height > maxImageHeight {
		return fmt.Errorf("image %dx%d exceeds max %dx%d", cfg.Width, cfg.Height, maxImageWidth, maxImageHeight)
	}
	return nil
}

// --- checksum --------------------------------------------------------------

func cmdChecksum(args []string) error {
	fs := flag.NewFlagSet("checksum", flag.ContinueOnError)
	root := gamesRoot(fs)
	id, rest := splitLeadingPositional(args)
	if err := fs.Parse(rest); err != nil {
		return err
	}
	if id == "" {
		id = fs.Arg(0)
	}
	if id == "" {
		return fmt.Errorf("usage: gdctl checksum <id>")
	}
	dir := filepath.Join(*root, id)
	e, err := catalog.ReadManifest(dir)
	if err != nil {
		return err
	}
	if e.Artifact.File == "" {
		return fmt.Errorf("entry has no artifact.file; run `gdctl add` first")
	}
	sum, size, err := catalog.HashFile(catalog.ArtifactPath(e))
	if err != nil {
		return err
	}
	e.Artifact.SHA256 = sum
	e.Artifact.SizeBytes = size
	if err := catalog.WriteManifest(e); err != nil {
		return err
	}
	fmt.Printf("%s: sha256 %s (%d bytes)\n", id, sum, size)
	return nil
}

// --- validate --------------------------------------------------------------

func cmdValidate(args []string) error {
	fs := flag.NewFlagSet("validate", flag.ContinueOnError)
	root := gamesRoot(fs)
	id, rest := splitLeadingPositional(args)
	if err := fs.Parse(rest); err != nil {
		return err
	}
	if id == "" {
		id = fs.Arg(0)
	}

	var dirs []string
	if id != "" {
		dirs = []string{filepath.Join(*root, id)}
	} else {
		var err error
		if dirs, err = gameDirs(*root); err != nil {
			return err
		}
	}

	seen := map[string]string{} // id -> dir
	problems := 0
	for _, dir := range dirs {
		errs := validateEntry(dir, seen)
		name := filepath.Base(dir)
		if len(errs) == 0 {
			fmt.Printf("ok   %s\n", name)
			continue
		}
		problems += len(errs)
		fmt.Printf("FAIL %s\n", name)
		for _, e := range errs {
			fmt.Printf("       - %s\n", e)
		}
	}
	if problems > 0 {
		return fmt.Errorf("%d problem(s) found", problems)
	}
	return nil
}

// validateEntry runs all checks for one entry dir, returning a list of problem strings.
func validateEntry(dir string, seen map[string]string) []string {
	var errs []string
	e, err := catalog.ReadManifest(dir)
	if err != nil {
		return []string{err.Error()}
	}
	if err := catalog.Validate(e); err != nil {
		errs = append(errs, err.Error())
	}
	if prev, dup := seen[e.ID]; dup {
		errs = append(errs, fmt.Sprintf("duplicate id %q (also in %s)", e.ID, filepath.Base(prev)))
	} else if e.ID != "" {
		seen[e.ID] = dir
	}

	// Artifact existence + checksum.
	if e.Artifact.File != "" {
		ap := catalog.ArtifactPath(e)
		if _, statErr := os.Stat(ap); statErr != nil {
			errs = append(errs, fmt.Sprintf("artifact file missing: %s", e.Artifact.File))
		} else {
			if sum, _, hErr := catalog.HashFile(ap); hErr != nil {
				errs = append(errs, hErr.Error())
			} else if !strings.EqualFold(sum, e.Artifact.SHA256) {
				errs = append(errs, "artifact sha256 mismatch (run `gdctl checksum`)")
			}
			// Entrypoint presence (best-effort, supported formats only).
			if files, aErr := archiveFiles(ap, e.Artifact.Format); aErr == nil {
				errs = append(errs, entrypointProblems(e, files)...)
			}
		}
	}
	return errs
}

// --- reload ----------------------------------------------------------------

func cmdReload(args []string) error {
	fs := flag.NewFlagSet("reload", flag.ContinueOnError)
	server := fs.String("server", envOr("GDS_SERVER", "http://localhost:8080"), "server base URL")
	token := fs.String("admin-token", os.Getenv("GDS_ADMIN_TOKEN"), "admin bearer token")
	deep := fs.Bool("deep", false, "request a deep scan")
	if err := fs.Parse(args); err != nil {
		return err
	}
	url := strings.TrimRight(*server, "/") + "/api/v1/admin/reload"
	if *deep {
		url += "?deep=true"
	}
	req, err := http.NewRequest(http.MethodPost, url, nil)
	if err != nil {
		return err
	}
	if *token != "" {
		req.Header.Set("Authorization", "Bearer "+*token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	fmt.Printf("%s\n%s", resp.Status, body)
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("reload failed")
	}
	return nil
}

// --- helpers ---------------------------------------------------------------

func gamesRoot(fs *flag.FlagSet) *string {
	return fs.String("games-root", envOr("GDS_GAMES_ROOT", "./games"), "games root directory")
}

// splitLeadingPositional peels off a leading non-flag argument so that the positional may
// appear either before or after flags (Go's flag package otherwise stops at the first
// positional). A leading token that starts with "-" is treated as a flag and left in place.
func splitLeadingPositional(args []string) (positional string, rest []string) {
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		return args[0], args[1:]
	}
	return "", args
}

func envOr(key, def string) string {
	if v, ok := os.LookupEnv(key); ok {
		return v
	}
	return def
}

// gameDirs returns the immediate subdirectories of root that contain a game.json.
func gameDirs(root string) ([]string, error) {
	des, err := os.ReadDir(root)
	if err != nil {
		return nil, err
	}
	var out []string
	for _, de := range des {
		if !de.IsDir() {
			continue
		}
		dir := filepath.Join(root, de.Name())
		if _, err := os.Stat(filepath.Join(dir, catalog.ManifestName)); err == nil {
			out = append(out, dir)
		}
	}
	sort.Strings(out)
	return out, nil
}

func detectFormat(p string) (string, error) {
	lower := strings.ToLower(p)
	switch {
	case strings.HasSuffix(lower, ".zip"):
		return "zip", nil
	case strings.HasSuffix(lower, ".tar.gz"), strings.HasSuffix(lower, ".tgz"):
		return "tar.gz", nil
	case strings.HasSuffix(lower, ".tar.zst"):
		return "tar.zst", nil
	default:
		return "", fmt.Errorf("cannot detect format from %q (expect .zip, .tar.gz/.tgz, .tar.zst)", filepath.Base(p))
	}
}

func copyOrMove(src, dest string, move bool) error {
	if move {
		if err := os.Rename(src, dest); err == nil {
			return nil
		}
		// Rename can fail across filesystems; fall back to copy+remove.
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dest)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	if err := out.Close(); err != nil {
		return err
	}
	if move {
		return os.Remove(src)
	}
	return nil
}
