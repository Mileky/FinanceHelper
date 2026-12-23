package dailydb

import (
	"context"
	"errors"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/daily/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
)

var _ daily.CategoryStore = (*Store)(nil)

func systemCategory(row dbgen.SystemCategory) daily.SystemCategory {
	return daily.SystemCategory{
		Code: row.Code, Kind: row.Kind, Name: row.Name, DefaultNecessity: row.DefaultNecessity,
	}
}

func userCategory(row dbgen.UserCategory) daily.UserCategory {
	return daily.UserCategory{
		ID: row.ID.String(), Kind: row.Kind, Name: row.Name, SystemCode: row.SystemCategoryCode,
		DefaultNecessity: row.DefaultNecessity, Revision: row.Revision, Archived: row.ArchivedAt.Valid,
	}
}

func classificationRule(row dbgen.ClassificationRule) daily.Rule {
	return daily.Rule{
		ID: row.ID.String(), UserCategoryID: row.TargetUserCategoryID.String(),
		Merchant: row.Merchant, Description: row.Description, MCC: row.Mcc,
		Priority: row.Priority, Enabled: row.Enabled, Revision: row.Revision,
	}
}

func afterCategoryID(cursor string) pgtype.UUID {
	if cursor == "" {
		return pgtype.UUID{Valid: true}
	}
	return platformdb.EntityID(cursor)
}

func (s *Store) GetSystemCategory(ctx context.Context, code string) (daily.SystemCategory, error) {
	row, err := s.q.GetSystemCategory(ctx, code)
	if err != nil {
		return daily.SystemCategory{}, dbError(err)
	}
	return systemCategory(row), nil
}

func (s *Store) ListSystemCategories(ctx context.Context, f daily.Filter) ([]daily.SystemCategory, error) {
	rows, err := s.q.ListSystemCategories(ctx, dbgen.ListSystemCategoriesParams{
		AfterCode: f.Cursor, CategoryKind: f.Kind, MaxRows: int32(f.Limit + 1),
	})
	if err != nil {
		return nil, dbError(err)
	}
	out := make([]daily.SystemCategory, len(rows))
	for i, r := range rows {
		out[i] = systemCategory(r)
	}
	return out, nil
}

func (s *Store) GetUserCategory(ctx context.Context, owner, id string) (daily.UserCategory, error) {
	row, err := s.q.GetUserCategory(ctx, dbgen.GetUserCategoryParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)})
	if err != nil {
		return daily.UserCategory{}, dbError(err)
	}
	return userCategory(row), nil
}

func (s *Store) ListUserCategories(ctx context.Context, owner string, f daily.Filter) ([]daily.UserCategory, error) {
	rows, err := s.q.ListUserCategories(ctx, dbgen.ListUserCategoriesParams{
		OwnerID: platformdb.EntityID(owner), AfterID: afterCategoryID(f.Cursor), CategoryKind: f.Kind,
		IncludeArchived: f.IncludeArchived, MaxRows: int32(f.Limit + 1),
	})
	if err != nil {
		return nil, dbError(err)
	}
	out := make([]daily.UserCategory, len(rows))
	for i, r := range rows {
		out[i] = userCategory(r)
	}
	return out, nil
}

func (s *Store) SaveCategory(ctx context.Context, owner string, c daily.UserCategory) (daily.UserCategory, error) {
	uid, id := platformdb.EntityID(owner), platformdb.EntityID(c.ID)
	var row dbgen.UserCategory
	var err error
	switch {
	case c.ID == "":
		row, err = s.q.CreateUserCategory(ctx, dbgen.CreateUserCategoryParams{
			OwnerID: uid, Name: c.Name, Kind: c.Kind, SystemCategoryCode: c.SystemCode, DefaultNecessity: c.DefaultNecessity,
		})
	case c.Archived:
		row, err = s.q.ArchiveUserCategory(ctx, dbgen.ArchiveUserCategoryParams{OwnerID: uid, ID: id, Revision: c.Revision})
		if err == nil {
			err = s.q.DisableCategoryRules(ctx, dbgen.DisableCategoryRulesParams{OwnerID: uid, TargetUserCategoryID: id})
		}
	default:
		row, err = s.q.UpdateUserCategory(ctx, dbgen.UpdateUserCategoryParams{
			OwnerID: uid, ID: id, Revision: c.Revision, Name: c.Name, Kind: c.Kind,
			SystemCategoryCode: c.SystemCode, DefaultNecessity: c.DefaultNecessity,
		})
	}
	if errors.Is(err, pgx.ErrNoRows) {
		old, lookup := s.GetUserCategory(ctx, owner, c.ID)
		if lookup != nil {
			return daily.UserCategory{}, lookup
		}
		if old.Archived {
			return daily.UserCategory{}, daily.ErrArchived
		}
		return daily.UserCategory{}, daily.ErrConflict
	}
	if err != nil {
		return daily.UserCategory{}, dbError(err)
	}
	return userCategory(row), nil
}

