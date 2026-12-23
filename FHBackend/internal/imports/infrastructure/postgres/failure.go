package importdb

import (
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5/pgconn"

	"FinanceHelperBackend/internal/imports/application"
	"FinanceHelperBackend/internal/platform/postgres"
)

func Failure(err error) (string, *imports.Reduction) {
	if errors.Is(err, postgres.ErrCommitUnknown) {
		return "", nil
	}
	if db, ok := errors.AsType[*pgconn.PgError](err); ok {
		if db.Code == "PFA01" {
			var preview imports.Reduction
			if json.Unmarshal([]byte(db.Detail), &preview) == nil && len(preview.Token) == 64 && len(preview.Items) > 0 {
				return "ALLOCATION_CONFIRMATION_REQUIRED", &preview
			}
		}
		if db.Code == "23514" || db.Code == "23503" || db.Code == "23505" {
			return "CONSTRAINT_CONFLICT", nil
		}
	}
	return imports.Failure(err), nil
}
