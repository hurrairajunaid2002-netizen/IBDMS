import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'api_config.dart';
import 'utils/distance_format.dart';
import 'services/live_match_sync.dart';
import 'services/match_response_service.dart';
import 'widgets/donor_contact_block.dart';
import 'widgets/donor_eligibility_form.dart';
import 'widgets/donation_success_dialog.dart';
import 'widgets/donor_alert_host.dart';
import 'widgets/live_countdown.dart';
import 'widgets/match_found_overlay.dart';
import 'history_screen.dart';

/// Active Alerts feed — open to ALL authenticated users.
///
/// Dual-Role additions
/// ───────────────────
/// • Any user (Recipient, Admin, etc.) who does NOT yet have a DonorProfile
///   sees a "Become a Volunteer Donor" enrolment banner at the top.
/// • Tapping the banner opens a bottom sheet with blood-group / weight / DOB
///   fields, which submits to POST /api/donor/enroll.
/// • Once enrolled the availability toggle is shown, so the user can go
///   Active immediately.
class ActiveAlertsScreen extends StatefulWidget {
  final String token;
  final String userName;
  final String role;
  final bool embedInShell;

  const ActiveAlertsScreen({
    super.key,
    required this.token,
    required this.userName,
    required this.role,
    this.embedInShell = false,
  });

  @override
  State<ActiveAlertsScreen> createState() => _ActiveAlertsScreenState();
}

