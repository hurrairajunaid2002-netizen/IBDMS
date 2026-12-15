import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'api_config.dart';
import 'widgets/auth_ui.dart';

/// Two-step forgot-password flow:
///   Step 1 — User enters email → backend sends OTP.
///   Step 2 — User enters the 6-digit OTP + new password → backend resets.
class WebForgotPasswordScreen extends StatefulWidget {
  const WebForgotPasswordScreen({super.key});

  @override
  State<WebForgotPasswordScreen> createState() => _WebForgotPasswordScreenState();
}

class _WebForgotPasswordScreenState extends State<WebForgotPasswordScreen> {
  int _step = 1; // 1 = email entry, 2 = OTP + new password
  final _formKey = GlobalKey<FormState>();

  // Step 1
  final _emailCtrl = TextEditingController();

  // Step 2
  final _otpCtrl = TextEditingController();
  final _newPassCtrl = TextEditingController();
  final _confirmPassCtrl = TextEditingController();

  bool _loading = false;
  bool _obscurePass = true;
  bool _obscureConfirm = true;
  String? _error;
  String? _info;
  String _submittedEmail = '';

  @override
  void dispose() {
    _emailCtrl.dispose();
    _otpCtrl.dispose();
    _newPassCtrl.dispose();
    _confirmPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _requestOtp() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final email = _emailCtrl.text.trim().toLowerCase();
    setState(() { _loading = true; _error = null; _info = null; });

    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/forgot-password'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({'email': email}),
      ).timeout(const Duration(seconds: 12));

      if (!mounted) return;
      // Backend always returns 200 to prevent account enumeration.
      _submittedEmail = email;
      setState(() {
        _step = 2;
        _info = 'A 6-digit OTP has been sent to $email (valid 15 min).';
      });
    } catch (_) {
      setState(() => _error = 'Network error. Check server connection.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resetPassword() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final otp = _otpCtrl.text.trim();
    final pass = _newPassCtrl.text;

    setState(() { _loading = true; _error = null; });

    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/reset-password'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'email': _submittedEmail,
          'otp': otp,
          'new_password': pass,
        }),
      ).timeout(const Duration(seconds: 12));

      if (!mounted) return;
      if (res.statusCode == 200) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Password reset! You can now log in.')),
          );
          Navigator.pop(context);
        }
      } else {
        final data = json.decode(res.body) as Map<String, dynamic>;
        setState(() => _error = data['detail']?.toString() ?? 'Reset failed.');
      }
    } catch (_) {
      setState(() => _error = 'Network error. Check server connection.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static final _emailRe =
      RegExp(r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$');

  void _backToEmail() => setState(() {
        _step = 1;
        _error = null;
        _info = null;
      });

  @override
  Widget build(BuildContext context) {
    final first = _step == 1;
    return AuthPage(
      topAligned: true,
      below: TextButton.icon(
        onPressed: first ? () => Navigator.of(context).maybePop() : _backToEmail,
        icon: const Icon(Icons.arrow_back, size: 16),
        label: Text(first ? 'Back to sign in' : 'Use a different email'),
        style: TextButton.styleFrom(foregroundColor: authMuted),
      ),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'STEP ${first ? 1 : 2} OF 2',
              style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                  color: authRed),
            ),
            const SizedBox(height: 6),
            AuthHeading(
              title: first ? 'Forgot your password?' : 'Set a new password',
              subtitle: first
                  ? 'Enter the email you registered with and we will send you a 6-digit code.'
                  : 'Enter the code we emailed you, then choose a new password.',
            ),
            const SizedBox(height: 22),
            if (first)
              AuthField(
                label: 'Email address',
                hint: 'you@example.com',
                controller: _emailCtrl,
                icon: Icons.email_outlined,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.email],
                onSubmit: (_) => _requestOtp(),
                validator: (v) {
                  if (v == null || v.trim().isEmpty) {
                    return 'Email is required';
                  }
                  if (!_emailRe.hasMatch(v.trim())) return 'Enter a valid email';
                  return null;
                },
              )
            else ...[
              AuthField(
                label: 'Verification code',
                hint: '6-digit code',
                helper: 'Sent to $_submittedEmail',
                controller: _otpCtrl,
                icon: Icons.pin_outlined,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                maxLength: 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                textStyle: const TextStyle(
                    fontSize: 18,
                    letterSpacing: 6,
                    fontWeight: FontWeight.w700,
                    color: authInk),
                validator: (v) => (v ?? '').trim().length == 6
                    ? null
                    : 'Enter the 6-digit code',
              ),
              const SizedBox(height: 16),
              AuthField(
                label: 'New password',
                hint: 'At least 6 characters',
                controller: _newPassCtrl,
                icon: Icons.lock_outline,
                obscureText: _obscurePass,
                onToggleObscure: () =>
                    setState(() => _obscurePass = !_obscurePass),
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.newPassword],
                validator: (v) => (v == null || v.length < 6)
                    ? 'Min 6 characters'
                    : null,
              ),
              const SizedBox(height: 16),
              AuthField(
                label: 'Confirm new password',
                hint: 'Re-enter your new password',
                controller: _confirmPassCtrl,
                icon: Icons.lock_outline,
                obscureText: _obscureConfirm,
                onToggleObscure: () =>
                    setState(() => _obscureConfirm = !_obscureConfirm),
                textInputAction: TextInputAction.done,
                onSubmit: (_) => _resetPassword(),
                validator: (v) =>
                    v != _newPassCtrl.text ? 'Passwords don\'t match' : null,
              ),
            ],
            if (_info != null) ...[
              const SizedBox(height: 16),
              AuthNotice(_info!, kind: AuthNoticeKind.info),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              AuthNotice(_error!),
            ],
            const SizedBox(height: 22),
            AuthPrimaryButton(
              label: first ? 'Send Reset Code' : 'Reset Password',
              loading: _loading,
              onPressed: first ? _requestOtp : _resetPassword,
            ),
          ],
        ),
      ),
    );
  }
}
