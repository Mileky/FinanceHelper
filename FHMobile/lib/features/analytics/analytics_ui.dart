import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/network/analytics_models.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart';

export '../../core/business_calendar.dart';
export '../../core/network/api.dart';
export '../../core/network/analytics_models.dart';
export '../../core/network/errors.dart';
export '../../core/network/models.dart' hide Page;
export '../../core/ui/finance_fields.dart';
export '../../core/ui/money.dart';
export '../../core/ui/style.dart';
export '../calendar/calendar_ui.dart' show chooseValue, StateLabel;
export '../form_widgets.dart';
export '../planning/planning_ui.dart' show openPage, monthName;

const greenBar = Color(0xff14816c), apricot = Color(0xffef945a);
const orangeInk = Color(0xffa64a1a);
const detail = TextStyle(color: muted, fontSize: 13, height: 1.42);
const bold = TextStyle(fontWeight: FontWeight.w800, color: ink);

String percent(String value) => '${value.replaceAll('.', ',')} %';
String monthTitle(DateTime d) => humanDate(d, monthOnly: true);
const shorts = [
  'Янв',
  'Фев',
  'Мар',
  'Апр',
  'Май',
  'Июн',
  'Июл',
  'Авг',
  'Сен',
  'Окт',
  'Ноя',
  'Дек',
];
String shortMonth(DateTime d) => shorts[d.month - 1];
String rangeTitle(ReportQuery q) {
  if (q.length == 1) return monthTitle(q.from);
  final begin = q.from.year == q.to.year
      ? shortMonth(q.from)
      : '${shortMonth(q.from)} ${q.from.year}';
  return '$begin — ${shortMonth(q.to)} ${q.to.year}';
}

String filtersLabel(ReportQuery q) => [
  ?q.account?.label,
  if (q.category case final c?) '${c.name}${c.archived ? ' · архив' : ''}',
  if (q.necessary != null) q.necessary! ? 'Обязательные' : 'Необязательные',
].join(' · ');

class PeriodBar extends StatelessWidget {
  const PeriodBar(this.text, this.select, {this.back, this.forward, super.key});
  final String text;
  final VoidCallback select;
  final VoidCallback? back, forward;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      IconButton(
        onPressed: back,
        icon: const Icon(Icons.chevron_left_rounded),
        tooltip: 'Предыдущий период',
      ),
      Expanded(
        child: TextButton(
          onPressed: select,
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            alignment: WrapAlignment.center,
            children: [
              const Icon(Icons.calendar_today_outlined, size: 17),
              Text(text, style: bold.copyWith(fontSize: 16)),
              const Icon(Icons.keyboard_arrow_down_rounded, size: 19),
            ],
          ),
        ),
      ),
      IconButton(
        onPressed: forward,
        icon: const Icon(Icons.chevron_right_rounded),
        tooltip: 'Следующий период',
      ),
    ],
  );
}

Future<DateTime?> selectMonth(BuildContext context, DateTime initial) {
  int year = initial.year;
  return showDialog<DateTime>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: Row(
          children: [
            IconButton(
              tooltip: 'Предыдущий год',
              onPressed: year > 1 ? () => update(() => year--) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Text('$year', textAlign: TextAlign.center, style: section),
            ),
            IconButton(
              tooltip: 'Следующий год',
              onPressed: year < 9999 ? () => update(() => year++) : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Wrap(
            alignment: WrapAlignment.center,
            runSpacing: 6,
            children: [
              for (final (index, name) in shorts.indexed)
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(66, 48),
                    backgroundColor:
                        initial.year == year && initial.month == index + 1
                        ? mist
                        : null,
                  ),
                  onPressed: () =>
                      Navigator.pop(ctx, DateTime(year, index + 1)),
                  child: Text(name),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
        ],
      ),
    ),
  );
}

String sourceText(Freshness f) =>
    f.source == 'LIVE' ? 'По операциям' : 'Из сводки';
String statusText(Freshness f) => switch (f.status) {
  'FAILED' => 'Сводку не удалось обновить',
  'REFRESHING' => 'Сводка пересчитывается',
  'STALE' => 'Сводка устарела',
  _ => f.stale ? 'Сводка устарела' : 'Данные актуальны',
};

class SourceInfo extends StatelessWidget {
  const SourceInfo(this.months, {super.key});
  final List<ReportMonth> months;
  @override
  Widget build(BuildContext context) {
    final live = months.where((m) => m.freshness.source == 'LIVE').length;
    final outdated = months.where((m) => m.freshness.stale).length;
    String stamp(DateTime time) =>
        DateFormat('dd.MM.yyyy HH:mm', 'ru').format(time);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (outdated > 0)
          Text(
            'Сводка отстаёт за $outdated мес. Для этих месяцев учтены последние операции.',
            style: detail.copyWith(color: orangeInk),
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Источники данных', style: bold),
          subtitle: Text(
            months.length == 1
                ? sourceText(months.first.freshness)
                : 'По операциям · $live   Из сводки · ${months.length - live}',
            style: detail,
          ),
          children: [
            for (final m in months.reversed)
              Builder(
                builder: (_) {
                  final f = m.freshness;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${monthTitle(m.date)} · ${sourceText(f)}',
                      style: bold,
                    ),
                    subtitle: Text(
                      [
                        '${statusText(f)} · ${stamp(f.asOf)}',
                        'Версия фактов ${f.version} · Сводка ${f.projection}',
                        if (f.updated != null) 'Собрана ${stamp(f.updated!)}',
                      ].join('\n'),
                      style: detail,
                    ),
                  );
                },
              ),
          ],
        ),
      ],
    );
  }
}
