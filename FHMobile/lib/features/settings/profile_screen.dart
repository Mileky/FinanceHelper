import '../../core/ui/landscape.dart';
import '../auth/sessions_screen.dart';
import 'notification_settings_screen.dart';
import 'profile_form.dart';
import 'settings_ui.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen(this.api, {super.key});
  final FinanceApi api;
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Future<UserProfile>? data;

  void reload() => setState(() => data = null);

  Future<void> edit(UserProfile profile, ProfileAction action) async {
    final message = await openPage<String>(
      context,
      ProfileForm(widget.api, profile, action),
    );
    if (!mounted) return;
    reload();
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Профиль и настройки'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: FutureBuilder(
      future: data ??= widget.api.profile(),
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final profile = loading ? null : snapshot.data;
        final error = snapshot.error;
        return Body(
          children: [
            if (loading)
              const LinearProgressIndicator()
            else if (profile == null)
              Notice(
                error is ApiError
                    ? error.message
                    : 'Не удалось загрузить профиль.',
                retry: reload,
              )
            else
              _Identity(profile),
            gap,
            const Label('Настройки приложения'),
            _Group([
              if (profile != null)
                _Entry(
                  Icons.manage_accounts_outlined,
                  'Имя и часовой пояс',
                  () => edit(profile, ProfileAction.personal),
                  detail: profile.zone,
                ),
              _Entry(
                Icons.notifications_none_rounded,
                'Уведомления',
                () => openPage<void>(
                  context,
                  NotificationSettingsScreen(widget.api),
                ),
                detail: 'Категории и напоминания',
              ),
            ]),
            gap,
            const Label('Безопасность'),
            _Group([
              if (profile != null) ...[
                _Entry(
                  Icons.alternate_email_rounded,
                  'Сменить почту',
                  () => edit(profile, ProfileAction.email),
                ),
                _Entry(
                  Icons.lock_outline_rounded,
                  'Сменить пароль',
                  () => edit(profile, ProfileAction.password),
                ),
              ],
              _Entry(
                Icons.devices_rounded,
                'Сеансы и выход',
                () => openPage<void>(context, SessionsScreen(widget.api)),
              ),
            ]),
            if (profile != null) ...[
              gap,
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: danger),
                onPressed: () => edit(profile, ProfileAction.delete),
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                label: const Text('Удалить аккаунт'),
              ),
            ],
          ],
        );
      },
    ),
  );
}

class _Identity extends StatelessWidget {
  const _Identity(this.profile);
  final UserProfile profile;
  @override
  Widget build(BuildContext context) {
    final name = profile.name.isEmpty
        ? profile.email.split('@').first
        : profile.name;
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: CustomPaint(
        painter: const Landscape(),
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 24, 18, 32),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xe6073533), Color(0xb0073533), Color(0x55073533)],
              end: Alignment.bottomRight,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 25,
                    backgroundColor: const Color(0xffbcf5cf),
                    child: Text(
                      name.characters.first.toUpperCase(),
                      style: title.copyWith(fontSize: 23),
                    ),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: title.copyWith(
                            color: Colors.white,
                            fontSize: 23,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          profile.email,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              gap,
              Row(
                children: [
                  Icon(
                    profile.verified
                        ? Icons.verified_rounded
                        : Icons.info_outline,
                    size: 18,
                    color: const Color(0xffbcf5cf),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      profile.verified
                          ? 'Почта подтверждена'
                          : 'Подтвердите почту',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group(this.rows);
  final List<Widget> rows;
  @override
  Widget build(BuildContext context) => Material(
    borderRadius: BorderRadius.circular(20),
    color: Colors.white,
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (i, row) in rows.indexed) ...[
          if (i > 0)
            const Divider(height: 1, indent: 62, endIndent: 16, color: mist),
          row,
        ],
      ],
    ),
  );
}

class _Entry extends StatelessWidget {
  const _Entry(this.icon, this.label, this.open, {this.detail});
  final IconData icon;
  final String label;
  final String? detail;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
    leading: CircleAvatar(
      radius: 18,
      backgroundColor: mist,
      child: Icon(icon, color: pine, size: 20),
    ),
    horizontalTitleGap: 12,
    title: Text(
      label,
      style: const TextStyle(
        color: ink,
        fontWeight: FontWeight.w700,
        fontSize: 15,
      ),
    ),
    subtitle: detail == null ? null : Text(detail!, style: hint),
    trailing: const Icon(Icons.chevron_right_rounded, color: muted),
    onTap: open,
  );
}
