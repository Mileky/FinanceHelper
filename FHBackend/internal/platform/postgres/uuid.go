package postgres

import "github.com/jackc/pgx/v5/pgtype"

func UUID(s string) pgtype.UUID {
	var id pgtype.UUID
	if s == "" || id.Scan(s) != nil {
		return pgtype.UUID{}
	}
	return id
}

func CanonicalUUID(s string) pgtype.UUID {
	id := UUID(s)
	if id.String() != s {
		return pgtype.UUID{}
	}
	return id
}

func EntityID(s string) pgtype.UUID {
	id := CanonicalUUID(s)
	if id.Bytes == [16]byte{} {
		return pgtype.UUID{}
	}
	return id
}
