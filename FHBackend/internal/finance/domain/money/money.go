package money

import (
	"cmp"
	"errors"
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

const maxKopecks int64 = 999999999999999999

var (
	ErrFormat = errors.New("invalid RUB decimal string")
	ErrRange  = errors.New("amount exceeds NUMERIC(18,2)")
	decimal   = regexp.MustCompile(`^-?(0|[1-9][0-9]{0,15})[.][0-9]{2}$`)
)

type Money struct{ kopecks int64 }

func FromKopecks(n int64) (Money, error) {
	if n < -maxKopecks || n > maxKopecks {
		return Money{}, ErrRange
	}
	return Money{kopecks: n}, nil
}

func Parse(s string) (Money, error) {
	if !decimal.MatchString(s) {
		return Money{}, ErrFormat
	}
	n, err := strconv.ParseInt(strings.Replace(s, ".", "", 1), 10, 64)
	if err != nil {
		return Money{}, ErrRange
	}
	return FromKopecks(n)
}

func (m Money) Kopecks() int64   { return m.kopecks }
func (m Money) IsZero() bool     { return m.kopecks == 0 }
func (m Money) IsPositive() bool { return m.kopecks > 0 }
func (m Money) Abs() Money {
	if m.kopecks < 0 {
		return Money{kopecks: -m.kopecks}
	}
	return m
}
func (m Money) Compare(other Money) int { return cmp.Compare(m.kopecks, other.kopecks) }

func (m Money) Add(other Money) (Money, error) { return FromKopecks(m.kopecks + other.kopecks) }
func (m Money) Sub(other Money) (Money, error) { return FromKopecks(m.kopecks - other.kopecks) }
func (m Money) String() string {
	n := m.Abs().kopecks
	sign := ""
	if m.kopecks < 0 {
		sign = "-"
	}
	return fmt.Sprintf("%s%d.%02d", sign, n/100, n%100)
}
func (m Money) MarshalText() ([]byte, error) { return []byte(m.String()), nil }
func (m *Money) UnmarshalJSON(b []byte) error {
	if len(b) < 2 || b[0] != '"' || b[len(b)-1] != '"' {
		return ErrFormat
	}
	parsed, err := Parse(string(b[1 : len(b)-1]))
	if err == nil {
		*m = parsed
	}
	return err
}
