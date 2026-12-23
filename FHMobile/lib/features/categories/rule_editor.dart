import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/classification.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/style.dart';

class RuleEditor extends StatefulWidget {
  const RuleEditor(this.api, this.available, {this.previous, super.key});
  final FinanceApi api;
  final List<Category> available;
  final ClassificationRule? previous;
  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
  final form = GlobalKey<FormState>();
  ClassificationRule? get old => widget.previous;
  late final merchant = TextEditingController(text: old?.merchant);
  late final description = TextEditingController(text: old?.description);
  late final mcc = TextEditingController(text: old?.mcc);
  late final priority = TextEditingController(
    text: (old?.priority ?? 0).toString(),
  );
  late Category? category = widget.available
      .where((c) => c.id == old?.target && c.userId != null && !c.archived)
      .firstOrNull;
  late bool enabled = old?.enabled ?? true;
  String? error;

  @override
  void dispose() {
    for (final c in [merchant, description, mcc, priority]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> choose() async {
    final c = await pickCategory(
      context,
      widget.available.where((c) => c.userId != null && !c.archived).toList(),
      catalog: widget.available,
      selected: category?.id,
      showKind: true,
    );
    if (c != null && mounted) setState(() => category = c);
  }

  Future<void> save() async {
    setState(() => error = null);
    if (!form.currentState!.validate()) return;
    final target = category;
    if (target == null) {
      setState(() => error = 'Выберите активную личную категорию.');
      return;
    }
    final shop = merchant.text.trim(),
        note = description.text.trim(),
        code = mcc.text.trim();
    final rank = int.parse(priority.text.trim());
    if ([shop, note, code].every((v) => v.isEmpty)) {
      setState(() => error = 'Заполните хотя бы одно условие.');
      return;
    }
    final active = enabled;
    final result = await review(
      context,
      'Сохранить правило?',
      [
        '${target.name} · ${operationLabel(target.kind)}',
        if (shop.isNotEmpty)
          '${target.kind == 'INCOME' ? 'Отправитель дохода' : 'Продавец'} · $shop',
        if (note.isNotEmpty) 'Комментарий · $note',
        if (code.isNotEmpty) 'MCC $code',
        'Приоритет $rank · ${active ? 'включено' : 'отключено'}',
      ].join('\n'),
      'Сохранить',
      (key, _) => widget.api.saveRule(
        categoryId: target.id,
        merchant: shop,
        description: note,
        mcc: code,
        priority: rank,
        enabled: active,
        key: key,
        previous: old,
      ),
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.conflict) {
      setState(
        () => error = 'Правило изменилось. Вернитесь к списку, чтобы загрузить актуальные данные.',
      );
      return;
    }
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(old == null ? 'Новое правило' : 'Изменить правило'),
    ),
    body: Form(
      key: form,
      child: Body(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Label('Моя категория'),
              PickField(
                text: category?.name ?? 'Выберите категорию',
                hint: category == null,
                icon: Icons.category_outlined,
                tap: choose,
              ),
              const SizedBox(height: 20),
              const Text('Условия подбора', style: section),
              const SizedBox(height: 8),
              const Text(
                'Заполните одно или несколько полей. Для текста требуется полное совпадение без учёта регистра и лишних пробелов.',
                style: TextStyle(color: muted),
              ),
              const SizedBox(height: 18),
              TextFormField(
                controller: merchant,
                maxLength: 200,
                decoration: InputDecoration(
                  labelText: category?.kind == 'INCOME'
                      ? 'Отправитель дохода'
                      : 'Продавец',
                ),
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: description,
                maxLength: 1000,
                decoration: const InputDecoration(labelText: 'Комментарий'),
              ),
              const SizedBox(height: 8),
              if (category?.kind != 'INCOME' || mcc.text.isNotEmpty) ...[
                TextFormField(
                  controller: mcc,
                  maxLength: 4,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Код продавца (MCC)',
                  ),
                  validator: validateMcc,
                ),
                const MerchantCodeHelp(),
              ],
              const SizedBox(height: 8),
              TextFormField(
                controller: priority,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Приоритет'),
                validator: (text) {
                  final n = int.tryParse(text!.trim(), radix: 10);
                  return n == null || n < 0 || n > 1000000
                      ? 'Укажите целое число от 0 до 1 000 000'
                      : null;
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Правило включено'),
                value: enabled,
                onChanged: (v) => setState(() => enabled = v),
              ),
              if (error != null) Notice(error!),
              const SizedBox(height: 18),
              Primary('Сохранить правило', save),
            ],
          ),
        ],
      ),
    ),
  );
}
