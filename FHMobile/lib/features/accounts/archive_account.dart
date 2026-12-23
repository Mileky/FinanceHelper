import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/archive_details.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../calendar/occurrence_screen.dart';
import '../calendar/rule_editor.dart';
import '../debts/debt_screen.dart';
import '../form_widgets.dart';
import '../imports/batch_screen.dart';
import '../planning/fund_screen.dart';

enum _ArchiveChoice { keep, recheck }

Future<ReviewResult> reviewArchive(
  BuildContext context,
  FinanceApi api,
  Account account,
  BusinessCalendar calendar,
) async {
  ArchiveDetails? snapshot;
  while (true) {
    if (!context.mounted) return ReviewResult.cancelled;
    final version = snapshot?.version;
    ArchiveDetails? next;
    final result = await review(
      context,
      version == null
          ? 'Убрать счёт в архив?'
          : 'Оставить привязки и архивировать?',
      [
        '«${account.name}» · ${rub(account.balance)}',
        if (version != null)
          'Привязки останутся на этом счёте. Для будущих платежей выберите другой счёт.'
        else if (snapshot != null)
          'Активных привязок больше нет. Подтвердите архивирование ещё раз.',
        'История сохранится. Счёт станет недоступен для новых операций.',
      ].join('\n\n'),
      version == null ? 'В архив' : 'В архив с привязками',
      (key, confirmation) => api.archive(
        account,
        key,
        linksVersion: version,
        confirmation: confirmation,
      ),
      accounts: {account.id: account.name},
      handleConflict: (error) {
        if (error.code != 'FINANCE_ARCHIVE_CONFIRMATION_REQUIRED' &&
            error.code != 'FINANCE_CONFLICT') {
          return false;
        }
        final details = ArchiveDetails.parse(error.details);
        if (details == null ||
            (error.code == 'FINANCE_CONFLICT' && details.balance == '0.00')) {
          return false;
        }
        next = details;
        return true;
      },
    );
    final details = next;
    if (details == null || !context.mounted) return result;
    if (details.groups.isNotEmpty || details.balance != '0.00') {
      final choice = await Navigator.push<_ArchiveChoice>(
        context,
        MaterialPageRoute(
          builder: (_) => ArchiveLinksScreen(
            api,
            calendar,
            account,
            details,
            changed: snapshot != null,
          ),
        ),
      );
      if (choice == null || details.balance != '0.00') {
        return ReviewResult.cancelled;
      }
      if (choice == _ArchiveChoice.recheck) {
        snapshot = null;
        continue;
      }
    }
    snapshot = details;
  }
}

class ArchiveLinksScreen extends StatefulWidget {
  const ArchiveLinksScreen(
    this.api,
    this.calendar,
    this.account,
    this.details, {
    this.changed = false,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Account account;
  final ArchiveDetails details;
  final bool changed;

  @override
  State<ArchiveLinksScreen> createState() => _ArchiveLinksScreenState();
}

class _ArchiveLinksScreenState extends State<ArchiveLinksScreen> {
  FinanceApi get api => widget.api;
  BusinessCalendar get calendar => widget.calendar;
  final names = <String, Future<String>>{};
  bool opening = false;
  bool visited = false;

  Future<String> label(LinkKind kind, String id) async {
    switch (kind) {
      case LinkKind.recurrence:
        return (await api.recurrence(id)).name;
      case LinkKind.occurrence:
        final event = await api.occurrence(id);
        return '${event.name} · ${localDay(event.due)}';
      case LinkKind.debt:
        return (await api.debt(id)).name;
      case LinkKind.goal:
        return (await api.goal(id)).name;
      case LinkKind.reserve:
        final fund = await api.reserve();
        final allocation = fund.allocations
            .where((a) => a.id == id)
            .firstOrNull;
        return allocation == null
            ? fund.name
            : 'Отложено ${rub(allocation.amount)}';
      case LinkKind.batch:
        return (await api.batch(id)).name;
    }
  }

  Future<void> open(LinkKind kind, String id) async {
    if (opening) return;
    setState(() => opening = true);
    try {
      final screen = switch (kind) {
        LinkKind.recurrence => RuleEditor(
          api,
          calendar,
          await api.calendarCatalog(),
          rule: await api.recurrence(id),
        ),
        LinkKind.occurrence => OccurrenceScreen(api, calendar, id),
        LinkKind.debt => DebtScreen(api, calendar, id),
        LinkKind.goal => FundScreen(api, calendar, goalId: id),
        LinkKind.reserve => FundScreen(api, calendar, allocationId: id),
        LinkKind.batch => BatchScreen(api, calendar, id),
      };
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => screen),
      );
      visited = true;
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  Widget link(LinkKind kind, String id) => Builder(
    builder: (_) => FutureBuilder<String>(
      future: names.putIfAbsent('${kind.code}/$id', () => label(kind, id)),
      builder: (_, state) => Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        child: ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          onTap: opening ? null : () => open(kind, id),
          title: Text(state.data ?? 'Запись №${id.split('-').first}'),
          subtitle: state.hasError
              ? const Text('Не удалось загрузить название')
              : null,
          trailing: const Icon(Icons.chevron_right_rounded, color: pine),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final details = widget.details;
    final blocked = details.balance != '0.00';
    return Scaffold(
      appBar: AppBar(title: const Text('Привязки счёта')),
      body: Body(
        children: [
          Panel(
            children: [
              Text(widget.account.name, style: section),
              smallGap,
              Metric('Остаток', rub(details.balance)),
            ],
          ),
          gap,
          if (widget.changed) ...[
            const Notice('Привязки изменились. Проверьте обновлённый список.'),
            gap,
          ],
          if (blocked)
            const Notice('Архивирование доступно только при нулевом остатке.')
          else
            const Text(
              'Откройте запись, чтобы сменить счёт, или оставьте привязки. Для новых операций понадобится другой счёт.',
            ),
          if (opening) const LinearProgressIndicator(),
          for (final group in details.groups.entries) ...[
            const SizedBox(height: 22),
            Label('${group.key.label} · ${group.value.length}'),
            for (final id in group.value) ...[link(group.key, id), smallGap],
          ],
          const SizedBox(height: 22),
          if (!blocked)
            Primary(
              visited ? 'Продолжить архивирование' : 'Оставить привязки',
              opening
                  ? null
                  : () => Navigator.pop(
                      context,
                      visited ? _ArchiveChoice.recheck : _ArchiveChoice.keep,
                    ),
            ),
          TextButton(
            onPressed: opening ? null : () => Navigator.pop(context),
            child: const Text('Вернуться к счёту'),
          ),
        ],
      ),
    );
  }
}
