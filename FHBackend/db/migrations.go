package db

import (
	"context"
	"embed"
	"fmt"
	"io/fs"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"
	"github.com/pressly/goose/v3/lock"
)

//go:embed migrations/*.sql
var files embed.FS

func Migrate(ctx context.Context, dsn string, action string) (int64, error) {
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		return 0, err
	}
	conn := stdlib.OpenDB(*cfg.ConnConfig)
	defer func() { _ = conn.Close() }()
	migrations, err := fs.Sub(files, "migrations")
	if err != nil {
		return 0, err
	}
	locker, err := lock.NewPostgresSessionLocker()
	if err != nil {
		return 0, err
	}
	provider, err := goose.NewProvider(goose.DialectPostgres, conn, migrations, goose.WithSessionLocker(locker))
	if err != nil {
		return 0, err
	}
	switch action {
	case "up":
		current, target, versionErr := provider.GetVersions(ctx)
		if versionErr != nil {
			return 0, versionErr
		}
		if current > target {
			return 0, fmt.Errorf("database schema %d newer than migration target %d", current, target)
		}
		_, err = provider.Up(ctx)
	case "down":
		_, err = provider.Down(ctx)
	case "version":
	default:
		return 0, fmt.Errorf("unknown migration action %q", action)
	}
	if err != nil {
		return 0, err
	}
	return provider.GetDBVersion(ctx)
}
