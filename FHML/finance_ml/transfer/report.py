import json
from pathlib import Path

import numpy as np
import polars as pl

from ..files import REPORTS, digest, output_file, write_json
from ..serving.forecast import BUNDLE
from .replay import DATA, ROWS, WINDOWS
from .sources import SCENARIOS, SEED

LABELS = dict(
    zip(
        SCENARIOS,
        [
            "Стабильные траты",
            "Нерегулярные",
            "Крупная покупка",
            "Смена уровня",
            "Аренда и долг",
            "Возвраты",
            "Перерыв",
            "Одна запись в месяц",
        ],
        strict=True,
    )
)
UNITS = {"IBM": "USD", "RUB": "₽", "personal-budget-v4": "ед.", "expenses-byn-v4": "BYN"}
HORIZONS = {"current": "Текущий", "next": "Следующий"}
KEY = ["source", "owner", "as_of", "horizon"]


def metrics(values, predicted):
    if not len(values):
        return None
    diff = predicted - values
    denom = np.abs(values).sum()
    return dict(
        mae=float(np.abs(diff).mean()),
        rmse=float(np.sqrt((diff**2).mean())),
        wape=100 * float(np.abs(diff).sum() / denom) if denom else None,
        bias=float(diff.mean()),
    )


def interval(y, lo, hi):
    if not len(y):
        return dict(n=0, hits=0, coverage=None, width=None)
    hits = int(((lo <= y) & (y <= hi)).sum())
    return dict(n=len(y), hits=hits, coverage=100 * hits / len(y), width=float((hi - lo).mean()))


def paired_ci(groups, deltas):
    unique, index = np.unique(groups, return_inverse=True)
    if len(unique) < 2:
        return None
    sums = np.bincount(index, weights=deltas)
    counts = np.bincount(index)
    take = np.random.default_rng(SEED).integers(len(unique), size=(1000, len(unique)))
    means = sums[take].sum(axis=1) / counts[take].sum(axis=1)
    return np.quantile(means, [0.025, 0.975]).tolist()


def summarize(g, bootstrap=False):
    source = g["source"][0]
    unit = 1000 if source == "personal-budget-v4" else 100
    y, base, model, lo, hi = [
        g[c].to_numpy() / unit for c in ("actual", "go", "model", "lower", "upper")
    ]
    b, m, valid_bounds = np.isfinite(base), np.isfinite(model), np.isfinite(lo)
    pair = b & m
    if not np.array_equal(valid_bounds, np.isfinite(hi)) or np.any(
        valid_bounds & (~m | (lo > model) | (hi < model) | (hi <= lo))
    ):
        raise ValueError("Invalid bounds")
    policy = np.where(m, model, base)
    owner = g["owner"].to_numpy()
    clusters = owner % 24 if source == "RUB" else owner
    diff = np.abs(model - y) - np.abs(base - y)
    return dict(
        n=len(g),
        owners=len(np.unique(owner)),
        model_n=int(m.sum()),
        go_n=int(b.sum()),
        insufficient=int((g["status"] == "INSUFFICIENT_DATA").sum()),
        rejected=int((~m).sum() - (g["status"] == "INSUFFICIENT_DATA").sum()),
        paired=int(pair.sum()),
        model_wins=int((diff[pair] < 0).sum()),
        go_wins=int((diff[pair] > 0).sum()),
        ties=int((diff[pair] == 0).sum()),
        fallback=int((b & ~m).sum()),
        missing=int((~b & ~m).sum()),
        go=metrics(y[pair], base[pair]),
        model=metrics(y[pair], model[pair]),
        model_available=metrics(y[m], model[m]),
        policy_available=metrics(y[b | m], policy[b | m]),
        go_available=metrics(y[b], base[b]),
        policy_on_go_keys=metrics(y[b], policy[b]),
        interval=interval(y[valid_bounds], lo[valid_bounds], hi[valid_bounds]),
        delta_ci=paired_ci(clusters[pair], diff[pair]) if bootstrap else None,
    )


