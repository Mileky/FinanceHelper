import csv
import hashlib
import json
import os
import platform
import tempfile
from contextlib import contextmanager
from pathlib import Path

import numpy as np
import polars as pl

PACKAGE = Path(__file__).parent
CONTRACTS = PACKAGE / "contracts"
RAW = Path("data/raw")
DAILY = Path("data/daily")
EXAMPLES = Path("data/examples")
REPORTS = Path("reports")
IBM = "tabformer-transactions.tgz"
SBER = "sber-age-train.csv.gz"
SBER_HASH = "8ba418ec153ea258d542e40e9e62edbee45602e2bcb841760a218814edb6b5c1"

with (CONTRACTS / "features.csv").open(encoding="utf-8") as f:
    SPEC = list(csv.DictReader(f))
FEATURES = tuple(row["name"] for row in SPEC if row["group"] != "categories")
EXTRA = tuple(row["name"] for row in SPEC if row["group"] == "categories")


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify(root=RAW, *, sber=False):
    expected = {}
    if sber:
        expected[SBER] = SBER_HASH
    else:
        for line in (CONTRACTS / "SHA256SUMS").read_text().splitlines():
            sha, name = line.split()
            expected[name] = sha
    for name, sha in expected.items():
        if digest(root / name) != sha:
            raise ValueError(f"SHA256 mismatch: {name}")
    return expected


def metadata():
    hashes = {
        str(f.relative_to(PACKAGE)): digest(f)
        for f in sorted([*PACKAGE.glob("*.py"), *(CONTRACTS.glob("*"))])
        if f.is_file()
    }
    return {
        "schema": "expense-total-v1",
        "seed": 42,
        "python": platform.python_version(),
        "platform": platform.platform(),
        "cpu_count": os.cpu_count(),
        "machine": platform.machine(),
        "numpy": np.__version__,
        "polars": pl.__version__,
        "source_sha256": hashes,
    }


@contextmanager
def output_file(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temp = Path(f.name)
    try:
        yield temp
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)


def write_json(path, obj):
    with output_file(path) as tmp:
        tmp.write_text(
            json.dumps(obj, ensure_ascii=False, indent=2, allow_nan=False) + "\n", encoding="utf-8"
        )


def write_frame(path, frame):
    with output_file(path) as tmp:
        frame.write_parquet(tmp, compression="zstd", compression_level=3, statistics=True)
    return {"file": path.name, "rows": frame.height, "sha256": digest(path)}


def load_manifest(folder):
    m = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
    for item in m["files"]:
        if digest(folder / item["file"]) != item["sha256"]:
            raise ValueError(f"Stale file {item['file']}. Rebuild {folder}")
    return m


def reserved(owner):
    return int(hashlib.sha256(f"fh-v1|{int(owner)}".encode()).hexdigest(), 16) % 10 == 0
