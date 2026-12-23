import numpy as np


class Weights:
    def __init__(self, owner, month):
        users, u = np.unique(owner, return_inverse=True)
        months, m = np.unique(month, return_inverse=True)
        self.n_users = len(users)
        self.n_months = len(months)
        self.cells = u * self.n_months + m
        self.freq = np.bincount(self.cells, minlength=self.n_users * self.n_months)
        self.observed = self.freq > 0
        self.per_owner = self.observed.reshape(self.n_users, -1).sum(axis=1)

    def macro(self, errors):
        total = np.bincount(self.cells, weights=errors, minlength=len(self.freq))
        total[self.observed] /= self.freq[self.observed]
        sums = total.reshape(self.n_users, -1).sum(axis=1)
        return float(np.mean(sums / self.per_owner))


def errors(actual, prediction, weights, denom):
    diff = actual - prediction
    absolute = np.abs(diff)
    return {
        "macro_mae": weights.macro(absolute),
        "mae": float(absolute.mean()),
        "rmse": float(np.sqrt(np.mean(np.square(diff)))),
        "bias": float(diff.mean()),
        "wape_pct": float(100 * absolute.sum() / denom) if denom else None,
    }


def evaluate(owner, month, actual, raw, unit):
    if not len(actual):
        return None
    if not np.isfinite(actual).all() or not np.isfinite(raw["pace_30d"]).all():
        raise ValueError("Both target and fallback must be present on all eligible dates")
    actual = actual / unit
    weights = Weights(owner, month)
    denom = float(np.abs(actual).sum())
    scores = {}
    for name, pred in raw.items():
        native = np.isfinite(pred)
        filled = np.where(native, pred, raw["pace_30d"]) / unit
        scores[name] = {
            "fallback_rows": int((~native).sum()),
            "native_coverage": float(native.mean()),
            "raw": errors(actual, filled, weights, denom),
            "plan": errors(actual, np.maximum(0, filled), weights, denom),
        }
    return {
        "rows": len(actual),
        "owners": weights.n_users,
        "periods": weights.n_months,
        "owner_periods": int(weights.observed.sum()),
        "abs_target_sum": denom,
        "scores": scores,
    }


def compare(owner, month, actual, raw, unit):
    mask = np.logical_and.reduce([np.isfinite(v) for v in raw.values()])
    all_rows = evaluate(owner, month, actual, raw, unit)
    if all_rows is None:
        raise ValueError("No eligible rows")
    common = (
        all_rows
        if mask.all()
        else evaluate(
            owner[mask], month[mask], actual[mask], {k: v[mask] for k, v in raw.items()}, unit
        )
    )
    return {"all": all_rows, "common": common}


def summary(groups):
    names = groups[0]["all"]["scores"]
    values = {
        k: float(np.mean([g["all"]["scores"][k]["plan"]["macro_mae"] for g in groups]))
        for k in names
    }
    return {"macro_mae": values, "best": min(values, key=values.get)}
