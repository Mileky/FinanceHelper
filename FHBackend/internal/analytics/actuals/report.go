package actuals

import (
	"math/big"

	"FinanceHelperBackend/internal/finance/domain/money"
)

type Filter struct {
	AccountID      string
	SystemCode     string
	UserCategoryID string
	Necessary      *bool
}

type Report struct {
	Income          money.Money `json:"income"`
	Expenses        money.Money `json:"expenses"`
	Refunds         money.Money `json:"refunds"`
	Consumption     money.Money `json:"consumption"`
	Necessary       money.Money `json:"necessary"`
	Optional        money.Money `json:"optional"`
	Net             money.Money `json:"net"`
	CashIn          money.Money `json:"cash_in"`
	CashOut         money.Money `json:"cash_out"`
	CashFlow        money.Money `json:"cash_flow"`
	TransferIn      money.Money `json:"transfer_in"`
	TransferOut     money.Money `json:"transfer_out"`
	CreditPurchases money.Money `json:"credit_purchases"`
	CreditRefunds   money.Money `json:"credit_refunds"`
	DebtPayments    money.Money `json:"debt_payments"`
	Principal       money.Money `json:"principal"`
	Interest        money.Money `json:"interest"`
	Fees            money.Money `json:"fees"`
	Penalties       money.Money `json:"penalties"`
	Categories      []Category  `json:"categories"`
}

type Category struct {
	SystemCode     string      `json:"system_code"`
	UserCategoryID string      `json:"user_category_id,omitempty"`
	Label          string      `json:"label"`
	Amount         money.Money `json:"amount"`
	Necessary      money.Money `json:"necessary"`
	Optional       money.Money `json:"optional"`
	SharePercent   *string     `json:"share_percent,omitempty"`
}

func (r *Report) calculate() error {
	var err error
	if r.Consumption, err = r.Expenses.Sub(r.Refunds); err != nil {
		return err
	}
	if r.Optional, err = r.Consumption.Sub(r.Necessary); err != nil {
		return err
	}
	if r.Net, err = r.Income.Sub(r.Consumption); err != nil {
		return err
	}
	if r.DebtPayments, err = money.FromKopecks(r.Principal.Kopecks() + r.Interest.Kopecks() + r.Fees.Kopecks() + r.Penalties.Kopecks()); err != nil {
		return err
	}
	if r.CashIn, err = money.FromKopecks(r.Income.Kopecks() + r.Refunds.Kopecks() - r.CreditRefunds.Kopecks()); err != nil {
		return err
	}
	if r.CashOut, err = money.FromKopecks(r.Expenses.Kopecks() - r.CreditPurchases.Kopecks() + r.Principal.Kopecks()); err != nil {
		return err
	}
	r.CashFlow, err = r.CashIn.Sub(r.CashOut)
	return err
}

func share(part, total money.Money) *string {
	if !total.IsPositive() {
		return nil
	}
	ratio := big.NewRat(part.Kopecks(), total.Kopecks())
	text := ratio.Mul(ratio, big.NewRat(100, 1)).FloatString(2)
	if text == "-0.00" {
		text = "0.00"
	}
	return &text
}
