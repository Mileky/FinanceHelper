package notifications

import (
	"context"
	"fmt"
	"strings"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/notifications/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
)

func OfferRedirect(ctx context.Context, tx pgx.Tx, owner, offerID, closedDebtID, title, firstMonth string, amount money.Money) error {
	q := dbgen.New(tx)
	id := postgres.EntityID(owner)
	cfg, err := (&Service{}).readSettings(ctx, q, id)
	if err != nil {
		return err
	}
	return insert(ctx, q, id, cfg, signal{
		Category: "PAYMENTS", Kind: "REDIRECT_AVAILABLE", EntityType: "DEBT_REDIRECT", EntityID: offerID,
		Detail: closedDebtID, Target: "/debt-redirects/" + offerID,
		Text: fmt.Sprintf("Долг «%s» закрыт. С %s освобождается %s ₽ в месяц. Рассчитайте выгоду переноса платежа на другой долг.", title, firstMonth, strings.Replace(amount.String(), ".", ",", 1)),
	})
}

func CloseRedirect(ctx context.Context, tx pgx.Tx, owner, offerID string) error {
	return replace(ctx, dbgen.New(tx), dbgen.OpenSignalsParams{
		OwnerID: postgres.EntityID(owner), EntityTypes: []string{"DEBT_REDIRECT"}, Resource: postgres.EntityID(offerID),
	}, Settings{}, nil)
}
