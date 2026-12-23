package identityhttp

import (
	"encoding/base64"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/httpx"
)

type sessionResponse struct {
	ID          string    `json:"id"`
	DeviceLabel string    `json:"device_label"`
	CreatedAt   time.Time `json:"created_at"`
	ExpiresAt   time.Time `json:"expires_at"`
	Current     bool      `json:"current"`
}

type sessionPage = collection[sessionResponse]

func (h handlers) sessions(r *http.Request, p identity.Principal) (httpx.Response, error) {
	query, err := sessionParams(r.URL.RawQuery)
	if err != nil {
		return httpx.Response{}, err
	}
	sessions, err := h.service.Sessions(r.Context(), p, query)
	if err != nil {
		return httpx.Response{}, err
	}
	page := sessionPage{Items: make([]sessionResponse, len(sessions.Items))}
	for i, s := range sessions.Items {
		page.Items[i] = sessionResponse{
			ID:          s.ID,
			DeviceLabel: s.DeviceLabel,
			CreatedAt:   s.CreatedAt.UTC(),
			ExpiresAt:   s.ExpiresAt.UTC(),
			Current:     s.ID == p.SessionID,
		}
	}
	if sessions.Next != nil {
		cursor := encodeCursor(*sessions.Next)
		page.Pagination.HasMore = true
		page.Pagination.NextCursor = &cursor
	}
	return httpx.OK(page), nil
}

func encodeCursor(after application.SessionCursor) string {
	key := after.CreatedAt.UTC().Format(time.RFC3339Nano) + "|" + after.ID
	return base64.RawURLEncoding.EncodeToString([]byte(key))
}

func sessionParams(query string) (application.SessionQuery, error) {
	invalid := httpx.APIError{
		Status: http.StatusBadRequest, Code: "INVALID_PAGINATION",
		Message: "Некорректные параметры страницы",
	}
	q, err := url.ParseQuery(query)
	duplicate := len(q["limit"]) > 1 || len(q["cursor"]) > 1
	if err != nil || duplicate {
		return application.SessionQuery{}, invalid
	}
	params := application.SessionQuery{Limit: application.MaxSessionsPerPage}
	if q.Has("limit") {
		params.Limit, err = strconv.Atoi(q.Get("limit"))
		if err != nil {
			return application.SessionQuery{}, invalid
		}
	}
	if q.Has("cursor") {
		after, ok := decodeCursor(q.Get("cursor"))
		if !ok {
			return application.SessionQuery{}, invalid
		}
		params.After = &after
	}
	if !params.Valid() {
		return application.SessionQuery{}, invalid
	}
	return params, nil
}

func decodeCursor(cursor string) (application.SessionCursor, bool) {
	if len(cursor) > 128 {
		return application.SessionCursor{}, false
	}
	decoded, err := base64.RawURLEncoding.Strict().DecodeString(cursor)
	if err != nil {
		return application.SessionCursor{}, false
	}
	stamp, id, ok := strings.Cut(string(decoded), "|")
	if !ok {
		return application.SessionCursor{}, false
	}
	createdAt, err := time.Parse(time.RFC3339Nano, stamp)
	if err != nil {
		return application.SessionCursor{}, false
	}
	after := application.SessionCursor{CreatedAt: createdAt, ID: id}
	return after, encodeCursor(after) == cursor
}
