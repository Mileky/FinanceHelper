package httpx

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

const maxCommandBytes = 64 << 10

var fieldName = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)

type commandBody[T any] struct {
	value    *T
	required []string
	fields   map[string]bool
	missing  map[string]string
}

func DecodeCommand[T any](r *http.Request, required ...string) (T, error) {
	return DecodeCommandLimit[T](r, maxCommandBytes, required...)
}

func DecodeCommandLimit[T any](r *http.Request, maxBytes int64, required ...string) (T, error) {
	var value T
	in := commandBody[T]{value: &value, required: required}
	err := DecodeJSON(r, &in, maxBytes)
	return value, err
}

func DecodeCommandFields[T any](r *http.Request, dst *T, required ...string) (map[string]bool, error) {
	in := commandBody[T]{value: dst, required: required}
	err := DecodeJSON(r, &in, maxCommandBytes)
	return in.fields, err
}

func (in *commandBody[T]) UnmarshalJSON(data []byte) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(in.value); err != nil {
		return err
	}
	check := json.NewDecoder(bytes.NewReader(data))
	check.UseNumber()
	in.missing = make(map[string]string)
	fields, err := in.checkValue(check, "", "")
	in.fields = fields
	return err
}

func (in *commandBody[T]) checkValue(dec *json.Decoder, prefix, path string) (map[string]bool, error) {
	tok, err := dec.Token()
	if err != nil {
		return nil, err
	}
	if tok == nil {
		return nil, errors.New("null field")
	}
	if tok != json.Delim('{') && tok != json.Delim('[') {
		return nil, nil
	}
	fields := make(map[string]bool)
	for i := 0; dec.More(); i++ {
		child := prefix
		var field string
		if tok == json.Delim('{') {
			key, err := dec.Token()
			if err != nil {
				return nil, err
			}
			name, ok := key.(string)
			if !ok || fields[name] || !fieldName.MatchString(name) {
				return nil, errors.New("ambiguous field")
			}
			fields[name] = true
			child = prefix + name + "."
			field = path + name + "."
		} else {
			field = strings.TrimSuffix(path, ".") + "[" + strconv.Itoa(i) + "]."
		}
		if _, err := in.checkValue(dec, child, field); err != nil {
			return nil, err
		}
	}
	if tok == json.Delim('{') {
		for _, schema := range in.required {
			name, ok := strings.CutPrefix(schema, prefix)
			if ok && !strings.Contains(name, ".") && !fields[name] && in.missing[schema] == "" {
				in.missing[schema] = path + name
			}
		}
	}
	_, err = dec.Token()
	return fields, err
}

func (in *commandBody[T]) Validate() []FieldError {
	fields := []FieldError{}
	for _, name := range in.required {
		if path := in.missing[name]; path != "" {
			fields = append(fields, FieldError{Field: path, Code: "REQUIRED", Message: "Обязательное поле"})
		}
	}
	if in.fields["expected_revision"] && !slices.Contains(in.required, "expected_revision") {
		fields = append(fields, FieldError{
			Field: "expected_revision", Code: "UNEXPECTED", Message: "При создании версия не передаётся",
		})
	}
	return fields
}
