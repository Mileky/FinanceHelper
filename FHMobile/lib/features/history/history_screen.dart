import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/history_filter.dart';
import '../../core/network/models.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../operations/new_operation.dart';
import '../imports/imports_screen.dart';
import 'filter_screen.dart';
import 'operation_tile.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen(
    this.api,
    this.calendar, {
    this.account,
    this.category,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Account? account;
  final Category? category;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  late HistoryFilter filter = HistoryFilter(
    account: widget.account,
    category: widget.category,
  );
  late Future<List<Account>> accounts = widget.api.accountChoices();
  final text = TextEditingController();
  String search = '';
  Timer? debounce;
  int revision = 0;

  @override
  void dispose() {
    debounce?.cancel();
    text.dispose();
    super.dispose();
  }

  void find(String value) {
    debounce?.cancel();
    if (search != value.trim()) setState(() => search = value.trim());
  }

  void clear() {
    text.clear();
    debounce?.cancel();
    setState(() {
      search = '';
      filter = const HistoryFilter();
    });
  }

  void reload() => setState(() {
    revision++;
    accounts = widget.api.accountChoices();
  });

  Future<void> openFilters(List<Account> accounts) async {
    find(text.text);
    final result = await Navigator.push<HistoryFilter>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            FilterScreen(widget.api, filter, accounts, widget.calendar.today),
      ),
    );
    if (mounted && result != null) setState(() => filter = result);
  }

  Future<void> open(Operation op, Account? account) async {
    final message = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => NewOperation(
          widget.api,
          account,
          kind: op.kind,
          calendar: widget.calendar,
          operationId: op.id,
        ),
      ),
    );
    if (!mounted) return;
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
    reload();
  }

  List<String> get labels => [
    if (filter.from != null) 'с ${localDay(filter.from!)}',
    if (filter.to != null) 'по ${localDay(filter.to!)}',
    if (filter.account != null) filter.account!.name,
    if (filter.category != null)
      '${filter.category!.name}${filter.category!.archived ? ' · Архив' : ''}',
    if (filter.kind != null) operationLabel(filter.kind!),
    if (filter.necessary != null)
      filter.necessary! ? 'Обязательные' : 'Необязательные',
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('История операций'),
      actions: [
        IconButton(
          tooltip: 'Импорт операций',
          icon: const Icon(Icons.upload_file_rounded),
          onPressed: () async {
            await Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => ImportsScreen(
                  widget.api,
                  widget.calendar,
                  account: filter.account,
                ),
              ),
            );
            if (mounted) reload();
          },
        ),
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: FutureBuilder(
      future: accounts,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Body(
            children: [
              Notice((snapshot.error as ApiError).message, retry: reload),
            ],
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final items = snapshot.requireData;
        final byId = {for (final a in items) a.id: a};
        final selected = filter;
        final query = search;
        return Body(
          children: [
            TextField(
              controller: text,
              maxLength: 200,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: 'Продавец или комментарий',
                counterText: '',
                suffixIcon: ValueListenableBuilder(
                  valueListenable: text,
                  builder: (context, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: 'Очистить поиск',
                          onPressed: () {
                            text.clear();
                            find('');
                          },
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
              ),
              onChanged: (v) {
                debounce?.cancel();
                debounce = Timer(
                  const Duration(milliseconds: 350),
                  () => find(v),
                );
              },
              onSubmitted: find,
            ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 10,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.tune_rounded),
                  label: const Text('Фильтры'),
                  onPressed: () => openFilters(items),
                ),
                if (labels.isNotEmpty || query.isNotEmpty)
                  TextButton(
                    onPressed: clear,
                    child: const Text('Сбросить всё'),
                  ),
              ],
            ),
            if (labels.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  labels.join(' · '),
                  style: const TextStyle(
                    color: pine,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            const SizedBox(height: 16),
            PagedList<Operation>(
              key: ValueKey((revision, selected, query)),
              fetch: (cursor) => widget.api.operations(
                filter: selected,
                search: query,
                cursor: cursor,
              ),
              item: (op) => OperationTile(
                op,
                accounts: byId,
                accountId: selected.account?.id,
                onTap: () => open(op, byId[op.accountId]),
              ),
              empty: Text(
                labels.isEmpty && query.isEmpty
                    ? 'Операций пока нет.'
                    : 'Ничего не найдено. Измените условия поиска.',
                style: const TextStyle(color: muted),
              ),
            ),
          ],
        );
      },
    ),
  );
}
