package importauth

import (
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
)

type Grant struct{ owner, batch string }

func Confirmed(owner, batch string) Grant { return Grant{owner: owner, batch: batch} }

func (g Grant) Batch() string { return g.batch }
func (g Grant) Allows(actor identity.Principal) bool {
	return ledger.ValidID(g.owner) && ledger.ValidID(g.batch) && actor.UserID == g.owner && actor.SessionID == ""
}
