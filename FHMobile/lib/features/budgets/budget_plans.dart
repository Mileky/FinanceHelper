import 'package:material_ui/material_ui.dart';

import '../../core/network/budget_models.dart';
import '../../core/network/errors.dart';
import '../planning/plan_reports.dart';
import '../planning/plan_screen.dart';
import '../planning/planning_ui.dart';

class BudgetPlans extends StatelessWidget {
  const BudgetPlans(this.api, this.calendar, this.receipt, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final BudgetVersion receipt;

  @override
  Widget build(BuildContext context) {
    final results = receipt.recalculations;
    final failed = results.where((r) => r.proposalId == null).length;
    return Panel(
      color: mist,
      children: [
        const Text('Пересчёт планов', style: section),
        Text('Бюджет · версия ${receipt.revision}', style: hint),
        smallGap,
        Metric('Новые предложения', '${results.length - failed}', color: pine),
        if (failed > 0) Metric('Требуют проверки', '$failed', color: danger),
        smallGap,
        const Text(
          'Действующий план и календарь сохраняются до отдельного утверждения. Предложения доступны в истории планов.',
          style: hint,
        ),
        gap,
        OutlinedButton.icon(
          onPressed: () => openPage<void>(
            context,
            Scaffold(
              appBar: AppBar(title: const Text('Пересчёт планов')),
              body: Body(
                children: [
                  for (final (i, result) in results.indexed) ...[
                    _Variant(api, calendar, result, i + 1),
                    gap,
                  ],
                ],
              ),
            ),
          ),
          icon: const Icon(Icons.compare_arrows_rounded),
          label: const Text('Проверить варианты'),
        ),
      ],
    );
  }
}

class _Variant extends StatefulWidget {
  const _Variant(this.api, this.calendar, this.item, this.number);
  final FinanceApi api;
  final BusinessCalendar calendar;
  final BudgetRecalculation item;
  final int number;
  @override
  State<_Variant> createState() => _VariantState();
}

class _VariantState extends State<_Variant> {
  late var data = load();
  Future<PlanVersion> load() {
    final item = widget.item;
    return item.proposalId == null
        ? widget.api.planSource(item.sourceId)
        : widget.api.version(item.proposalId!);
  }

  void reload() => setState(() => data = load());

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final failed = item.proposalId == null;
    return Panel(
      children: [
        StateLabel(
          failed ? 'Нужна проверка' : 'Новое предложение',
          failed ? danger : pine,
        ),
        smallGap,
        if (failed) ...[
          Text(switch (item.reason) {
            'SOURCE_CHANGED' => 'Исходные данные изменились. Обновите привязки и повторите расчёт.',
            'INVALID_ASSUMPTIONS' => 'Прежние параметры больше не подходят. Проверьте лимиты и категории.',
            'AMOUNT_OUT_OF_RANGE' => 'Сумма вышла за допустимый диапазон. Проверьте значения по месяцам.',
            _ =>
              'Не удалось пересчитать вариант. Проверьте исходные параметры.',
          }),
          gap,
        ],
        FutureBuilder(
          future: data,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Notice(
                'Вариант ${widget.number}. ${(snapshot.error as ApiError).message}',
                retry: reload,
              );
            }
            if (snapshot.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            final v = snapshot.requireData;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(v.name, style: section),
                Text(
                  '${versionLabel(v)} · ${stamp(v, widget.calendar)}',
                  style: hint,
                ),
                smallGap,
                Metric('Свободно к концу плана', rub(v.closing)),
                if (v.deficit != '0.00')
                  Metric('Пиковый дефицит', rub(v.deficit), color: danger),
                if (v.stale)
                  const Text(
                    'Вариант устарел. Перед утверждением нужен новый расчёт.',
                    style: hint,
                  ),
                gap,
                if (!failed)
                  OutlinedButton(
                    onPressed: () => openPage<void>(
                      context,
                      PlanReport.fromSource(widget.api, v, item.sourceId),
                    ),
                    child: const Text('Сравнить с исходным'),
                  ),
                TextButton(
                  onPressed: () async {
                    await openPage<void>(
                      context,
                      PlanScreen(widget.api, widget.calendar, v),
                    );
                    if (mounted) reload();
                  },
                  child: Text(
                    failed ? 'Открыть исходный вариант' : 'Открыть предложение',
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}
