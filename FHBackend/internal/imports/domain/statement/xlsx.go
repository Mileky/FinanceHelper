package statement

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"io"
	"io/fs"
	"strings"
)

const (
	maxParts   = 256
	maxCells   = 1_000_000
	maxStrings = 200_000
)

type sheet struct {
	name string
	id   string
}

type workbook struct {
	files   map[string]*zip.File
	sheets  []sheet
	targets map[string]string
	strings []string
	cells   int
}

func openWorkbook(data []byte) (*workbook, error) {
	if !bytes.HasPrefix(data, []byte("PK\x03\x04")) {
		return nil, ErrFormat
	}
	if bytes.Count(data, []byte("PK\x01\x02")) > maxParts {
		return nil, ErrLimit
	}
	z, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return nil, ErrFormat
	}
	if len(z.File) > maxParts {
		return nil, ErrLimit
	}
	w := &workbook{files: make(map[string]*zip.File), targets: make(map[string]string)}
	left := uint64(maxExpanded)
	for _, f := range z.File {
		name := strings.TrimSuffix(f.Name, "/")
		if !fs.ValidPath(name) || name == "." || strings.ContainsAny(name, "\\:%") || !validText(name, 255) ||
			f.Flags&1 != 0 || f.Method != zip.Store && f.Method != zip.Deflate {
			return nil, ErrFormat
		}
		if f.UncompressedSize64 > left {
			return nil, ErrLimit
		}
		left -= f.UncompressedSize64
		if f.FileInfo().IsDir() && f.UncompressedSize64 == 0 {
			continue
		}
		lower := strings.ToLower(name)
		if !f.Mode().IsRegular() || w.files[name] != nil || strings.HasSuffix(lower, ".bin") ||
			strings.HasPrefix(lower, "xl/externallinks/") || strings.HasPrefix(lower, "xl/embeddings/") {
			return nil, ErrFormat
		}
		w.files[name] = f
	}
	return w, nil
}

func (d *document) readXLSX(ctx context.Context, data []byte) error {
	w, err := openWorkbook(data)
	if err != nil {
		return err
	}
	if err := w.metadata(ctx, d); err != nil {
		return err
	}
	if d.Options.Sheet == "" {
		d.Options.Sheet = w.sheets[0].name
	}
	selected := false
	for _, s := range w.sheets {
		d.Sheets = append(d.Sheets, s.name)
		active := s.name == d.Options.Sheet
		selected = selected || active
		worksheet := sheetReader{book: w, doc: d, selected: active}
		if err := w.walk(ctx, w.targets[s.id], "worksheet", worksheet.visit); err != nil {
			if active && worksheet.inCell && errors.Is(err, ErrFormat) {
				reason, _, _ := FormatDetails(err)
				if reason == "INVALID_FILE" {
					reason = "INVALID_XLSX"
				}
				return invalid(reason, worksheet.row, worksheet.col)
			}
			return err
		}
		if !worksheet.hasData {
			return ErrFormat
		}
	}
	if !selected {
		return ErrMapping
	}
	for name := range w.files {
		root := ""
		if strings.HasSuffix(strings.ToLower(name), ".rels") {
			root = "Relationships"
		}
		if err := w.walk(ctx, name, root, nil); err != nil {
			return err
		}
	}
	return nil
}

func (w *workbook) metadata(ctx context.Context, d *document) error {
	valid := false
	checkType := func(tok xml.Token, _ string) error {
		e, ok := tok.(xml.StartElement)
		if ok && e.Name.Local == "Override" && attr(e, "PartName") == "/xl/workbook.xml" {
			valid = attr(e, "ContentType") == "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
		}
		return nil
	}
	if err := w.walk(ctx, "[Content_Types].xml", "Types", checkType); err != nil {
		return err
	}
	if !valid {
		return ErrFormat
	}
	pages := func(tok xml.Token, parent string) error {
		e, ok := tok.(xml.StartElement)
		if !ok {
			return nil
		}
		switch e.Name.Local {
		case "workbookPr":
			switch attr(e, "date1904") {
			case "1", "true":
				d.date1904 = true
			case "", "0", "false":
			default:
				return ErrFormat
			}
		case "sheet":
			name, id := attr(e, "name"), attr(e, "id")
			if parent != "sheets" || name == "" || !validText(name, 31) || id == "" {
				return ErrFormat
			}
			if len(w.sheets) >= maxParts {
				return ErrLimit
			}
			for _, old := range w.sheets {
				if old.id == id || strings.EqualFold(old.name, name) {
					return ErrFormat
				}
			}
			w.sheets = append(w.sheets, sheet{name: name, id: id})
		}
		return nil
	}
	if err := w.walk(ctx, "xl/workbook.xml", "workbook", pages); err != nil {
		return err
	}
	if len(w.sheets) == 0 {
		return ErrFormat
	}
	relation := func(tok xml.Token, _ string) error {
		e, ok := tok.(xml.StartElement)
		if !ok || e.Name.Local != "Relationship" || !strings.HasSuffix(attr(e, "Type"), "/worksheet") {
			return nil
		}
		id, target := attr(e, "Id"), attr(e, "Target")
		if strings.HasPrefix(target, "/") {
			target = strings.TrimPrefix(target, "/")
		} else {
			target = "xl/" + target
		}
		if id == "" || w.targets[id] != "" || !strings.HasPrefix(target, "xl/worksheets/") || w.files[target] == nil {
			return ErrFormat
		}
		w.targets[id] = target
		return nil
	}
	if err := w.walk(ctx, "xl/_rels/workbook.xml.rels", "Relationships", relation); err != nil {
		return err
	}
	if w.files["xl/sharedStrings.xml"] != nil {
		var table sharedTable
		if err := w.walk(ctx, "xl/sharedStrings.xml", "sst", table.visit); err != nil {
			return err
		}
		w.strings = table.values
	}
	return nil
}

