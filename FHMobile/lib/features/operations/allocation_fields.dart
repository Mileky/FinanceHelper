import 'package:material_ui/material_ui.dart';

import '../../core/network/models.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';

class PartDraft {
  PartDraft([Allocation? old])
    : category = old?.category,
      necessary = old?.necessary ?? false,
      amount = TextEditingController(text: old?.amount.replaceAll('.', ','));
  Category? category;
  bool necessary;
  final TextEditingController amount;

  Allocation build(String? unsplitAmount) =>
      Allocation(category!, unsplitAmount ?? decimal(amount.text)!, necessary);
}

class AllocationFields extends StatefulWidget {
  const AllocationFields({
    super.key,
    required this.parts,
    required this.categories,
    required this.expense,
    required this.onChanged,
    this.errorFor,
    this.prompt = 'Выберите категорию',
  });
  final Widget? Function(String)? errorFor;
  final String prompt;
  final List<PartDraft> parts;
  final List<Category> categories;
  final bool expense;
  final VoidCallback onChanged;
  @override
  State<AllocationFields> createState() => _AllocationFieldsState();
}

class _AllocationFieldsState extends State<AllocationFields> {
  Future<void> select(PartDraft part) async {
    final category = await pickCategory(
      context,
      widget.categories,
      selected: part.category?.id,
    );
    if (category == null || !mounted) return;
    setState(() {
      if (category.id != part.category?.id) part.necessary = category.necessary;
      part.category = category;
    });
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final split = widget.parts.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, part) in widget.parts.indexed)
          Column(
            key: ObjectKey(part),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (split)
                Row(
                  children: [
                    Expanded(child: Text('Часть ${i + 1}', style: section)),
                    IconButton(
                      tooltip: 'Убрать часть',
                      icon: const Icon(Icons.remove_circle_outline),
                      onPressed: () => setState(() {
                        widget.parts.removeAt(i).amount.dispose();
                        widget.onChanged();
                      }),
                    ),
                  ],
                )
              else
                const Label('Категория'),
              PickField(
                text: part.category?.name ?? widget.prompt,
                hint: part.category == null,
                icon: Icons.category_outlined,
                tap: () => select(part),
              ),
              ?widget.errorFor?.call('allocations[$i].category'),
              if (split) ...[
                const SizedBox(height: 10),
                AmountField(part.amount),
              ],
              ?widget.errorFor?.call('allocations[$i].amount'),
              if (widget.expense && part.category != null)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Обязательный расход'),
                  value: part.necessary,
                  onChanged: (value) {
                    setState(() => part.necessary = value);
                    widget.onChanged();
                  },
                ),
              if (split) const Divider(height: 24),
            ],
          ),
        if (widget.expense && widget.parts.length < 100)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add),
              label: Text(split ? 'Добавить часть' : 'Разделить расход'),
              onPressed: () {
                widget.parts.add(PartDraft());
                widget.onChanged();
              },
            ),
          ),
      ],
    );
  }
}
