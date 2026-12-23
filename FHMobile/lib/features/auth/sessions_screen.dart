import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';

class SessionsScreen extends StatefulWidget {
  const SessionsScreen(this.api, {super.key});
  final FinanceApi api;
  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  int version = 0;
  bool busy = false;
  String? error;

  Future<void> end([DeviceSession? device]) async {
    final logout = device == null;
    if (!await confirm(
          context,
          logout ? 'Выйти из аккаунта?' : 'Завершить сеанс?',
          logout
              ? 'Для следующего входа понадобится пароль.'
              : 'Устройство «${device.label}» потеряет доступ к аккаунту.',
          logout ? 'Выйти' : 'Завершить',
        ) ||
        !mounted) {
      return;
    }
    setState(() {
      error = null;
      busy = true;
    });
    try {
      if (logout) {
        await widget.api.logout();
      } else {
        await widget.api.revoke(device.id);
        version++;
      }
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Активные сеансы')),
    body: Body(
      children: [
        if (error != null) Notice(error!),
        PagedList<DeviceSession>(
          key: ValueKey(version),
          fetch: widget.api.sessions,
          item: (s) => Card(
            color: Colors.white,
            elevation: 0,
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 6,
              ),
              title: Text(s.label.isEmpty ? 'Устройство' : s.label),
              subtitle: Text(
                '${s.current ? 'Этот сеанс · ' : ''}${localDay(s.created)}',
              ),
              trailing: s.current
                  ? const Icon(Icons.check_circle_outline, color: pine)
                  : IconButton(
                      onPressed: busy ? null : () => end(s),
                      tooltip: 'Завершить сеанс',
                      icon: const Icon(Icons.close),
                    ),
            ),
          ),
          empty: const Text('Нет активных сеансов'),
        ),
        const SizedBox(height: 24),
        Primary(
          'Выйти из аккаунта',
          () => end(),
          busy: busy,
          icon: Icons.logout,
        ),
      ],
    ),
  );
}
