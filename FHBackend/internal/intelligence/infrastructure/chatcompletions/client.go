package chatcompletions

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"net/url"
	"path"
	"strconv"
	"strings"

	"FinanceHelperBackend/internal/intelligence/application"
)

const maxResponseBytes = 1 << 20

var (
	errConfig   = errors.New("chatcompletions: invalid client configuration")
	errRequest  = errors.New("chatcompletions: invalid request")
	errResponse = errors.New("chatcompletions: invalid provider response")
	errNetwork  = errors.New("chatcompletions: provider unavailable")
)

type Client struct {
	httpClient *http.Client
	endpoint   string
	apiKey     string
	model      string
}

var _ application.LLMProvider = (*Client)(nil)

func New(baseURL, apiKey, model string, client *http.Client) (*Client, error) {
	if client == nil || strings.TrimSpace(model) == "" || strings.ContainsAny(apiKey, " \r\n\t") {
		return nil, errConfig
	}
	u, err := url.Parse(baseURL)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" ||
		u.ForceQuery || u.Fragment != "" || u.RawPath != "" || strings.HasSuffix(u.Host, ":") {
		return nil, errConfig
	}
	if port := u.Port(); port != "" {
		if number, err := strconv.ParseUint(port, 10, 16); err != nil || number == 0 {
			return nil, errConfig
		}
	}
	u.Path = strings.TrimSuffix(u.Path, "/")
	if path.Clean(u.Path) != u.Path || !strings.HasSuffix(u.Path, "/v1") {
		return nil, errConfig
	}
	if u.Scheme != "https" {
		host := u.Hostname()
		addr, _ := netip.ParseAddr(host)
		local := strings.EqualFold(host, "localhost") || addr.IsLoopback()
		if u.Scheme != "http" || !local || apiKey != "" {
			return nil, errConfig
		}
	}
	u.Path += "/chat/completions"

	clone := *client
	clone.Jar = nil
	clone.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	return &Client{httpClient: &clone, endpoint: u.String(), apiKey: apiKey, model: model}, nil
}

func (c *Client) Complete(ctx context.Context, req application.CompletionRequest) (application.CompletionResult, error) {
	var zero application.CompletionResult
	if err := ctx.Err(); err != nil {
		return zero, err
	}
	body, err := encodeRequest(c.model, req)
	if err != nil {
		return zero, err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, c.endpoint, bytes.NewReader(body))
	if err != nil {
		return zero, errRequest
	}
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Accept", "application/json")
	if c.apiKey != "" {
		request.Header.Set("Authorization", "Bearer "+c.apiKey)
	}
	resp, err := c.httpClient.Do(request)
	if err != nil {
		return zero, transportError(ctx, err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return zero, fmt.Errorf("chatcompletions: HTTP status %d", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes+1))
	if err != nil {
		return zero, transportError(ctx, err)
	}
	if len(data) > maxResponseBytes {
		return zero, errResponse
	}
	return decodeResponse(data)
}

func transportError(ctx context.Context, err error) error {
	switch {
	case ctx.Err() != nil:
		return ctx.Err()
	case errors.Is(err, context.DeadlineExceeded):
		return context.DeadlineExceeded
	case errors.Is(err, context.Canceled):
		return context.Canceled
	default:
		return errNetwork
	}
}
