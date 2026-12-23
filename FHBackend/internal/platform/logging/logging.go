package logging

import (
	"io"
	"log/slog"

	"FinanceHelperBackend/internal/platform/config"
)

func New(w io.Writer, cfg config.API, version string) *slog.Logger {
	return NewProcess(w, "finance-api", cfg.Environment, version, cfg.LogFormat, cfg.LogLevel)
}

func NewProcess(w io.Writer, name, environment, version, format string, level slog.Level) *slog.Logger {
	opts := &slog.HandlerOptions{Level: level}
	var handler slog.Handler
	if format == "text" {
		handler = slog.NewTextHandler(w, opts)
	} else {
		opts.ReplaceAttr = func(_ []string, a slog.Attr) slog.Attr {
			if a.Key == slog.TimeKey && a.Value.Kind() == slog.KindTime {
				return slog.Time("timestamp", a.Value.Time().UTC())
			}
			return a
		}
		handler = slog.NewJSONHandler(w, opts)
	}
	return slog.New(handler).With("service", name, "environment", environment, "version", version)
}
