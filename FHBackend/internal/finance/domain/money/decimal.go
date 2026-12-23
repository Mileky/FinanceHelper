package money

import (
	"errors"
	"regexp"
	"strings"

	"github.com/cockroachdb/apd/v3"
)

var (
	ErrDecimalFormat = errors.New("invalid NUMERIC(20,10) decimal string")
	ErrRounding      = errors.New("invalid rounding mode")
	decimalFormat    = regexp.MustCompile(`^-?(0|[1-9][0-9]{0,9})([.][0-9]{1,10})?$`)
)

type Decimal struct{ digits string }

func ParseDecimal(s string) (Decimal, error) {
	if !decimalFormat.MatchString(s) {
		return Decimal{}, ErrDecimalFormat
	}
	if strings.Contains(s, ".") {
		s = strings.TrimSuffix(strings.TrimRight(s, "0"), ".")
	}
	if s == "0" || s == "-0" {
		return Decimal{}, nil
	}
	return Decimal{digits: s}, nil
}

func (d Decimal) String() string {
	if d.digits == "" {
		return "0"
	}
	return d.digits
}

func (d Decimal) MarshalText() ([]byte, error) { return []byte(d.String()), nil }

func (d *Decimal) UnmarshalJSON(b []byte) error {
	if len(b) < 2 || b[0] != '"' || b[len(b)-1] != '"' {
		return ErrDecimalFormat
	}
	parsed, err := ParseDecimal(string(b[1 : len(b)-1]))
	if err == nil {
		*d = parsed
	}
	return err
}

type Rounding uint8

const (
	HalfUp Rounding = iota
	HalfEven
)

func (mode Rounding) arithmetic() (*apd.Context, error) {
	ctx := apd.BaseContext.WithPrecision(34)
	switch mode {
	case HalfUp:
		ctx.Rounding = apd.RoundHalfUp
	case HalfEven:
		ctx.Rounding = apd.RoundHalfEven
	default:
		return nil, ErrRounding
	}
	return ctx, nil
}

func (d Decimal) number() (*apd.Decimal, error) {
	v, flags, err := apd.NewFromString(d.String())
	if err != nil || flags.Inexact() || v.Form != apd.Finite {
		return nil, ErrDecimalFormat
	}
	return v, nil
}

func (d Decimal) RoundToMoney(mode Rounding) (Money, error) {
	ctx, err := mode.arithmetic()
	if err != nil {
		return Money{}, err
	}
	v, err := d.number()
	if err != nil {
		return Money{}, err
	}
	var rounded apd.Decimal
	if _, err := ctx.Quantize(&rounded, v, -2); err != nil || rounded.Form != apd.Finite || !rounded.Coeff.IsInt64() {
		return Money{}, ErrRange
	}
	n := rounded.Coeff.Int64()
	if rounded.Negative {
		n = -n
	}
	return FromKopecks(n)
}
