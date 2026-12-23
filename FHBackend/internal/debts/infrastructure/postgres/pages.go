package debtdb

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/platform/validation"
)

type pageRequest struct {
	owner, cursor pgtype.UUID
	limit         int32
}

func newPage(owner string, f daily.Filter) (pageRequest, error) {
	n, err := f.PageSize()
	if err != nil {
		return pageRequest{}, err
	}
	user, err := requiredID(owner)
	if err != nil {
		return pageRequest{}, err
	}
	p := pageRequest{owner: user, limit: int32(n)}
	if f.Cursor != "" {
		p.cursor, err = requiredID(f.Cursor)
		if err != nil {
			return pageRequest{}, validation.Field(err, "cursor", validation.Invalid)
		}
	}
	return p, nil
}

func (p pageRequest) selectIDs(ids []pgtype.UUID, err error) ([]pgtype.UUID, daily.Pagination, error) {
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, daily.Pagination{}, validation.Field(daily.ErrInvalid, "cursor", validation.Invalid)
	}
	if err != nil {
		return nil, daily.Pagination{}, dbError(err)
	}
	if len(ids) <= int(p.limit) {
		return ids, daily.Pagination{}, nil
	}
	return ids[:p.limit], daily.Pagination{HasMore: true, NextCursor: ids[p.limit-1].String()}, nil
}

func (s *Store) DebtPage(ctx context.Context, owner string, f daily.Filter) (daily.Page[debts.Debt], error) {
	var empty daily.Page[debts.Debt]
	p, err := newPage(owner, f)
	if err != nil {
		return empty, err
	}
	ids, pagination, err := p.selectIDs(s.q.DebtPageIDs(ctx, dbgen.DebtPageIDsParams{
		OwnerID: p.owner, CursorID: p.cursor, MaxRows: p.limit + 1,
	}))
	if err != nil {
		return empty, err
	}
	page := daily.Page[debts.Debt]{Items: make([]debts.Debt, 0, len(ids)), Pagination: pagination}
	if len(ids) == 0 {
		return page, nil
	}
	rows, err := s.q.DebtDetails(ctx, dbgen.DebtDetailsParams{OwnerID: p.owner, Ids: ids})
	if err != nil {
		return empty, dbError(err)
	}
	for _, row := range rows {
		d, err := decodeDebt(dbgen.DebtStateRow(row))
		if err != nil {
			return empty, err
		}
		page.Items = append(page.Items, d)
	}
	return page, nil
}

func (s *Store) ScenarioPage(ctx context.Context, owner string, f daily.Filter) (daily.Page[debts.Scenario], error) {
	var empty daily.Page[debts.Scenario]
	p, err := newPage(owner, f)
	if err != nil {
		return empty, err
	}
	ids, pagination, err := p.selectIDs(s.q.ScenarioPageIDs(ctx, dbgen.ScenarioPageIDsParams{
		OwnerID: p.owner, CursorID: p.cursor, MaxRows: p.limit + 1,
	}))
	if err != nil {
		return empty, err
	}
	page := daily.Page[debts.Scenario]{Items: make([]debts.Scenario, 0, len(ids)), Pagination: pagination}
	if len(ids) == 0 {
		return page, nil
	}
	rows, err := s.q.ScenarioDetails(ctx, dbgen.ScenarioDetailsParams{OwnerID: p.owner, Ids: ids})
	if err != nil {
		return empty, dbError(err)
	}
	for _, row := range rows {
		var v debts.Scenario
		if err := json.Unmarshal(row, &v); err != nil {
			return empty, err
		}
		page.Items = append(page.Items, v)
	}
	return page, nil
}
