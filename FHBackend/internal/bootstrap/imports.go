package bootstrap

import (
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/bootstrap/importjobs"
	"FinanceHelperBackend/internal/imports/application"
)

func NewImports(pool *pgxpool.Pool) *imports.Service { return importjobs.New(pool, nil, 0) }
