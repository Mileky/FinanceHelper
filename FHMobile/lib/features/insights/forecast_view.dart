import '../budgets/budget_editor.dart';
import '../budgets/budget_screen.dart';
import '../planning/plan_messages.dart' show messages;
import 'insight_ui.dart';

bool _usesMinimums(Json m) => codes(m, 'warnings').any(
  (code) => const {
    'REPEATED_MONTHLY_MINIMUM',
    'DEBT_ESTIMATED_MINIMUM',
  }.contains(code),
);

String categorySources(Json category, Json month) {
  final scheduled = kopecks(category['scheduled']);
  final charges = category['code'] == 'MANDATORY_PAYMENTS'
      ? kopecks(month['charges'])
      : BigInt.zero;
  final dated = scheduled - charges;
  return [
    'Факт ${money(category, "actual")}',
    if (dated > BigInt.zero) 'В календаре ${rub(fromKopecks(dated))}',
    if (charges > BigInt.zero)
      'Обслуживание долгов по расчёту ${money(month, "charges")}',
  ].join(' · ');
}

String _expenseBasis(Json m) {
  final charges = kopecks(m['charges']);
  if (charges == BigInt.zero) return source(m['expense_source']);
  if (m['expense_source'] == 'HISTORY') {
    return 'История, календарь и начисления по долгам';
  }
  final scheduled = rows(
    m,
    'categories',
  ).fold(BigInt.zero, (sum, category) => sum + kopecks(category['scheduled']));
  return scheduled > charges
      ? 'Календарь и начисления по долгам'
      : 'Начисления по долгам';
}

class ForecastView extends StatefulWidget {
  const ForecastView(
    this.api,
    this.calendar,
    this.show, {
    this.saved,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Outlook? saved;
  final ValueChanged<int> show;
  @override
  State<ForecastView> createState() => _ForecastViewState();
}

class _ForecastViewState extends State<ForecastView> {
  int selected = 0;
  late var data = load();
  Future<(Outlook, Map<String, String>)> load() async {
    final run = widget.saved ?? await widget.api.outlook();
    final labels = <String, String>{};
    try {
      for (final c in await widget.api.categories(archived: true)) {
        labels[c.id] = c.name;
      }
    } on ApiError catch (_) {}
    return (run, labels);
  }

  void refresh() => setState(() => data = load());
  bool opening = false;
  Future<void> openBudget(Outlook run, String period) async {
    setState(() => opening = true);
    try {
      final summary = await widget.api.budget(period);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (summary.month != period) throw const ApiError('INVALID_RESPONSE');
      final result = await Navigator.push<ReviewResult>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              BudgetEditor(widget.api, summary, forecastBasis: run.basis),
        ),
      );
      if (!mounted) return;
      if (result == ReviewResult.saved || result == ReviewResult.checkHistory) {
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => BudgetScreen(
              widget.api,
              widget.calendar.today,
              initialMonth: DateTime.parse('$period-01'),
              calendar: widget.calendar,
            ),
          ),
        );
      }
      if (mounted) refresh();
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  Future<void> save() async {
    final result = await review(
      context,
      'Сохранить прогноз?',
      'Сохраним расчёт по актуальным данным. Следующие версии будут создаваться ежедневно. Счета и действующий план останутся без изменений.',
      'Сохранить',
      (key, _) async {
        await widget.api.recordOutlook(key);
      },
    );
    if (!mounted) return;
    if (result == ReviewResult.saved || result == ReviewResult.checkHistory) {
      widget.show(2);
    }
    if (result == ReviewResult.conflict) refresh();
  }

