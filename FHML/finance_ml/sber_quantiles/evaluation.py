import hashlib
import json
from pathlib import Path

import numpy as np

from ..files import PACKAGE, REPORTS, digest, write_json
from ..sber import START, STOP
from ..sber_gru.sequences import key_bytes
from ..sber_models.fit import CHUNK
from ..sber_models.panel import BLOCK, examples
from .intervals import CALIBRATION, adjust, amounts, band_ids, calibrate, log_quantiles
from .metrics import RESAMPLES, diagnostics, summarize
from .training import ALPHAS, FITS, TRAIN_LOG, load_model, source


def evaluate_kind(daily, kind, models, offsets, coverage):
    remaining = kind == "remaining"
    periods = (STOP - START) // BLOCK - int(not remaining)
    width = BLOCK - int(remaining)
    n = len(daily) * periods * width
    days = np.arange(START, START + periods * BLOCK)
    if remaining:
        days = days[days % BLOCK != BLOCK - 1]
    y = np.empty(n)
    estimates = {k: np.empty((n, len(ALPHAS)), order="F") for k in (*FITS, "calibrated")}
    crossings = dict.fromkeys(FITS, 0)
    keys = hashlib.sha256()
    pos = 0
    for start in range(0, len(daily), CHUNK):
        batch = daily[start : start + CHUNK]
        p = examples(batch, START, STOP, remaining)
        if not (
            np.array_equal(p.owner, np.repeat(np.arange(len(batch)), len(days)))
            and np.array_equal(p.as_of, np.tile(days, len(batch)))
            and np.all(p.start > p.as_of)
            and np.all(p.stop <= STOP)
        ):
            raise ValueError("Different client or date grid")
        keys.update(key_bytes(p, start))
        end = pos + len(p.y)
        dest = slice(pos, end)
        y[dest] = p.y / 1000
        for variant, model in models.items():
            raw, count = log_quantiles(model, p.x)
            crossings[variant] += count
            estimates[variant][dest] = amounts(raw, p.scale) / 1000
            if variant == "split":
                corrected = adjust(raw, band_ids(p.x), offsets)
                estimates["calibrated"][dest] = amounts(corrected, p.scale) / 1000
        pos = end
    if pos != n:
        raise ValueError("Incomplete panel")
    previous = json.loads((REPORTS / "sber.json").read_text())["net"][kind]["all"]
    if (
        previous["rows"] != n
        or previous["owners"] != len(daily)
        or not np.isclose(previous["abs_target_sum"], y.sum(), rtol=1e-12)
    ):
        raise ValueError("Different Sberbank sample")
    matched = []
    for name in ("sber-models", "sber-gru"):
        path = REPORTS / (name + ".json")
        if path.is_file():
            previous = json.loads(path.read_text())["scores"][kind]
            if previous["keys_and_targets_sha256"] != keys.hexdigest():
                raise ValueError(f"{name} keys or labels changed")
            matched.append(name)
    result = {
        "keys_and_targets_sha256": keys.hexdigest(),
        "verified_against": matched,
        "owners": len(daily),
        "rows": n,
        "blocks": periods,
        "zero_target_pct": float(100 * (y == 0).mean()),
        "raw_crossed_rows": crossings,
        "variants": {},
    }
    for variant in list(estimates):
        stats, by_owner = diagnostics(
            y, estimates.pop(variant), remaining, len(daily), calibrated=variant == "calibrated"
        )
        result["variants"][variant] = stats
        for level, values in by_owner.items():
            coverage[(kind, variant, level)] = values
        print(kind, variant, n, stats["intervals"]["90"]["coverage_pct"], flush=True)
    return result


def evaluate_saved():
    daily, plan = source()
    run = json.loads(TRAIN_LOG.read_text())
    for name, value in json.loads(json.dumps(plan)).items():
        if run[name] != value:
            raise ValueError(f"Stale training metadata: {name}")
    models = {k: load_model(run["models"][k], k) for k in FITS}
    calibration = calibrate(daily[:, :START], models["split"])
    calibration["training_sha256"] = digest(TRAIN_LOG)
    write_json(CALIBRATION, calibration)
    print("Fixed calibration offsets", calibration["counts"], flush=True)
    coverage = {}
    scores = {
        kind: evaluate_kind(daily, kind, models, calibration["offsets"], coverage)
        for kind in ("remaining", "next")
    }
    report = {
        **run,
        "unit": "transformed",
        "unit_scale": 1000,
        "scores": scores,
        "calibration": calibration,
        "calibration_sha256": digest(CALIBRATION),
        "bootstrap": {"unit": "owner", "resamples": RESAMPLES, "seed": run["seed"]},
        "summary": summarize(scores, coverage),
    }
    for path in sorted(Path(__file__).parent.glob("*.py")):
        report["source_sha256"][str(path.relative_to(PACKAGE))] = digest(path)
    write_json(REPORTS / "sber-quantiles.json", report)
    return report
