import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/style.dart';
import '../history/history_screen.dart';
import 'category_editor.dart';
import 'rules_screen.dart';

class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen(this.api, this.calendar, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  late Future<List<Category>> catalog = widget.api.categories(archived: true);
  String kind = 'EXPENSE';
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void reload() => setState(() {
    catalog = widget.api.categories(archived: true);
  });

  Future<void> edit(List<Category> categories, [Category? previous]) async {
    final result = await Navigator.push<({ReviewResult status, String kind})>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            CategoryEditor(widget.api, categories, kind, previous: previous),
      ),
    );
    if (!mounted) return;
    if (result != null) {
      if (result.status == ReviewResult.saved) {
        kind = result.kind;
        search.clear();
      }
      final message = switch (result.status) {
        ReviewResult.saved =>
          kind == 'ARCHIVE' ? 'Категория в архиве' : 'Категория сохранена',
        ReviewResult.conflict =>
          'Данные изменились. Проверьте обновлённый список.',
        _ => 'Перед повтором проверьте список категорий.',
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
    reload();
  }

  Future<void> history(Category category) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            HistoryScreen(widget.api, widget.calendar, category: category),
      ),
    );
    if (mounted) reload();
  }

  Widget tile(Category c, List<Category> all, Map<String, String> names) {
    final personal = c.userId != null;
    final canEdit = personal && !c.archived;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          onTap: canEdit ? () => edit(all, c) : () => history(c),
          title: Text(
            c.name,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            [
              if (c.archived) operationLabel(c.kind),
              if (personal && names[c.code] != null) names[c.code]!,
              if (c.kind == 'EXPENSE')
                c.necessary ? 'Обязательные' : 'Необязательные'
              else if (!personal)
                'Системная категория',
            ].join(' · '),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canEdit)
                IconButton(
                  tooltip: 'Изменить · ${c.name}',
                  onPressed: () => edit(all, c),
                  icon: const Icon(Icons.edit_outlined, size: 20),
                ),
              IconButton(
                tooltip: 'История · ${c.name}',
                onPressed: () => history(c),
                icon: const Icon(Icons.history_rounded, color: pine),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Категории'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: FutureBuilder(
      future: catalog,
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
        final names = {
          for (final p in items)
            if (p.userId == null) p.code: p.name,
        };
        final archived = kind == 'ARCHIVE';
        final query = search.text.trim().toLowerCase();
        final filtered =
            items
                .where(
                  (c) =>
                      (archived ? c.archived : !c.archived && c.kind == kind) &&
                      (c.name.toLowerCase().contains(query) ||
                          (names[c.code] ?? '').toLowerCase().contains(query)),
                )
                .toList()
              ..sort((a, b) => a.name.compareTo(b.name));
        return Body(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (id, label) in const [
                      ('EXPENSE', 'Расходы'),
                      ('INCOME', 'Доходы'),
                      ('ARCHIVE', 'Архив'),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: id == kind,
                        showCheckmark: false,
                        onSelected: (_) => setState(() {
                          kind = id;
                          search.clear();
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: 'Поиск категории',
                    suffixIcon: search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Очистить',
                            onPressed: () => setState(search.clear),
                            icon: const Icon(Icons.close),
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                if (!archived)
                  Primary(
                    'Добавить категорию',
                    () => edit(items),
                    icon: Icons.add,
                  ),
                TextButton.icon(
                  onPressed: () async {
                    await Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => RulesScreen(widget.api),
                      ),
                    );
                    if (mounted) reload();
                  },
                  icon: const Icon(Icons.rule_rounded),
                  label: const Text('Личные правила'),
                ),
                const SizedBox(height: 12),
                if (archived) ...[
                  const Text('Архив категорий', style: section),
                  const SizedBox(height: 8),
                  const Text(
                    'Нажмите на категорию, чтобы увидеть операции с ней. В новых операциях она скрыта.',
                    style: TextStyle(color: muted),
                  ),
                ] else
                  const Text('Мои категории', style: section),
                const SizedBox(height: 12),
                if (!filtered.any((c) => c.userId != null))
                  Text(
                    query.isNotEmpty
                        ? 'Совпадений нет'
                        : archived
                        ? 'Архив пуст'
                        : 'Здесь появятся ваши подкатегории.',
                    style: const TextStyle(color: muted),
                  ),
                for (final c in filtered.where((c) => c.userId != null))
                  tile(c, items, names),
                if (!archived) ...[
                  const SizedBox(height: 22),
                  const Text('Системные категории', style: section),
                  const SizedBox(height: 6),
                  const Text(
                    'Доступны для просмотра. Откройте категорию, чтобы увидеть историю с подкатегориями.',
                    style: TextStyle(color: muted),
                  ),
                  const SizedBox(height: 12),
                  for (final c in filtered.where((c) => c.userId == null))
                    tile(c, items, names),
                ],
              ],
            ),
          ],
        );
      },
    ),
  );
}
