package main

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"time"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/infrastructure/password"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/postgres"
)

const demoEmail = "ops-demo@example.test"

type demoWork struct{ ports daily.Ports }

func (w demoWork) WithinIdempotent(ctx context.Context, fn func(context.Context, daily.Ports) (struct{}, error)) (struct{}, error) {
	return fn(ctx, w.ports)
}

func seedDemo(ctx context.Context, out io.Writer, verify bool) error {
	dsn, err := config.LoadDemoURL()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	pool, err := postgres.Open(ctx, dsn)
	if err != nil {
		return err
	}
	defer pool.Close()
	options := pgx.TxOptions{IsoLevel: pgx.RepeatableRead}
	if verify {
		options.AccessMode = pgx.ReadOnly
	}
	err = pgx.BeginTxFunc(ctx, pool, options, func(tx pgx.Tx) error {
		var owner string
		err := tx.QueryRow(ctx, `SELECT id::text FROM users WHERE email=$1`, demoEmail).Scan(&owner)
		ports := dailydb.Bind(tx)
		if errors.Is(err, pgx.ErrNoRows) && !verify {
			owner, err = createDemo(ctx, tx, ports)
		}
		if err != nil {
			return err
		}
		return verifyDemo(ctx, ports, owner)
	})
	if err != nil {
		return errors.New("seed-demo failed, check schema and synthetic history")
	}
	_, err = fmt.Fprintln(out, `{"accounts":1,"expenses":1,"balance":"875.00"}`)
	return err
}

func createDemo(ctx context.Context, tx pgx.Tx, ports daily.Ports) (string, error) {
	hash, err := password.New().Hash(ctx, rand.Text())
	if err != nil {
		return "", err
	}
	var actor identity.Principal
	var requestID string
	err = tx.QueryRow(ctx, `WITH owner AS (
 INSERT INTO users(email,password_hash,email_verified_at) VALUES ($1,$2,now()) RETURNING id
 )
 INSERT INTO auth_sessions(id,user_id,refresh_token_hash,device_label,expires_at)
 SELECT gen_random_uuid(),id,sha256(uuid_send(gen_random_uuid())),'ops-demo',now()+interval '1 hour' FROM owner
 RETURNING user_id::text,id::text,gen_random_uuid()::text`, demoEmail, hash).Scan(&actor.UserID, &actor.SessionID, &requestID)
	if err != nil {
		return "", err
	}
	svc := daily.New(demoWork{ports}, nil)
	opening, err := money.Parse("1000.00")
	if err != nil {
		return "", err
	}
	account, err := svc.CreateAccount(ctx, actor, daily.Metadata{Key: "demo-opening", RequestID: requestID}, daily.CreateAccount{
		Name: "Учебный", Kind: "CASH", OpeningDate: "2026-01-01", OpeningBalance: opening,
	})
	if err != nil {
		return "", err
	}
	amount, err := money.Parse("125.00")
	if err != nil {
		return "", err
	}
	_, err = svc.CreateOperation(ctx, actor, daily.Metadata{Key: "demo-expense", RequestID: requestID}, daily.OperationInput{
		Kind: daily.Expense, AccountID: account.ID, BusinessDate: "2026-02-02", Amount: amount, Category: &daily.CategoryRef{SystemCode: "GROCERIES"},
	})
	if err != nil {
		return "", err
	}
	_, err = tx.Exec(ctx, "DELETE FROM auth_sessions WHERE id=$1", actor.SessionID)
	return actor.UserID, err
}

func verifyDemo(ctx context.Context, ports daily.Ports, owner string) error {
	accounts, err := ports.Accounts.ListAccounts(ctx, owner, daily.Filter{Limit: 2, IncludeArchived: true})
	if err != nil {
		return err
	}
	ops, err := ports.Operations.ListOperations(ctx, owner, daily.OperationFilter{Filter: daily.Filter{Limit: 2}})
	if err != nil {
		return err
	}
	if len(accounts.Items) != 1 || len(ops.Items) != 1 {
		return errors.New("unexpected demo counts")
	}
	a, op := accounts.Items[0], ops.Items[0]
	if a.Archived || a.OpeningBalance.String() != "1000.00" || a.Balance.String() != "875.00" || op.AccountID != a.ID || op.Amount.String() != "125.00" || op.Kind != daily.Expense || op.BusinessDate != "2026-02-02" {
		return errors.New("unexpected demo history")
	}
	return nil
}
