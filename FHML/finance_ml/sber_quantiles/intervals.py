import json
import math

import numpy as np

from ..files import REPORTS, digest
from ..sber import START
from ..sber_models.fit import CHUNK, INNER, PARAMS
from ..sber_models.panel import BLOCK, NAMES, examples
from .training import ALPHAS, CONFIG, LEVELS, ROOT, TRAIN_LOG, load_model

CENTER = ALPHAS.index(0.5)
BANDS = tuple((a, b, f"{a}-{b}" if a != b else "next") for a, b in CONFIG["bands"])
CALIBRATION = ROOT / "calibration.json"


def bounds(level):
    offset = LEVELS.index(level) + 1
    return CENTER - offset, CENTER + offset


def order_quantiles(raw):
    raw = np.asarray(raw, dtype=np.float64)
    if raw.ndim != 2 or raw.shape[1] != len(ALPHAS) or not np.isfinite(raw).all():
        raise ValueError("Unexpected MultiQuantile prediction")
    crossings = np.any(raw[:, 1:] < raw[:, :-1], axis=1)
    return np.maximum(0.0, np.sort(raw, axis=1)), int(crossings.sum())


def log_quantiles(model, x):
    if x.ndim != 2 or x.shape[1] != len(NAMES):
        raise ValueError("Unexpected Sberbank input schema")
    return order_quantiles(model.predict(x, thread_count=PARAMS["thread_count"]))


def amounts(log_q, scale):
    scale = np.asarray(scale, dtype=float)
    if scale.shape != (len(log_q),) or not np.isfinite(scale).all() or np.any(scale <= 0):
        raise ValueError("A positive personal scale is required for each request")
    values = np.expm1(log_q) * scale[:, None]
    if not np.isfinite(values).all():
        raise ValueError("Non-finite quantile amount")
    return values


def band_ids(x):
    length = x[:, NAMES.index("length")]
    full = x[:, NAMES.index("next_block")]
    if not np.all(np.isin(length, np.arange(1, 31))) or not np.all(full == (length == 30)):
        raise ValueError("Expected 1–29 remaining days or a complete 30-day block")
    return np.searchsorted([b for _, b, _ in BANDS], length)


def nonconformity(q, y, level):
    lo, hi = bounds(level)
    return np.maximum(q[:, lo] - y, y - q[:, hi])


def threshold(scores, level):
    n = len(scores)
    k = math.ceil((n + 1) * level / 100)
    if n == 0 or k > n or not np.isfinite(scores).all():
        raise ValueError("Insufficient calibration scores")
    return float(np.partition(scores, k - 1)[k - 1])


def adjust(q, groups, offsets):
    out = q.copy()
    for level in LEVELS:
        lo, hi = bounds(level)
        shift = np.array([offsets[key][str(level)] for _, _, key in BANDS])[groups]
        out[:, lo] = np.maximum(0.0, np.minimum(out[:, lo + 1], q[:, lo] - shift))
        out[:, hi] = np.maximum(out[:, hi - 1], q[:, hi] + shift)
    return out


def calibrate(daily, model):
    past = daily[:, :START]
    scores = {name: {str(k): [] for k in LEVELS} for _, _, name in BANDS}
    clients = {name: 0 for _, _, name in BANDS}
    for start in range(0, len(past), CHUNK):
        for remaining in (True, False):
            p = examples(past[start : start + CHUNK], INNER, START, remaining)
            if np.any(p.as_of < INNER) or np.any(p.stop > START):
                raise ValueError("Calibration boundary violation")
            q, _ = log_quantiles(model, p.x)
            target = np.log1p(p.y / p.scale)
            groups = band_ids(p.x)
            for i, (_, _, key) in enumerate(BANDS):
                mask = groups == i
                if not mask.any():
                    continue
                clients[key] += len(np.unique(p.owner[mask]))
                subset = q[mask]
                actual = target[mask]
                for level in LEVELS:
                    scores[key][str(level)].append(nonconformity(subset, actual, level))
    offsets = {}
    counts = {}
    for key, by_level in scores.items():
        if clients[key] < 100:
            raise ValueError(f"Too few owners for calibration: {key}")
        counts[key] = {"owners": clients[key], "rows": sum(map(len, by_level[str(LEVELS[0])]))}
        offsets[key] = {
            k: threshold(np.concatenate(parts), int(k)) for k, parts in by_level.items()
        }
    return {"days": [INNER, START - 1], "counts": counts, "offsets": offsets}


class Forecaster:
    def __init__(self, variant="full"):
        if variant not in ("full", "split", "calibrated"):
            raise ValueError("Unknown interval variant")
        kind = "full" if variant == "full" else "split"
        log = json.loads(TRAIN_LOG.read_text())
        if log["config"] != json.loads(json.dumps(CONFIG)):
            raise ValueError("Changed quantile configuration")
        self.model = load_model(log["models"][kind], kind)
        self.offsets = None
        if variant == "calibrated":
            report = json.loads((REPORTS / "sber-quantiles.json").read_text())
            if report["calibration_sha256"] != digest(CALIBRATION):
                raise ValueError("Changed calibration offsets")
            record = json.loads(CALIBRATION.read_text())
            if record["training_sha256"] != digest(TRAIN_LOG):
                raise ValueError("Stale calibration")
            self.offsets = record["offsets"]

    def predict(self, x, scale):
        groups = band_ids(x)
        q, _ = log_quantiles(self.model, x)
        if self.offsets is not None:
            q = adjust(q, groups, self.offsets)
        amounts_q = amounts(q, scale)
        return {
            "median": amounts_q[:, CENTER],
            "intervals": {level: amounts_q[:, bounds(level)] for level in LEVELS},
        }

    def forecast(self, closed_days, *, remaining):
        history = np.asarray(closed_days)
        if history.ndim != 1 or (
            history.size and (not np.issubdtype(history.dtype, np.integer) or (history < 0).any())
        ):
            raise ValueError("Expected one contiguous nonnegative integer history from day 0")
        t = len(history)
        boundary = (t // BLOCK + 1) * BLOCK
        start = t + 1 if remaining else boundary
        stop = boundary if remaining else boundary + BLOCK
        if start == stop:
            return {
                "status": "EMPTY_PERIOD",
                "median": 0,
                "intervals": {level: (0, 0) for level in LEVELS},
            }
        if t < 2 * BLOCK:
            return {"status": "INSUFFICIENT_DATA"}
        padded = np.pad(history, (0, stop - t))[None, :]
        p = examples(padded, boundary - BLOCK, stop, remaining)
        mask = p.as_of == t
        if not mask.any():
            return {"status": "INSUFFICIENT_DATA"}
        result = self.predict(p.x[mask], p.scale[mask])
        return {
            "status": "OK",
            "as_of": t,
            "first": start,
            "last": stop - 1,
            "median": float(result["median"][0]),
            "intervals": {
                level: tuple(map(float, pair[0])) for level, pair in result["intervals"].items()
            },
        }
