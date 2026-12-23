package identityhttp

import (
	"errors"
	"net/http"
	"net/url"
	"strings"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/httpx"
)

const webCookie = "fh_web_refresh"

func webRequest(r *http.Request) bool {
	origin, err := url.Parse(r.Header.Get("Origin"))
	if err != nil || origin.Host == "" || origin.User != nil || origin.Path != "" || r.Header.Get("X-Finance-Web") != "1" {
		return false
	}
	site := r.Header.Get("Sec-Fetch-Site")
	if site != "same-origin" && (site != "" || !strings.EqualFold(origin.Host, r.Host)) {
		return false
	}
	if origin.Scheme == "https" {
		return true
	}
	return origin.Scheme == "http" && (origin.Hostname() == "localhost" || origin.Hostname() == "127.0.0.1" || origin.Hostname() == "::1")
}

func browserResponse(r *http.Request, t application.Tokens) httpx.Response {
	c := http.Cookie{Name: webCookie, Path: "/api/v1/auth/web", HttpOnly: true, SameSite: http.SameSiteStrictMode,
		Secure: r.TLS != nil || strings.HasPrefix(r.Header.Get("Origin"), "https://"), MaxAge: -1}
	resp := httpx.NoContent()
	if t.RefreshToken != "" {
		c.Value = t.SessionID + "." + t.RefreshToken
		c.MaxAge = 30 * 24 * 60 * 60
		resp = httpx.OK(struct {
			Session  string `json:"session_id"`
			Access   string `json:"access_token"`
			Lifetime int    `json:"expires_in"`
		}{t.SessionID, t.AccessToken, t.ExpiresIn})
	}
	resp.Header = http.Header{"Set-Cookie": {c.String()}}
	return resp
}

func (h handlers) webLogin(r *http.Request) (httpx.Response, error) {
	if !webRequest(r) {
		return httpx.Response{}, application.ErrUnauthorized
	}
	t, err := h.credentials(r)
	if err != nil {
		return httpx.Response{}, err
	}
	return browserResponse(r, t), nil
}

func (h handlers) webRefresh(r *http.Request) (httpx.Response, error) {
	if !webRequest(r) {
		return httpx.Response{}, application.ErrUnauthorized
	}
	if r.ContentLength != 0 {
		return httpx.Response{}, application.ErrInvalidInput
	}
	c, err := r.Cookie(webCookie)
	if err != nil {
		return httpx.NoContent(), nil
	}
	id, secret, ok := strings.Cut(c.Value, ".")
	if !ok || id == "" || secret == "" {
		return browserResponse(r, application.Tokens{}), nil
	}
	if expected := r.Header.Get("X-Finance-Session"); expected != "" && expected != id {
		return httpx.Response{}, application.ErrUnauthorized
	}
	t, err := h.service.Refresh(r.Context(), secret)
	if errors.Is(err, application.ErrUnauthorized) {
		return httpx.NoContent(), nil
	}
	if err != nil {
		return httpx.Response{}, err
	}
	return browserResponse(r, t), nil
}

func endedSession(r *http.Request, p identity.Principal, err error) (httpx.Response, error) {
	if err == nil && webRequest(r) && r.Header.Get("X-Finance-Session") == p.SessionID {
		return browserResponse(r, application.Tokens{}), nil
	}
	return httpx.NoContent(), err
}
