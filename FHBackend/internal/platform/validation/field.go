package validation

import (
	"errors"
	"regexp"
	"strconv"
)

type Reason string

const (
	Required      Reason = "REQUIRED"
	Invalid       Reason = "INVALID"
	InvalidDate   Reason = "INVALID_DATE"
	InvalidMonth  Reason = "INVALID_MONTH"
	Positive      Reason = "MUST_BE_POSITIVE"
	NonNegative   Reason = "MUST_BE_NON_NEGATIVE"
	OutOfRange    Reason = "OUT_OF_RANGE"
	Mismatch      Reason = "MISMATCH"
	Duplicate     Reason = "DUPLICATE"
	Unexpected    Reason = "UNEXPECTED"
	InvalidID     Reason = "INVALID_ID"
	InvalidFormat Reason = "INVALID_FORMAT"
)

var pathFormat = regexp.MustCompile(`^[a-z][a-z0-9_]*(\[[0-9]+\])?(\.[a-z][a-z0-9_]*(\[[0-9]+\])?)*$`)

type fieldError struct {
	cause  error
	path   string
	reason Reason
}

func (e *fieldError) Error() string { return "invalid field" }
func (e *fieldError) Unwrap() error { return e.cause }

func Field(cause error, path string, reason Reason) error {
	if cause == nil || !pathFormat.MatchString(path) {
		return cause
	}
	return &fieldError{cause: cause, path: path, reason: reason}
}

func Index(name string, i int) string {
	return name + "[" + strconv.Itoa(i) + "]"
}

func Prefix(err error, path string) error {
	if e, ok := errors.AsType[*fieldError](err); ok {
		return Field(err, path+"."+e.path, e.reason)
	}
	return err
}

func Details(err error) (string, Reason, bool) {
	if e, ok := errors.AsType[*fieldError](err); ok {
		return e.path, e.reason, true
	}
	return "", "", false
}
