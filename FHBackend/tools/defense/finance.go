package main

import (
	"errors"
	"fmt"
	"time"
)

type result struct {
	ID       string
	Revision int
	Results  []struct {
		Strategy string
		Feasible bool
		Interest string `json:"total_interest"`
		Month    string `json:"payoff_month"`
	}
}

func (s *session) call(method, path string, in fields) result {
	var v result
	if s.err != nil {
		return v
	}
	var key string
	if method != "GET" {
		s.step++
		key = fmt.Sprintf("defense-v1-step-%02d", s.step)
	}
	if _, err := request(method, api+path, in, s.access, key, &v); err != nil {
		s.err = fmt.Errorf("шаг %d %s %s: %w", s.step, method, path, err)
	}
	return v
}

func (s *session) first() time.Time { return s.date.AddDate(0, 0, 1-s.date.Day()) }

func (s *session) account(name, balance string) string {
	return s.call("POST", "/accounts", fields{"name": name, "kind": "DEBIT", "opening_date": s.first().AddDate(0, -2, 0).Format(time.DateOnly), "opening_balance": balance}).ID
}

func (s *session) balance(id, want string) {
	if s.err != nil {
		return
	}
	var a struct{ Balance string }
	if _, err := request("GET", api+"/accounts/"+id, nil, s.access, "", &a); err != nil {
		s.err = err
	} else if a.Balance != want {
		s.err = errors.New("контрольный остаток не совпал")
	}
}

func (s *session) post(id string, offset int, code, amount, label string) {
	kind := "EXPENSE"
	if code == "SALARY" {
		kind = "INCOME"
	}
	when := s.date
	if offset < 0 {
		when = s.first().AddDate(0, offset, 0)
	}
	s.call("POST", "/operations", fields{"kind": kind, "business_date": when.Format(time.DateOnly), "account_id": id, "amount": amount, "category": fields{"system_code": code}, "description": label})
}

func (s *session) budget(total, food string) {
	path := "/budgets/" + s.date.Format("2006-01")
	v := s.call("PUT", path, fields{"expected_revision": 0, "total_limit": total, "limits": []fields{{"category": fields{"system_code": "GROCERIES"}, "amount": food}}})
	s.call("POST", path+"/confirm", fields{"expected_revision": v.Revision})
}

func (s *session) recurring(id, kind, category, name, amount string, start time.Time) {
	s.call("POST", "/recurrences", fields{"account_id": id, "direction": kind, "name": name, "amount_mode": "FIXED", "amount": amount, "category": fields{"system_code": category}, "start_date": start.Format(time.DateOnly), "frequency": "MONTH", "interval": 1, "timezone": "Europe/Moscow"})
}

func (s *session) savings() {
	a := s.account("Зарплатная карта", "5000.00")
	b := s.account("Накопительный счёт", "40000.00")
	for i, v := range []string{"110000.00", "115000.00", "120000.00"} {
		s.post(a, i-2, "SALARY", v, "Зарплата")
		s.post(a, i-2, "HOUSING", "38000.00", "Аренда")
		s.post(a, i-2, "GROCERIES", []string{"22000.00", "22000.00", "12000.00"}[i], "Продукты на неделю")
		s.post(a, i-2, "CAFES", []string{"20000.00", "25000.00", "5000.00"}[i], "Кафе и рестораны")
	}
	s.call("POST", "/transfers", fields{"account_id": a, "target_account_id": b, "amount": "60000.00", "business_date": s.date.Format(time.DateOnly)})
	s.budget("85000.00", "20000.00")
	s.call("POST", "/goals", fields{"name": "Отпуск на Байкале", "priority": 1, "target_amount": "240000.00", "target_date": s.first().AddDate(0, 7, -1).Format(time.DateOnly), "allocations": []fields{{"account_id": b, "amount": "60000.00"}}})
	s.call("PATCH", "/reserve", fields{"expected_revision": 0, "enabled": true, "months_target": 3, "essential_monthly": "50000.00"})
	s.call("POST", "/reserve/allocations", fields{"expected_revision": 1, "account_id": b, "amount": "30000.00"})
	s.recurring(a, "INCOME", "SALARY", "Зарплата", "120000.00", s.first().AddDate(0, 1, 1))
	s.recurring(a, "EXPENSE", "HOUSING", "Аренда", "38000.00", s.first().AddDate(0, 1, 4))
	proposal := s.call("POST", "/plans/proposals", fields{"options": fields{"horizon": 12}})
	s.call("POST", "/plans/"+proposal.ID+"/approve", fields{"expected_revision": proposal.Revision, "confirm": true})
	s.balance(a, "70000.00")
	s.balance(b, "100000.00")
}

func (s *session) debts() {
	a := s.account("Основная карта", "15000.00")
	s.post(a, 0, "SALARY", "140000.00", "Зарплата")
	s.post(a, 0, "HOUSING", "35000.00", "Аренда")
	s.post(a, 0, "GROCERIES", "20000.00", "Продукты")
	s.recurring(a, "INCOME", "SALARY", "Зарплата", "140000.00", s.first().AddDate(0, 1, 1))
	var ids []string
	for _, d := range []struct{ name, principal, rate, minimum string }{
		{"Ремонт", "180000.00", "0.24", "12000.00"},
		{"Ноутбук", "60000.00", "0.10", "5000.00"},
		{"Мебель", "90000.00", "0.16", "8000.00"},
	} {
		v := s.call("POST", "/debts", fields{"name": d.name, "kind": "PERSONAL", "creditor": "Учебный пример", "opening_date": s.date.Format(time.DateOnly), "opening_balance": d.principal, "opening_source": "USER", "timezone": "Europe/Moscow", "terms": fields{"annual_rate": d.rate, "minimum_payment": d.minimum, "allow_shorten": true}})
		ids = append(ids, v.ID)
	}
	scenario := s.call("POST", "/debt-scenarios", fields{"name": "Три долга и бюджет 50 000 ₽", "debt_ids": ids, "parameters": fields{"as_of": s.date.Format(time.DateOnly), "months": 12, "monthly_budget": "50000.00", "extra": "25000.00", "redirect": true}})
	s.balance(a, "100000.00")
	if s.err != nil {
		return
	}
	if len(scenario.Results) != 3 || scenario.Results[0].Interest == scenario.Results[1].Interest {
		s.err = errors.New("нет различий между стратегиями")
		return
	}
	for _, r := range scenario.Results {
		if !r.Feasible {
			s.err = errors.New("недостижимый сценарий")
			return
		}
		fmt.Println(r.Strategy, r.Month, r.Interest)
	}
}

func (s *session) shortfall() {
	a := s.account("Карта для расходов", "3000.00")
	for i, v := range []string{"70000.00", "45000.00", "40000.00"} {
		s.post(a, i-2, "SALARY", v, "Оплата проекта")
		s.post(a, i-2, "HOUSING", []string{"40000.00", "25000.00", "20000.00"}[i], "Жильё")
		s.post(a, i-2, "GROCERIES", []string{"30000.00", "20000.00", "12500.00"}[i], "Продукты")
	}
	s.budget("35000.00", "10000.00")
	s.post(a, 0, "CAFES", "7500.00", "Кафе")
	s.recurring(a, "EXPENSE", "HOUSING", "Аренда мастерской", "18000.00", s.date.AddDate(0, 0, 2))
	s.balance(a, "3000.00")
}
