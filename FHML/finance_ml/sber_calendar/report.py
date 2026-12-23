from ..files import output_file
from .metrics import BUCKETS, METHODS
from .training import REPORT

TARGETS = {"remaining": "Остаток", "next": "Следующий", "combined": "Оба"}
DURATION = (*BUCKETS[1:], "all")
VARIANTS = {"full": "360 дней", "split": "270 дней", "calibrated": "270 дней + CQR"}


def f(x):
    return "—" if x is None else f"{x:,.2f}".replace(",", " ").replace(".", ",")


def count(n):
    return f"{n:,}".replace(",", " ")


def row(*values):
    return "| " + " | ".join(str(x) for x in values) + " |"


def table(lines, *cols):
    lines.extend(["", row(*cols), row("---", *(["---:"] * (len(cols) - 1)))])


def cells(stats):
    for d in DURATION:
        yield ("Все" if d == "all" else d), stats[d]


def point_section(lines, stats):
    lines.append("### Точечный прогноз CatBoost")
    table(
        lines,
        "Дней",
        "Клиенты",
        "Запросы",
        "MAE v1",
        "MAE v1 × h/h₁",
        "MAE v2",
        "Δ к v1 × h/h₁",
        "95% интервал для Δ",
        "WAPE v2",
    )
    for d, group in cells(stats):
        c = group["combined"]
        p = c["point"]
        paired = c["paired"]["mae_vs_scaled"]
        lines.append(
            row(
                d,
                count(c["owners"]),
                count(c["rows"]),
                *(f(p[k]["mae"]) for k in METHODS),
                f(paired["delta"]),
                "…".join(map(f, paired["ci95"])),
                f(p["v2"]["wape_pct"]) + "%",
            )
        )
    lines.extend(
        [
            "",
            "Отрицательная разница MAE означает преимущество v2. Интервал для разницы получен из 1 000 парных бутстреп-выборок клиентов. Все прогнозы одного человека остаются вместе. Сдвиг границ календаря не создаёт независимых историй.",
        ]
    )
    table(
        lines,
        "Дней",
        "Горизонт",
        "MAE v1",
        "MAE v1 × h/h₁",
        "MAE v2",
        "WAPE v1",
        "WAPE v1 × h/h₁",
        "WAPE v2",
    )
    for d, group in cells(stats):
        for kind in ("remaining", "next"):
            p = group[kind]["point"]
            lines.append(
                row(
                    d,
                    TARGETS[kind],
                    *(f(p[k]["mae"]) for k in METHODS),
                    *(f(p[k]["wape_pct"]) + "%" for k in METHODS),
                )
            )
    lines.extend(
        [
            "",
            "### Медиана MultiQuantile",
            "",
            "MAE медианы приведена для двух независимо обученных моделей. Калибровка меняет только границы.",
        ]
    )
    table(lines, "Дней", "Обучение", "v1", "v1 × h/h₁", "v2")
    for d, group in cells(stats):
        p = group["combined"]["point"]
        for fit in ("full", "split"):
            lines.append(row(d, VARIANTS[fit], *(f(p[k + "_q50_" + fit]["mae"]) for k in METHODS)))


