import argparse

from ..files import REPORTS, digest
from .evaluation import run
from .protocol import PLAN, read, verify_and_freeze
from .report import render


def main():
    parser = argparse.ArgumentParser(description="Frozen Sberbank final backtest")
    parser.add_argument(
        "--report-only",
        action="store_true",
        help="Render existing results without repeating inference",
    )
    args = parser.parse_args()
    if args.report_only:
        verify_and_freeze()
        result = read(REPORTS / "sber-final.json")
        if result["protocol_sha256"] != digest(PLAN):
            raise ValueError("Final protocol mismatch")
    else:
        result = run()
    render(result)


if __name__ == "__main__":
    main()
