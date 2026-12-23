import json
from pathlib import Path

import numpy as np
import polars as pl

from ..files import REPORTS, digest, output_file, write_json
from ..serving.forecast import BUNDLE
from ..transfer.report import HORIZONS, fmt, interval, metrics, paired_ci
from .evaluate import DATA, ROWS, code_hashes
from .sources import PROFILES, SCENARIOS, included

NAMES = dict(
    zip(
        SCENARIOS,
        [
            "Ежемесячный платёж с меняющейся суммой",
            "Редкие покупки",
            "Несколько чеков за день",
            "Частые покупки",
            "Переход к частым покупкам",
            "Переход к редким покупкам",
            "Перерыв в учёте",
            "Аренда и возвраты",
        ],
        strict=True,
    )
)
KEY = ["source", "owner", "as_of"]


def validate(df):
    if df.unique(KEY + ["horizon"]).height != df.height:
        raise ValueError("Repeated snapshot")
    if df.unique(KEY).height * 2 != df.height or set(df["horizon"]) != set(HORIZONS):
        raise ValueError("Incomplete paired horizons")
    if set(df["source"]) != {"IBM", "RUB"}:
        raise ValueError("Missing or unexpected sources")
    ids = df.filter(pl.col("source") == "IBM")["owner"].unique()
    if not all(included(owner) for owner in ids):
        raise ValueError("Overlap with development profiles")
    rub = df.filter(pl.col("source") == "RUB")
    if rub["owner"].n_unique() != len(SCENARIOS) * PROFILES or set(rub["scenario"]) != set(
        SCENARIOS
    ):
        raise ValueError("Missing RUB scenarios")
    if rub.height != len(SCENARIOS) * PROFILES * 12 * 3 * 2:
        raise ValueError("Incomplete RUB cohort")


