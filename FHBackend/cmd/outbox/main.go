package main

import (
	"context"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"FinanceHelperBackend/internal/bootstrap/delivery"
)

var version = "dev"

func main() {
	if len(os.Args) != 1 {
		fmt.Fprintln(os.Stderr, "usage: outbox")
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	err := delivery.Run(ctx, "outbox", version, os.Stdout)
	stop()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
