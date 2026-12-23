package budgets

import (
	"context"
	"errors"
	"strings"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
)

type Forecasts interface {
	Suggest(ctx context.Context, actor identity.Principal, month string) (Proposal, error)
}

func (s *Service) Proposal(ctx context.Context, p identity.Principal, month string) (Proposal, error) {
	unavailable := Proposal{Month: month, Limits: []LimitInput{}}
	actor, err := within(ctx, s, p, month, func(_ context.Context, u session) (identity.Principal, error) {
		return u.Actor, nil
	})
	if err != nil {
		return Proposal{}, err
	}
	if s.forecasts == nil {
		return unavailable, nil
	}
	proposal, err := s.forecasts.Suggest(ctx, actor, month)
	if ctx.Err() != nil {
		return Proposal{}, ctx.Err()
	}
	if errors.Is(err, daily.ErrUnauthorized) {
		return Proposal{}, err
	}
	if err != nil || !proposal.Available || proposal.Month != month || proposal.TotalLimit == nil ||
		proposal.TotalLimit.Kopecks() < 0 || strings.TrimSpace(proposal.Explanation) == "" {
		return unavailable, nil
	}
	if proposal.Limits == nil {
		proposal.Limits = []LimitInput{}
	}
	return within(ctx, s, p, month, func(ctx context.Context, u session) (Proposal, error) {
		_, err := resolveLimits(ctx, u.Session, proposal.Limits)
		if errors.Is(err, daily.ErrInvalid) || errors.Is(err, daily.ErrArchived) || errors.Is(err, daily.ErrNotFound) {
			return unavailable, nil
		}
		return proposal, err
	})
}
