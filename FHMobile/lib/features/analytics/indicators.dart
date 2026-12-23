import 'package:material_ui/material_ui.dart';

import '../../core/network/planning_models.dart' show codes;
import '../planning/plan_breakdown.dart' show forecast;
import '../planning/plan_messages.dart' show messages, explain, projected;
import '../planning/plan_reports.dart';
import '../planning/goal_forecast.dart';
import 'analytics_ui.dart';

const _warnings = {
  ...messages,
  'NO_KNOWN_ACCOUNTS': 'Добавьте счёт для оценки финансового положения.',
  'ESTIMATED_PAYMENTS': 'Часть будущих платежей рассчитана приблизительно.',
  'NEGATIVE_ASSET_BALANCE': 'Отрицательные остатки уменьшают доступные деньги.',
  'LIMITED_HISTORY': 'За последние три месяца история расходов неполная.',
  'UNKNOWN_ESSENTIAL_SPENDING': 'Недостаточно данных об обязательных расходах.',
  'PLAN_SNAPSHOT_CHANGED': 'Данные изменились после расчёта плана. Оценки по сохранённой версии могут устареть.',
};
String _ratio(String? v, String suffix) =>
    v == null ? 'Недостаточно данных' : '${amountText(v)} $suffix';
String _riskText(String status) => switch (status) {
  'NO_GAP_IN_PLAN' => 'По плану денег хватает',
  'TIMING_GAP' => 'Разрыв к дате платежа',
  'DEFICIT' => 'Ожидается нехватка денег',
  'EXPIRED' => 'Срок плана истёк',
  'NO_APPROVED_PLAN' => 'Нет утверждённого плана',
  _ => 'Недостаточно данных',
};

class Indicators extends StatelessWidget {
  const Indicators(this.api, this.data, {super.key});
  final FinanceApi api;
  final MonthlyOverview data;

