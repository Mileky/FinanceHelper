package config

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
)

type Identity struct {
	ActiveKID         string
	PrivateFile       string
	PublicDir         string
	Issuer            string
	Audience          string
	AttemptsPerMinute int
	MailpitInCompose  bool
}

func identity(get lookup, env string) (Identity, error) {
	value := func(k, fallback string) string {
		if v, ok := get(k); ok {
			return v
		}
		return fallback
	}
	c := Identity{
		ActiveKID:   value("JWT_ACTIVE_KID", ""),
		PrivateFile: value("JWT_PRIVATE_KEY_FILE", ""),
		PublicDir:   value("JWT_PUBLIC_KEYS_DIR", ""),
		Issuer:      "finance-helper-" + env,
		Audience:    "finance-helper-api-" + env,
	}
	if env == "dev" {
		c.ActiveKID = value("JWT_ACTIVE_KID", "dev-001")
		if c.PrivateFile == "" || c.PublicDir == "" {
			dir, _ := get("JWT_KEY_DIR")
			if dir == "" {
				home, err := os.UserHomeDir()
				if err != nil {
					return Identity{}, errors.New("JWT_KEY_DIR required without a home directory")
				}
				dir = filepath.Join(home, ".config", "finance-helper", "dev", "jwt")
			}
			c.PrivateFile = value("JWT_PRIVATE_KEY_FILE", filepath.Join(dir, c.ActiveKID+".pem"))
			c.PublicDir = value("JWT_PUBLIC_KEYS_DIR", filepath.Join(dir, "public"))
		}
	}
	if c.ActiveKID == "" || c.PrivateFile == "" || c.PublicDir == "" {
		return Identity{}, errors.New("JWT_ACTIVE_KID, JWT_PRIVATE_KEY_FILE and JWT_PUBLIC_KEYS_DIR required")
	}
	inCompose, err := strconv.ParseBool(value("MAILPIT_IN_COMPOSE", "false"))
	if err != nil {
		return Identity{}, errors.New("MAILPIT_IN_COMPOSE must be a boolean")
	}
	c.MailpitInCompose = inCompose
	n, err := strconv.Atoi(value("AUTH_ATTEMPTS_PER_MINUTE", "20"))
	if err != nil || n < 1 {
		return Identity{}, errors.New("AUTH_ATTEMPTS_PER_MINUTE must be a positive integer")
	}
	c.AttemptsPerMinute = n
	return c, nil
}
