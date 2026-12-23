package config

import (
	"errors"
	"log/slog"
	"net"
	"net/url"
	"os"
	"strconv"
	"time"
)

type Async struct {
	MLURL, MLTokenFile string
	MetricsAddr        string
	DatabaseURL        string
	AMQPURL            string
	Environment        string
	LogFormat          string
	LogLevel           slog.Level
	StartupTimeout     time.Duration
	PollInterval       time.Duration
	PublishTimeout     time.Duration
	Lease              time.Duration
	MaxAttempts        int
	DebtReminderDays   int32
}

func LoadAsync(process string) (Async, error) {
	get, err := load(".env", os.LookupEnv)
	if err != nil {
		return Async{}, err
	}
	return asyncConfig(get, process)
}

func asyncConfig(get lookup, process string) (Async, error) {
	s := settings{get: get}
	switch process {
	case "scheduler", "outbox", "worker", "metrics":
	case "replay", "reset":
		if s.value("ASYNC_REPLAY_ENABLED", "false") != "true" {
			return Async{}, errors.New("replay requires ASYNC_REPLAY_ENABLED=true")
		}
	default:
		return Async{}, errors.New("unknown async process")
	}
	role := process
	switch process {
	case "metrics", "replay", "reset":
		role = "worker"
	}
	base := s.runtime(role)
	c := Async{
		Environment: base.environment, LogFormat: base.format, LogLevel: base.logLevel,
		DatabaseURL: base.dsn, StartupTimeout: base.startup,
	}
	if process == "worker" {
		c.MLURL, _ = get("ML_FORECAST_URL")
		c.MLTokenFile, _ = get("ML_TOKEN_FILE")
		if (c.MLURL == "") != (c.MLTokenFile == "") {
			s.errs = append(s.errs, errors.New("ML_FORECAST_URL and ML_TOKEN_FILE must be set together"))
		}
	}
	if process == "worker" || process == "scheduler" || process == "outbox" {
		c.MetricsAddr = s.metricsAddr()
	}
	if process == "scheduler" || process == "worker" {
		c.DebtReminderDays = s.reminderDays()
	}
	if process != "scheduler" && process != "reset" {
		c.AMQPURL = s.brokerURL()
		c.PollInterval = s.duration("ASYNC_POLL_INTERVAL", "500ms")
		c.PublishTimeout = s.duration("ASYNC_PUBLISH_TIMEOUT", "5s")
		if c.PublishTimeout > 5*time.Second {
			s.errs = append(s.errs, errors.New("ASYNC_PUBLISH_TIMEOUT must not exceed 5s"))
		}
		c.Lease = s.duration("ASYNC_LEASE", "30s")
		if c.Lease > 0 && c.PublishTimeout > (c.Lease-1)/2 {
			s.errs = append(s.errs, errors.New("ASYNC_LEASE must exceed twice ASYNC_PUBLISH_TIMEOUT"))
		}
		n, err := strconv.Atoi(s.value("ASYNC_MAX_ATTEMPTS", "5"))
		if err != nil || n < 1 || n > 100 {
			s.errs = append(s.errs, errors.New("ASYNC_MAX_ATTEMPTS must be in 1..100"))
		}
		c.MaxAttempts = n
	}
	if len(s.errs) > 0 {
		return Async{}, errors.Join(s.errs...)
	}
	return c, nil
}

func (s *settings) brokerURL() string {
	password := s.value("RABBITMQ_PASSWORD", "")
	if password == "" {
		s.errs = append(s.errs, errors.New("RABBITMQ_PASSWORD is required"))
	}
	addr := s.value("RABBITMQ_ADDR", "127.0.0.1:15672")
	host, port, err := net.SplitHostPort(addr)
	n, portErr := strconv.ParseUint(port, 10, 16)
	if err != nil || portErr != nil || n == 0 || (host != "127.0.0.1" && host != "::1" && host != "localhost" && host != "rabbitmq") {
		s.errs = append(s.errs, errors.New("RABBITMQ_ADDR must be a local host:port or rabbitmq:port"))
		return ""
	}
	u := url.URL{Scheme: "amqp", Host: net.JoinHostPort(host, port), User: url.UserPassword("finance", password), Path: "/"}
	return u.String()
}
