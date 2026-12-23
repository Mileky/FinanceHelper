package imports

import (
	"context"
	"slices"
	"time"

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/imports/domain/statement"
)

func (s *Service) enrich(ctx context.Context, e async.Event) error {
	var input []statement.Row
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, p Ports) (struct{}, error) {
		input = nil
		b, ok, err := loadJob(ctx, p.Store, e)
		if err != nil || !ok {
			return struct{}{}, err
		}
		if b.Status != Preview || b.Revision != e.Data.Revision || s.predictor == nil {
			return struct{}{}, p.Store.Remember(ctx, e)
		}
		rows, err := p.Store.Rows(ctx, b.OwnerID, b.ID, 0, statement.MaxRows, Review)
		if err != nil {
			return struct{}{}, err
		}
		for _, r := range rows {
			if !canEnrich(r) {
				continue
			}
			x := r.Original
			x.Account, x.ExternalID = "", ""
			input = append(input, x)
		}
		if len(input) == 0 {
			return struct{}{}, p.Store.Remember(ctx, e)
		}
		return struct{}{}, nil
	})
	if err != nil || len(input) == 0 {
		return err
	}
	deadline, cancel := context.WithTimeout(ctx, 2*time.Second)
	predictions, predErr := s.predictor.Suggest(deadline, input)
	cancel()
	_, err = s.work.WithinIdempotent(ctx, func(ctx context.Context, p Ports) (struct{}, error) {
		b, ok, err := loadJob(ctx, p.Store, e)
		if err != nil || !ok {
			return struct{}{}, err
		}
		if predErr != nil || b.Status != Preview || b.Revision != e.Data.Revision {
			return struct{}{}, p.Store.Remember(ctx, e)
		}
		rows, err := p.Store.Rows(ctx, b.OwnerID, b.ID, 0, statement.MaxRows, Review)
		if err != nil {
			return struct{}{}, err
		}
		return struct{}{}, saveHints(ctx, p, b, e, rows, predictions)
	})
	return err
}

func canEnrich(r Row) bool {
	return !r.UserEdited && (r.Decision.Kind == daily.Expense || r.Decision.Kind == CardPurchase) && slices.Contains(r.Warnings, "CATEGORY_REQUIRED")
}

func saveHints(ctx context.Context, p Ports, b Batch, e async.Event, rows []Row, predictions map[int]Prediction) error {
	checked := map[string]bool{}
	u := daily.Session{Owner: b.OwnerID, Ports: p.Finance}
	var changed []Row
	for _, r := range rows {
		pred, ok := predictions[r.Original.Number]
		if !ok || !canEnrich(r) || !validText(pred.Version, 128) {
			continue
		}
		ref := daily.CategoryRef{SystemCode: pred.SystemCode}
		if _, seen := checked[pred.SystemCode]; !seen {
			_, err := u.Snapshot(ctx, daily.Expense, ref)
			checked[pred.SystemCode] = err == nil
		}
		if !checked[pred.SystemCode] {
			continue
		}
		r.Decision.Category = &ref
		r.Revision++
		r.ModelVersion, r.CategorySource = pred.Version, "MODEL"
		r.Warnings = append(r.Warnings, "MODEL_REVIEW")
		changed = append(changed, r)
	}
	if len(changed) > 0 {
		if err := p.Store.SaveRows(ctx, b, changed); err != nil {
			return err
		}
		b.Revision++
		if err := p.Store.SaveBatch(ctx, b); err != nil {
			return err
		}
	}
	return p.Store.Remember(ctx, e)
}
