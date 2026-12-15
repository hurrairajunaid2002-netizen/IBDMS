import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'api_config.dart';
import 'widgets/auth_ui.dart';
import 'web_signup_screen.dart';
import 'web_app_shell.dart';
import 'admin_dashboard_screen.dart';
import 'widgets/admin_gateway_sheet.dart';
import 'complete_profile_screen.dart';
import 'web_forgot_password_screen.dart';

const _slate900 = Color(0xFF0F172A);
const _slate500 = Color(0xFF64748B);
const _slate100 = Color(0xFFF1F5F9);

// File-scope so both _WebLoginScreenState and _LoginForm can access it.
final _emailRe = RegExp(
    r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$');

class WebLoginScreen extends StatefulWidget {
  const WebLoginScreen({super.key});

  @override
  State<WebLoginScreen> createState() => _WebLoginScreenState();
}

class _WebLoginScreenState extends State<WebLoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  bool _loading = false;
  bool _googleLoading = false;
  bool _obscurePass = true;
  String? _error;

  static const _webClientId =
      '162061946822-5bapdpta1k3kjt240ub1pi9rugtm9pte.apps.googleusercontent.com';
  static const _androidServerClientId =
      '162061946822-kuokvhgaomuve1g0epevt8vshgvn8goi.apps.googleusercontent.com';

  static final GoogleSignIn _gsi = GoogleSignIn(
    clientId: kIsWeb ? _webClientId : null,
    scopes: ['openid', 'email', 'profile'],
    serverClientId: kIsWeb ? null : _androidServerClientId,
  );


  @override
  void dispose() {
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  void _enterApp(Map<String, dynamic> data) {
    if (!mounted) return;
    final token = (data['access_token'] as String? ?? '').trim();
    if (token.isEmpty) {
      setState(() => _error = 'Login succeeded but no token returned.');
      return;
    }
    final role = data['role'] as String? ?? 'Unassigned';
    final name = data['full_name'] as String? ?? _emailCtrl.text;
    final needsProfile = data['needs_profile'] as bool? ?? false;
    final needsRoleSelection =
        data['needs_role_selection'] as bool? ?? role == 'Unassigned';

    if (needsProfile) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => CompleteProfileScreen(token: token, userName: name),
      ));
      return;
    }
    if (role == 'Administrator') {
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => AdminDashboardScreen(token: token, adminName: name),
      ));
      return;
    }
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      builder: (_) => WebAppShell(
        token: token,
        role: role,
        userName: name,
        needsRoleSelection: needsRoleSelection,
      ),
    ));
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() { _loading = true; _error = null; });
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/login'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'email': _emailCtrl.text.trim().toLowerCase(),
          'password': _passCtrl.text,
        }),
      ).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (res.statusCode == 200) {
        _enterApp(json.decode(res.body) as Map<String, dynamic>);
      } else {
        final body = json.decode(res.body) as Map<String, dynamic>;
        setState(() => _error = body['detail']?.toString() ?? 'Login failed.');
      }
    } catch (_) {
      setState(() => _error = 'Cannot reach server. Check your connection.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _googleSignIn() async {
    setState(() { _googleLoading = true; _error = null; });
    try {
      try { await _gsi.signOut(); } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final account = await _gsi.signIn();
      if (account == null) { setState(() => _googleLoading = false); return; }

      final auth = await account.authentication;
      final idToken = auth.idToken;
      final accessToken = auth.accessToken;

      if (idToken == null && accessToken == null) {
        setState(() { _googleLoading = false; _error = 'Could not retrieve Google token.'; });
        return;
      }

      final endpoint = idToken != null
          ? '${ApiConfig.baseUrl}/api/auth/google'
          : '${ApiConfig.baseUrl}/api/auth/google-web';
      final body = idToken != null
          ? json.encode({'id_token': idToken})
          : json.encode({'access_token': accessToken});

      final res = await http.post(
        Uri.parse(endpoint),
        headers: {'Content-Type': 'application/json'},
        body: body,
      ).timeout(const Duration(seconds: 15));

      if (!mounted) return;
      if (res.statusCode == 200) {
        _enterApp(json.decode(res.body) as Map<String, dynamic>);
      } else {
        final b = json.decode(res.body) as Map<String, dynamic>;
        setState(() => _error = b['detail']?.toString() ?? 'Google login failed.');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Google Sign-In error: ${e.toString().split('\n').first}');
    } finally {
      if (mounted) setState(() => _googleLoading = false);
    }
  }

  void _togglePass() => setState(() => _obscurePass = !_obscurePass);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _slate100,
      body: LayoutBuilder(builder: (context, constraints) {
        final wide = constraints.maxWidth > 900;
        if (wide) return _DesktopLayout(state: this);
        return _MobileLayout(
          state: this,
          // Read here, above the Scaffold, which hides it from its body.
          keyboardInset: MediaQuery.viewInsetsOf(this.context).bottom,
        );
      }),
    );
  }
}

// ── Desktop 2-column layout ───────────────────────────────────────────────────

