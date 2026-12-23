import hashlib

import numpy as np

from ..files import REPORTS, digest, write_json
from ..sber import START
from ..sber_models.fit import CHUNK, INNER, PARAMS
from ..sber_models.score import load_extended
from ..sber_quantiles.intervals import (
    BANDS,
    CALIBRATION,
    CENTER,
    adjust,
    amounts,
    band_ids,
    nonconformity,
    order_quantiles,
    threshold,
)
from ..sber_quantiles.training import LEVELS, load_model
from .panel import examples, phases
from .training import FITS, KINDS, PLAN, ROOT, load, read

BAND_NAMES = ("1-7", "8-14", "15-21", "22-30", "next")
CORRECTION = ROOT / "calibration.json"
THREADS = PARAMS["thread_count"]
UNIT = 1000


def groups(x):
    nxt, h = x[:, 0], x[:, 2]
    valid = ((nxt == 0) & (h >= 1) & (h <= 30)) | ((nxt == 1) & (h >= 28) & (h <= 31))
    if not np.all(valid & (h == np.floor(h))):
        raise ValueError("Invalid calendar horizon")
    return np.where(nxt == 1, 4, np.searchsorted([7, 14, 21], h))


def quantiles(model, x):
    return order_quantiles(model.predict(x, thread_count=THREADS))[0]


def calibrate(daily, model):
    past = daily[:, :START]
    phase = phases(len(past))
    scores = {name: {level: [] for level in LEVELS} for name in BAND_NAMES}
    counts = {name: 0 for name in BAND_NAMES}
    keys = hashlib.sha256()
    for offset in range(0, len(past), CHUNK):
        batch = slice(offset, offset + CHUNK)
        for kind in KINDS:
            p = examples(past[batch], phase[batch], INNER, START, kind == "remaining")
            if np.any((p.as_of < INNER) | (p.stop > START)):
                raise ValueError("Calibration leakage")
            keys.update(
                np.column_stack((p.owner + offset, p.as_of, p.start, p.stop, p.y))
                .astype("<i8")
                .tobytes()
            )
            q = quantiles(model, p.x)
            log_y = np.log1p(p.y / p.scale)
            ids = groups(p.x)
            for i, key in enumerate(BAND_NAMES):
                mask = ids == i
                if not mask.any():
                    continue
                counts[key] += len(np.unique(p.owner[mask]))
                for level in LEVELS:
                    scores[key][level].append(nonconformity(q[mask], log_y[mask], level))
    if min(counts.values()) < 100:
        raise ValueError("Insufficient calibration owners")
    offsets = {
        name: {
            str(level): threshold(np.concatenate(parts), level) for level, parts in bands.items()
        }
        for name, bands in scores.items()
    }
    return {
        "days": [INNER, START - 1],
        "owners": counts,
        "keys_targets_sha256": keys.hexdigest(),
        "rows": {key: sum(map(len, bands[LEVELS[0]])) for key, bands in scores.items()},
        "offsets": offsets,
    }


def correct(q, x, offsets):
    slots = {key: offsets[name] for (_, _, key), name in zip(BANDS, BAND_NAMES, strict=True)}
    return adjust(q, groups(x), slots)


class Frozen:
    def __init__(self, daily):
        self.new = {}
        self.files = {}
        for name in FITS:
            self.new[name], self.files[name] = load(name)
        if self.files["point"]["fit"] != self.files["full"]["fit"]:
            raise ValueError("Inconsistent point and full training data")
        point = read(REPORTS / "sber-models.json")
        quant = read(REPORTS / "sber-quantiles.json")
        self.old = {"point": load_extended(point["extended"])}
        for name in ("full", "split"):
            self.old[name] = load_model(quant["models"][name], name)
        if digest(CALIBRATION) != quant["calibration_sha256"]:
            raise ValueError("Stale v1 calibration")
        self.old_offsets = read(CALIBRATION)["offsets"]
        self.calibration = {
            "plan_sha256": digest(PLAN),
            "model_sha256": self.files["split"]["sha256"],
            **calibrate(daily[:, :START], self.new["split"]),
        }
        write_json(CORRECTION, self.calibration)
        print("Calibrated days 270–359", self.calibration["rows"], flush=True)

    def predict(self, p):
        points, intervals = {}, {}
        for label, models, x, scale in (
            ("v1", self.old, p.legacy_x, p.legacy_scale),
            ("v2", self.new, p.x, p.scale),
        ):
            base = models["point"].predict(x, thread_count=THREADS)
            points[label] = np.maximum(0, np.expm1(base) * scale / UNIT)
            for fit in ("full", "split"):
                q = quantiles(models[fit], x)
                money = amounts(q, scale) / UNIT
                intervals[label + "_" + fit] = money
                points[label + "_q50_" + fit] = money[:, CENTER]
                if fit == "split":
                    fixed = (
                        adjust(q, band_ids(x), self.old_offsets)
                        if label == "v1"
                        else correct(q, x, self.calibration["offsets"])
                    )
                    if not np.array_equal(fixed[:, CENTER], q[:, CENTER]):
                        raise ValueError("CQR altered the median")
                    intervals[label + "_calibrated"] = amounts(fixed, scale) / UNIT
        for key, values in list(points.items()):
            if key.startswith("v1"):
                points[key.replace("v1", "v1_scaled")] = values * p.ratio
        for key, values in list(intervals.items()):
            if key.startswith("v1"):
                intervals[key.replace("v1", "v1_scaled")] = values * p.ratio[:, None]
        return points, intervals
