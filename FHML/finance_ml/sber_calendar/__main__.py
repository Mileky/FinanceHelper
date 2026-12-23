import argparse

from ..files import digest
from .evaluation import REFERENCE, run, sources
from .predict import CORRECTION
from .training import FITS, PLAN, REPORT, load, read, train


def main():
    parser = argparse.ArgumentParser(description="Synthetic month Sberbank experiment")
    flags = parser.add_mutually_exclusive_group()
    flags.add_argument("--train-only", action="store_true", help="Train any missing models")
    flags.add_argument("--score-only", action="store_true", help="Reuse all three existing models")
    flags.add_argument("--report-only", action="store_true", help="Re-render the local report")
    args = parser.parse_args()
    if args.report_only:
        result = read(REPORT)
        for key, path in (
            ("plan_sha256", PLAN),
            ("calibration_sha256", CORRECTION),
            ("reference_sha256", REFERENCE),
        ):
            if result[key] != digest(path):
                raise ValueError(f"Stale {key}")
        if result["sources"] != sources() or any(result["models"][k] != load(k)[1] for k in FITS):
            raise ValueError("Changed scoring code or model artifacts")
    else:
        if not args.score_only:
            train()
        if args.train_only:
            return
        result = run()
    from .report import render

    render(result)


if __name__ == "__main__":
    main()
