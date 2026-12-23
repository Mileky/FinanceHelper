import '../../core/ui/paged_list.dart';
import 'insight_ui.dart';
import 'forecast_view.dart';
import 'advice_view.dart';

class InsightsScreen extends StatefulWidget {
  const InsightsScreen(
    this.api,
    this.calendar, {
    this.advice = false,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final bool advice;
  @override
  State<InsightsScreen> createState() => _InsightsScreenState();
}

class _InsightsScreenState extends State<InsightsScreen> {
  late int tab = widget.advice ? 1 : 0;
  int revision = 0;
  void show(int i) => setState(() {
    tab = i;
    revision++;
  });
  @override
  Widget build(BuildContext context) {
    final api = widget.api, c = widget.calendar;
    return Scaffold(
      appBar: AppBar(
        title: Text(['Прогноз', 'Рекомендации', 'История прогнозов'][tab]),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: () => show(tab),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: KeyedSubtree(
        key: ValueKey(revision),
        child: switch (tab) {
          0 => ForecastView(api, c, show),
          1 => AdviceView(api, c, show),
          _ => Body(
            children: [
              const Text(
                'Каждая версия сохраняет исходные оценки. После завершения месяца здесь появится сравнение с фактом.',
                style: hint,
              ),
              gap,
              PagedList<Outlook>(
                fetch: api.outlooks,
                empty: Panel(
                  children: [
                    const Text(
                      'Сохранённых прогнозов пока нет',
                      style: section,
                    ),
                    gap,
                    Primary('Перейти к расчёту', () => show(0)),
                  ],
                ),
                item: (run) => HistoryCard(api, c, run),
              ),
            ],
          ),
        },
      ),
      bottomNavigationBar: NavigationBar(
        height: 68,
        selectedIndex: tab,
        onDestinationSelected: show,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.insights_rounded),
            label: 'Прогноз',
          ),
          NavigationDestination(
            icon: Icon(Icons.lightbulb_outline_rounded),
            label: 'Советы',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_rounded),
            label: 'История',
          ),
        ],
      ),
    );
  }
}
