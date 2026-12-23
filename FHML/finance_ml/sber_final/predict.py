from dataclasses import dataclass

import numpy as np
import torch

from ..features import baselines
from ..sber_gru.network import load
from ..sber_gru.sequences import PAST_BLOCKS, history
from ..sber_gru.training import THREADS, WEIGHTS
from ..sber_models.fit import PARAMS, load_models, predict
from ..sber_models.panel import BLOCK, examples
from ..sber_models.score import load_extended
from ..sber_quantiles.intervals import CENTER, adjust, amounts, band_ids, log_quantiles
from ..sber_quantiles.training import FITS, load_model
from .protocol import ALIGNED, END, FIRST, METHODS, VARIANTS

UNIT = 1000


@dataclass(frozen=True)
class Window:
    offset: int
    first: int
    stop: int
    last_only: bool = False

    def start(self, remaining):
        if self.last_only:
            return self.stop - (1 if remaining else 2) * BLOCK
        return self.first


MAIN = Window(0, FIRST, ALIGNED)
SUPPLEMENT = Window(END - ALIGNED, ALIGNED - 2 * BLOCK, ALIGNED, True)


class Frozen:
    def __init__(self, records):
        torch.set_num_threads(THREADS)
        point = records["sber-models"]
        quant = records["sber-quantiles"]
        self.models = load_models(point["refit"])
        self.extended = load_extended(point["extended"])
        self.net, self.transform = load(WEIGHTS)
        self.quantiles = {k: load_model(quant["models"][k], k) for k in FITS}
        self.offsets = quant["calibration"]["offsets"]


def simple(daily, p, remaining):
    c = np.empty((len(daily), daily.shape[1] + 1), np.int64)
    c[:, 0] = 0
    np.cumsum(daily, axis=1, out=c[:, 1:])
    u, t = p.owner, p.as_of
    a = t - t % BLOCK
    first = (np.argmax(daily > 0, axis=1) // BLOCK + 1) * BLOCK
    oldest = np.maximum(first[u], t - 365)
    if not np.array_equal(c[u, p.stop] - c[u, p.start], p.y):
        raise ValueError("Inconsistent observed expense totals")

    def past(lo, hi):
        if np.any(hi > t) or np.any(lo < 0):
            raise ValueError("Invalid history window")
        return np.where(lo >= oldest, c[u, hi] - c[u, lo], np.nan)

    last = past(a - BLOCK, a)
    mean = past(a - 3 * BLOCK, a) / 3
    lag = p.stop - 13 * BLOCK
    values = baselines(
        last,
        mean,
        past(lag, lag + BLOCK),
        past(t - BLOCK, t),
        past(a, t),
        p.stop - p.start,
        remaining,
    )
    values["lag_12"] = values.pop("seasonal")
    values["by_horizon"] = values["pace_30d"] if remaining else mean
    return values


@torch.inference_mode()
def recurrent(net, tr, daily, panels, window):
    inputs = [torch.from_numpy(tr.apply(p.x)) for p in panels]
    ratios = [np.full(len(p.y), np.nan) for p in panels]
    for base in range(window.first, window.stop, BLOCK):
        origin = base - PAST_BLOCKS * BLOCK
        state = net.states(torch.from_numpy(history(daily, origin, base + BLOCK - 1)))
        for p, x, r in zip(panels, inputs, ratios, strict=True):
            ix = np.flatnonzero((p.as_of >= base) & (p.as_of < base + BLOCK))
            if len(ix):
                r[ix] = net.read(state, x[ix], p.owner[ix], p.as_of[ix], origin).numpy()
    return [p.scale * np.expm1(r) for p, r in zip(panels, ratios, strict=True)]


def forecasts(matrix, window, models):
    daily = matrix[:, window.offset : window.offset + window.stop]
    panels = [examples(daily, window.start(rem), window.stop, rem) for rem in (True, False)]
    gru = recurrent(models.net, models.transform, daily, panels, window)
    for remaining, p, neural in zip((True, False), panels, gru, strict=True):
        if not (
            np.all(p.as_of >= window.start(remaining))
            and np.all(p.start > p.as_of)
            and np.all(p.stop > p.start)
            and np.all(p.stop <= window.stop)
        ):
            raise ValueError("Query outside holdout")
        if window.last_only and np.any(p.stop != window.stop):
            raise ValueError("Unexpected supplemental target")
        raw = simple(daily, p, remaining)
        raw.update(predict(models.models, p.x, p.scale))
        pred = models.extended.predict(p.x, thread_count=PARAMS["thread_count"])
        raw["catboost_extended"] = p.scale * np.expm1(pred)
        raw["gru"] = neural
        intervals = {}
        for name, est in models.quantiles.items():
            ordered, _ = log_quantiles(est, p.x)
            intervals[name] = amounts(ordered, p.scale) / UNIT
            if name == "split":
                corrected = adjust(ordered, band_ids(p.x), models.offsets)
                intervals["calibrated"] = amounts(corrected, p.scale) / UNIT
            raw["q50_" + name] = intervals[name][:, CENTER] * UNIT
        if set(raw) != set(METHODS) or set(intervals) != set(VARIANTS):
            raise ValueError("Inconsistent list of models")
        if not np.array_equal(intervals["split"][:, CENTER], intervals["calibrated"][:, CENTER]):
            raise ValueError("Calibration changed the median")
        yield remaining, p, raw, intervals
