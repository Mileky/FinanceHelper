package debts

import (
	"strings"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/domain/money"
)

func (d Debt) UnscheduledMinimum(month, asOf string, balance money.Money, minimum *money.Money) (debtcalc.MonthlyMinimum, error) {
	var paid money.Money
	links := d.statementLinks()
	for _, f := range d.Facts {
		if f.Kind != payment || links[f.ID] != "" || f.InstallmentID != "" || f.BusinessDate > asOf || !strings.HasPrefix(f.BusinessDate, month+"-") {
			continue
		}
		regular, err := f.Amount.Sub(f.EarlyAmount)
		if err != nil {
			return debtcalc.MonthlyMinimum{}, err
		}
		if err := addTo(&paid, regular); err != nil {
			return debtcalc.MonthlyMinimum{}, err
		}
	}
	return debtcalc.EstimateMinimum(minimum, balance, paid)
}