def interval_section(lines, stats):
    lines.extend(
        [
            "",
            "### Покрытие интервалов MultiQuantile, %",
            "",
            "Модели в строках «360 дней» обучены на днях 0–359. Для сравнения до и после CQR берём отдельные веса каждой версии, обученные на днях 0–269. Для v1 сохраняются исходные поправки. Для v2 они рассчитаны на днях 270–359 по четырём группам остатка и следующему месяцу.",
        ]
    )
    for level in ("80", "90", "95"):
        lines.extend(["", f"#### Целевой уровень {level}%"])
        table(
            lines,
            "Дней",
            "Вариант",
            "v1",
            "v1 × h/h₁",
            "v2",
            "Ширина v1",
            "Ширина v1 × h/h₁",
            "Ширина v2",
        )
        for d, group in cells(stats):
            q = group["combined"]["intervals"]
            for fit, name in VARIANTS.items():
                values = [q[k + "_" + fit][level] for k in METHODS]
                lines.append(
                    row(
                        d,
                        name,
                        *(f(r["coverage_pct"]) for r in values),
                        *(f(r["mean_width"]) for r in values),
                    )
                )
    lines.extend(
        [
            "",
            "#### Горизонты при уровне 90%",
            "",
            "В таблице для каждой версии использованы одни веса до и после CQR. В столбцах IS показана средняя ширина со штрафом за выход факта за границы. Меньшее значение лучше.",
        ]
    )
    table(
        lines,
        "Дней",
        "Горизонт",
        "v1 до",
        "v1 после",
        "v1 × h/h₁ до",
        "v1 × h/h₁ после",
        "v2 до",
        "v2 после",
        "IS v2 до",
        "IS v2 после",
    )
    for d, group in cells(stats):
        for kind, title in TARGETS.items():
            q = group[kind]["intervals"]
            lines.append(
                row(
                    d,
                    title,
                    *(
                        f(q[k + "_" + fit]["90"]["coverage_pct"])
                        for k in METHODS
                        for fit in ("split", "calibrated")
                    ),
                    *(f(q["v2_" + fit]["90"]["interval_score"]) for fit in ("split", "calibrated")),
                )
            )