func (s *Store) GetRule(ctx context.Context, owner, id string) (daily.Rule, error) {
	row, err := s.q.GetClassificationRule(ctx, dbgen.GetClassificationRuleParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)})
	if err != nil {
		return daily.Rule{}, dbError(err)
	}
	return classificationRule(row), nil
}

func ruleList(rows []dbgen.ClassificationRule, err error) ([]daily.Rule, error) {
	if err != nil {
		return nil, dbError(err)
	}
	out := make([]daily.Rule, len(rows))
	for i, r := range rows {
		out[i] = classificationRule(r)
	}
	return out, nil
}

func (s *Store) ListRules(ctx context.Context, owner string, f daily.Filter) ([]daily.Rule, error) {
	return ruleList(s.q.ListClassificationRules(ctx, dbgen.ListClassificationRulesParams{
		OwnerID: platformdb.EntityID(owner), AfterID: afterCategoryID(f.Cursor), CategoryKind: f.Kind, MaxRows: int32(f.Limit + 1),
	}))
}

func (s *Store) MatchingRules(ctx context.Context, owner, kind, merchant, description, mcc string) ([]daily.Rule, error) {
	return ruleList(s.q.MatchingRules(ctx, dbgen.MatchingRulesParams{
		OwnerID: platformdb.EntityID(owner), Kind: kind, Merchant: merchant, Description: description, Mcc: mcc,
	}))
}

func (s *Store) SaveRule(ctx context.Context, owner string, r daily.Rule) (daily.Rule, error) {
	var row dbgen.ClassificationRule
	var err error
	if r.ID == "" {
		row, err = s.q.CreateClassificationRule(ctx, dbgen.CreateClassificationRuleParams{
			OwnerID: platformdb.EntityID(owner), TargetUserCategoryID: platformdb.EntityID(r.UserCategoryID), Merchant: r.Merchant,
			Description: r.Description, Mcc: r.MCC, Priority: r.Priority, Enabled: r.Enabled,
		})
	} else {
		row, err = s.q.UpdateClassificationRule(ctx, dbgen.UpdateClassificationRuleParams{
			OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(r.ID), TargetUserCategoryID: platformdb.EntityID(r.UserCategoryID),
			Merchant: r.Merchant, Description: r.Description, Mcc: r.MCC, Priority: r.Priority, Enabled: r.Enabled, Revision: r.Revision,
		})
	}
	return s.ruleResult(ctx, owner, r.ID, row, err)
}

func (s *Store) DisableRule(ctx context.Context, owner, id string, revision int64) (daily.Rule, error) {
	row, err := s.q.DisableClassificationRule(ctx, dbgen.DisableClassificationRuleParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id), Revision: revision})
	return s.ruleResult(ctx, owner, id, row, err)
}

func (s *Store) ruleResult(ctx context.Context, owner, id string, row dbgen.ClassificationRule, err error) (daily.Rule, error) {
	if errors.Is(err, pgx.ErrNoRows) {
		if _, lookup := s.GetRule(ctx, owner, id); lookup != nil {
			return daily.Rule{}, lookup
		}
		return daily.Rule{}, daily.ErrConflict
	}
	if err != nil {
		return daily.Rule{}, dbError(err)
	}
	return classificationRule(row), nil
}
