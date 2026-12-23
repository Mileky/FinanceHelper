import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/classification.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/style.dart';
import 'rule_editor.dart';

typedef _Catalog = ({
  List<Category> categories,
  List<ClassificationRule> rules,
});

class RulesScreen extends StatefulWidget {
  const RulesScreen(this.api, {super.key});
  final FinanceApi api;
  @override
  State<RulesScreen> createState() => _RulesScreenState();
}

class _RulesScreenState extends State<RulesScreen> {
  late Future<_Catalog> data = load();

  Future<_Catalog> load() async {
    final categories = await widget.api.categories(archived: true);
    final rules = await widget.api.rules();
    rules.sort((a, b) => b.priority.compareTo(a.priority));
    return (categories: categories, rules: rules);
  }

  void refresh() => setState(() {
    data = load();
  });

  Future<void> edit(
    List<Category> available, [
    ClassificationRule? rule,
  ]) async {
    final result = await Navigator.push<ReviewResult>(
      context,
      MaterialPageRoute(
        builder: (_) => RuleEditor(widget.api, available, previous: rule),
      ),
    );
    if (!mounted) return;
    if (result != null) notify(result, 'Правило сохранено');
    refresh();
  }

  void notify(ReviewResult result, String success) {
    final message = switch (result) {
      ReviewResult.saved => success,
      ReviewResult.conflict => 'Правило изменилось. Сверьте его со списком.',
      _ => 'Перед повтором проверьте список правил.',
    };
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> disable(ClassificationRule rule) async {
    final result = await review(
      context,
      'Отключить правило?',
      '${rule.conditions}\n\nПравило перестанет участвовать в подборе. Его можно включить снова.',
      'Отключить',
      (key, _) => widget.api.disableRule(rule, key),
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    notify(result, 'Правило отключено');
    refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Личные правила'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: FutureBuilder(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Body(
            children: [
              Notice((snapshot.error as ApiError).message, retry: refresh),
            ],
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final catalog = snapshot.requireData;
        final personal = {
          for (final c in catalog.categories)
            if (c.userId != null) c.id: c,
        };
        final active = personal.values.where((c) => !c.archived).toList();
        return Body(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Для подбора категории должны совпасть все условия. Выше приоритет у большего числа, затем у правила с большим количеством условий.',
                  style: TextStyle(color: muted),
                ),
                const SizedBox(height: 16),
                if (active.isEmpty)
                  const Text('Сначала добавьте свою категорию.', style: section)
                else
                  Primary(
                    'Добавить правило',
                    () => edit(catalog.categories),
                    icon: Icons.add,
                  ),
                if (catalog.rules.isEmpty && active.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  const Text(
                    'Правил пока нет. Укажите продавца, отправителя, комментарий или код продавца, чтобы получать подсказки при вводе операции.',
                  ),
                ],
                for (final rule in catalog.rules) ...[
                  const SizedBox(height: 16),
                  Panel(
                    children: [
                      Text(
                        personal[rule.target]?.name ?? 'Категория недоступна',
                        style: section,
                      ),
                      const SizedBox(height: 6),
                      Text(rule.conditions),
                      const SizedBox(height: 6),
                      Text(
                        '${personal[rule.target]?.archived == true
                            ? 'Категория в архиве'
                            : rule.enabled
                            ? 'Включено'
                            : 'Отключено'} · Приоритет ${rule.priority}',
                        style: const TextStyle(color: muted),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          if (active.isNotEmpty)
                            TextButton(
                              onPressed: () => edit(catalog.categories, rule),
                              child: const Text('Изменить'),
                            ),
                          if (rule.enabled)
                            TextButton(
                              onPressed: () => disable(rule),
                              child: const Text('Отключить'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ],
        );
      },
    ),
  );
}
