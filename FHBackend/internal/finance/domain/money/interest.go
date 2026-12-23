package money

import (
	"errors"
	"math/big"

	"github.com/cockroachdb/apd/v3"
)

var ErrInterestSegment = errors.New("invalid interest day count or year basis")

type RoundingTiming uint8

const (
	PerPeriod RoundingTiming = iota
	Daily
)

type InterestSegment struct {
	Principal  Money   `json:"principal"`
	AnnualRate Decimal `json:"annual_rate"`
	Days       int64   `json:"days"`
	DaysInYear int64   `json:"days_in_year"`
}

func SimpleInterest(segments []InterestSegment, mode Rounding, timing RoundingTiming) (Money, error) {
	ctx, err := mode.arithmetic()
	if err != nil {
		return Money{}, err
	}
	if timing != PerPeriod && timing != Daily {
		return Money{}, ErrRounding
	}
	var total big.Rat
	for _, s := range segments {
		if s.Days < 0 || s.DaysInYear <= 0 {
			return Money{}, ErrInterestSegment
		}
		if s.Days == 0 || s.Principal.IsZero() || s.AnnualRate == (Decimal{}) {
			continue
		}
		daily, err := s.dailyKopecks(ctx)
		if err != nil {
			return Money{}, err
		}
		if timing == Daily {
			daily.SetInt(roundKopecks(daily, ctx.Rounding))
		}
		daily.Mul(daily, new(big.Rat).SetInt64(s.Days))
		total.Add(&total, daily)
	}
	n := total.Num()
	if timing == PerPeriod {
		n = roundKopecks(&total, ctx.Rounding)
	}
	if !n.IsInt64() {
		return Money{}, ErrRange
	}
	return FromKopecks(n.Int64())
}

func (s InterestSegment) dailyKopecks(ctx *apd.Context) (*big.Rat, error) {
	rate, err := s.AnnualRate.number()
	if err != nil {
		return nil, err
	}
	principal := apd.New(s.Principal.Kopecks(), 0)
	var annual apd.Decimal
	flags, err := ctx.Mul(&annual, principal, rate)
	if err == nil && flags.Inexact() {
		flags, err = apd.BaseContext.Mul(&annual, principal, rate)
	}
	if err != nil || flags.Inexact() || annual.Form != apd.Finite {
		return nil, ErrRange
	}
	amount, ok := new(big.Rat).SetString(annual.Text('f'))
	if !ok {
		return nil, ErrRange
	}
	return amount.Quo(amount, new(big.Rat).SetInt64(s.DaysInYear)), nil
}

func roundKopecks(value *big.Rat, mode apd.Rounder) *big.Int {
	var whole, rem big.Int
	negative := value.Sign() < 0
	whole.Abs(value.Num())
	whole.QuoRem(&whole, value.Denom(), &rem)
	half := rem.Lsh(&rem, 1).Cmp(value.Denom())
	var coefficient apd.BigInt
	if mode.ShouldAddOne(coefficient.SetMathBigInt(&whole), negative, half) {
		whole.Add(&whole, big.NewInt(1))
	}
	if negative {
		whole.Neg(&whole)
	}
	return &whole
}
