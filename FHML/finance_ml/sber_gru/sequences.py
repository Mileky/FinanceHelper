import hashlib
from dataclasses import dataclass

import numpy as np

from ..models import SEED
from ..sber_models.fit import CHUNK
from ..sber_models.panel import BLOCK, examples

PAST_BLOCKS = 11
CHANNELS = ("covered", "spent", "relative_30", "relative_90", "phase_sin", "phase_cos")


def history(daily, origin, stop):
    if origin % BLOCK or not 0 <= origin < stop <= daily.shape[1]:
        raise ValueError("Invalid history range")
    active = daily[:, :stop] > 0
    first = (active.argmax(axis=1) // BLOCK + 1) * BLOCK
    first[~active.any(axis=1)] = stop
    days = np.arange(origin, stop)
    age = days[None, :] - np.maximum(first, origin)[:, None] + 1
    covered = age > 0
    amounts = np.where(covered, daily[:, origin:stop], 0)
    cumulative = np.zeros((len(daily), len(days) + 1), np.int64)
    np.cumsum(amounts, axis=1, out=cumulative[:, 1:])
    seq = np.zeros((*amounts.shape, len(CHANNELS)), np.float32)
    seq[:, :, 0] = covered
    seq[:, :, 1] = amounts > 0
    for channel, width in enumerate((30, 90), start=2):
        total = cumulative[:, 1:] - cumulative[:, np.maximum(0, days - origin + 1 - width)]
        ratio = np.divide(
            amounts * np.minimum(age, width),
            total,
            out=np.zeros_like(amounts, dtype=float),
            where=total > 0,
        )
        seq[:, :, channel] = np.log1p(ratio)
    angle = 2 * np.pi * (days % BLOCK) / BLOCK
    seq[:, :, 4] = covered * np.sin(angle)
    seq[:, :, 5] = covered * np.cos(angle)
    return seq


@dataclass
class Samples:
    x: np.ndarray
    labels: np.ndarray
    as_of: np.ndarray
    order: np.ndarray
    offsets: np.ndarray
    counts: dict
    key_digest: str

    def batch(self, owners):
        lengths = self.offsets[owners + 1] - self.offsets[owners]
        local = np.repeat(np.arange(len(owners)), lengths)
        base = self.offsets[owners] - (np.cumsum(lengths) - lengths)
        index = self.order[base[local] + np.arange(len(local))]
        return index, local


def key_bytes(panel, offset):
    return (
        np.column_stack((panel.owner + offset, panel.as_of, panel.start, panel.stop, panel.y))
        .astype("<i8")
        .tobytes()
    )


def sample(daily, lo, hi):
    rng = np.random.default_rng(SEED)
    keys = hashlib.sha256()
    counts = {"remaining": 0, "next": 0}
    owners, dates, x, y = [], [], [], []
    for start in range(0, len(daily), CHUNK):
        for remaining, kind in ((True, "remaining"), (False, "next")):
            p = examples(daily[start : start + CHUNK], lo, hi, remaining, rng=rng)
            keys.update(key_bytes(p, start))
            counts[kind] += len(p.y)
            owners.append((p.owner + start).astype(np.int32))
            dates.append(p.as_of.astype(np.int32))
            x.append(p.x)
            y.append(p.labels())
    ids = np.concatenate(owners)
    if not ids.size:
        raise ValueError("No training requests")
    order = np.argsort(ids, kind="stable")
    offsets = np.r_[0, np.cumsum(np.bincount(ids, minlength=len(daily)))]
    return Samples(
        np.concatenate(x),
        np.concatenate(y),
        np.concatenate(dates),
        order,
        offsets,
        counts,
        keys.hexdigest(),
    )
