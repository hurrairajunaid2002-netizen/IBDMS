import 'package:flutter/material.dart';

import '../utils/eligibility_answers.dart';

/// Mandatory donor-eligibility questionnaire.
///
/// Shown whenever a user switches to / enrols in the Donor section. The user
/// MUST answer every critical criterion before they can join the active
/// matching pool. The questions mirror the chatbot's guided eligibility flow:
///   • Age 18–49          • Weight ≥ 50 kg
///   • No donation in the last 56 days (health-recovery deferral)
///   • No fever / infection in the past 7 days
///   • No major surgery / transfusion in the last 12 months
///   • Not pregnant or breastfeeding
///   • No tattoo / piercing in the last 6 months
///   • No HIV / hepatitis B or C (permanent deferral)
///
/// On success it pops with the enrolment payload (ready to POST to
/// `/api/donor/enroll`). On a disqualifying answer it blocks submission and
/// explains why. The server re-validates the same criteria.
class DonorEligibilityForm extends StatefulWidget {
  /// The user's registered sex ('Male'/'Female'), used to pre-select and to
  /// decide which sex-specific questions appear. Null → the user picks here.
  final String? gender;

  /// Values already on file, used to pre-fill the form.
  final String? initialDob;
  final String? initialBloodGroup;

  const DonorEligibilityForm(
      {super.key, this.gender, this.initialDob, this.initialBloodGroup});

  /// Opens the questionnaire as a modal sheet. Returns the enrolment payload
  /// when the user is eligible and confirms, or `null` if they cancel.
  static Future<Map<String, dynamic>?> show(BuildContext context,
      {String? gender, String? initialDob, String? initialBloodGroup}) {
    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DonorEligibilityForm(
          gender: gender,
          initialDob: initialDob,
          initialBloodGroup: initialBloodGroup),
    );
  }

  @override
  State<DonorEligibilityForm> createState() => _DonorEligibilityFormState();
}

const _red = Color(0xFFDC2626);
const _redDark = Color(0xFFB91C1C);
const _text = Color(0xFF1E293B);
const _muted = Color(0xFF64748B);

class _DonorEligibilityFormState extends State<DonorEligibilityForm> {
  static const _bloodGroups = ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'];

  String? _bloodGroup;
  final _weightCtrl = TextEditingController();
  final _dobCtrl = TextEditingController();

  // Biological sex — pre-filled from registration; decides female questions.
  String? _sex; // 'Male' or 'Female'

  // Critical yes/no criteria asked of EVERY donor — null until answered.
  final Map<String, bool?> _answers = {
    'donated_recently': null,
    'recent_illness': null,
    'recent_surgery_or_transfusion': null,
    'recent_tattoo_or_piercing': null,
    'chronic_bloodborne_infection': null,
  };

  // Female-only criteria — only asked / evaluated when _sex == 'Female'.
  final Map<String, bool?> _femaleAnswers = {
    'pregnant': null,
    'breastfeeding': null,
    'recent_childbirth': null,
  };

  String? _blocker;

  // Questions asked of every donor.
  static const List<(String, String)> _questions = [
    ('donated_recently',
        'Have you donated blood in the last 56 days? (A normal blood donation, '
            'not only platelets or plasma)'),
    ('recent_illness',
        'In the past 7 days, have you had a fever, cold/flu, or active infection?'),
    ('recent_surgery_or_transfusion',
        'Have you had major surgery or a blood transfusion in the last 12 months?'),
    ('recent_tattoo_or_piercing',
        'Have you had a tattoo or piercing in the last 6 months?'),
    ('chronic_bloodborne_infection',
        'Have you ever tested positive for HIV or hepatitis B/C?'),
  ];

  // Questions asked of female donors only.
  static const List<(String, String)> _femaleQuestions = [
    ('pregnant', 'Are you currently pregnant?'),
    ('breastfeeding', 'Are you currently breastfeeding?'),
    ('recent_childbirth', 'Have you given birth in the last 6 months?'),
  ];

