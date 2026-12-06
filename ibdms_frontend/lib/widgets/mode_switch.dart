/// Keeps the Request / Donate toggle, the open page and the user's mode in step.
///
/// The Request Blood page belongs to Request mode and the Active Alerts page to
/// Donate mode. Other pages (chatbot, profile) belong to neither and leave the
/// mode alone. Moving to a page of the other mode needs the user's agreement.
///
/// The mode only changes what is shown. Who may donate is still decided by the
/// server (age, questionnaire, 56-day rest and locks).
library;

import 'package:flutter/material.dart';

const requestTab = 0;
const alertsTab = 2;

const _red = Color(0xFFB71C1C);

/// True for Donate, false for Request, null for a page that belongs to neither.
bool? donorModeForTab(int tab) => switch (tab) {
      requestTab => false,
      alertsTab => true,
      _ => null,
    };

bool _asking = false;

/// Whether [tab] may be opened from the current mode. Asks the user first when
/// opening it would change the mode.
Future<bool> mayOpenTab(
  BuildContext context, {
  required int tab,
  required bool donorMode,
}) async {
  final target = donorModeForTab(tab);
  if (target == null || target == donorMode) return true;
  if (_asking) return false;
  _asking = true;
  try {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (_) => ModeSwitchDialog(toDonor: target),
    );
    return agreed ?? false;
  } finally {
    _asking = false;
  }
}

class ModeSwitchDialog extends StatelessWidget {
  const ModeSwitchDialog({super.key, required this.toDonor});

  final bool toDonor;

  @override
  Widget build(BuildContext context) {
    final mode = toDonor ? 'Donate' : 'Request';
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      icon: CircleAvatar(
        radius: 28,
        backgroundColor: const Color(0xFFFEE2E2),
        child: Icon(toDonor ? Icons.volunteer_activism : Icons.bloodtype,
            color: _red, size: 28),
      ),
      title: Text('Do you want to switch to $mode mode?',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Text(
          toDonor
              ? 'You will see active alerts from people who need blood. Any '
                  'blood request you have made stays open.'
              : 'You will see the Request Blood page. Any invitation you have '
                  'accepted as a donor stays as it is.',
          textAlign: TextAlign.center,
          style: const TextStyle(
              fontSize: 13.5, height: 1.45, color: Color(0xFF64748B)),
        ),
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFF334155),
            minimumSize: const Size(110, 44),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: _red,
            foregroundColor: Colors.white,
            minimumSize: const Size(120, 44),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          child: const Text('Yes, Switch'),
        ),
      ],
    );
  }
}

/// Compact two-segment Request / Donate switch.
class ModeToggle extends StatelessWidget {
  const ModeToggle({
    super.key,
    required this.isDonorMode,
    required this.onChanged,
    this.onLightBackground = false,
  });

  final bool isDonorMode;
  final ValueChanged<bool> onChanged;

  /// False on the red app bar, true on a white one.
  final bool onLightBackground;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      decoration: BoxDecoration(
        color: onLightBackground
            ? const Color(0xFFF1F5F9)
            : Colors.white.withAlpha(30),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: onLightBackground
                ? const Color(0xFFE2E8F0)
                : Colors.white.withAlpha(80)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segment('Request', Icons.bloodtype, false),
          _segment('Donate', Icons.volunteer_activism, true),
        ],
      ),
    );
  }

  Widget _segment(String label, IconData icon, bool donor) {
    final active = isDonorMode == donor;
    final selectedFill = onLightBackground ? _red : Colors.white;
    final selectedText = onLightBackground ? Colors.white : _red;
    final idleText =
        onLightBackground ? const Color(0xFF475569) : Colors.white70;
    final color = active ? selectedText : idleText;
    return Semantics(
      button: true,
      selected: active,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => onChanged(donor),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: active ? selectedFill : Colors.transparent,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 13, color: color),
                const SizedBox(width: 4),
                Text(label,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: active ? FontWeight.bold : FontWeight.normal,
                      color: color,
                    )),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
