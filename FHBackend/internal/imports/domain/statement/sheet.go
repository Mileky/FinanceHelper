package statement

import (
	"encoding/xml"
	"strconv"
	"strings"
)

type sharedTable struct {
	values []string
	text   strings.Builder
	inItem bool
}

func (s *sharedTable) visit(tok xml.Token, parent string) error {
	switch e := tok.(type) {
	case xml.StartElement:
		if e.Name.Local == "si" {
			if parent != "sst" || s.inItem {
				return ErrFormat
			}
			s.inItem = true
		}
	case xml.CharData:
		if parent == "t" && s.inItem {
			if s.text.Len()+len(e) > maxCellBytes {
				return ErrLimit
			}
			s.text.Write(e)
		}
	case xml.EndElement:
		if e.Name.Local == "si" {
			if len(s.values) >= maxStrings {
				return ErrLimit
			}
			s.values = append(s.values, s.text.String())
			s.text.Reset()
			s.inItem = false
		}
	}
	return nil
}

type sheetReader struct {
	book                                *workbook
	doc                                 *document
	selected, hasData, inCell, hasValue bool
	row, col                            int
	typ                                 string
	rowData                             []string
	text                                strings.Builder
}

func (s *sheetReader) visit(tok xml.Token, parent string) error {
	switch e := tok.(type) {
	case xml.StartElement:
		switch e.Name.Local {
		case "sheetData":
			if parent != "worksheet" || s.hasData {
				return ErrFormat
			}
			s.hasData = true
		case "row":
			if parent != "sheetData" {
				return ErrFormat
			}
			n := s.row + 1
			if raw := attr(e, "r"); raw != "" {
				v, err := strconv.Atoi(raw)
				if err != nil || v <= s.row || v > 1_048_576 {
					return ErrFormat
				}
				n = v
			}
			s.row, s.col = n, 0
			s.rowData = s.rowData[:0]
		case "c":
			if parent != "row" {
				return ErrFormat
			}
			return s.openCell(e)
		case "v", "is":
			if parent != "c" || s.hasValue || (s.typ == "inlineStr") != (e.Name.Local == "is") {
				return ErrFormat
			}
			s.hasValue = true
		}
	case xml.CharData:
		if s.inCell && (parent == "v" || parent == "t" && s.typ == "inlineStr") {
			if s.text.Len()+len(e) > maxCellBytes {
				return ErrLimit
			}
			s.text.Write(e)
		}
	case xml.EndElement:
		switch e.Name.Local {
		case "c":
			v := s.text.String()
			s.text.Reset()
			if s.typ == "s" {
				i, err := strconv.Atoi(v)
				if err != nil || i < 0 || i >= len(s.book.strings) {
					return ErrFormat
				}
				v = s.book.strings[i]
			}
			if s.typ == "b" && v != "" {
				switch v {
				case "1":
					v = "TRUE"
				case "0":
					v = "FALSE"
				default:
					return ErrFormat
				}
			}
			if s.selected {
				for len(s.rowData) < s.col-1 {
					s.rowData = append(s.rowData, "")
				}
				s.rowData = append(s.rowData, v)
			}
			s.inCell = false
		case "row":
			if s.selected {
				return s.doc.record(s.row, s.rowData)
			}
		}
	}
	return nil
}

func (s *sheetReader) openCell(e xml.StartElement) error {
	s.book.cells++
	if s.book.cells > maxCells {
		return ErrLimit
	}
	col := s.col + 1
	if ref := attr(e, "r"); ref != "" {
		col = 0
		for len(ref) > 0 && ref[0] >= 'A' && ref[0] <= 'Z' {
			col = col*26 + int(ref[0]-'A') + 1
			if col > MaxColumns {
				return ErrLimit
			}
			ref = ref[1:]
		}
		if col <= s.col || ref != strconv.Itoa(s.row) {
			return ErrFormat
		}
	}
	if col > MaxColumns {
		return ErrLimit
	}
	s.col = col
	s.inCell, s.hasValue = true, false
	s.typ = attr(e, "t")
	switch s.typ {
	case "", "n", "s", "str", "d", "inlineStr", "b":
		return nil
	default:
		return ErrFormat
	}
}
