package plans

import (
	"context"
	"errors"
	"reflect"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/platform/validation"
)

type session struct {
	daily.Session
	ports               Ports
	approved            int64
	cache               map[basis]*Snapshot
	protectedCategories map[string]bool
}

type basis struct {
	Horizon           int
	DebtScenarioID    string
	CommittedScenario bool
}

type action[T any] func(context.Context, session) (T, error)

func planningSession(ctx context.Context, actor daily.Session, ports Ports) (session, error) {
	revision, err := ports.Store.ApprovedRevision(ctx, actor.Owner)
	if err != nil {
		return session{}, err
	}
	return session{Session: actor, ports: ports, approved: revision, cache: make(map[basis]*Snapshot),
		protectedCategories: make(map[string]bool)}, nil
}

func within[T any](ctx context.Context, s *Service, p identity.Principal, fn action[T]) (T, error) {
	var zero, result T
	if !ledger.ValidID(p.UserID) || !ledger.ValidID(p.SessionID) {
		return zero, daily.ErrUnauthorized
	}
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		if err := ports.Store.LockOwner(ctx, p.UserID); err != nil {
			return struct{}{}, err
		}
		actor, err := daily.Authorize(ctx, ports.Finance, p)
		if err != nil {
			return struct{}{}, err
		}
		u, err := planningSession(ctx, actor, ports)
		if err != nil {
			return struct{}{}, err
		}
		result, err = fn(ctx, u)
		return struct{}{}, err
	})
	if errors.Is(err, plancalc.ErrInvalid) {
		return zero, errors.Join(daily.ErrInvalid, err)
	}
	if err != nil {
		return zero, err
	}
	return result, nil
}

func mutate[T any](ctx context.Context, s *Service, p identity.Principal, m daily.Metadata,
	scope, id string, in any, fn action[T]) (T, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (T, error) {
		payload := struct {
			ID    string
			Input any
		}{ID: id, Input: in}
		return daily.Execute(ctx, u.Session, m, "planning."+scope, payload, func(ctx context.Context, command daily.Session) (T, error) {
			u.Session = command
			return fn(ctx, u)
		})
	})
}

func (u session) build(ctx context.Context, in PlanInput, status string) (Version, error) {
	validName := strings.TrimSpace(in.Name) != "" && utf8.RuneCountInString(in.Name) <= 120 &&
		strings.IndexFunc(in.Name, unicode.IsControl) < 0
	if (in.Name != "" || status == Scenario && u.CommandID != "") && !validName {
		return Version{}, validation.Field(daily.ErrInvalid, "name", validation.Invalid)
	}
	if in.ParentID != "" {
		if !ledger.ValidID(in.ParentID) {
			return Version{}, validation.Field(daily.ErrInvalid, "parent_id", validation.InvalidID)
		}
		if _, err := u.ports.Store.Get(ctx, u.Owner, in.ParentID); err != nil {
			return Version{}, err
		}
	}
	snapshot, err := u.snapshot(ctx, in)
	if err != nil {
		return Version{}, err
	}
	result, err := plancalc.Calculate(snapshot.Input, in.Options)
	if err != nil {
		return Version{}, validation.Prefix(err, "options")
	}
	if in.DebtScenarioID != "" {
		for i, m := range result.Months {
			if m.DebtExtra != snapshot.Input.Months[i].DebtExtra {
				result.Warnings = append(result.Warnings, "DEBT_SCENARIO_ADJUSTED")
				break
			}
		}
	}
	return Version{
		ID: u.CommandID, Status: status, Revision: u.approved + 1, CalculatorVersion: plancalc.CalculatorVersion,
		Parameters: in, Snapshot: *snapshot, Result: result, CreatedAt: u.At,
	}, nil
}

func (u session) save(ctx context.Context, in PlanInput, status string) (Version, error) {
	v, err := u.build(ctx, in, status)
	if err != nil {
		return Version{}, err
	}
	if err := u.persist(ctx, v); err != nil {
		return Version{}, err
	}
	return v, nil
}

func (u session) persist(ctx context.Context, v Version) error {
	if err := u.ports.Store.Append(ctx, u.Owner, v, u.Meta.RequestID); err != nil {
		return err
	}
	if v.Status == Proposed {
		return u.suggest(ctx, v)
	}
	return nil
}

func (s *Service) Preview(ctx context.Context, p identity.Principal, in PlanInput) (Version, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (Version, error) { return u.build(ctx, in, Scenario) })
}

func (s *Service) Propose(ctx context.Context, p identity.Principal, m daily.Metadata, in PlanInput) (Version, error) {
	return mutate(ctx, s, p, m, "propose", "", in, func(ctx context.Context, u session) (Version, error) { return u.save(ctx, in, Proposed) })
}

func (s *Service) Draft(ctx context.Context, p identity.Principal, m daily.Metadata, in PlanInput) (Version, error) {
	return mutate(ctx, s, p, m, "draft", "", in, func(ctx context.Context, u session) (Version, error) { return u.save(ctx, in, Draft) })
}

func (s *Service) SaveScenario(ctx context.Context, p identity.Principal, m daily.Metadata, in PlanInput) (Version, error) {
	return mutate(ctx, s, p, m, "scenario", "", in, func(ctx context.Context, u session) (Version, error) { return u.save(ctx, in, Scenario) })
}

