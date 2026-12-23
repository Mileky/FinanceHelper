import '../accounts/account_screen.dart';
import '../budgets/budget_screen.dart';
import '../calendar/occurrence_screen.dart';
import '../debts/debt_redirect.dart';
import '../planning/fund_screen.dart';
import '../planning/plan_screen.dart';
import '../settings/settings_ui.dart';
import 'notice_widgets.dart';

class NoticeDetails extends StatefulWidget {
  const NoticeDetails(this.api, this.calendar, this.id, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String id;
  @override
  State<NoticeDetails> createState() => _NoticeDetailsState();
}

class _NoticeDetailsState extends State<NoticeDetails> {
  InboxItem? item;
  bool busy = false;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool follow = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    final api = widget.api, calendar = widget.calendar;
    try {
      final previous = item?.target;
      final data = await api.notification(widget.id);
      if (!mounted) return;
      setState(() => item = data);
      if (data.unread && !follow && ModalRoute.isCurrentOf(context) == true) {
        item = await api.markRead(widget.id);
      }
      final link = data.target;
      if (!mounted || !follow || link == null) return;
      if (previous?.id != link.id ||
          previous?.destination != link.destination) {
        error = 'Ссылка изменилась. Проверьте обновлённое уведомление.';
        return;
      }
      final id = link.id;
      final page = switch (link.destination) {
        Destination.account => AccountScreen(
          api,
          await api.account(id!),
          calendar,
        ),
        Destination.event => OccurrenceScreen(api, calendar, id!),
        Destination.budget => BudgetScreen(
          api,
          calendar.today,
          calendar: calendar,
          initialMonth: DateTime.parse('$id-01'),
        ),
        Destination.goal => FundScreen(api, calendar, goalId: id!),
        Destination.reserve => FundScreen(api, calendar),
        Destination.redirect => DebtRedirectScreen(api, calendar, id!),
        Destination.plan => PlanScreen(api, calendar, await api.version(id!)),
      };
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      await openPage<void>(context, page);
      if (mounted) item = await api.notification(widget.id);
    } on ApiError catch (e) {
      error = item?.unread == true && !follow
          ? 'Не удалось отметить прочитанным. ${e.message}'
          : e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = item;
    return Scaffold(
      appBar: AppBar(title: const Text('Уведомление')),
      body: Body(
        children: [
          if (data != null) ...[
            NoticeCard(data, widget.calendar),
            if (data.closed != null) ...[
              Text(
                'Закрыто · ${noticeTime(data.closed!, widget.calendar)}',
                style: hint,
              ),
              gap,
            ],
            if (data.target == null)
              Notice(
                data.targetStatus == 'REPLACED'
                    ? 'Событие заменено. Актуальный срок можно проверить в календаре.'
                    : 'Связанная запись больше недоступна.',
                error: false,
              )
            else
              Primary(
                data.target!.destination.label,
                busy ? null : () => load(follow: true),
                icon: Icons.arrow_forward_rounded,
              ),
            gap,
          ],
          if (busy) const LinearProgressIndicator(),
          if (error != null) Notice(error!, retry: load),
        ],
      ),
    );
  }
}
