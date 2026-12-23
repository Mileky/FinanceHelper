package imports

import (
	"context"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/validation"
)

func validText(v string, n int) bool {
	return strings.TrimSpace(v) != "" && utf8.ValidString(v) && utf8.RuneCountInString(v) <= n && strings.IndexFunc(v, unicode.IsControl) < 0
}

func matches(t Template, file statement.Inspection) bool {
	return t.Format == file.Format && slices.Equal(t.Headers, file.Headers)
}

func (s *Service) Inspect(ctx context.Context, p identity.Principal, name string, data []byte, opts statement.Options) (Inspection, error) {
	file, err := statement.Inspect(ctx, name, data, opts)
	if err != nil {
		return Inspection{}, err
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Inspection, error) {
		out := Inspection{File: file, Templates: []Template{}}
		for cursor := ""; ; {
			ts, err := u.store.Templates(ctx, u.Owner, cursor, 100)
			if err != nil {
				return Inspection{}, err
			}
			for _, t := range ts {
				if matches(t, file) {
					out.Templates = append(out.Templates, t)
				}
				if len(out.Templates) >= 100 {
					return out, nil
				}
			}
			if len(ts) < 100 {
				return out, nil
			}
			cursor = ts[len(ts)-1].ID
		}
	})
}

func (s *Service) Template(ctx context.Context, p identity.Principal, id string) (Template, error) {
	if !ledger.ValidID(id) {
		return Template{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Template, error) { return u.store.Template(ctx, u.Owner, id) })
}
func (s *Service) Templates(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Template], error) {
	n, err := f.PageSize()
	if err != nil {
		return daily.Page[Template]{}, err
	}
	if f.Cursor != "" && !ledger.ValidID(f.Cursor) {
		return daily.Page[Template]{}, validation.Field(daily.ErrInvalid, "cursor", validation.Invalid)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Template], error) {
		list, err := u.store.Templates(ctx, u.Owner, f.Cursor, n+1)
		if err != nil {
			return daily.Page[Template]{}, err
		}
		return page(list, n, func(v Template) string { return v.ID }), nil
	})
}

func (s *Service) SaveTemplate(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in TemplateInput) (Template, error) {
	if !validText(in.Name, 120) {
		return Template{}, validation.Field(daily.ErrInvalid, "name", validation.Invalid)
	}
	if id == "" && in.ExpectedRevision != 0 {
		return Template{}, validation.Field(daily.ErrInvalid, "expected_revision", validation.Unexpected)
	}
	if id != "" {
		if err := validateRevision(id, in.ExpectedRevision); err != nil {
			return Template{}, err
		}
	}
	if (in.Format != "CSV" && in.Format != "XLSX") || in.Format == "CSV" && in.Options.Sheet != "" ||
		in.Format == "XLSX" && (in.Options.Encoding != "" || in.Options.Delimiter != "") ||
		in.Options.Validate() != nil || in.Mapping.ValidateWidth(len(in.Headers)) != nil {
		return Template{}, statement.ErrMapping
	}
	for _, h := range in.Headers {
		if utf8.RuneCountInString(h) > 256 || strings.IndexFunc(h, unicode.IsControl) >= 0 {
			return Template{}, statement.ErrMapping
		}
	}
	return mutate(ctx, s, p, m, "template", id, in, func(ctx context.Context, u session) (Template, error) {
		t := Template{ID: u.CommandID, Revision: 1, Name: strings.TrimSpace(in.Name), Format: in.Format,
			Options: in.Options, Headers: in.Headers, Mapping: in.Mapping}
		if id != "" {
			old, err := u.store.Template(ctx, u.Owner, id)
			if err != nil {
				return Template{}, err
			}
			if old.Revision != in.ExpectedRevision {
				return Template{}, daily.ErrConflict
			}
			t.ID = id
			t.Revision = old.Revision + 1
		}
		return t, u.store.SaveTemplate(ctx, u.Owner, t)
	})
}

func (s *Service) DeleteTemplate(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in DeleteInput) (Template, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Template{}, err
	}
	return mutate(ctx, s, p, m, "template.delete", id, in, func(ctx context.Context, u session) (Template, error) {
		t, err := u.store.Template(ctx, u.Owner, id)
		if err != nil {
			return Template{}, err
		}
		if t.Revision != in.ExpectedRevision {
			return Template{}, daily.ErrConflict
		}
		t.Deleted = true
		t.Revision++
		return t, u.store.SaveTemplate(ctx, u.Owner, t)
	})
}
