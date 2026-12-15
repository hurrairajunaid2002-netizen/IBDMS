import 'package:flutter/material.dart';
import 'live_countdown.dart';

import '../services/match_response_service.dart';
import '../utils/distance_format.dart';
import 'donor_contact_block.dart';
import 'trust_factor.dart';

const _red = Color(0xFFB71C1C);
const _redLight = Color(0xFFFEE2E2);

/// Recipient-side status of a matched donor.
///
/// FOUND    -> waiting for the donor to accept (no action for the recipient).
/// ACCEPTED -> donor agreed; contact details are shown.
class MatchDecisionCard extends StatelessWidget {
  final Map<String, dynamic> match;
  final Map<String, dynamic>? authorized;

  /// Called when the recipient taps "Mark donation complete" (receives the match id).
  final void Function(int matchId)? onMarkComplete;

  const MatchDecisionCard({
    super.key,
    required this.match,
    this.authorized,
    this.onMarkComplete,
  });

  @override
  Widget build(BuildContext context) {
    final alias = match['donor_alias']?.toString() ?? 'Compatible Donor';
    final blood = match['blood_group']?.toString() ?? '—';
    final distLabel = match['distance_label']?.toString() ??
        formatDistance(match['distance_km'] as num?, away: true);
    final status = match['status']?.toString() ?? 'FOUND';
    final accepted = status == 'ACCEPTED' || status == 'COMPLETED';
    final secondsLeft = match['respond_seconds_left'] as int?;
    // Shown once a donor has actually accepted: how proven this donor is.
    final trust = TrustFactor.fromJson(match['trust'] ?? authorized?['trust']);

    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(16),
      color: Colors.white,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _red.withValues(alpha: 0.25)),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: accepted ? Colors.green[50] : _redLight,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    accepted ? Icons.check_circle : Icons.hourglass_top,
                    color: accepted ? Colors.green[700] : _red,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        accepted
                            ? 'Donor accepted!'
                            : 'Awaiting donor response',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: Colors.grey[900],
                        ),
                      ),
                      LiveCountdown(
                        seconds: accepted ? null : secondsLeft,
                        builder: (_, left) => Text(
                          left == null
                              ? distLabel
                              : left == 0
                                  ? '$distLabel · response time is over'
                                  : '$distLabel · ${formatCountdown(left)} left to respond',
                          style:
                              TextStyle(fontSize: 12, color: Colors.grey[600]),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _infoRow(Icons.person_outline, 'Donor', alias),
            const SizedBox(height: 6),
            _infoRow(Icons.bloodtype, 'Blood type', blood),
            const SizedBox(height: 6),
            _infoRow(Icons.place_outlined, 'Distance', distLabel),
            if (accepted && trust != null) ...[
              const SizedBox(height: 12),
              TrustFactorCard(trust: trust, title: 'Donor Trust Factor'),
            ],
            if (!accepted) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.blue[50],
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Contact details unlock when the donor accepts. '
                  'We keep searching in the meantime.',
                  style: TextStyle(fontSize: 12, color: Colors.blue[900]),
                ),
              ),
            ],
            if (accepted && authorized != null) ...[
              const Divider(height: 20),
              DonorContactBlock(
                authorized: authorized!,
                title: 'Donor contact',
                completed: status == 'COMPLETED',
                onMarkComplete: (onMarkComplete == null || status == 'COMPLETED')
                    ? null
                    : () {
                        final id = match['match_id'] as int?;
                        if (id != null) onMarkComplete!(id);
                      },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, size: 18, color: Colors.grey[600]),
        const SizedBox(width: 10),
        Text('$label: ',
            style: TextStyle(fontSize: 13, color: Colors.grey[600])),
        Expanded(
          child: Text(value,
              style:
                  const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        ),
      ],
    );
  }
}
