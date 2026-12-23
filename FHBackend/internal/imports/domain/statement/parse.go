package statement

import (
	"context"
	"path"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	maxCellBytes = 16 << 10
	maxExpanded  = 64 << 20
)

func (o Options) Validate() error {
	if o.HeaderRow < 0 || o.HeaderRow > PreviewSize ||
		!slices.Contains([]string{"", ";", ",", "\t", "|"}, o.Delimiter) ||
		!slices.Contains([]string{"", "UTF-8", "Windows-1251"}, o.Encoding) ||
		!validText(o.Sheet, 31) || o.Sheet != "" && (o.Encoding != "" || o.Delimiter != "") {
		return ErrMapping
	}
	return nil
}

func (m Mapping) Validate() error {
	return m.validate(MaxColumns)
}

func (m Mapping) ValidateWidth(n int) error {
	if n < 1 || n > MaxColumns {
		return ErrMapping
	}
	return m.validate(n)
}

func (m Mapping) validate(width int) error {
	if m.Date == 0 || m.Amount == 0 && (m.Income == 0 || m.Expense == 0 || m.PositiveExpense) ||
		m.Amount != 0 && (m.Income != 0 || m.Expense != 0) {
		return ErrMapping
	}
	var seen [MaxColumns + 1]bool
	for _, col := range []int{m.Date, m.Amount, m.Income, m.Expense, m.Description, m.Merchant,
		m.MCC, m.ExternalID, m.Account, m.Currency} {
		if col == 0 {
			continue
		}
		if col < 1 || col > width || seen[col] {
			return ErrMapping
		}
		seen[col] = true
	}
	return nil
}

func Inspect(ctx context.Context, filename string, data []byte, opts Options) (Inspection, error) {
	doc := document{Inspection: Inspection{Options: opts, Sheets: []string{}, Headers: []string{}}}
	if err := doc.read(ctx, filename, data); err != nil {
		return Inspection{}, err
	}
	return doc.Inspection, nil
}

func Parse(
	ctx context.Context,
	filename string,
	data []byte,
	opts Options,
	mapping Mapping,
) ([]Row, error) {
	if err := mapping.Validate(); err != nil {
		return nil, err
	}
	doc := document{Inspection: Inspection{Options: opts}, mapping: &mapping}
	if err := doc.read(ctx, filename, data); err != nil {
		return nil, err
	}
	if len(doc.rows) == 0 {
		return nil, invalid("NO_ROWS", 0, 0)
	}
	return doc.rows, nil
}

type document struct {
	Inspection
	mapping  *Mapping
	rows     []Row
	date1904 bool
	expanded int
}

func (d *document) read(ctx context.Context, filename string, data []byte) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if len(data) > MaxBytes {
		return ErrLimit
	}
	if len(data) == 0 || !validText(filename, 255) || strings.ContainsAny(filename, "/\\:") {
		return ErrFormat
	}
	if err := d.Options.Validate(); err != nil {
		return err
	}
	if d.Options.HeaderRow == 0 {
		d.Options.HeaderRow = 1
	}
	switch strings.ToLower(path.Ext(filename)) {
	case ".csv":
		d.Format = "CSV"
		if d.Options.Sheet != "" {
			return ErrMapping
		}
		return d.readCSV(ctx, data)
	case ".xlsx":
		d.Format = "XLSX"
		if d.Options.Encoding != "" || d.Options.Delimiter != "" {
			return ErrMapping
		}
		err := d.readXLSX(ctx, data)
		if err == ErrFormat {
			return invalid("INVALID_XLSX", 0, 0)
		}
		return err
	default:
		return ErrFormat
	}
}

func validText(s string, maxRunes int) bool {
	return utf8.ValidString(s) && utf8.RuneCountInString(s) <= maxRunes &&
		strings.IndexFunc(s, unicode.IsControl) < 0
}

func (d *document) record(number int, fields []string) error {
	if len(fields) > MaxColumns {
		return ErrLimit
	}
	empty := true
	for i, value := range fields {
		d.expanded += len(value)
		if d.expanded > maxExpanded || len(value) > maxCellBytes {
			return ErrLimit
		}
		fields[i] = strings.TrimSpace(value)
		if fields[i] != "" {
			empty = false
			if formula(fields[i]) {
				return invalid("FORMULA_NOT_ALLOWED", number, i+1)
			}
		}
	}
	if number < d.Options.HeaderRow || empty {
		return nil
	}
	if number == d.Options.HeaderRow {
		for i, label := range fields {
			if !validText(label, 256) {
				return invalid("INVALID_HEADER", number, i+1)
			}
		}
		d.Headers = slices.Clone(fields)
		if d.mapping != nil {
			return d.mapping.validate(len(fields))
		}
		return nil
	}
	d.RowCount++
	if d.RowCount > MaxRows {
		return ErrLimit
	}
	if d.mapping != nil {
		if len(d.Headers) == 0 {
			return ErrMapping
		}
		row := d.normalize(number, fields)
		if len(fields) > len(d.Headers) {
			row.Errors = append(row.Errors, "EXTRA_COLUMNS")
		}
		d.rows = append(d.rows, row)
	}
	return nil
}