  Widget indicator(
    IconData icon,
    String name,
    String value,
    String caption,
    List<Widget> children, {
    bool warn = false,
  }) {
    final color = warn ? orangeInk : pine;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          childrenPadding: const EdgeInsets.fromLTRB(17, 0, 17, 14),
          leading: CircleAvatar(
            radius: 19,
            backgroundColor: warn ? const Color(0xffffefe3) : mist,
            foregroundColor: color,
            child: Icon(icon, size: 20),
          ),
          title: Text(name, style: bold.copyWith(fontSize: 15)),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 3),
              Text(value, style: section.copyWith(fontSize: 18, color: color)),
              const SizedBox(height: 2),
              Text(caption, style: detail),
            ],
          ),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [const Divider(), ...children],
        ),
      ),
    );
  }

  List<Widget> flows(String title, Movements amounts) => [
    smallGap,
    Text(title, style: bold),
    smallGap,
    Metric('Поступления', rub(amounts.inflow)),
    Metric('Выплаты', rub(amounts.outflow)),
    Metric('В том числе по долгам', rub(amounts.debt)),
    Metric('Чистый поток', rub(amounts.net), color: pine),
    smallGap,
  ];

  @override
  Widget build(BuildContext context) {
    final k = data,
        pos = k.position,
        b = k.burden,
        c = k.coverage,
        limit = k.budget,
        risk = k.risk;
    final date = localDay(k.asOf);
    final period = monthName(k.month.period);
    final reserve = c['reserve_enabled'] == true;
    final stale = k.warnings.contains('PLAN_SNAPSHOT_CHANGED');
    final exceeded = limit.status == 'EXCEEDED';
    final ratios = rows(risk, 'months');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Все счета · 7 показателей', style: section),
        smallGap,
        const Text('Откройте показатель, чтобы увидеть расчёт.', style: detail),
        gap,
        for (final code in k.warnings)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              _warnings[code] ?? 'Ограничение расчёта · $code',
              style: detail.copyWith(color: orangeInk),
            ),
          ),
        indicator(
          Icons.account_balance_wallet_outlined,
          'Финансовое положение',
          moneyValue(pos['net']),
          'На $date',
          [
            Metric('Деньги на счетах', rub(pos['assets'])),
            Metric('Обязательства', rub(pos['liabilities'])),
            smallGap,
            const Text(
              'Учтённые деньги за вычетом известных обязательств. Кредитный лимит не входит в активы.',
              style: detail,
            ),
          ],
        ),
        indicator(
          Icons.swap_vert_rounded,
          'Свободный денежный поток',
          rub(k.actual.net),
          'Факт · $period',
          [
            ...flows('Факт за месяц', k.actual),
            ...flows('Ожидается по календарю и условиям долгов', k.remaining),
            if (k.plan != null)
              ...flows('Остаток по плану V${risk['revision']}', k.plan!)
            else
              const Text('На этот месяц нет расчёта по плану.', style: detail),
            smallGap,
            const Text(
              'Ожидаемые выплаты включают известные минимумы без даты. План может учитывать те же суммы. Складывать их не нужно.',
              style: detail,
            ),
          ],
        ),
        indicator(
          Icons.account_balance_outlined,
          'Долговая нагрузка',
          _ratio(b['percent'], '%'),
          period,
          [
            Metric('Обязательные платежи', rub(b['obligatory'])),
            Metric('Доход для расчёта', rub(b['income'])),
            Text(switch (b['status']) {
              'UNKNOWN_OBLIGATIONS' =>
                'Неизвестны суммы обязательных платежей.',
              'NO_INCOME' => 'Нет дохода для расчёта доли.',
              _ => switch (b['income_source']) {
                'APPROVED_PLAN' => 'Доход из утверждённого плана.',
                'SCHEDULED' => 'Доход из календаря.',
                'ACTUAL_AND_SCHEDULED' => 'Полученные и ожидаемые доходы.',
                _ => 'Полученные доходы.',
              },
            }, style: detail),
            smallGap,
            const Text(
              'Личная оценка. Банки рассчитывают нагрузку по своим правилам.',
              style: detail,
            ),
          ],
        ),
        indicator(
          Icons.shield_outlined,
          'Запас устойчивости',
          _ratio(c[reserve ? 'reserve_months' : 'free_months'], 'мес.'),
          '${reserve ? 'Подушка' : 'Свободные деньги'} · $date',
          [
            Metric('Необходимые расходы в месяц', rub(c['essential_monthly'])),
            Text(
              c['basis'] == 'MANUAL'
                  ? 'Заданы вручную'
                  : 'Оценка за три завершённых месяца',
              style: detail,
            ),
            if (reserve) ...[
              Metric('В подушке', rub(c['reserve_amount'])),
              Metric('Покрытие подушкой', _ratio(c['reserve_months'], 'мес.')),
            ] else
              const Text('Подушка отключена.', style: detail),
            Metric('Свободные деньги', rub(c['free_amount'])),
            Metric(
              'Покрытие свободными деньгами',
              _ratio(c['free_months'], 'мес.'),
            ),
          ],
        ),
        indicator(
          Icons.pie_chart_outline_rounded,
          'Выполнение бюджета',
          limit.status == 'UNSET'
              ? 'Лимит не задан'
              : limit.percent == null
              ? 'Нулевой лимит'
              : percent(limit.percent!),
          '${exceeded ? 'Перерасход · ' : ''}$period',
          [
            if (k.budgetRevision != null)
              Text('Утверждённая версия V${k.budgetRevision}', style: detail),
            Metric(
              'Лимит',
              limit.limit == null ? 'Не задан' : rub(limit.limit!),
            ),
            Metric('Чистые расходы', rub(limit.actual)),
            if (exceeded)
              Metric('Перерасход', rub(k.excess), color: danger)
            else if (limit.remaining != null)
              Metric('Осталось', rub(limit.remaining!)),
          ],
          warn: exceeded,
        ),
        indicator(
          Icons.flag_outlined,
          'Финансовые цели',
          k.goals.isEmpty
              ? 'Нет целей'
              : k.goals.length == 1
              ? percent(k.goals.single['progress_percent'])
              : 'Выполнено ${k.goals.where((g) => g['missing'] == '0.00').length} из ${k.goals.length}',
          'На $date',
          [
            if (k.goals.isEmpty)
              const Text('Нет целей для оценки достижимости.', style: detail),
            for (final g in k.goals) ...[
              Text(g['name'], style: bold),
              Metric(
                g['overdue'] == true ? 'Срок прошёл' : 'Срок',
                displayDate(g['target_date']),
              ),
              Metric('Целевая сумма', rub(g['target_amount'])),
              Metric('Накоплено', rub(g['allocated'])),
              Metric('Прогресс', percent(g['progress_percent'])),
              Metric('Осталось', rub(g['missing'])),
              if (g['current_forecast'] is Json) ...[
                gap,
                GoalForecast(g),
              ] else ...[
                Metric('Нужно в месяц', rub(g['monthly_required'])),
                if (g['plan_projection'] case final Json estimate) ...[
                  Metric('Дата по плану', projected(estimate)),
                  Metric('Нехватка к сроку', rub(estimate['shortfall'])),
                ] else
                  const Text('Нет оценки срока по плану.', style: detail),
              ],
              gap,
            ],
          ],
        ),
        indicator(
          Icons.query_stats_rounded,
          'Риск дефицита',
          _riskText(risk['status']),
          risk['revision'] == null
              ? 'Оценка по плану'
              : 'План V${risk['revision']} · ${displayDate(risk['as_of'])}',
          [
            const Text(
              'Оценка зависит от допущений утверждённого плана. Для каждого месяца указаны остаток и возможный разрыв к сроку платежа.',
              style: detail,
            ),
            if (stale)
              const Text(
                'Расчёт плана мог устареть.',
                style: TextStyle(color: orangeInk),
              ),
            for (final m in ratios) ...[
              gap,
              Text(monthName(m['month']), style: bold),
              Text(forecast(m), style: detail),
              if ((m['uncertainty'] as String).startsWith('EXTRAPOLATED') &&
                  !codes(m, 'warnings').contains('EXTRAPOLATED'))
                const Text('Оценка на дальний срок.', style: detail),
              Metric('Остаток по плану', rub(m['closing'])),
              Metric('Нехватка', rub(m['deficit'])),
              Metric('Разрыв к сроку', rub(m['timing_gap'])),
              ...explain(codes(m, 'warnings')),
            ],
          ],
          warn: stale || ['TIMING_GAP', 'DEFICIT'].contains(risk['status']),
        ),
        if (risk['plan_id'] case final String id) _ComparePlan(api, id),
        gap,
        Panel(
          children: [
            const Text('Прогноз и точность', style: section),
            smallGap,
            Text(period, style: bold),
            smallGap,
            if (k.forecast['reason'] == 'NO_FORECAST')
              const Text(
                'За этот месяц нет сохранённого прогноза. Сравнить его с фактом пока нельзя.',
                style: hint,
              )
            else ...[
              if (k.forecast['status'] == 'STALE')
                const Notice(
                  'Данные изменились. Обновите расчёт в разделе «Прогноз».',
                ),
              if (k.forecast['income'] case final String income)
                Metric('Прогноз доходов', rub(income)),
              if (k.forecast['expenses'] case final String expenses)
                Metric('Прогноз расходов', rub(expenses)),
              if (expenseRange(k.forecast) case final range?)
                Text('Ожидаемый диапазон · $range', style: hint),
              if (k.forecast['income_delta'] case final String delta)
                Metric('Отклонение доходов', rub(delta)),
              if (k.forecast['expense_delta'] case final String delta)
                Metric('Отклонение расходов', rub(delta)),
              smallGap,
              Text(
                k.forecast['status'] == 'CLOSED'
                    ? 'Для закрытого месяца сравниваем факт с первым сохранённым прогнозом. Отклонение — факт минус прогноз.'
                    : 'Отклонение от факта появится после завершения месяца.',
                style: hint,
              ),
            ],
          ],
        ),
        SourceInfo([k.month]),
      ],
    );
  }
}

class _ComparePlan extends StatefulWidget {
  const _ComparePlan(this.api, this.id);
  final FinanceApi api;
  final String id;
  @override
  State<_ComparePlan> createState() => _ComparePlanState();
}

class _ComparePlanState extends State<_ComparePlan> {
  bool busy = false;
  String? error;
  Future<void> open() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final version = await widget.api.version(widget.id);
      if (mounted) {
        await openPage<void>(context, PlanReport(widget.api, version));
      }
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (error != null) Notice(error!),
      OutlinedButton.icon(
        onPressed: busy ? null : open,
        icon: const Icon(Icons.compare_arrows),
        label: const Text('Сравнить план и факт'),
      ),
    ],
  );
}
