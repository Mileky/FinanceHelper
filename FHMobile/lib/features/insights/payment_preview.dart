import '../planning/plan_screen.dart';
import 'insight_ui.dart';

class PaymentPreview extends StatefulWidget {
  const PaymentPreview(this.api, this.calendar, this.item, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Advice item;

  @override
  State<PaymentPreview> createState() => _PaymentPreviewState();
}

class _PaymentPreviewState extends State<PaymentPreview> {
  Advice get item => widget.item;
  bool busy = false;
  String? error;
  final minimum = TextEditingController();
  final minimumForm = GlobalKey<FormState>();
  PlanVersion? preview;

  @override
  void dispose() {
    minimum.dispose();
    super.dispose();
  }

  Future<void> previewWithMinimum() async {
    if (busy || !minimumForm.currentState!.validate()) return;
    final value = decimal(minimum.text)!;
    setState(() {
      busy = true;
      error = null;
      preview = null;
    });
    try {
      final base = await widget.api.version(item.sourceId);
      if (!mounted) return;
      final month = base.months
          .where((m) => m['month'] == item.month)
          .firstOrNull;
      if (base.stale || month == null || base.status == 'CANCELLED') {
        error = 'Данные изменились. Обновите рекомендации.';
        return;
      }
      final overrides = rows(base.options, 'overrides').toList();
      final selected = overrides
          .where((o) => o['month'] == item.month)
          .firstOrNull;
      final extra =
          kopecks(month['debt_extra']) +
          kopecks(item.target) -
          kopecks(item.baseline);
      overrides.removeWhere((o) => o['month'] == item.month);
      overrides.add({
        ...?selected,
        'month': item.month,
        'debt_extra': fromKopecks(extra),
        'min_free': value,
      });
      final variant = await widget.api.previewPlan({
        ...base.parameters,
        'parent_id': item.sourceId,
        'options': {...base.options, 'overrides': overrides},
      });
      if (!mounted || decimal(minimum.text) != value) return;
      final result = variant.months
          .where((m) => m['month'] == item.month)
          .firstOrNull;
      if (result == null) {
        error = 'Месяц расчёта изменился. Обновите рекомендации.';
      } else if (kopecks(result['closing']) < kopecks(value)) {
        error =
            'Запрошенный запас сохранить не получится. По расчёту останется ${money(result, "closing")}.';
      } else {
        preview = variant;
      }
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final variant = preview;
    final result = variant?.months.firstWhere((m) => m['month'] == item.month);
    return Scaffold(
      appBar: AppBar(title: const Text('Платёж с запасом')),
      body: Body(
        children: [
          Text(monthName(item.month), style: title),
          gap,
          Panel(
            children: [
              const Label('Исходный совет'),
              Metric('Платежи по долгам', rub(item.target)),
              if (item.closingAfterPayment case final String closing)
                Metric(
                  'Останется',
                  rub(closing),
                  color: item.noSpareCash ? danger : pine,
                ),
            ],
          ),
          gap,
          Form(
            key: minimumForm,
            child: Panel(
              children: [
                const Label('Сколько оставить к концу месяца?'),
                AbsorbPointer(
                  absorbing: busy,
                  child: AmountField(
                    minimum,
                    onChanged: (_) => setState(() {
                      preview = null;
                      error = null;
                    }),
                  ),
                ),
                smallGap,
                const Text(
                  'Изменится только расчёт. Деньги останутся на счёте.',
                  style: hint,
                ),
                gap,
                if (error != null) ...[Notice(error!), gap],
                if (result != null && variant != null) ...[
                  const Label('Вариант с запасом'),
                  Metric('Досрочно', money(result, 'debt_extra')),
                  Metric(
                    'Всего к выплате по долгам',
                    rubFromKopecks(
                      kopecks(result['debt_minimum']) +
                          kopecks(result['debt_extra']),
                    ),
                  ),
                  Metric('Останется', money(result, 'closing'), color: pine),
                  gap,
                  Primary('Посмотреть вариант плана', () async {
                    final saved = await openPage<PlanVersion>(
                      context,
                      PlanScreen(widget.api, widget.calendar, variant),
                    );
                    if (context.mounted && saved != null) {
                      Navigator.pop(context, saved);
                    }
                  }),
                ] else
                  Primary(
                    'Пересчитать платёж',
                    busy ? null : previewWithMinimum,
                    busy: busy,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
