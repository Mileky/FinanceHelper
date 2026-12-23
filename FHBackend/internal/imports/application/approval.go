package imports

import (
	"context"
	"regexp"
	"slices"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/validation"
)

const (
	Confirmed = "imports.batch.confirmed"
	Enrich    = "imports.batch.enrich"
)

var previewDigest = regexp.MustCompile("^[0-9a-f]{64}$")

func (s *Service) Approve(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in Confirmation) (Batch, error) {
	return s.confirm(ctx, p, m, id, in, "approve")
}

func (s *Service) Retry(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in Confirmation) (Batch, error) {
	return s.confirm(ctx, p, m, id, in, "retry")
}

func (s *Service) Cancel(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in Confirmation) (Batch, error) {
	return s.confirm(ctx, p, m, id, in, "cancel")
}

func (s *Service) confirm(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in Confirmation, op string) (Batch, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Batch{}, err
	}
	switch {
	case !in.Confirm:
		return Batch{}, validation.Field(daily.ErrInvalid, "confirm", validation.Required)
	case op == "cancel" && in.ConfirmRebase:
		return Batch{}, validation.Field(daily.ErrInvalid, "confirm_rebase", validation.Unexpected)
	case in.PreviewToken != "" && (op == "cancel" || !previewDigest.MatchString(in.PreviewToken)):
		return Batch{}, validation.Field(daily.ErrInvalid, "preview_token", validation.Invalid)
	case (op == "retry") != (len(in.Numbers) > 0) || len(in.Numbers) > statement.PreviewSize:
		return Batch{}, validation.Field(daily.ErrInvalid, "numbers", validation.Invalid)
	}
	return mutate(ctx, s, p, m, op, id, in, func(ctx context.Context, u session) (Batch, error) {
		b, err := u.store.Batch(ctx, u.Owner, id)
		if err != nil {
			return Batch{}, err
		}
		if b.Revision != in.ExpectedRevision || b.Status == Completed || b.Status == Cancelled ||
			(b.Status == Processing && op != "cancel") || op == "retry" && b.Status != Partial {
			return Batch{}, daily.ErrConflict
		}
		rows, err := u.all(ctx, b)
		if err != nil {
			return Batch{}, err
		}
		if op == "cancel" {
			b.Status = Cancelled
			var changed []Row
			for _, r := range rows {
				if !terminal(r.Status) {
					r.Revision++
					r.Status, r.Error, r.Decision.Action = Skipped, "CANCELLED", Skip
					changed = append(changed, r)
				}
			}
			if err := u.store.SaveRows(ctx, b, changed); err != nil {
				return Batch{}, err
			}
			if err := b.result(ctx, u.store, u.Accounts); err != nil {
				return Batch{}, err
			}
			b.Rebases = []Rebase{}
			return u.save(ctx, b, nil)
		}
		selected, err := queue(rows, in.Numbers)
		if err != nil {
			return Batch{}, err
		}
		if err = u.confirmRebases(ctx, &b, rows, selected, in.ConfirmRebase); err != nil {
			return Batch{}, err
		}
		if err = u.confirmImpact(ctx, &b, rows, selected, in); err != nil {
			return Batch{}, err
		}
		if len(selected) == 0 {
			if b.Counts.Skipped+b.Counts.Linked+b.Counts.Created != b.Counts.Total {
				return Batch{}, daily.ErrConflict
			}
			b.Status = Completed
			if err := b.result(ctx, u.store, u.Accounts); err != nil {
				return Batch{}, err
			}
		} else {
			b.Status = Processing
		}
		b.ConfirmedAt = &u.At
		b, err = u.save(ctx, b, selected)
		if err == nil && b.Status == Processing {
			err = u.store.Enqueue(ctx, b, Confirmed, u.Meta.RequestID)
			b.Delivery = &Delivery{State: "WAITING"}
		}
		return b, err
	})
}

func (u session) confirmRebases(ctx context.Context, b *Batch, rows, selected []Row, confirmed bool) error {
	early := func(r Row) bool { return Group(*b, r) == 0 }
	current := *b
	if err := u.computeRebases(ctx, &current, selected, Queued); err != nil {
		return err
	}
	if len(b.Rebases) > 0 && len(current.Rebases) == 0 && !slices.ContainsFunc(selected, early) {
		if !slices.ContainsFunc(rows, func(r Row) bool {
			return (r.Status == Failed || r.Status == Ready) && early(r)
		}) {
			b.Rebases = []Rebase{}
		}
		return nil
	}
	if !slices.Equal(b.Rebases, current.Rebases) || len(current.Rebases) > 0 && !confirmed {
		return daily.ErrConflict
	}
	return nil
}

func queue(rows []Row, numbers []int) ([]Row, error) {
	retry := len(numbers) > 0
	wanted := map[int]bool{}
	for i, n := range numbers {
		if n <= 0 {
			return nil, validation.Field(daily.ErrInvalid, validation.Index("numbers", i), validation.Positive)
		}
		if wanted[n] {
			return nil, validation.Field(daily.ErrInvalid, validation.Index("numbers", i), validation.Duplicate)
		}
		wanted[n] = true
	}
	var selected []Row
	refs := map[[2]string]bool{}
	for _, r := range rows {
		if retry && !wanted[r.Original.Number] || !retry && r.Status != Ready {
			continue
		}
		if retry && (r.Status != Failed || r.Decision.PairNumber > 0 && !wanted[r.Decision.PairNumber]) {
			return nil, daily.ErrConflict
		}
		if x := r.Original.ExternalID; x != "" {
			key := [2]string{r.Decision.sourceKey(), x}
			if refs[key] {
				return nil, daily.ErrConflict
			}
			refs[key] = true
		}
		if retry {
			r.Revision++
		}
		r.Status, r.Error = Queued, ""
		selected = append(selected, r)
	}
	if retry && len(selected) != len(wanted) {
		return nil, validation.Field(daily.ErrInvalid, "numbers", validation.Invalid)
	}
	return selected, nil
}

func (u session) confirmImpact(ctx context.Context, b *Batch, rows, selected []Row, in Confirmation) error {
	retry := len(in.Numbers) > 0
	if retry {
		selection := make(map[int]Row, len(selected))
		for _, r := range selected {
			selection[r.Original.Number] = r
		}
		for i := range rows {
			if r, ok := selection[rows[i].Original.Number]; ok {
				rows[i] = r
			} else if rows[i].Status == Ready {
				rows[i].Status = Review
			}
		}
	}
	next, err := u.estimate(ctx, *b, rows)
	if err != nil {
		return err
	}
	changed := b.Preview != nil && next.Token != b.Preview.Token
	if retry && b.Actual != nil {
		changed = retryChanged(b.Actual, next)
	}
	if in.PreviewToken != "" {
		changed = in.PreviewToken != next.Token
	}
	if changed {
		return &ChangedPreview{Preview: next}
	}
	if err := verifyTransfers(ctx, u.store, *b, selected); err != nil {
		if err == errSimilar {
			return daily.ErrConflict
		}
		return err
	}
	b.Preview = next
	return nil
}

func retryChanged(actual, next *Impact) bool {
	before := map[string]BalanceEffect{}
	for _, a := range actual.Accounts {
		before[a.AccountID] = a
	}
	for _, a := range next.Accounts {
		if prev, ok := before[a.AccountID]; ok && (a.Before != prev.Before || a.Reserved != prev.Reserved) {
			return true
		}
	}
	return false
}
