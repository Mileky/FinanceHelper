package identityhttp

import (
	"net/http"
	"net/netip"
	"strconv"
	"sync"
	"time"

	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/httpx"
)

const maxTrackedIPs = 8192

type ipLimiter struct {
	mu       sync.Mutex
	limit    int
	resetAt  time.Time
	attempts map[netip.Addr]int
}

func (l *ipLimiter) retryAfter(ip netip.Addr) time.Duration {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	if !now.Before(l.resetAt) {
		clear(l.attempts)
		l.resetAt = now.Add(time.Minute)
	}
	count, seen := l.attempts[ip]
	full := !seen && len(l.attempts) >= maxTrackedIPs
	if full || count >= l.limit {
		return l.resetAt.Sub(now)
	}
	l.attempts[ip] = count + 1
	return 0
}

func limitAttempts(attemptsPerMinute int, ew httpx.ErrorWriter) func(http.Handler) http.Handler {
	limiter := &ipLimiter{limit: attemptsPerMinute, attempts: make(map[netip.Addr]int)}
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			peer, _ := netip.ParseAddrPort(r.RemoteAddr)
			ip := peer.Addr().Unmap().WithZone("")
			if wait := limiter.retryAfter(ip); wait > 0 {
				seconds := int((wait + time.Second - 1) / time.Second)
				w.Header().Set("Retry-After", strconv.Itoa(seconds))
				ew.Write(w, r, application.ErrBusy)
				return
			}
			next.ServeHTTP(w, r)
		})
	}
}
