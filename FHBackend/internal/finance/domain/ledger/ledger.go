package ledger

import (
	"errors"
	"math/big"
	"regexp"
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

var (
	ErrInvalid = errors.New("invalid ledger data")
	uuid       = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)
	code       = regexp.MustCompile(`^[A-Za-z0-9_:.-]{1,100}$`)
)

func ValidID(id string) bool {
	return id != "00000000-0000-0000-0000-000000000000" && uuid.MatchString(id)
}

func ValidCode(s string) bool { return code.MatchString(s) }

func ValidDate(s string) bool {
	date, err := time.Parse(time.DateOnly, s)
	return err == nil && date.Year() > 0 && !date.IsZero()
}

type Side string

const (
	Debit  Side = "DEBIT"
	Credit Side = "CREDIT"
)

func (s Side) Opposite() Side {
	switch s {
	case Debit:
		return Credit
	case Credit:
		return Debit
	default:
		return ""
	}
}

type AccountType string

const (
	Asset     AccountType = "ASSET"
	Liability AccountType = "LIABILITY"
	Equity    AccountType = "EQUITY"
	Income    AccountType = "INCOME"
	Expense   AccountType = "EXPENSE"
)

func (t AccountType) NormalSide() Side {
	switch t {
	case Asset, Expense:
		return Debit
	case Liability, Equity, Income:
		return Credit
	default:
		return ""
	}
}

func (t AccountType) Technical() bool {
	return t == Equity || t == Income || t == Expense
}

type Account struct {
	ID, Code string
	Type     AccountType
}

func (a Account) Validate() error {
	if !ValidID(a.ID) || !ValidCode(a.Code) || a.Type.NormalSide() == "" {
		return ErrInvalid
	}
	return nil
}

type Entry struct {
	AccountID string
	Side      Side
	Amount    money.Money
}

type Posting struct {
	SourceKind, SourceID, BusinessDate string
	Entries                            []Entry
}

func (p Posting) Validate() error {
	if !ValidCode(p.SourceKind) || !ValidID(p.SourceID) || !ValidDate(p.BusinessDate) || len(p.Entries) < 2 {
		return ErrInvalid
	}
	var net big.Int
	multipleAccounts := false
	for _, entry := range p.Entries {
		if entry.AccountID != p.Entries[0].AccountID {
			multipleAccounts = true
		}
		if !ValidID(entry.AccountID) || !entry.Amount.IsPositive() {
			return ErrInvalid
		}
		amount := big.NewInt(entry.Amount.Kopecks())
		switch entry.Side {
		case Debit:
			net.Add(&net, amount)
		case Credit:
			net.Sub(&net, amount)
		default:
			return ErrInvalid
		}
	}
	if !multipleAccounts || net.Sign() != 0 {
		return ErrInvalid
	}
	return nil
}

func (p Posting) Reverse() Posting {
	p.Entries = slices.Clone(p.Entries)
	for i := range p.Entries {
		p.Entries[i].Side = p.Entries[i].Side.Opposite()
	}
	return p
}
