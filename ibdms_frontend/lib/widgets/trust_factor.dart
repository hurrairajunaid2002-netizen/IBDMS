import 'package:flutter/material.dart';

/// A donor's Trust Factor, as computed by the server from verified donations
/// (20 % per donation confirmed with the recipient's code, 100 % at five).
///
/// Display only: it never affects eligibility, alerts or matching.
class TrustFactor {
  final int score; // 0-100
  final String level;
  final int verifiedDonations;
  final String? nextLevel;
  final int? donationsToNext;

  const TrustFactor({
    required this.score,
    required this.level,
    required this.verifiedDonations,
    this.nextLevel,
    this.donationsToNext,
  });

  /// Null when the server sent nothing (e.g. an older backend).
  static TrustFactor? fromJson(Object? json) {
    if (json is! Map) return null;
    return TrustFactor(
      score: ((json['score'] as num?)?.toInt() ?? 0).clamp(0, 100),
      level: json['level']?.toString() ?? 'New Donor',
      verifiedDonations: (json['verified_donations'] as num?)?.toInt() ?? 0,
      nextLevel: json['next_level']?.toString(),
      donationsToNext: (json['donations_to_next'] as num?)?.toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TrustFactor &&
      other.score == score &&
      other.level == level &&
      other.verifiedDonations == verifiedDonations &&
      other.nextLevel == nextLevel &&
      other.donationsToNext == donationsToNext;

  @override
  int get hashCode =>
      Object.hash(score, level, verifiedDonations, nextLevel, donationsToNext);

  /// Muted, professional palette. Red is deliberately avoided: it is the
  /// brand and urgent-alert colour and must not read as "low trust".
  Color get color => switch (level) {
        'Trusted Donor' => const Color(0xFF15803D),
        'Established Donor' => const Color(0xFF0F766E),
        'Verified Donor' => const Color(0xFF2563EB),
        _ => const Color(0xFF64748B),
      };

  String get donationsLabel => verifiedDonations == 1
      ? '1 verified donation'
      : '$verifiedDonations verified donations';

  String get nextStepLabel {
    if (nextLevel == null || donationsToNext == null) {
      return 'Highest trust level reached';
    }
    final n = donationsToNext!;
    return '$n more verified donation${n == 1 ? '' : 's'} to reach $nextLevel';
  }

  String get semanticsLabel =>
      'Trust Factor $score percent, $level, $donationsLabel';
}

/// Explains the score in plain language (the "How is this calculated?" sheet).
Future<void> showTrustFactorInfo(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('How the Trust Factor works'),
      content: const SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'The Trust Factor reflects a donor\'s proven track record on IBDMS.',
            ),
            SizedBox(height: 12),
            Text(
              'Each donation confirmed with the recipient\'s 6-digit code adds '
              '20%. Five verified donations reach 100%.',
            ),
            SizedBox(height: 12),
            Text('Levels',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            SizedBox(height: 4),
            Text('•  New Donor — no verified donations yet\n'
                '•  Verified Donor — 1 to 2 donations\n'
                '•  Established Donor — 3 to 4 donations\n'
                '•  Trusted Donor — 5 or more donations'),
            SizedBox(height: 12),
            Text(
              'It shows experience only. It does not decide who may donate, '
              'who is alerted, or how requests are matched. Eligibility is '
              'always set by medical screening and the donation interval.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Got it'),
        ),
      ],
    ),
  );
}

/// Rounded progress bar with the level colour.
class _TrustBar extends StatelessWidget {
  final TrustFactor trust;
  final double height;

  const _TrustBar({required this.trust, required this.height});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: LinearProgressIndicator(
        value: trust.score / 100,
        minHeight: height,
        backgroundColor: trust.color.withValues(alpha: 0.14),
        valueColor: AlwaysStoppedAnimation(trust.color),
      ),
    );
  }
}

/// Full card: percentage, level, progress bar, donation count and next step.
/// Used on the donor's profile and history.
class TrustFactorCard extends StatelessWidget {
  final TrustFactor trust;
  final String title;

  const TrustFactorCard({
    super.key,
    required this.trust,
    this.title = 'Trust Factor',
  });

  @override
  Widget build(BuildContext context) {
    final color = trust.color;
    return Semantics(
      container: true,
      label: trust.semanticsLabel,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.verified_user_outlined, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700)),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'How is this calculated?',
                  icon: Icon(Icons.info_outline,
                      size: 20, color: Colors.grey[600]),
                  onPressed: () => showTrustFactorInfo(context),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('${trust.score}%',
                      style: TextStyle(
                          fontSize: 30,
                          height: 1.1,
                          fontWeight: FontWeight.w800,
                          color: color)),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 4),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 3),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(trust.level,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: color)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _TrustBar(trust: trust, height: 9),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(trust.donationsLabel,
                        style: TextStyle(fontSize: 12, color: Colors.grey[700])),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 8),
              child: Text(trust.nextStepLabel,
                  style: TextStyle(fontSize: 12, color: Colors.grey[600])),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact version for the recipient's donor cards: label, percentage and bar.
class TrustFactorBar extends StatelessWidget {
  final TrustFactor trust;

  const TrustFactorBar({super.key, required this.trust});

  @override
  Widget build(BuildContext context) {
    final color = trust.color;
    return Semantics(
      container: true,
      label: trust.semanticsLabel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.verified_user_outlined, size: 14, color: color),
              const SizedBox(width: 5),
              Expanded(
                child: Text('Trust · ${trust.level}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: color)),
              ),
              Text('${trust.score}%',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: color)),
            ],
          ),
          const SizedBox(height: 4),
          _TrustBar(trust: trust, height: 6),
        ],
      ),
    );
  }
}
