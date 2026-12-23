import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'core/auth/token_store.dart';
import 'core/network/api.dart';
import 'core/network/endpoint.dart';
import 'core/network/errors.dart';
import 'core/ui/style.dart';
import 'features/accounts/accounts_screen.dart';
import 'features/auth/auth_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final origin = apiOrigin();
  runApp(
    FinanceApp(
      kIsWeb
          ? FinanceApi.web(origin, http.Client())
          : FinanceApi(origin, DeviceStore(origin), http.Client()),
    ),
  );
}

class FinanceApp extends StatefulWidget {
  const FinanceApp(this.api, {super.key});
  final FinanceApi api;

  @override
  State<FinanceApp> createState() => _FinanceAppState();
}

class _FinanceAppState extends State<FinanceApp> {
  late Future<void> start = widget.api.restore();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.api.signedIn,
    builder: (context, signedIn, _) => MaterialApp(
      key: ValueKey(signedIn),
      debugShowCheckedModeBanner: false,
      title: 'Finance Helper',
      theme: financeTheme(),
      locale: const Locale('ru'),
      supportedLocales: const [Locale('ru')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: FutureBuilder<void>(
        future: start,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            final error = snapshot.error;
            return Scaffold(
              body: Body(
                children: [
                  Notice(
                    error is ApiError
                        ? error.message
                        : 'Не удалось восстановить сессию.',
                    retry: () => setState(() => start = widget.api.restore()),
                  ),
                  TextButton(
                    onPressed: () => setState(() => start = Future.value()),
                    child: const Text('Войти заново'),
                  ),
                ],
              ),
            );
          }
          return signedIn ? AccountsScreen(widget.api) : AuthScreen(widget.api);
        },
      ),
    ),
  );
}
