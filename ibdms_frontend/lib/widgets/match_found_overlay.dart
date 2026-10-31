import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../utils/distance_format.dart';

const _red = Color(0xFFB71C1C);

/// Haptic + sound alert when a match event arrives.
class MatchFoundOverlay {
  MatchFoundOverlay._();

  static Future<void> notifyUser() async {
    try {
      await HapticFeedback.heavyImpact();
      await Future<void>.delayed(const Duration(milliseconds: 70));
      await HapticFeedback.mediumImpact();
    } catch (_) {}
    try {
      SystemSound.play(SystemSoundType.alert);
    } catch (_) {}
  }
}

/// Sticky banner while a donor has been found and has not replied yet.
class MatchFoundBanner extends StatelessWidget {
  final Map<String, dynamic> match;
  final VoidCallback onTap;

  const MatchFoundBanner({
    super.key,
    required this.match,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final blood = match['blood_group']?.toString() ?? '—';
    final dist = match['distance_label']?.toString() ??
        formatDistance(match['distance_km'] as num?);

    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(12),
      color: _red,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              const Icon(Icons.notifications_active,
                  color: Colors.white, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Donor found — waiting for their reply',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      '$blood · $dist',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.92),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.white),
            ],
          ),
        ),
      ),
    );
  }
}
