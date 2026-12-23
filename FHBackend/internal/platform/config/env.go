package config

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"
)

type lookup func(string) (string, bool)

var keyPattern = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

func load(path string, env lookup) (lookup, error) {
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return env, nil
	}
	if err != nil {
		return nil, fmt.Errorf("open configuration file: %w", err)
	}
	defer func() { _ = file.Close() }()

	values, err := parse(file)
	if err != nil {
		return nil, err
	}
	return func(key string) (string, bool) {
		if value, ok := env(key); ok {
			return value, true
		}
		v, ok := values[key]
		return v, ok
	}, nil
}

func parse(r io.Reader) (map[string]string, error) {
	values := make(map[string]string)
	scanner := bufio.NewScanner(r)
	line := 0
	for scanner.Scan() {
		line++
		raw := strings.TrimSpace(scanner.Text())
		if raw == "" || strings.HasPrefix(raw, "#") {
			continue
		}
		key, value, ok := strings.Cut(raw, "=")
		key = strings.TrimSpace(key)
		if !ok || !keyPattern.MatchString(key) {
			return nil, fmt.Errorf(".env line %d: expected KEY=value", line)
		}
		if _, exists := values[key]; exists {
			return nil, fmt.Errorf(".env line %d: duplicate key", line)
		}
		values[key] = strings.TrimSpace(value)
	}
	if err := scanner.Err(); err != nil {
		return nil, fmt.Errorf("read .env: %w", err)
	}
	return values, nil
}
