import 'package:material_ui/material_ui.dart';

import '../../core/network/budget_models.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';

export '../../core/ui/month.dart';

bool exceedsBudget(String total, List<BudgetLimit> limits) {
  final parents = {
    for (final l in limits)
      if (l.category.userId == null) l.category.code,
  };
  final used = limits
      .where(
        (l) => l.category.userId == null || !parents.contains(l.category.code),
      )
      .fold(BigInt.zero, (sum, l) => sum + kopecks(l.amount));
  return used > kopecks(total);
}

const excessMessage =
    'Лимиты категорий превышают общий бюджет. Суммы оставлены без изменений.';

String versionSummary(BudgetVersion version) => [
  'Версия ${version.revision} · ${version.approved ? 'Утверждена' : 'Черновик'}',
  'Общий лимит  ${rub(version.total)}',
  if (version.limits.isEmpty) 'Без лимитов по категориям',
  for (final limit in version.limits)
    '${limit.category.name} · ${rub(limit.amount)}',
  if (version.exceedsTotal) excessMessage,
].join('\n');

class ProgressBlock extends StatelessWidget {
  const ProgressBlock(this.data, {super.key, this.compact = false});
  final BudgetProgress data;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (data.status) {
      'EXCEEDED' => ('Лимит превышен', danger),
      'REACHED' => ('Лимит исчерпан', const Color(0xff945008)),
      'NEAR_LIMIT' => ('Близко к лимиту', const Color(0xff945008)),
      'ZERO_LIMIT' => ('Нулевой лимит', muted),
      'UNSET' => ('Лимит не задан', muted),
      _ => ('В пределах лимита', pine),
    };
    final percent = data.percent;
    final limit = data.limit;
    final remaining = data.remaining;
    final fraction = percent == null
        ? (data.status == 'EXCEEDED' ? 1.0 : 0.0)
        : (double.parse(percent) / 100).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          limit == null
              ? 'Факт  ${rub(data.actual)}'
              : '${rub(data.actual)} из ${rub(limit)}',
          style: compact
              ? const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)
              : section,
        ),
        if (limit != null) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: fraction,
            minHeight: 9,
            color: color,
            backgroundColor: mist,
            borderRadius: BorderRadius.circular(20),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 10,
          runSpacing: 4,
          children: [
            Text(
              percent == null
                  ? label
                  : '$label · ${percent.replaceAll('.', ',')}%',
              style: TextStyle(color: color, fontWeight: FontWeight.w700),
            ),
            if (remaining != null)
              Text(
                remaining.startsWith('-')
                    ? 'Сверх лимита  ${rub(remaining.substring(1))}'
                    : 'Осталось  ${rub(remaining)}',
                style: const TextStyle(color: ink),
              ),
          ],
        ),
      ],
    );
  }
}

class VersionDetails extends StatelessWidget {
  const VersionDetails(this.version, {super.key});
  final BudgetVersion version;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(rub(version.total), style: title),
      const SizedBox(height: 8),
      if (version.limits.isEmpty)
        const Text('Без лимитов по категориям', style: TextStyle(color: muted)),
      for (final limit in version.limits)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 12,
            children: [
              Text(limit.category.name),
              Text(
                rub(limit.amount),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      if (version.exceedsTotal) ...[
        const SizedBox(height: 12),
        const Notice(excessMessage),
      ],
    ],
  );
}
