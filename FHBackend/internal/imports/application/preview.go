package imports

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"slices"
	"strings"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/validation"
)

func digest(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func (s *Service) Upload(ctx context.Context, p identity.Principal, m daily.Metadata,
	name string, data []byte, in UploadInput) (Batch, error) {
	if len(data) > statement.MaxBytes {
		return Batch{}, statement.ErrLimit
	}
	switch {
	case (in.TemplateID == "") != (in.Mapping != nil):
		return Batch{}, validation.Field(daily.ErrInvalid, "mapping", validation.Mismatch)
	case in.TemplateID != "" && !ledger.ValidID(in.TemplateID):
		return Batch{}, validation.Field(daily.ErrInvalid, "template_id", validation.InvalidID)
	case in.TemplateID == "" && in.TemplateRevision != 0 || in.TemplateID != "" && in.TemplateRevision < 1:
		return Batch{}, validation.Field(daily.ErrInvalid, "template_revision", validation.Invalid)
	case len(in.Accounts) > 100:
		return Batch{}, validation.Field(daily.ErrInvalid, "accounts", validation.OutOfRange)
	}
	hash := digest(data)
	payload := struct {
		Name, Hash string
		Input      UploadInput
	}{name, hash, in}
	return mutate(ctx, s, p, m, "upload", "", payload, func(ctx context.Context, u session) (Batch, error) {
		n, err := u.store.RecentCount(ctx, u.Owner)
		if err != nil {
			return Batch{}, err
		}
		if n >= s.rate {
			return Batch{}, ErrRateLimit
		}
		b := Batch{ID: u.CommandID, OwnerID: u.Owner, CreatedAt: u.At, Revision: 1, Name: name, Status: Preview,
			SourceHash: hash, Parameters: in, Rebases: []Rebase{}}
		rows, err := u.parse(ctx, &b, data)
		if err != nil {
			return Batch{}, err
		}
		if err = u.propose(ctx, &b, rows); err != nil {
			return Batch{}, err
		}
		b.Counts = countRows(rows)
		b.Preview, err = u.estimate(ctx, b, rows)
		if err != nil {
			return Batch{}, err
		}
		if err = u.store.SaveBatch(ctx, b); err != nil {
			return Batch{}, err
		}
		if err = u.store.SaveRows(ctx, b, rows); err != nil {
			return Batch{}, err
		}
		if s.predictor != nil && b.Counts.NeedsReview > 0 {
			err = u.store.Enqueue(ctx, b, Enrich, u.Meta.RequestID)
		}
		return b, err
	})
}

func (u session) parse(ctx context.Context, b *Batch, data []byte) ([]Row, error) {
	in := &b.Parameters
	var template Template
	if in.TemplateID != "" {
		t, err := u.store.Template(ctx, u.Owner, in.TemplateID)
		if err != nil {
			return nil, err
		}
		if t.Revision != in.TemplateRevision || in.Options != (statement.Options{}) && t.Options != in.Options {
			return nil, daily.ErrConflict
		}
		template = t
		in.Options, in.Mapping = t.Options, &t.Mapping
	}
	file, err := statement.Inspect(ctx, b.Name, data, in.Options)
	if err != nil {
		return nil, err
	}
	if template.ID != "" && !matches(template, file) {
		return nil, statement.ErrMapping
	}
	b.Format, in.Options = file.Format, file.Options
	parsed, err := statement.Parse(ctx, b.Name, data, file.Options, *in.Mapping)
	if err != nil {
		return nil, err
	}
	accounts := map[string]AccountMapping{}
	cards := map[string]CardSource{}
	if len(in.Accounts) > 0 && in.Mapping.Account == 0 {
		return nil, validation.Field(daily.ErrInvalid, "mapping.account", validation.Required)
	}
	if in.AccountID != "" && in.CardID != "" {
		return nil, validation.Field(daily.ErrInvalid, "card_id", validation.Mismatch)
	}
	for i, a := range in.Accounts {
		path := validation.Index("accounts", i)
		if _, exists := accounts[a.Label]; exists || !validText(a.Label, 100) {
			return nil, validation.Field(daily.ErrInvalid, path+".label", validation.Invalid)
		}
		if (a.AccountID == "") == (a.CardID == "") {
			return nil, validation.Field(daily.ErrInvalid, path+".account_id", validation.Mismatch)
		}
		accounts[a.Label] = a
	}
	fallback := AccountMapping{AccountID: in.AccountID, CardID: in.CardID}
	for i, source := range append(slices.Clip(in.Accounts), fallback) {
		var err error
		switch {
		case source.AccountID != "":
			_, err = u.active(ctx, source.AccountID)
		case source.CardID != "":
			cards[source.CardID], err = u.card(ctx, source.CardID)
		}
		if err != nil {
			if i < len(in.Accounts) {
				err = validation.Prefix(err, validation.Index("accounts", i))
			}
			return nil, err
		}
	}
	for kind, ref := range map[string]*daily.CategoryRef{daily.Income: in.IncomeCategory, daily.Expense: in.ExpenseCategory} {
		if ref != nil {
			if _, err := u.Snapshot(ctx, kind, *ref); err != nil {
				if errors.Is(err, daily.ErrInvalid) {
					return nil, validation.Field(err, strings.ToLower(kind)+"_category", validation.Invalid)
				}
				return nil, err
			}
		}
	}
	label := ""
	multiple := false
	for _, x := range parsed {
		if x.Account == "" {
			continue
		}
		if label != "" && label != x.Account {
			multiple = true
			break
		}
		label = x.Account
	}
	rows := make([]Row, len(parsed))
	for i, x := range parsed {
		source := fallback
		if in.Mapping.Account != 0 && x.Account != "" && (len(accounts) > 0 || multiple) {
			source = accounts[x.Account]
		}
		d := Decision{Number: x.Number, Action: Create, Kind: x.Direction, Date: x.Date, AccountID: source.AccountID,
			CardID: source.CardID, DebtRevision: cards[source.CardID].Revision}
		rows[i] = Row{Original: x, Decision: d, Status: Ready, Revision: 1, Warnings: []string{}, Candidates: []Candidate{}}
		if d.CardID != "" && x.Date != "" && x.Date < cards[d.CardID].OpeningDate {
			rows[i].flag("BEFORE_OPENING")
		}
	}
	return rows, nil
}

func norm(v string) string { return strings.ToLower(strings.Join(strings.Fields(v), " ")) }
func (r *Row) flag(reason string) {
	if !slices.Contains(r.Warnings, reason) {
		r.Warnings = append(r.Warnings, reason)
	}
	r.Status = Review
	r.Decision.Action = Fix
}

func (u session) propose(ctx context.Context, b *Batch, rows []Row) error {
	rules, err := u.store.Rules(ctx, u.Owner)
	if err != nil {
		return err
	}
	matches, err := u.store.Matches(ctx, *b, rows)
	if err != nil {
		return err
	}

	refs := map[[2]string]*Row{}
	seen := map[purchaseKey]*Row{}
	transfers := transferIndex{}
	transferred := map[string]bool{}
	cardCredits := map[movementKey]int{}
	for i := range rows {
		r := &rows[i]
		r.preparePreview(u.Today, matches[r.Original.Number])
		r.checkExternalID(refs)
		r.reviewCandidates()
		if r.Status == Skipped && existingTransfer(*r) {
			transferred[r.FactID] = true
		}
		if r.Status == Skipped || len(r.Original.Errors) > 0 {
			continue
		}

		key := purchaseKey{r.movement(), r.Decision.sourceKey()}
		if first := seen[key]; first != nil {
			markSimilar(first, r, "SIMILAR_ROW")
		} else {
			seen[key] = r
		}
		if r.Decision.CardID == "" {
			transfers.add(key.movementKey, r)
		} else if r.Original.Direction == daily.Income {
			cash := key.movementKey
			cash.direction = daily.Expense
			cardCredits[cash] = r.Original.Number
		}
		classify(r, b.Parameters, rules[r.Original.Direction])
	}
	transfers.flagPairs(rows)
	for i := range rows {
		r := &rows[i]
		if r.Status == Skipped && r.Decision.CardID == "" && transferred[r.FactID] {
			r.Decision.Kind = daily.Transfer
		}
	}
	for i := range rows {
		r := &rows[i]
		if r.Status == Skipped || len(r.Original.Errors) > 0 {
			continue
		}
		key := r.movement()
		switch {
		case r.Decision.CardID == "" && cardCredits[key] != 0:
			r.flag("POSSIBLE_DEBT_PAYMENT")
			r.Candidates = append(r.Candidates, Candidate{Kind: "POSSIBLE_DEBT_PAYMENT", Number: cardCredits[key]})
		case r.Decision.CardID != "" && key.direction == daily.Income:
			key.direction = daily.Expense
			for _, debit := range transfers[key] {
				r.Candidates = append(r.Candidates, Candidate{Kind: "POSSIBLE_DEBT_PAYMENT", Number: debit.Original.Number})
			}
		}
	}
	return u.computeRebases(ctx, b, rows, Ready)
}

func (r *Row) preparePreview(today string, matches []Candidate) {
	x := r.Original
	raw, _ := json.Marshal([]string{r.Decision.sourceKey(), x.Direction, x.Date, x.Amount.String(), norm(x.Merchant), norm(x.Description)})
	r.Fingerprint = digest(raw)
	r.Candidates = append(r.Candidates, matches...)
	if len(x.Errors) > 0 {
		r.flag("INVALID_ROW")
	}
	if x.Date > today {
		r.flag("FUTURE_DATE")
	}
	if r.Decision.sourceKey() == "" {
		r.flag("ACCOUNT_REQUIRED")
	}
}

func (r *Row) checkExternalID(refs map[[2]string]*Row) {
	if r.Original.ExternalID == "" || r.Decision.sourceKey() == "" {
		return
	}
	ref := [2]string{r.Decision.sourceKey(), r.Original.ExternalID}
	first := refs[ref]
	if first == nil {
		refs[ref] = r
		return
	}
	r.flag("DUPLICATE_EXTERNAL_ID")
	r.Candidates = append(r.Candidates, Candidate{Kind: "SAME_EXTERNAL_ID", Number: first.Original.Number})
	if first.Status != Skipped {
		first.flag("DUPLICATE_EXTERNAL_ID")
	}
}

func (r *Row) reviewCandidates() {
	exact := false
	for _, c := range r.Candidates {
		switch c.Kind {
		case "EXACT", "EXTERNAL_ID":
			exact = true
			r.FactID = c.ID
		case "OCCURRENCE", "INSTALLMENT":
			r.flag("SCHEDULE_MATCH")
		case "PURCHASE":
			r.Decision.Kind = daily.Refund
			r.flag("POSSIBLE_REFUND")
		case "CARD_ORIGINAL":
			continue
		default:
			r.flag("POSSIBLE_DUPLICATE")
		}
	}
	if exact {
		r.Status, r.Decision.Action, r.Warnings = Skipped, Skip, []string{"ALREADY_IMPORTED"}
	}
}

type movementKey struct {
	date      string
	amount    money.Money
	direction string
}

type purchaseKey struct {
	movementKey
	account string
}

func (r *Row) movement() movementKey {
	x := r.Original
	return movementKey{x.Date, x.Amount, x.Direction}
}

type transferIndex map[movementKey][]*Row

func (index transferIndex) add(key movementKey, r *Row) {
	group := index[key]
	if len(group) == 0 || len(group) == 1 && group[0].Decision.AccountID != r.Decision.AccountID {
		index[key] = append(group, r)
	}
}

func (index transferIndex) flagPairs(rows []Row) {
	for i := range rows {
		r := &rows[i]
		if r.Status == Skipped || len(r.Original.Errors) > 0 || r.Decision.CardID != "" {
			continue
		}
		other := r.movement()
		if other.direction == daily.Income {
			other.direction = daily.Expense
		} else {
			other.direction = daily.Income
		}
		for _, candidate := range index[other] {
			if candidate.Decision.AccountID == r.Decision.AccountID {
				continue
			}
			r.flag("POSSIBLE_TRANSFER")
			r.Candidates = append(r.Candidates, Candidate{Kind: "POSSIBLE_TRANSFER", Number: candidate.Original.Number})
			break
		}
	}
}

func markSimilar(a, b *Row, reason string) {
	a.flag(reason)
	b.flag(reason)
	if len(a.Candidates) < 16 {
		a.Candidates = append(a.Candidates, Candidate{Kind: reason, Number: b.Original.Number})
	}
	b.Candidates = append(b.Candidates, Candidate{Kind: reason, Number: a.Original.Number})
}

func classify(r *Row, in UploadInput, rules []daily.Rule) {
	x := r.Original
	merchant, desc := norm(x.Merchant), norm(x.Description)
	text := merchant + " " + desc
	if r.Decision.CardID != "" {
		if x.Direction == daily.Income {
			r.Decision.Kind = CardRefund
			if strings.Contains(text, "погашен") || strings.Contains(text, "пополнен") || strings.Contains(text, "payment") {
				r.Decision.Kind = DebtPayment
			}
			r.flag("CARD_CREDIT_REVIEW")
			return
		}
		r.Decision.Kind = CardPurchase
		if strings.Contains(text, "перевод") || strings.Contains(text, "transfer") {
			r.flag("CARD_DEBIT_REVIEW")
		}
		classifyCategory(r, in, rules, merchant, desc)
		return
	}
	switch {
	case strings.Contains(text, "перевод") || strings.Contains(text, "transfer") || strings.Contains(text, "между счетами"):
		r.Decision.Kind = daily.Transfer
		r.flag("POSSIBLE_TRANSFER")
	case x.Direction == daily.Income && (strings.Contains(text, "возврат") || strings.Contains(text, "refund")):
		r.Decision.Kind = daily.Refund
		r.flag("POSSIBLE_REFUND")
	case x.Direction == daily.Expense && (strings.Contains(text, "погашен") || strings.Contains(text, "кредит") || strings.Contains(text, "loan")):
		r.Decision.Kind = DebtPayment
		r.flag("POSSIBLE_DEBT_PAYMENT")
	}
	if r.Decision.Kind != x.Direction {
		return
	}
	classifyCategory(r, in, rules, merchant, desc)
}

func classifyCategory(r *Row, in UploadInput, rules []daily.Rule, merchant, desc string) {
	x := r.Original
	var found []daily.Rule
	for _, rule := range rules {
		if (rule.Merchant == "" || rule.Merchant == merchant) && (rule.Description == "" || rule.Description == desc) &&
			(rule.MCC == "" || rule.MCC == x.MCC) {
			found = append(found, rule)
		}
	}
	ids := daily.BestTargets(found)
	switch {
	case len(ids) > 1:
		r.flag("AMBIGUOUS_RULE")
		for _, id := range ids[:min(5, len(ids))] {
			r.Candidates = append(r.Candidates, Candidate{Kind: "CATEGORY", ID: id})
		}
	case len(ids) == 1:
		r.Decision.Category = &daily.CategoryRef{UserCategoryID: ids[0]}
		r.CategorySource = "RULE"
	case x.Direction == daily.Expense && mccCategory[x.MCC] != "":
		r.Decision.Category = &daily.CategoryRef{SystemCode: mccCategory[x.MCC]}
		r.CategorySource = "MCC"
	default:
		r.Decision.Category = in.ExpenseCategory
		if x.Direction == daily.Income {
			r.Decision.Category = in.IncomeCategory
		}
		if r.Decision.Category == nil {
			r.flag("CATEGORY_REQUIRED")
		} else {
			r.CategorySource = "DEFAULT"
		}
	}
}

var mccCategory = map[string]string{
	"5411": "GROCERIES", "5499": "GROCERIES", "5812": "CAFES", "5814": "CAFES", "4111": "TRANSPORT",
	"4121": "TAXI", "5912": "HEALTH", "4814": "COMMUNICATION", "4900": "UTILITIES",
}