  @override
  Widget build(BuildContext context) => LoadedBody(data, refresh, (d) {
    final (run, labels) = d;
    final m = run.months[selected], categories = rows(m, 'categories');
    final budget = m['budget'] as String?;
    final total = kopecks(m['expenses']);
    final ceiling = budget == null ? null : kopecks(budget);
    final gapAmount = ceiling == null ? null : total - ceiling;
    final actual = m['actual'] as Json?;
    final known = Outlook.hasIncome(m) && Outlook.hasExpenses(m);
    final deficit = kopecks(m['closing']).isNegative;
    final current = selected == 0;
    return Body(
      children: [
        if (run.stale) ...[
          const Notice(
            'Сохранённая версия. Исходные данные или дата расчёта изменились.',
            error: false,
          ),
          gap,
        ],
        Wrap(
          spacing: 8,
          children: [
            for (final (i, month) in run.months.indexed)
              ChoiceChip(
                label: Text(monthName(month['month'])),
                selected: i == selected,
                showCheckmark: false,
                onSelected: opening
                    ? null
                    : (_) => setState(() => selected = i),
              ),
          ],
        ),
        gap,
        _Summary(m),
        if (widget.saved == null &&
            !run.stale &&
            Outlook.hasExpenses(m) &&
            total > BigInt.zero) ...[
          smallGap,
          OutlinedButton.icon(
            onPressed: opening ? null : () => openBudget(run, m['month']),
            icon: const Icon(Icons.pie_chart_outline_rounded),
            label: Text(opening ? 'Загрузка…' : 'Бюджет по прогнозу'),
          ),
        ],
        gap,
        if (!known) ...[
          Notice(
            !Outlook.hasIncome(m) && !Outlook.hasExpenses(m)
                ? 'Мало истории. Добавьте операции или предстоящие платежи в календарь. Пока показаны только известные суммы.'
                : 'Для оценки ${Outlook.hasIncome(m) ? "расходов" : "доходов"} мало данных. В расчёте остатка учтены только известные суммы.',
            error: false,
          ),
          gap,
        ],
        if (actual != null) ...[
          Panel(
            children: [
              const Text('Факт за месяц', style: section),
              smallGap,
              for (final k in ['income', 'expenses']) ...[
                Metric(k == 'income' ? 'Доходы' : 'Расходы', money(actual, k)),
                if (k == 'income'
                    ? Outlook.hasIncome(m)
                    : Outlook.hasExpenses(m))
                  Metric(
                    'Отклонение от прогноза',
                    signedDifference(actual[k], m[k]),
                  ),
              ],
            ],
          ),
          gap,
        ],
        Panel(
          children: [
            Text(
              current ? 'До конца месяца' : 'Движение денег',
              style: section,
            ),
            smallGap,
            if (current) ...[
              Metric('Уже поступило', money(m, 'actual_income')),
              Metric('Уже потрачено', money(m, 'actual_expenses')),
              const Divider(color: mist),
            ],
            Metric(
              'Ожидаемые поступления',
              Outlook.hasIncome(m)
                  ? money(m, 'remaining_income')
                  : 'Нет оценки',
              color: pine,
            ),
            if (current)
              Metric(
                'Ожидаемые расходы',
                Outlook.hasExpenses(m)
                    ? money(m, 'remaining_expenses')
                    : 'Нет оценки',
              ),
            if (m['debt'] != '0.00') ...[
              Metric(
                _usesMinimums(m) ? 'Платежи по долгам' : 'По графикам долгов',
                money(m, 'debt'),
              ),
              if (_usesMinimums(m))
                const Text(
                  'Включены расчётные минимумы без даты. В календаре видны только взносы с датой.',
                  style: hint,
                ),
              if (m['charges'] != '0.00') ...[
                Metric('Из них на обслуживание', money(m, 'charges')),
                const Text(
                  'Начисления уже входят в расходы. В остатке платёж учтён один раз.',
                  style: hint,
                ),
              ],
            ],
            const Divider(color: mist),
            Metric(
              current ? 'Свободно на дату расчёта' : 'На начало месяца',
              money(m, 'opening'),
            ),
            Metric(
              known && !Outlook.knownExpensesOnly(m)
                  ? 'Остаток к концу месяца'
                  : 'Остаток по известным суммам',
              money(m, 'closing'),
              color: deficit ? danger : pine,
            ),
            if (deficit) ...[
              smallGap,
              const Notice(
                'Риск кассового разрыва. По этому сценарию свободных денег к концу месяца не хватит.',
              ),
            ],
            if (budget != null) ...[
              const Divider(color: mist),
              Metric('Общий лимит', rub(budget)),
              if (gapAmount! > BigInt.zero)
                Metric(
                  'Сверх лимита',
                  rub(fromKopecks(gapAmount)),
                  color: danger,
                )
              else if (Outlook.hasExpenses(m))
                Metric(
                  'Запас до лимита',
                  rub(fromKopecks(-gapAmount)),
                  color: pine,
                ),
            ],
            for (final code in codes(m, 'warnings'))
              if (messages.containsKey(code))
                Text(messages[code]!, style: hint),
          ],
        ),
        gap,
        if (categories.isNotEmpty) ...[
          Panel(
            children: [
              const Text('Расходы по категориям', style: section),
              smallGap,
              Text(
                Outlook.hasExpenses(m)
                    ? 'За весь месяц, включая факт'
                    : 'Только фактические расходы',
                style: hint,
              ),
              for (final cat in categories) ...[
                gap,
                Metric(
                  labels[cat['code']] ??
                      (cat['code'] == 'MANDATORY_PAYMENTS'
                          ? 'Обязательные платежи'
                          : 'Другие расходы'),
                  money(cat, 'estimate'),
                ),
                _Bar(kopecks(cat['estimate']), total, pine),
                smallGap,
                Text(
                  categorySources(cat, m),
                  style: const TextStyle(fontSize: 12, color: muted),
                ),
              ],
            ],
          ),
          gap,
        ],
        Panel(
          children: [
            const Text('Что учтено', style: section),
            smallGap,
            Metric('Доходы', source(m['income_source'])),
            Metric('Расходы', _expenseBasis(m)),
            if (m['scheduled_income'] != '0.00')
              Metric('В календаре поступлений', money(m, 'scheduled_income')),
            smallGap,
            Text(
              'Рассчитано ${whenBuilt(run.generated, widget.calendar)}',
              style: hint,
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('История доходов и расходов'),
              children: [
                for (final o in run.history)
                  Metric(
                    monthName(o['month']),
                    '${money(o, "income")} / ${money(o, "expenses")}',
                  ),
                const Text(
                  'Суммы за месяц включают проведённые операции и ожидаемые поступления и расходы. Платежи по долгам учитываются в остатке. Из платежей по долгам к расходам относятся только проценты и комиссии.',
                  style: hint,
                ),
              ],
            ),
          ],
        ),
        gap,
        if (widget.saved == null) ...[
          if (run.available) ...[
            Primary(
              'Сохранить в историю',
              save,
              icon: Icons.bookmark_add_outlined,
            ),
            smallGap,
          ],
          OutlinedButton(
            onPressed: () => widget.show(1),
            child: const Text('Открыть рекомендации'),
          ),
        ],
      ],
    );
  });
}