class _ActiveAlertsScreenState extends State<ActiveAlertsScreen>
    with WidgetsBindingObserver {
  // ── Donor profile state ───────────────────────────────────────────────────
  bool _profileChecked = false;
  bool _hasDonorProfile = false;
  bool _enrolling = false;
  String? _gender; // user's registered sex, drives sex-specific questions

  // ── 56-day cooldown state ─────────────────────────────────────────────────
  bool _inCooldown = false;
  int _daysRemaining = 0;
  String _eligibleDate = '';

  // ── Availability ──────────────────────────────────────────────────────────
  bool _available = true;
  bool _togglingAvailability = false;
  bool _donorLocked = false; // barred by age limit or administrator
  bool _needsScreening = false; // questionnaire missing or out of date
  String? _blockReason;
  String? _dob;
  String? _bloodGroupOnFile;

  // ── Alerts ────────────────────────────────────────────────────────────────
  bool _loading = false;
  String? _error;
  List<Map<String, dynamic>> _alerts = [];
  Position? _position;
  Timer? _refreshTimer;
  final LiveMatchSync _liveSync = LiveMatchSync();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DonorAlertBus.changes.addListener(_onLiveAlert);
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _pollAlertFeed();
      _loadAlerts();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DonorAlertBus.changes.removeListener(_onLiveAlert);
    _refreshTimer?.cancel();
    _liveSync.stopPolling();
    super.dispose();
  }

  void _onLiveAlert() {
    if (mounted) _loadAlerts();
  }

  Future<void> _bootstrap() async {
    await _askForLocation();
    await Future.wait([_getPosition(), _checkDonorProfile(), _checkCooldown()]);
    await _syncDonorLocation();
    await _loadAlerts();
    _startLiveFeedPolling();
    _refreshTimer = Timer.periodic(
        const Duration(seconds: 15), (_) async {
      await _getPosition();
      await _syncDonorLocation();
      await _loadAlerts();
    });
  }

  void _startLiveFeedPolling() {
    // Runs for everyone: donor-only alert types are already scoped server
    // side, and recipients need this to be notified when their donor
    // confirms a donation (donation_completed).
    _liveSync.startPolling(
      isActive: () => mounted,
      pollOnce: _pollAlertFeed,
    );
  }

  Future<void> _pollAlertFeed() async {
    if (!mounted) return;
    try {
      final seen = _liveSync.seenAlertIds.join(',');
      final uri = Uri.parse(
        '${ApiConfig.baseUrl}/api/alerts/feed'
        '${seen.isNotEmpty ? '?seen_alert_ids=$seen' : ''}',
      );
      final res = await http.get(uri, headers: {
        'Authorization': 'Bearer ${widget.token.trim()}',
      }).timeout(const Duration(seconds: 10));
      if (!mounted || res.statusCode != 200) return;

      final data = json.decode(res.body) as Map<String, dynamic>;
      final newAlerts = (data['new_alerts'] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

      // A request that was cancelled or filled brings no new alert, it just
      // drops out of the feed: reload the list when that happens.
      final open = (data['alerts'] as List? ?? [])
          .where((e) => (e as Map)['alert_type'] == 'donor_match')
          .map((e) => '${(e as Map)['match_id']}:${e['status']}')
          .join(',');
      final changed = _openInvites != null && open != _openInvites;
      _openInvites = open;
      if (changed && newAlerts.isEmpty && mounted) await _loadAlerts();

      if (newAlerts.isNotEmpty && mounted) {
        for (final alert in newAlerts) {
          final alertId = alert['alert_id']?.toString();
          if (alertId != null) _liveSync.markAlertSeen(alertId);
          // Invitations and completed donations are announced app-wide by
          // DonorAlertHost, and an accepted request is shown on the Request
          // screen. The list below refreshes for those, with no extra popup.
          // Only a withdrawn donor warrants an interruption here.
          if (alert['alert_type']?.toString() != 'donor_withdrawn') continue;

          await MatchFoundOverlay.notifyUser();
          if (!mounted) return;
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(alert['title']?.toString() ?? 'Donor unavailable'),
              content: Text(alert['message']?.toString() ?? ''),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
          if (!mounted) return;
        }
        await _loadAlerts();
      }
    } catch (_) {}
  }

  String? _openInvites; // donor invitations in the last feed

  /// Push live GPS to donor_profiles — matching reads DB coords, not phone cache.
  Future<void> _syncDonorLocation() async {
    if (!_hasDonorProfile || !_available) return;
    final lat = _position?.latitude;
    final lon = _position?.longitude;
    if (lat == null || lon == null) return;
    try {
      await http
          .put(
            Uri.parse('${ApiConfig.baseUrl}/api/donor/location'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${widget.token}',
            },
            body: json.encode({
              'gps_latitude': lat,
              'gps_longitude': lon,
            }),
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  // ── GPS ───────────────────────────────────────────────────────────────────

  /// Without a real position a donor is never matched, so ask for it once.
  Future<void> _askForLocation() async {
    try {
      if (await Geolocator.checkPermission() == LocationPermission.denied) {
        await Geolocator.requestPermission();
      }
    } catch (_) {}
  }

  Future<Position> _fix(LocationAccuracy accuracy) =>
      Geolocator.getCurrentPosition(desiredAccuracy: accuracy)
          .timeout(const Duration(seconds: 8));

  Future<void> _getPosition() async {
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return;
      }
      // Seed instantly from the last cached fix so the UI isn't blank, but
      // ALWAYS refine to a fresh reading. A cached fix can be far out of date,
      // which is what made the donor's location and distance look stale.
      // Not available in a browser, where asking for it throws.
      if (!kIsWeb) {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) _position = last;
      }
      _position = await _fix(LocationAccuracy.high);
    } catch (_) {
      // Indoors a GPS fix can take too long: Wi-Fi and mobile network are
      // enough for matching. Any last-known position is kept if this fails too.
      try {
        _position = await _fix(LocationAccuracy.medium);
      } catch (_) {}
    }
  }

  // ── 56-day cooldown check ─────────────────────────────────────────────────

  Future<void> _checkCooldown() async {
    try {
      final res = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/donor/cooldown'),
        headers: {'Authorization': 'Bearer ${widget.token.trim()}'},
      ).timeout(const Duration(seconds: 10));
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        setState(() {
          _inCooldown = data['is_in_cooldown'] as bool? ?? false;
          _daysRemaining = data['days_remaining'] as int? ?? 0;
          _eligibleDate = data['eligible_date'] as String? ?? '';
        });
      }
    } catch (_) {}
  }

  // ── Donor profile check ───────────────────────────────────────────────────

  Future<void> _checkDonorProfile() async {
    try {
      final res = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/donor/profile'),
        headers: {'Authorization': 'Bearer ${widget.token.trim()}'},
      ).timeout(const Duration(seconds: 10));
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        setState(() {
          _hasDonorProfile = data['donor_profile'] != null;
          _profileChecked = true;
          _gender = data['gender']?.toString();
          if (_hasDonorProfile) {
            final dp = data['donor_profile'] as Map;
            _needsScreening = dp['needs_screening'] == true;
            _blockReason = dp['block_reason']?.toString();
            _dob = dp['dob']?.toString();
            _bloodGroupOnFile = data['blood_group']?.toString();
            _available =
                dp['availability_status'] == 'Active' && !_needsScreening;
            _donorLocked = dp['is_locked'] == true ||
                dp['availability_status'] == 'Locked';
          }
        });
        _startLiveFeedPolling();
      } else {
        setState(() => _profileChecked = true);
      }
    } catch (_) {
      if (mounted) setState(() => _profileChecked = true);
    }
  }

  // ── Enrol as donor ────────────────────────────────────────────────────────

  Future<void> _submitEnrolment(Map<String, dynamic> payload) async {
    if (_enrolling) return;
    setState(() => _enrolling = true);
    if (_position == null) {
      await _askForLocation();
      await _getPosition();
    }
    if (!mounted) return;
    // A made-up position would hide every nearby request from this donor.
    if (_position == null) {
      setState(() => _enrolling = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Turn on location and allow access, then try again.')));
      return;
    }
    final lat = _position!.latitude;
    final lon = _position!.longitude;
    try {
      final res = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}/api/donor/enroll'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${widget.token}',
            },
            body: json.encode({
              ...payload,
              'gps_latitude': lat,
              'gps_longitude': lon,
            }),
          )
          .timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (res.statusCode == 201) {
        setState(() {
          _hasDonorProfile = true;
          _available = true;
          _needsScreening = false;
        });
        await _syncDonorLocation();
        _startLiveFeedPolling();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('You are now enrolled as a donor volunteer!')));
        }
      } else {
        final err = json.decode(res.body);
        // An age-ineligible attempt locks a profile server-side; re-check so
        // the banner is replaced by the permanent "not eligible" state.
        await _checkDonorProfile();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content:
                  Text(err['detail']?.toString() ?? 'Enrolment failed.')));
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Network error.')));
      }
    } finally {
      if (mounted) setState(() => _enrolling = false);
    }
  }

  /// Launches the mandatory donor-eligibility questionnaire. The user can only
  /// join the active matching pool after passing every critical criterion.
  Future<void> _showEnrolmentSheet() async {
    final payload = await DonorEligibilityForm.show(context,
        gender: _gender,
        initialDob: _dob,
        initialBloodGroup: _bloodGroupOnFile);
    if (payload == null || !mounted) return;
    await _submitEnrolment(payload);
  }

  // ── Alerts ────────────────────────────────────────────────────────────────

  Future<void> _loadAlerts() async {
    unawaited(_checkCooldown());
    if (!mounted) return;
    setState(() { _loading = true; _error = null; });

    final lat = _position?.latitude ?? 24.8607;
    final lon = _position?.longitude ?? 67.0011;

    try {
      final uri = Uri.parse(
          '${ApiConfig.baseUrl}/api/requests/nearby?lat=$lat&lon=$lon&radius=50');
      final res = await http.get(uri, headers: {
        'Authorization': 'Bearer ${widget.token.trim()}',
        'Content-Type': 'application/json',
      }).timeout(const Duration(seconds: 12));

      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        final loadedAt = DateTime.now();
        setState(() => _alerts = (data['requests'] as List?)?.map((e) {
              final alert = Map<String, dynamic>.from(e as Map);
              final secs = alert['respond_seconds_left'] as int?;
              if (secs != null) {
                alert['respond_deadline'] =
                    loadedAt.add(Duration(seconds: secs));
              }
              return alert;
            }).toList() ??
            []);
      } else {
        setState(() => _error = 'Failed to load alerts (${res.statusCode})');
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Network error: ${ApiConfig.baseUrl}');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Runs the questionnaire if it is due. False means the donor cannot proceed.
  Future<bool> _ensureScreened() async {
    if (!_hasDonorProfile || !_needsScreening || _donorLocked) return true;
    await _showEnrolmentSheet();
    return mounted && !_needsScreening;
  }

  Future<void> _toggleAvailability(bool val) async {
    if (val && _needsScreening && !_donorLocked) {
      await _ensureScreened();
      return;
    }
    setState(() => _togglingAvailability = true);
    try {
      final res = await http
          .put(
            Uri.parse('${ApiConfig.baseUrl}/api/donor/availability'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${widget.token}',
            },
            body: json.encode({'status': val ? 'Active' : 'Inactive'}),
          )
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() => _available = val);
        if (val) {
          await _syncDonorLocation();
          _startLiveFeedPolling();
        } else {
          _liveSync.stopPolling();
        }
      } else {
        final err = json.decode(res.body);
        final detail = err['detail']?.toString() ??
            'Could not update availability.';
        await _checkDonorProfile(); // picks up a server-side lock, if any
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Not eligible to donate'),
              content: Text(detail),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
      }
    } catch (_) {
      // Network failure — leave availability as it was on the server.
    } finally {
      if (mounted) setState(() => _togglingAvailability = false);
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  Color _urgencyColor(String? u) => switch (u) {
        'Critical' => Colors.red,
        'Medium' => Colors.orange,
        _ => Colors.green,
      };

  String _timeAgo(String? iso) {
    if (iso == null) return '';
    try {
      final dt = DateTime.parse(iso).toLocal();
      final diff = DateTime.now().difference(dt);
      if (diff.inMinutes < 1) return 'Just now';
      if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
      if (diff.inHours < 24) return '${diff.inHours}h ago';
      return '${diff.inDays}d ago';
    } catch (_) { return ''; }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  // ── 56-day cooldown screen ────────────────────────────────────────────────

  /// Plain-language explanation of the 56-day deferral, shown when the donor
  /// taps "Why 56 days?". Written to reassure, not to lecture.
  void _showWhy56Dialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.favorite, color: Colors.orange[700], size: 22),
            const SizedBox(width: 10),
            const Expanded(child: Text('Why wait 56 days?')),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A normal blood donation is about 450–470 mL — roughly one '
                'pint. That includes the red blood cells that carry oxygen '
                'around your body.',
                style: TextStyle(fontSize: 13.5, color: Colors.grey[800], height: 1.4),
              ),
              const SizedBox(height: 12),
              _whyPoint(Icons.water_drop_outlined,
                  'Your body replaces the fluid within a day or two.'),
              _whyPoint(Icons.favorite_border,
                  'Rebuilding red blood cells and restoring your iron '
                  '(haemoglobin) stores takes about 8 weeks.'),
              _whyPoint(Icons.verified_outlined,
                  'Waiting the full 56 days keeps donating safe for you and '
                  'keeps your blood healthy for the patient who receives it.'),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange[50],
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.orange[200]!),
                ),
                child: Text(
                  'This 56-day (8-week) interval follows the guidance used by '
                  'blood services worldwide, including the WHO and the Red Cross.',
                  style: TextStyle(
                      fontSize: 12.5, color: Colors.orange[900], height: 1.4),
                ),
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

  Widget _whyPoint(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: Colors.red[700]),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text,
                  style: TextStyle(
                      fontSize: 13, color: Colors.grey[800], height: 1.35)),
            ),
          ],
        ),
      );

  Widget _buildCooldownScreen() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.orange[50],
                shape: BoxShape.circle,
                border: Border.all(color: Colors.orange[200]!, width: 2),
              ),
              child: Icon(Icons.favorite_border,
                  size: 56, color: Colors.orange[700]),
            ),
            const SizedBox(height: 24),
            Text(
              'Donation Temporarily Restricted',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.orange[900]),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.orange[50],
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.orange[200]!),
              ),
              child: Column(children: [
                Text(
                  '$_daysRemaining',
                  style: TextStyle(
                      fontSize: 56,
                      fontWeight: FontWeight.bold,
                      color: Colors.orange[800]),
                ),
                Text(
                  'days until you can donate again',
                  style: TextStyle(
                      fontSize: 13, color: Colors.orange[700]),
                ),
              ]),
            ),
            const SizedBox(height: 16),
            Text(
              'Thank you for your previous donation! You are currently in your '
                  '56-day recovery period. You can donate blood again in '
                  '$_daysRemaining day(s).',
              style: TextStyle(fontSize: 12, color: Colors.grey[600]),
              textAlign: TextAlign.center,
            ),
            if (_eligibleDate.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Eligible from: $_eligibleDate',
                style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: Colors.green[700],
                    fontSize: 13),
              ),
            ],
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _showWhy56Dialog,
              icon: const Icon(Icons.info_outline, size: 16),
              label: const Text('Why 56 days?'),
            ),
            const SizedBox(height: 8),
            Text(
              'Your body takes about 56 days to replace donated blood. Iron stores and '
              'haemoglobin need this full cycle to recover.',
              style: TextStyle(fontSize: 11, color: Colors.grey[500]),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Show cooldown screen when user is enrolled and in cooling-off period.
    if (_profileChecked && _hasDonorProfile && _inCooldown) {
      return Scaffold(
        appBar: widget.embedInShell ? null : AppBar(title: const Text('Donor Status')),
        body: _buildCooldownScreen(),
      );
    }

    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: widget.embedInShell
          ? null
          : AppBar(
              title: const Text('Active Emergency Alerts'),
              actions: [
                if (_hasDonorProfile && _donorLocked)
                  const Padding(
                    padding: EdgeInsets.only(right: 12),
                    child: Tooltip(
                      message: 'Not eligible to donate',
                      child: Icon(Icons.lock_outline, color: Colors.white70),
                    ),
                  )
                else if (_hasDonorProfile)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _togglingAvailability
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : Switch(
                            value: _available,
                            activeThumbColor: Colors.white,
                            activeTrackColor: Colors.green[400],
                            inactiveThumbColor: Colors.grey[300],
                            inactiveTrackColor: Colors.grey[600],
                            onChanged: _toggleAvailability,
                          ),
                  ),
              ],
            ),
      body: Column(
        children: [
          // ── Volunteer enrolment banner (non-donors) ─────────────────────
          if (_profileChecked && !_hasDonorProfile) _buildEnrolBanner(),

          // ── Availability status bar (enrolled donors) ───────────────────
          if (_hasDonorProfile && _donorLocked)
            Container(
              color: Colors.red[800],
              padding:
                  const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
              child: Row(
                children: [
                  const Icon(Icons.block, size: 14, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _blockReason ?? 'Not eligible to donate blood.',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            )
          else if (_hasDonorProfile)
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              color: _available ? Colors.green[700] : Colors.grey[700],
              padding:
                  const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Row(children: [
                      Icon(_available ? Icons.circle : Icons.circle_outlined,
                          size: 10, color: Colors.white),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _available
                              ? 'I am Available to Donate'
                              : 'Currently Unavailable',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    ]),
                  ),
                  if (_available || _position != null)
                    Text(_position != null ? 'GPS Active' : 'Location off: no alerts',
                        style: TextStyle(
                            color: Colors.white.withAlpha(200),
                            fontSize: 11)),
                ],
              ),
            ),

          // ── Header & refresh ──────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'ACTIVE EMERGENCY ALERTS',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8,
                        color: Colors.grey[600]),
                  ),
                ),
                if (_loading)
                  const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                else
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 20),
                    onPressed: _loadAlerts,
                    tooltip: 'Refresh',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
              ],
            ),
          ),

          Expanded(child: _buildAlertsList()),
        ],
      ),
    );
  }

  // ── Enrol banner ──────────────────────────────────────────────────────────

  Widget _buildEnrolBanner() {
    return GestureDetector(
      onTap: _showEnrolmentSheet,
      child: Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [Colors.green[700]!, Colors.green[500]!],
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
          ),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
                color: Colors.green.withAlpha(60),
                blurRadius: 8,
                offset: const Offset(0, 3)),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                  color: Colors.white.withAlpha(50),
                  shape: BoxShape.circle),
              child: const Icon(Icons.volunteer_activism,
                  color: Colors.white, size: 22),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Become a Volunteer Donor',
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 14),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Tap to complete the 7-criterion check and join the active donor pool.',
                    style: TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios,
                color: Colors.white70, size: 16),
          ],
        ),
      ),
    );
  }

  // ── Alert list ────────────────────────────────────────────────────────────

  Widget _buildAlertsList() {
    if (_loading && _alerts.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _alerts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off, size: 48, color: Colors.grey[400]),
              const SizedBox(height: 12),
              Text(_error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey[600])),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _loadAlerts,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    if (_alerts.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.notifications_none, size: 56, color: Colors.grey[300]),
            const SizedBox(height: 12),
            Text('No active alerts in your area.',
                style: TextStyle(color: Colors.grey[500])),
            const SizedBox(height: 8),
            Text('Pull to refresh or check back later.',
                style: TextStyle(fontSize: 12, color: Colors.grey[400])),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadAlerts,
      child: LayoutBuilder(builder: (_, box) {
        // Keep cards a readable width on wide screens.
        final side = box.maxWidth > 840 ? (box.maxWidth - 816) / 2 : 12.0;
        return ListView.builder(
          padding: EdgeInsets.symmetric(horizontal: side, vertical: 4),
          itemCount: _alerts.length,
          itemBuilder: (_, i) => _buildAlertCard(_alerts[i]),
        );
      }),
    );
  }

  Widget _buildAlertCard(Map<String, dynamic> alert) {
    final bloodGroup = alert['blood_group_needed']?.toString() ?? '?';
    final urgency = alert['urgency_level']?.toString() ?? 'Low';
    final distance = formatDistance(alert['distance_km'] as num?);
    final location =
        alert['location_hint']?.toString() ?? 'Karachi, Pakistan';
    final time = _timeAgo(alert['created_at']?.toString());
    final alertStatus = alert['status']?.toString() ?? 'Pending';
    final searchRadius =
        (alert['current_radius_km'] as num?)?.toInt() ?? 5;
    final urgencyColor = _urgencyColor(urgency);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      elevation: 1.5,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _showAlertDetail(alert),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: urgencyColor.withAlpha(25),
                  shape: BoxShape.circle,
                  border: Border.all(color: urgencyColor, width: 1.5),
                ),
                child: Center(
                  child: Text(bloodGroup,
                      style: TextStyle(
                          color: urgencyColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 12)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (time.isNotEmpty)
                      Text(time,
                          style: TextStyle(
                              fontSize: 10, color: Colors.grey[500])),
                    Text('Location: $location',
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 3),
                    Wrap(children: [
                      Text(
                        '$bloodGroup  •  $distance away  •  ',
                        style:
                            TextStyle(fontSize: 11, color: Colors.grey[600]),
                      ),
                      Text(urgency,
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: urgencyColor)),
                    ]),
                    const SizedBox(height: 2),
                    Row(children: [
                      Icon(Icons.radar, size: 11, color: Colors.blue[400]),
                      const SizedBox(width: 3),
                      LiveCountdown(
                        deadline: alert['respond_deadline'] as DateTime?,
                        builder: (_, secondsLeft) {
                          final matchStatus = alert['match_status']?.toString();
                          var label = alertStatus == 'Pending'
                              ? 'Awaiting response'
                              : alertStatus;
                          if (matchStatus == 'ACCEPTED') {
                            label = 'You accepted';
                          } else if (matchStatus == 'EXPIRED' ||
                              (matchStatus == 'FOUND' && secondsLeft == 0)) {
                            label = 'Invitation expired';
                          } else if (matchStatus == 'FOUND' &&
                              secondsLeft != null) {
                            label =
                                'Respond in ${formatCountdown(secondsLeft)}';
                          }
                          return Text(
                            'Search radius: $searchRadius km  •  $label',
                            style: TextStyle(
                                fontSize: 10, color: Colors.grey[500]),
                          );
                        },
                      ),
                    ]),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: Colors.grey[400]),
            ],
          ),
        ),
      ),
    );
  }

  // ── Donor consent: accept / decline ───────────────────────────────────────

  bool _responding = false;

  Future<void> _acceptMatch(int matchId) async {
    if (_responding) return;
    if (!await _ensureScreened()) return;
    _responding = true;
    final res = await MatchResponseService.accept(widget.token, matchId);
    _responding = false;
    if (!mounted) return;
    await _loadAlerts();
    if (!mounted) return;
    final contact = res.data['recipient_contact'];
    if (res.ok && contact is Map) {
      await _showRecipientContactSheet(
          Map<String, dynamic>.from(contact), matchId);
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  /// Donor proactively volunteers for a request they haven't been invited to.
  /// On success the backend creates + accepts the match and returns the
  /// recipient's contact, so we show the same contact sheet as a normal accept.
  Future<void> _volunteerForRequest(int requestId) async {
    if (_responding) return;
    if (!await _ensureScreened()) return;
    _responding = true;
    final res = await MatchResponseService.volunteer(widget.token, requestId);
    _responding = false;
    if (!mounted) return;
    await _loadAlerts();
    if (!mounted) return;
    final contact = res.data['recipient_contact'];
    if (res.ok && contact is Map) {
      await _showRecipientContactSheet(
          Map<String, dynamic>.from(contact),
          res.data['match_id'] as int? ?? 0);
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  Future<void> _declineMatch(int matchId) async {
    if (_responding) return;
    _responding = true;
    final res = await MatchResponseService.decline(widget.token, matchId);
    _responding = false;
    if (!mounted) return;
    await _loadAlerts();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(res.message)));
  }

  Future<void> _viewRecipientContact(int matchId) async {
    final res = await MatchResponseService.detail(widget.token, matchId);
    if (!mounted) return;
    final contact = res.data['recipient_contact'];
    if (res.ok && contact is Map) {
      await _showRecipientContactSheet(
        Map<String, dynamic>.from(contact),
        matchId,
        completed: res.data['status']?.toString() == 'COMPLETED',
      );
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  /// Donor confirms the donation by entering the code the recipient read to
  /// them. Returns null on success (records history, starts the 56-day rest) or
  /// an error message so the entry dialog can let them try again.
  Future<String?> _verifyDonationDonor(int matchId, String code) async {
    final res =
        await MatchResponseService.verifyDonation(widget.token, matchId, code);
    if (!mounted) return res.ok ? null : res.message;
    if (res.ok) {
      await _checkCooldown();
      await _loadAlerts();
      if (mounted) {
        // Scheduled after this returns so it doesn't fight with the code
        // dialog / contact sheet that are still in the middle of closing.
        Future.delayed(const Duration(milliseconds: 300), () {
          if (mounted) {
            _showDonationSuccess(
              'Thank you for saving a life! Your donation has been recorded.',
            );
          }
        });
      }
      return null;
    }
    return res.message;
  }

  /// Donor-side success UI, right after code verification. The recipient's
  /// copy is shown by DonorAlertHost.
  Future<void> _showDonationSuccess(String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DonationSuccessDialog(message: message),
    );
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => HistoryScreen(token: widget.token)),
    );
  }

  Future<void> _showRecipientContactSheet(
    Map<String, dynamic> contact,
    int matchId, {
    bool completed = false,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
            20, 16, 20, 24 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Thank you for helping!',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: Colors.green[800],
                  ),
            ),
            const SizedBox(height: 4),
            Text(
              '${contact['blood_group'] ?? ''} blood needed · '
              '${contact['units_required'] ?? '?'} unit(s)',
              style: TextStyle(color: Colors.grey[700]),
            ),
            const SizedBox(height: 12),
            DonorContactBlock(
              authorized: contact,
              title: 'Recipient contact',
              showDirections: true,
              completed: completed,
              onVerifyDonation: (code) =>
                  _verifyDonationDonor(matchId, code),
              onConfirmed: () {
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
            ),
          ],
        ),
        ),
      ),
    );
  }

  /// The response buttons, with a notice for a donor of a different group.
  Widget _matchActions(
      Map<String, dynamic> alert, BuildContext sheetCtx, int? secs) {
    final buttons = _matchButtons(alert, sheetCtx, secs);
    if (alert['can_donate'] != false) return buttons;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Your blood cannot be transfused to this '
          '${alert['blood_group_needed'] ?? ''} patient. You can still help as '
          'a replacement donor: the blood bank decides whether to accept your '
          'donation and arranges compatible blood.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.orange[800], fontSize: 12.5),
        ),
        const SizedBox(height: 10),
        buttons,
      ],
    );
  }

  Widget _matchButtons(
      Map<String, dynamic> alert, BuildContext sheetCtx, int? secs) {
    final matchId = alert['match_id'] as int?;
    final matchStatus = alert['match_status']?.toString();

    if (matchId != null && matchStatus == 'FOUND' && (secs ?? 1) > 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (secs != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Please respond within ${formatCountdown(secs)}',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: Colors.orange[800], fontWeight: FontWeight.w600),
              ),
            ),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () {
                  Navigator.pop(sheetCtx);
                  _declineMatch(matchId);
                },
                child: const Text('Decline'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.pop(sheetCtx);
                  _acceptMatch(matchId);
                },
                style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green[700]),
                icon: const Icon(Icons.volunteer_activism),
                label: const Text('Accept'),
              ),
            ),
          ]),
        ],
      );
    }
    if (matchId != null &&
        (matchStatus == 'ACCEPTED' || matchStatus == 'COMPLETED')) {
      return ElevatedButton.icon(
        onPressed: () {
          Navigator.pop(sheetCtx);
          _viewRecipientContact(matchId);
        },
        style: ElevatedButton.styleFrom(backgroundColor: Colors.green[700]),
        icon: const Icon(Icons.contact_phone),
        label: const Text('View recipient contact'),
      );
    }
    final ended = matchStatus == 'REJECTED' ||
        matchStatus == 'EXPIRED' ||
        (matchStatus == 'FOUND' && (secs ?? 1) <= 0);

    // Not yet invited (or a prior invite lapsed): let an available donor
    // proactively volunteer, as long as the request itself is still open.
    final requestId = alert['request_id'] as int?;
    final requestOpen = (alert['status']?.toString() ?? 'Pending') == 'Pending';
    if (!ended && requestId != null && requestOpen) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(sheetCtx);
              _volunteerForRequest(requestId);
            },
            style:
                ElevatedButton.styleFrom(backgroundColor: Colors.green[700]),
            icon: const Icon(Icons.volunteer_activism),
            label: const Text('Volunteer to Donate'),
          ),
          const SizedBox(height: 8),
          Text(
            'Or wait to be invited automatically if the engine matches you.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey[600], fontSize: 12),
          ),
        ],
      );
    }

    return Text(
      ended
          ? 'This invitation has expired or ended.'
          : 'You will be invited to donate if you are matched with this request.',
      textAlign: TextAlign.center,
      style: TextStyle(color: Colors.grey[600], fontSize: 13),
    );
  }

  void _showAlertDetail(Map<String, dynamic> alert) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetCtx) {
        final urgency = alert['urgency_level']?.toString() ?? 'Low';
        final color = _urgencyColor(urgency);
        return Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: color.withAlpha(25),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    alert['blood_group_needed']?.toString() ?? '?',
                    style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.bold,
                        fontSize: 18),
                  ),
                ),
                const SizedBox(width: 12),
                Text(urgency,
                    style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.bold,
                        fontSize: 16)),
                const Spacer(),
                IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context)),
              ]),
              const SizedBox(height: 16),
              _detailRow(Icons.water_drop_outlined, 'Blood Group Needed',
                  alert['blood_group_needed']?.toString() ?? '?'),
              _detailRow(Icons.location_on_outlined, 'Location',
                  alert['location_hint']?.toString() ?? 'N/A'),
              _detailRow(Icons.straighten, 'Distance',
                  formatDistance(alert['distance_km'] as num?)),
              _detailRow(Icons.bloodtype, 'Units Needed',
                  '${alert['units_required'] ?? '?'}'),
              _detailRow(Icons.radar, 'Search Radius',
                  '${(alert['current_radius_km'] as num?)?.toInt() ?? 5} km'),
              _detailRow(Icons.access_time, 'Requested',
                  _timeAgo(alert['created_at']?.toString())),
              const SizedBox(height: 20),
              if (_hasDonorProfile)
                LiveCountdown(
                  deadline: alert['respond_deadline'] as DateTime?,
                  onExpired: _loadAlerts,
                  builder: (_, secondsLeft) =>
                      _matchActions(alert, sheetCtx, secondsLeft),
                )
              else
                ElevatedButton.icon(
                  onPressed: _showEnrolmentSheet,
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green[600]),
                  icon: const Icon(Icons.person_add),
                  label: const Text('Enrol as Donor to Respond'),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _detailRow(IconData icon, String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Icon(icon, size: 18, color: Colors.grey[600]),
          const SizedBox(width: 10),
          Text('$label: ',
              style: const TextStyle(
                  fontWeight: FontWeight.w600, fontSize: 13)),
          Expanded(
            child: Text(value,
                style: TextStyle(fontSize: 13, color: Colors.grey[700]),
                overflow: TextOverflow.ellipsis),
          ),
        ]),
      );
}