  @override
  void initState() {
    super.initState();
    _dobCtrl.text = widget.initialDob ?? '';
    if (_bloodGroups.contains(widget.initialBloodGroup)) {
      _bloodGroup = widget.initialBloodGroup;
    }
    final g = widget.gender?.trim().toLowerCase();
    if (g == 'male') {
      _sex = 'Male';
    } else if (g == 'female') {
      _sex = 'Female';
    }
  }

  @override
  void dispose() {
    _weightCtrl.dispose();
    _dobCtrl.dispose();
    super.dispose();
  }

  Widget _sexChoice(String label) {
    final selected = _sex == label;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() {
          _sex = label;
          _blocker = null;
        }),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? _red.withValues(alpha: 0.1) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? _red : const Color(0xFFCBD5E1),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? _redDark : _muted,
            ),
          ),
        ),
      ),
    );
  }

  int? _ageFromDob() {
    try {
      final dob = DateTime.parse(_dobCtrl.text.trim());
      final now = DateTime.now();
      var age = now.year - dob.year;
      if (now.month < dob.month ||
          (now.month == dob.month && now.day < dob.day)) {
        age--;
      }
      return age;
    } catch (_) {
      return null;
    }
  }

  /// Returns a rejection reason, or null if the donor qualifies.
  String? _evaluate() {
    if (_bloodGroup == null) return 'Please select your blood group.';
    if (_sex == null) return 'Please select your sex.';

    final age = _ageFromDob();
    if (age == null) return 'Enter your date of birth as YYYY-MM-DD.';
    if (age < 18 || age >= 50) {
      return 'Donor age must be between 18 and 49 years (you are $age).';
    }

    final entered = parseWeightKg(_weightCtrl.text);
    if (!entered.isValid) return entered.error!.replaceAll('**', '');
    final weight = entered.value!;
    if (weight < 50) return 'Minimum donor weight is 50 kg.';

    if (_answers.values.any((v) => v == null)) {
      return 'Please answer every eligibility question.';
    }
    if (_sex == 'Female' && _femaleAnswers.values.any((v) => v == null)) {
      return 'Please answer every eligibility question.';
    }

    if (_answers['donated_recently'] == true) {
      return 'You must wait at least 56 days between normal blood donations.';
    }
    if (_answers['recent_illness'] == true) {
      return 'A fever or active infection in the past 7 days disqualifies '
          'donation. Please recover fully and try again.';
    }
    if (_answers['recent_surgery_or_transfusion'] == true) {
      return 'Recent surgery or a transfusion in the last 12 months requires '
          'medical clearance before you can donate.';
    }
    if (_answers['recent_tattoo_or_piercing'] == true) {
      return 'A tattoo or piercing in the last 6 months requires a deferral.';
    }
    if (_answers['chronic_bloodborne_infection'] == true) {
      return 'Donors with HIV or hepatitis B/C are not eligible to donate blood.';
    }

    if (_sex == 'Female') {
      if (_femaleAnswers['pregnant'] == true) {
        return 'Pregnant donors are temporarily deferred.';
      }
      if (_femaleAnswers['breastfeeding'] == true) {
        return 'Breastfeeding donors are temporarily deferred until about '
            '6 months after weaning.';
      }
      if (_femaleAnswers['recent_childbirth'] == true) {
        return 'Donors who gave birth in the last 6 months are temporarily '
            'deferred.';
      }
    }
    return null;
  }

  void _submit() {
    final reason = _evaluate();
    if (reason != null) {
      setState(() => _blocker = reason);
      return;
    }
    final isFemale = _sex == 'Female';
    Navigator.pop(context, <String, dynamic>{
      'blood_group': _bloodGroup,
      'weight_kg': parseWeightKg(_weightCtrl.text).value,
      'dob': _dobCtrl.text.trim(),
      'age': _ageFromDob(),
      'gender': _sex,
      ..._answers.map((k, v) => MapEntry(k, v!)),
      // Female-only flags (always false for male donors).
      'pregnant': isFemale ? (_femaleAnswers['pregnant'] ?? false) : false,
      'breastfeeding':
          isFemale ? (_femaleAnswers['breastfeeding'] ?? false) : false,
      'recent_childbirth':
          isFemale ? (_femaleAnswers['recent_childbirth'] ?? false) : false,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Header ──────────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 8, 8),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: const BoxDecoration(
                      color: Color(0xFFFEE2E2),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.health_and_safety_outlined,
                        color: _red, size: 22),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Donor Eligibility Check',
                            style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 17,
                                color: _text)),
                        SizedBox(height: 2),
                        Text('Required before you can donate blood',
                            style: TextStyle(fontSize: 12, color: _muted)),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // ── Scrollable body ─────────────────────────────────────────────
            Flexible(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: _bloodGroup,
                    decoration: const InputDecoration(
                        labelText: 'Blood Group',
                        border: OutlineInputBorder()),
                    items: _bloodGroups
                        .map((g) => DropdownMenuItem(value: g, child: Text(g)))
                        .toList(),
                    onChanged: (v) => setState(() {
                      _bloodGroup = v;
                      _blocker = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _weightCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'Weight (kg) — minimum 50',
                        border: OutlineInputBorder(),
                        hintText: 'e.g. 65'),
                    onChanged: (_) => setState(() => _blocker = null),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _dobCtrl,
                    keyboardType: TextInputType.datetime,
                    decoration: const InputDecoration(
                        labelText: 'Date of Birth (YYYY-MM-DD) — age 18–49',
                        border: OutlineInputBorder(),
                        hintText: '1995-06-15'),
                    onChanged: (_) => setState(() => _blocker = null),
                  ),
                  const SizedBox(height: 16),
                  const Text('Sex',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: _text)),
                  const SizedBox(height: 6),
                  const Text(
                    'Some eligibility questions differ for female donors.',
                    style: TextStyle(fontSize: 12, color: _muted),
                  ),
                  const SizedBox(height: 8),
                  Row(children: [
                    _sexChoice('Male'),
                    const SizedBox(width: 10),
                    _sexChoice('Female'),
                  ]),
                  const SizedBox(height: 20),
                  const Text('Critical health questions',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: _text)),
                  const SizedBox(height: 4),
                  const Text(
                    'Answer honestly — these protect both you and the recipient.',
                    style: TextStyle(fontSize: 12, color: _muted),
                  ),
                  const SizedBox(height: 12),
                  ..._questions.map((q) => _YesNoQuestion(
                        question: q.$2,
                        value: _answers[q.$1],
                        onChanged: (v) => setState(() {
                          _answers[q.$1] = v;
                          _blocker = null;
                        }),
                      )),
                  if (_sex == 'Female')
                    ..._femaleQuestions.map((q) => _YesNoQuestion(
                          question: q.$2,
                          value: _femaleAnswers[q.$1],
                          onChanged: (v) => setState(() {
                            _femaleAnswers[q.$1] = v;
                            _blocker = null;
                          }),
                        )),
                  if (_blocker != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEE2E2),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: _red.withValues(alpha: 0.4)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.block, color: _redDark, size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _blocker!,
                              style: const TextStyle(
                                  fontSize: 12.5,
                                  color: _redDark,
                                  height: 1.4),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // ── Submit ──────────────────────────────────────────────────────
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _red,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('Confirm Eligibility & Enrol',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _YesNoQuestion extends StatelessWidget {
  final String question;
  final bool? value;
  final ValueChanged<bool> onChanged;

  const _YesNoQuestion({
    required this.question,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(question,
              style: const TextStyle(
                  fontSize: 13.5, color: _text, height: 1.35)),
          const SizedBox(height: 8),
          Row(
            children: [
              _choice('Yes', true),
              const SizedBox(width: 10),
              _choice('No', false),
            ],
          ),
        ],
      ),
    );
  }

  Widget _choice(String label, bool choiceValue) {
    final selected = value == choiceValue;
    return Expanded(
      child: InkWell(
        onTap: () => onChanged(choiceValue),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? _red.withValues(alpha: 0.1) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? _red : const Color(0xFFCBD5E1),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? _redDark : _muted,
            ),
          ),
        ),
      ),
    );
  }
}
