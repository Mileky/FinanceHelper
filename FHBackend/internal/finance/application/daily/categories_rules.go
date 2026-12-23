package daily

import (
	"cmp"
	"context"
	"errors"
	"regexp"
	"slices"
	"strings"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type RuleInput struct {
	UserCategoryID   string `json:"user_category_id"`
	Merchant         string `json:"merchant,omitempty"`
	Description      string `json:"description,omitempty"`
	MCC              string `json:"mcc,omitempty"`
	Priority         int32  `json:"priority"`
	Enabled          *bool  `json:"enabled,omitempty"`
	ExpectedRevision int64  `json:"expected_revision,omitempty"`
}

type Rule struct {
	ID             string `json:"id"`
	UserCategoryID string `json:"user_category_id"`
	Merchant       string `json:"merchant"`
	Description    string `json:"description"`
	MCC            string `json:"mcc"`
	Priority       int32  `json:"priority"`
	Enabled        bool   `json:"enabled"`
	Revision       int64  `json:"revision"`
}

type SuggestionInput struct {
	Kind        string       `json:"kind"`
	Merchant    string       `json:"merchant,omitempty"`
	Description string       `json:"description,omitempty"`
	MCC         string       `json:"mcc,omitempty"`
	Manual      *CategoryRef `json:"manual,omitempty"`
}

type Suggestion struct {
	Source               string            `json:"source"`
	Category             *CategorySnapshot `json:"category,omitempty"`
	CandidateCategoryIDs []string          `json:"candidate_category_ids,omitempty"`
}

var mccFormat = regexp.MustCompile(`^[0-9]{4}$`)

func ValidMCC(s string) bool { return s == "" || s != "0000" && mccFormat.MatchString(s) }

func normalizeRuleText(value string) string {
	return strings.ToLower(strings.Join(strings.Fields(value), " "))
}

func validateRuleText(merchant, description, mcc string) error {
	switch {
	case !validText(merchant, 200):
		return validation.Field(ErrInvalid, "merchant", validation.Invalid)
	case !validText(description, 1000):
		return validation.Field(ErrInvalid, "description", validation.Invalid)
	case !ValidMCC(mcc):
		return validation.Field(ErrInvalid, "mcc", validation.InvalidFormat)
	}
	return nil
}

func (s *Service) Rules(ctx context.Context, actor identity.Principal, filter Filter) (Page[Rule], error) {
	f, err := categoryFilter(filter, false, false)
	if err != nil {
		return Page[Rule]{}, err
	}
	return within(ctx, s, actor, func(ctx context.Context, u Session) (Page[Rule], error) {
		rows, err := u.Categories.ListRules(ctx, u.Owner, f)
		return categoryPage(rows, f.Limit, func(r Rule) string { return r.ID }, err)
	})
}

func (s *Service) Rule(ctx context.Context, actor identity.Principal, id string) (Rule, error) {
	if !ledger.ValidID(id) {
		return Rule{}, validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, actor, func(ctx context.Context, u Session) (Rule, error) {
		return u.Categories.GetRule(ctx, u.Owner, id)
	})
}

func (s *Service) CreateRule(ctx context.Context, actor identity.Principal, meta Metadata, in RuleInput) (Rule, error) {
	if in.ExpectedRevision != 0 {
		return Rule{}, validation.Field(ErrInvalid, "expected_revision", validation.Unexpected)
	}
	return s.saveRule(ctx, actor, meta, "rule.create", "", in)
}

func (s *Service) UpdateRule(ctx context.Context, actor identity.Principal, meta Metadata, id string, in RuleInput) (Rule, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Rule{}, err
	}
	return s.saveRule(ctx, actor, meta, "rule.update", id, in)
}

func (s *Service) saveRule(ctx context.Context, actor identity.Principal, meta Metadata, scope, id string, in RuleInput) (Rule, error) {
	if in.Priority < 0 || in.Priority > 1_000_000 {
		return Rule{}, validation.Field(ErrInvalid, "priority", validation.OutOfRange)
	}
	if err := validateRuleText(in.Merchant, in.Description, in.MCC); err != nil {
		return Rule{}, err
	}
	r := Rule{
		ID: id, UserCategoryID: in.UserCategoryID, Priority: in.Priority, Revision: in.ExpectedRevision,
		Merchant: normalizeRuleText(in.Merchant), Description: normalizeRuleText(in.Description), MCC: in.MCC, Enabled: true,
	}
	if r.specificity() == 0 {
		return Rule{}, validation.Field(ErrInvalid, "body", validation.Required)
	}
	if in.Enabled != nil {
		r.Enabled = *in.Enabled
	}
	return mutate(ctx, s, actor, meta, scope, r, func(ctx context.Context, u Session) (Rule, error) {
		if _, err := u.activeCategory(ctx, r.UserCategoryID); errors.Is(err, ErrInvalid) {
			return Rule{}, validation.Field(err, "user_category_id", validation.InvalidID)
		} else if err != nil {
			return Rule{}, err
		}
		return u.Categories.SaveRule(ctx, u.Owner, r)
	})
}

