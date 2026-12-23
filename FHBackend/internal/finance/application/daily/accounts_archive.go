package daily

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"regexp"

	"FinanceHelperBackend/internal/finance/domain/money"
)

type ArchiveAccount struct {
	ExpectedRevision int64  `json:"expected_revision"`
	ConfirmLinks     bool   `json:"confirm_links,omitempty"`
	LinksVersion     string `json:"links_version,omitempty"`
}

var archiveVersion = regexp.MustCompile(`^[0-9a-f]{64}$`)

func (in ArchiveAccount) valid() bool {
	if in.ConfirmLinks {
		return in.ExpectedRevision > 0 && archiveVersion.MatchString(in.LinksVersion)
	}
	return in.ExpectedRevision > 0 && in.LinksVersion == ""
}

type AccountLink struct {
	Kind     string
	ID       string
	Revision int64
}

type AccountLinkGroup struct {
	Kind  string   `json:"kind"`
	Count int      `json:"count"`
	IDs   []string `json:"ids"`
}

type AccountArchiveConflict struct {
	Balance      money.Money
	Links        []AccountLinkGroup
	LinksVersion string
}

func (*AccountArchiveConflict) Error() string { return ErrConflict.Error() }
func (*AccountArchiveConflict) Unwrap() error { return ErrConflict }

func (in ArchiveAccount) check(a Account, links []AccountLink) error {
	if a.Balance.IsZero() && len(links) == 0 && !in.ConfirmLinks {
		return nil
	}
	conflict := &AccountArchiveConflict{Balance: a.Balance, Links: []AccountLinkGroup{}}
	if a.Balance.IsZero() && len(links) > 0 {
		snapshot, err := json.Marshal(struct {
			ID       string
			Revision int64
			Links    []AccountLink
		}{a.ID, a.Revision, links})
		if err != nil {
			return err
		}
		sum := sha256.Sum256(snapshot)
		conflict.LinksVersion = hex.EncodeToString(sum[:])
		if in.ConfirmLinks && in.LinksVersion == conflict.LinksVersion {
			return nil
		}
	}
	for _, link := range links {
		n := len(conflict.Links)
		if n == 0 || conflict.Links[n-1].Kind != link.Kind {
			conflict.Links = append(conflict.Links, AccountLinkGroup{Kind: link.Kind})
		}
		group := &conflict.Links[len(conflict.Links)-1]
		group.IDs = append(group.IDs, link.ID)
		group.Count++
	}
	return conflict
}
