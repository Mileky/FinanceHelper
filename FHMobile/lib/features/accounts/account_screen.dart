import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart' show reviewNotice;
import '../history/history_screen.dart';
import '../history/operation_tile.dart';
import '../operations/new_operation.dart';
import 'account_editor.dart';
import 'archive_account.dart';
import 'balance_screen.dart';
import 'reconcile_screen.dart';
import 'movements_screen.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen(this.api, this.account, this.calendar, {super.key});
  final FinanceApi api;
  final Account account;
  final BusinessCalendar calendar;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  late Account account = widget.account;
  bool busy = false;
  String? error;

  Future<void> refresh() async {
    setState(() {
      error = null;
      busy = true;
    });
    try {
      account = await widget.api.account(account.id);
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> enter(String kind, [Operation? operation]) async {
    final message = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (context) => NewOperation(
          widget.api,
          account,
          calendar: widget.calendar,
          kind: kind,
          operationId: operation?.id,
        ),
      ),
    );
    if (!mounted) return;
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
    await refresh();
  }

  void notify(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  Future<void> edit() async {
    final result = await Navigator.push<ReviewResult>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            AccountEditor(widget.api, widget.calendar, account: account),
      ),
    );
    if (!mounted || result == null) return;
    notify(reviewNotice(result) ?? 'Счёт обновлён');
    await refresh();
  }

  Future<void> reconcile() async {
    final result = await Navigator.push<ReconcileResult>(
      context,
      MaterialPageRoute(
        builder: (_) => ReconcileScreen(widget.api, account, widget.calendar),
      ),
    );
    if (!mounted || result == null) return;
    final receipt = result.receipt;
    if (receipt == null) {
      notify(reviewNotice(result.status) ?? 'Проверьте текущий остаток.');
      await refresh();
      return;
    }
    setState(() => account = receipt.account);
    notify(
      receipt.delta == '0.00'
          ? 'Остатки совпадают. Операция не создана.'
          : 'Корректировка ${signedAmount(receipt.delta)} сохранена',
    );
  }

  Future<void> archive() async {
    final result = await reviewArchive(
      context,
      widget.api,
      account,
      widget.calendar,
    );
    if (!mounted) return;
    if (result == ReviewResult.saved) {
      notify('Счёт в архиве. История сохранена.');
      Navigator.pop(context);
      return;
    }
    final warning = reviewNotice(result);
    if (warning != null) notify(warning);
    await refresh();
  }

  @override
  Widget build(BuildContext context) {
    final a = account;
    final active = !a.archived && error == null;
    final started = !a.openingDate.isAfter(widget.calendar.today);
    return Scaffold(
      appBar: AppBar(
        title: Text(a.name),
        actions: [
          if (active)
            IconButton(
              tooltip: 'Редактировать счёт',
              icon: const Icon(Icons.edit_outlined),
              onPressed: busy ? null : edit,
            ),
          IconButton(
            onPressed: busy ? null : refresh,
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Body(
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Notice('Остаток мог измениться. $error', retry: refresh),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(22),
            ),
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${a.kind.label}${a.archived ? ' · В архиве' : ''}',
                  style: const TextStyle(color: muted),
                ),
                const SizedBox(height: 8),
                Text(rub(a.balance), style: title),
                if (a.negative) const Notice('Отрицательный остаток'),
                const SizedBox(height: 22),
                Text('Свободно  ${rub(a.available)}'),
                Text('Отложено  ${rub(a.reserved)}'),
                const Divider(height: 28),
                Text(
                  'На ${localDay(a.openingDate)}  ·  ${rub(a.openingBalance)}',
                  style: const TextStyle(color: muted),
                ),
              ],
            ),
          ),
          if (!started)
            const Notice('Операции доступны с даты начала учёта.')
          else if (active) ...[
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth <
                    18 * MediaQuery.textScalerOf(context).scale(14);
                final actions = [
                  for (final (kind, icon) in const [
                    ('EXPENSE', Icons.remove_rounded),
                    ('INCOME', Icons.add_rounded),
                    ('TRANSFER', Icons.swap_horiz_rounded),
                  ])
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: kind == 'EXPENSE'
                            ? pine
                            : const Color(0xffd7ece6),
                        foregroundColor: kind == 'EXPENSE'
                            ? Colors.white
                            : pine,
                        padding: const EdgeInsets.symmetric(
                          vertical: 12,
                          horizontal: 4,
                        ),
                      ),
                      onPressed: busy ? null : () => enter(kind),
                      child: Flex(
                        direction: compact ? Axis.horizontal : Axis.vertical,
                        mainAxisSize: MainAxisSize.min,
                        spacing: 4,
                        children: [
                          Icon(icon, size: 23),
                          Text(
                            operationLabel(kind),
                            style: const TextStyle(fontSize: 14),
                          ),
                        ],
                      ),
                    ),
                ];
                return compact
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: actions,
                      )
                    : Row(
                        spacing: 8,
                        children: [
                          for (final action in actions) Expanded(child: action),
                        ],
                      );
              },
            ),
          ],
          if (started) ...[
            const SizedBox(height: 16),
            Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  if (active) ...[
                    ListTile(
                      leading: const Icon(
                        Icons.fact_check_outlined,
                        color: pine,
                      ),
                      title: const Text('Сверить остаток'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: busy ? null : reconcile,
                    ),
                    const Divider(height: 1, indent: 56),
                  ],
                  ListTile(
                    leading: const Icon(
                      Icons.calendar_today_outlined,
                      color: pine,
                    ),
                    title: const Text('Баланс на дату'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: busy
                        ? null
                        : () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  BalanceScreen(widget.api, a, widget.calendar),
                            ),
                          ),
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(
                      Icons.receipt_long_outlined,
                      color: pine,
                    ),
                    title: const Text('Движения по счёту'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: busy
                        ? null
                        : () async {
                            await Navigator.push<void>(
                              context,
                              MaterialPageRoute(
                                builder: (_) => MovementsScreen(
                                  widget.api,
                                  a,
                                  widget.calendar,
                                ),
                              ),
                            );
                            if (mounted) await refresh();
                          },
                  ),
                  if (active && a.balance == '0.00') ...[
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.archive_outlined, color: pine),
                      title: const Text('Убрать в архив'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: busy ? null : archive,
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              const Expanded(child: Text('История операций', style: section)),
              IconButton(
                tooltip: 'Фильтры и поиск',
                icon: const Icon(Icons.tune_rounded),
                onPressed: () async {
                  await Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => HistoryScreen(
                        widget.api,
                        widget.calendar,
                        account: a,
                      ),
                    ),
                  );
                  if (mounted) await refresh();
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          PagedList<Operation>(
            key: ObjectKey(a),
            fetch: (cursor) => widget.api.history(a.id, cursor),
            empty: const Text(
              'По этому счёту пока нет операций.',
              style: TextStyle(color: muted),
            ),
            item: (op) => OperationTile(
              op,
              accountId: a.id,
              onTap: busy ? null : () => enter(op.kind, op),
            ),
          ),
          if (active && a.balance != '0.00') ...[
            const SizedBox(height: 24),
            const Text(
              'Переместить счёт в архив можно при нулевом остатке.',
              style: TextStyle(color: muted),
            ),
          ],
        ],
      ),
    );
  }
}
