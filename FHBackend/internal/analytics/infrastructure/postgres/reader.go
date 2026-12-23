package analyticsdb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/analytics/actuals"
	"FinanceHelperBackend/internal/analytics/application"
	"FinanceHelperBackend/internal/analytics/indicators"
	"FinanceHelperBackend/internal/analytics/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/postgres"
)

type Store struct {
	q    *dbgen.Queries
	work *postgres.UnitOfWork[pgx.Tx, struct{}]
}

func New(pool *pgxpool.Pool) *Store {
	return &Store{q: dbgen.New(pool), work: postgres.NewUnitOfWork[pgx.Tx, struct{}](pool, func(tx pgx.Tx) pgx.Tx { return tx })}
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, id string) (bool, error) {
	return dbgen.New(pool).HasData(ctx, postgres.UUID(id))
}

type reader struct {
	tx        pgx.Tx
	q         *dbgen.Queries
	owner     string
	at, today time.Time
}

func (s *Store) snapshot(ctx context.Context, fn func(context.Context, pgx.Tx) error) error {
	_, err := s.work.WithinSnapshot(ctx, func(ctx context.Context, tx pgx.Tx) (struct{}, error) {
		return struct{}{}, fn(ctx, tx)
	})
	return err
}

func (s *Store) View(ctx context.Context, p identity.Principal, fn func(context.Context, analytics.Reader) error) error {
	return s.snapshot(ctx, func(ctx context.Context, tx pgx.Tx) error {
		u, err := daily.Authorize(ctx, dailydb.Bind(tx), p)
		if err != nil {
			return err
		}
		today, err := time.Parse(time.DateOnly, u.Today)
		if err != nil {
			return daily.ErrInvalid
		}
		return fn(ctx, &reader{tx: tx, q: dbgen.New(tx), owner: u.Owner, at: u.At.UTC(), today: today})
	})
}

func (r *reader) CheckFilter(ctx context.Context, f actuals.Filter) error {
	if f == (actuals.Filter{}) {
		return nil
	}
	ok, err := r.q.HasFilter(ctx, dbgen.HasFilterParams{OwnerID: postgres.UUID(r.owner), AccountID: postgres.UUID(f.AccountID), CategoryID: postgres.UUID(f.UserCategoryID), SystemCode: f.SystemCode})
	if err != nil {
		return err
	}
	if !ok {
		return daily.ErrNotFound
	}
	return nil
}

func (r *reader) Indicators(ctx context.Context, t time.Time, fact actuals.Report) (indicators.Report, error) {
	return indicators.Get(ctx, r.tx, r.owner, t, r.today, fact)
}

func (r *reader) Months(ctx context.Context, from, to time.Time, f actuals.Filter) ([]analytics.Month, error) {
	useCache := f == (actuals.Filter{})
	rows, err := r.q.PageMonths(ctx, dbgen.PageMonthsParams{
		OwnerID: postgres.UUID(r.owner), UseCache: useCache,
		FirstMonth: pgtype.Date{Time: from, Valid: true}, LastMonth: pgtype.Date{Time: to, Valid: true},
	})
	if err != nil {
		return nil, err
	}
	state := make(map[string]dbgen.PageMonthsRow, len(rows))
	for _, row := range rows {
		state[row.YearMonth.Time.Format("2006-01")] = row
	}
	var months []analytics.Month
	var firstLive, lastLive time.Time
	hasLive := false
	for t := from; !t.After(to); t = t.AddDate(0, 1, 0) {
		key := t.Format("2006-01")
		row := state[key]
		m := analytics.Month{Period: key, Freshness: freshness(row, r.at)}
		if useCache && !m.Freshness.Stale && row.ProjectionVersion > 0 {
			if json.Unmarshal(row.Snapshot, &m.Actual) == nil && m.Actual.Categories != nil {
				m.Freshness.Source = "PROJECTION"
			} else {
				m.Freshness.Status = "FAILED"
				m.Freshness.Stale = true
			}
		}
		if m.Freshness.Source == "LIVE" {
			if !hasLive {
				firstLive = t
				hasLive = true
			}
			lastLive = t
		}
		months = append(months, m)
	}
	if hasLive {
		live, err := actuals.Range(ctx, r.tx, r.owner, firstLive, lastLive, f)
		if err != nil {
			return nil, err
		}
		for i, m := range months {
			if m.Freshness.Source != "LIVE" {
				continue
			}
			report, ok := live[m.Period]
			if !ok {
				return nil, errors.New("incomplete monthly report")
			}
			months[i].Actual = report
			if m.Freshness.SourceVersion == 0 && (!report.Income.IsZero() || !report.Expenses.IsZero() ||
				!report.Refunds.IsZero() || !report.Principal.IsZero() || !report.TransferIn.IsZero() || !report.TransferOut.IsZero()) {
				months[i].Freshness.Stale = true
				months[i].Freshness.Status = "STALE"
			}
		}
	}
	return months, nil
}

func freshness(row dbgen.PageMonthsRow, at time.Time) analytics.Freshness {
	f := analytics.Freshness{Source: "LIVE", SourceVersion: row.SourceVersion, ProjectionVersion: row.ProjectionVersion, Status: "CURRENT", AsOf: at}
	if row.RefreshedAt.Valid {
		updated := row.RefreshedAt.Time.UTC()
		f.UpdatedAt = &updated
	}
	switch {
	case row.Refreshing:
		f.Status = "REFRESHING"
	case row.Failed:
		f.Status = "FAILED"
	case row.ProjectionVersion != row.SourceVersion:
		f.Status = "STALE"
	}
	f.Stale = f.Status != "CURRENT"
	return f
}
