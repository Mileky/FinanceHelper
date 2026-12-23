import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart' hide Page;

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/landscape.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../analytics/analytics_screen.dart';
import '../insights/insight_glance.dart';
import '../settings/profile_screen.dart';
import '../notifications/notification_center.dart';
import '../history/history_screen.dart';
import '../categories/categories_screen.dart';
import '../budgets/budget_screen.dart';
import '../calendar/calendar_screen.dart';
import '../debts/debts_screen.dart';
import '../planning/planning_screen.dart';
import '../imports/imports_screen.dart';
import 'account_screen.dart';
import 'account_editor.dart';

class AccountsScreen extends StatefulWidget {
  const AccountsScreen(this.api, {super.key});
  final FinanceApi api;
  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  int version = 0;
  bool archived = false;

  late Future<BusinessCalendar> profile = widget.api.calendar();
  final pages = <String?, Future<Page<Account>>>{};
  Future<List<Account>>? warnings;

  Future<Page<Account>> activePage(String? cursor) async {
    final page = pages[cursor] ??= widget.api.accounts(cursor: cursor);
    try {
      return await page;
    } on ApiError {
      if (pages[cursor] == page) pages.remove(cursor);
      rethrow;
    }
  }

  Future<List<Account>> negativeAccounts(int generation) async {
    final negative = <Account>[];
    String? cursor;
    do {
      final page = await activePage(cursor);
      if (!mounted || version != generation) break;
      negative.addAll(page.items.where((a) => a.negative && !a.archived));
      cursor = page.next;
    } while (cursor != null);
    return negative;
  }

  void refresh() => setState(() {
    pages.clear();
    warnings = null;
    profile = widget.api.calendar();
    version++;
  });

  Future<void> create(BusinessCalendar calendar) async {
    final saved = await Navigator.push<ReviewResult>(
      context,
      MaterialPageRoute(builder: (_) => AccountEditor(widget.api, calendar)),
    );
    if (!mounted) return;
    if (saved != null) {
      archived = false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved == ReviewResult.saved
                ? 'Счёт создан'
                : 'Проверьте список счетов перед повторным вводом.',
          ),
        ),
      );
    }
    refresh();
  }

  Future<void> showAccount(Account account, BusinessCalendar calendar) =>
      openSection(AccountScreen(widget.api, account, calendar));

  Future<void> openSection(Widget page) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (mounted) refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Мои финансы'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
        NotificationBell(
          widget.api,
          key: ValueKey(version),
          open: () => openSection(NotificationCenter(widget.api)),
        ),
        IconButton(
          tooltip: 'Профиль и настройки',
          onPressed: () => openSection(ProfileScreen(widget.api)),
          icon: const Icon(Icons.account_circle_outlined),
        ),
        const SizedBox(width: 8),
      ],
    ),
    body: FutureBuilder(
      future: profile,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Body(
            children: [
              Notice((snapshot.error as ApiError).message, retry: refresh),
            ],
          );
        }
        final calendar = snapshot.requireData;
        return Body(
          children: [
            _Month(
              widget.api,
              calendar.today,
              () => openSection(AnalyticsScreen(widget.api, calendar)),
              key: ValueKey(version),
            ),
            const SizedBox(height: 14),
            FutureBuilder<List<Account>>(
              key: ValueKey(('negative', version)),
              future: warnings ??= negativeAccounts(version),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Notice(
                      'Не удалось проверить остатки по счетам.',
                      retry: refresh,
                    ),
                  );
                }
                final items = snapshot.data;
                if (items == null || items.isEmpty) {
                  return const SizedBox.shrink();
                }
                return _NegativeAccounts(
                  items,
                  (a) => showAccount(a, calendar),
                );
              },
            ),
            InsightGlance(
              widget.api,
              calendar,
              openSection,
              key: ValueKey(('insights', version)),
            ),
            const SizedBox(height: 14),
            BudgetGlance(
              widget.api,
              calendar,
              openSection,
              key: ValueKey(('budget', version)),
            ),
            const SizedBox(height: 14),
            CalendarGlance(
              widget.api,
              calendar.today,
              (day) => openSection(
                CalendarScreen(widget.api, calendar, initialDate: day),
              ),
              key: ValueKey(('calendar', version)),
            ),
            const SizedBox(height: 14),
            Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 5,
                ),
                onTap: () => openSection(DebtsScreen(widget.api, calendar)),
                leading: const Icon(
                  Icons.account_balance_outlined,
                  color: pine,
                ),
                title: const Text('Долги и кредиты', style: section),
                trailing: const Icon(Icons.chevron_right_rounded, color: muted),
              ),
            ),
            const SizedBox(height: 14),
            Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 5,
                ),
                onTap: () => openSection(PlanningScreen(widget.api, calendar)),
                leading: const Icon(Icons.savings_outlined, color: pine),
                title: const Text('Цели и план', style: section),
                subtitle: const Text('Накопления и подушка безопасности'),
                trailing: const Icon(Icons.chevron_right_rounded, color: muted),
              ),
            ),
            const SizedBox(height: 14),
            Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 5,
                ),
                onTap: () => openSection(ImportsScreen(widget.api, calendar)),
                leading: const Icon(Icons.upload_file_rounded, color: pine),
                title: const Text('Импорт операций', style: section),
                subtitle: const Text('Выписка CSV или XLSX · Предпросмотр'),
                trailing: const Icon(Icons.chevron_right_rounded, color: muted),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              spacing: 10,
              children: [
                for (final (label, icon, page) in [
                  (
                    'История',
                    Icons.history_rounded,
                    HistoryScreen(widget.api, calendar),
                  ),
                  (
                    'Категории',
                    Icons.category_outlined,
                    CategoriesScreen(widget.api, calendar),
                  ),
                ])
                  Expanded(
                    child: FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xffd7ece6),
                        foregroundColor: pine,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 12,
                        ),
                      ),
                      onPressed: () => openSection(page),
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        children: [
                          Icon(icon, size: 20),
                          Text(label, style: const TextStyle(fontSize: 14)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                const Expanded(child: Text('Счета', style: section)),
                TextButton.icon(
                  onPressed: () => create(calendar),
                  icon: const Icon(Icons.add),
                  label: const Text('Добавить'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            PagedList<Account>(
              key: ValueKey((version, archived)),
              fetch: archived
                  ? (cursor) =>
                        widget.api.accounts(cursor: cursor, archived: true)
                  : activePage,
              item: (a) => _AccountRow(a, () => showAccount(a, calendar)),
              empty: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  children: [
                    const CircleAvatar(
                      backgroundColor: mist,
                      foregroundColor: pine,
                      radius: 28,
                      child: Icon(
                        Icons.account_balance_wallet_outlined,
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Добавьте первый счёт',
                      style: section,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Укажите, сколько денег сейчас на карте или наличными, чтобы начать учёт.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted, height: 1.5),
                    ),
                    const SizedBox(height: 20),
                    Primary('Создать счёт', () => create(calendar)),
                  ],
                ),
              ),
            ),
            SwitchListTile(
              value: archived,
              contentPadding: EdgeInsets.zero,
              onChanged: (v) => setState(() => archived = v),
              title: const Text('Показывать архив'),
            ),
          ],
        );
      },
    ),
  );
}

