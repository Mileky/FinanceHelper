package config

import (
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

type API struct {
	MLURL, MLTokenFile string
	MLShadowVersion    string
	DebtReminderDays   int32
	ImportsPerMinute   int
	Identity           Identity
	TLSCertFile        string
	TLSKeyFile         string
	Environment        string
	LogLevel           slog.Level
	LogFormat          string
	DatabaseURL        string
	HTTPAddr           string
	MetricsAddr        string
	ReadHeaderTimeout  time.Duration
	ShutdownTimeout    time.Duration
	DatabaseTimeout    time.Duration
}

func LoadAPI() (API, error) {
	get, err := load(".env", os.LookupEnv)
	if err != nil {
		return API{}, err
	}
	cfg, err := api(get)
	if err != nil {
		return API{}, err
	}
	cfg.MLShadowVersion, _ = get("ML_SHADOW_VERSION")
	cfg.MLURL, _ = get("ML_FORECAST_URL")
	cfg.MLTokenFile, _ = get("ML_TOKEN_FILE")
	if (cfg.MLURL == "") != (cfg.MLTokenFile == "") || (cfg.MLURL != "" && cfg.MLShadowVersion != "") {
		return API{}, errors.New("set ML_FORECAST_URL and ML_TOKEN_FILE together, independently of ML_SHADOW_VERSION")
	}
	cfg.TLSCertFile, _ = get("HTTP_TLS_CERT_FILE")
	cfg.TLSKeyFile, _ = get("HTTP_TLS_KEY_FILE")
	if (cfg.TLSCertFile == "") != (cfg.TLSKeyFile == "") || (cfg.Environment == "prod" || cfg.Environment == "demo") && cfg.TLSCertFile == "" {
		return API{}, errors.New("HTTP_TLS_CERT_FILE and HTTP_TLS_KEY_FILE required together for HTTPS in demo and prod")
	}
	cfg.Identity, err = identity(get, cfg.Environment)
	if err != nil {
		return API{}, err
	}
	return cfg, nil
}

func LoadDatabaseURL() (string, error) {
	return loadURL("api")
}

func LoadMigrationURL() (string, error) {
	return loadURL("migrator")
}

func LoadWorkerURL() (string, error) {
	return loadURL("worker")
}

func loadURL(role string) (string, error) {
	get, err := load(".env", os.LookupEnv)
	if err != nil {
		return "", err
	}
	return databaseURL(get, role)
}

func LoadDemoURL() (string, error) {
	get, err := load(".env", os.LookupEnv)
	if err != nil {
		return "", err
	}
	env, _ := get("APP_ENV")
	if env != "demo" && env != "dev" && env != "test" {
		return "", errors.New("seed-demo requires explicit APP_ENV=dev, test or demo")
	}
	return databaseURL(get, "api")
}

func databaseURL(get lookup, role string) (string, error) {
	value, explicit := get("DATABASE_URL")
	if !explicit {
		env, _ := get("APP_ENV")
		password, _ := get("PG_" + strings.ToUpper(role) + "_PASSWORD")
		if (env != "dev" && env != "") || password == "" {
			return "", errors.New("DATABASE_URL is required, run make dev-init for local development")
		}
		port := (&settings{get: get}).value("DEV_PG_PORT", "55482")
		n, err := strconv.ParseUint(port, 10, 16)
		if err != nil || n == 0 {
			return "", errors.New("invalid DEV_PG_PORT")
		}
		u := url.URL{
			Scheme: "postgres", Host: net.JoinHostPort("127.0.0.1", port), Path: "/finance_dev",
			User: url.UserPassword("finance_"+role, password), RawQuery: "sslmode=disable&pool_max_conns=10",
		}
		return u.String(), nil
	}
	u, err := url.Parse(value)
	if err != nil || (u.Scheme != "postgres" && u.Scheme != "postgresql") || u.Hostname() == "" || len(u.Path) < 2 {
		return "", errors.New("DATABASE_URL must be a PostgreSQL URL with a host and database name")
	}
	if u.User.Username() == "finance" && u.Path == "/finance_dev" {
		return "", errors.New("DATABASE_URL uses the bootstrap role, run make dev-init to upgrade the local configuration")
	}
	return value, nil
}

type settings struct {
	get  lookup
	errs []error
}

func (s *settings) value(key, fallback string) string {
	if v, ok := s.get(key); ok {
		return v
	}
	return fallback
}

func (s *settings) duration(key, fallback string) time.Duration {
	d, err := time.ParseDuration(s.value(key, fallback))
	if err != nil || d <= 0 {
		s.errs = append(s.errs, fmt.Errorf("%s must be a positive duration", key))
	}
	return d
}

type runtimeSettings struct {
	environment, format, dsn string
	logLevel                 slog.Level
	startup                  time.Duration
}

func (s *settings) runtime(role string) runtimeSettings {
	c := runtimeSettings{environment: s.value("APP_ENV", "dev")}
	level, format := "INFO", "json"
	switch c.environment {
	case "dev":
		level, format = "DEBUG", "text"
	case "test", "demo", "prod":
	default:
		s.errs = append(s.errs, errors.New("APP_ENV must be dev, test, demo or prod"))
	}
	c.format = s.value("LOG_FORMAT", format)
	if c.format != "text" && c.format != "json" {
		s.errs = append(s.errs, errors.New("LOG_FORMAT must be text or json"))
	}
	if err := c.logLevel.UnmarshalText([]byte(s.value("LOG_LEVEL", level))); err != nil {
		s.errs = append(s.errs, errors.New("invalid LOG_LEVEL"))
	}
	var err error
	c.dsn, err = databaseURL(s.get, role)
	if err != nil {
		s.errs = append(s.errs, err)
	}
	c.startup = s.duration("DB_STARTUP_TIMEOUT", "5s")
	return c
}

func (s *settings) reminderDays() int32 {
	n, err := strconv.ParseInt(s.value("DEBT_REMINDER_DAYS", "3"), 10, 32)
	if err != nil || n < 0 || n > 365 {
		s.errs = append(s.errs, errors.New("DEBT_REMINDER_DAYS must be in 0..365"))
	}
	return int32(n)
}

func (s *settings) metricsAddr() string {
	addr := s.value("METRICS_ADDR", "")
	if addr != "" {
		host, port, err := net.SplitHostPort(addr)
		n, portErr := strconv.ParseUint(port, 10, 16)
		if err != nil || portErr != nil || n == 0 || (host != "" && host != "127.0.0.1" && host != "::1") {
			s.errs = append(s.errs, errors.New("METRICS_ADDR must use loopback or :port with port 1..65535"))
		}
	}
	return addr
}

func api(get lookup) (API, error) {
	s := settings{get: get}
	base := s.runtime("api")
	c := API{
		DebtReminderDays:  s.reminderDays(),
		Environment:       base.environment,
		LogFormat:         base.format,
		LogLevel:          base.logLevel,
		DatabaseURL:       base.dsn,
		DatabaseTimeout:   base.startup,
		MetricsAddr:       s.metricsAddr(),
		HTTPAddr:          s.value("HTTP_ADDR", "127.0.0.1:8080"),
		ReadHeaderTimeout: s.duration("HTTP_READ_HEADER_TIMEOUT", "5s"),
		ShutdownTimeout:   s.duration("HTTP_SHUTDOWN_TIMEOUT", "10s"),
	}
	limit, err := strconv.Atoi(s.value("IMPORTS_PER_MINUTE", "20"))
	if err != nil || limit < 1 || limit > 1000 {
		s.errs = append(s.errs, errors.New("IMPORTS_PER_MINUTE must be in 1..1000"))
	}
	c.ImportsPerMinute = limit
	_, port, err := net.SplitHostPort(c.HTTPAddr)
	if _, p, _ := net.SplitHostPort(c.MetricsAddr); p != "" && p == port {
		s.errs = append(s.errs, errors.New("METRICS_ADDR and HTTP_ADDR require separate ports"))
	}
	n, portErr := strconv.ParseUint(port, 10, 16)
	if err != nil || portErr != nil || n == 0 {
		s.errs = append(s.errs, errors.New("HTTP_ADDR must contain host:port with port 1..65535"))
	}
	if len(s.errs) > 0 {
		return API{}, errors.Join(s.errs...)
	}
	return c, nil
}
