import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/style.dart';

class CategoryEditor extends StatefulWidget {
  const CategoryEditor(
    this.api,
    this.catalog,
    this.kind, {
    this.previous,
    super.key,
  });
  final FinanceApi api;
  final List<Category> catalog;
  final String kind;
  final Category? previous;
  @override
  State<CategoryEditor> createState() => _CategoryEditorState();
}

class _CategoryEditorState extends State<CategoryEditor> {
  Category? get old => widget.previous;
  late String kind = old?.kind ?? widget.kind;
  late final name = TextEditingController(text: old?.name);
  List<Category> get parents =>
      widget.catalog.where((c) => c.userId == null && c.kind == kind).toList();
  late Category? parent = parents.where((p) => p.code == old?.code).firstOrNull;
  late bool necessary = old?.necessary ?? false;
  String? error;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> choose() async {
    final result = await pickCategory(context, parents, selected: parent?.id);
    if (result != null && mounted) {
      setState(() {
        if (result.id != parent?.id) necessary = result.necessary;
        parent = result;
        error = null;
      });
    }
  }

  Future<void> save({bool archive = false}) async {
    final category = parent;
    final label = name.text.trim();
    final requiredExpense = kind == 'EXPENSE' && necessary;
    if (!archive &&
        (category == null || label.isEmpty || label.runes.length > 100)) {
      setState(
        () => error = category == null
            ? 'Выберите системную категорию.'
            : 'Введите название до 100 символов.',
      );
      return;
    }
    final result = await review(
      context,
      archive ? 'Убрать категорию в архив?' : 'Сохранить категорию?',
      archive
          ? '«${old!.name}» останется в истории и отчётах. Связанные правила отключатся. Вернуть категорию из архива нельзя.'
          : [
              label,
              '${operationLabel(kind)} · ${category!.name}',
              if (kind == 'EXPENSE')
                requiredExpense
                    ? 'Обязательная по умолчанию'
                    : 'Необязательная по умолчанию',
              if (old != null) '\nНастройки будут действовать для новых операций. Проведённые операции сохранят прежние данные.',
            ].join('\n'),
      archive ? 'В архив' : 'Сохранить',
      (key, _) async {
        if (archive) {
          await widget.api.archiveCategory(old!, key);
        } else {
          await widget.api.saveCategory(
            name: label,
            parent: category!,
            necessary: requiredExpense,
            key: key,
            previous: old,
          );
        }
      },
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.conflict) {
      setState(
        () => error = 'Категория уже существует или была изменена. Проверьте название или вернитесь к списку, чтобы обновить данные.',
      );
      return;
    }
    Navigator.pop(context, (status: result, kind: archive ? 'ARCHIVE' : kind));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(old == null ? 'Новая категория' : 'Изменить категорию'),
    ),
    body: Body(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Label('Тип операции'),
            Wrap(
              spacing: 10,
              children: [
                for (final value in ['EXPENSE', 'INCOME'])
                  ChoiceChip(
                    label: Text(operationLabel(value)),
                    selected: kind == value,
                    onSelected: (_) {
                      if (value != kind) {
                        setState(() {
                          kind = value;
                          parent = null;
                          necessary = false;
                          error = null;
                        });
                      }
                    },
                  ),
              ],
            ),
            const SizedBox(height: 20),
            const Label('Название'),
            TextField(
              controller: name,
              maxLength: 100,
              decoration: InputDecoration(
                hintText: kind == 'EXPENSE'
                    ? 'Например, рынок'
                    : 'Например, премии',
              ),
            ),
            const SizedBox(height: 10),
            const Label('Системная категория'),
            PickField(
              text: parent?.name ?? 'Выберите категорию',
              icon: Icons.category_outlined,
              hint: parent == null,
              tap: choose,
            ),
            if (kind == 'EXPENSE')
              SwitchListTile(
                value: necessary,
                contentPadding: EdgeInsets.zero,
                title: const Text('Обязательный расход'),
                subtitle: const Text('Можно изменить в самой операции.'),
                onChanged: parent == null
                    ? null
                    : (v) => setState(() => necessary = v),
              ),
            if (error != null) Notice(error!),
            const SizedBox(height: 20),
            Primary('Сохранить категорию', save),
            if (old != null) ...[
              const SizedBox(height: 16),
              TextButton.icon(
                onPressed: () => save(archive: true),
                icon: const Icon(Icons.archive_outlined),
                label: const Text('Убрать в архив'),
              ),
            ],
          ],
        ),
      ],
    ),
  );
}
