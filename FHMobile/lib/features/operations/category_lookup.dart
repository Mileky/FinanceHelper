import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/finance_fields.dart';
import '../form_widgets.dart' show hint;

class CategoryLookup extends StatefulWidget {
  const CategoryLookup(
    this.api, {
    required this.kind,
    required this.categories,
    required this.merchant,
    required this.description,
    required this.mcc,
    required this.onSelected,
    super.key,
  });
  final FinanceApi api;
  final String kind;
  final List<Category> categories;
  final TextEditingController merchant, description, mcc;
  final ValueChanged<Category> onSelected;

  @override
  State<CategoryLookup> createState() => _CategoryLookupState();
}

class _CategoryLookupState extends State<CategoryLookup> {
  bool busy = false;
  String? message;
  int revision = 0;
  (String, String, String) get input => (
    widget.merchant.text.trim(),
    widget.description.text.trim(),
    widget.mcc.text.trim(),
  );
  late (String, String, String) previous;
  late final fields = Listenable.merge([
    widget.merchant,
    widget.description,
    widget.mcc,
  ]);

  @override
  void initState() {
    super.initState();
    previous = input;
    fields.addListener(edited);
  }

  @override
  void dispose() {
    fields.removeListener(edited);
    super.dispose();
  }

  void edited() {
    if (previous == input) return;
    previous = input;
    revision++;
    if (busy || message != null) {
      setState(() {
        busy = false;
        message = null;
      });
    }
  }

  Future<void> lookup() async {
    if (busy) return;
    final (shop, text, code) = input;
    final issue = shop.isEmpty && text.isEmpty && code.isEmpty
        ? (widget.kind == 'INCOME'
              ? 'Укажите отправителя дохода или комментарий для подбора категории.'
              : 'Укажите продавца, код продавца или комментарий для подбора категории.')
        : validateMcc(code);
    if (issue != null) {
      setState(() => message = issue);
      return;
    }
    final ticket = ++revision;
    bool current() => mounted && ticket == revision;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final result = await widget.api.suggestCategory(
        widget.kind,
        merchant: shop,
        description: text,
        mcc: code,
      );
      if (!mounted ||
          ticket != revision ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final options = result.choices(widget.categories, widget.kind);
      if (options.isEmpty) {
        message = 'Нет подходящей подсказки. Выберите категорию вручную.';
        return;
      }
      final choice = await pickCategory(
        context,
        options,
        catalog: widget.categories,
        heading: result.source == 'REVIEW'
            ? 'Совпало несколько правил. Выберите категорию'
            : 'Категория по правилу',
      );
      if (current() && choice != null) widget.onSelected(choice);
    } on ApiError catch (e) {
      if (current()) message = '${e.message} Категорию можно выбрать вручную.';
    } finally {
      if (current()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextButton.icon(
          onPressed: busy ? null : lookup,
          icon: const Icon(Icons.rule_rounded),
          label: Text(
            busy
                ? 'Поиск…'
                : widget.kind == 'EXPENSE'
                ? 'Подобрать категорию'
                : 'Подобрать по правилам',
          ),
        ),
        if (message != null) Text(message!, style: hint),
      ],
    );
  }
}
