package main

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const api = "http://127.0.0.1:8080/api/v1"
const inbox = "http://127.0.0.1:18025/api/v1"

type fields map[string]any

var client = &http.Client{Timeout: 20 * time.Second, Transport: &http.Transport{}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

type session struct {
	access string
	date   time.Time
	step   int
	err    error
}

type credentials struct {
	Date     string
	Profiles []profile
}
type profile struct{ Name, Email, Password string }

func main() {
	set := flag.String("set", "main", "Имя отдельного набора из трёх профилей, например rehearsal2")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "go run ./tools/defense [-set main]\nНужны локальные API :8080 и Mailpit :18025. Повторный запуск проверяет доступ и сохраняет проведённые операции.")
		flag.PrintDefaults()
	}
	flag.Parse()
	if flag.NArg() != 0 || !regexp.MustCompile("^[a-z0-9_-]{1,32}$").MatchString(*set) {
		flag.Usage()
		os.Exit(2)
	}
	if err := run(*set); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(set string) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	folder := filepath.Join(home, ".config", "finance-helper", "dev", "defense", set)
	if err := os.MkdirAll(folder, 0700); err != nil {
		return err
	}
	file := filepath.Join(folder, "accounts.json")
	tz, err := time.LoadLocation("Europe/Moscow")
	if err != nil {
		return err
	}
	data, err := load(file, time.Now().In(tz))
	if err != nil {
		return err
	}
	day, err := time.Parse(time.DateOnly, data.Date)
	if err != nil || len(data.Profiles) != 3 {
		return errors.New("повреждён файл демонабора")
	}
	fmt.Println("Доступы к профилям в", file)
	for i, p := range data.Profiles {
		s := session{date: day}
		marker := filepath.Join(folder, fmt.Sprintf("ready-%d", i))
		_, err := os.Stat(marker)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		ready := err == nil
		if err := s.prepare(p, i, ready); err != nil {
			return fmt.Errorf("профиль %d: %w", i+1, err)
		}
		if !ready {
			if err := os.WriteFile(marker, []byte(data.Date+"\n"), 0600); err != nil {
				return err
			}
		}
		fmt.Println(p.Name, "· вход проверен")
	}
	return nil
}

func load(file string, now time.Time) (credentials, error) {
	var data credentials
	raw, err := os.ReadFile(file)
	if err == nil {
		err = decodeCredentials(raw, &data)
		return data, err
	}
	if !errors.Is(err, os.ErrNotExist) {
		return data, err
	}
	data.Date = now.Format(time.DateOnly)
	tag := strings.ToLower(rand.Text()[:8])
	for i, id := range []string{"anna", "maxim", "kate"} {
		name := []string{"Анна", "Максим", "Екатерина"}[i]
		data.Profiles = append(data.Profiles, profile{name, "defense-" + id + "-" + tag + "@example.test", rand.Text()})
	}
	f, err := os.OpenFile(file, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0600)
	if err != nil {
		return data, err
	}
	enc := json.NewEncoder(f)
	enc.SetIndent("", "  ")
	if err := enc.Encode(data); err != nil {
		_ = f.Close()
		return data, err
	}
	return data, f.Close()
}

func decodeCredentials(raw []byte, data *credentials) error {
	if json.Unmarshal(raw, data) != nil {
		return errors.New("не удалось прочитать данные демонабора")
	}
	for _, p := range data.Profiles {
		if !strings.HasPrefix(p.Email, "defense-") || !strings.HasSuffix(p.Email, "@example.test") || p.Password == "" {
			return errors.New("недопустимый профиль")
		}
	}
	return nil
}

