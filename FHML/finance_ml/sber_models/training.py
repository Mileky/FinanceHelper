import json
from pathlib import Path

import numpy as np

from ..files import PACKAGE, REPORTS, digest, metadata, verify, write_json
from ..sber import FOLDER, MATRIX, START, STOP, run_sber
from .fit import CONFIG, OUT, choose_steps, refit

TRAIN_LOG = OUT / "training.json"


def provenance():
    from importlib.metadata import version

    base = metadata()
    for name in ("__init__", "panel", "fit", "training"):
        path = Path(__file__).with_name(name + ".py")
        base["source_sha256"][str(path.relative_to(PACKAGE))] = digest(path)
    base.update(
        schema=CONFIG["schema"],
        catboost=version("catboost"),
        input=verify(sber=True),
        daily_sha256=digest(MATRIX),
        config=CONFIG,
        train=[0, START - 1],
        validation=[START, STOP - 1],
    )
    return base


def data():
    manifest = FOLDER / "manifest.json"
    baseline = REPORTS / "sber.json"
    if not (MATRIX.exists() and manifest.exists() and baseline.exists()):
        run_sber()
    plan = provenance()
    for record in (manifest, baseline):
        info = json.loads(record.read_text())
        if (
            info["daily_sha256"] != plan["daily_sha256"]
            or info["input"] != plan["input"]
            or info["days"] != [0, STOP - 1]
            or info["unit_scale"] != 1000
        ):
            raise ValueError("Sberbank source mismatch. Rebuild with python -m finance_ml sber")
    matrix = np.load(MATRIX, mmap_mode="r", allow_pickle=False)
    if matrix.shape != (30000, STOP):
        raise ValueError("Unexpected Sberbank sample")
    return matrix, plan


def train():
    daily, plan = data()
    write_json(OUT / "plan.json", plan)
    train_days = daily[:, :START]
    steps = choose_steps(train_days)
    write_json(OUT / "selection.json", steps)
    trained = refit(train_days, steps)
    write_json(TRAIN_LOG, {**plan, "selection": steps, "refit": trained})
    print("Sberbank weights saved", flush=True)


if __name__ == "__main__":
    train()
