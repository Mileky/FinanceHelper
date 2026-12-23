package postgres

import (
	"errors"
	"fmt"
	"math/big"
	"strings"

	"FinanceHelperBackend/internal/finance/domain/money"
	"github.com/jackc/pgx/v5/pgtype"
)

func MoneyToNumeric(m money.Money) pgtype.Numeric {
	return pgtype.Numeric{Int: big.NewInt(m.Kopecks()), Exp: -2, Valid: true}
}

func MoneyFromNumeric(n pgtype.Numeric) (money.Money, error) {
	text, err := fixedText(n, 18, 2)
	if err != nil {
		return money.Money{}, err
	}
	return money.Parse(text)
}

func DecimalToNumeric(d money.Decimal) (pgtype.Numeric, error) {
	var n pgtype.Numeric
	if err := n.Scan(d.String()); err != nil {
		return pgtype.Numeric{}, fmt.Errorf("encode decimal: %w", err)
	}
	return n, nil
}

func DecimalFromNumeric(n pgtype.Numeric) (money.Decimal, error) {
	text, err := fixedText(n, 20, 10)
	if err != nil {
		return money.Decimal{}, err
	}
	return money.ParseDecimal(text)
}

func fixedText(n pgtype.Numeric, precision, scale int) (string, error) {
	if !n.Valid || n.Int == nil || n.NaN || n.InfinityModifier != pgtype.Finite {
		return "", errors.New("expected a non-null finite numeric")
	}
	if n.Int.Sign() == 0 {
		return "0." + strings.Repeat("0", scale), nil
	}
	digits := n.Int.String()
	sign := ""
	if n.Int.Sign() < 0 {
		sign, digits = "-", digits[1:]
	}

	width := int64(len(digits)) + int64(n.Exp) + int64(scale)
	digits = strings.TrimRight(digits, "0")
	if width < int64(len(digits)) || width > int64(precision) {
		return "", fmt.Errorf("value does not fit NUMERIC(%d,%d) exactly", precision, scale)
	}
	digits += strings.Repeat("0", int(width)-len(digits))
	if len(digits) <= scale {
		digits = strings.Repeat("0", scale+1-len(digits)) + digits
	}
	point := len(digits) - scale
	return sign + digits[:point] + "." + digits[point:], nil
}
