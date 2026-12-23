package budgets

import (
	"context"
	"errors"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

func CheckThresholds(ctx context.Context, store Store, ref MonthRef, at time.Time) (rangeErrors int, err error) {
	state, err := current(ctx, store, ref.Owner, ref.Month)
	if err != nil || state.Approved == nil {
		return 0, err
	}
	levels, err := calculateLevels(ctx, store, ref, *state.Approved, at)
	if errors.Is(err, money.ErrRange) {
		return 1, nil
	}
	if err != nil {
		return 0, err
	}
	return 0, store.SyncThresholds(ctx, ref, state.Approved.Revision, levels, at)
}

func calculateLevels(ctx context.Context, store Store, ref MonthRef, v Version, at time.Time) (map[string]string, error) {
	actual, err := store.Spend(ctx, ref.Owner, ref.Month)
	if err != nil {
		return nil, err
	}
	summary, err := buildSummary(ref.Month, State{Latest: &v, Approved: &v}, actual, at)
	if err != nil {
		return nil, err
	}
	return thresholdLevels(summary), nil
}
