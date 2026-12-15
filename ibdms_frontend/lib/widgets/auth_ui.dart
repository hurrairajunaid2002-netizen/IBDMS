/// Shared look of the sign-in and registration screens.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const authRed = Color(0xFFB71C1C);
const authRedDark = Color(0xFF7F1212);
const authInk = Color(0xFF0F172A);
const authMuted = Color(0xFF64748B);
const authLine = Color(0xFFE2E8F0);
const authFill = Color(0xFFF8FAFC);
const authLabel = Color(0xFF334155);
const authHint = Color(0xFF94A3B8);
const authDanger = Color(0xFFEF4444);

enum AuthMode { signIn, register }

/// The IBDMS emblem shown on the login screens.
class LoginLogo extends StatelessWidget {
  const LoginLogo({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      width: height,
      // White tile: the red arc would vanish on the red backgrounds.
      padding: EdgeInsets.all(height * 0.08),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(height * 0.22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.22),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Image.asset(
        'assets/images/login_logo.png',
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'IBDMS logo',
      ),
    );
  }
}

/// Short screens get tighter spacing so the login page needs less scaling.
bool authCompact(BuildContext context) =>
    MediaQuery.sizeOf(context).height < 860;

/// Shows [child] whole on one screen, shrinking it if it is too tall.
///
/// It only scrolls while the keyboard is open, so the focused field and the
/// button stay reachable. [keyboardInset] must be read above the Scaffold.
class FitToScreen extends StatelessWidget {
  const FitToScreen({
    super.key,
    required this.keyboardInset,
    required this.padding,
    required this.child,
    this.maxWidth = 460,
  });

  final double keyboardInset;
  final EdgeInsets padding;
  final double maxWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      // Height without the keyboard, so typing does not shrink the form.
      final height = box.maxHeight + keyboardInset;
      final width = math.min(box.maxWidth - padding.horizontal, maxWidth);
      return SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: SizedBox(
          width: box.maxWidth,
          height: height,
          child: Padding(
            padding: padding,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(width: width, child: child),
            ),
          ),
        ),
      );
    });
  }
}

/// Branded header over a single rounded container that holds the whole form.
class AuthPage extends StatelessWidget {
  const AuthPage({
    super.key,
    required this.child,
    this.below,
    this.onLogoLongPress,
    this.logo,
    this.fitToScreen = false,
    this.topAligned = false,
  });

  final Widget child;
  final Widget? below;
  final VoidCallback? onLogoLongPress;

  /// Replaces the default icon tile above the title.
  final Widget? logo;

  /// Fit the whole page on one screen instead of scrolling.
  final bool fitToScreen;

  /// Website only: start the content at the top so the brand header always
  /// sits on the red band instead of being centred below it.
  final bool topAligned;

  @override
  Widget build(BuildContext context) {
    final compact = fitToScreen && authCompact(context);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Brand(onLongPress: onLogoLongPress, logo: logo),
        SizedBox(height: compact ? 14 : 22),
        Container(
          padding: compact
              ? const EdgeInsets.fromLTRB(20, 14, 20, 16)
              : const EdgeInsets.fromLTRB(20, 20, 20, 22),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(
                color: authInk.withValues(alpha: 0.12),
                blurRadius: 28,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Theme(data: authFormTheme(context), child: child),
          ),
        ),
        if (below != null) ...[
          SizedBox(height: compact ? 6 : 14),
          below!,
        ],
      ],
    );
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      body: Stack(
        children: [
          Container(
            height: 300,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [authRedDark, authRed, Color(0xFFD32F2F)],
              ),
              borderRadius:
                  BorderRadius.vertical(bottom: Radius.circular(32)),
            ),
          ),
          SafeArea(
            child: fitToScreen
                ? FitToScreen(
                    keyboardInset: MediaQuery.viewInsetsOf(context).bottom,
                    padding: EdgeInsets.symmetric(
                        horizontal: 20, vertical: compact ? 10 : 20),
                    child: content,
                  )
                : Align(
                    alignment:
                        topAligned ? Alignment.topCenter : Alignment.center,
                    child: SingleChildScrollView(
                      padding: topAligned
                          ? const EdgeInsets.fromLTRB(20, 32, 20, 20)
                          : const EdgeInsets.all(20),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: content,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand({this.onLongPress, this.logo});

  final VoidCallback? onLongPress;
  final Widget? logo;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        GestureDetector(
          onLongPress: onLongPress,
          child: logo ?? Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: const Icon(Icons.bloodtype, color: authRed, size: 40),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'IBDMS',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w800,
            color: Colors.white,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          'Intelligent Blood Donation Management System',
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 12.5, color: Colors.white.withValues(alpha: 0.85)),
        ),
      ],
    );
  }
}

/// "Sign In | Register" selector at the top of the form.
class AuthModeSwitch extends StatelessWidget {
  const AuthModeSwitch(
      {super.key, required this.current, required this.onSwitch});

  final AuthMode current;

