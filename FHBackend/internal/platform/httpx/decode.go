package httpx

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"strings"
	"unicode/utf8"
)

type FieldError struct {
	Field   string `json:"field"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

type Validatable interface {
	Validate() []FieldError
}

func BodyReadError(err error, invalid APIError) error {
	if e, ok := errors.AsType[net.Error](err); ok && e.Timeout() {
		return context.DeadlineExceeded
	}
	return invalid
}

func DecodeJSON(r *http.Request, dst Validatable, maxBytes int64) error {
	mediaType, params, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || mediaType != "application/json" || (params["charset"] != "" && !strings.EqualFold(params["charset"], "utf-8")) {
		return APIError{Status: http.StatusUnsupportedMediaType, Code: "UNSUPPORTED_MEDIA_TYPE", Message: "Ожидается application/json в UTF-8"}
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, maxBytes+1))
	if int64(len(body)) > maxBytes {
		return APIError{Status: http.StatusRequestEntityTooLarge, Code: "BODY_TOO_LARGE", Message: "Превышен размер запроса"}
	}
	invalid := APIError{Status: http.StatusBadRequest, Code: "INVALID_JSON", Message: "Некорректный формат JSON"}
	body = bytes.Trim(body, " \n\t\r")
	if err != nil {
		return BodyReadError(err, invalid)
	}
	if len(body) == 0 || body[0] != '{' || !utf8.Valid(body) {
		return invalid
	}
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil || dec.InputOffset() != int64(len(body)) {
		return invalid
	}
	if fields := dst.Validate(); len(fields) != 0 {
		return APIError{
			Status: http.StatusUnprocessableEntity, Code: "VALIDATION_FAILED",
			Message: "Проверьте значения полей", Details: map[string]any{"fields": fields},
		}
	}
	return nil
}