def render(result):
    main = result["replay"]["all"]["combined"]
    p = main["point"]
    gain = 100 * (1 - p["v2"]["mae"] / p["v1"]["mae"])
    ci = main["paired"]["mae_vs_v1"]["ci95"]

    def coverage(part, kind, variant):
        return (
            f(result[part]["all"][kind]["intervals"]["v2_" + variant]["90"]["coverage_pct"]) + "%"
        )

    def comparison(part, kind):
        return coverage(part, kind, "split") + " → " + coverage(part, kind, "calibrated")

    before, after = (main["intervals"][k]["90"] for k in ("v2_split", "v2_calibrated"))
    narrow = 100 * (1 - after["mean_width"] / before["mean_width"])
    lines = [
        "# Сбер · синтетические месяцы от 28 до 31 дня",
        "",
        f"На днях 540–729 сравнили {count(main['rows'])} прогнозов на каждую модель для {count(main['owners'])} клиентов. "
        f"Средняя MAE CatBoost составила {f(p['v1']['mae'])} у v1, {f(p['v1_scaled']['mae'])} у v1 с пересчётом и {f(p['v2']['mae'])} у v2.",
        "",
        "**Границы вывода.** Период 540–729 уже использовался в [прошлом эксперименте](sber-final.md). Здесь выполнена повторная оценка на изменённых целях. "
        "Сетки воспроизводят длину месяца, но не восстанавливают день недели, даты зарплат и праздники. Суммы и ошибки выражены в преобразованных единицах Сбера. Покрытие в приложении ещё предстоит проверить.",
        "",
        "## Что изменилось",
        "",
        f"- У v2 средняя MAE ниже на {f(gain)}% относительно исходной v1. Парный 95%-й интервал разницы v2 − v1 составляет от {f(ci[0])} до {f(ci[1])} единицы. В 28-дневных месяцах простой пересчёт v1 даёт почти тот же результат. В 31-дневных у исходной v1 ошибка немного ниже, интервал разницы включает ноль.",
        f"- Покрытие 90%-го интервала v2 до и после калибровки на валидации составило {comparison('validation', 'combined')}, на повторной проверке — {comparison('replay', 'combined')}. Результат калибровки зависит от периода.",
        f"- На днях 540–729 покрытие для остатка изменилось с {coverage('replay', 'remaining', 'split')} до {coverage('replay', 'remaining', 'calibrated')}, для полного следующего месяца — с {coverage('replay', 'next', 'split')} до {coverage('replay', 'next', 'calibrated')}. В целом ширина уменьшилась на {f(narrow)}%, но штрафная оценка интервала выросла с {f(before['interval_score'])} до {f(after['interval_score'])}.",
        "",
        "## Что сравнили",
        "",
        "- **v1** использует сохранённые веса для 30 дней. Предыдущие блоки длины 30 привязаны к началу синтетического месяца. "
        "Для остатка r из L дней округляем 30 × r / L до ближайшего целого, половины вверх, ограничивая ненулевое значение диапазоном 1–29. Для следующего месяца устанавливаем такой же пропуск и горизонт 30. "
        "Фактические суммы всегда берём за исходные целевые даты.",
        "- **v1 × h/h₁** умножает прогноз и квантили на отношение фактической длины горизонта к длине, переданной v1. Например, для полного месяца в 28 дней коэффициент равен 28/30.",
        "- **v2** получает реальные длины синтетических месяцев, день месяца и прошедшую долю. Суммы трёх предыдущих месяцев нормированы на 30 дней. Всего 29 признаков. "
        "Масштаб равен медиане трёх полных нормированных сумм или темпу последних доступных дней, максимум 90, приведённому к 30 дням. "
        "Точечный CatBoost содержит 320 деревьев, MultiQuantile — 160. Использованы семь квантилей от 0,025 до 0,975.",
        "",
        "## Как устроен эксперимент",
        "",
        "1. Цикл из трёх обычных лет и одного високосного содержит 1 461 возможную начальную позицию. Их распределили между клиентами с seed 42 независимо от расходов. Операции и порядок дней сохранены.",
        "2. Для обучения использовали две сетки со сдвигами 0 и 197 дней. Выбрали до трёх дат на сетку, месяц и тип запроса. Для калибровки и оценки взяли одну исходную сетку и все допустимые даты.",
        "3. На дату t признаки доступны по t − 1. Для остатка цель начинается с завтрашнего дня, для следующего месяца берётся он целиком. Нулевой остаток пропускается. Дата запроса и вся цель находятся внутри оцениваемого отрезка. Неполные месяцы на его границе могут дать часть дат запроса.",
        "4. В строке 28, 29, 30 или 31 указан размер **целевого месяца**. Для остатка это длина текущего месяца. Клиенты в разных строках могут различаться. Внутри одной группы все методы оцениваются на одинаковых датах и суммах при положительном масштабе и достаточной истории у обеих версий.",
        "5. Для MAE, покрытия и ширины сначала усредняем даты внутри целевого месяца, затем месяцы клиента и клиентов. Оба горизонта получают равный вес. Для WAPE делим сумму абсолютных ошибок на сумму фактов внутри горизонта и усредняем два процента. Строка «Все» рассчитана по исходным наблюдениям.",
        "",
        f"Для 360 дней обучения доступно {count(result['models']['point']['fit']['rows'])} примеров, для 270 дней — {count(result['models']['split']['fit']['rows'])}. "
        "Подробные метрики, числа доступных запросов и хеши входов сохранены в [JSON](sber-calendar.json).",
    ]
    for key, name in (
        ("replay", "Повторная проверка · дни 540–729"),
        ("validation", "Валидация · дни 360–539"),
    ):
        stats = result[key]
        a = stats["all"]
        missing = a["remaining"]["excluded"] + a["next"]["excluded"]
        lines.extend(
            [
                "",
                f"## {name}",
                "",
                f"Выбрано {count(a['remaining']['rows'])} прогнозов остатка и {count(a['next']['rows'])} прогнозов следующего месяца. Число исключённых запросов из-за короткой истории или отсутствия положительного масштаба составило {count(missing)}.",
                "",
            ]
        )
        point_section(lines, stats)
        interval_section(lines, stats)
    with output_file(REPORT.with_suffix(".md")) as tmp:
        tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
