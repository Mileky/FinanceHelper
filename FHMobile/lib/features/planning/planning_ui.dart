import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/models.dart';
import '../../core/network/planning_models.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../form_widgets.dart';

export '../../core/business_calendar.dart';
export '../../core/network/api.dart';
export '../../core/network/models.dart' hide Page;
export '../../core/network/planning_models.dart';
export '../../core/ui/command.dart';
export '../../core/ui/finance_fields.dart';
export '../../core/ui/money.dart';
export '../../core/ui/month.dart';
export '../../core/ui/style.dart';
export '../calendar/calendar_ui.dart'
    show StateLabel, reviewNotice, chooseValue;
export '../form_widgets.dart';

String money(Json row, String key) => rub(row[key] as String);
String subject(Json row) =>
    (row['user_category_id'] ?? row['system_code']) as String;
String planStatus(PlanVersion plan) => plan.id == null
    ? 'Расчёт'
    : switch (plan.status) {
        'PROPOSED' => 'Предложение',
        'CANCELLED' => 'Отменено',
        'APPROVED' => 'Утверждён',
        'SUPERSEDED' => 'Предыдущий',
        'DRAFT' => 'Черновик',
        _ => 'Сценарий',
      };
String versionLabel(PlanVersion v) => v.id == null || v.status == 'SCENARIO'
    ? planStatus(v)
    : '${planStatus(v)} · V${v.revision}';
String stamp(PlanVersion v, BusinessCalendar calendar) {
  final time = calendar.dayAt(v.created);
  return '${localDay(time)} · ${v.horizon} мес.';
}

Future<T?> openPage<T>(BuildContext context, Widget screen) =>
    Navigator.push<T>(context, MaterialPageRoute(builder: (_) => screen));

class PriorityField extends StatelessWidget {
  const PriorityField(this.controller, {super.key});
  final TextEditingController controller;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Label('Приоритет от 1 до 100'),
      TextFormField(
        controller: controller,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(helperText: '1 — самый высокий'),
        validator: (v) {
          final p = int.tryParse(v!.trim());
          return p == null || p < 1 || p > 100
              ? 'Введите число от 1 до 100'
              : null;
        },
      ),
    ],
  );
}

class PlanHero extends StatelessWidget {
  const PlanHero(
    this.label,
    this.amount,
    this.caption, {
    this.alert = false,
    super.key,
  });
  final String label, amount, caption;
  final bool alert;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      gradient: LinearGradient(
        colors: alert
            ? const [Color(0xff873629), Color(0xffa4472f)]
            : const [Color(0xff103f3b), pine],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
      borderRadius: BorderRadius.circular(22),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
          ),
        ),
        smallGap,
        Text(
          rub(amount),
          style: title.copyWith(color: Colors.white, fontSize: 30),
        ),
        smallGap,
        Text(caption, style: const TextStyle(color: Colors.white)),
      ],
    ),
  );
}

class TargetProgress extends StatelessWidget {
  const TargetProgress(this.fund, {super.key});
  final Fund fund;
  @override
  Widget build(BuildContext context) {
    final total = kopecks(fund.target), current = kopecks(fund.allocated);
    final progressPercent = switch (fund) {
      Goal(:final progress) => total > BigInt.zero ? progress : null,
      Reserve() => percentageOf(current, total),
    };
    final ratio = total == BigInt.zero
        ? 0.0
        : (current / total).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            Text(rub(fund.allocated), style: section),
            if (total > BigInt.zero)
              Text('из ${rub(fund.target)}', style: hint),
          ],
        ),
        const SizedBox(height: 10),
        LinearProgressIndicator(
          value: ratio,
          minHeight: 8,
          borderRadius: BorderRadius.circular(9),
          backgroundColor: mist,
          color: pine,
        ),
        smallGap,
        if (progressPercent != null)
          Metric(
            'Осталось ${rub(fund.missing)}',
            '${amountText(progressPercent)} %',
            color: pine,
          )
        else
          const Text('Задайте расходы за месяц или свою сумму.', style: hint),
      ],
    );
  }
}
