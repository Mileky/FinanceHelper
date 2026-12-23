import '../../core/ui/field_feedback.dart';
import '../auth/validators.dart';
import 'settings_ui.dart';
import 'timezones.dart';

enum ProfileAction {
  personal('Имя и часовой пояс', 'Сохранить'),
  email('Смена почты', 'Получить код'),
  password('Смена пароля', 'Сменить пароль'),
  delete('Удаление аккаунта', 'Перейти к удалению');

  const ProfileAction(this.heading, this.button);
  final String heading, button;
}

class ProfileForm extends StatefulWidget {
  const ProfileForm(this.api, this.profile, this.action, {super.key});
  final FinanceApi api;
  final UserProfile profile;
  final ProfileAction action;
  @override
  State<ProfileForm> createState() => _ProfileFormState();
}

class _ProfileFormState extends State<ProfileForm>
    with FieldFeedback<ProfileForm> {
  final form = GlobalKey<FormState>();
  final address = TextEditingController(),
      current = TextEditingController(),
      next = TextEditingController(),
      repeat = TextEditingController(),
      code = TextEditingController();
  late final name = TextEditingController(text: widget.profile.name);
  late final zones = timezones();
  late String zone = widget.profile.zone;
  bool confirming = false, busy = false, conflict = false;
  String? error;

  @override
  void dispose() {
    for (final controller in [address, current, next, repeat, code, name]) {
      controller.dispose();
    }
    super.dispose();
  }

  void step(bool confirmCode) {
    clearIssues();
    FocusScope.of(context).unfocus();
    current.clear();
    code.clear();
    setState(() {
      confirming = confirmCode;
      error = null;
    });
  }

  Future<void> save() async {
    if (busy || conflict || !form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final api = widget.api, profile = widget.profile;
    final deleting = widget.action == ProfileAction.delete;
    if (deleting) {
      final accepted = await confirm(
        context,
        'Удалить аккаунт навсегда?',
        'Все финансовые данные и профиль ${profile.email} будут удалены. Восстановить их в приложении нельзя.',
        'Удалить навсегда',
      );
      if (!mounted || !accepted) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      String message;
      switch (widget.action) {
        case ProfileAction.personal:
          await api.editProfile(
            profile,
            name: name.text,
            timezone: zone == profile.zone ? profile.timezone : zone,
          );
          message = 'Профиль обновлён';
        case ProfileAction.email:
          if (!confirming) {
            await api.requestEmailChange(profile, address.text, current.text);
            if (mounted) step(true);
            return;
          }
          await api.confirmEmailChange(code.text);
          message = 'Почта подтверждена. Другие сеансы завершены.';
        case ProfileAction.password:
          await api.changePassword(current.text, next.text);
          return;
        case ProfileAction.delete:
          await api.deleteProfile(profile, current.text, confirmed: true);
          return;
      }
      if (mounted) Navigator.pop(context, message);
    } on ApiError catch (e) {
      conflict = e.code == 'PROFILE_REVISION_CONFLICT';
      error = switch (e.code) {
        'INVALID_CREDENTIALS' => 'Неверный текущий пароль.',
        'PROFILE_REVISION_CONFLICT' => 'Профиль изменился на другом устройстве. Проверьте свежие данные и повторите действие.',
        'VALIDATION_FAILED' when e.fields.isNotEmpty => formError(
          e,
          switch (widget.action) {
            ProfileAction.personal => {'name', 'timezone'},
            ProfileAction.email when confirming => {'token'},
            ProfileAction.email => {'new_email', 'current_password'},
            ProfileAction.password => {'current_password', 'new_password'},
            ProfileAction.delete => {'current_password'},
          },
        ),
        'VALIDATION_FAILED' when widget.action == ProfileAction.password =>
          'Проверьте длину нового пароля. Он должен отличаться от текущего.',
        _ when e.uncertain =>
          'Не удалось проверить результат. Сверьте данные перед повтором.',
        _ => e.message,
      };
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<Widget> get fields {
    switch (widget.action) {
      case ProfileAction.personal:
        return [
          const Label('Имя'),
          TextFormField(
            controller: name,
            onChanged: (_) => setState(() {}),
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              hintText: 'Как к вам обращаться?',
              prefixIcon: Icon(Icons.person_outline_rounded),
            ),
            validator: (v) =>
                v!.trim().runes.length > 100 ||
                    RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(v)
                ? 'До 100 символов без служебных знаков'
                : null,
          ),
          ?fieldHint('name'),
          smallGap,
          const Text('Можно оставить пустым.', style: hint),
          gap,
          ChoiceField(
            'Часовой пояс',
            zones,
            zone,
            (value) => changeField(() => zone = value),
            icon: Icons.public_rounded,
          ),
          ?fieldHint('timezone'),
          gap,
          const Text(
            'По этому времени приложение определяет текущий день для операций и целей. У договоров и регулярных платежей свои часовые пояса.',
            style: hint,
          ),
        ];
      case ProfileAction.email:
        if (confirming) {
          return [
            const Text(
              'Введите код из последнего письма на новую почту. Он действует до 24 часов. После подтверждения остальные сеансы завершатся.',
              style: hint,
            ),
            gap,
            const Label('Код из письма'),
            TextFormField(
              key: const Key('emailCode'),
              controller: code,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                hintText: 'Вставьте код целиком',
                prefixIcon: Icon(Icons.key_rounded),
              ),
              validator: codeError,
            ),
            ?fieldHint('token'),
          ];
        }
        return [
          Text(
            'До подтверждения нового адреса вход и восстановление пароля доступны через ${widget.profile.email}.',
            style: hint,
          ),
          gap,
          const Label('Новая почта'),
          TextFormField(
            key: const Key('newEmail'),
            controller: address,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(
              hintText: 'name@example.com',
              prefixIcon: Icon(Icons.alternate_email_rounded),
            ),
            validator: (v) =>
                v!.trim().toLowerCase() == widget.profile.email.toLowerCase()
                ? 'Укажите другой адрес'
                : emailError(v),
          ),
          ?fieldHint('new_email'),
          gap,
          _Password(current, 'Текущий пароль'),
          ?fieldHint('current_password'),
        ];
      case ProfileAction.password:
        return [
          const Notice(
            'После смены пароля все сеансы завершатся. Потребуется войти заново.',
            error: false,
          ),
          gap,
          _Password(current, 'Текущий пароль'),
          ?fieldHint('current_password'),
          gap,
          _Password(
            next,
            'Новый пароль',
            validate: (v) => v == current.text && v!.isNotEmpty
                ? 'Выберите другой пароль'
                : passwordError(v, creating: true),
          ),
          ?fieldHint('new_password'),
          smallGap,
          const Text('От 15 до 128 символов', style: hint),
          gap,
          _Password(
            repeat,
            'Повторите новый пароль',
            validate: (v) => v == next.text ? null : 'Пароли не совпадают',
          ),
        ];
      case ProfileAction.delete:
        return [
          const Notice(
            'Действие необратимо. Будут удалены профиль, счета, операции, бюджеты, долги, цели и другие данные аккаунта. Все сеансы завершатся.',
          ),
          gap,
          const Label('Аккаунт'),
          Text(widget.profile.email, style: section),
          gap,
          _Password(current, 'Текущий пароль'),
          ?fieldHint('current_password'),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final unchanged =
        widget.action == ProfileAction.personal &&
        zone == widget.profile.zone &&
        name.text.trim() == widget.profile.name;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            confirming ? 'Подтверждение почты' : widget.action.heading,
          ),
        ),
        body: Form(
          key: form,
          onChanged: clearIssues,
          child: Body(
            children: [
              AbsorbPointer(
                absorbing: busy || conflict,
                child: Panel(children: fields),
              ),
              gap,
              if (error != null) ...[Notice(error!), gap],
              if (conflict)
                Primary('Обновить профиль', () => Navigator.pop(context))
              else if (widget.action == ProfileAction.delete)
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: danger),
                  onPressed: busy ? null : save,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: Text(busy ? 'Удаляем…' : widget.action.button),
                )
              else
                Primary(
                  confirming ? 'Подтвердить почту' : widget.action.button,
                  unchanged ? null : save,
                  busy: busy,
                ),
              if (widget.action == ProfileAction.email && !conflict)
                TextButton(
                  onPressed: busy ? null : () => step(!confirming),
                  child: Text(
                    confirming ? 'Запросить новый код' : 'Уже есть код',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Password extends StatefulWidget {
  const _Password(this.controller, this.label, {this.validate});
  final String label;
  final TextEditingController controller;
  final FormFieldValidator<String>? validate;
  @override
  State<_Password> createState() => _PasswordState();
}

class _PasswordState extends State<_Password> {
  bool hidden = true;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Label(widget.label),
      TextFormField(
        controller: widget.controller,
        obscureText: hidden,
        autocorrect: false,
        enableSuggestions: false,
        autofillHints: [
          widget.validate == null
              ? AutofillHints.password
              : AutofillHints.newPassword,
        ],
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.lock_outline_rounded),
          suffixIcon: IconButton(
            tooltip: hidden ? 'Показать пароль' : 'Скрыть пароль',
            icon: Icon(
              hidden
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
            ),
            onPressed: () => setState(() => hidden = !hidden),
          ),
        ),
        validator: widget.validate ?? (v) => passwordError(v, creating: false),
      ),
    ],
  );
}
