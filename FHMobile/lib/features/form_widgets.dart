import 'package:material_ui/material_ui.dart';

import '../core/network/errors.dart';
import '../core/ui/command.dart';
import '../core/ui/finance_fields.dart';
import '../core/ui/style.dart';
import '../core/ui/money.dart';
import 'calendar/calendar_ui.dart';

const gap = SizedBox(height: 14);
const smallGap = SizedBox(height: 6);
const hint = TextStyle(color: muted);
String displayDate(String iso) => localDay(DateTime.parse(iso));
String moneyValue(String? value) => value == null ? 'Нет данных' : rub(value);
String amountText(String? value) => value?.replaceAll('.', ',') ?? '';

class Metric extends StatelessWidget {
  const Metric(this.label, this.value, {this.color = ink, super.key});
  final String label, value;
  final Color color;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 10,
      children: [
        Text(label, style: hint),
        Text(
          value,
          style: TextStyle(fontWeight: FontWeight.w800, color: color),
        ),
      ],
    ),
  );
}

class ChoiceField extends StatelessWidget {
  const ChoiceField(
    this.label,
    this.values,
    this.selected,
    this.change, {
    this.icon = Icons.tune,
    super.key,
  });
  final String label, selected;
  final Map<String, String> values;
  final ValueChanged<String> change;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Label(label),
      PickField(
        text: values[selected] ?? selected,
        icon: icon,
        tap: () async {
          final result = await chooseValue(
            context,
            label,
            values,
            selected: selected,
          );
          if (context.mounted && result != null && result != selected) {
            change(result);
          }
        },
      ),
    ],
  );
}

class ShortTextField extends StatelessWidget {
  const ShortTextField(
    this.label,
    this.controller, {
    this.max = 120,
    this.required = true,
    this.example,
    super.key,
  });
  final String label;
  final TextEditingController controller;
  final bool required;
  final String? example;
  final int max;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Label(label),
      TextFormField(
        controller: controller,
        decoration: InputDecoration(hintText: example),
        validator: (v) => required && v!.trim().isEmpty
            ? 'Заполните поле'
            : v!.trim().runes.length > max
            ? 'Не более $max символов'
            : null,
      ),
    ],
  );
}

class LoadedBody<T> extends StatelessWidget {
  const LoadedBody(this.future, this.retry, this.show, {super.key});
  final Future<T> future;
  final VoidCallback retry;
  final Widget Function(T data) show;
  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: future,
    builder: (_, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.hasError) {
        return Body(
          children: [
            Notice(
              (snapshot.error is ApiError
                      ? snapshot.error as ApiError
                      : const ApiError('INVALID_RESPONSE'))
                  .message,
              retry: retry,
            ),
          ],
        );
      }
      return show(snapshot.requireData);
    },
  );
}

void finishReview(BuildContext context, ReviewResult result) {
  if (context.mounted && result != ReviewResult.cancelled) {
    Navigator.pop(context, result);
  }
}
