SQLC ?= go run github.com/sqlc-dev/sqlc/cmd/sqlc@v1.30.0
GOLANGCI_LINT ?= go run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.16.0
COMPOSE ?= docker compose
LOCAL_COMPOSE = $(COMPOSE) -f compose.yaml -f compose.local.yaml
ML_COMPOSE = $(LOCAL_COMPOSE) -f compose.ml.yaml
ML_DIR = ../FHML/data/sber/calendar
LOCAL_ML ?= $(if $(and $(wildcard $(ML_DIR)/point.cbm),$(wildcard $(ML_DIR)/split.cbm)),1,0)
DESKTOP_COMPOSE = $(if $(filter 1,$(LOCAL_ML)),$(ML_COMPOSE),$(LOCAL_COMPOSE))
export BACKUP_DIR ?= $(HOME)/.local/share/finance-helper/backups
export JWT_KEY_DIR ?= $(HOME)/.config/finance-helper/dev/jwt
export JWT_ACTIVE_KID ?= dev-001
export DEV_UID := $(shell id -u)
export DEV_GID := $(shell id -g)

.PHONY: dev-init dev-keys dev-db dev-up dev-down migrate-up reconcile-ledger reconcile-analytics run build fmt fmt-check lint generate sqlc-generate
.PHONY: async-up async-down async-status scheduler-dry-run
.PHONY: local-up local-start local-stop local-status

dev-init:
	@sh scripts/dev-init.sh

dev-keys:
	@if [ ! -f "$$JWT_KEY_DIR/$$JWT_ACTIVE_KID.pem" ] || [ ! -f "$$JWT_KEY_DIR/public/$$JWT_ACTIVE_KID.pem" ]; then \
		go run ./cmd/admin jwt-keygen --dir "$$JWT_KEY_DIR" --kid "$$JWT_ACTIVE_KID"; \
	fi

dev-db: dev-init
	$(COMPOSE) up -d --wait postgres inbox
	$(COMPOSE) run -T --rm --no-deps roles-prepare

dev-up: dev-db dev-keys
	$(COMPOSE) build api
	$(COMPOSE) run --rm --no-deps migrations up
	$(COMPOSE) run -T --rm --no-deps roles-grant
	$(COMPOSE) up -d --no-build --wait api

dev-down ops-down:
	$(COMPOSE) --profile async --profile ops down

.PHONY: ops-up ops-down backup restore seed-demo ops-check

ops-up: async-up
	@umask 077; mkdir -p "$$BACKUP_DIR"
	$(COMPOSE) --profile ops up -d --wait backup prometheus

backup:
	@umask 077; mkdir -p "$$BACKUP_DIR"
	$(COMPOSE) run --rm --no-deps -T backup once

restore:
	@sh scripts/restore.sh

seed-demo:
	$(COMPOSE) exec -T api /admin seed-demo

.PHONY: defense
DEFENSE_SET ?= main
export DEFENSE_SET
defense:
	go run ./tools/defense -set "$$DEFENSE_SET"

ops-check:
	@sh scripts/ops-check.sh

async-up: dev-up
	$(COMPOSE) --profile async up -d --no-build --wait rabbitmq outbox worker scheduler

local-up:
	@test -s ../FHMobile/build/web/main.dart.js || { echo "Build FHMobile web first"; exit 1; }
ifeq ($(LOCAL_ML),1)
	$(MAKE) ml-up
else
	$(MAKE) async-up COMPOSE="$(LOCAL_COMPOSE)"
endif
	$(DESKTOP_COMPOSE) up -d --no-deps --wait web

local-start:
	$(DESKTOP_COMPOSE) --profile async start

local-stop:
	$(DESKTOP_COMPOSE) --profile async stop

local-status:
	$(DESKTOP_COMPOSE) --profile async ps -a

async-down:
	$(COMPOSE) --profile async stop worker outbox scheduler rabbitmq

async-status:
	$(COMPOSE) --profile async exec -T worker /admin async-status

scheduler-dry-run:
	go run ./cmd/scheduler --dry-run

migrate-up: dev-db
	go run ./cmd/migrate up
	$(COMPOSE) run -T --rm --no-deps roles-grant

reconcile-analytics:
	@go run ./cmd/admin reconcile-analytics

reconcile-ledger:
	@go run ./cmd/admin reconcile-ledger

run: dev-keys
	go run ./cmd/api

build:
	go build -o bin/ ./cmd/...

fmt:
	gofmt -w cmd db internal tools

fmt-check:
	@files="$$(gofmt -l cmd db internal tools)" && { test -z "$$files" || { echo "$$files"; exit 1; }; }

lint: fmt-check
	go vet ./...
	$(GOLANGCI_LINT) run ./...

.PHONY: vuln-check image-check
vuln-check:
	sh scripts/check-go-vulnerabilities.sh

image-check:
	docker build --target build -t finance-helper-backend:scan-builder .
	docker build -t finance-helper-backend:scan-runtime .
	sh scripts/check-images.sh finance-helper-backend:scan-builder finance-helper-backend:scan-runtime

generate: sqlc-generate

sqlc-generate:
	$(SQLC) generate -f db/sqlc.yaml

export ML_TOKEN_PATH ?= $(HOME)/.config/finance-helper/dev/ml-token
.PHONY: ml-key ml-up ml-status
ml-key:
	@umask 077; mkdir -p "$$(dirname "$$ML_TOKEN_PATH")"; if [ ! -s "$$ML_TOKEN_PATH" ]; then openssl rand -hex 32 > "$$ML_TOKEN_PATH"; fi

ml-up: ml-key
	$(ML_COMPOSE) build ml
	$(ML_COMPOSE) up -d --no-deps --wait ml
	$(MAKE) async-up COMPOSE="$(ML_COMPOSE)"

ml-status:
	$(ML_COMPOSE) --profile async ps ml worker api outbox
	$(ML_COMPOSE) exec -T postgres psql -U finance -d finance_dev -c "SELECT version,status FROM model_registry WHERE task='expense_forecast' AND status='ACTIVE'"
	$(ML_COMPOSE) exec -T postgres psql -U finance -d finance_dev -c "SELECT version,status,count(*) FROM ml_forecast_jobs GROUP BY version,status ORDER BY 1,2"

.PHONY: ml-quality ml-evaluate ml-compare ml-compare-weekly ml-intervals
ml-quality:
	@$(ML_COMPOSE) exec -T api /admin forecast-quality

ml-intervals:
	go build -o bin/forecast-intervals ./tools/forecast-intervals
	cd ../FHML && .venv/bin/python -m finance_ml.go_intervals.calibrate
	cd ../FHML && .venv/bin/python -m finance_ml.go_intervals.evaluate

ml-compare:
	go build -o bin/forecast-compare ./tools/forecast-compare
	cd ../FHML && .venv/bin/python -m finance_ml.selection.evaluate
	cd ../FHML && .venv/bin/python -m finance_ml.selection.report

ml-compare-weekly:
	go build -o bin/forecast-compare ./tools/forecast-compare
	cd ../FHML && .venv/bin/python -m finance_ml.selection.weekly

ml-evaluate:
	go build -o bin/forecast-replay ./tools/forecast-replay
	cd ../FHML && .venv/bin/python -m finance_ml.transfer.replay
	cd ../FHML && .venv/bin/python -m finance_ml.transfer.report

.PHONY: ml-off
ml-off:
	$(LOCAL_COMPOSE) --profile async up -d --no-deps --no-build --wait api worker
	$(ML_COMPOSE) stop ml
