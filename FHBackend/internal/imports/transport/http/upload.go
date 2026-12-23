package importshttp

import (
	"errors"
	"io"
	"mime"
	"mime/multipart"
	"net/http"
	"strings"

	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/httpx"
)

const (
	maxUploadBytes       = statement.MaxBytes + 128<<10
	maxConcurrentUploads = 2
)

var (
	errMultipart  = httpx.APIError{Status: http.StatusBadRequest, Code: "INVALID_MULTIPART", Message: "Проверьте поля file и options"}
	errUploadType = httpx.APIError{Status: http.StatusUnsupportedMediaType, Code: "UNSUPPORTED_MEDIA_TYPE", Message: "Ожидается multipart/form-data с параметрами в JSON UTF-8"}
)

type upload[T any] struct {
	filename string
	data     []byte
	options  T
}

func readUpload[T any](r *http.Request, requireOptions bool, required ...string) (upload[T], error) {
	var zero upload[T]
	if r.ContentLength > maxUploadBytes {
		return zero, statement.ErrLimit
	}
	kind, params, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if len(r.Header.Values("Content-Type")) != 1 || err != nil || kind != "multipart/form-data" || len(r.Header.Values("Content-Encoding")) != 0 {
		return zero, errUploadType
	}
	boundary := params["boundary"]
	if boundary == "" || len(boundary) > 70 {
		return zero, errMultipart
	}

	body := &io.LimitedReader{R: r.Body, N: maxUploadBytes + 1}
	out, err := readParts[T](multipart.NewReader(body, boundary), requireOptions, required...)
	if err == nil {
		if _, readErr := io.Copy(io.Discard, body); readErr != nil {
			err = httpx.BodyReadError(readErr, errMultipart)
		}
	}
	if body.N == 0 {
		return zero, statement.ErrLimit
	}
	if err != nil {
		return zero, err
	}
	return out, nil
}

func readParts[T any](reader *multipart.Reader, requireOptions bool, required ...string) (upload[T], error) {
	var out upload[T]
	var hasOptions bool
	for {
		part, err := reader.NextRawPart()
		if err == io.EOF {
			break
		}
		if errors.Is(err, multipart.ErrMessageTooLarge) {
			return out, statement.ErrLimit
		}
		if err != nil {
			return out, httpx.BodyReadError(err, errMultipart)
		}
		kind, params, err := mime.ParseMediaType(part.Header.Get("Content-Disposition"))
		if err != nil || kind != "form-data" || len(part.Header.Values("Content-Disposition")) != 1 ||
			len(part.Header.Values("Content-Type")) > 1 || len(part.Header.Values("Content-Transfer-Encoding")) != 0 ||
			len(part.Header.Values("Content-Encoding")) != 0 {
			return out, errMultipart
		}
		switch params["name"] {
		case "file":
			name := params["filename"]
			if out.filename != "" || name == "" {
				return out, errMultipart
			}
			if strings.ContainsAny(name, "/\\") {
				return out, statement.ErrFormat
			}
			out.filename = name
			out.data, err = io.ReadAll(io.LimitReader(part, statement.MaxBytes+1))
			if len(out.data) > statement.MaxBytes {
				return out, statement.ErrLimit
			}
			if err != nil {
				return out, httpx.BodyReadError(err, errMultipart)
			}
			if len(out.data) == 0 {
				return out, statement.ErrFormat
			}
		case "options":
			if hasOptions {
				return out, errMultipart
			}
			hasOptions = true
			out.options, err = decodeOptions[T](part, required...)
			if err != nil {
				return out, err
			}
		default:
			return out, errMultipart
		}
	}
	if out.filename == "" || requireOptions && !hasOptions {
		return out, errMultipart
	}
	return out, nil
}

func decodeOptions[T any](part *multipart.Part, required ...string) (T, error) {
	if contentType := part.Header.Get("Content-Type"); contentType != "" {
		kind, params, err := mime.ParseMediaType(contentType)
		if err != nil || kind != "application/json" && kind != "text/plain" ||
			params["charset"] != "" && !strings.EqualFold(params["charset"], "utf-8") {
			var zero T
			return zero, errUploadType
		}
	}
	req := &http.Request{Body: io.NopCloser(part), Header: http.Header{"Content-Type": {"application/json"}}}
	return httpx.DecodeCommand[T](req, required...)
}
