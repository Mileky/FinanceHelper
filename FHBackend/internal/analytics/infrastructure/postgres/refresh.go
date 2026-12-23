package analyticsdb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/analytics/actuals"
	"FinanceHelperBackend/internal/analytics/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/postgres"
)

func (s *Store) Refresh(ctx context.Context, owner string) error {
	id := postgres.UUID(owner)
	months, err := s.q.Pending(ctx, id)
	if err != nil {
		return err
	}
	for _, month := range months {
		claim, err := s.q.ClaimRefresh(ctx, dbgen.ClaimRefreshParams{OwnerID: id, YearMonth: month})
		if errors.Is(err, pgx.ErrNoRows) {
			continue
		}
		if err != nil {
			return err
		}
		if err := s.rebuild(ctx, claim); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) RecoverExpired(ctx context.Context) (bool, error) {
	claim, err := s.q.ClaimExpiredRefresh(ctx)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return true, s.rebuild(ctx, dbgen.ClaimRefreshRow(claim))
}

func (s *Store) rebuild(ctx context.Context, claim dbgen.ClaimRefreshRow) error {
	id, month := claim.OwnerID, claim.YearMonth
	err := s.snapshot(ctx, func(ctx context.Context, tx pgx.Tx) error {
		q := dbgen.New(tx)
		state, err := q.ReadMonth(ctx, dbgen.ReadMonthParams{OwnerID: id, YearMonth: month})
		if errors.Is(err, pgx.ErrNoRows) || err == nil && (state.SourceVersion != claim.SourceVersion ||
			!state.RefreshUntil.Time.Equal(claim.RefreshUntil.Time)) {
			return nil
		}
		if err != nil {
			return err
		}
		report, err := actuals.Get(ctx, tx, id.String(), month.Time, actuals.Filter{})
		if err != nil {
			return err
		}
		if state.Failed {
			ok, err := actuals.Check(ctx, tx, id.String(), month.Time, report)
			if err != nil {
				return err
			}
			if !ok {
				return errMismatch
			}
		}
		data, err := json.Marshal(report)
		if err != nil {
			return err
		}
		_, err = q.FinishRefresh(ctx, dbgen.FinishRefreshParams{
			OwnerID: id, YearMonth: month, SourceVersion: claim.SourceVersion, RefreshUntil: claim.RefreshUntil, Snapshot: data,
		})
		return err
	})
	if err == nil || errors.Is(ctx.Err(), context.Canceled) {
		return err
	}
	cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
	defer cancel()
	markErr := s.q.FailRefresh(cleanup, dbgen.FailRefreshParams{
		OwnerID: id, YearMonth: month, SourceVersion: claim.SourceVersion, RefreshUntil: claim.RefreshUntil,
	})
	if errors.Is(err, money.ErrRange) || errors.Is(err, errMismatch) {
		return markErr
	}
	return errors.Join(err, markErr)
}
