import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/network/calendar_models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';

String? reviewNotice(ReviewResult? result) => switch (result) {
  ReviewResult.conflict =>
    'Данные изменились. Проверьте обновлённую версию перед повтором.',
  ReviewResult.checkHistory =>
    'Нет подтверждения от сервера. Проверьте текущее состояние перед повтором.',
  _ => null,
};

String remainingLabel(Occurrence event) => switch (event.kind) {
  'GOAL' || 'SAVINGS' => 'Осталось внести',
  _ => event.income ? 'Осталось получить' : 'Осталось оплатить',
};

const sources = {
  'RECURRING': 'Регулярные',
  'DEBT': 'Долги',
  'GOAL': 'Цели',
  'SAVINGS': 'Подушка',
  'FORECAST': 'Прогноз',
};
const states = {
  'UPCOMING': 'Предстоит',
  'PARTIALLY_PAID': 'Частично',
  'PAID': 'Выполнено',
  'OVERDUE': 'Просрочено',
  'SKIPPED': 'Пропущено',
  'CANCELLED': 'Отменено',
};
const periods = {
  'ONCE': 'Однократно',
  'DAY': 'Ежедневно',
  'WEEK': 'Еженедельно',
  'MONTH': 'Ежемесячно',
  'YEAR': 'Ежегодно',
};
const ruleStates = {
  'ACTIVE': 'Активен',
  'PAUSED': 'На паузе',
  'CANCELLED': 'Отменён',
};
const amberInk = Color(0xff965306);
const blueInk = Color(0xff28589a);

String cadence(String frequency, int interval) {
  if (interval == 1) return periods[frequency]!;
  final unit = const {
    'DAY': 'дн.',
    'WEEK': 'нед.',
    'MONTH': 'мес.',
    'YEAR': 'г.',
  }[frequency];
  return 'Раз в $interval $unit';
}

DateTime nextDay(DateTime d, [int days = 1]) =>
    DateTime(d.year, d.month, d.day + days);
DateTime yearAhead(DateTime d) {
  final last = DateTime(d.year + 1, d.month + 1, 0);
  return DateTime(last.year, last.month, d.day.clamp(1, last.day));
}

String humanDate(
  DateTime day, {
  bool monthOnly = false,
  bool withYear = false,
}) {
  final value = DateFormat(
    monthOnly
        ? 'LLLL yyyy'
        : withYear
        ? 'd MMMM yyyy, EEE'
        : 'd MMMM, EEE',
    'ru',
  ).format(day);
  return value[0].toUpperCase() + value.substring(1);
}

String eventStatus(Occurrence e) => switch (e.status) {
  'PAID' =>
    e.kind != 'RECURRING'
        ? 'Выполнено'
        : e.income
        ? 'Получено'
        : 'Оплачено',
  'PARTIALLY_PAID' => e.income ? 'Получено частично' : 'Частично оплачено',
  _ => states[e.status] ?? e.status,
};

Color eventColor(Occurrence e) => switch (e.status) {
  'OVERDUE' => danger,
  'PARTIALLY_PAID' => amberInk,
  'PAID' => pine,
  'UPCOMING' => blueInk,
  _ => muted,
};

class StateLabel extends StatelessWidget {
  const StateLabel(this.label, this.color, {super.key});
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .09),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w800),
    ),
  );
}

class EventTile extends StatelessWidget {
  const EventTile(this.event, this.onTap, {super.key});
  final Occurrence event;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final e = event;
    final color = eventColor(e);
    final icon = switch (e.kind) {
      'DEBT' => Icons.credit_card_rounded,
      'SAVINGS' => Icons.shield_outlined,
      'GOAL' => Icons.flag_outlined,
      'FORECAST' => Icons.trending_up,
      _ => e.income ? Icons.south_west_rounded : Icons.north_east_rounded,
    };
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
          child: Row(
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: color.withValues(alpha: .09),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${e.kind == 'RECURRING' ? (e.income ? 'Доход' : 'Расход') : sources[e.kind]} · ${e.estimated ? 'Оценка' : 'План'}  ${rub(e.planned)}',
                      style: const TextStyle(color: muted),
                    ),
                    if (e.pending && e.paid != '0.00')
                      Text(
                        '${remainingLabel(e)} ${rub(e.remaining)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    const SizedBox(height: 8),
                    StateLabel(eventStatus(e), color),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: muted),
            ],
          ),
        ),
      ),
    );
  }
}

class PlanSummary extends StatelessWidget {
  const PlanSummary(this.event, {super.key});
  final Occurrence event;
  @override
  Widget build(BuildContext context) {
    final e = event;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 8,
            spacing: 10,
            children: [
              Text(
                localDay(e.due),
                style: const TextStyle(
                  color: muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
              StateLabel(eventStatus(e), eventColor(e)),
            ],
          ),
          const SizedBox(height: 10),
          Text(e.name, style: title),
          const SizedBox(height: 4),
          Text(
            '${e.kind == 'RECURRING' ? 'По шаблону' : sources[e.kind]} · ${e.income ? 'Доход' : 'Расход'} · ${e.zone}',
            style: const TextStyle(color: muted),
          ),
          const Divider(height: 28),
          for (final (label, value, bold) in [
            (e.estimated ? 'Ориентировочно' : 'По плану', e.planned, false),
            (e.income ? 'Получено' : 'Оплачено', e.paid, false),
            if (e.pending || e.status == 'PAID')
              (remainingLabel(e), e.remaining, true),
          ])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 10,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: bold ? ink : muted,
                      fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                    ),
                  ),
                  Text(
                    rub(value),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: bold ? pine : ink,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

Future<String?> chooseValue(
  BuildContext context,
  String title,
  Map<String, String> values, {
  String? selected,
}) {
  var query = '';
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        final items = values.entries
            .where((e) => e.value.toLowerCase().contains(query))
            .toList();
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: FractionallySizedBox(
            heightFactor: .75,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Text(title, style: section),
                ),
                if (values.length > 7)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
                    child: TextField(
                      decoration: const InputDecoration(
                        hintText: 'Поиск',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (v) =>
                          update(() => query = v.trim().toLowerCase()),
                    ),
                  ),
                Expanded(
                  child: items.isEmpty
                      ? const Center(child: Text('Нет подходящих вариантов'))
                      : ListView.builder(
                          itemCount: items.length,
                          itemBuilder: (context, index) {
                            final entry = items[index];
                            return ListTile(
                              title: Text(entry.value),
                              trailing: selected == entry.key
                                  ? const Icon(Icons.check_rounded, color: pine)
                                  : null,
                              onTap: () => Navigator.pop(context, entry.key),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
