import json
from collections import defaultdict
from datetime import date

from ..files import REPORTS, digest, write_json
from ..selection.evaluate import DATA as SELECT
from ..serving.forecast import DAY
from ..transfer.replay import DATA as TRANSFER

BANDS = ["early", "middle", "late", "next"]


def prior_months(as_of):
    d = date.fromisoformat(as_of).replace(day=1)
    for _ in range(3):
        d = (d - DAY).replace(day=1)
        yield str(d)[:7]


def group(as_of, horizon, history):
    avg = (sum(history) + 1) // 3
    if avg <= 0:
        return None
    stage = 3 if horizon == "next" else min(2, (int(as_of[-2:]) - 1) // 10)
    return 4 * int(2 * (max(history) - min(history)) > avg) + stage, avg


def quantile(scores):
    ordered = sorted(scores)
    rank = (9 * (len(ordered) + 1) + 9) // 10
    if len(ordered) < 40:
        raise ValueError("Insufficient calibration data")
    return ordered[rank - 1]


def fit(rows, selected):
    actuals = {(r["owner"], r["month"]): r["actual"] for r in rows if r["horizon"] == "current"}
    values = defaultdict(list)
    for row in rows:
        day = row["as_of"]
        point = row["selected_amount"] if selected else row["go"]
        if point is None or (selected and not row["switched"]):
            continue
        hist = [actuals.get((row["owner"], m)) for m in prior_months(day)]
        if None in hist or sum(n > 0 for n in hist) < 2:
            continue
        k, scale = group(day, row["horizon"], hist)
        error = abs(row["actual"] - point)
        values[k].append((error * 10000 + scale - 1) // scale)
    return dict(
        n=[len(values[i]) for i in range(8)],
        bp=[
            quantile(values[i] if len(values[i]) >= 40 else values[i % 4] + values[4 + i % 4])
            for i in range(8)
        ],
    )


def calibrate():
    result = {}
    for name, folder in (("fallback", TRANSFER), ("go", SELECT)):
        source = folder / "scores.jsonl"
        sha = digest(source)
        if sha != json.loads((folder / "manifest.json").read_text())["scores"]:
            raise ValueError("Stale calibration rows")
        with source.open() as f:
            rows = (
                [
                    r
                    for line in f
                    if (r := json.loads(line))["source"] == "RUB" and r["history"] == 365
                ]
                if name == "fallback"
                else [r for line in f if (r := json.loads(line))["source"] == "RUB"]
            )
        result[name] = dict(scores=sha, **fit(rows, name == "go"))
    write_json(REPORTS / "go-calibration.json", result)
    print(result)


if __name__ == "__main__":
    calibrate()
