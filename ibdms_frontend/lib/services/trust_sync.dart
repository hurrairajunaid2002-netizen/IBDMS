import 'package:flutter/foundation.dart';

import '../widgets/trust_factor.dart';

/// App-wide, live copy of the signed-in donor's Trust Factor.
///
/// Every screen that shows the score (My Profile, My History, recipient cards)
/// reads from here, so they can never disagree. It is updated from three
/// places the moment a donation is verified:
///   1. the verify-donation HTTP response,
///   2. the server's real-time `trust_updated` push (DonorAlertHost),
///   3. any fresh read of the profile or history from the database.
/// Listeners fire only when the value actually changes.
class TrustSync {
  TrustSync._();

  static final ValueNotifier<TrustFactor?> latest =
      ValueNotifier<TrustFactor?>(null);

  /// Accepts the server's JSON; ignores anything unusable.
  static void publish(Object? json) {
    final t = TrustFactor.fromJson(json);
    if (t != null) latest.value = t; // ValueNotifier skips equal values
  }

  /// Forget the score on sign-out so the next account never sees it.
  static void clear() => latest.value = null;
}
