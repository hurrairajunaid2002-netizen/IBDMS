import 'package:flutter/material.dart';

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];

/// "2027-01-31" -> "31 January 2027". Anything unparseable is shown as is.
String friendlyDate(String iso) {
  final d = DateTime.tryParse(iso);
  return d == null ? iso : '${d.day} ${_months[d.month - 1]} ${d.year}';
}

/// Tells a donor that their donation was confirmed and that they are resting.
/// All figures come from the server's cooldown status.
class DonationRestrictionDialog extends StatelessWidget {
  const DonationRestrictionDialog({
    super.key,
    required this.restrictionDays,
    required this.daysRemaining,
    required this.eligibleDate,
  });

  final int restrictionDays;
  final int daysRemaining;
  final String eligibleDate;

  @override
  Widget build(BuildContext context) {
    const red = Color(0xFFB71C1C);
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      icon: const Icon(Icons.verified, color: Colors.green, size: 56),
      title: const Text('Donation Successfully Confirmed!',
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Thank you for saving a life! You are now restricted from '
                'donating blood for the next $restrictionDays days. You can '
                'donate again once this restriction period ends.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: red.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: red.withValues(alpha: 0.25)),
                ),
                child: Column(children: [
                  const Text('You can donate again from',
                      style: TextStyle(fontSize: 12)),
                  Text(friendlyDate(eligibleDate),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: red,
                          fontSize: 18,
                          fontWeight: FontWeight.w800)),
                  Text('$daysRemaining day(s) remaining',
                      style: const TextStyle(fontSize: 12)),
                ]),
              ),
              const SizedBox(height: 10),
              const Text('You can still request blood during this time.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Colors.black54)),
            ],
          ),
        ),
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('I Understand'),
        ),
      ],
    );
  }
}
