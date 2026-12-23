import 'package:material_ui/material_ui.dart';

import '../../core/network/calendar_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/style.dart';

class PlanFields extends StatelessWidget {
  const PlanFields({
    required this.catalog,
    required this.direction,
    required this.account,
    required this.category,
    required this.onAccount,
    required this.onCategory,
    this.asOf,
    super.key,
  });
  final CalendarCatalog catalog;
  final String direction;
  final Account? account;
  final Category? category;
  final DateTime? asOf;
  final ValueChanged<Account> onAccount;
  final ValueChanged<Category> onCategory;
  @override
  Widget build(BuildContext context) {
    final accounts = asOf == null
        ? catalog.accounts.values.where((a) => !a.archived)
        : catalog.active(asOf!);
    final categories = catalog.choices(direction);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Label('Счёт'),
        PickField(
          text: account?.name ?? 'Выбрать счёт',
          hint: account == null,
          icon: Icons.account_balance_wallet_outlined,
          tap: () async {
            final value = await pickAccount(
              context,
              accounts,
              heading: 'Выбор счёта',
              selected: account?.id,
            );
            if (context.mounted && value != null) onAccount(value);
          },
        ),
        if (accounts.isEmpty)
          const Text(
            'Сначала добавьте доступный счёт в разделе «Мои финансы».',
            style: TextStyle(color: muted),
          ),
        const SizedBox(height: 14),
        const Label('Категория'),
        PickField(
          text: category?.name ?? 'Выбрать категорию',
          hint: category == null,
          icon: Icons.sell_outlined,
          tap: () async {
            final value = await pickCategory(
              context,
              categories,
              selected: category?.id,
            );
            if (context.mounted && value != null) onCategory(value);
          },
        ),
        if (account?.archived == true || category?.archived == true)
          const Text(
            'Счёт или категория в архиве. Выберите действующие.',
            style: TextStyle(color: danger),
          ),
      ],
    );
  }
}
