import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'api_config.dart';
import 'utils/eligibility_answers.dart';
import 'utils/phone.dart';
import 'widgets/auth_ui.dart';
import 'web_login_screen.dart';

const _red = Color(0xFFDC2626);
const _slate900 = Color(0xFF0F172A);

class WebSignupScreen extends StatefulWidget {
  const WebSignupScreen({super.key});

  @override
  State<WebSignupScreen> createState() => _WebSignupScreenState();
}

class _WebSignupScreenState extends State<WebSignupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();

  String? _bloodGroup;
  String? _gender; // 'Male' or 'Female'
  DateTime? _dob;
  bool _loading = false;
  bool _obscurePass = true;
  bool _obscureConfirm = true;
  String? _error;
  String? _success;

  static const _bloodGroups = ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'];

  @override
  void dispose() {
    _nameCtrl.dispose(); _emailCtrl.dispose(); _phoneCtrl.dispose();
    _passCtrl.dispose(); _confirmCtrl.dispose(); _weightCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDob() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dob ?? DateTime(now.year - 25),
      firstDate: DateTime(1900),
      lastDate: now,
    );
    if (picked != null && mounted) setState(() => _dob = picked);
  }

  Future<Position?> _getLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }
      return await Geolocator.getCurrentPosition(
              desiredAccuracy: LocationAccuracy.medium)
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      return null;
    }
  }

  Future<void> _register() async {
    if (!_formKey.currentState!.validate()) return;
    if (_bloodGroup == null) {
      setState(() => _error = 'Please select your blood group.');
      return;
    }
    if (_gender == null) {
      setState(() => _error = 'Please select your sex.');
      return;
    }
    if (_dob == null) {
      setState(() => _error = 'Please select your date of birth.');
      return;
    }
    setState(() { _loading = true; _error = null; _success = null; });
    final pos = await _getLocation();
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/register'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'full_name': _nameCtrl.text.trim(),
          'email': _emailCtrl.text.trim().toLowerCase(),
          'phone_number': _phoneCtrl.text.trim(),
          'password': _passCtrl.text,
          'blood_group': _bloodGroup,
          'weight_kg': parseWeightKg(_weightCtrl.text).value,
          'gender': _gender,
          'dob': '${_dob!.year}-${_dob!.month.toString().padLeft(2, '0')}-'
              '${_dob!.day.toString().padLeft(2, '0')}',
          // Same as the app: real position if allowed, otherwise Karachi.
          'gps_latitude': pos?.latitude ?? 24.8607,
          'gps_longitude': pos?.longitude ?? 67.0011,
        }),
      ).timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (res.statusCode == 201) {
        setState(() => _success = 'Account created! You can now sign in.');
        await Future.delayed(const Duration(seconds: 2));
        if (mounted) {
          Navigator.of(context).pushReplacement(
              MaterialPageRoute(builder: (_) => const WebLoginScreen()));
        }
      } else {
        final b = json.decode(res.body) as Map<String, dynamic>;
        setState(() => _error = b['detail']?.toString() ?? 'Registration failed.');
      }
    } catch (_) {
      setState(() => _error = 'Cannot reach server. Check your connection.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _togglePass() => setState(() => _obscurePass = !_obscurePass);
  void _toggleConfirm() => setState(() => _obscureConfirm = !_obscureConfirm);
  void _setBloodGroup(String v) => setState(() => _bloodGroup = v);
  void _setGender(String v) => setState(() => _gender = v);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: LayoutBuilder(builder: (context, constraints) {
        if (constraints.maxWidth > 900) return _DesktopLayout(state: this);
        return _MobileLayout(state: this);
      }),
    );
  }
}

class _DesktopLayout extends StatelessWidget {
  final _WebSignupScreenState state;
  const _DesktopLayout({required this.state});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // Left branding panel
        Expanded(
          flex: 4,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF0F172A), Color(0xFF1E293B), Color(0xFF334155)],
              ),
            ),
            padding: const EdgeInsets.all(56),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: Row(children: [
                    const Icon(Icons.arrow_back_ios, color: Colors.white54, size: 14),
                    const SizedBox(width: 4),
                    Text('Back', style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 13)),
                  ]),
                ),
                const Spacer(),
                Row(children: [
                  const LoginLogo(height: 72),
                  const SizedBox(width: 14),
                  const Text('IBDMS',
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Colors.white)),
                ]),
                const SizedBox(height: 32),
                const Text(
                  'Join Pakistan\'s blood\ndonor network today.',
                  style: TextStyle(
                    fontSize: 34, fontWeight: FontWeight.w800, color: Colors.white,
                    height: 1.2, letterSpacing: -0.8,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'Register once. Save lives forever.\nYour blood type profile activates automatic emergency matching.',
                  style: TextStyle(fontSize: 14, color: Colors.white.withValues(alpha: 0.75), height: 1.65),
                ),
                const SizedBox(height: 48),
                ...[
                  _BenefitRow(Icons.bolt_rounded, 'Instant emergency matching'),
                  _BenefitRow(Icons.location_on_outlined, 'GPS-based nearby donors'),
                  _BenefitRow(Icons.notifications_outlined, 'Push alerts for your area'),
                  _BenefitRow(Icons.smart_toy_outlined, 'AI chatbot guidance 24/7'),
                ],
                const Spacer(),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                  ),
                  child: Row(children: [
                    const Icon(Icons.shield_outlined, color: Colors.white70, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Your data is protected. We never share personal information without consent.',
                        style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.7), height: 1.5),
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),

        // Right form
        Expanded(
          flex: 5,
          child: Container(
            color: Colors.white,
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 56, vertical: 48),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: _SignupForm(state: state),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _BenefitRow extends StatelessWidget {
  final IconData icon;
  final String text;
  const _BenefitRow(this.icon, this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(children: [
        Container(
          width: 28, height: 28,
          decoration: BoxDecoration(
            color: _red.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(icon, color: Colors.white, size: 15),
        ),
        const SizedBox(width: 12),
        Text(text, style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.85))),
      ]),
    );
  }
}

