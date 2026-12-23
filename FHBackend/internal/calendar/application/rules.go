package application

import (
	"context"
	"errors"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/calendar/domain"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (u session) validateSpec(ctx context.Context, spec *RuleSpec) (string, error) {
	spec.Name = strings.TrimSpace(spec.Name)
	switch {
	case spec.Name == "":
		return "", validation.Field(daily.ErrInvalid, "name", validation.Required)
	case !utf8.ValidString(spec.Name) || utf8.RuneCountInString(spec.Name) > 120 || strings.IndexFunc(spec.Name, unicode.IsControl) >= 0:
		return "", validation.Field(daily.ErrInvalid, "name", validation.Invalid)
	case !ledger.ValidID(spec.AccountID):
		return "", validation.Field(daily.ErrInvalid, "account_id", validation.InvalidID)
	case !spec.Amount.IsPositive():
		return "", validation.Field(daily.ErrInvalid, "amount", validation.Positive)
	case spec.Direction != daily.Income && spec.Direction != daily.Expense:
		return "", validation.Field(daily.ErrInvalid, "direction", validation.Invalid)
	case spec.AmountMode != "FIXED" && spec.AmountMode != "ESTIMATED":
		return "", validation.Field(daily.ErrInvalid, "amount_mode", validation.Invalid)
	}
	if err := spec.Validate(); err != nil {
		return "", errors.Join(daily.ErrInvalid, err)
	}
	today, err := domain.LocalDate(u.At, spec.Timezone)
	if err != nil {
		return "", validation.Field(daily.ErrInvalid, "timezone", validation.Invalid)
	}
	if _, err := u.Snapshot(ctx, spec.Direction, spec.Category); err != nil {
		if errors.Is(err, daily.ErrInvalid) {
			return "", validation.Field(err, "category", validation.Invalid)
		}
		return "", err
	}
	accounts, err := u.Accounts.LockAccounts(ctx, u.Owner, []string{spec.AccountID})
	if err != nil {
		return "", err
	}
	if accounts[spec.AccountID].Archived {
		return "", daily.ErrArchived
	}
	return today, nil
}

func (s *Service) Create(ctx context.Context, p identity.Principal, meta daily.Metadata, in RuleSpec) (Rule, error) {
	return mutate(ctx, s, p, meta, "create", "", in, func(ctx context.Context, u session) (Rule, error) {
		spec := in
		if spec.Timezone == "" {
			spec.Timezone = u.Timezone
		}
		today, err := u.validateSpec(ctx, &spec)
		if err != nil {
			return Rule{}, err
		}
		date, _ := time.Parse(time.DateOnly, today)
		earliest := date.AddDate(-10, 0, 0).Format(time.DateOnly)
		r := Rule{RuleSpec: spec, ID: u.CommandID, Status: "ACTIVE", Revision: 1, EffectiveFrom: max(earliest, spec.StartDate)}
		if _, ok := r.Next(r.EffectiveFrom); !ok {
			return Rule{}, validation.Field(daily.ErrInvalid, "start_date", validation.OutOfRange)
		}
		return u.save(ctx, r, today)
	})
}

func (u session) save(ctx context.Context, r Rule, today string) (Rule, error) {
	if err := u.store.SaveRule(ctx, u.Owner, r); err != nil {
		return Rule{}, err
	}
	if err := materialize(ctx, u.store, u.Owner, r, "", today); err != nil {
		return Rule{}, err
	}
	return r, nil
}

func (s *Service) Update(ctx context.Context, p identity.Principal, meta daily.Metadata, id string, in UpdateInput) (Rule, error) {
	return s.revise(ctx, p, meta, id, "UPDATE", in)
}

func (s *Service) Change(ctx context.Context, p identity.Principal, meta daily.Metadata, id, action string, in ChangeInput) (Rule, error) {
	if action != "PAUSE" && action != "RESUME" && action != "CANCEL" {
		return Rule{}, daily.ErrInvalid
	}
	return s.revise(ctx, p, meta, id, action, UpdateInput{ChangeInput: in})
}

func (s *Service) revise(ctx context.Context, p identity.Principal, meta daily.Metadata, id, action string, in UpdateInput) (Rule, error) {
	switch {
	case !ledger.ValidID(id):
		return Rule{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	case !ledger.ValidDate(in.EffectiveFrom):
		return Rule{}, validation.Field(daily.ErrInvalid, "effective_from", validation.InvalidDate)
	case in.ExpectedRevision < 1:
		return Rule{}, validation.Field(daily.ErrInvalid, "expected_revision", validation.Positive)
	}
	return mutate(ctx, s, p, meta, "rule."+action, id, in, func(ctx context.Context, u session) (Rule, error) {
		if err := u.store.LockRule(ctx, u.Owner, id); err != nil {
			return Rule{}, err
		}
		r, err := u.store.Rule(ctx, u.Owner, id)
		if err != nil {
			return Rule{}, err
		}
		if r.Revision != in.ExpectedRevision || r.Status == "CANCELLED" {
			return Rule{}, daily.ErrConflict
		}
		today, err := domain.LocalDate(u.At, r.Timezone)
		if err != nil {
			return Rule{}, daily.ErrInvalid
		}
		previous := r
		if in.EffectiveFrom < today || in.EffectiveFrom > horizon(today) {
			return Rule{}, validation.Field(daily.ErrInvalid, "effective_from", validation.OutOfRange)
		}
		switch action {
		case "UPDATE":
			if r.Status != "ACTIVE" {
				return Rule{}, daily.ErrConflict
			}
			if in.EffectiveFrom == today {
				return Rule{}, validation.Field(daily.ErrInvalid, "effective_from", validation.OutOfRange)
			}
			next := in.RuleSpec
			if next.Timezone == "" {
				next.Timezone = r.Timezone
			}
			today, err = u.validateSpec(ctx, &next)
			if err != nil {
				return Rule{}, err
			}
			if _, ok := next.Next(in.EffectiveFrom); in.EffectiveFrom <= today || !ok {
				return Rule{}, validation.Field(daily.ErrInvalid, "effective_from", validation.OutOfRange)
			}
			r.RuleSpec = next
		case "PAUSE":
			if r.Status != "ACTIVE" {
				return Rule{}, daily.ErrConflict
			}
			r.Status = "PAUSED"
		case "RESUME":
			if r.Status != "PAUSED" || in.EffectiveFrom < r.EffectiveFrom {
				return Rule{}, daily.ErrConflict
			}
			if _, err := u.validateSpec(ctx, &r.RuleSpec); err != nil {
				return Rule{}, err
			}
			if _, ok := r.Next(in.EffectiveFrom); !ok {
				return Rule{}, validation.Field(daily.ErrInvalid, "effective_from", validation.OutOfRange)
			}
			r.Status = "ACTIVE"
		case "CANCEL":
			r.Status = "CANCELLED"
		}
		if previous.Status == "ACTIVE" && previous.EffectiveFrom < in.EffectiveFrom {
			cutover, _ := time.Parse(time.DateOnly, in.EffectiveFrom)
			last := cutover.AddDate(0, 0, -1).Format(time.DateOnly)
			if err := addRange(ctx, u.store, u.Owner, previous, previous.EffectiveFrom, last); err != nil {
				return Rule{}, err
			}
		}
		r.Revision++
		r.EffectiveFrom = in.EffectiveFrom
		return u.save(ctx, r, today)
	})
}
