package forecastcli

import (
	"encoding/json"
	"fmt"
	"io"
	"os"

	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type Snapshot struct {
	Date      string                `json:"as_of"`
	Months    []plancalc.MonthInput `json:"months"`
	Flows     []plans.Flow          `json:"flows"`
	History   []forecast.Day        `json:"history"`
	Forecasts []forecast.Estimate   `json:"forecasts"`
}

func Run[Input, Output any](r io.Reader, w io.Writer, evaluate func(Input) (Output, error)) error {
	dec := json.NewDecoder(r)
	dec.DisallowUnknownFields()
	enc := json.NewEncoder(w)
	for {
		var in Input
		if err := dec.Decode(&in); err == io.EOF {
			return nil
		} else if err != nil {
			return err
		}
		out, err := evaluate(in)
		if err != nil {
			return err
		}
		if err := enc.Encode(out); err != nil {
			return err
		}
	}
}

func Main[Input, Output any](evaluate func(Input) (Output, error)) {
	if err := Run(os.Stdin, os.Stdout, evaluate); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