class _Summary extends StatelessWidget {
  const _Summary(this.m);
  final Json m;
  @override
  Widget build(BuildContext context) {
    final range = expenseRange(m);
    const caption = TextStyle(color: Color(0xffc7e4dc), fontSize: 14);
    return Panel(
      color: const Color(0xff103f39),
      children: [
        Text(
          Outlook.chargesOnly(m)
              ? 'Только начисления по долгам'
              : Outlook.knownExpensesOnly(m)
              ? 'Известные расходы за месяц'
              : 'Расходы за месяц',
          style: caption,
        ),
        smallGap,
        Text(
          estimateValue(m, false),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 30,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (Outlook.knownExpensesOnly(m)) ...[
          smallGap,
          const Text(
            'Мало данных для прогноза. В остатке не учтены будущие покупки вне календаря.',
            style: TextStyle(color: Color(0xffffd6a8)),
          ),
        ],
        if (range != null) ...[
          gap,
          const Text('Ожидаемый диапазон', style: caption),
          smallGap,
          Text(
            range,
            style: const TextStyle(
              color: Color(0xffffd6a8),
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          smallGap,
          const Text(
            'Фактические расходы могут выйти за эти границы.',
            style: caption,
          ),
        ],
        const Divider(color: Colors.white24, height: 32),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          children: [
            const Text('Доходы за месяц', style: caption),
            Text(
              estimateValue(m, true),
              style: section.copyWith(color: const Color(0xffa3e9c2)),
            ),
          ],
        ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar(this.value, this.total, this.color);
  final BigInt value, total;
  final Color color;
  @override
  Widget build(BuildContext context) => LinearProgressIndicator(
    value: total > BigInt.zero ? (value / total).clamp(0, 1).toDouble() : 0,
    color: color,
    backgroundColor: mist,
    borderRadius: BorderRadius.circular(8),
    minHeight: 6,
  );
}

class HistoryCard extends StatelessWidget {
  const HistoryCard(this.api, this.calendar, this.run, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Outlook run;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Panel(
      children: [
        Text(whenBuilt(run.generated, calendar), style: section),
        smallGap,
        Text(run.stale ? 'Архивная версия' : 'Актуальная версия', style: hint),
        for (final m in run.months) ...[
          gap,
          Label(monthName(m['month'])),
          Metric('Доходы', estimateValue(m, true)),
          Metric('Расходы', estimateValue(m, false)),
          if (expenseRange(m) case final range?)
            Text('Ожидаемый диапазон · $range', style: hint),
          if (m['actual'] case final Json actual) ...[
            if (Outlook.hasIncome(m))
              Metric(
                'Факт минус прогноз доходов',
                signedDifference(actual['income'], m['income']),
              ),
            if (Outlook.hasExpenses(m))
              Metric(
                'Факт минус прогноз расходов',
                signedDifference(actual['expenses'], m['expenses']),
              ),
          ],
        ],
        TextButton(
          onPressed: () => openPage<void>(
            context,
            Scaffold(
              appBar: AppBar(title: const Text('Сохранённый прогноз')),
              body: ForecastView(api, calendar, (_) {}, saved: run),
            ),
          ),
          child: const Text('Детали расчёта'),
        ),
      ],
    ),
  );
}
