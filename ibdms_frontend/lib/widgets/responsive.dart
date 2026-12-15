import 'package:flutter/material.dart';

/// Screen-size helpers shared by the website layouts.
class Responsive {
  static const double phone = 600;
  static const double tablet = 900;
  static const double desktop = 1200;

  static bool isPhone(BuildContext c) => MediaQuery.sizeOf(c).width < phone;
  static bool isTablet(BuildContext c) {
    final w = MediaQuery.sizeOf(c).width;
    return w >= phone && w < tablet;
  }

  /// Page padding that grows with the screen.
  static double pagePadding(BuildContext c) {
    final w = MediaQuery.sizeOf(c).width;
    if (w < phone) return 16;
    if (w < tablet) return 24;
    return 32;
  }
}

/// Centres [child] and keeps it from stretching across wide screens.
class MaxWidth extends StatelessWidget {
  final double maxWidth;
  final Widget child;
  final AlignmentGeometry alignment;
  const MaxWidth({
    super.key,
    required this.child,
    this.maxWidth = 560,
    this.alignment = Alignment.topCenter,
  });

  @override
  Widget build(BuildContext context) => Align(
        alignment: alignment,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      );
}
