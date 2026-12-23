import json
from pathlib import Path

from ..files import PACKAGE, REPORTS, digest, verify, write_json
from ..sber import FOLDER, MATRIX
from ..sber_gru.training import WEIGHTS
from ..sber_models.training import TRAIN_LOG as POINT_LOG
from ..sber_quantiles.intervals import CALIBRATION
from ..sber_quantiles.training import TRAIN_LOG as QUANTILE_LOG

FINAL = FOLDER / "final"
PLAN = FINAL / "protocol.json"
FIRST = 540
END = 730
ALIGNED = 720
METHODS = (
    "last_month",
    "mean_3m",
    "lag_12",
    "pace_30d",
    "by_horizon",
    "ridge",
    "mlp",
    "catboost",
    "catboost_extended",
    "gru",
    "q50_full",
    "q50_split",
)
VARIANTS = ("full", "split", "calibrated")
RESAMPLES = 1000
SEED = 42


def read(path):
    return json.loads(path.read_text())


def verify_and_freeze():
    sha = verify(sber=True)
    records = {
        k: read(REPORTS / (k + ".json"))
        for k in ("sber", "sber-models", "sber-gru", "sber-quantiles")
    }
    baseline, point, gru, quant = (
        records[k] for k in ("sber", "sber-models", "sber-gru", "sber-quantiles")
    )
    prior = digest(MATRIX)
    sources = {}
    for name, r in records.items():
        if r["daily_sha256"] != prior or r["input"] != sha:
            raise ValueError(f"{name} source mismatch")
        if name != "sber" and (r["train"] != [0, 359] or r["validation"] != [360, FIRST - 1]):
            raise ValueError("Unexpected development split")
        for path, expected in r["source_sha256"].items():
            if digest(PACKAGE / path) != expected:
                raise ValueError(f"Changed development code: {path}")
            sources[path] = expected
    artifacts = {
        str(REPORTS / (name + ".json")): digest(REPORTS / (name + ".json")) for name in records
    }
    expected = {
        **point["refit"]["weights"],
        point["extended"]["file"]: point["extended"]["sha256"],
        str(WEIGHTS): gru["refit"]["sha256"],
        str(CALIBRATION): quant["calibration_sha256"],
        str(POINT_LOG): point["extended"]["protocol"]["training_sha256"],
        str(QUANTILE_LOG): quant["calibration"]["training_sha256"],
        "reports/sber.json": point["baseline_sha256"],
        "reports/sber-models.json": gru["reference_sha256"],
        **{v["file"]: v["sha256"] for v in quant["models"].values()},
    }
    for path, checksum in expected.items():
        if digest(Path(path)) != checksum:
            raise ValueError(f"Artifact drift: {path}")
    if (
        read(CALIBRATION) != quant["calibration"]
        or quant["calibration"]["days"] != [270, 359]
        or quant["config"]["train_end_exclusive"] != {"full": 360, "split": 270}
        or baseline["days"] != [0, 539]
    ):
        raise ValueError("Unexpected calibration or training range")
    plan = {
        "protocol": "sber-final-v1",
        "raw": sha,
        "prefix_sha256": prior,
        "artifacts": {**artifacts, **expected},
        "source_sha256": sources,
        "holdout": [FIRST, END - 1],
        "main": {"as_of_and_target": [FIRST, ALIGNED - 1], "origin": 0},
        "supplement": {
            "origin": 10,
            "last_block": [700, 729],
            "tail_only_cutoff": 719,
            "included_in_main": False,
        },
        "methods": list(METHODS),
        "intervals": list(VARIANTS),
        "levels": [80, 90, 95],
        "calibration": [270, 359],
        "training": "frozen",
        "aggregation": "dates per target block, blocks per owner, owners, equal horizons",
        "primary": "macro MAE after zero floor",
        "point_reference": "catboost_extended",
        "simple_reference": "pace_30d",
        "comparison": "paired owner bootstrap, 95% percentile",
        "coverage": "inclusive bounds, matched split vs calibrated",
        "resamples": RESAMPLES,
        "seed": SEED,
    }
    if not PLAN.exists():
        write_json(PLAN, plan)
    elif read(PLAN) != plan:
        raise ValueError("The frozen final protocol or input artifacts have changed")
    print("Frozen models and calibration verified", flush=True)
    return records