func request(method, endpoint string, body fields, access, key string, dst any) (int, error) {
	var buf bytes.Buffer
	if body != nil {
		if err := json.NewEncoder(&buf).Encode(body); err != nil {
			return 0, err
		}
	}
	r, err := http.NewRequest(method, endpoint, &buf)
	if err != nil {
		return 0, errors.New("invalid request")
	}
	if body != nil {
		r.Header.Set("Content-Type", "application/json")
	}
	if access != "" {
		r.Header.Set("Authorization", "Bearer "+access)
	}
	if key != "" {
		r.Header.Set("Idempotency-Key", key)
	}
	resp, err := client.Do(r)
	if err != nil {
		return 0, errors.New("проверь локальный API и Mailpit")
	}
	defer func() { _ = resp.Body.Close() }()
	dec := json.NewDecoder(io.LimitReader(resp.Body, 4<<20))
	if resp.StatusCode/100 != 2 {
		var problem struct{ Error struct{ Code string } }
		_ = dec.Decode(&problem)
		return resp.StatusCode, fmt.Errorf("HTTP %d %s", resp.StatusCode, problem.Error.Code)
	}
	if dst != nil {
		err = dec.Decode(dst)
	} else {
		_, err = io.Copy(io.Discard, resp.Body)
	}
	return resp.StatusCode, err
}

func verification(email string) (string, error) {
	pattern := regexp.MustCompile(`[A-Za-z0-9_-]{43}\s`)
	for range 40 {
		time.Sleep(250 * time.Millisecond)
		var page struct{ Messages []struct{ ID string } }
		if _, err := request("GET", inbox+"/search?query="+url.QueryEscape("to:"+email), nil, "", "", &page); err != nil {
			return "", err
		}
		if len(page.Messages) == 0 {
			continue
		}
		var msg struct {
			Text string
			To   []struct{ Address string }
		}
		if _, err := request("GET", inbox+"/message/"+url.PathEscape(page.Messages[0].ID), nil, "", "", &msg); err != nil {
			return "", err
		}
		if len(msg.To) == 1 && msg.To[0].Address == email {
			if token := pattern.FindString(msg.Text + "\n"); token != "" {
				return strings.TrimSpace(token), nil
			}
		}
	}
	return "", errors.New("локальный код подтверждения не получен")
}

func (s *session) prepare(p profile, i int, ready bool) (err error) {
	login := fields{"email": p.Email, "password": p.Password, "device_label": "Подготовка демонстрации"}
	var pair struct {
		Access string `json:"access_token"`
	}
	status, err := request("POST", api+"/auth/login", login, "", "", &pair)
	if !ready && (status == 401 || status == 403) {
		if _, err = request("POST", api+"/auth/register", fields{"email": p.Email, "password": p.Password}, "", "", nil); err != nil {
			return err
		}
		token, e := verification(p.Email)
		if e != nil {
			return e
		}
		if _, err = request("POST", api+"/auth/verify-email", fields{"token": token}, "", "", nil); err != nil {
			return err
		}
		_, err = request("POST", api+"/auth/login", login, "", "", &pair)
	}
	if err != nil {
		return err
	}
	if pair.Access == "" {
		return errors.New("нет токена входа")
	}
	s.access = pair.Access
	defer func() { _, e := request("POST", api+"/auth/logout", nil, s.access, "", nil); err = errors.Join(err, e) }()
	var me struct {
		Verified              bool
		Revision              int
		Name, Email, Timezone string
	}
	if _, err = request("GET", api+"/me", nil, s.access, "", &me); err != nil {
		return err
	}
	if !me.Verified || me.Email != p.Email {
		return errors.New("неожиданный владелец")
	}
	if ready {
		return nil
	}
	if me.Name != p.Name || me.Timezone != "Europe/Moscow" {
		if _, err = request("PATCH", api+"/me", fields{"name": p.Name, "timezone": "Europe/Moscow", "expected_revision": me.Revision}, s.access, "", nil); err != nil {
			return err
		}
	}
	switch i {
	case 0:
		s.savings()
	case 1:
		s.debts()
	case 2:
		s.shortfall()
	}
	return s.err
}
