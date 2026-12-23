package statement

import (
	"regexp"
	"strconv"
	"strings"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

var expression = regexp.MustCompile(`^[+@-]\s*([\pL_.][\pL_.0-9]*\s*\(|[^|]*\||` +
	`\$?[A-Za-z]{1,3}\$?[0-9]+\s*([-+*/!:]|$)|[0-9]+\s*[+*/^]\s*[0-9])`)

func formula(s string) bool {
	return s[0] == '=' || (s[0] == '+' || s[0] == '-' || s[0] == '@') && expression.MatchString(s)
}

func (d *document) normalize(number int, cells []string) Row {
	r := Row{Number: number, Errors: []string{}}
	m := d.mapping
	value := func(column int) string {
		if column > 0 && column <= len(cells) {
			return cells[column-1]
		}
		return ""
	}
	text := func(column, size int, code string) string {
		s := value(column)
		if !validText(s, size) {
			r.Errors = append(r.Errors, code)
			return ""
		}
		return strings.Clone(s)
	}
	r.Date = d.date(value(m.Date))
	if r.Date == "" {
		r.Errors = append(r.Errors, "INVALID_DATE")
	}
	r.Amount, r.Direction = m.payment(value)
	if r.Amount.IsZero() {
		r.Errors = append(r.Errors, "INVALID_AMOUNT")
	}
	if m.Currency != 0 && !rubles(value(m.Currency)) {
		r.Errors = append(r.Errors, "INVALID_CURRENCY")
	}
	if s := value(m.MCC); s != "" {
		if len(s) == 4 && digits(s) && s != "0000" {
			r.MCC = strings.Clone(s)
		} else {
			r.Errors = append(r.Errors, "INVALID_MCC")
		}
	}
	r.Description = text(m.Description, 500, "INVALID_DESCRIPTION")
	r.Merchant = text(m.Merchant, 150, "INVALID_MERCHANT")
	r.ExternalID = text(m.ExternalID, 128, "INVALID_EXTERNAL_ID")
	r.Account = text(m.Account, 100, "INVALID_ACCOUNT")
	return r
}

func (m Mapping) payment(value func(int) string) (money.Money, string) {
	var amount money.Money
	var expense bool
	if m.Amount != 0 {
		v, ok := parseAmount(value(m.Amount))
		if !ok || v.IsZero() {
			return money.Money{}, ""
		}
		amount, expense = v.Abs(), v.IsPositive() == m.PositiveExpense
	} else {
		for _, col := range []int{m.Income, m.Expense} {
			s := value(col)
			if s == "" {
				continue
			}
			v, ok := parseAmount(s)
			if !ok || v.Kopecks() < 0 || v.IsPositive() && amount.IsPositive() {
				return money.Money{}, ""
			}
			if v.IsPositive() {
				amount, expense = v, col == m.Expense
			}
		}
		if amount.IsZero() {
			return money.Money{}, ""
		}
	}
	if expense {
		return amount, "EXPENSE"
	}
	return amount, "INCOME"
}

func digits(s string) bool {
	if s == "" {
		return false
	}
	for i := range len(s) {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func rubles(s string) bool {
	switch strings.ToUpper(s) {
	case "RUB", "РУБ", "РУБ.", "₽", "643":
		return true
	}
	return false
}

var spaces = strings.NewReplacer("\u00a0", " ", "\u202f", " ", "\u2009", " ")

func parseAmount(s string) (money.Money, bool) {
	if s == "" || len(s) > 80 {
		return money.Money{}, false
	}
	s = strings.ToUpper(s)
	for _, suffix := range []string{"RUB", "РУБ.", "РУБ", "₽"} {
		if strings.HasSuffix(s, suffix) {
			s = strings.TrimSpace(strings.TrimSuffix(s, suffix))
			break
		}
	}
	sign := ""
	switch {
	case strings.HasPrefix(s, "-"):
		sign = "-"
		s = strings.TrimSpace(s[1:])
	case strings.HasPrefix(s, "−"):
		sign = "-"
		s = strings.TrimSpace(strings.TrimPrefix(s, "−"))
	case strings.HasPrefix(s, "+"):
		s = strings.TrimSpace(s[1:])
	}
	s = strings.ReplaceAll(spaces.Replace(s), ",", ".")
	whole, frac, ok := strings.Cut(s, ".")
	if !ok {
		frac = "00"
	} else if !digits(frac) || len(frac) > 2 {
		return money.Money{}, false
	} else if len(frac) == 1 {
		frac += "0"
	}
	if strings.Contains(whole, " ") {
		groups := strings.Split(whole, " ")
		for i, g := range groups {
			if !digits(g) || len(g) > 3 || i > 0 && len(g) != 3 {
				return money.Money{}, false
			}
		}
		whole = strings.Join(groups, "")
	}
	if !digits(whole) {
		return money.Money{}, false
	}
	whole = strings.TrimLeft(whole, "0")
	if whole == "" {
		whole = "0"
	}
	v, err := money.Parse(sign + whole + "." + frac)
	return v, err == nil
}

func (d *document) date(s string) string {
	if len(s) > 40 {
		return ""
	}
	for _, layout := range []string{time.DateOnly, "02.01.2006", "02/01/2006", "02.01.2006 15:04:05",
		"02.01.2006 15:04", time.DateTime, "2006-01-02T15:04:05", time.RFC3339} {
		t, err := time.Parse(layout, s)
		if err == nil && t.Year() > 0 && t.Format(time.DateOnly) != "0001-01-01" {
			return t.Format(time.DateOnly)
		}
	}
	if d.Format != "XLSX" {
		return ""
	}
	day, frac, ok := strings.Cut(s, ".")
	if !digits(day) || len(day) > 7 || ok && !digits(frac) {
		return ""
	}
	n, _ := strconv.Atoi(day)
	epoch := time.Date(1899, 12, 31, 0, 0, 0, 0, time.UTC)
	switch {
	case d.date1904:
		epoch = time.Date(1904, 1, 1, 0, 0, 0, 0, time.UTC)
	case n == 0 || n == 60:
		return ""
	case n > 60:
		n--
	}
	t := epoch.AddDate(0, 0, n)
	if t.Year() > 9999 {
		return ""
	}
	return t.Format(time.DateOnly)
}
