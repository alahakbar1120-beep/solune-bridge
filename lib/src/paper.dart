import 'package:material_ui/material_ui.dart';

enum MotionSpeed {
  instant('Мгновенно', 0),
  fast('Быстро', 160),
  normal('Обычно', 240),
  smooth('Плавно', 340);

  const MotionSpeed(this.label, this.ms);
  final String label;
  final int ms;
}

class PaperMotion extends InheritedWidget {
  const PaperMotion(this.speed, {required super.child, super.key});
  final MotionSpeed speed;
  static Duration of(BuildContext context) {
    if (MediaQuery.maybeOf(context)?.disableAnimations == true) {
      return Duration.zero;
    }
    return Duration(
      milliseconds:
          context.dependOnInheritedWidgetOfExactType<PaperMotion>()?.speed.ms ??
          MotionSpeed.fast.ms,
    );
  }

  @override
  bool updateShouldNotify(PaperMotion oldWidget) => speed != oldWidget.speed;
}

class PaperColors extends ThemeExtension<PaperColors> {
  const PaperColors(
    this.panel,
    this.line,
    this.rail,
    this.highlight,
    this.success,
  );
  final Color panel, line, rail, highlight, success;

  static PaperColors of(BuildContext context) =>
      Theme.of(context).extension<PaperColors>()!;
  @override
  PaperColors copyWith() => this;
  @override
  PaperColors lerp(PaperColors? other, double t) {
    if (other == null) return this;
    return PaperColors(
      Color.lerp(panel, other.panel, t)!,
      Color.lerp(line, other.line, t)!,
      Color.lerp(rail, other.rail, t)!,
      Color.lerp(highlight, other.highlight, t)!,
      Color.lerp(success, other.success, t)!,
    );
  }
}

const _accent = Color(0xffd97757);
const _accentText = Color(0xff151515);

ThemeData paperTheme(Brightness brightness, double radius, MotionSpeed motion) {
  final dark = brightness == Brightness.dark;
  final background = dark ? const Color(0xff151515) : const Color(0xfff9f9f7);
  final panel = dark ? const Color(0xff20201f) : const Color(0xfffefefe);
  final line = dark ? const Color(0xff3d3d3a) : const Color(0xffd2d2cc);
  final colors =
      ColorScheme.fromSeed(seedColor: _accent, brightness: brightness).copyWith(
        primary: dark ? _accent : const Color(0xff9a432d),
        onPrimary: dark ? _accentText : Colors.white,
        primaryContainer: dark
            ? const Color(0xff523021)
            : const Color(0xfff6e7df),
        onPrimaryContainer: dark
            ? const Color(0xffffc9b5)
            : const Color(0xff73331f),
        surface: background,
        surfaceContainerLowest: background,
        surfaceContainerLow: panel,
        surfaceContainer: panel,
        surfaceContainerHigh: panel,
        surfaceContainerHighest: panel,
        surfaceTint: Colors.transparent,
        onSurface: dark ? const Color(0xfff9f9f7) : const Color(0xff151515),
        onSurfaceVariant: dark
            ? const Color(0xffc2c2bd)
            : const Color(0xff555551),
        outline: dark ? const Color(0xff8e8e88) : const Color(0xff73736e),
        outlineVariant: line,
      );
  final paper = PaperColors(
    panel,
    line,
    panel,
    dark ? const Color(0xff492e22) : const Color(0xfff6e5d8),
    dark ? const Color(0xffa2c9a2) : const Color(0xff375e40),
  );
  final shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(radius),
  );
  final base = ThemeData(colorScheme: colors, useMaterial3: true);
  return base.copyWith(
    extensions: [paper],
    scaffoldBackgroundColor: colors.surface,
    textTheme: base.textTheme
        .copyWith(
          headlineLarge: const TextStyle(
            fontSize: 38,
            fontWeight: FontWeight.w700,
            letterSpacing: -1.55,
          ),
          headlineMedium: const TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            letterSpacing: -.65,
          ),
          titleLarge: const TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w700,
            letterSpacing: -.3,
          ),
          titleMedium: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
          bodyMedium: const TextStyle(fontSize: 15, height: 1.42),
          bodySmall: const TextStyle(fontSize: 13, height: 1.35),
        )
        .apply(bodyColor: colors.onSurface, displayColor: colors.onSurface),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: _accent,
        foregroundColor: _accentText,
        minimumSize: const Size(64, 52),
        shape: shape,
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 50),
        shape: shape,
        side: BorderSide(color: paper.line),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: paper.panel,
      contentPadding: const EdgeInsets.all(17),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: paper.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: paper.line),
      ),
    ),
    dividerColor: paper.line,
    dialogTheme: DialogThemeData(backgroundColor: paper.panel, shape: shape),
    popupMenuTheme: PopupMenuThemeData(
      color: paper.panel,
      shape: shape,
      elevation: 5,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: paper.panel,
      surfaceTintColor: Colors.transparent,
      indicatorColor: colors.primaryContainer,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: colors.onSurface,
      contentTextStyle: TextStyle(color: paper.panel),
      shape: shape,
    ),
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final platform in TargetPlatform.values)
          platform: PaperPageTransition(motion),
      },
    ),
  );
}

class PaperPageTransition extends PageTransitionsBuilder {
  const PaperPageTransition(this.speed);
  final MotionSpeed speed;
  @override
  Duration get transitionDuration => Duration(milliseconds: speed.ms);
  @override
  Duration get reverseTransitionDuration => transitionDuration;
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (PaperMotion.of(context) == Duration.zero) return child;
    final eased = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    return FadeTransition(
      opacity: eased,
      child: SlideTransition(
        position: eased.drive(
          Tween(begin: const Offset(0, .022), end: Offset.zero),
        ),
        child: child,
      ),
    );
  }
}

Future<T?> paperDialog<T>(BuildContext context, WidgetBuilder builder) =>
    showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: PaperMotion.of(context),
      pageBuilder: (context, animation, secondaryAnimation) => builder(context),
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final eased = animation.drive(CurveTween(curve: Curves.easeOutCubic));
        return FadeTransition(
          opacity: eased,
          child: ScaleTransition(
            scale: eased.drive(Tween(begin: .975, end: 1.0)),
            child: child,
          ),
        );
      },
    );

class BrandMark extends StatelessWidget {
  const BrandMark({this.size = 48, super.key});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _accent,
        borderRadius: BorderRadius.circular(size * .28),
      ),
      child: CustomPaint(painter: _BridgeGlyph(_accentText)),
    );
  }
}

class _BridgeGlyph extends CustomPainter {
  const _BridgeGlyph(this.ink);
  final Color ink;
  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 48;
    canvas.scale(scale);
    final stroke = Paint()
      ..color = ink
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    canvas.drawPath(
      Path()
        ..moveTo(11, 19)
        ..lineTo(34, 19)
        ..lineTo(28.5, 13.5),
      stroke,
    );
    canvas.drawPath(
      Path()
        ..moveTo(37, 29)
        ..lineTo(14, 29)
        ..lineTo(19.5, 34.5),
      stroke,
    );
  }

  @override
  bool shouldRepaint(_BridgeGlyph oldDelegate) => ink != oldDelegate.ink;
}

class PaperPanel extends StatelessWidget {
  const PaperPanel({
    required this.child,
    this.padding,
    this.radius = 20,
    super.key,
  });
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final paper = PaperColors.of(context);
    return Material(
      color: paper.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: paper.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: padding == null ? child : Padding(padding: padding!, child: child),
    );
  }
}