func (u session) current(ctx context.Context, v *Version) error {
	if v.Status == Approved && v.Revision < u.approved {
		v.Status = Superseded
	}
	switch {
	case v.Status == Superseded, v.Status == Approved, v.Status == Scenario, v.Status == Cancelled:
		return nil
	case v.Revision <= u.approved:
		v.Stale = true
		return nil
	}
	return u.checkInputs(ctx, v)
}

func (u session) checkInputs(ctx context.Context, v *Version) error {
	if v.CalculatorVersion != plancalc.CalculatorVersion || v.Snapshot.Input.AsOf != u.Today {
		v.Stale = true
		return nil
	}
	now, err := u.capture(ctx, basis{
		Horizon: v.Parameters.Options.Horizon, DebtScenarioID: v.Parameters.DebtScenarioID,
		CommittedScenario: v.Status == Approved && v.Parameters.DebtScenarioID != "",
	})
	if errors.Is(err, daily.ErrConflict) || errors.Is(err, daily.ErrNotFound) {
		v.Stale = true
		return nil
	}
	if err != nil {
		return err
	}
	v.Stale = !reflect.DeepEqual(*now, v.Snapshot)
	return nil
}

func (u session) load(ctx context.Context, id, field string) (Version, error) {
	if !ledger.ValidID(id) {
		return Version{}, validation.Field(daily.ErrInvalid, field, validation.InvalidID)
	}
	v, err := u.ports.Store.Get(ctx, u.Owner, id)
	if err != nil {
		return Version{}, err
	}
	if err := u.current(ctx, &v); err != nil {
		return Version{}, err
	}
	return v, nil
}

func (in DecisionInput) validate() error {
	if !in.Confirm {
		return validation.Field(daily.ErrInvalid, "confirm", validation.Required)
	}
	if in.ExpectedRevision < 1 {
		return validation.Field(daily.ErrInvalid, "expected_revision", validation.Positive)
	}
	return nil
}

func (s *Service) Approve(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in DecisionInput) (Version, error) {
	if err := in.validate(); err != nil {
		return Version{}, err
	}
	return mutate(ctx, s, p, m, "approve", id, in, func(ctx context.Context, u session) (Version, error) {
		v, err := u.load(ctx, id, "id")
		if err != nil {
			return Version{}, err
		}
		if v.Status != Proposed || v.Stale || v.Revision != in.ExpectedRevision || v.Revision != u.approved+1 {
			return Version{}, daily.ErrConflict
		}
		v.Parameters.ParentID = v.ID
		v.Status = Approved
		v.ID = u.CommandID
		v.CreatedAt = u.At
		if err := u.ports.Store.Append(ctx, u.Owner, v, u.Meta.RequestID); err != nil {
			return Version{}, err
		}
		return v, u.ports.Store.ProjectSavings(ctx, u.Owner, u.BusinessTimezone(), v)
	})
}

func (s *Service) read(ctx context.Context, p identity.Principal, id string, scenario bool) (Version, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (Version, error) {
		v, err := u.load(ctx, id, "id")
		if err != nil {
			return Version{}, err
		}
		if (v.Status == Scenario) != scenario {
			return Version{}, daily.ErrNotFound
		}
		return v, nil
	})
}

func (s *Service) Get(ctx context.Context, p identity.Principal, id string) (Version, error) {
	return s.read(ctx, p, id, false)
}

func (s *Service) Scenario(ctx context.Context, p identity.Principal, id string) (Version, error) {
	return s.read(ctx, p, id, true)
}

func page[T any](rows []T, f daily.Filter, key func(T) string) (daily.Page[T], error) {
	n, err := f.PageSize()
	if err != nil {
		return daily.Page[T]{}, validation.Field(err, "limit", validation.OutOfRange)
	}
	if f.Cursor != "" && !ledger.ValidID(f.Cursor) {
		return daily.Page[T]{}, validation.Field(daily.ErrInvalid, "cursor", validation.InvalidFormat)
	}
	r := daily.Page[T]{Items: rows}
	if len(rows) > n {
		r.Items = rows[:n]
		r.Pagination = daily.Pagination{HasMore: true, NextCursor: key(rows[n-1])}
	}
	return r, nil
}

func (s *Service) list(ctx context.Context, p identity.Principal, f daily.Filter, scenario bool) (daily.Page[Version], error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Version], error) {
		rows, err := u.ports.Store.List(ctx, u.Owner, scenario, f)
		if err != nil {
			return daily.Page[Version]{}, err
		}
		out, err := page(rows, f, func(v Version) string { return v.ID })
		if err != nil {
			return daily.Page[Version]{}, err
		}
		for i := range out.Items {
			if err := u.current(ctx, &out.Items[i]); err != nil {
				return daily.Page[Version]{}, err
			}
		}
		return out, nil
	})
}

func (s *Service) Versions(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Version], error) {
	return s.list(ctx, p, f, false)
}

func (s *Service) Scenarios(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Version], error) {
	return s.list(ctx, p, f, true)
}

func supported(horizon int) bool { return slices.Contains([]int{1, 3, 6, 12}, horizon) }
