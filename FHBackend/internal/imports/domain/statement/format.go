package statement

import "errors"

type formatError struct {
	reason      string
	row, column int
}

func invalid(reason string, row, column int) error {
	return &formatError{reason: reason, row: row, column: column}
}

func (e *formatError) Error() string { return ErrFormat.Error() }
func (e *formatError) Unwrap() error { return ErrFormat }

func FormatDetails(err error) (reason string, row, column int) {
	if issue, ok := errors.AsType[*formatError](err); ok {
		return issue.reason, issue.row, issue.column
	}
	return "INVALID_FILE", 0, 0
}
