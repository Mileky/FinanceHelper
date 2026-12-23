package postgres

import (
	"context"
	"errors"

	"FinanceHelperBackend/internal/health/infrastructure/postgres/internal/dbgen"
	"github.com/jackc/pgx/v5/pgxpool"
)

type Probe struct{ q *dbgen.Queries }

func NewProbe(pool *pgxpool.Pool) *Probe {
	return &Probe{q: dbgen.New(pool)}
}

func (p *Probe) Ping(ctx context.Context) error {
	ready, err := p.q.CheckReadiness(ctx)
	if err != nil {
		return err
	}
	if !ready {
		return errors.New("required PostgreSQL extension missing")
	}
	return nil
}
