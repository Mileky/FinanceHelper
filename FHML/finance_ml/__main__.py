import argparse

from .candidates import run_models
from .examples import build_examples
from .files import verify
from .prepare import prepare
from .sber import run_sber
from .validate import validate


def main():
    parser = argparse.ArgumentParser(description="Offline expense forecasting")
    parser.add_argument(
        "command", choices=["verify", "prepare", "examples", "validate", "sber", "models", "all"]
    )
    parser.add_argument(
        "--with-sber",
        action="store_true",
        help="Include the independent Sberbank benchmark in all or verify",
    )
    parser.add_argument(
        "--with-models", action="store_true", help="Include the first Ridge/MLP comparison in all"
    )
    args = parser.parse_args()
    task = args.command
    if args.with_sber and task not in ("all", "verify"):
        parser.error("--with-sber is only available with all or verify")
    if args.with_models and task != "all":
        parser.error("--with-models is only available with all")
    if task == "verify":
        print(verify())
        if args.with_sber:
            print(verify(sber=True))
    if task in ("all", "prepare"):
        prepare()
    if task in ("all", "examples"):
        build_examples()
    if task in ("all", "validate"):
        validate()
    if task == "sber" or args.with_sber and task == "all":
        run_sber()
    if task == "models" or args.with_models:
        run_models()


if __name__ == "__main__":
    main()
