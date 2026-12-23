import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../settings/settings_ui.dart';

extension NoticePresentation on InboxItem {
  String get heading => switch (kind) {
    'REDIRECT_AVAILABLE' => 'Освободился платёж по долгу',
    'PAYMENT_DUE' => 'Платёж сегодня',
    'PAYMENT_UPCOMING' => 'Предстоящий платёж',
    'PAYMENT_OVERDUE' => 'Просроченный платёж',
    'SAVING_DUE' => 'Взнос сегодня',
    'SAVING_UPCOMING' => 'Ближайший взнос',
    'SAVING_OVERDUE' => 'Срок взноса прошёл',
    'GOAL_FUNDED' => 'Сумма цели накоплена',
    'GOAL_DELAYED' => 'Срок накопления сдвинулся',
    'GOAL_NO_CAPACITY' => 'Нет свободных денег для взносов',
    'GOAL_BACK_ON_TRACK' => 'Цель снова достижима в срок',
    'GOAL_DEADLINE_MISSED' => 'Цель отстаёт от плана',
    'GOAL_DUE' => 'Срок цели сегодня',
    'GOAL_UPCOMING' => 'Скоро срок цели',
    'GOAL_OVERDUE' => 'Срок цели прошёл',
    'ALLOCATION_REDUCED' => 'Накопления уменьшились',
    'NEAR_LIMIT' => 'Близко к лимиту',
    'REACHED' => 'Лимит исчерпан',
    'EXCEEDED' => 'Перерасход бюджета',
    'NEGATIVE_BALANCE' => 'Отрицательный остаток',
    'TIMING_GAP' => 'Кассовый разрыв',
    'DEFICIT' => 'Дефицит по плану',
    _ => category.name,
  };
  Color get accent => closed != null
      ? muted
      : kind.endsWith('_OVERDUE') ||
            category == NoticeCategory.deficit ||
            kind == 'EXCEEDED'
      ? danger
      : category == NoticeCategory.budget
      ? const Color(0xff955515)
      : category == NoticeCategory.goals
      ? const Color(0xff4659a4)
      : pine;

  IconData get symbol => switch (category) {
    NoticeCategory.payments => Icons.event_available_outlined,
    NoticeCategory.budget => Icons.pie_chart_outline_rounded,
    NoticeCategory.goals => Icons.savings_outlined,
    NoticeCategory.deficit => Icons.warning_amber_rounded,
    NoticeCategory.forecast => Icons.insights_rounded,
  };
  String get status => closed != null
      ? 'Закрыто'
      : unread
      ? 'Новое'
      : 'Прочитано';
}

String noticeTime(DateTime time, BusinessCalendar calendar) => DateFormat(
  'dd.MM.yyyy · HH:mm',
  'ru',
).format(tz.TZDateTime.from(time, calendar.zone));

class NoticeCard extends StatelessWidget {
  const NoticeCard(this.item, this.calendar, {this.open, super.key});
  final InboxItem item;
  final BusinessCalendar calendar;
  final VoidCallback? open;
  @override
  Widget build(BuildContext context) {
    final color = item.accent, detail = open == null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: color.withValues(alpha: .1),
                      child: Icon(item.symbol, size: 22, color: color),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.category.name,
                            style: TextStyle(
                              color: color,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            item.heading,
                            style: section.copyWith(fontSize: detail ? 20 : 16),
                          ),
                        ],
                      ),
                    ),
                    if (item.unread)
                      const Padding(
                        padding: EdgeInsets.only(left: 8),
                        child: Icon(
                          Icons.circle,
                          color: pine,
                          size: 10,
                          semanticLabel: 'Непрочитанное',
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 11),
                Text(
                  item.message,
                  style: TextStyle(
                    color: item.closed == null ? ink : muted,
                    height: 1.45,
                    fontSize: detail ? 16 : 14,
                  ),
                ),
                gap,
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 4,
                        children: [
                          Text(
                            noticeTime(item.created, calendar),
                            style: const TextStyle(color: muted, fontSize: 12),
                          ),
                          Text(
                            item.status,
                            style: TextStyle(
                              color: item.unread ? pine : muted,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!detail)
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: muted,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
