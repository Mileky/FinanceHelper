import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/landscape.dart';
import '../../core/ui/style.dart';
import 'validators.dart';

enum Step {
  login('Вход в аккаунт', 'Войти'),
  register('Регистрация', 'Создать аккаунт'),
  verify('Подтвердите почту', 'Подтвердить'),
  forgot('Забыли пароль?', 'Получить код'),
  reset('Новый пароль', 'Сменить пароль');

  const Step(this.title, this.button);
  final String title, button;
}

class AuthScreen extends StatefulWidget {
  const AuthScreen(this.api, {super.key});
  final FinanceApi api;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen>
    with FieldFeedback<AuthScreen> {
  final email = TextEditingController();
  final password = TextEditingController();
  final code = TextEditingController();
  final form = GlobalKey<FormState>();
  Step step = Step.login;
  bool busy = false, hidden = true, offline = false;
  String? error, info;

  @override
  void initState() {
    super.initState();
    info = switch (widget.api.lastExit) {
      ExitReason.passwordChanged => 'Пароль изменён. Войдите с новым паролем.',
      ExitReason.deleted => 'Аккаунт удалён.',
      null => null,
    };
    check();
  }

  Future<void> check() async {
    try {
      await widget.api.ready();
      if (mounted) setState(() => offline = false);
    } on ApiError {
      if (mounted) setState(() => offline = true);
    }
  }

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    code.dispose();
    super.dispose();
  }

  void go(Step next, [String? notice]) {
    FocusScope.of(context).unfocus();
    clearIssues();
    form.currentState?.clearError();
    password.clear();
    code.clear();
    setState(() {
      hidden = true;
      error = null;
      info = notice;
      step = next;
    });
  }

