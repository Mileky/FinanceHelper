package application

import "errors"

var (
	ErrUnauthorized = errors.New("finance: authentication required")
	ErrInvalidInput = errors.New("finance: invalid input")
	ErrNotFound     = errors.New("finance: resource not found")
	ErrConflict     = errors.New("finance: command conflicts with existing data")
)