def summarize(group, bootstrap=False):
    y = group["actual"].to_numpy() / 100
    owner = group["owner"].to_numpy()
    changed = group["switched"].to_numpy()
    result = dict(
        n=len(y),
        owners=group["owner"].n_unique(),
        switched=int(changed.sum()),
        affected_owners=len(np.unique(owner[changed])),
    )
    amounts = []
    for mode in ("previous", "selected"):
        value, lo, hi = [
            group[mode + "_" + c].to_numpy() / 100 for c in ("amount", "lower", "upper")
        ]
        valid = np.isfinite(value)
        bounds = np.isfinite(lo)
        if not np.array_equal(bounds, np.isfinite(hi)) or np.any(
            bounds & (~valid | (lo > value) | (value > hi) | (lo >= hi))
        ):
            raise ValueError("Invalid prediction interval")
        if mode == "selected" and np.any(changed & bounds):
            raise ValueError("A local forecast inherited model bounds")
        amounts.append(value)
        result[mode] = dict(
            available=int(valid.sum()),
            metrics=metrics(y[valid], value[valid]),
            interval=interval(y[bounds], lo[bounds], hi[bounds]),
        )
    before, after = amounts
    paired = np.isfinite(before) & np.isfinite(after)
    if not np.array_equal(np.isfinite(before), np.isfinite(after)):
        raise ValueError("Availability changed")
    if not np.array_equal(changed, paired & (before != after)):
        raise ValueError("Inconsistent switch flag")
    local = pl.col("selected_amount")
    if group.filter(
        pl.col("switched"), (local <= 0) | (pl.col("previous_amount") - local <= local // 4)
    ).height:
        raise ValueError("Unexpected method decision")
    for key in ("lower", "upper"):
        a = group["previous_" + key].to_numpy()[~changed]
        b = group["selected_" + key].to_numpy()[~changed]
        if not np.array_equal(a, b, equal_nan=True):
            raise ValueError("Bounds changed without a switch")
    delta = np.abs(after - y) - np.abs(before - y)
    base = np.abs(before[paired] - y[paired]).sum()
    return dict(
        **result,
        paired=int(paired.sum()),
        wins=int((delta < 0).sum()),
        losses=int((delta > 0).sum()),
        ties=int((delta == 0).sum()),
        delta_mae=float(delta[paired].mean()) if paired.any() else None,
        relative=100 * float(delta[paired].sum() / base) if base else None,
        delta_ci=paired_ci(owner[paired], delta[paired]) if bootstrap else None,
        previous_on_switch=metrics(y[changed], before[changed]),
        selected_on_switch=metrics(y[changed], after[changed]),
    )


def aggregate(df):
    validate(df)
    rows = []
    for (source, h), group in sorted(df.partition_by(["source", "horizon"], as_dict=True).items()):
        row = dict(source=source, horizon=h, **summarize(group, True))
        row["months"] = {
            month: summarize(part)
            for (month,), part in sorted(group.partition_by("month", as_dict=True).items())
        }
        if source == "RUB":
            row["without_monthly"] = summarize(group.filter(pl.col("scenario") != "monthly"), True)
            row["scenarios"] = {
                key: summarize(group.filter(pl.col("scenario") == key)) for key in SCENARIOS
            }
        rows.append(row)
    ok = all(
        r["relative"] is not None
        and (r["relative"] < 0 if r["source"] == "RUB" else r["relative"] <= 1)
        for r in rows
    )
    return dict(rows=rows, accepted=ok)


def pair(row, metric):
    return " / ".join(fmt(row[mode]["metrics"][metric]) for mode in ("previous", "selected"))


def render(result):
    rows = result["rows"]
    count = f"{result['count']:,}".replace(",", " ")
    lines = [
        "# Автоматический выбор прогноза расходов",
        "",
        "[Результаты по месяцам и хеши](selection.json) · [Код](../finance_ml/selection/)",
        "",
        "Прежняя схема использует CatBoost при корректном ответе и Go при отказе. Новая схема также допускает выбор Go отдельно для каждого месяца при редких покупках и расхождении итогов более чем на 25% в сторону завышения моделью. Веса и исходные снимки одинаковы. В каждой паре значений первой указана прежняя схема.",
        "",
        f"Всего {count} строк с учётом двух горизонтов. Критерий локального включения "
        + ("выполнен." if result["accepted"] else "не выполнен."),
        "",
        "## Все сопоставимые прогнозы, включая совпавшие",
        "",
        "| Данные | Месяц | Профилей | Пар / запросов | MAE | Изменение MAE, % | 95% интервал разницы MAE | RMSE | WAPE, % |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        unit = "USD" if r["source"] == "IBM" else "₽"
        ci = " … ".join(map(fmt, r["delta_ci"])) if r["delta_ci"] else "—"
        lines.append(
            f"| {r['source']} ({unit}) | {HORIZONS[r['horizon']]} | {r['owners']} | {r['paired']} / {r['n']} | {pair(r, 'mae')} | {fmt(r['relative'])} | {ci} | {pair(r, 'rmse')} | {pair(r, 'wape')} |"
        )
    lines += [
        "",
        "## Когда результат изменился",
        "",
        "| Данные | Месяц | Затронуто профилей | Переключений | Доля среди оценок, % | Лучше / хуже / поровну | MAE на переключениях |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        errors = " / ".join(
            fmt(r[k]["mae"]) if r[k] else "—" for k in ("previous_on_switch", "selected_on_switch")
        )
        lines.append(
            f"| {r['source']} | {HORIZONS[r['horizon']]} | {r['affected_owners']} | {r['switched']} | {fmt(100 * r['switched'] / r['paired'])} | {r['wins']} / {r['losses']} / {r['switched'] - r['wins'] - r['losses']} | {errors} |"
        )
    lines += [
        "",
        "## Доступность и диапазоны",
        "",
        "| Данные | Месяц | Есть сумма, % | Есть диапазон среди сумм, % | Попаданий / диапазонов до | Попаданий / диапазонов после | Покрытие, % | Средняя ширина |",
        "|---|---|---:|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        a, b = [r[k]["interval"] for k in ("previous", "selected")]
        lines.append(
            f"| {r['source']} | {HORIZONS[r['horizon']]} | {fmt(100 * r['paired'] / r['n'])} | {fmt(100 * a['n'] / r['paired'])} / {fmt(100 * b['n'] / r['paired'])} | {a['hits']} / {a['n']} | {b['hits']} / {b['n']} | {fmt(a['coverage'])} / {fmt(b['coverage'])} | {fmt(a['width'])} / {fmt(b['width'])} |"
        )
    lines += [
        "",
        "Обе схемы выдали суммы на одних и тех же запросах. При переключении на Go границы CatBoost снимаются. На оставшихся запросах обе границы совпадают. Покрытие рассчитано среди выданных диапазонов с включёнными концами. Его изменение объясняется отбором наблюдений.",
        "",
        "## Новые рублёвые сценарии",
        "",
        "| Сценарий | Месяц | Пар | Переключений | Лучше / хуже | MAE до / после, ₽ | Изменение MAE, % |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        for name, g in r.get("scenarios", {}).items():
            lines.append(
                f"| {NAMES[name]} | {HORIZONS[r['horizon']]} | {g['paired']} | {g['switched']} | {g['wins']} / {g['losses']} | {pair(g, 'mae')} | {fmt(g['relative'])} |"
            )
    lines += [
        "",
        "## Чувствительность к составу выборки",
        "",
        "После основной проверки исключили один сценарий с ежемесячным платежом. Пороги остались прежними. Основной результат выше включает все восемь сценариев.",
        "",
        "| Месяц | Пар | MAE до / после, ₽ | Изменение MAE, % |",
        "|---|---:|---:|---:|",
    ]
    for row in rows:
        if row["source"] == "RUB":
            sub = row["without_monthly"]
            lines.append(
                f"| {HORIZONS[row['horizon']]} | {sub['paired']} | {pair(sub, 'mae')} | {fmt(sub['relative'])} |"
            )
    lines += [
        "",
        "## Границы выводов",
        "",
        "- IBM TabFormer содержит синтетические операции. Группа исключает отложенных владельцев прошлой проверки. Использованы ранее не оценённые цели этой группы за 2018–2019 годы. Разбиение задано в протоколе. Часть более ранней истории этих владельцев могла использоваться в первых экспериментах IBM.",
        "- В RUB восемь новых сценариев по 48 профилей с отдельными случайными последовательностями. Год проверки 2025, seed 84291. Доля редких трат задана генератором. В данных нет реальных пользователей FinanceHelper.",
        "- На 1, 15 и 25 число взяты 365 завершённых дней, известный календарь и факт по дату расчёта. В обоих вариантах учитываются отказы модели и отсутствие оценки. Пропуски не заменяются нулём.",
        "- MAE, RMSE и WAPE рассчитаны для полного итога месяца. Отрицательная разница MAE означает улучшение. Все срезы равновесны. Для интервала разницы выполнено 1 000 парных повторных выборок владельцев вместе со всеми датами, seed 42. Валюты не объединяются.",
        "- Из FHBackend отчёт воспроизводится командой `make ml-compare`. Изменения правила после просмотра результатов потребуют ещё одной независимой проверки.",
        "",
    ]
    return "\n".join(lines)


def run():
    manifest = json.loads((DATA / "manifest.json").read_text())
    if (
        manifest["sources"] != code_hashes()
        or manifest["scores"] != digest(ROWS)
        or manifest["bundle"] != BUNDLE
    ):
        raise ValueError("Code, model or scores changed")
    df = pl.read_ndjson(ROWS, infer_schema_length=2000)
    if df.height != manifest["count"]:
        raise ValueError("Incomplete replay")
    result = {**manifest, **aggregate(df)}
    for path in (Path(__file__), Path("finance_ml/transfer/report.py")):
        result["sources"][str(path.resolve().relative_to(Path.cwd()))] = digest(path)
    write_json(REPORTS / "selection.json", result)
    with output_file(REPORTS / "selection.md") as f:
        f.write_text(render(result))


if __name__ == "__main__":
    run()
