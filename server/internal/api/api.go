// Package api wires the HTTP routes defined in openapi.yaml onto a catalog Store.
package api

import (
	"crypto/subtle"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"

	"github.com/shorty/game-distribution-app/server/internal/catalog"
)

// Version is the server build version reported by /health.
var Version = "dev"

// Server holds the dependencies shared by the handlers.
type Server struct {
	store      *catalog.Store
	adminToken string
}

// NewRouter builds the /api/v1 router for the given store. An empty adminToken disables
// the admin endpoints.
func NewRouter(store *catalog.Store, adminToken string) http.Handler {
	s := &Server{store: store, adminToken: adminToken}

	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(middleware.RealIP)
	r.Use(middleware.Logger)
	r.Use(middleware.Recoverer)

	r.Route("/api/v1", func(r chi.Router) {
		r.Get("/health", s.health)
		r.Get("/catalog", s.listCatalog)
		r.Get("/catalog/{id}", s.getEntry)
		r.Get("/artifacts/{id}", s.getArtifact)
		r.Get("/media/*", s.getMedia)
		r.Post("/admin/reload", s.adminReload)
	})
	return r
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok", "version": Version})
}

func (s *Server) listCatalog(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	entries := s.store.Filter(q.Get("os"), q.Get("arch"), q.Get("q"), q.Get("category"))
	if entries == nil {
		entries = []catalog.Entry{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"entries": entries})
}

func (s *Server) getEntry(w http.ResponseWriter, r *http.Request) {
	e, ok := s.store.Get(chi.URLParam(r, "id"))
	if !ok {
		writeError(w, http.StatusNotFound, "entry not found")
		return
	}
	writeJSON(w, http.StatusOK, e)
}

func (s *Server) getArtifact(w http.ResponseWriter, r *http.Request) {
	e, ok := s.store.Get(chi.URLParam(r, "id"))
	if !ok {
		writeError(w, http.StatusNotFound, "entry not found")
		return
	}

	p := filepath.Join(e.Dir, filepath.FromSlash(e.Artifact.File))
	f, err := os.Open(p)
	if err != nil {
		writeError(w, http.StatusNotFound, "artifact file missing")
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "stat artifact")
		return
	}

	// Strong ETag from the content hash; http.ServeContent handles Range + conditionals.
	w.Header().Set("ETag", `"`+strings.ToLower(e.Artifact.SHA256)+`"`)
	w.Header().Set("Content-Type", "application/octet-stream")
	http.ServeContent(w, r, filepath.Base(p), info.ModTime(), f)
}

func (s *Server) getMedia(w http.ResponseWriter, r *http.Request) {
	// Wildcard path is "<entryID>/<folder-relative path>".
	rest := chi.URLParam(r, "*")
	id, rel, ok := strings.Cut(rest, "/")
	if !ok || id == "" || rel == "" {
		writeError(w, http.StatusNotFound, "media not found")
		return
	}
	e, ok := s.store.Get(id)
	if !ok {
		writeError(w, http.StatusNotFound, "media not found")
		return
	}

	// Resolve safely and confirm the result stays inside the entry's folder.
	full := filepath.Join(e.Dir, filepath.FromSlash(rel))
	base := filepath.Clean(e.Dir) + string(os.PathSeparator)
	if !strings.HasPrefix(filepath.Clean(full), base) {
		writeError(w, http.StatusNotFound, "media not found")
		return
	}
	if info, err := os.Stat(full); err != nil || info.IsDir() {
		writeError(w, http.StatusNotFound, "media not found")
		return
	}
	http.ServeFile(w, r, full)
}

func (s *Server) adminReload(w http.ResponseWriter, r *http.Request) {
	if !s.authorized(r) {
		writeError(w, http.StatusUnauthorized, "missing or invalid admin token")
		return
	}
	deep := r.URL.Query().Get("deep") == "true"
	res, err := s.store.Reload(deep)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, res)
}

// authorized reports whether the request carries the configured admin bearer token.
// When no token is configured, admin endpoints are disabled (always unauthorized).
func (s *Server) authorized(r *http.Request) bool {
	if s.adminToken == "" {
		return false
	}
	const prefix = "Bearer "
	h := r.Header.Get("Authorization")
	if !strings.HasPrefix(h, prefix) {
		return false
	}
	got := strings.TrimPrefix(h, prefix)
	return subtle.ConstantTimeCompare([]byte(got), []byte(s.adminToken)) == 1
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}
