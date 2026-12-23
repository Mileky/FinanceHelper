package application

import (
	"context"
	"encoding/json"
)

type LLMProvider interface {
	Complete(ctx context.Context, request CompletionRequest) (CompletionResult, error)
}

type CompletionRequest struct {
	Messages []Message
	Tools    []ToolSpec
}

type Message struct {
	Role       string
	Content    string
	ToolCallID string
	ToolCalls  []ToolCall
}

type ToolSpec struct {
	Name        string
	Description string
	Parameters  json.RawMessage
}

type ToolCall struct {
	ID        string
	Name      string
	Arguments json.RawMessage
}

type CompletionResult struct {
	Content   string
	ToolCalls []ToolCall
}
