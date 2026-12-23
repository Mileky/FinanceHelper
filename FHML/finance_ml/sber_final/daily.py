import gzip
from pathlib import Path

import numpy as np
import polars as pl

from ..files import RAW, SBER, digest, output_file, write_json
from ..prepare import batches
from ..sber import MATRIX
from .protocol import ALIGNED, END, FINAL, FIRST, PLAN, read, verify_and_freeze

FULL = FINAL / "daily.npy"
MANIFEST = FINAL / "manifest.json"


def build(records):
    control = records["sber"]
    matrix = np.zeros((control["owners"], END), dtype=np.int64)
    row_map, development_order = {}, {}
    rows = prefix = tail = 0
    with gzip.open(RAW / SBER, "rb") as stream:
        if stream.readline().decode().strip() != "client_id,trans_date,small_group,amount_rur":
            raise ValueError("Unexpected Sberbank schema")
        for chunk in batches(stream):
            frame = pl.read_csv(
                chunk,
                has_header=False,
                columns=[0, 1, 3],
                infer_schema=False,
                new_columns=["client", "day", "value"],
            )
            if (
                frame.null_count().sum_horizontal().item()
                or not frame["value"].str.contains(r"^\d+(\.\d{1,3})?$").all()
            ):
                raise ValueError("Missing or imprecise Sberbank amount")
            day = frame["day"].cast(pl.Int32).to_numpy()
            owners = frame["client"].cast(pl.Int64).to_numpy()
            values = (
                frame.select((pl.col("value").cast(pl.Decimal(20, 3)) * 1000).cast(pl.Int64))
                .to_series()
                .to_numpy()
            )
            if np.any((day < 0) | (day >= END)) or np.any(values <= 0):
                raise ValueError("Unknown observation range or transaction sign")
            seen = day < FIRST
            for key in np.unique(owners[seen]):
                development_order.setdefault(int(key), len(development_order))
            ids, index = np.unique(owners, return_inverse=True)
            indices = np.array([row_map.setdefault(int(k), len(row_map)) for k in ids])
            np.add.at(matrix, (indices[index], day), values)
            rows += len(day)
            prefix += int(seen.sum())
            tail += int((day >= ALIGNED).sum())
    if (
        rows != control["rows"]
        or prefix != control["rows_in_development"]
        or len(row_map) != len(matrix)
        or row_map.keys() != development_order.keys()
    ):
        raise ValueError("Transaction counts or user population changed")
    matrix = matrix[[row_map[key] for key in development_order]]
    if not np.array_equal(matrix[:, :FIRST], np.load(MATRIX, mmap_mode="r", allow_pickle=False)):
        raise ValueError("Development prefix or user order changed")
    with output_file(FULL) as tmp, tmp.open("wb") as stream:
        np.save(stream, matrix, allow_pickle=False)
    write_json(
        MANIFEST,
        {
            "protocol_sha256": digest(PLAN),
            "daily_sha256": digest(FULL),
            "loader_sha256": digest(Path(__file__)),
            "owners": len(matrix),
            "rows": rows,
            "prefix": prefix,
            "holdout": rows - prefix,
            "tail": tail,
            "unit_scale": 1000,
            "days": [0, END - 1],
        },
    )
    print("Verified original prefix and built held-out days", rows - prefix, flush=True)


def get_daily(records):
    if not FULL.exists() or not MANIFEST.exists():
        build(records)
    meta = read(MANIFEST)
    if (
        meta["protocol_sha256"] != digest(PLAN)
        or meta["daily_sha256"] != digest(FULL)
        or meta["loader_sha256"] != digest(Path(__file__))
    ):
        raise ValueError("Stale final data")
    return np.load(FULL, mmap_mode="r", allow_pickle=False), meta


if __name__ == "__main__":
    get_daily(verify_and_freeze())