def aggregate(df):
    if df.unique(KEY + ["history"]).height != df.height:
        raise ValueError("Duplicate observation")
    rows = []
    for (source, h), group in sorted(df.partition_by(["source", "horizon"], as_dict=True).items()):
        multi = source in ("IBM", "RUB")
        if multi:
            groups = group.partition_by("history", as_dict=True)
            sizes = [len(groups[(n,)]) for n in WINDOWS]
            if len(set(sizes)) != 1 or group.unique(KEY).height != sizes[0]:
                raise ValueError("History windows differ in users or dates")
            target = group.filter(pl.col("history") >= 60)
            keys = (
                target.group_by(KEY)
                .agg(pl.col("model").count().alias("m"), pl.col("go").count().alias("g"))
                .filter((pl.col("m") == 4) & (pl.col("g") == 4))
                .select(KEY)
            )
            common = target.join(keys, on=KEY, how="semi")
            for n in WINDOWS:
                frame = groups[n,]
                stats = summarize(frame, bootstrap=n == 365)
                if n >= 60 and len(common):
                    stats["common"] = summarize(common.filter(pl.col("history") == n))
                rows.append(dict(source=source, horizon=h, history=n, **stats))
            full = groups[365,]
        else:
            full = group
            rows.append(dict(source=source, horizon=h, history=0, **summarize(full)))
        row = rows[-1]
        row["months"] = {
            month: summarize(part)
            for (month,), part in sorted(full.partition_by("month", as_dict=True).items())
        }
        row["days"] = {
            day: summarize(part)
            for day in (1, 15, 25)
            if len(part := full.filter(pl.col("as_of").str.ends_with(f"-{day:02d}")))
        }
        if source == "RUB":
            row["scenarios"] = {
                name: summarize(part)
                for name in SCENARIOS
                if len(part := full.filter(pl.col("scenario") == name))
            }
    return rows


def fmt(x):
    return "—" if x is None else f"{x:,.2f}".replace(",", " ").replace(".", ",")


def mae(g, k):
    return fmt(g[k]["mae"] if g.get(k) else None)


def win_rate(g):
    return fmt(100 * g["model_wins"] / g["paired"] if g["paired"] else None)


