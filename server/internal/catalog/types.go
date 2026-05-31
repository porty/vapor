// Package catalog defines the game manifest model and the in-memory catalog store.
//
// The on-disk representation of an Entry is game.json (see ../../../game.schema.json).
// The JSON-serialized form of Entry is also the API representation (CatalogEntry in
// openapi.yaml), with media paths rewritten to be servable via GET /media/{path}.
package catalog

// Program is a launchable program, shared by both Launch and Setup.
type Program struct {
	Executable   string            `json:"executable"`
	Args         []string          `json:"args,omitempty"`
	WorkingDir   string            `json:"workingDir,omitempty"`
	Env          map[string]string `json:"env,omitempty"`
	MacAppBundle *string           `json:"macAppBundle,omitempty"`
}

// Artifact describes the downloadable archive for an entry.
type Artifact struct {
	Kind      string `json:"kind"`   // "package" | "archive"
	File      string `json:"file"`   // relative to the entry's folder
	Format    string `json:"format"` // "zip" | "tar.gz" | "tar.zst"
	SizeBytes int64  `json:"sizeBytes"`
	SHA256    string `json:"sha256"`
}

// Install describes how the client should install the extracted artifact.
type Install struct {
	Strategy         string   `json:"strategy"` // "extract"
	StripTopLevelDir bool     `json:"stripTopLevelDir,omitempty"`
	Subdir           string   `json:"subdir,omitempty"`
	SaveData         []string `json:"saveData,omitempty"`
}

// Entry is a single OS-specific game build (one game.json).
type Entry struct {
	ID          string   `json:"id"`
	GameKey     string   `json:"gameKey,omitempty"`
	Title       string   `json:"title"`
	Version     string   `json:"version"`
	OS          string   `json:"os"`   // "windows" | "macos" | "linux"
	Arch        string   `json:"arch"` // "amd64" | "arm64" | "any"
	Summary     string   `json:"summary,omitempty"`
	Description string   `json:"description,omitempty"`
	Categories  []string `json:"categories,omitempty"`
	CoverImage  string   `json:"coverImage,omitempty"`  // servable via /media/{path}
	Screenshots []string `json:"screenshots,omitempty"` // servable via /media/{path}
	PublishedAt string   `json:"publishedAt,omitempty"`
	Artifact    Artifact `json:"artifact"`
	Install     Install  `json:"install"`
	Launch      Program  `json:"launch"`
	Setup       *Program `json:"setup,omitempty"`

	// Dir is the absolute folder containing this entry's game.json and assets.
	// It is server-internal and never serialized.
	Dir string `json:"-"`
}
