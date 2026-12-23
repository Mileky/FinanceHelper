package httpx

import (
	"context"
	"crypto/rand"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
)

type requestKey struct{}

type requestMetadata struct {
	id, module, operation, errorCode string
	writeFailed                      bool
}

func requestInfo(r *http.Request) *requestMetadata {
	info, _ := r.Context().Value(requestKey{}).(*requestMetadata)
	if info == nil {
		return &requestMetadata{}
	}
	return info
}

func RequestID(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var b [16]byte
		_, _ = rand.Read(b[:])
		b[6] = b[6]&0x0f | 0x40
		b[8] = b[8]&0x3f | 0x80
		id := fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
		w.Header().Set("X-Request-ID", id)
		info := &requestMetadata{id: id, module: "http", operation: "routing"}
		ctx := context.WithValue(r.Context(), requestKey{}, info)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

func RequestIDFromContext(ctx context.Context) string {
	if info, ok := ctx.Value(requestKey{}).(*requestMetadata); ok {
		return info.id
	}
	return ""
}

type RequestObserver interface {
	ObserveHTTP(method, route string, status int, elapsed time.Duration)
}

func Logging(logger *slog.Logger, observers ...RequestObserver) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			start := time.Now()
			writer := middleware.NewWrapResponseWriter(w, r.ProtoMajor)
			defer func() {
				recordRequest(logger, r, writer.Status(), time.Since(start), observers)
			}()
			next.ServeHTTP(writer, r)
		})
	}
}

func recordRequest(logger *slog.Logger, r *http.Request, status int, elapsed time.Duration, observers []RequestObserver) {
	info := requestInfo(r)
	var route string
	if rc := chi.RouteContext(r.Context()); rc != nil {
		route = rc.RoutePattern()
	}
	if route == "" {
		route = "unmatched"
	}
	method := r.Method
	switch method {
	case "GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "CONNECT", "TRACE":
	default:
		method = "OTHER"
	}
	if status == 0 {
		status = http.StatusOK
	}
	for _, obs := range observers {
		obs.ObserveHTTP(method, route, status, elapsed)
	}
	level := slog.LevelInfo
	if status >= 500 || info.writeFailed {
		level = slog.LevelError
	}
	attrs := []slog.Attr{
		slog.String("request_id", info.id),
		slog.String("module", info.module),
		slog.String("operation_type", info.operation),
		slog.String("method", method),
		slog.String("route", route),
		slog.Int("status", status),
		slog.Float64("duration_ms", float64(elapsed)/float64(time.Millisecond)),
	}
	if info.errorCode != "" {
		attrs = append(attrs, slog.String("error_code", info.errorCode))
	}
	if info.writeFailed {
		attrs = append(attrs, slog.Bool("response_write_failed", true))
	}
	logger.LogAttrs(r.Context(), level, "http_request", attrs...)
}

func (ew ErrorWriter) Recovery(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			cause := recover()
			if cause == nil {
				return
			}
			writer, ok := w.(middleware.WrapResponseWriter)
			if cause == http.ErrAbortHandler || (ok && writer.Status() != 0) {
				requestInfo(r).writeFailed = true
				panic(http.ErrAbortHandler)
			}
			ew.Write(w, r, internalError())
		}()
		next.ServeHTTP(w, r)
	})
}
