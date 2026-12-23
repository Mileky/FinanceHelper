package chatcompletions

import (
	"bytes"
	"encoding/json"
	"strings"
	"unicode/utf8"

	"FinanceHelperBackend/internal/intelligence/application"
)

type tool struct {
	Type     string     `json:"type"`
	Function definition `json:"function"`
}

type definition struct {
	Name        string          `json:"name"`
	Description string          `json:"description,omitempty"`
	Parameters  json.RawMessage `json:"parameters"`
}

type toolCall struct {
	ID       string     `json:"id"`
	Type     string     `json:"type"`
	Function invocation `json:"function"`
}

type invocation struct {
	Name      string `json:"name"`
	Arguments string `json:"arguments"`
}

type message struct {
	Role       string     `json:"role"`
	Content    *string    `json:"content"`
	ToolCallID string     `json:"tool_call_id,omitempty"`
	ToolCalls  []toolCall `json:"tool_calls,omitempty"`
}

type completionRequest struct {
	Model    string    `json:"model"`
	Messages []message `json:"messages"`
	Tools    []tool    `json:"tools,omitempty"`
}

func encodeRequest(model string, in application.CompletionRequest) ([]byte, error) {
	if len(in.Messages) == 0 {
		return nil, errRequest
	}
	req := completionRequest{Model: model}
	for _, spec := range in.Tools {
		if spec.Name == "" || !jsonObject(spec.Parameters) {
			return nil, errRequest
		}
		req.Tools = append(req.Tools, tool{Type: "function", Function: definition{
			Name: spec.Name, Description: spec.Description, Parameters: spec.Parameters,
		}})
	}
	for _, m := range in.Messages {
		msg := message{Role: m.Role, Content: &m.Content, ToolCallID: m.ToolCallID}
		if (m.Role == "tool") != (m.ToolCallID != "") || (len(m.ToolCalls) > 0 && m.Role != "assistant") {
			return nil, errRequest
		}
		switch m.Role {
		case "assistant":
			if len(m.ToolCalls) > 0 && m.Content == "" {
				msg.Content = nil
			}
			for _, call := range m.ToolCalls {
				if call.ID == "" || call.Name == "" || !jsonObject(call.Arguments) {
					return nil, errRequest
				}
				msg.ToolCalls = append(msg.ToolCalls, toolCall{
					ID: call.ID, Type: "function", Function: invocation{Name: call.Name, Arguments: string(call.Arguments)},
				})
			}
		case "user", "system", "developer", "tool":
		default:
			return nil, errRequest
		}
		req.Messages = append(req.Messages, msg)
	}
	body, err := json.Marshal(req)
	if err != nil {
		return nil, errRequest
	}
	return body, nil
}

func decodeResponse(data []byte) (application.CompletionResult, error) {
	var res struct {
		Choices []struct {
			Message      message `json:"message"`
			FinishReason string  `json:"finish_reason"`
		} `json:"choices"`
	}
	var zero application.CompletionResult
	if !utf8.Valid(data) || json.Unmarshal(data, &res) != nil || len(res.Choices) != 1 {
		return zero, errResponse
	}
	choice := res.Choices[0]
	m := choice.Message
	if m.Role != "assistant" || m.ToolCallID != "" {
		return zero, errResponse
	}
	if reason := choice.FinishReason; reason != "" && reason != "stop" && reason != "tool_calls" {
		return zero, errResponse
	}
	result := application.CompletionResult{}
	if m.Content != nil {
		result.Content = *m.Content
	}
	if len(m.ToolCalls) == 0 && (choice.FinishReason == "tool_calls" || strings.TrimSpace(result.Content) == "") {
		return zero, errResponse
	}
	seen := make(map[string]bool, len(m.ToolCalls))
	for _, call := range m.ToolCalls {
		args := json.RawMessage(call.Function.Arguments)
		if call.Type != "function" || strings.TrimSpace(call.ID) == "" || seen[call.ID] ||
			strings.TrimSpace(call.Function.Name) == "" || !jsonObject(args) {
			return zero, errResponse
		}
		seen[call.ID] = true
		result.ToolCalls = append(result.ToolCalls, application.ToolCall{
			ID: call.ID, Name: call.Function.Name, Arguments: args,
		})
	}
	return result, nil
}

func jsonObject(data []byte) bool {
	data = bytes.TrimSpace(data)
	return len(data) > 0 && data[0] == '{' && json.Valid(data)
}
