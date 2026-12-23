import gzip
from pathlib import Path

import numpy as np
import polars as pl

from .features import baselines
from .files import RAW, REPORTS, SBER, digest, metadata, output_file, verify, write_json
from .metrics import compare, summary
from .prepare import batches
from .report import render

START, STOP = 360, 540
FOLDER = Path("data/sber")
MATRIX = FOLDER / "daily.npy"


def prepare_sber():
    hashes = verify(sber=True)
    lookup = {}
    money = np.zeros((30000, STOP), dtype=np.int64)
    count = used = 0
    with gzip.open(RAW / SBER, "rb") as f:
        if f.readline().decode().strip() != "client_id,trans_date,small_group,amount_rur":
            raise ValueError("Unexpected Sberbank schema")
        for chunk in batches(f):
            frame = pl.read_csv(
                chunk,
                has_header=False,
                columns=[0, 1, 3],
                infer_schema=False,
                new_columns=["client", "day", "value"],
            )
            count += len(frame)
            frame = frame.with_columns(pl.col("day").cast(pl.Int32))
            if not frame["day"].is_between(0, 729).all():
                raise ValueError("Unexpected day range")
            frame = frame.filter(pl.col("day") < STOP)
            used += len(frame)
            if (
                frame["value"].null_count()
                or not frame["value"].str.contains(r"^\d+(\.\d{1,3})?$").all()
            ):
                raise ValueError("Unexpected precision")
            amount = (
                frame.select((pl.col("value").cast(pl.Decimal(20, 3)) * 1000).cast(pl.Int64))
                .to_series()
                .to_numpy()
            )
            if np.any(amount <= 0):
                raise ValueError("Expected positive amounts")
            ids, index = np.unique(frame["client"].cast(pl.Int64).to_numpy(), return_inverse=True)
            rows = np.array([lookup.setdefault(int(key), len(lookup)) for key in ids])
            np.add.at(money, (rows[index], frame["day"].to_numpy()), amount)
    if count != 26450577 or len(lookup) > 30000:
        raise ValueError("Unexpected Sberbank row or client count")
    money = money[: len(lookup)]
    with output_file(MATRIX) as tmp, tmp.open("wb") as stream:
        np.save(stream, money, allow_pickle=False)
    info = {
        **metadata(),
        "input": hashes,
        "rows": count,
        "rows_in_development": used,
        "owners": len(lookup),
        "days": [0, STOP - 1],
        "unit_scale": 1000,
        "daily_sha256": digest(MATRIX),
    }
    write_json(FOLDER / "manifest.json", info)
    print("Sberbank:", count, used, len(lookup), flush=True)
    return info


def relative_rows(daily, remaining):
    if daily.shape[1] != STOP:
        raise ValueError("Unexpected Sberbank development range")
    t = np.arange(START, STOP if remaining else STOP - 30)
    if remaining:
        t = t[t % 30 != 29]
    curr = t - t % 30
    left = t + 1 if remaining else curr + 30
    right = curr + (30 if remaining else 60)
    first = (np.argmax(daily > 0, axis=1) // 30 + 1) * 30
    first[~np.any(daily > 0, axis=1)] = STOP
    age = np.minimum(365, t - first[:, None])
    c = np.empty((len(daily), STOP + 1), np.int64)
    c[:, 0] = 0
    np.cumsum(daily, axis=1, out=c[:, 1:])
    u, j = np.nonzero(age >= 30)
    i = t[j]
    n = age[u, j]
    eligible = (c[u, i] - c[u, i - np.minimum(n, 90)]) > 0
    a = curr[j]
    amounts = np.stack([c[u, a - 30 * k] - c[u, a - 30 * (k + 1)] for k in range(3)])
    eligible |= (i - a + 90 <= n) & ((amounts > 0).sum(axis=0) >= 2)
    why = {
        "empty": len(daily) * ((STOP - START) // 30) if remaining else 0,
        "short": age.size - len(u),
        "no_scale": int((~eligible).sum()),
        "accepted": int(eligible.sum()),
    }
    u, j = u[eligible], j[eligible]
    a, i, n, amounts = a[eligible], i[eligible], n[eligible], amounts[:, eligible]
    start, stop = left[j], right[j]
    last = np.where(i - a + 30 <= n, amounts[0], np.nan)
    mean = np.where(i - a + 90 <= n, amounts.mean(axis=0), np.nan)
    lag = stop - 30 - 360
    prior = np.where(i - lag <= n, c[u, lag + 30] - c[u, lag], np.nan)
    raw = baselines(
        last, mean, prior, c[u, i] - c[u, i - 30], c[u, i] - c[u, a], stop - start, remaining
    )
    raw["lag_12"] = raw.pop("seasonal")
    return u, stop, c[u, stop] - c[u, start], raw, why


def run_sber():
    info = prepare_sber()
    daily = np.load(MATRIX, allow_pickle=False, mmap_mode="r")
    result = {
        **info,
        "dataset": "Sberbank Age Group Prediction (train)",
        "unit": "transformed",
        "config": {
            "block_days": 30,
            "validation": [START, STOP - 1],
            "history": [30, 365],
            "fallback": "pace_30d",
            "as_of_in_history": False,
        },
        "net": {},
        "counters": {},
    }
    for remaining, kind in [(True, "remaining"), (False, "next")]:
        owner, month, y, raw, counts = relative_rows(daily, remaining)
        result["counters"][kind] = counts
        result["net"][kind] = compare(owner, month, y, raw, 1000)
        del owner, month, y, raw
    result["net_summary"] = summary(list(result["net"].values()))
    write_json(REPORTS / "sber.json", result)
    render(result, sber=True)
    print(result["net_summary"])
    return result
