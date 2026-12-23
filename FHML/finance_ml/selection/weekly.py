import json
import subprocess
from pathlib import Path

import polars as pl

from ..files import DAILY, REPORTS, digest, load_manifest, output_file, verify, write_json
from ..serving.forecast import BUNDLE, DAY, Forecaster, month_after
from ..transfer.sources import Series
from .evaluate import DATA, EXE, ROWS, code_hashes, score
from .report import KEY, summarize
from .sources import independent_ibm

WEEKLY = DATA / "weekly.jsonl"


def deferred(series):
    if series.source != "IBM" or series.scheduled:
        raise ValueError("This scenario only supports IBM without a future calendar")
    shifted = Series("IBM", series.owner, series.start, series.end, series.first_query, "weekly")
    for day, entries in series.entries.items():
        close = min(day + (-day.day % 7) * DAY, month_after(day) - DAY)
        shifted.entries[close].extend(entries)
    return shifted


def verify_primary():
    manifest = json.loads((DATA / "manifest.json").read_text())
    if (
        manifest["sources"] != code_hashes()
        or manifest["bundle"] != BUNDLE
        or digest(ROWS) != manifest["scores"]
    ):
        raise ValueError("Rebuild the primary comparison first")
    return manifest


def summarize_weekly(primary, weekly):
    keys = [*KEY, "horizon", "month", "actual"]
    keys_only = primary.filter(pl.col("source") == "IBM").select(keys).sort(keys)
    if not keys_only.equals(weekly.select(keys).sort(keys)):
        raise ValueError("Different IBM observations or monthly totals")
    return {
        h: summarize(group, True)
        for (h,), group in sorted(weekly.partition_by("horizon", as_dict=True).items())
    }


def run():
    base = verify_primary()
    if verify() != load_manifest(DAILY)["input"]:
        raise ValueError("Unverified sources")
    model = Forecaster()
    with (
        output_file(WEEKLY) as tmp,
        tmp.open("w") as out,
        subprocess.Popen([EXE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc,
    ):
        try:
            for i, s in enumerate(independent_ibm()):
                for row in score(deferred(s), model, proc):
                    out.write(json.dumps(row, separators=(",", ":")) + "\n")
                if i % 100 == 0:
                    print("IBM weekly", i, flush=True)
        finally:
            proc.stdin.close()
        if proc.wait() or base != verify_primary():
            raise ValueError("Replay error or primary comparison changed")
    result = summarize_weekly(
        pl.read_ndjson(ROWS, infer_schema_length=2000),
        pl.read_ndjson(WEEKLY, infer_schema_length=2000),
    )
    write_json(
        REPORTS / "selection-weekly.json",
        dict(
            primary_scores=base["scores"],
            scores=digest(WEEKLY),
            source=digest(Path(__file__)),
            bundle=BUNDLE,
            rows=result,
        ),
    )
    for h, row in result.items():
        print(h, row["paired"], row["switched"], row["relative"])


if __name__ == "__main__":
    run()
