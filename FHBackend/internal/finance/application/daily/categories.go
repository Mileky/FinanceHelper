package daily

import (
	"context"
	"errors"
	"regexp"
	"strings"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type CategoryStore interface {
	GetSystemCategory(context.Context, string) (SystemCategory, error)
	ListSystemCategories(context.Context, Filter) ([]SystemCategory, error)
	GetUserCategory(context.Context, string, string) (UserCategory, error)
	ListUserCategories(context.Context, string, Filter) ([]UserCategory, error)
	SaveCategory(context.Context, string, UserCategory) (UserCategory, error)
	GetRule(context.Context, string, string) (Rule, error)
	ListRules(context.Context, string, Filter) ([]Rule, error)
	SaveRule(context.Context, string, Rule) (Rule, error)
	DisableRule(context.Context, string, string, int64) (Rule, error)
	MatchingRules(ctx context.Context, owner, kind, merchant, description, mcc string) ([]Rule, error)
}

type SystemCategory struct {
	Code             string `json:"code"`
	Kind             string `json:"kind"`
	Name             string `json:"name"`
	DefaultNecessity bool   `json:"default_necessity"`
}

type UserCategory struct {
	ID               string `json:"id"`
	Name             string `json:"name"`
	Kind             string `json:"kind"`
	SystemCode       string `json:"system_code"`
	DefaultNecessity bool   `json:"default_necessity"`
	Revision         int64  `json:"revision"`
	Archived         bool   `json:"archived"`
}

type CategoryInput struct {
	Name             string `json:"name"`
	Kind             string `json:"kind"`
	SystemCode       string `json:"system_code"`
	DefaultNecessity *bool  `json:"default_necessity,omitempty"`
	ExpectedRevision int64  `json:"expected_revision,omitempty"`
}

type CategoryRef struct {
	SystemCode     string `json:"system_code,omitempty"`
	UserCategoryID string `json:"user_category_id,omitempty"`
}

type CategorySnapshot struct {
	SystemCode       string `json:"system_code"`
	UserCategoryID   string `json:"user_category_id,omitempty"`
	Label            string `json:"label"`
	DefaultNecessity bool   `json:"default_necessity"`
}

var categoryCode = regexp.MustCompile(`^[A-Z][A-Z0-9_]{0,63}$`)

func categoryKind(kind string) bool { return kind == Income || kind == Expense }

func categoryFilter(f Filter, system, allowArchive bool) (Filter, error) {
	limit, err := f.PageSize()
	if err != nil {
		return Filter{}, err
	}
	if f.Kind != "" && !categoryKind(f.Kind) {
		return Filter{}, validation.Field(ErrInvalid, "kind", validation.Invalid)
	}
	if f.IncludeArchived && !allowArchive {
		return Filter{}, validation.Field(ErrInvalid, "include_archived", validation.Unexpected)
	}
	if f.Cursor != "" && ((system && !categoryCode.MatchString(f.Cursor)) || (!system && !ledger.ValidID(f.Cursor))) {
		return Filter{}, validation.Field(ErrInvalid, "cursor", validation.Invalid)
	}
	f.Limit = limit
	return f, nil
}

func categoryPage[T any](items []T, limit int, cursor func(T) string, err error) (Page[T], error) {
	if err != nil {
		return Page[T]{}, err
	}
	if items == nil {
		items = []T{}
	}
	page := Page[T]{Items: items}
	if len(items) > limit {
		page.Items = items[:limit]
		page.Pagination = Pagination{HasMore: true, NextCursor: cursor(items[limit-1])}
	}
	return page, nil
}

func (s *Service) SystemCategories(ctx context.Context, actor identity.Principal, filter Filter) (Page[SystemCategory], error) {
	f, err := categoryFilter(filter, true, false)
	if err != nil {
		return Page[SystemCategory]{}, err
	}
	return within(ctx, s, actor, func(ctx context.Context, u Session) (Page[SystemCategory], error) {
		rows, err := u.Categories.ListSystemCategories(ctx, f)
		return categoryPage(rows, f.Limit, func(c SystemCategory) string { return c.Code }, err)
	})
}

func (s *Service) UserCategories(ctx context.Context, actor identity.Principal, filter Filter) (Page[UserCategory], error) {
	f, err := categoryFilter(filter, false, true)
	if err != nil {
		return Page[UserCategory]{}, err
	}
	return within(ctx, s, actor, func(ctx context.Context, u Session) (Page[UserCategory], error) {
		rows, err := u.Categories.ListUserCategories(ctx, u.Owner, f)
		return categoryPage(rows, f.Limit, func(c UserCategory) string { return c.ID }, err)
	})
}

func (s *Service) UserCategory(ctx context.Context, actor identity.Principal, id string) (UserCategory, error) {
	if !ledger.ValidID(id) {
		return UserCategory{}, validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, actor, func(ctx context.Context, u Session) (UserCategory, error) {
		return u.Categories.GetUserCategory(ctx, u.Owner, id)
	})
}

func (s *Service) CreateCategory(ctx context.Context, actor identity.Principal, meta Metadata, in CategoryInput) (UserCategory, error) {
	if in.ExpectedRevision != 0 {
		return UserCategory{}, validation.Field(ErrInvalid, "expected_revision", validation.Unexpected)
	}
	return s.saveCategory(ctx, actor, meta, "category.create", "", in)
}

func (s *Service) UpdateCategory(ctx context.Context, actor identity.Principal, meta Metadata, id string, in CategoryInput) (UserCategory, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return UserCategory{}, err
	}
	return s.saveCategory(ctx, actor, meta, "category.update", id, in)
}

