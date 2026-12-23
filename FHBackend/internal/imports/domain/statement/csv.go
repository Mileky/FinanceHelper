package statement

import (
	"bytes"
	"context"
	"encoding/csv"
	"errors"
	"io"
	"unicode/utf8"

	"golang.org/x/text/encoding/charmap"
)

func (d *document) readCSV(ctx context.Context, data []byte) error {
	if bytes.HasPrefix(data, []byte("PK\x03\x04")) {
		return ErrFormat
	}
	if i := bytes.IndexByte(data, 0); i >= 0 {
		return invalid("INVALID_FILE", bytes.Count(data[:i], []byte{'\n'})+1, 0)
	}
	var input io.Reader
	switch d.Options.Encoding {
	case "", "UTF-8":
		d.Options.Encoding = "UTF-8"
		data = bytes.TrimPrefix(data, []byte("\xef\xbb\xbf"))
		if !utf8.Valid(data) {
			line := 1
			for part := range bytes.Lines(data) {
				if !utf8.Valid(part) {
					return invalid("CSV_ENCODING", line, 0)
				}
				line++
			}
		}
		input = bytes.NewReader(data)
	case "Windows-1251":
		if i := bytes.IndexByte(data, 0x98); i >= 0 {
			return invalid("CSV_ENCODING", bytes.Count(data[:i], []byte{'\n'})+1, 0)
		}
		input = charmap.Windows1251.NewDecoder().Reader(bytes.NewReader(data))
	}
	if err := d.checkRecords(ctx, data); err != nil {
		return err
	}
	r := csv.NewReader(input)
	r.Comma = rune(d.Options.Delimiter[0])
	r.FieldsPerRecord = -1
	r.ReuseRecord = true
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		row, err := r.Read()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			if pos, ok := errors.AsType[*csv.ParseError](err); ok &&
				(errors.Is(err, csv.ErrBareQuote) || errors.Is(err, csv.ErrQuote)) {
				return invalid("CSV_QUOTE", pos.StartLine, len(row)+1)
			}
			return ErrFormat
		}
		line, _ := r.FieldPos(0)
		if err := d.record(line, row); err != nil {
			return err
		}
	}
	if len(d.Headers) == 0 {
		return invalid("INVALID_HEADER", 0, 0)
	}
	if len(d.Headers) < 2 {
		return invalid("INVALID_HEADER", d.Options.HeaderRow, 0)
	}
	return nil
}

func (d *document) checkRecords(ctx context.Context, data []byte) error {
	const maxRecord = 64 << 10
	var counts [256]int
	start, line, first := 0, 1, 1
	quoted := false
	for i := 0; i <= len(data); i++ {
		if i%65536 == 0 && ctx.Err() != nil {
			return ctx.Err()
		}
		if i-start > maxRecord {
			return ErrLimit
		}
		if i < len(data) {
			b := data[i]
			if b == '"' {
				quoted = !quoted
			}
			if b != '\n' {
				if !quoted {
					counts[b]++
				}
				continue
			}
			line++
			if quoted {
				continue
			}
		}
		if quoted && d.Options.Delimiter == "" {
			return invalid("CSV_QUOTE", first, 0)
		}
		if first == d.Options.HeaderRow && d.Options.Delimiter == "" {
			var best int
			for _, candidate := range []byte{';', ',', '\t', '|'} {
				if counts[candidate] > best {
					d.Options.Delimiter = string(candidate)
					best = counts[candidate]
				}
			}
			if d.Options.Delimiter == "" && start < len(data) {
				return invalid("CSV_DELIMITER", first, 0)
			}
		}
		if d.Options.Delimiter != "" && counts[d.Options.Delimiter[0]] >= MaxColumns {
			return ErrLimit
		}
		for _, k := range []byte{';', ',', '\t', '|'} {
			counts[k] = 0
		}
		start, first = i+1, line
	}
	if d.Options.Delimiter == "" {
		return invalid("INVALID_HEADER", 0, 0)
	}
	return nil
}
