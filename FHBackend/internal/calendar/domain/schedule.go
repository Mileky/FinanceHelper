package domain

import (
	"errors"
	"math"
	"regexp"
	"time"

	"FinanceHelperBackend/internal/platform/validation"
)

const (
	Day   = "DAY"
	Week  = "WEEK"
	Month = "MONTH"
	Year  = "YEAR"
)

var (
	ErrInvalid = errors.New("invalid calendar schedule, date or time zone")
	zoneName   = regexp.MustCompile(`^(UTC|[A-Z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)+)$`)
)

type Schedule struct {
	Frequency string `json:"frequency"`
	Interval  int    `json:"interval"`
	StartDate string `json:"start_date"`
	EndDate   string `json:"end_date,omitempty"`
}

func LocalDate(at time.Time, zone string) (string, error) {
	if at.IsZero() || len(zone) > 128 || !zoneName.MatchString(zone) {
		return "", ErrInvalid
	}
	loc, err := time.LoadLocation(zone)
	if err != nil {
		return "", ErrInvalid
	}
	local := at.In(loc)
	if local.Year() < 1 || local.Year() > 9999 || (local.Year() == 1 && local.YearDay() == 1) {
		return "", ErrInvalid
	}
	return local.Format(time.DateOnly), nil
}

func parse(raw string) (time.Time, error) {
	date, err := time.Parse(time.DateOnly, raw)
	if err != nil || date.Year() < 1 || date.IsZero() {
		return time.Time{}, ErrInvalid
	}
	return date, nil
}

func (s Schedule) bounds() (time.Time, time.Time, error) {
	switch s.Frequency {
	case Day, Week, Month, Year:
	default:
		return time.Time{}, time.Time{}, validation.Field(ErrInvalid, "frequency", validation.Invalid)
	}
	if s.Interval < 1 || s.Interval > math.MaxInt32 {
		return time.Time{}, time.Time{}, validation.Field(ErrInvalid, "interval", validation.OutOfRange)
	}
	start, err := parse(s.StartDate)
	if err != nil {
		return time.Time{}, time.Time{}, validation.Field(err, "start_date", validation.InvalidDate)
	}
	if s.EndDate == "" {
		return start, time.Time{}, nil
	}
	end, err := parse(s.EndDate)
	if err != nil {
		return time.Time{}, time.Time{}, validation.Field(err, "end_date", validation.InvalidDate)
	}
	if end.Before(start) {
		return time.Time{}, time.Time{}, validation.Field(ErrInvalid, "end_date", validation.Mismatch)
	}
	return start, end, nil
}

func (s Schedule) Validate() error {
	_, _, err := s.bounds()
	return err
}

func (s Schedule) Dates(from, to string) ([]string, error) {
	return s.dates(from, to, false)
}

func (s Schedule) Next(from string) (string, bool) {
	dates, err := s.dates(from, "9999-12-31", true)
	if err != nil || len(dates) == 0 {
		return "", false
	}
	return dates[0], true
}

func (s Schedule) dates(from, to string, firstOnly bool) ([]string, error) {
	start, end, err := s.bounds()
	if err != nil {
		return nil, err
	}
	lo, err := parse(from)
	if err != nil {
		return nil, err
	}
	hi, err := parse(to)
	if err != nil || hi.Before(lo) {
		return nil, ErrInvalid
	}
	if lo.Before(start) {
		lo = start
	}
	if !end.IsZero() && end.Before(hi) {
		hi = end
	}
	dates := []string{}
	if hi.Before(lo) {
		return dates, nil
	}

	first, last := s.distance(start, lo), s.distance(start, hi)
	first -= first % s.Interval
	for i := first; i <= last; i += s.Interval {
		d := s.occurrence(start, i)
		if d.After(hi) {
			break
		}
		if !d.Before(lo) {
			dates = append(dates, d.Format(time.DateOnly))
			if firstOnly {
				break
			}
		}
		if s.Interval > last-i {
			break
		}
	}
	return dates, nil
}

func (s Schedule) distance(start, target time.Time) int {
	switch s.Frequency {
	case Day:
		return int((target.Unix() - start.Unix()) / 86400)
	case Week:
		return int((target.Unix() - start.Unix()) / (7 * 86400))
	case Month:
		return (target.Year()-start.Year())*12 + int(target.Month()-start.Month())
	default:
		return target.Year() - start.Year()
	}
}

func (s Schedule) occurrence(start time.Time, offset int) time.Time {
	switch s.Frequency {
	case Day:
		return start.AddDate(0, 0, offset)
	case Week:
		return start.AddDate(0, 0, 7*offset)
	case Year:
		offset *= 12
	}
	last := time.Date(start.Year(), start.Month()+time.Month(offset)+1, 0, 0, 0, 0, 0, time.UTC)
	return time.Date(last.Year(), last.Month(), min(start.Day(), last.Day()), 0, 0, 0, 0, time.UTC)
}