  Future<void> submit({bool resend = false}) async {
    if (busy) return;
    if (!resend && !form.currentState!.validate()) return;
    final address = email.text.trim();
    setState(() {
      error = info = null;
      busy = true;
    });
    try {
      if (resend) {
        if (step == Step.reset) {
          await widget.api.forgot(address);
        } else {
          await widget.api.resend(address);
        }
        if (mounted) {
          code.clear();
          info = 'Проверьте почту и используйте код из последнего письма.';
        }
        return;
      }
      switch (step) {
        case Step.login:
          await widget.api.login(address, password.text);
        case Step.register:
          await widget.api.register(address, password.text);
          if (mounted) go(Step.verify);
        case Step.verify:
          await widget.api.verify(code.text.trim());
          if (mounted) {
            go(Step.login, 'Почта подтверждена. Введите пароль для входа.');
          }
        case Step.forgot:
          await widget.api.forgot(address);
          if (mounted) go(Step.reset);
        case Step.reset:
          await widget.api.reset(code.text.trim(), password.text);
          if (mounted) {
            go(Step.login, 'Пароль изменён. Войдите с новым паролем.');
          }
      }
    } on ApiError catch (e) {
      if (mounted) {
        error = formError(e, {
          if (step == Step.verify || step == Step.reset) 'token' else 'email',
          if (step == Step.login || step == Step.register) 'password',
          if (step == Step.reset) 'new_password',
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    body: LayoutBuilder(
      builder: (context, box) {
        final wide =
            box.maxWidth >= 880 &&
            box.maxHeight >= 590 &&
            MediaQuery.textScalerOf(context).scale(16) <= 21;
        if (wide) {
          return Row(
            children: [
              Expanded(
                child: CustomPaint(
                  painter: const Landscape(),
                  child: SafeArea(
                    child: Padding(
                      padding: EdgeInsets.all(box.maxWidth * .043),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Brand(),
                          SizedBox(height: box.maxHeight * .11),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'Личные финансы\nпод контролем',
                              style: TextStyle(
                                fontSize: (box.maxWidth * .041).clamp(35, 68),
                                fontWeight: FontWeight.w800,
                                height: 1.14,
                                letterSpacing: -1.6,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: SafeArea(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(32),
                      child: fields(),
                    ),
                  ),
                ),
              ),
            ],
          );
        }
        return SingleChildScrollView(
          child: Column(
            children: [
              CustomPaint(
                painter: const Landscape(),
                child: SafeArea(
                  bottom: false,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 90),
                    constraints: BoxConstraints(
                      minHeight: box.maxHeight < 660 ? 135 : 190,
                    ),
                    child: const Brand(),
                  ),
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
                  child: fields(),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  Widget fields() {
    final login = step == Step.login;
    final newPassword = step == Step.register || step == Step.reset;
    final withCode = step == Step.verify || step == Step.reset;
    final address = email.text.trim();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 404),
      child: Form(
        key: form,
        onChanged: clearIssues,
        child: AutofillGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(step.title, style: title.copyWith(fontSize: 32)),
              if (step == Step.forgot || withCode) ...[
                const SizedBox(height: 12),
                Text(
                  step == Step.forgot
                      ? 'Укажите почту аккаунта, чтобы получить код для сброса пароля.'
                      : 'Вставьте код из письма${address.isEmpty ? '' : ' для $address'}. Он действует ${step == Step.verify ? '24 часа' : '30 минут'}.',
                  style: const TextStyle(color: muted, height: 1.5),
                ),
              ],
              const SizedBox(height: 28),
              if (offline && error == null) ...[
                Notice('Нет связи с сервером.', retry: check),
                const SizedBox(height: 16),
              ],
              if (info != null || error != null) ...[
                Notice(error ?? info!, error: error != null),
                const SizedBox(height: 16),
              ],
              if (!withCode) ...[
                const Label('Электронная почта'),
                TextFormField(
                  key: const Key('email'),
                  controller: email,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    hintText: 'name@example.com',
                    prefixIcon: Icon(Icons.alternate_email_rounded, size: 21),
                  ),
                  autofillHints: const [AutofillHints.email],
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  textInputAction: step == Step.forgot
                      ? TextInputAction.done
                      : TextInputAction.next,
                  onFieldSubmitted: step == Step.forgot
                      ? (_) => submit()
                      : null,
                  validator: emailError,
                ),
                ?fieldHint('email'),
              ] else ...[
                const Label('Код из письма'),
                TextFormField(
                  key: const Key('code'),
                  controller: code,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  obscureText: true,
                  decoration: const InputDecoration(
                    hintText: 'Вставьте код целиком',
                    prefixIcon: Icon(Icons.key_rounded),
                  ),
                  validator: codeError,
                ),
                ?fieldHint('token'),
              ],
              if (login || newPassword) ...[
                const SizedBox(height: 18),
                Label(step == Step.reset ? 'Новый пароль' : 'Пароль'),
                TextFormField(
                  key: const Key('password'),
                  controller: password,
                  enabled: !busy,
                  obscureText: hidden,
                  enableSuggestions: false,
                  autocorrect: false,
                  autofillHints: [
                    login ? AutofillHints.password : AutofillHints.newPassword,
                  ],
                  onFieldSubmitted: (_) => submit(),
                  decoration: InputDecoration(
                    hintText: login
                        ? 'Введите пароль'
                        : 'От 15 до 128 символов',
                    prefixIcon: const Icon(
                      Icons.lock_outline_rounded,
                      size: 21,
                    ),
                    suffixIcon: IconButton(
                      tooltip: hidden ? 'Показать пароль' : 'Скрыть пароль',
                      onPressed: () => setState(() => hidden = !hidden),
                      icon: Icon(
                        hidden
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 21,
                      ),
                    ),
                  ),
                  validator: (v) => passwordError(v, creating: newPassword),
                ),
                ?fieldHint('password'),
                ?fieldHint('new_password'),
              ],
              if (login)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: busy ? null : () => go(Step.forgot),
                    child: const Text('Забыли пароль?'),
                  ),
                ),
              SizedBox(height: login ? 12 : 26),
              Primary(
                step.button,
                submit,
                busy: busy,
                icon: Icons.arrow_forward_rounded,
              ),
              const SizedBox(height: 16),
              if (login)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('Нет аккаунта?', style: TextStyle(color: muted)),
                    TextButton(
                      onPressed: busy ? null : () => go(Step.register),
                      child: const Text('Зарегистрироваться'),
                    ),
                  ],
                )
              else
                TextButton(
                  onPressed: busy ? null : () => go(Step.login),
                  child: const Text('Вернуться ко входу'),
                ),
              if (withCode && address.isNotEmpty)
                TextButton(
                  onPressed: busy ? null : () => submit(resend: true),
                  child: const Text('Отправить код ещё раз'),
                ),
              if ((login && error != null) || step == Step.register)
                TextButton(
                  onPressed: busy ? null : () => go(Step.verify),
                  child: const Text('Уже есть код подтверждения'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
