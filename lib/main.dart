import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'src/bridge.dart';
import 'src/connect_page.dart';
import 'src/local_store.dart';
import 'src/paper.dart';
import 'src/shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Bootstrap());
}

class Bootstrap extends StatefulWidget {
  const Bootstrap({super.key});
  @override
  State<Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<Bootstrap> {
  Bridge? _bridge;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final bridge = Bridge(await LocalStore.open());
      if (!mounted) {
        bridge.dispose();
        return;
      }
      setState(() => _bridge = bridge);
      await bridge.initialize();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _bridge?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bridge = _bridge;
    if (bridge != null) return SoluneApp(bridge);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: paperTheme(Brightness.light, 20, MotionSpeed.fast),
      home: Scaffold(
        body: Center(
          child: _failed
              ? FilledButton(
                  onPressed: _start,
                  child: const Text('Повторить запуск'),
                )
              : const BrandMark(size: 53),
        ),
      ),
    );
  }
}

class SoluneApp extends StatelessWidget {
  const SoluneApp(this.bridge, {super.key});
  final Bridge bridge;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: bridge,
    builder: (context, _) {
      final personal = bridge.personal;
      final speed =
          MotionSpeed.values
              .where((it) => it.name == personal['motion'])
              .firstOrNull ??
          MotionSpeed.fast;
      final radius = (personal['radius'] as num?)?.toDouble() ?? 20;
      return MaterialApp(
        title: 'Solune Bridge',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ru'),
        supportedLocales: const [Locale('ru'), Locale('uk'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: paperTheme(Brightness.light, radius, speed),
        darkTheme: paperTheme(Brightness.dark, radius, speed),
        themeAnimationDuration:
            MediaQuery.maybeOf(context)?.disableAnimations == true
            ? Duration.zero
            : Duration(milliseconds: speed.ms),
        themeMode: switch (personal['theme']) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        builder: (context, child) {
          final media = MediaQuery.of(context);
          final scale = (personal['textScale'] as num?)?.toDouble() ?? 1;
          return PaperMotion(
            speed,
            child: MediaQuery(
              data: media.copyWith(
                textScaler: _LocalTextScale(media.textScaler, scale),
              ),
              child: child!,
            ),
          );
        },
        home: bridge.loading
            ? const Scaffold(body: Center(child: BrandMark(size: 53)))
            : bridge.account == null
            ? ConnectPage(bridge)
            : BridgeShell(bridge),
      );
    },
  );
}

class _LocalTextScale extends TextScaler {
  const _LocalTextScale(this.system, this.factor);
  final TextScaler system;
  final double factor;
  @override
  double scale(double fontSize) => system.scale(fontSize) * factor;
  @override
  double get textScaleFactor => scale(14) / 14;
  @override
  bool operator ==(Object other) =>
      other is _LocalTextScale &&
      other.system == system &&
      other.factor == factor;
  @override
  int get hashCode => Object.hash(system, factor);
}