func (s *Service) saveCategory(ctx context.Context, actor identity.Principal, meta Metadata, scope, id string, in CategoryInput) (UserCategory, error) {
	if !validText(in.Name, 100) || strings.TrimSpace(in.Name) == "" {
		return UserCategory{}, validation.Field(ErrInvalid, "name", validation.Invalid)
	}
	payload := struct {
		ID    string
		Input CategoryInput
	}{id, in}
	return mutate(ctx, s, actor, meta, scope, payload, func(ctx context.Context, u Session) (UserCategory, error) {
		if !categoryKind(in.Kind) {
			return UserCategory{}, validation.Field(ErrInvalid, "kind", validation.Invalid)
		}
		parent, err := u.parentCategory(ctx, in.Kind, in.SystemCode)
		if errors.Is(err, ErrInvalid) {
			return UserCategory{}, validation.Field(err, "system_code", validation.Invalid)
		}
		if err != nil {
			return UserCategory{}, err
		}
		category := UserCategory{
			ID: id, Name: strings.TrimSpace(in.Name), Kind: in.Kind, SystemCode: parent.Code,
			DefaultNecessity: parent.DefaultNecessity, Revision: in.ExpectedRevision,
		}
		if in.DefaultNecessity != nil {
			category.DefaultNecessity = *in.DefaultNecessity
		}
		if in.Kind == Income && category.DefaultNecessity {
			return UserCategory{}, validation.Field(ErrInvalid, "default_necessity", validation.Mismatch)
		}
		return u.Categories.SaveCategory(ctx, u.Owner, category)
	})
}

func (s *Service) ArchiveCategory(ctx context.Context, actor identity.Principal, meta Metadata, id string, expectedRevision int64) (UserCategory, error) {
	if err := validateRevision(id, expectedRevision); err != nil {
		return UserCategory{}, err
	}
	change := UserCategory{ID: id, Revision: expectedRevision, Archived: true}
	return mutate(ctx, s, actor, meta, "category.archive", change, func(ctx context.Context, u Session) (UserCategory, error) {
		return u.Categories.SaveCategory(ctx, u.Owner, change)
	})
}

func (u Session) parentCategory(ctx context.Context, kind, code string) (SystemCategory, error) {
	if !categoryKind(kind) || !categoryCode.MatchString(code) {
		return SystemCategory{}, ErrInvalid
	}
	c, err := u.Categories.GetSystemCategory(ctx, code)
	if errors.Is(err, ErrNotFound) || err == nil && c.Kind != kind {
		return SystemCategory{}, ErrInvalid
	}
	return c, err
}

func (u Session) activeCategory(ctx context.Context, id string) (UserCategory, error) {
	if !ledger.ValidID(id) {
		return UserCategory{}, ErrInvalid
	}
	c, err := u.Categories.GetUserCategory(ctx, u.Owner, id)
	if err != nil {
		return UserCategory{}, err
	}
	if c.Archived {
		return UserCategory{}, ErrArchived
	}
	return c, nil
}

func (u Session) Snapshot(ctx context.Context, kind string, ref CategoryRef) (CategorySnapshot, error) {
	if (ref.SystemCode == "") == (ref.UserCategoryID == "") {
		return CategorySnapshot{}, ErrInvalid
	}
	if ref.SystemCode != "" {
		c, err := u.parentCategory(ctx, kind, ref.SystemCode)
		if err != nil {
			return CategorySnapshot{}, err
		}
		return CategorySnapshot{SystemCode: c.Code, Label: c.Name, DefaultNecessity: c.DefaultNecessity}, nil
	}
	c, err := u.activeCategory(ctx, ref.UserCategoryID)
	if err != nil {
		return CategorySnapshot{}, err
	}
	if c.Kind != kind {
		return CategorySnapshot{}, ErrInvalid
	}
	return CategorySnapshot{SystemCode: c.SystemCode, UserCategoryID: c.ID, Label: c.Name, DefaultNecessity: c.DefaultNecessity}, nil
}