class _MobileLayout extends StatelessWidget {
  final _WebSignupScreenState state;
  const _MobileLayout({required this.state});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
        children: [
          const SizedBox(height: 40),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const LoginLogo(height: 64),
            const SizedBox(width: 12),
            const Text('IBDMS', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: _slate900)),
          ]),
          const SizedBox(height: 36),
          _SignupForm(state: state),
        ],
      ),
    );
  }
}

class _SignupForm extends StatelessWidget {
  final _WebSignupScreenState state;
  const _SignupForm({required this.state});

  @override
  Widget build(BuildContext context) {
    return Form(
      key: state._formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AuthModeSwitch(
            current: AuthMode.register,
            onSwitch: () => Navigator.of(context)
                .pushReplacement(authRoute(const WebLoginScreen())),
          ),
          const SizedBox(height: 24),
          const AuthHeading(
            title: 'Create your account',
            subtitle: 'One account for requesting blood and donating.',
          ),
          const SizedBox(height: 24),

          // Name + Email
          _pair(
            AuthField(
              label: 'Full name',
              hint: 'e.g. Ali Khan',
              controller: state._nameCtrl,
              icon: Icons.person_outline,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.name],
              validator: (v) => (v == null || v.trim().length < 3)
                  ? 'Enter at least 3 characters'
                  : null,
            ),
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
          ),
          const SizedBox(height: 16),

          // Phone + weight
          _pair(
            AuthField(
              label: 'Phone number',
              hint: '03XXXXXXXXX',
              controller: state._phoneCtrl,
              icon: Icons.phone_outlined,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.next,
              inputFormatters: mobileInputFormatters,
              autofillHints: const [AutofillHints.telephoneNumber],
              validator: pakistaniMobileError,
            ),
            AuthField(
              label: 'Weight (kg)',
              hint: 'e.g. 70',
              controller: state._weightCtrl,
              icon: Icons.monitor_weight_outlined,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              validator: weightFieldError,
            ),
          ),
          const SizedBox(height: 16),

          // Date of birth (decides donor age eligibility)
          AuthPickerField(
            label: 'Date of birth',
            hint: 'Select your date of birth',
            icon: Icons.cake_outlined,
            value: state._dob == null
                ? null
                : '${state._dob!.day}/${state._dob!.month}/${state._dob!.year}',
            onTap: state._pickDob,
          ),
          const SizedBox(height: 16),

          // Blood group
          const AuthLabel('Blood group'),
          AuthChoiceGroup(
            options: _WebSignupScreenState._bloodGroups,
            value: state._bloodGroup,
            onChanged: state._setBloodGroup,
          ),
          const SizedBox(height: 16),

          // Sex
          const AuthLabel('Sex'),
          AuthChoiceGroup(
            options: const ['Male', 'Female'],
            columns: 2,
            value: state._gender,
            onChanged: state._setGender,
          ),
          const SizedBox(height: 16),

          // Passwords
          _pair(
            AuthField(
              label: 'Password',
              hint: 'At least 6 characters',
              controller: state._passCtrl,
              icon: Icons.lock_outline,
              obscureText: state._obscurePass,
              onToggleObscure: state._togglePass,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.newPassword],
              validator: (v) => (v == null || v.length < 6)
                  ? 'Min 6 characters'
                  : null,
            ),
            AuthField(
              label: 'Confirm password',
              hint: 'Repeat password',
              controller: state._confirmCtrl,
              icon: Icons.lock_outline,
              obscureText: state._obscureConfirm,
              onToggleObscure: state._toggleConfirm,
              textInputAction: TextInputAction.done,
              validator: (v) =>
                  v != state._passCtrl.text ? 'Passwords don\'t match' : null,
            ),
          ),
          const SizedBox(height: 22),

          if (state._error != null) ...[
            AuthNotice(state._error!),
            const SizedBox(height: 12),
          ],
          if (state._success != null) ...[
            AuthNotice(state._success!, kind: AuthNoticeKind.success),
            const SizedBox(height: 12),
          ],

          AuthPrimaryButton(
            label: 'Create Account',
            loading: state._loading,
            onPressed: state._register,
          ),
        ],
      ),
    );
  }

  /// Two fields side by side when there is room, stacked otherwise.
  Widget _pair(Widget a, Widget b) => LayoutBuilder(builder: (context, box) {
        if (box.maxWidth > 400) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: a),
              const SizedBox(width: 14),
              Expanded(child: b),
            ],
          );
        }
        return Column(children: [a, const SizedBox(height: 16), b]);
      });
}

final _emailRe = RegExp(r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$');
