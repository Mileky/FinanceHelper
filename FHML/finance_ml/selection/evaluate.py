import json
import subprocess
from itertools import chain
from pathlib import Path

from ..files import DAILY, digest, load_manifest, output_file, verify, write_json
from ..serving.forecast import BUNDLE, DAY, VERSION, Forecaster, month_after
from ..transfer.replay import BACKEND, DAYS, snapshot
from .sources import PROFILES, SEED, independent_ibm, synthetic

DATA = Path("data/selection")
ROWS = DATA / "scores.jsonl"
EXE = BACKEND / "bin/forecast-compare"


def code_hashes():
    plans = BACKEND / "internal/planning/application/plans"
    paths = [
        Path(__file__).with_name("sources.py"),
        Path(__file__),
        Path("finance_ml/transfer/replay.py"),
        Path("finance_ml/transfer/sources.py"),
        Path("finance_ml/serving/forecast.py"),
        Path("finance_ml/prepare.py"),
        BACKEND / "tools/forecast-compare/main.go",
        BACKEND / "tools/internal/forecastcli/stream.go",
        *(
            plans / name
            for name in (
                "selection.go",
                "outlook_service.go",
                "replay.go",
                "outlook.go",
                "expense_distribution.go",
                "snapshot.go",
            )
        ),
    ]
    return {
        str(p.resolve().relative_to(Path.cwd()) if p.is_absolute() else p): digest(p) for p in paths
    }


def snapshots(s):
    daily = s.history()
    for i in range((s.end - s.first_query).days + 1):
        day = s.first_query + i * DAY
        if day.day not in DAYS or month_after(month_after(day)) - DAY > s.end:
            continue
        if (day - s.start).days < 365:
            raise ValueError("Incomplete history")
        req, body = snapshot(s, day, 365, daily)
        body["history"] = [
            dict(date=d.date, observed=d.observed, purchase_count=d.purchase_count)
            for d in req.history[-123:]
        ]
        yield day, req, body


def score(series, model, proc):
    for day, req, body in snapshots(series):
        response = model(req)
        body["forecasts"] = [v.model_dump(by_alias=True) for v in response.forecasts]
        proc.stdin.write(json.dumps(body, separators=(",", ":")) + "\n")
        proc.stdin.flush()
        result = json.loads(proc.stdout.readline())
        if len(result) != 2:
            raise ValueError("Missing horizon")
        for idx, row in enumerate(result):
            month = day.replace(day=1) if idx == 0 else month_after(day)
            yield dict(
                source=series.source,
                scenario=series.scenario,
                owner=series.owner,
                as_of=str(day),
                horizon=("current", "next")[idx],
                month=str(month)[:7],
                actual=series.total(month, month_after(month)),
                status=response.status,
                switched=row["switched"],
                **{
                    f"{mode}_{key}": v
                    for mode in ("previous", "selected")
                    for key, v in row[mode].items()
                },
            )


def run():
    manifest = load_manifest(DAILY)
    if verify() != manifest["input"]:
        raise ValueError("Unverified sources")
    hashes = code_hashes()
    model = Forecaster()
    count = 0
    with (
        output_file(ROWS) as tmp,
        tmp.open("w") as out,
        subprocess.Popen([EXE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc,
    ):
        try:
            for i, series in enumerate(chain(independent_ibm(), synthetic())):
                for row in score(series, model, proc):
                    out.write(json.dumps(row, separators=(",", ":")) + "\n")
                    count += 1
                if i % 50 == 0:
                    print(series.source, i, count, flush=True)
        finally:
            proc.stdin.close()
        if proc.wait() or hashes != code_hashes():
            raise ValueError("Replay failed or implementation changed")
    write_json(
        DATA / "manifest.json",
        dict(
            version=VERSION,
            bundle=BUNDLE,
            seed=SEED,
            profiles_per_scenario=PROFILES,
            days=DAYS,
            history=365,
            input_ibm=manifest["input"]["tabformer-transactions.tgz"],
            sources=hashes,
            scores=digest(ROWS),
            count=count,
        ),
    )
    print("Paired rows", count, flush=True)


if __name__ == "__main__":
    run()
