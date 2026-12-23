package httpx

import (
	"encoding/json"
	"errors"
	"net/http"
)

type Handler func(*http.Request) (Response, error)

type Response struct {
	Status int
	Header http.Header
	Body   any
}

func OK(body any) Response       { return Response{Status: http.StatusOK, Body: body} }
func Created(body any) Response  { return Response{Status: http.StatusCreated, Body: body} }
func Accepted(body any) Response { return Response{Status: http.StatusAccepted, Body: body} }
func NoContent() Response        { return Response{Status: http.StatusNoContent} }

type Adapter struct {
	Module string
	Errors ErrorWriter
}

func (a Adapter) Wrap(operation string, handle Handler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		info := requestInfo(r)
		info.module, info.operation = a.Module, operation

		resp, err := handle(r)
		if err != nil {
			a.Errors.Write(w, r, err)
			return
		}
		if resp.Status < 200 || resp.Status >= 300 {
			a.Errors.Write(w, r, internalError())
			return
		}
		var payload []byte
		if resp.Status != http.StatusNoContent {
			payload, err = json.Marshal(resp.Body)
			if err != nil {
				a.Errors.Write(w, r, internalError())
				return
			}
		}
		for key, values := range resp.Header {
			for _, value := range values {
				w.Header().Add(key, value)
			}
		}
		send(w, info, resp.Status, payload)
	}
}

type APIError struct {
	Status    int            `json:"-"`
	Code      string         `json:"code"`
	Message   string         `json:"message"`
	RequestID string         `json:"request_id"`
	Details   map[string]any `json:"details,omitempty"`
}

func (e APIError) Error() string { return e.Code }

type ErrorMapper func(error) (APIError, bool)

type ErrorWriter struct {
	Mappers []ErrorMapper
}

func internalError() APIError {
	return APIError{Status: http.StatusInternalServerError, Code: "INTERNAL_ERROR", Message: "Внутренняя ошибка сервера"}
}

func (ew ErrorWriter) resolve(err error) APIError {
	if public, ok := errors.AsType[APIError](err); ok {
		return public
	}
	for _, mapError := range ew.Mappers {
		if public, ok := mapError(err); ok {
			return withField(public, err)
		}
	}
	return internalError()
}

func (ew ErrorWriter) Write(w http.ResponseWriter, r *http.Request, err error) {
	type envelope struct {
		Error APIError `json:"error"`
	}
	info := requestInfo(r)
	public := ew.resolve(err)
	if public.Status < 400 || public.Status >= 600 || public.Code == "" || public.Message == "" {
		public = internalError()
	}
	public.RequestID = info.id
	payload, marshalErr := json.Marshal(envelope{public})
	if marshalErr != nil {
		public = internalError()
		public.RequestID = info.id
		payload, _ = json.Marshal(envelope{public})
	}
	info.errorCode = public.Code
	if public.Status == http.StatusUnauthorized && w.Header().Get("WWW-Authenticate") == "" {
		w.Header().Set("WWW-Authenticate", "Bearer")
	}
	send(w, info, public.Status, payload)
}

func send(w http.ResponseWriter, info *requestMetadata, status int, payload []byte) {
	if payload != nil {
		w.Header().Set("Content-Type", "application/json")
	}
	w.WriteHeader(status)
	if payload != nil {
		n, err := w.Write(payload)
		info.writeFailed = err != nil || n != len(payload)
	}
}
