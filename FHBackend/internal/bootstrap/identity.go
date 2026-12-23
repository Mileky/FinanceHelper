package bootstrap

import (
	"log/slog"

	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/identity/infrastructure/access"
	"FinanceHelperBackend/internal/identity/infrastructure/mail"
	"FinanceHelperBackend/internal/identity/infrastructure/password"
	identitydb "FinanceHelperBackend/internal/identity/infrastructure/postgres"
	"FinanceHelperBackend/internal/platform/config"
)

type identityAPI struct {
	service  *application.Service
	verifier *access.Verifier
	limit    int
}

func newIdentity(pool *pgxpool.Pool, c config.Identity, logger *slog.Logger) (*identityAPI, *mailQueue, error) {
	signer, verifier, err := access.Load(c.ActiveKID, c.PrivateFile, c.PublicDir, c.Issuer, c.Audience)
	if err != nil {
		return nil, nil, err
	}
	q := newMailQueue(mail.New(c.MailpitInCompose), logger)
	svc := application.New(identitydb.New(pool), password.New(), signer, q)
	return &identityAPI{service: svc, verifier: verifier, limit: c.AttemptsPerMinute}, q, nil
}