class _DesktopLayout extends StatelessWidget {
  final _WebLoginScreenState state;
  const _DesktopLayout({required this.state});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // Left branding panel
        Expanded(
          flex: 5,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF7F1D1D), Color(0xFFDC2626), Color(0xFFB91C1C)],
              ),
            ),
            padding: const EdgeInsets.all(56),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Back to site
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: Row(children: [
                    const Icon(Icons.arrow_back_ios, color: Colors.white54, size: 14),
                    const SizedBox(width: 4),
                    Text('Back to site',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 13)),
                  ]),
                ),
                const Spacer(),
                // Logo
                Row(children: [
                  const LoginLogo(height: 72),
                  const SizedBox(width: 14),
                  const Text('IBDMS',
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Colors.white)),
                ]),
                const SizedBox(height: 32),
                const Text(
                  'Saving lives through\nsmart blood coordination.',
                  style: TextStyle(
                    fontSize: 36, fontWeight: FontWeight.w800,
                    color: Colors.white, height: 1.2, letterSpacing: -0.8,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'A blood donor network for Pakistan.\nGPS-based matching and emergency alerts.',
                  style: TextStyle(
                    fontSize: 15, color: Colors.white.withValues(alpha: 0.8), height: 1.6,
                  ),
                ),
                const SizedBox(height: 48),
                for (final (icon, text) in const [
                  (Icons.location_on_outlined, 'Finds compatible donors near you'),
                  (Icons.health_and_safety_outlined, 'Eligibility check for donors aged 18–49'),
                  (Icons.pin_outlined, 'Donations confirmed with a one-time code'),
                  (Icons.event_available_outlined, '56-day recovery period applied automatically'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Row(children: [
                      Icon(icon, color: Colors.white, size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(text,
                            style: TextStyle(
                                fontSize: 14,
                                color: Colors.white.withValues(alpha: 0.9))),
                      ),
                    ]),
                  ),
                const Spacer(),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),

        // Right form panel
        Expanded(
          flex: 4,
          child: Container(
            color: Colors.white,
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 56, vertical: 48),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: _LoginForm(state: state),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ── Mobile compact layout ─────────────────────────────────────────────────────

class _MobileLayout extends StatelessWidget {
  final _WebLoginScreenState state;
  final double keyboardInset;
  const _MobileLayout({required this.state, required this.keyboardInset});

  @override
  Widget build(BuildContext context) {
    final compact = authCompact(context);
    return FitToScreen(
      keyboardInset: keyboardInset,
      maxWidth: 520,
      padding: EdgeInsets.symmetric(horizontal: 24, vertical: compact ? 12 : 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const LoginLogo(height: 64),
            const SizedBox(width: 12),
            const Text('IBDMS', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: _slate900)),
          ]),
          SizedBox(height: compact ? 16 : 36),
          _LoginForm(state: state),
        ],
      ),
    );
  }
}

// ── Shared login form ─────────────────────────────────────────────────────────

class _LoginForm extends StatelessWidget {
  final _WebLoginScreenState state;
  const _LoginForm({required this.state});

  @override
  Widget build(BuildContext context) {
    // Only the narrow layout is tightened; desktop keeps its spacing.
    final compact =
        authCompact(context) && MediaQuery.sizeOf(context).width <= 900;
    return Form(
      key: state._formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AuthModeSwitch(
            current: AuthMode.signIn,
            onSwitch: () => Navigator.of(context)
                .pushReplacement(authRoute(const WebSignupScreen())),
          ),
          SizedBox(height: compact ? 14 : 24),
          const AuthHeading(
            title: 'Welcome back',
            subtitle: 'Sign in to request blood or respond as a donor.',
          ),
          SizedBox(height: compact ? 14 : 32),

          AuthField(
            label: 'Email address',
            hint: 'you@example.com',
            controller: state._emailCtrl,
            icon: Icons.email_outlined,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.email],
            validator: (v) {
              if (v == null || v.trim().isEmpty) return 'Email is required';
              if (!_emailRe.hasMatch(v.trim())) return 'Enter a valid email';
              return null;
            },
          ),
          const SizedBox(height: 16),
          AuthField(
            label: 'Password',
            hint: 'Enter your password',
            controller: state._passCtrl,
            icon: Icons.lock_outline,
            obscureText: state._obscurePass,
            onToggleObscure: state._togglePass,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            validator: (v) =>
                (v == null || v.length < 6) ? 'Min 6 characters' : null,
            onSubmit: (_) => state._login(),
          ),

          // Forgot password
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const WebForgotPasswordScreen())),
              style: TextButton.styleFrom(
                  foregroundColor: authRed,
                  padding: const EdgeInsets.symmetric(vertical: 4)),
              child: const Text('Forgot password?',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(height: 4),

          if (state._error != null) ...[
            AuthNotice(state._error!),
            const SizedBox(height: 12),
          ],

          AuthPrimaryButton(
            label: 'Sign In',
            loading: state._loading,
            onPressed: state._login,
          ),
          SizedBox(height: compact ? 12 : 20),
          const AuthDivider('or continue with'),
          SizedBox(height: compact ? 12 : 20),
          AuthOutlinedButton(
            label: 'Continue with Google',
            loading: state._googleLoading,
            onPressed: state._googleSignIn,
            leading: const GoogleMark(size: 18),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: () => AdminGatewaySheet.show(context),
            icon: Icon(Icons.admin_panel_settings_outlined,
                size: 18, color: _slate500),
            label: Text(
              'Administrator access',
              style: TextStyle(fontSize: 13, color: _slate500),
            ),
          ),
        ],
      ),
    );
  }
}
