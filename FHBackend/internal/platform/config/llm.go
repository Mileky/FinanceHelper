package config

import (
	"errors"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

type LLM struct {
	Provider       string
	BaseURL        string
	Model          string
	APIKey         string
	Timeout        time.Duration
	MaxCalls       int
	MaxSimulations int
}

func LoadLLM() (LLM, error) {
	get, err := load(".env", os.LookupEnv)
	if err != nil {
		return LLM{}, err
	}
	return llm(get)
}

func llm(get lookup) (LLM, error) {
	value := func(k, fallback string) string {
		if v, ok := get(k); ok {
			return strings.TrimSpace(v)
		}
		return fallback
	}
	config := LLM{Provider: value("LLM_PROVIDER", "off")}
	switch config.Provider {
	case "off":
		return config, nil
	case "local":
		config.BaseURL = value("LLM_BASE_URL", "http://127.0.0.1:11434/v1")
	case "cloud":
		config.BaseURL = value("LLM_BASE_URL", "")
		config.APIKey = value("LLM_API_KEY", "")
		if config.APIKey == "" {
			return LLM{}, errors.New("LLM_API_KEY required for cloud")
		}
	default:
		return LLM{}, errors.New("LLM_PROVIDER must be off, local or cloud")
	}
	config.Model = value("LLM_MODEL", "")
	var err error
	config.Timeout, err = time.ParseDuration(value("LLM_TIMEOUT", "60s"))
	if err != nil {
		return LLM{}, errors.New("invalid LLM_TIMEOUT")
	}
	config.MaxCalls, err = strconv.Atoi(value("LLM_MAX_TOOL_CALLS", "8"))
	if err != nil {
		return LLM{}, errors.New("LLM_MAX_TOOL_CALLS must be 1..8")
	}
	config.MaxSimulations, err = strconv.Atoi(value("LLM_MAX_SIMULATIONS", "2"))
	if err != nil {
		return LLM{}, errors.New("LLM_MAX_SIMULATIONS must be 1..2")
	}
	if err := config.Validate(); err != nil {
		return LLM{}, err
	}
	return config, nil
}

func (c LLM) Validate() error {
	if c.Provider == "off" {
		return nil
	}
	u, err := url.Parse(c.BaseURL)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" ||
		!strings.HasSuffix(strings.TrimSuffix(u.Path, "/"), "/v1") {
		return errors.New("invalid LLM_BASE_URL")
	}
	switch c.Provider {
	case "local":
		if !isLoopback(u.Hostname()) || (u.Scheme != "http" && u.Scheme != "https") || c.APIKey != "" {
			return errors.New("local LLM must use a loopback URL without a cloud key")
		}
	case "cloud":
		if u.Scheme != "https" || strings.TrimSpace(c.APIKey) == "" {
			return errors.New("cloud LLM requires HTTPS and LLM_API_KEY")
		}
	default:
		return errors.New("LLM_PROVIDER must be off, local or cloud")
	}
	if c.Model == "" {
		return errors.New("LLM_MODEL required")
	}
	if c.Timeout <= 0 {
		return errors.New("invalid LLM_TIMEOUT")
	}
	if c.MaxCalls < 1 || c.MaxCalls > 8 {
		return errors.New("LLM_MAX_TOOL_CALLS must be 1..8")
	}
	if c.MaxSimulations < 1 || c.MaxSimulations > 2 {
		return errors.New("LLM_MAX_SIMULATIONS must be 1..2")
	}
	return nil
}

func isLoopback(host string) bool { return host == "localhost" || net.ParseIP(host).IsLoopback() }
