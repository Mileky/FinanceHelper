import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../debts/debt_payment.dart';
import '../debts/debt_screen.dart';
import '../history/operation_tile.dart';
import '../planning/fund_screen.dart';
import 'calendar_ui.dart';
import 'payment_screen.dart';

typedef _Detail = ({Occurrence event, CalendarCatalog catalog});

class OccurrenceScreen extends StatefulWidget {
  const OccurrenceScreen(
    this.api,
    this.calendar,
    this.id, {
    this.onChanged,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String id;
  final VoidCallback? onChanged;
  @override
  State<OccurrenceScreen> createState() => _OccurrenceScreenState();
}

class _OccurrenceScreenState extends State<OccurrenceScreen> {
  late Future<_Detail> data = load();
  String? notice;

  Future<_Detail> load() async {
    final event = await widget.api.occurrence(widget.id);
    return (event: event, catalog: await widget.api.calendarCatalog());
  }

  void reload([ReviewResult? result]) {
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result != null) widget.onChanged?.call();
    setState(() {
      notice = reviewNotice(result);
      data = load();
    });
  }

  Future<void> payment(_Detail detail, {bool match = false}) async {
    Operation? existing;
    if (match) {
      existing = await Navigator.push<Operation>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              OperationPicker(widget.api, detail.event, detail.catalog),
        ),
      );
      if (!mounted || existing == null) return;
    }
    final result = await Navigator.push<ReviewResult>(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentScreen(
          widget.api,
          widget.calendar,
          detail.event,
          detail.catalog,
          existing: existing,
        ),
      ),
    );
    if (result != null) reload(result);
  }

  Future<void> skip(Occurrence event) async {
    final result = await review(
      context,
      'Пропустить событие?',
      '${event.name} · ${localDay(event.due)}\n\nПлатёж за эту дату больше не потребуется. Расписание и баланс сохранятся.',
      'Пропустить',
      (key, _) async {
        await widget.api.skipOccurrence(event, key);
      },
    );
    reload(result);
  }

  Future<void> unlink(Occurrence event, Operation op) async {
    final result = await review(
      context,
      'Снять привязку?',
      '${event.name}\n${localDay(op.date)} · ${rub(op.amount)}\n\nОперация останется в истории. Баланс счёта сохранится. Календарь пересчитает остаток по действующему расписанию.',
      'Отвязать',
      (key, _) async {
        await widget.api.unmatchOccurrence(event, op.id, key);
      },
    );
    reload(result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Событие'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: FutureBuilder(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          final error = snapshot.error as ApiError;
          if (error.status == 404 || error.code == 'NOT_FOUND') {
            return Body(
              children: [
                const Notice(
                  'Этого события больше нет в расписании. Вернитесь к списку, чтобы увидеть актуальные данные.',
                  error: false,
                ),
                Primary('Вернуться', () => Navigator.pop(context)),
              ],
            );
          }
          return Body(children: [Notice(error.message, retry: reload)]);
        }
        final detail = snapshot.requireData;
        final e = detail.event;
        final today = widget.calendar.today;
        final currentMonth =
            e.due.year == today.year && e.due.month == today.month;
        final account = detail.catalog.accounts[e.accountId],
            category = detail.catalog.categories[e.categoryId];
        return Body(
          children: [
            if (notice != null) Notice(notice!),
            PlanSummary(e),
            if (account != null || category != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  [?account?.name, ?category?.name].join(' · '),
                  style: const TextStyle(
                    color: muted,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            const SizedBox(height: 18),
            if (e.kind == 'DEBT' && e.debtId != null) ...[
              if (e.pending && e.installmentId != null)
                Primary('Подтвердить платёж', () async {
                  final result = await Navigator.push<ReviewResult>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => DebtPaymentScreen(
                        widget.api,
                        widget.calendar,
                        e.debtId!,
                        installmentId: e.installmentId,
                        remaining: e.remaining,
                      ),
                    ),
                  );
                  if (result != null) reload(result);
                }),
              TextButton.icon(
                icon: const Icon(Icons.account_balance_outlined),
                label: const Text('Карточка долга'),
                onPressed: () async {
                  await Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          DebtScreen(widget.api, widget.calendar, e.debtId!),
                    ),
                  );
                  if (mounted) reload();
                },
              ),
            ] else if (e.kind == 'SAVINGS' ||
                e.kind == 'GOAL' && e.goalId != null) ...[
              Text(
                currentMonth
                    ? 'Взнос учитывается при закреплении денег на счёте.'
                    : 'Закрепление денег сейчас учитывается в текущем месяце. Взнос за другой месяц останется без изменений.',
                style: TextStyle(color: muted),
              ),
              Primary(
                e.kind == 'GOAL' ? 'Открыть цель' : 'Открыть подушку',
                () async {
                  await Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => FundScreen(
                        widget.api,
                        widget.calendar,
                        goalId: e.goalId,
                        planned: currentMonth && e.pending ? e.remaining : null,
                        onChanged: widget.onChanged,
                      ),
                    ),
                  );
                  if (mounted) reload();
                },
              ),
            ] else if (e.kind != 'RECURRING')
              Notice(switch (e.kind) {
                'DEBT' => 'Платёж учитывается в графике долга. Его нужно провести через операции по долгу.',
                'GOAL' || 'SAVINGS' =>
                  'Прогресс обновляется по фактическим взносам в накопления.',
                _ => 'Событие из прогноза не создаёт операцию по счёту.',
              }, error: false),
            if (e.canPay) ...[
              Text(
                e.income
                    ? 'Для нового поступления запишите доход. Если он уже в истории, привяжите его.'
                    : 'Для нового платежа запишите расход. Если он уже в истории, привяжите его.',
                style: const TextStyle(color: muted),
              ),
              const SizedBox(height: 14),
              Primary(
                e.income ? 'Подтвердить доход' : 'Подтвердить оплату',
                () => payment(detail),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => payment(detail, match: true),
                icon: const Icon(Icons.link_rounded),
                label: const Text('Привязать операцию'),
              ),
              if (e.canSkip)
                TextButton(
                  onPressed: () => skip(e),
                  child: const Text('Пропустить событие'),
                ),
            ],
            if (e.matches.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text('Связанные операции', style: section),
              for (final m in e.matches) ...[
                const SizedBox(height: 10),
                _LinkedOperation(
                  widget.api,
                  m,
                  detail.catalog,
                  e.kind == 'RECURRING' ? (op) => unlink(e, op) : null,
                  key: ValueKey((m.id, e.revision)),
                ),
              ],
            ],
          ],
        );
      },
    ),
  );
}

