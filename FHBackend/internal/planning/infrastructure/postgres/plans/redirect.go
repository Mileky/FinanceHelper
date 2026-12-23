package plandb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/plans"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Decisions struct {
	*Store
	OfferRedirect func(context.Context, pgx.Tx, string, string, string, string, string, money.Money) error
	CloseRedirect func(context.Context, pgx.Tx, string, string) error
}

func (s Decisions) Offer(ctx context.Context, owner string, r plans.Redirect) error {
	_, err := s.tx.Exec(ctx, `INSERT INTO debt_redirects(owner_id,id,debt_id,first_month,amount,created_at)
  VALUES ($1,$2,$3,($4::text||'-01')::date,$5::text::numeric,$6)`, platformdb.EntityID(owner), platformdb.EntityID(r.ID), platformdb.EntityID(r.DebtID), r.FirstMonth, r.Amount.String(), r.CreatedAt)
	if err != nil {
		return dbError(err)
	}
	return s.OfferRedirect(ctx, s.tx, owner, r.ID, r.DebtID, r.Name, r.FirstMonth, r.Amount)
}

func (s *Store) Redirects(ctx context.Context, owner, id string, f daily.Filter) ([]plans.Redirect, error) {
	n, err := f.PageSize()
	if err != nil {
		return nil, err
	}
	rows, err := s.tx.Query(ctx, `SELECT r.id::text,r.debt_id::text,d.name,to_char(r.first_month,'YYYY-MM'),r.amount::text,r.created_at,
 coalesce(a.status,'OPEN'),coalesce(a.proposal_id::text,''),
 coalesce(app.strategy,chosen.strategy,''),coalesce(app.details->>'target_id','')
 FROM debt_redirects r
 JOIN debts d ON d.id=r.debt_id AND d.owner_id=r.owner_id
 LEFT JOIN debt_redirect_decisions a ON a.owner_id=r.owner_id AND a.redirect_id=r.id
 AND NOT EXISTS (SELECT FROM plan_cancellations c WHERE c.owner_id=a.owner_id AND c.proposal_id=a.proposal_id)
 LEFT JOIN debt_plan_applications app ON app.owner_id=r.owner_id AND app.proposal_id=a.proposal_id
 LEFT JOIN LATERAL (
   SELECT coalesce(
     (SELECT coalesce(p.strategy,scenario.snapshot->>'accepted_strategy')
        FROM plan_versions v
        LEFT JOIN debt_plan_applications p ON p.owner_id=v.owner_id AND p.proposal_id=v.parent_id
        LEFT JOIN debt_scenarios scenario ON scenario.owner_id=v.owner_id
          AND scenario.id=(v.details#>>'{parameters,debt_scenario_id}')::uuid
        WHERE v.owner_id=r.owner_id AND v.status='APPROVED' ORDER BY v.revision DESC LIMIT 1),
     (SELECT s.snapshot->>'accepted_strategy' FROM debt_scenarios s
        WHERE s.owner_id=r.owner_id AND s.snapshot ? 'accepted_strategy'
        ORDER BY s.created_at DESC,s.id DESC LIMIT 1)) AS strategy
 ) chosen ON a.status IS NULL
 WHERE r.owner_id=$1 AND ($2::uuid IS NULL OR r.id=$2)
 AND ($3::uuid IS NULL OR (r.created_at,r.id)<(SELECT c.created_at,c.id FROM debt_redirects c WHERE c.owner_id=r.owner_id AND c.id=$3))
 ORDER BY r.created_at DESC,r.id DESC LIMIT $4`, platformdb.EntityID(owner), platformdb.EntityID(id), platformdb.EntityID(f.Cursor), n+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []plans.Redirect{}
	for rows.Next() {
		var r plans.Redirect
		var amount string
		err = rows.Scan(&r.ID, &r.DebtID, &r.Name, &r.FirstMonth, &amount, &r.CreatedAt, &r.Status, &r.ProposalID, &r.Strategy, &r.TargetID)
		if err != nil {
			return nil, err
		}
		r.Amount, err = money.Parse(amount)
		if err != nil {
			return nil, err
		}
		result = append(result, r)
	}
	return result, rows.Err()
}

func (s Decisions) DecideRedirect(ctx context.Context, owner string, r plans.Redirect, at time.Time) error {
	_, err := s.tx.Exec(ctx, `INSERT INTO debt_redirect_decisions(owner_id,redirect_id,status,proposal_id,decided_at)
  VALUES($1,$2,$3,$4,$5)`, platformdb.EntityID(owner), platformdb.EntityID(r.ID), r.Status, platformdb.EntityID(r.ProposalID), at)
	if err != nil {
		return dbError(err)
	}
	return s.CloseRedirect(ctx, s.tx, owner, r.ID)
}

func (s *Store) CancelProposal(ctx context.Context, owner, id string, at time.Time) error {
	_, err := s.tx.Exec(ctx, `INSERT INTO plan_cancellations(owner_id,proposal_id,cancelled_at) VALUES($1,$2,$3)`, platformdb.EntityID(owner), platformdb.EntityID(id), at)
	return dbError(err)
}

func (s *Store) Applied(ctx context.Context, owner string, key [32]byte) (*plans.Application, error) {
	var raw []byte
	err := s.tx.QueryRow(ctx, `SELECT a.details FROM debt_plan_applications a
 LEFT JOIN plan_cancellations c ON c.owner_id=a.owner_id AND c.proposal_id=a.proposal_id
 WHERE a.owner_id=$1 AND a.fingerprint=$2 AND c.proposal_id IS NULL`, platformdb.EntityID(owner), key[:]).Scan(&raw)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var a plans.Application
	if err := json.Unmarshal(raw, &a); err != nil {
		return nil, err
	}
	return &a, nil
}

func (s *Store) RecordApplication(ctx context.Context, owner string, key [32]byte, a plans.Application) error {
	raw, err := json.Marshal(a)
	if err != nil {
		return err
	}
	_, err = s.tx.Exec(ctx, `INSERT INTO debt_plan_applications(owner_id,proposal_id,scenario_id,redirect_id,strategy,fingerprint,details)
 VALUES ($1,$2,$3,$4,nullif($5::text,''),$6,$7)`, platformdb.EntityID(owner), platformdb.EntityID(a.Proposal.ID), platformdb.EntityID(a.ScenarioID), platformdb.EntityID(a.RedirectID), a.Strategy, key[:], raw)
	return dbError(err)
}

func (s Decisions) ExpireRedirects(ctx context.Context, owner string, at time.Time) error {
	rows, err := s.tx.Query(ctx, `INSERT INTO debt_redirect_decisions(owner_id,redirect_id,status,decided_at)
 SELECT r.owner_id,r.id,'EXPIRED',$2 FROM debt_redirects r WHERE r.owner_id=$1
 AND NOT EXISTS (SELECT FROM debt_redirect_decisions a LEFT JOIN plan_cancellations c
 ON c.owner_id=a.owner_id AND c.proposal_id=a.proposal_id
 WHERE a.owner_id=r.owner_id AND a.redirect_id=r.id AND c.proposal_id IS NULL)
 RETURNING redirect_id::text`, platformdb.EntityID(owner), at)
	if err != nil {
		return dbError(err)
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err := s.CloseRedirect(ctx, s.tx, owner, id); err != nil {
			return err
		}
	}
	return nil
}
