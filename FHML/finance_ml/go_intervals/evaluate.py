import json
import subprocess
from pathlib import Path

import polars as pl

from ..files import REPORTS, digest, output_file, write_json
from ..selection.evaluate import BACKEND, snapshots
from ..selection.sources import PROFILES, SCENARIOS, SEED, rub_profile
from ..serving.forecast import BUNDLE, Forecaster, month_after

OWNERS = range(1000, 1024)
EXE = BACKEND / "bin/forecast-intervals"
ROWS = Path("data/go_intervals/scores.jsonl")
PLANS = BACKEND / "internal/planning/application/plans"


def score(profile, model, process):
    for day, request, body in snapshots(profile):
        response = model(request)
        body["forecasts"] = [v.model_dump(by_alias=True) for v in response.forecasts]
        process.stdin.write(json.dumps(body, separators=(",", ":")) + "\n")
        process.stdin.flush()
        modes = json.loads(process.stdout.readline())
        if len(modes) != 2 or any(len(m) != 2 for m in modes):
            raise ValueError("Incomplete paired estimates")
        for simulated, estimates in enumerate(modes):
            for i, estimate in enumerate(estimates):
                month = day.replace(day=1) if i == 0 else month_after(day)
                yield dict(
                    owner=profile.owner,
                    scenario=profile.scenario,
                    day=str(day),
                    horizon=("current", "next")[i],
                    outage=bool(simulated),
                    actual=profile.total(month, month_after(month)),
                    **estimate,
                )


def metrics(g, method, horizon):
    def stats(r):
        if not len(r):
            return 0, None, None
        hits = int(((r["lo"] <= r["actual"]) & (r["actual"] <= r["hi"])).sum())
        return hits, 100 * hits / len(r), float((r["hi"] - r["lo"]).mean() / 100)

    valid = g.filter(pl.col("point").is_not_null())
    bounds = valid.filter(pl.col("lo").is_not_null())
    prior = bounds.filter(pl.col("before"))
    hits, coverage, width = stats(bounds)
    previous, before_coverage, before_width = stats(prior)
    return dict(
        method=method,
        horizon=horizon,
        n=len(valid),
        requests=len(g),
        before=len(prior),
        intervals=len(bounds),
        hits=hits,
        coverage=coverage,
        width=width,
        mae=(valid["point"] - valid["actual"]).abs().mean() / 100 if len(valid) else None,
        before_hits=previous,
        before_coverage=before_coverage,
        before_width=before_width,
    )


def aggregate(df):
    keys = ["owner", "day", "horizon", "outage"]
    if df.unique(keys).height != df.height or df.height != len(SCENARIOS) * len(OWNERS) * 36 * 4:
        raise ValueError("Repeated or incomplete paired results")
    if df.filter(
        (pl.col("lo").is_null() != pl.col("hi").is_null())
        | (pl.col("before") & pl.col("lo").is_null())
        | (
            pl.col("lo").is_not_null()
            & (
                pl.col("point").is_null()
                | (pl.col("lo") > pl.col("point"))
                | (pl.col("point") > pl.col("hi"))
                | (pl.col("lo") >= pl.col("hi"))
            )
        )
    ).height:
        raise ValueError("Invalid bounds")
    rows = []
    detail = []
    for h in ("current", "next"):
        horizon = df.filter(pl.col("horizon") == h)
        normal = horizon.filter(~pl.col("outage"))
        for mode, group in [
            ("all", normal),
            ("go", normal.filter(pl.col("method") == "go")),
            ("model", normal.filter(pl.col("method") == "model")),
            ("fallback", horizon.filter(pl.col("outage"))),
        ]:
            row = metrics(group, mode, h)
            rows.append(row)
            for name in SCENARIOS:
                part = group.filter(pl.col("scenario") == name)
                if len(part):
                    detail.append(dict(scenario=name, **metrics(part, mode, h)))
    return rows, detail


def report():
    df = pl.read_ndjson(ROWS, infer_schema_length=2000)
    rows, detail = aggregate(df)
    sources = [
        Path(__file__),
        Path(__file__).with_name("calibrate.py"),
        Path("finance_ml/selection/sources.py"),
        REPORTS / "go-calibration.json",
        PLANS / "local_interval.go",
        PLANS / "selection.go",
        BACKEND / "tools/forecast-intervals/main.go",
        BACKEND / "tools/internal/forecastcli/stream.go",
    ]
    result = dict(
        seed=SEED,
        owners=[OWNERS.start, OWNERS.stop - 1],
        profiles=df["owner"].n_unique(),
        scenarios=SCENARIOS,
        days=[1, 15, 25],
        bundle=BUNDLE,
        scores=digest(ROWS),
        sources={p.name: digest(p) for p in sources},
        rows=rows,
        scenarios_by_method=detail,
    )
    write_json(REPORTS / "go-intervals.json", result)
    for r in rows:
        print(
            r["method"], r["horizon"], r["n"], r["intervals"], r["coverage"], r["width"], flush=True
        )


def run():
    assert min(OWNERS) > PROFILES and len(OWNERS) <= PROFILES
    model = Forecaster()
    with (
        output_file(ROWS) as tmp,
        tmp.open("w") as out,
        subprocess.Popen([EXE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc,
    ):
        try:
            for name in SCENARIOS:
                for i in OWNERS:
                    for row in score(rub_profile(name, i), model, proc):
                        out.write(json.dumps(row, separators=(",", ":")) + "\n")
                print(name, flush=True)
        finally:
            proc.stdin.close()
        if proc.wait():
            raise ValueError("Go calculation failed")
    report()


if __name__ == "__main__":
    run()
