import 'package:material_ui/material_ui.dart';

const pine = Color(0xff095d4f);
const ink = Color(0xff102f2d);
const muted = Color(0xff536c69);
const mist = Color(0xffedf6f1);
const paper = Color(0xfff6f9f7);
const danger = Color(0xffa22a25);
const title = TextStyle(
  fontWeight: FontWeight.w800,
  fontSize: 28,
  letterSpacing: -0.85,
  height: 1.24,
  color: ink,
);
const section = TextStyle(
  fontWeight: FontWeight.w800,
  fontSize: 19,
  letterSpacing: -0.45,
  color: ink,
);

ThemeData financeTheme() {
  const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(15)),
  );
  const line = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(14)),
    borderSide: BorderSide(color: Color(0xffc7d6d1)),
  );
  final scheme = ColorScheme.fromSeed(seedColor: pine).copyWith(
    primary: pine,
    onPrimary: Colors.white,
    primaryContainer: mist,
    onPrimaryContainer: pine,
    surface: Colors.white,
    onSurface: ink,
    onSurfaceVariant: muted,
    error: danger,
  );
  return ThemeData(
    colorScheme: scheme,
    fontFamily: 'Manrope',
    scaffoldBackgroundColor: paper,
    appBarTheme: const AppBarTheme(
      backgroundColor: paper,
      foregroundColor: ink,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: 'Manrope',
        fontWeight: FontWeight.w800,
        fontSize: 20,
        color: ink,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: line,
      enabledBorder: line,
      focusedBorder: line.copyWith(
        borderSide: const BorderSide(color: pine, width: 1.7),
      ),
      errorMaxLines: 3,
      hintStyle: const TextStyle(color: Color(0xff708380)),
      prefixIconColor: muted,
      suffixIconColor: muted,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(48, 54),
        textStyle: const TextStyle(
          fontFamily: 'Manrope',
          fontSize: 16,
          fontWeight: FontWeight.w800,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        textStyle: const TextStyle(
          fontFamily: 'Manrope',
          fontWeight: FontWeight.w800,
          fontSize: 14,
        ),
      ),
    ),
  );
}

class Notice extends StatelessWidget {
  const Notice(this.text, {this.error = true, this.retry, super.key});
  final String text;
  final bool error;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) {
    final color = error ? danger : pine;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: error ? const Color(0xffffefeb) : mist,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              error ? Icons.info_outline : Icons.check_circle_outline,
              size: 20,
              color: color,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    text,
                    style: TextStyle(color: color, fontWeight: FontWeight.w600),
                  ),
                  if (retry != null)
                    TextButton(
                      onPressed: retry,
                      child: const Text('Повторить'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class Primary extends StatelessWidget {
  const Primary(
    this.label,
    this.action, {
    this.busy = false,
    this.icon,
    super.key,
  });
  final String label;
  final VoidCallback? action;
  final bool busy;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: FilledButton(
      onPressed: busy ? null : action,
      child: busy
          ? const SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Wrap(
              spacing: 10,
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(label, textAlign: TextAlign.center),
                if (icon != null) Icon(icon, size: 20),
              ],
            ),
    ),
  );
}

class Body extends StatelessWidget {
  const Body({super.key, required this.children, this.maxWidth = 640});
  final List<Widget> children;
  final double maxWidth;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: children,
        ),
      ),
    ),
  );
}

class Label extends StatelessWidget {
  const Label(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: const TextStyle(fontWeight: FontWeight.w700, color: ink),
    ),
  );
}

Future<bool> confirm(
  BuildContext context,
  String heading,
  String detail,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(heading),
        content: SingleChildScrollView(child: Text(detail)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
