package identityhttp

import (
	"context"
	"net/http"
	"strings"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/httpx"
)

type Verifier interface {
	Verify(token string) (userID, sessionID string, err error)
}

type Authenticator interface {
	Authenticate(ctx context.Context, userID, sessionID string) (identity.Principal, error)
}

type principalKey struct{}

func PrincipalFromContext(ctx context.Context) (identity.Principal, bool) {
	p, ok := ctx.Value(principalKey{}).(identity.Principal)
	return p, ok
}

func RequireSession(auth Authenticator, verifier Verifier, ew httpx.ErrorWriter) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return noStore(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			p, err := authenticate(r, auth, verifier)
			if err != nil {
				ew.Write(w, r, err)
				return
			}
			ctx := context.WithValue(r.Context(), principalKey{}, p)
			next.ServeHTTP(w, r.WithContext(ctx))
		}))
	}
}

func authenticate(r *http.Request, auth Authenticator, verifier Verifier) (identity.Principal, error) {
	values := r.Header.Values("Authorization")
	if len(values) != 1 {
		return identity.Principal{}, application.ErrUnauthorized
	}
	scheme, token, ok := strings.Cut(values[0], " ")
	if !ok || !strings.EqualFold(scheme, "Bearer") {
		return identity.Principal{}, application.ErrUnauthorized
	}
	token = strings.TrimLeft(token, " ")
	if token == "" || strings.ContainsAny(token, " \t\r\n,") {
		return identity.Principal{}, application.ErrUnauthorized
	}
	uid, sid, err := verifier.Verify(token)
	if err != nil || uid == "" || sid == "" {
		return identity.Principal{}, application.ErrUnauthorized
	}
	p, err := auth.Authenticate(r.Context(), uid, sid)
	if err != nil {
		return identity.Principal{}, err
	}
	if p.UserID != uid || p.SessionID != sid {
		return identity.Principal{}, application.ErrUnauthorized
	}
	return p, nil
}

func noStore(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}
