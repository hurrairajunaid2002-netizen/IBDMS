import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/match_contact_service.dart';
import '../utils/distance_format.dart';

/// Unlocked donor contact details (name, phone, email) with Call / Message buttons.
class DonorContactBlock extends StatelessWidget {
  final Map<String, dynamic> authorized;
  final String title;
  final bool showDirections;

  /// Legacy: when set, a "Mark donation complete" button is shown. Prefer
  /// [onVerifyDonation] for the code-based flow. [completed] shows a done state.
  final VoidCallback? onMarkComplete;
  final bool completed;

  /// Donor-side: when set, shows an "Enter donation code" action that calls this
  /// with the code the donor typed. Returns null on success, or an error
  /// message to show so the donor can try again (up to 3 attempts).
  final Future<String?> Function(String code)? onVerifyDonation;

  /// Fired after a successful verification (used to close the sheet).
  final VoidCallback? onConfirmed;

  const DonorContactBlock({
    super.key,
    required this.authorized,
    this.title = 'Contact unlocked',
    this.showDirections = false,
    this.onMarkComplete,
    this.completed = false,
    this.onVerifyDonation,
    this.onConfirmed,
  });

  @override
  Widget build(BuildContext context) {
    final name = authorized['full_name']?.toString();
    final phone = authorized['phone']?.toString();
    final email = authorized['email']?.toString();
    final hasPhone = phone != null && phone.trim().isNotEmpty;
    // Present only in the recipient's payload — the code they read to the donor.
    final donationCode = authorized['donation_code']?.toString();
    final hasCode = donationCode != null && donationCode.trim().isNotEmpty;

    // Directions destination. If the recipient chose a meeting blood bank, that
    // agreed point wins for BOTH sides. Otherwise fall back to the donor's own
    // location (recipient viewing donor) or the patient location (donor viewing
    // patient).
    final bankName = authorized['meeting_bank_name']?.toString();
    final bankLat = (authorized['meeting_bank_lat'] as num?)?.toDouble();
    final bankLon = (authorized['meeting_bank_lon'] as num?)?.toDouble();
    final hasBank =
        bankName != null && bankName.isNotEmpty && bankLat != null && bankLon != null;

    final donorLat = (authorized['donor_latitude'] as num?)?.toDouble();
    final donorLon = (authorized['donor_longitude'] as num?)?.toDouble();
    final toDonor = donorLat != null && donorLon != null;

    final destLat = hasBank
        ? bankLat
        : (donorLat ?? (authorized['request_latitude'] as num?)?.toDouble());
    final destLon = hasBank
        ? bankLon
        : (donorLon ?? (authorized['request_longitude'] as num?)?.toDouble());
    final hasDest = destLat != null && destLon != null;
    final dirLabel = hasBank
        ? 'Directions to blood bank'
        : (toDonor ? 'Directions to donor' : 'Directions to patient');
    final distanceKm = (authorized['distance_km'] as num?);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: Colors.green[800],
            fontSize: 13,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: authorized['exchange'] == true
                ? Colors.orange[50]
                : Colors.blue[50],
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            authorized['exchange'] == true
                ? 'Replacement (exchange) donation. This donor\'s blood must not '
                    'be transfused to this patient. Meet at a blood bank, which '
                    'decides on the exchange. Confirm with them before travelling.'
                : 'The blood bank must confirm compatibility and crossmatch '
                    'before any transfusion.',
            style: TextStyle(
                fontSize: 12,
                color: authorized['exchange'] == true
                    ? Colors.orange[900]
                    : Colors.blue[900]),
          ),
        ),
        if (name != null && name.isNotEmpty)
          _line(Icons.person, name),
        if (distanceKm != null)
          _line(Icons.straighten,
              '${formatDistance(distanceKm, away: true)} (straight line)'),
        if (hasBank) _line(Icons.local_hospital, 'Meet at: $bankName'),
        if (hasPhone) _line(Icons.phone, phone, copy: context),
        if (email != null && email.isNotEmpty)
          _line(Icons.email_outlined, email, copy: context),
        if ((showDirections || toDonor || hasBank) && hasDest) ...[
          const SizedBox(height: 4),
          OutlinedButton.icon(
            onPressed: () => MatchContactService.openMaps(
                latitude: destLat, longitude: destLon),
            icon: const Icon(Icons.directions, size: 18),
            label: Text(dirLabel),
          ),
        ],
        if (hasPhone) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => MatchContactService.dialPhone(phone),
                  icon: const Icon(Icons.call, size: 18),
                  label: const Text('Call'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green[700],
                    foregroundColor: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => MatchContactService.sendSms(phone),
                  icon: const Icon(Icons.sms_outlined, size: 18),
                  label: const Text('Message'),
                ),
              ),
            ],
          ),
        ],
        // ── Donation hand-off confirmation ──────────────────────────────
        if (completed) ...[
          const Divider(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.verified, size: 18, color: Colors.green[700]),
              const SizedBox(width: 8),
              Text('Donation completed',
                  style: TextStyle(
                      color: Colors.green[800], fontWeight: FontWeight.w700)),
            ],
          ),
        ] else if (hasCode) ...[
          // Recipient view: show the code to read to the donor at hand-off.
          const Divider(height: 20),
          _codeDisplay(donationCode),
        ] else if (onVerifyDonation != null) ...[
          // Donor view: enter the code the recipient gives to confirm.
          const Divider(height: 20),
          ElevatedButton.icon(
            onPressed: () => _promptForCode(context),
            icon: const Icon(Icons.verified_outlined, size: 18),
            label: const Text('Enter donation code to confirm'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFB71C1C),
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(44),
            ),
          ),
        ] else if (onMarkComplete != null) ...[
          const Divider(height: 20),
          ElevatedButton.icon(
            onPressed: onMarkComplete,
            icon: const Icon(Icons.check_circle_outline, size: 18),
            label: const Text('Mark donation complete'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFB71C1C),
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(44),
            ),
          ),
        ],
      ],
    );
  }

  /// Recipient-facing: the code to read to the donor at the meeting point.
  Widget _codeDisplay(String code) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFB71C1C)),
      ),
      child: Column(
        children: [
          Text('Give this code to the donor to confirm the donation',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.grey[800])),
          const SizedBox(height: 8),
          SelectableText(
            code,
            style: const TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.bold,
              letterSpacing: 8,
              color: Color(0xFFB71C1C),
            ),
          ),
          const SizedBox(height: 4),
          Text('Only share it with this donor, at the time of donation.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: Colors.grey[600])),
        ],
      ),
    );
  }

  /// Donor-facing: ask for the code and give the donor up to 3 tries. A wrong
  /// code keeps the dialog open with an error instead of dismissing it.
  Future<void> _promptForCode(BuildContext context) async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        String? error;
        int attemptsLeft = 3;
        bool busy = false;
        return StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            title: const Text('Confirm donation'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                    'Ask the recipient for the 6-digit code and enter it here.'),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 6),
                  decoration: const InputDecoration(
                    counterText: '',
                    hintText: '––––––',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) {
                    if (error != null) setLocal(() => error = null);
                  },
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '$error  ($attemptsLeft attempt${attemptsLeft == 1 ? '' : 's'} left)',
                    style: TextStyle(color: Colors.red.shade800, fontSize: 12.5),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                  onPressed: busy ? null : () => Navigator.pop(ctx),
                  child: const Text('Cancel')),
              ElevatedButton(
                onPressed: busy
                    ? null
                    : () async {
                        final code = controller.text.trim();
                        if (code.isEmpty) return;
                        setLocal(() => busy = true);
                        final errMsg = await onVerifyDonation!(code);
                        if (errMsg == null) {
                          if (ctx.mounted) Navigator.pop(ctx); // close dialog
                          onConfirmed?.call(); // then close the sheet
                          return;
                        }
                        attemptsLeft--;
                        if (attemptsLeft <= 0) {
                          if (ctx.mounted) Navigator.pop(ctx); // out of tries
                          return;
                        }
                        setLocal(() {
                          busy = false;
                          error = errMsg;
                          controller.clear();
                        });
                      },
                child: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Confirm'),
              ),
            ],
          ),
        );
      },
    );
    controller.dispose();
  }

  Widget _line(IconData icon, String text, {BuildContext? copy}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Colors.grey[700]),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              text,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
          if (copy != null)
            InkWell(
              onTap: () {
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(copy).showSnackBar(
                  const SnackBar(
                    content: Text('Copied'),
                    duration: Duration(seconds: 1),
                  ),
                );
              },
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(Icons.copy, size: 16, color: Colors.grey[600]),
              ),
            ),
        ],
      ),
    );
  }
}
