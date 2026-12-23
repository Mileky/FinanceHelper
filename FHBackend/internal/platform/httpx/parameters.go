package httpx

import (
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strconv"
)

var (
	keyPattern               = regexp.MustCompile(`^[!-~]{1,128}$`)
	ErrInvalidIdempotencyKey = APIError{
		Status: http.StatusBadRequest, Code: "INVALID_IDEMPOTENCY_KEY",
		Message: "Укажите один Idempotency-Key из 1–128 печатных ASCII-символов без пробелов",
	}
	ErrInvalidQuery = APIError{
		Status: http.StatusBadRequest, Code: "INVALID_QUERY", Message: "Проверьте параметры запроса",
	}
)

func IdempotencyKey(r *http.Request, required bool) (string, error) {
	values := r.Header.Values("Idempotency-Key")
	if len(values) == 0 && !required {
		return "", nil
	}
	if len(values) != 1 || !keyPattern.MatchString(values[0]) {
		return "", ErrInvalidIdempotencyKey
	}
	return values[0], nil
}

func QueryField(name string) APIError {
	result := ErrInvalidQuery
	result.Details = map[string]any{"fields": []FieldError{{Field: name, Code: "INVALID", Message: "Проверьте параметр запроса"}}}
	return result
}

func QueryValues(raw string, allowed ...string) (url.Values, error) {
	q, err := url.ParseQuery(raw)
	if err != nil {
		return nil, ErrInvalidQuery
	}
	for key, values := range q {
		if !slices.Contains(allowed, key) {
			return nil, ErrInvalidQuery
		}
		if len(values) != 1 || values[0] == "" {
			return nil, QueryField(key)
		}
	}
	return q, nil
}

func PageLimit(q url.Values) (int, error) {
	if !q.Has("limit") {
		return 0, nil
	}
	size, err := strconv.Atoi(q.Get("limit"))
	if err != nil || size < 1 || size > 100 {
		return 0, QueryField("limit")
	}
	return size, nil
}
