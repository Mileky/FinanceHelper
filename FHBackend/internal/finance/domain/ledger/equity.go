package ledger

import "FinanceHelperBackend/internal/finance/domain/money"

func Opening(account, offset Account, amount money.Money, sourceID, businessDate string) (Posting, error) {
	return equityPosting("opening", account, offset, amount, sourceID, businessDate)
}

func Adjustment(account, offset Account, amount money.Money, sourceID, businessDate string) (Posting, error) {
	return equityPosting("adjustment", account, offset, amount, sourceID, businessDate)
}

func equityPosting(kind string, account, offset Account, amount money.Money, sourceID, businessDate string) (Posting, error) {
	if account.Validate() != nil || offset.Validate() != nil || account.ID == offset.ID ||
		account.Type.Technical() || offset.Type != Equity || offset.Code != "equity:"+kind || amount.IsZero() {
		return Posting{}, ErrInvalid
	}

	side := account.Type.NormalSide()
	if !amount.IsPositive() {
		side = side.Opposite()
	}
	amount = amount.Abs()
	p := Posting{
		SourceKind: kind, SourceID: sourceID, BusinessDate: businessDate,
		Entries: []Entry{
			{AccountID: account.ID, Side: side, Amount: amount},
			{AccountID: offset.ID, Side: side.Opposite(), Amount: amount},
		},
	}
	if err := p.Validate(); err != nil {
		return Posting{}, err
	}
	return p, nil
}
