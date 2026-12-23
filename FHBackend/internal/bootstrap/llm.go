package bootstrap

import (
	"errors"
	"net/http"

	"FinanceHelperBackend/internal/intelligence/application"
	"FinanceHelperBackend/internal/intelligence/infrastructure/chatcompletions"
	"FinanceHelperBackend/internal/platform/config"
)

var ErrLLMDisabled = errors.New("LLM provider disabled")

func NewAssistant(cfg config.LLM, sessions application.SessionVerifier, queries application.FinancialQueries) (*application.LLMOrchestrator, error) {
	if cfg.Provider == "off" {
		return nil, ErrLLMDisabled
	}
	if err := cfg.Validate(); err != nil {
		return nil, err
	}
	provider, err := chatcompletions.New(cfg.BaseURL, cfg.APIKey, cfg.Model, &http.Client{Timeout: cfg.Timeout})
	if err != nil {
		return nil, err
	}
	tools, err := application.NewToolRegistry(queries, cfg.MaxSimulations)
	if err != nil {
		return nil, err
	}
	return application.NewOrchestrator(provider, sessions, tools, cfg.Timeout, cfg.MaxCalls)
}
