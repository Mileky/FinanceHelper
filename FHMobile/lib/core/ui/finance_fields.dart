import 'package:material_ui/material_ui.dart';

import '../network/models.dart';
import 'money.dart';
import 'style.dart';

String? expenseRange(Json month) {
  final interval = month['expense_interval'];
  if (month['expense_source'] == 'INSUFFICIENT' || interval is! Json) {
    return null;
  }
  final lower = interval['lower'],
      upper = interval['upper'],
      point = month['expenses'];
  if (lower is! String ||
      upper is! String ||
      point is! String ||
      decimal(lower) != lower ||
      decimal(upper) != upper ||
      decimal(point) != point) {
    return null;
  }
  final lo = kopecks(lower), hi = kopecks(upper), estimate = kopecks(point);
  if (lo >= hi || estimate < lo || estimate > hi) return null;
  return '${rub(lower)} – ${rub(upper)}';
}

class MerchantCodeHelp extends StatelessWidget {
  const MerchantCodeHelp({super.key});
  @override
  Widget build(BuildContext context) => const ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text('Что такое код продавца?', style: TextStyle(fontSize: 14)),
    children: [
      Text(
        'MCC — четыре цифры, которыми банк обозначает вид деятельности продавца. Код помогает подобрать категорию покупки. Его можно найти в деталях операции в банке или оставить поле пустым.',
        style: TextStyle(color: muted),
      ),
    ],
  );
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.children, this.color = Colors.white});
  final List<Widget> children;
  final Color color;
  @override
  Widget build(BuildContext context) => Material(
    color: color,
    borderRadius: BorderRadius.circular(20),
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

class AmountField extends StatelessWidget {
  const AmountField(
    this.controller, {
    super.key,
    this.zero = false,
    this.onChanged,
  });
  final TextEditingController controller;
  final bool zero;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) => TextFormField(
    controller: controller,
    onChanged: onChanged,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    decoration: const InputDecoration(hintText: '0,00', suffixText: '₽'),
    validator: (input) {
      final value = decimal(input!);
      if (value == null || value.startsWith('-')) {
        return 'Введите сумму от нуля с точностью до копеек';
      }
      if (!zero && value == '0.00') return 'Сумма должна быть больше нуля';
      return null;
    },
  );
}

class PickField extends StatelessWidget {
  const PickField({
    super.key,
    required this.text,
    required this.icon,
    required this.tap,
    this.hint = false,
  });
  final String text;
  final IconData icon;
  final VoidCallback tap;
  final bool hint;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(14),
      child: InputDecorator(
        decoration: InputDecoration(
          prefixIcon: Icon(icon, size: 22),
          suffixIcon: const Icon(Icons.expand_more_rounded),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: hint ? muted : ink,
            fontWeight: FontWeight.w600,
            fontSize: 15,
          ),
        ),
      ),
    ),
  );
}

Future<Category?> pickCategory(
  BuildContext context,
  List<Category> items, {
  Set<String> exclude = const {},
  Iterable<Category>? catalog,
  String? selected,
  bool showKind = false,
  String heading = 'Выбор категории',
}) {
  final names = {
    for (final c in catalog ?? items)
      if (c.userId == null) c.code: c.name,
  };
  final choices = items.where((c) => !exclude.contains(c.id)).toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  String search = '';
  return showModalBottomSheet<Category>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        final filtered = choices
            .where((c) => c.name.toLowerCase().contains(search))
            .toList();
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: FractionallySizedBox(
            heightFactor: .82,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    heading,
                    style: section,
                    textAlign: TextAlign.center,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                  child: TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Поиск категории',
                    ),
                    onChanged: (s) =>
                        update(() => search = s.trim().toLowerCase()),
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(child: Text('Нет подходящих категорий'))
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final c = filtered[index];
                            return ListTile(
                              title: Text(c.name),
                              subtitle: c.userId == null && !showKind
                                  ? null
                                  : Text(
                                      [
                                        if (showKind) operationLabel(c.kind),
                                        if (c.userId != null)
                                          c.archived ? 'Архив' : 'Своя',
                                        if (c.userId != null &&
                                            names.containsKey(c.code))
                                          names[c.code]!,
                                      ].join(' · '),
                                    ),
                              trailing: c.id == selected
                                  ? const Icon(Icons.check, color: pine)
                                  : null,
                              onTap: () => Navigator.pop(ctx, c),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Future<Account?> pickAccount(
  BuildContext context,
  Iterable<Account> items, {
  required String heading,
  String? selected,
}) => showModalBottomSheet<Account>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  builder: (context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Text(heading, style: section),
        ),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Text('Нет доступных счетов'),
          ),
        for (final a in items)
          ListTile(
            title: Text(a.name),
            subtitle: Text(
              '${a.kind.label} · ${a.archived ? 'В архиве' : rub(a.balance)}',
            ),
            trailing: a.id == selected
                ? const Icon(Icons.check_rounded, color: pine)
                : null,
            onTap: () => Navigator.pop(context, a),
          ),
      ],
    ),
  ),
);

String? validateMcc(String? input) {
  final value = input?.trim() ?? '';
  if (value.isEmpty) return null;
  return value == '0000' || !RegExp(r'^[0-9]{4}$').hasMatch(value)
      ? 'Введите 4 цифры от 0001 до 9999'
      : null;
}
