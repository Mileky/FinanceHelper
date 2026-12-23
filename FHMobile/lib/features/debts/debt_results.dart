part of 'debt_scenarios.dart';

const _descriptions = {
  'AVALANCHE': 'Сначала дорогие долги',
  'SNOWBALL': 'Сначала небольшие остатки',
  'PERSONALIZED': 'С учётом льгот и освобождения средств',
};

class _Results extends StatefulWidget {
  const _Results(this.api, this.calendar, this.result, this.names, this.input);
  final BusinessCalendar calendar;
  final FinanceApi api;
  final Json result;
  final Map<String, String> names;
  final Json? input;
  @override
  State<_Results> createState() => _ResultsState();
}

class _ResultsState extends State<_Results> {
  late Json current = widget.result;
  final name = TextEditingController();
  String? error;
  bool get applicable =>
      current['plan_basis'] is String &&
      current['plan_basis'] != '' &&
      current['assumptions']['as_of'] == isoDay(widget.calendar.today);

  void copy({bool recalculate = false}) =>
      Navigator.pop(context, (copy: current, recalculate: recalculate));

  Future<void> apply(String strategy) async {
    final outcome = await openDebtPage<DebtPlanOutcome>(
      context,
      DebtPlanScreen(
        widget.api,
        widget.calendar,
        DebtPlanRequest.strategy(
          current['id'],
          strategy,
          current['plan_basis'],
        ),
        widget.names,
      ),
    );
    if (mounted && outcome == DebtPlanOutcome.recalculate) {
      copy(recalculate: true);
    }
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> submit([String? strategy]) async {
    final saving = strategy == null;
    final label = name.text.trim();
    if (saving && (label.isEmpty || label.runes.length > 120)) {
      setState(() => error = 'Введите название до 120 символов.');
      return;
    }
    Json? saved;
    final result = await review(
      context,
      saving ? 'Сохранить расчёт?' : 'Сохранить стратегию?',
      '${saving ? label : strategies[strategy]}\n${saving ? 'Расчёт обновится по актуальным остаткам.' : 'Этот способ станет приоритетным для переноса платежей. Предложение плана создаётся отдельно.'} Балансы и графики не изменятся.',
      saving ? 'Сохранить' : 'Сохранить выбор',
      (key, _) async {
        saved = saving
            ? await widget.api.saveDebtScenario({
                ...widget.input!,
                'name': label,
              }, key)
            : await widget.api.acceptDebtScenario(
                current['id'] as String,
                strategy,
                key,
              );
      },
    );
    if (!mounted) return;
    setState(() {
      error = reviewNotice(result);
      if (saved != null) {
        if (!sameBasis(current, saved!)) schedule = loadSchedule(saved!);
        current = saved!;
      }
    });
  }

  late Future<Repayment?> schedule = loadSchedule(current);

  Future<Repayment?> loadSchedule(Json run) async {
    final baseline = await widget.api.simulateDebts(baselineInput(run));
    if (!sameBasis(run, baseline) ||
        ExtraMode.fromParameters(baseline['assumptions'] as Json) !=
            ExtraMode.none) {
      return null;
    }
    return optionsOf(baseline).first;
  }

  Widget summary(DebtComparison comparison) {
    final p = current['assumptions'] as Json;
    final debts = rows(current, 'debts');
    final total = debts.fold(
      BigInt.zero,
      (sum, d) => sum + kopecks(d['balance'] as String),
    );
    final mode = ExtraMode.fromParameters(p);
    final extras = {
      for (final r in comparison.options)
        r.code: r.months.first['extra'] as String,
    };
    return Panel(
      color: mist,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 10,
          children: [
            Text('На ${displayDate(p['as_of'] as String)}', style: section),
            StateLabel(periodText(p['months'] as int), pine),
          ],
        ),
        smallGap,
        Metric('Выбрано долгов', debts.length.toString()),
        Metric('Общая задолженность', rubFromKopecks(total)),
        Metric(
          p['budgets'] == null ? 'Ежемесячный бюджет' : 'Бюджет первого месяца',
          rub(budgetAt(p, 0)),
        ),
        Metric('Режим доплаты', switch (mode) {
          ExtraMode.auto => 'Автоматически',
          ExtraMode.fixed => 'Фиксированная · ${rub(p['extra'] as String)}',
          _ => mode.label,
        }),
        Metric(
          'Перенос платежей',
          p['redirect'] == true ? 'Включён' : 'Выключен',
        ),
        const Divider(color: Colors.white),
        if (extras.values.toSet().length == 1)
          Metric(
            'Досрочно в первый месяц',
            rub(extras.values.first),
            color: pine,
          )
        else ...[
          const Label('Досрочно в первый месяц'),
          for (final e in extras.entries)
            Metric(strategies[e.key]!, rub(e.value), color: pine),
        ],
      ],
    );
  }

  Widget shortage(Json row) {
    final p = current['assumptions'] as Json;
    final month = row['month'] as String;
    final index = optionsOf(current).first.months
        .indexWhere((m) => m['month'] == month);
    final budget = budgetAt(p, index);
    final protected = kopecks(budget) - kopecks(row['available'] as String);
    return Panel(
      color: const Color(0xffffefeb),
      children: [
        Text('Недостаточно средств', style: section.copyWith(color: danger)),
        Text(monthName(month), style: hint),
        smallGap,
        Metric('Ваш бюджет', rub(budget)),
        if (protected > BigInt.zero)
          Metric('Защищённые суммы', rubFromKopecks(protected)),
        Metric('Обязательные платежи', rub(row['minimum'] as String)),
        Metric('Не хватает', rub(row['shortfall'] as String), color: danger),
      ],
    );
  }

  Widget option(
    DebtComparison comparison,
    Repayment item, {
    required bool sharedDeficit,
  }) {
    final base = comparison.baseline == item;
    final result = item.data;
    final code = item.code;
    final title = base ? 'По текущему графику' : strategies[code]!;
    final selected = !base && current['accepted_strategy'] == code;
    final diff = comparison.difference(item);
    final first = item.firstExtra;
    final deficit = item.deficit;
    final best = comparison.lowest(item);
    final fastest = comparison.fastest(item);
    final recipients = first == null
        ? <Json>[]
        : rows(
            first,
            'payments',
          ).where((p) => kopecks(p['extra'] as String) > BigInt.zero).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Panel(
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(title, style: section),
              StateLabel(
                selected
                    ? 'Выбран'
                    : item.feasible
                    ? 'Выполнимо'
                    : 'Есть ограничения',
                item.feasible ? pine : danger,
              ),
            ],
          ),
          smallGap,
          Text(
            base
                ? 'Только обязательные платежи, без переноса'
                : _descriptions[code]!,
            style: hint,
          ),
          if (best || fastest) ...[
            smallGap,
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (best) const StateLabel('Минимальная переплата', pine),
                if (fastest) const StateLabel('Самое быстрое погашение', pine),
              ],
            ),
          ],
          gap,
          if (!sharedDeficit && deficit != null) ...[
            Metric(
              'Дефицит · ${monthName(deficit['month'] as String)}',
              rub(deficit['shortfall'] as String),
              color: danger,
            ),
          ],
          Metric(
            'Погашение',
            item.settled
                ? monthName(item.payoff!)
                : item.feasible
                ? 'За пределами периода'
                : 'Расчёт прерван',
          ),
          Metric(
            item.settled ? 'Переплата' : 'Переплата за период',
            rubFromKopecks(item.cost),
            color: pine,
          ),
          Metric(
            item.settled ? 'Всего выплат' : 'Выплаты за период',
            rub(result['total_paid'] as String),
          ),
          if (!item.settled)
            Metric('Остаток', rub(result['remaining'] as String)),
          if (diff != null) ...[
            const Divider(color: mist),
            Metric(
              diff.saved.isNegative ? 'Переплата больше на' : 'Экономия',
              rubFromKopecks(diff.saved.abs()),
              color: diff.saved.isNegative ? danger : pine,
            ),
            Metric(
              diff.months < 0 ? 'Увеличение срока' : 'Сокращение срока',
              periodText(diff.months.abs()),
              color: diff.months < 0 ? danger : pine,
            ),
          ] else if (!item.comparable && item.feasible)
            Text(
              item.settled
                  ? 'Недостаточно данных для сравнения полной переплаты.'
                  : 'Долги не погашены за выбранный период. Увеличьте горизонт для сравнения за весь срок.',
              style: hint,
            ),
          if (!base && recipients.isNotEmpty) ...[
            const Divider(color: mist),
            Wrap(
              spacing: 8,
              children: [
                const Text(
                  'Первая доплата',
                  style: TextStyle(fontWeight: FontWeight.w800, color: ink),
                ),
                Text(monthName(first!['month'] as String), style: hint),
              ],
            ),
            for (final p in recipients)
              Metric(
                widget.names[p['debt_id']] ?? 'Долг',
                rub(p['extra'] as String),
                color: pine,
              ),
          ] else if (!base && item.feasible)
            const Text('За период досрочных платежей нет.', style: hint),
          ...warnings(
            item.warnings.where(
              (w) =>
                  !(sharedDeficit && w == 'INSUFFICIENT_FOR_MINIMUM') &&
                  !(base && w == 'REDIRECT_AVAILABLE'),
            ),
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            title: const Text(
              'Состав выплат и допущения',
              style: TextStyle(fontSize: 14),
            ),
            children: [
              Metric('Проценты', rub(result['total_interest'] as String)),
              Metric('Комиссии', rub(result['total_fees'] as String)),
              ...calculationNotes(item.assumptions),
            ],
          ),
          TextButton.icon(
            onPressed: () =>
                openDebtPage<void>(context, _Months(title, item, widget.names)),
            icon: const Icon(Icons.calendar_month_outlined, size: 19),
            label: const Text('Помесячный расчёт'),
          ),
          if (!base && current['id'] != null && item.feasible) ...[
            if (current['accepted_strategy'] == null)
              OutlinedButton(
                onPressed: () => submit(code),
                child: const Text('Сохранить стратегию'),
              ),
            if (applicable &&
                (selected || current['accepted_strategy'] == null))
              Primary(
                'Применить стратегию',
                () => apply(code),
                key: ValueKey('apply-$code'),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Сравнение')),
    body: FutureBuilder<Repayment?>(
      future: schedule,
      builder: (context, s) {
        final loaded = s.connectionState == ConnectionState.done;
        final base = loaded ? s.data : null;
        final comparison = DebtComparison(current, base);
        final reason = comparison.explanation;
        final deficit = comparison.options.first.deficit;
        final sharedDeficit =
            deficit != null &&
            [...comparison.options, ?base].every(
              (r) =>
                  !r.feasible &&
                  r.deficit?['month'] == deficit['month'] &&
                  r.deficit?['shortfall'] == deficit['shortfall'],
            );
        return Body(
          children: [
            if (current['id'] != null) ...[
              Text(current['name'] as String, style: section),
              TextButton.icon(
                icon: const Icon(Icons.copy_rounded),
                onPressed: () => copy(),
                label: const Text('Скопировать и изменить'),
              ),
              if (applicable) ...[
                const Text(
                  'Сохраните предпочтительный способ или примените стратегию, чтобы сравнить изменения перед созданием предложения плана.',
                  style: hint,
                ),
                gap,
              ],
            ],
            summary(comparison),
            if (current['plan_resource'] case final Json resource)
              _PlanResource(resource),
            gap,
            if (sharedDeficit) ...[shortage(deficit), gap],
            if (reason != null) ...[Notice(reason, error: false), gap],
            if (!loaded) ...[
              const Text('Считаем выплаты по текущему графику…', style: hint),
              smallGap,
              const LinearProgressIndicator(),
              gap,
            ] else if (s.hasError) ...[
              Notice(
                'Не удалось получить текущий график. Сравнение экономии недоступно.',
                retry: () => setState(() {
                  schedule = loadSchedule(current);
                }),
              ),
              gap,
            ] else if (base == null) ...[
              const Notice(
                'Данные долгов или версия расчёта изменились. Для сравнения с графиком выполните новый расчёт.',
                error: false,
              ),
              gap,
            ] else ...[
              if (!base.comparable && !sharedDeficit) ...[
                const Notice(
                  'По текущему графику нет сопоставимого расчёта за весь срок. Экономия и сокращение срока не показаны.',
                  error: false,
                ),
                gap,
              ],
              option(comparison, base, sharedDeficit: sharedDeficit),
            ],
            if (current['id'] != null && !applicable) ...[
              const Notice(
                'Для применения нужен новый расчёт на сегодня. Сохранённые результаты доступны для сравнения.',
                error: false,
              ),
              TextButton(
                onPressed: () => copy(recalculate: true),
                child: const Text('Пересчитать на сегодня'),
              ),
            ],
            for (final item in comparison.options)
              option(comparison, item, sharedDeficit: sharedDeficit),
            if (current['id'] == null && widget.input != null) ...[
              const Text(
                'Сначала сохраните расчёт. Затем выберите стратегию для переноса платежей или создайте предложение финансового плана.',
                style: hint,
              ),
              gap,
              DebtText('Название расчёта', name),
              gap,
              Primary('Сохранить расчёт', submit),
            ],
            if (error != null) Notice(error!),
          ],
        );
      },
    ),
  );
}

class _Months extends StatelessWidget {
  const _Months(this.title, this.result, this.names);
  final String title;
  final Repayment result;
  final Map<String, String> names;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: ListView.builder(
      padding: const EdgeInsets.all(18),
      itemCount: result.months.length,
      itemBuilder: (context, index) {
        final row = result.months[index];
        return ExpansionTile(
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: Text(monthName(row['month'] as String)),
          subtitle: Text('Доплата  ${rub(row['extra'] as String)}'),
          children: [
            Metric('Доступно', rub(row['available'] as String)),
            Metric('Минимум', rub(row['minimum'] as String)),
            Metric(
              'Дефицит',
              rub(row['shortfall'] as String),
              color: kopecks(row['shortfall'] as String) > BigInt.zero
                  ? danger
                  : ink,
            ),
            for (final p in rows(row, 'payments')) ...[
              gap,
              Text(names[p['debt_id']] ?? 'Долг', style: section),
              Metric('Минимум', rub(p['minimum'] as String)),
              Metric('Доплата', rub(p['extra'] as String)),
              Metric('Остаток', rub(p['balance'] as String)),
            ],
            gap,
          ],
        );
      },
    ),
  );
}
