from pathlib import Path

import numpy as np

from ..files import PACKAGE, REPORTS, digest, write_json
from ..sber_models.fit import CHUNK
from ..sber_models.panel import BLOCK
from .daily import get_daily
from .metrics import Collector, summarize
from .predict import MAIN, SUPPLEMENT, Frozen, forecasts
from .protocol import ALIGNED, PLAN, read, verify_and_freeze


def evaluate_window(daily, window, frozen):
    collectors = {}
    for rem, kind in ((True, "remaining"), (False, "next")):
        size = window.stop - window.start(rem) - (0 if rem else BLOCK)
        possible = len(daily) * (size // BLOCK) * (BLOCK - int(rem))
        collectors[kind] = Collector(len(daily), possible)
    if window.last_only:
        exact = Collector(len(daily), len(daily))
    for offset in range(0, len(daily), CHUNK):
        batch = daily[offset : offset + CHUNK]
        for rem, p, raw, q in forecasts(batch, window, frozen):
            c = collectors["remaining" if rem else "next"]
            c.add(offset, window.offset, p, raw, q)
            if window.last_only and rem:
                exact.add(offset, window.offset, p, raw, q, cutoff=ALIGNED - 1)
        if (offset + CHUNK) % 5000 == 0:
            print("Supplement" if window.last_only else "Main", offset + CHUNK, flush=True)
    return summarize(collectors), exact.finish() if window.last_only else None


def reference(records):
    point = records["sber-models"]["summary"]["macro_mae"].copy()
    point["gru"] = records["sber-gru"]["summary"]["macro_mae"]["gru"]
    q = records["sber-quantiles"]
    for k in ("full", "split"):
        point["q50_" + k] = float(
            np.mean([v["variants"][k]["median_mae"] for v in q["scores"].values()])
        )
    return {"mae": point, "intervals": q["summary"]}


def run():
    old = verify_and_freeze()
    frozen = Frozen(old)
    daily, meta = get_daily(old)
    main, _ = evaluate_window(daily, MAIN, frozen)
    supplement, tail = evaluate_window(daily, SUPPLEMENT, frozen)
    verify_and_freeze()
    result = {
        "protocol": read(PLAN),
        "protocol_sha256": digest(PLAN),
        "data": meta,
        "scoring_source_sha256": {
            str(p.relative_to(PACKAGE)): digest(p)
            for p in sorted(Path(__file__).parent.glob("*.py"))
            if p.name not in ("report.py", "__main__.py")
        },
        "unit": "transformed",
        "validation": reference(old),
        "main": main,
        "supplement": supplement,
        "tail_10_days": tail,
    }
    write_json(REPORTS / "sber-final.json", result)
    print("Final MAE", main["mae"], flush=True)
    return result


if __name__ == "__main__":
    run()
