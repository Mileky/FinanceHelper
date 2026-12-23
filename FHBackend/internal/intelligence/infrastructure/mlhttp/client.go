package mlhttp

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	"FinanceHelperBackend/internal/intelligence/forecast"
)

type Client struct {
	url, token  string
	http        *http.Client
	slot        chan struct{}
	failures    int
	openedUntil time.Time
}

func New(base, tokenFile string) (*Client, error) {
	u, err := url.Parse(base)
	if err != nil || u.Hostname() == "" || (u.Scheme != "http" && u.Scheme != "https") || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return nil, errors.New("invalid ML service address")
	}
	raw, err := os.ReadFile(tokenFile)
	token := strings.TrimSpace(string(raw))
	if err != nil || len(token) < 32 || strings.ContainsAny(token, " \r\n\t") {
		return nil, errors.New("invalid ML token file")
	}
	return &Client{url: strings.TrimSuffix(base, "/") + "/internal/v1/forecast", token: token, slot: make(chan struct{}, 1), http: &http.Client{
		Transport: &http.Transport{MaxConnsPerHost: 1, IdleConnTimeout: 60 * time.Second, MaxResponseHeaderBytes: 8192},
		Timeout:   10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}, nil
}

func (c *Client) Predict(ctx context.Context, in forecast.Request, artifact string) (forecast.Result, error) {
	select {
	case c.slot <- struct{}{}:
		defer func() { <-c.slot }()
	case <-ctx.Done():
		return forecast.Result{}, ctx.Err()
	}
	if time.Now().Before(c.openedUntil) {
		return forecast.Result{}, forecast.ErrUnavailable
	}
	probe := c.failures >= 5
	out, err := c.send(ctx, in, artifact)
	if err == nil {
		c.failures = 0
		return out, nil
	}
	c.failures++
	if c.failures >= 5 {
		c.openedUntil = time.Now().Add(15 * time.Second)
	}
	if probe {
		return forecast.Result{}, forecast.ErrUnavailable
	}
	return forecast.Result{}, err
}

func (c *Client) send(ctx context.Context, in forecast.Request, artifact string) (forecast.Result, error) {
	var out forecast.Result
	raw, err := json.Marshal(in)
	if err != nil {
		return out, forecast.ErrResponse
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.url, bytes.NewReader(raw))
	if err != nil {
		return out, forecast.ErrUnavailable
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+c.token)
	resp, err := c.http.Do(req)
	if err != nil {
		return out, forecast.ErrTemporary
	}
	defer func() { _ = resp.Body.Close() }()
	switch resp.StatusCode {
	case 502, 503, 504:
		if resp.Header.Get("Retry-After") != "" {
			return out, forecast.ErrUnavailable
		}
		return out, forecast.ErrTemporary
	case 200:
	default:
		return out, forecast.ErrResponse
	}
	typ, _, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if err != nil || typ != "application/json" {
		return out, forecast.ErrResponse
	}
	const limit = 8192
	body, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil || len(body) > limit {
		return out, forecast.ErrResponse
	}
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.DisallowUnknownFields()
	if dec.Decode(&out) != nil || dec.Decode(new(any)) != io.EOF || out.Validate(in, artifact) != nil {
		return forecast.Result{}, forecast.ErrResponse
	}
	return out, nil
}