  /// Called when the other option is tapped.
  final VoidCallback onSwitch;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          _option('Sign In', AuthMode.signIn),
          _option('Register', AuthMode.register),
        ],
      ),
    );
  }

  Widget _option(String label, AuthMode mode) {
    final selected = current == mode;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? Colors.white : Colors.transparent,
          elevation: selected ? 2 : 0,
          shadowColor: authInk.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(11),
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: selected ? null : onSwitch,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: selected ? authRed : authMuted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AuthHeading extends StatelessWidget {
  const AuthHeading({super.key, required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title,
            style: const TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                color: authInk,
                letterSpacing: -0.3)),
        const SizedBox(height: 4),
        Text(subtitle,
            style:
                const TextStyle(fontSize: 13, color: authMuted, height: 1.4)),
      ],
    );
  }
}

/// Field and button styling used inside the container.
ThemeData authFormTheme(BuildContext context) {
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: color, width: width),
      );
  return Theme.of(context).copyWith(
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: authFill,
      border: border(authLine),
      enabledBorder: border(authLine),
      focusedBorder: border(authRed, 1.6),
      errorBorder: border(const Color(0xFFEF4444)),
      focusedErrorBorder: border(const Color(0xFFEF4444), 1.6),
      prefixIconColor: authMuted,
      suffixIconColor: authMuted,
      labelStyle: const TextStyle(fontSize: 14, color: authMuted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: authRed,
        foregroundColor: Colors.white,
        disabledBackgroundColor: authRed.withValues(alpha: 0.55),
        minimumSize: const Size.fromHeight(50),
        elevation: 0,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
  );
}

class AuthDivider extends StatelessWidget {
  const AuthDivider(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      const Expanded(child: Divider(color: authLine)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Text(label,
            style: const TextStyle(fontSize: 12, color: authMuted)),
      ),
      const Expanded(child: Divider(color: authLine)),
    ]);
  }
}

/// The four-colour Google "G".
class GoogleMark extends StatelessWidget {
  const GoogleMark({super.key, this.size = 18});

  final double size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _GoogleMarkPainter());
}

class _GoogleMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * 0.2;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    void arc(double from, double sweep, Color color) => canvas.drawArc(
          rect,
          from * math.pi / 180,
          sweep * math.pi / 180,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..color = color,
        );
    arc(-155, 115, const Color(0xFFEA4335)); // top
    arc(155, 50, const Color(0xFFFBBC05)); // left
    arc(45, 110, const Color(0xFF34A853)); // bottom
    arc(0, 45, const Color(0xFF4285F4)); // lower right
    canvas.drawRect(
      Rect.fromLTWH(size.width / 2, size.height / 2 - stroke / 2,
          size.width / 2, stroke),
      Paint()..color = const Color(0xFF4285F4),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Switches between the two screens with a soft fade, so it reads as one form.
Route<void> authRoute(Widget page) => PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => page,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    );

// ── Shared form building blocks ──────────────────────────────────────────────
// Every authentication screen (sign in, register, forgot / reset password)
// is built from these, so fields, notices and buttons look identical.

OutlineInputBorder _authBorder(Color color, [double width = 1]) =>
    OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );

InputDecoration authDecoration({
  required IconData icon,
  String? hint,
  String? helper,
  Widget? suffix,
}) =>
    InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(fontSize: 14, color: authHint),
      helperText: helper,
      helperStyle: const TextStyle(fontSize: 12, color: authMuted),
      errorStyle: const TextStyle(fontSize: 12, color: Color(0xFFB91C1C)),
      counterText: '',
      prefixIcon: Icon(icon, size: 20, color: authMuted),
      suffixIcon: suffix,
      filled: true,
      fillColor: authFill,
      isDense: false,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
      border: _authBorder(authLine),
      enabledBorder: _authBorder(authLine),
      disabledBorder: _authBorder(authLine),
      focusedBorder: _authBorder(authRed, 1.6),
      errorBorder: _authBorder(authDanger),
      focusedErrorBorder: _authBorder(authDanger, 1.6),
    );

/// Label above the field, hint inside, icon at the left.
class AuthLabel extends StatelessWidget {
  const AuthLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w600, color: authLabel)),
      );
}

class AuthField extends StatelessWidget {
  const AuthField({
    super.key,
    required this.label,
    required this.controller,
    required this.icon,
    this.hint,
    this.helper,
    this.obscureText = false,
    this.onToggleObscure,
    this.keyboardType,
    this.textInputAction,
    this.validator,
    this.inputFormatters,
    this.onSubmit,
    this.maxLength,
    this.autofillHints,
    this.textStyle,
    this.textAlign = TextAlign.start,
  });

  final String label;
  final TextEditingController controller;
  final IconData icon;
  final String? hint;
  final String? helper;
  final bool obscureText;