class _LinkedOperation extends StatefulWidget {
  const _LinkedOperation(
    this.api,
    this.link,
    this.catalog,
    this.detach, {
    super.key,
  });
  final FinanceApi api;
  final PaymentLink link;
  final CalendarCatalog catalog;
  final ValueChanged<Operation>? detach;
  @override
  State<_LinkedOperation> createState() => _LinkedOperationState();
}

class _LinkedOperationState extends State<_LinkedOperation> {
  Future<Operation>? operation;
  void load() => setState(() {
    operation = widget.api.operation(widget.link.id);
  });

  @override
  Widget build(BuildContext context) => Panel(
    children: [
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        shape: const Border(),
        collapsedShape: const Border(),
        title: Text(rub(widget.link.amount), style: section),
        leading: const Icon(Icons.receipt_long_outlined, color: pine),
        onExpansionChanged: (expanded) {
          if (expanded && operation == null) load();
        },
        children: [
          FutureBuilder(
            future: operation,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Notice(
                  (snapshot.error as ApiError).message,
                  retry: load,
                );
              }
              if (!snapshot.hasData) return const LinearProgressIndicator();
              final op = snapshot.requireData;
              return Column(
                children: [
                  OperationTile(
                    op,
                    accounts: widget.catalog.accounts,
                    onTap: null,
                  ),
                  if (widget.detach != null)
                    TextButton.icon(
                      onPressed: () => widget.detach!(op),
                      icon: const Icon(Icons.link_off_rounded),
                      label: const Text('Снять привязку'),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    ],
  );
}