func attr(e xml.StartElement, name string) string {
	for _, a := range e.Attr {
		if a.Name.Local == name {
			return a.Value
		}
	}
	return ""
}

type visitor func(xml.Token, string) error

func (w *workbook) walk(ctx context.Context, name, root string, visit visitor) error {
	f := w.files[name]
	if f == nil {
		return ErrFormat
	}
	delete(w.files, name)
	r, err := f.Open()
	if err != nil {
		return ErrFormat
	}
	defer func() { _ = r.Close() }()
	part := &partReader{ctx: ctx, r: io.LimitReader(r, int64(f.UncompressedSize64)+1), xml: root != ""}
	if root == "" {
		_, err = io.Copy(io.Discard, part)
	} else {
		err = parseXML(xml.NewDecoder(part), root, visit)
	}
	switch {
	case ctx.Err() != nil:
		return ctx.Err()
	case errors.Is(err, ErrLimit), errors.Is(err, ErrMapping), errors.Is(err, ErrFormat):
		return err
	case err != nil || uint64(part.read) != f.UncompressedSize64:
		return ErrFormat
	}
	return nil
}

type partReader struct {
	ctx        context.Context
	r          io.Reader
	xml        bool
	read, span int
	tag        bool
	quote      byte
}

func (p *partReader) Read(buf []byte) (int, error) {
	if err := p.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := p.r.Read(buf)
	p.read += n
	if p.xml {
		for _, c := range buf[:n] {
			p.span++
			if p.span > maxCellBytes*2 {
				return 0, ErrLimit
			}
			switch {
			case !p.tag && c == '<':
				p.tag = true
				p.span = 1
			case p.quote != 0:
				if c == p.quote {
					p.quote = 0
				}
			case p.tag && (c == '"' || c == '\''):
				p.quote = c
			case p.tag && c == '>':
				p.tag = false
				p.span = 0
			}
		}
	}
	return n, err
}

func parseXML(dec *xml.Decoder, root string, visit visitor) error {
	stack := make([]string, 0, 12)
	found := false
	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) && found && len(stack) == 0 {
			return nil
		}
		if err != nil {
			return err
		}
		if _, ok := tok.(xml.EndElement); ok {
			stack = stack[:len(stack)-1]
		}
		parent := ""
		if len(stack) > 0 {
			parent = stack[len(stack)-1]
		}
		switch e := tok.(type) {
		case xml.Directive:
			return ErrFormat
		case xml.CharData:
			if !found {
				e = bytes.TrimPrefix(e, []byte("\xef\xbb\xbf"))
			}
			if parent == "" && len(bytes.TrimSpace(e)) != 0 {
				return ErrFormat
			}
		case xml.StartElement:
			if len(stack) >= 40 || len(e.Attr) > 128 {
				return ErrLimit
			}
			if parent == "v" || parent == "t" {
				return ErrFormat
			}
			if len(e.Attr) > 1 {
				seen := make(map[xml.Name]bool, len(e.Attr))
				for _, a := range e.Attr {
					if seen[a.Name] {
						return ErrFormat
					}
					seen[a.Name] = true
				}
			}
			if parent == "" {
				if found || e.Name.Local != root {
					return ErrFormat
				}
				found = true
			}
			switch e.Name.Local {
			case "f", "formula":
				return invalid("FORMULA_NOT_ALLOWED", 0, 0)
			case "externalReference":
				return ErrFormat
			case "Relationship":
				target := attr(e, "Target")
				if strings.EqualFold(attr(e, "TargetMode"), "External") || strings.ContainsAny(target, ":\\%") ||
					strings.HasPrefix(target, "//") || !fs.ValidPath(strings.TrimPrefix(target, "/")) {
					return ErrFormat
				}
			}
			stack = append(stack, e.Name.Local)
		}
		if visit != nil {
			if err := visit(tok, parent); err != nil {
				return err
			}
		}
	}
}
