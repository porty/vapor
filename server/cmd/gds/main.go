// Command gds is the game-distribution server: it scans a games directory and serves the
// catalog + artifacts over the /api/v1 HTTP API (see ../../../openapi.yaml).
package main

import (
	"errors"
	"log"
	"net/http"
	"os"

	"github.com/shorty/game-distribution-app/server/internal/api"
	"github.com/shorty/game-distribution-app/server/internal/catalog"
	"github.com/shorty/game-distribution-app/server/internal/config"
)

func main() {
	if err := run(); err != nil {
		log.Fatalf("gds: %v", err)
	}
}

func run() error {
	cfg, err := config.Load(os.Args[1:])
	if err != nil {
		return err
	}

	store := catalog.New(cfg.GamesRoot)
	res, err := store.Reload(false)
	if err != nil {
		return err
	}
	log.Printf("catalog loaded: %d entries from %q", res.EntryCount, cfg.GamesRoot)
	for _, e := range res.Errors {
		log.Printf("catalog warning: %s", e)
	}

	handler := api.NewRouter(store, cfg.AdminToken)
	if cfg.AdminToken == "" {
		log.Print("admin endpoints disabled (no --admin-token / GDS_ADMIN_TOKEN)")
	}

	srv := &http.Server{Addr: cfg.Listen, Handler: handler}

	if cfg.TLSEnabled() {
		log.Printf("listening on https://%s", cfg.Listen)
		err = srv.ListenAndServeTLS(cfg.TLSCert, cfg.TLSKey)
	} else {
		log.Printf("listening on http://%s", cfg.Listen)
		err = srv.ListenAndServe()
	}
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}
