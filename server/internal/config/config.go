// Package config loads server configuration from command-line flags and environment
// variables. Precedence: explicit flag > environment variable > built-in default.
package config

import (
	"flag"
	"os"
)

// Config holds the resolved server configuration.
type Config struct {
	GamesRoot  string
	Listen     string
	AdminToken string // empty => admin endpoints disabled
	TLSCert    string
	TLSKey     string
}

// TLSEnabled reports whether both a cert and key were provided.
func (c Config) TLSEnabled() bool { return c.TLSCert != "" && c.TLSKey != "" }

// Load parses args (typically os.Args[1:]) into a Config.
func Load(args []string) (Config, error) {
	fs := flag.NewFlagSet("gds", flag.ContinueOnError)
	gamesRoot := fs.String("games-root", "./games", "Root directory scanned for game.json entries")
	listen := fs.String("listen", ":8080", "Listen address")
	adminToken := fs.String("admin-token", "", "Bearer token for /admin/* (unset => admin disabled)")
	tlsCert := fs.String("tls-cert", "", "Optional TLS certificate file")
	tlsKey := fs.String("tls-key", "", "Optional TLS key file")

	if err := fs.Parse(args); err != nil {
		return Config{}, err
	}

	// Apply env only for flags not explicitly set, so flag > env > default.
	set := map[string]bool{}
	fs.Visit(func(f *flag.Flag) { set[f.Name] = true })
	env := func(name, key string, target *string) {
		if set[name] {
			return
		}
		if v, ok := os.LookupEnv(key); ok {
			*target = v
		}
	}
	env("games-root", "GDS_GAMES_ROOT", gamesRoot)
	env("listen", "GDS_LISTEN", listen)
	env("admin-token", "GDS_ADMIN_TOKEN", adminToken)
	env("tls-cert", "GDS_TLS_CERT", tlsCert)
	env("tls-key", "GDS_TLS_KEY", tlsKey)

	return Config{
		GamesRoot:  *gamesRoot,
		Listen:     *listen,
		AdminToken: *adminToken,
		TLSCert:    *tlsCert,
		TLSKey:     *tlsKey,
	}, nil
}