func (s *Service) DisableRule(ctx context.Context, actor identity.Principal, meta Metadata, id string, expectedRevision int64) (Rule, error) {
	if err := validateRevision(id, expectedRevision); err != nil {
		return Rule{}, err
	}
	payload := struct {
		ID       string
		Revision int64
	}{id, expectedRevision}
	return mutate(ctx, s, actor, meta, "rule.disable", payload, func(ctx context.Context, u Session) (Rule, error) {
		return u.Categories.DisableRule(ctx, u.Owner, id, expectedRevision)
	})
}

func (r Rule) specificity() int {
	count := 0
	for _, s := range []string{r.Merchant, r.Description, r.MCC} {
		if s != "" {
			count++
		}
	}
	return count
}

func BestTargets(rules []Rule) []string {
	rules = slices.Clone(rules)
	slices.SortFunc(rules, func(a, b Rule) int {
		return cmp.Or(cmp.Compare(b.Priority, a.Priority), cmp.Compare(b.specificity(), a.specificity()), cmp.Compare(a.ID, b.ID))
	})
	var targets []string
	seen := make(map[string]bool)
	for _, r := range rules {
		if r.Priority != rules[0].Priority || r.specificity() != rules[0].specificity() {
			break
		}
		if !seen[r.UserCategoryID] {
			seen[r.UserCategoryID] = true
			targets = append(targets, r.UserCategoryID)
		}
	}
	return targets
}

func (s *Service) SuggestCategory(ctx context.Context, actor identity.Principal, in SuggestionInput) (Suggestion, error) {
	return within(ctx, s, actor, func(ctx context.Context, u Session) (Suggestion, error) {
		return u.Suggest(ctx, in)
	})
}

func (u Session) Suggest(ctx context.Context, in SuggestionInput) (Suggestion, error) {
	if !categoryKind(in.Kind) {
		return Suggestion{}, validation.Field(ErrInvalid, "kind", validation.Invalid)
	}
	if err := validateRuleText(in.Merchant, in.Description, in.MCC); err != nil {
		return Suggestion{}, err
	}
	choose := func(source string, ref CategoryRef) (Suggestion, error) {
		c, err := u.Snapshot(ctx, in.Kind, ref)
		if err != nil {
			return Suggestion{}, err
		}
		return Suggestion{Source: source, Category: &c}, nil
	}
	if in.Manual != nil {
		choice, err := choose("MANUAL", *in.Manual)
		if errors.Is(err, ErrInvalid) {
			return Suggestion{}, validation.Field(err, "manual", validation.Invalid)
		}
		return choice, err
	}
	rules, err := u.Categories.MatchingRules(ctx, u.Owner, in.Kind, normalizeRuleText(in.Merchant), normalizeRuleText(in.Description), in.MCC)
	if err != nil {
		return Suggestion{}, err
	}
	ids := BestTargets(rules)
	if len(ids) == 1 {
		return choose("RULE", CategoryRef{UserCategoryID: ids[0]})
	}
	return Suggestion{Source: "REVIEW", CandidateCategoryIDs: ids}, nil
}

func (u Session) resolveCategory(ctx context.Context, kind string, ref CategoryRef, merchant, description, mcc string) (CategorySnapshot, error) {
	in := SuggestionInput{Kind: kind, Merchant: merchant, Description: description, MCC: mcc}
	if ref != (CategoryRef{}) {
		in.Manual = &ref
	}
	suggestion, err := u.Suggest(ctx, in)
	if err != nil {
		return CategorySnapshot{}, err
	}
	if len(suggestion.CandidateCategoryIDs) > 0 {
		return CategorySnapshot{}, ErrConflict
	}
	if suggestion.Category == nil {
		return CategorySnapshot{}, ErrInvalid
	}
	return *suggestion.Category, nil
}