class _NegativeAccounts extends StatelessWidget {
  const _NegativeAccounts(this.accounts, this.open);
  final List<Account> accounts;
  final ValueChanged<Account> open;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Material(
      color: const Color(0xffffefeb),
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
            child: Text(
              'Счета в минусе',
              style: section.copyWith(color: danger),
            ),
          ),
          for (final account in accounts)
            ListTile(
              onTap: () => open(account),
              title: Text(
                account.name,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                rub(account.balance),
                style: const TextStyle(
                  color: danger,
                  fontWeight: FontWeight.w800,
                  fontSize: 17,
                ),
              ),
              trailing: const Icon(Icons.chevron_right_rounded, color: danger),
            ),
        ],
      ),
    ),
  );
}

class _Month extends StatefulWidget {
  const _Month(this.api, this.today, this.open, {super.key});
  final VoidCallback open;
  final DateTime today;
  final FinanceApi api;
  @override
  State<_Month> createState() => _MonthState();
}

class _MonthState extends State<_Month> {
  DateTime get today => widget.today;
  late final data = widget.api.totals(
    isoDay(DateTime(today.year, today.month)),
    isoDay(today),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<Totals>(
    future: data,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        final e = snapshot.error as ApiError;
        return Column(
          children: [
            Notice('Итоги месяца недоступны. ${e.message}'),
            TextButton(onPressed: widget.open, child: const Text('Аналитика')),
          ],
        );
      }
      final totals = snapshot.data;
      if (totals == null) return const LinearProgressIndicator();
      final date = DateFormat('LLLL yyyy', 'ru').format(today);
      Widget figure(String label, String value, IconData icon) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Icon(icon, size: 18, color: const Color(0xffbbf3d9)),
              Text(label, style: const TextStyle(color: Colors.white)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            rub(value),
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 24,
              letterSpacing: -.55,
            ),
          ),
        ],
      );
      return ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: CustomPaint(
          painter: const Landscape(),
          child: Container(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x70062223),
                  Color(0xb5083935),
                  Color(0x10083935),
                ],
                stops: [0, .55, 1],
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  date[0].toUpperCase() + date.substring(1),
                  style: section.copyWith(color: Colors.white),
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 36,
                  runSpacing: 14,
                  children: [
                    figure('Доходы', totals.income, Icons.south_west_rounded),
                    figure(
                      'Чистые расходы',
                      totals.expenses,
                      Icons.north_east_rounded,
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 46),
                      backgroundColor: const Color(0xffccf2df),
                      foregroundColor: ink,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                    onPressed: widget.open,
                    icon: const Icon(
                      Icons.insert_chart_outlined_rounded,
                      size: 20,
                    ),
                    label: const Text(
                      'Аналитика',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _AccountRow extends StatelessWidget {
  const _AccountRow(this.account, this.open);
  final Account account;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) {
    final a = account;
    final icon = switch (a.kind) {
      AccountKind.debit => Icons.credit_card_outlined,
      AccountKind.cash => Icons.payments_outlined,
      AccountKind.savings => Icons.savings_outlined,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: open,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: mist,
                  foregroundColor: pine,
                  child: Icon(icon),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        a.name,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        rub(a.balance),
                        style: section.copyWith(
                          color: a.negative ? danger : ink,
                        ),
                      ),
                      Text(
                        '${a.kind.label}${a.archived ? ' · В архиве' : ''}',
                        style: const TextStyle(color: muted),
                      ),
                      if (a.negative)
                        const Text(
                          'Отрицательный остаток',
                          style: TextStyle(color: danger),
                        ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