  /// Shows the show / hide password button when given.
  final VoidCallback? onToggleObscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final String? Function(String?)? validator;
  final List<TextInputFormatter>? inputFormatters;
  final void Function(String)? onSubmit;
  final int? maxLength;
  final Iterable<String>? autofillHints;
  final TextStyle? textStyle;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AuthLabel(label),
        TextFormField(
          controller: controller,
          obscureText: obscureText,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          validator: validator,
          inputFormatters: inputFormatters,
          onFieldSubmitted: onSubmit,
          maxLength: maxLength,
          autofillHints: autofillHints,
          textAlign: textAlign,
          style: textStyle ?? const TextStyle(fontSize: 14.5, color: authInk),
          decoration: authDecoration(
            icon: icon,
            hint: hint,
            helper: helper,
            suffix: onToggleObscure == null
                ? null
                : IconButton(
                    tooltip: obscureText ? 'Show password' : 'Hide password',
                    icon: Icon(
                        obscureText ? Icons.visibility_off : Icons.visibility,
                        size: 20),
                    onPressed: onToggleObscure,
                  ),
          ),
        ),
      ],
    );
  }
}

/// A tappable field (date picker, etc.) that looks like [AuthField].
class AuthPickerField extends StatelessWidget {
  const AuthPickerField({
    super.key,
    required this.label,
    required this.icon,
    required this.hint,
    required this.onTap,
    this.value,
    this.trailing = Icons.calendar_today_outlined,
  });

  final String label;
  final IconData icon;
  final String hint;
  final String? value;
  final IconData trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AuthLabel(label),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: InputDecorator(
            decoration: authDecoration(
              icon: icon,
              suffix: Icon(trailing, size: 20, color: authMuted),
            ),
            child: Text(
              value ?? hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 14.5, color: value == null ? authHint : authInk),
            ),
          ),
        ),
      ],
    );
  }
}

/// Selectable pill used for blood group and sex.
class AuthChoice extends StatelessWidget {
  const AuthChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.minWidth = 56,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final double minWidth;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          constraints: BoxConstraints(minWidth: minWidth, minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: selected ? authRed : authFill,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: selected ? authRed : authLine),
          ),
          // Center (not Container.alignment) so the pill keeps its own width.
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(label,
                style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : authLabel)),
          ),
        ),
      ),
    );
  }
}

enum AuthNoticeKind { error, success, info }

/// Inline message above the submit button.
class AuthNotice extends StatelessWidget {
  const AuthNotice(this.message, {super.key, this.kind = AuthNoticeKind.error});
  final String message;
  final AuthNoticeKind kind;

  @override
  Widget build(BuildContext context) {
    final (bg, border, fg, icon) = switch (kind) {
      AuthNoticeKind.error => (
          const Color(0xFFFFF1F2),
          const Color(0xFFFECACA),
          const Color(0xFFB91C1C),
          Icons.error_outline
        ),
      AuthNoticeKind.success => (
          const Color(0xFFF0FDF4),
          const Color(0xFFBBF7D0),
          const Color(0xFF15803D),
          Icons.check_circle_outline
        ),
      AuthNoticeKind.info => (
          const Color(0xFFEFF6FF),
          const Color(0xFFBFDBFE),
          const Color(0xFF1D4ED8),
          Icons.info_outline
        ),
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: fg),
          ),
          const SizedBox(width: 8),
          Expanded(
              child: Text(message,
                  style: TextStyle(fontSize: 13, color: fg, height: 1.35))),
        ],
      ),
    );
  }
}

/// Full-width red submit button with a built-in loading state.
class AuthPrimaryButton extends StatelessWidget {
  const AuthPrimaryButton(
      {super.key,
      required this.label,
      required this.onPressed,
      this.loading = false});
  final String label;
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 50,
      child: ElevatedButton(
        onPressed: loading ? null : onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: authRed,
          foregroundColor: Colors.white,
          disabledBackgroundColor: authRed.withValues(alpha: 0.55),
          disabledForegroundColor: Colors.white,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: loading
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white))
            : Text(label,
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

/// Full-width outlined button (Continue with Google, etc.).
class AuthOutlinedButton extends StatelessWidget {
  const AuthOutlinedButton(
      {super.key,
      required this.label,
      required this.onPressed,
      this.leading,
      this.loading = false});
  final String label;
  final VoidCallback? onPressed;
  final Widget? leading;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 50,
      child: OutlinedButton(
        onPressed: loading ? null : onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: authLabel,
          backgroundColor: Colors.white,
          side: const BorderSide(color: authLine),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: loading
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2))
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (leading != null) ...[leading!, const SizedBox(width: 10)],
                  Flexible(
                    child: Text(label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
      ),
    );
  }
}

/// A row-and-column grid of [AuthChoice] pills with equal widths.
class AuthChoiceGroup extends StatelessWidget {
  const AuthChoiceGroup({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.columns = 4,
  });

  final List<String> options;
  final String? value;
  final ValueChanged<String> onChanged;

  /// Pills per row on roomy screens; fewer on very narrow ones.
  final int columns;

  @override
  Widget build(BuildContext context) {
    const gap = 8.0;
    return LayoutBuilder(builder: (context, box) {
      var cols = columns;
      // Keep every pill at least ~64px wide.
      while (cols > 1 && (box.maxWidth - gap * (cols - 1)) / cols < 64) {
        cols--;
      }
      final width = (box.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final o in options)
            SizedBox(
              width: width,
              child: AuthChoice(
                label: o,
                selected: value == o,
                onTap: () => onChanged(o),
              ),
            ),
        ],
      );
    });
  }
}