def render(result):
    main = [r for r in result["rows"] if r["history"] in (0, 365)]
    out = [
        "# Проверка прогноза FinanceHelper на других данных",
        "",
        "Зафиксированы веса "
        + result["version"]
        + " и штатный расчёт Go. Обучение проходило на Сбере. В проверке использованы другие источники. Метрики относятся к итоговой сумме за весь месяц, включая факт на конец даты расчёта. Меньшее значение MAE, RMSE и WAPE означает меньшую ошибку. Пропущенные прогнозы не заменяются нулём.",
        "",
        "## Сравнение на совпадающих запросах",
        "",
        "| Данные | Месяц | Профили | Пар / запросов | MAE Go | MAE CatBoost | Изменение MAE, % | 95% интервал разницы MAE | WAPE Go / CatBoost, % | RMSE Go / CatBoost |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in main:
        b, m = r["go"], r["model"]
        pct = 100 * (m["mae"] / b["mae"] - 1) if b["mae"] else None
        bounds = " … ".join(map(fmt, r["delta_ci"])) if r["delta_ci"] else "—"
        out.append(
            f"| {r['source']} ({UNITS[r['source']]}) | {HORIZONS[r['horizon']]} | {r['owners']} | {r['paired']} / {r['n']} | {fmt(b['mae'])} | {fmt(m['mae'])} | {fmt(pct)} | {bounds} | {fmt(b['wape'])} / {fmt(m['wape'])} | {fmt(b['rmse'])} / {fmt(m['rmse'])} |"
        )
    out += [
        "",
        "## Как часто абсолютная ошибка меньше",
        "",
        "Учитываются только парные оценки. Каждая дата имеет одинаковый вес. Частота выигрыша показывает, как часто прогноз ближе к факту, а MAE учитывает ещё и величину промаха.",
        "",
        "| Данные | Месяц | Ближе CatBoost | Ближе Go | Поровну | Доля выигрышей CatBoost, % |",
        "|---|---|---:|---:|---:|---:|",
    ]
    for r in main:
        out.append(
            f"| {r['source']} | {HORIZONS[r['horizon']]} | {r['model_wins']} | {r['go_wins']} | {r['ties']} | {win_rate(r)} |"
        )
    out += [
        "",
        "## Доступность и диапазоны",
        "",
        "| Данные | Месяц | Модель | Резерв | Без оценки | Попаданий / интервалов | Покрытие, % | Средняя ширина | MAE с резервом / Go на ключах Go |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in main:
        a = r["interval"]
        out.append(
            f"| {r['source']} | {HORIZONS[r['horizon']]} | {r['model_n']} | {r['fallback']} | {r['missing']} | {a['hits']} / {a['n']} | {fmt(a['coverage'])} | {fmt(a['width'])} | {mae(r, 'policy_on_go_keys')} / {mae(r, 'go_available')} |"
        )
    out += [
        "",
        "Для IBM и RUB здесь использованы 365 дней. Для одиночных рядов взято до 365 доступных дней. Оценки без диапазона исключены из знаменателя покрытия. Целевой уровень 90% относится к исходным квантилям. При широкой полосе высокое покрытие само по себе мало говорит о полезности прогноза.",
        "",
        "## Длина истории",
        "",
        "На каждой дате обрезаны обе истории. Последние две колонки используют одни и те же запросы с доступными обеими оценками на всех окнах 60, 90, 180 и 365 дней. Для короткой истории сервис исключает весь первый месяц с положительными чистыми расходами и требует ещё 30 завершённых дней. К календарю и факту дня Go имеет доступ всегда.",
        "",
        "| Данные | Месяц | Дней | Доступность модели, % | Без оценки, % | Пар | MAE Go / модель | Покрытие, % | Общих пар | MAE Go / модель на общих парах |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in result["rows"]:
        if r["history"]:
            c = r.get("common", {})
            out.append(
                f"| {r['source']} | {HORIZONS[r['horizon']]} | {r['history']} | {fmt(100 * r['model_n'] / r['n'])} | {fmt(100 * r['missing'] / r['n'])} | {r['paired']} | {mae(r, 'go')} / {mae(r, 'model')} | {fmt(r['interval']['coverage'])} | {c.get('paired', '—')} | {mae(c, 'go')} / {mae(c, 'model')} |"
            )
    out += [
        "",
        "## Сценарии FinanceHelper в рублях",
        "",
        "| Сценарий | Месяц | Пар | MAE Go | MAE CatBoost | Ближе CatBoost, % | Попаданий / интервалов | Покрытие, % | Ширина, ₽ |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in main:
        for name, g in r.get("scenarios", {}).items():
            a = g["interval"]
            out.append(
                f"| {LABELS[name]} | {HORIZONS[r['horizon']]} | {g['paired']} | {mae(g, 'go')} | {mae(g, 'model')} | {win_rate(g)} | {a['hits']} / {a['n']} | {fmt(a['coverage'])} | {fmt(a['width'])} |"
            )
    out += [
        "",
        "## Методика",
        "",
        "- IBM TabFormer содержит синтетические операции с календарными датами. Из 182 отложенных владельцев допущены профили с годом истории и полностью наблюдаемыми месяцами в 2018–2019 годах. Неполный последний месяц исключён. Для категорий Go использована приближённая группировка MCC, включая возвраты.",
        "- RUB содержит восемь сценариев по 24 профиля с одними базовыми случайными последовательностями. Срезы приходятся на 2024 год. Известные заранее аренда и долг заданы отдельно. В расходы попадают только начисления по долгу. Пауза означает месяцы без операций в учёте.",
        "- Personal Budget и Expenses BYN представляют по одному человеку. Валюта первого ряда неизвестна. Суммы в каждом источнике посчитаны в его собственной точности. Прямого пересчёта валют нет. Категории сохранены по исходным группам. Эти истории нельзя считать репрезентативными.",
        "- Срезы 1, 15 и 25 числа при наличии полного следующего месяца. На каждый срез по два горизонта. Модель видит завершённые дни до вчера. Go учитывает факт по дату расчёта включительно и доступный календарь. Будущие факты не передаются ни одному алгоритму.",
        "- Все запросы внутри группы равновесны. WAPE равна сумме модулей ошибок, делённой на сумму модулей фактов. Разница MAE считается как CatBoost минус Go. Интервал получен на 1 000 парных повторных выборках владельцев IBM или базовых профилей RUB вместе со всеми их месяцами и сценариями. Для одиночных историй этот интервал не строится.",
        "- [Полные результаты](transfer.json) включают контрольные суммы, детализацию по датам и месяцам. [Код проверки](../finance_ml/transfer/) запускается командой `make ml-evaluate` из FHBackend. Повторный запуск на тех же данных проверяет воспроизводимость. Для подбора и новой независимой проверки нужны отдельные данные.",
        "",
    ]
    return "\n".join(out)


def run():
    manifest = json.loads((DATA / "manifest.json").read_text())
    if manifest["scores"] != digest(ROWS) or manifest["bundle"] != BUNDLE:
        raise ValueError("Stale scores")
    for path, sha in manifest["sources"].items():
        if not path.endswith("/report.py") and digest(Path(path)) != sha:
            raise ValueError(f"Stale code: {path}")
    df = pl.read_ndjson(ROWS, infer_schema_length=1000)
    if df.height != manifest["count"]:
        raise ValueError("Incomplete scores")
    result = {**manifest, "rows": aggregate(df)}
    result["sources"]["finance_ml/transfer/report.py"] = digest(Path(__file__))
    write_json(REPORTS / "transfer.json", result)
    with output_file(REPORTS / "transfer.md") as f:
        f.write_text(render(result))


if __name__ == "__main__":
    run()
