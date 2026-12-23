import json
import subprocess
from collections import Counter
from pathlib import Path

from ..files import DAILY, digest, load_manifest, output_file, verify, write_json
from ..serving.forecast import (
    BUNDLE,
    DAY,
    SCHEMA,
    VERSION,
    Forecaster,
    Request,
    month_after,
    periods,
)
from .sources import REQUIRED, SEED, amount, external, ibm, synthetic

WINDOWS = (29, 30, 45, 60, 90, 180, 365)
DAYS = (1, 15, 25)
BACKEND = Path("../FHBackend")
EXE = BACKEND / "bin/forecast-replay"
DATA = Path("data/transfer")
ROWS = DATA / "scores.jsonl"


def snapshot(s, d, window, history):
    start = d - DAY * window
    offset = (d - s.start).days
    days = history[offset - window : offset]
    if len(days) != window:
        raise ValueError("Incomplete history")
    first = next(
        (i for i, v in enumerate(days) if v.purchase_count or v.refunds != "0.00"), len(days)
    )
    request = Request(
        schema_version=SCHEMA,
        requested_model_version=VERSION,
        request_id="00000000-0000-4000-8000-000000000001",
        as_of=str(d),
        currency="RUB",
        periods=periods(d),
        history=days[first:] or [days[-1].model_copy(update={"observed": False})],
    )
    current = d.replace(day=1)
    left = current
    for _ in range(3):
        left = (left - DAY).replace(day=1)
    flows = Counter()
    for i in range((d - max(start, left)).days + 1):
        day = d - DAY * i
        for code, n, charge in s.entries.get(day, ()):
            kind = "CHARGES" if charge else "EXPENSE" if n > 0 else "REFUND"
            flows[str(day)[:7], kind, code] += n + charge
    months = []
    for month in (current, month_after(current)):
        events = []
        for day, (code, n, charge) in s.scheduled.items():
            if day > d and month <= day < month_after(month):
                kind = "DEBT" if charge else "ESSENTIAL" if code in REQUIRED else "DISCRETIONARY"
                events.append(
                    dict(
                        date=str(day),
                        kind=kind,
                        system_code=code,
                        amount=amount(n),
                        charges=amount(charge),
                    )
                )
        months.append(
            dict(
                month=str(month)[:7],
                actual_expenses=amount(s.total(month, d + DAY) if month == current else 0),
                events=events,
            )
        )
    rows = [
        dict(Month=month, Kind=kind, SystemCode=code, Necessity=code in REQUIRED, Amount=amount(n))
        for (month, kind, code), n in sorted(flows.items())
    ]
    return request, dict(as_of=str(d), months=months, flows=rows)


def cases(s):
    history = s.history()
    for i in range((s.end - s.first_query).days + 1):
        d = s.first_query + i * DAY
        if d.day not in DAYS or month_after(month_after(d)) - DAY > s.end:
            continue
        windows = WINDOWS if s.source in ("IBM", "RUB") else (min(365, (d - s.start).days),)
        for window in windows:
            yield d, window, *snapshot(s, d, window, history)


def replay(s, model, process):
    for d, window, req, body in cases(s):
        response = model(req)
        body["forecasts"] = [v.model_dump(by_alias=True) for v in response.forecasts]
        process.stdin.write(json.dumps(body, separators=(",", ":")) + "\n")
        process.stdin.flush()
        result = json.loads(process.stdout.readline())
        for i, row in enumerate(result):
            month = d.replace(day=1) if i == 0 else month_after(d)
            yield dict(
                source=s.source,
                scenario=s.scenario,
                owner=s.owner,
                as_of=str(d),
                history=window if s.source in ("IBM", "RUB") else 0,
                horizon="current" if i == 0 else "next",
                month=str(month)[:7],
                actual=s.total(month, month_after(month)),
                status=response.status,
                **row,
            )


def run():
    manifest = load_manifest(DAILY)
    if verify() != manifest["input"]:
        raise ValueError("Unverified input file")
    model = Forecaster()

    def streams():
        yield from ibm()
        for source in ("personal-budget-v4", "expenses-byn-v4"):
            yield external(source, manifest["sources"][source])
        yield from synthetic()

    count = 0
    with (
        output_file(ROWS) as tmp,
        tmp.open("w") as out,
        subprocess.Popen(
            [EXE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
        ) as process,
    ):
        try:
            for i, s in enumerate(streams()):
                for row in replay(s, model, process):
                    out.write(json.dumps(row, separators=(",", ":")) + "\n")
                    count += 1
                if i % 25 == 0:
                    print(s.source, i, count, flush=True)
        finally:
            process.stdin.close()
        if process.wait():
            raise RuntimeError("Go replay failed")
    code = [
        *Path("finance_ml/transfer").glob("*.py"),
        Path("finance_ml/serving/forecast.py"),
        BACKEND / "tools/forecast-replay/main.go",
        BACKEND / "tools/internal/forecastcli/stream.go",
        *(
            BACKEND / "internal/planning/application/plans" / f
            for f in ("outlook.go", "replay.go", "expense_distribution.go", "snapshot.go")
        ),
    ]
    write_json(
        DATA / "manifest.json",
        dict(
            version=VERSION,
            bundle=BUNDLE,
            seed=SEED,
            inputs=manifest["input"],
            sources={str(p): digest(p) for p in sorted(code)},
            days=DAYS,
            windows=WINDOWS,
            scores=digest(ROWS),
            count=count,
        ),
    )
    print("Scored", count, flush=True)


if __name__ == "__main__":
    run()
