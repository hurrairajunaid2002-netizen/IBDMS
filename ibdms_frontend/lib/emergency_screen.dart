import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'api_config.dart';
import 'services/live_match_sync.dart';
import 'services/blood_bank_service.dart';
import 'services/match_response_service.dart';
import 'utils/distance_format.dart';
import 'utils/map_location_service.dart';
import 'widgets/my_location_fab.dart';
import 'widgets/donor_contact_block.dart';
import 'widgets/match_decision_card.dart';
import 'widgets/match_found_overlay.dart';
import 'widgets/trust_factor.dart';

/// Emergency Blood Search — open to ALL authenticated users.
///
/// Live sync: polls GET /api/requests/{id}/live every 4 s while searching and
/// shows instant pop-ups when new FOUND / ACCEPTED matches arrive.
class EmergencyScreen extends StatefulWidget {
  final String token;
  final String userName;
  final String role;
  final bool embedInShell;

  const EmergencyScreen({
    super.key,
    required this.token,
    required this.userName,
    required this.role,
    this.embedInShell = false,
  });

  @override
  State<EmergencyScreen> createState() => _EmergencyScreenState();
}

class _EmergencyScreenState extends State<EmergencyScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // ── Map ───────────────────────────────────────────────────────────────────
  final MapController _mapController = MapController();
  bool _mapReady = false;
  static const _defaultLocation = LatLng(24.8607, 67.0011);

  // ── GPS ───────────────────────────────────────────────────────────────────
  LatLng? _deviceLocation;
  bool _gpsLoading = true;
  String _gpsError = '';

  // ── Form config ───────────────────────────────────────────────────────────
  String _selectedBloodGroup = 'A+';
  String _selectedUrgency = 'Critical';
  int _unitsRequired = 1;

  // ── Meeting blood bank (recipient picks when posting) ──────────────────────
  List<Map<String, dynamic>> _banks = [];
  Map<String, dynamic>? _selectedBank;
  bool _banksLoading = false;

  // ── Search state (local UI) ───────────────────────────────────────────────
  bool _isSearching = false;
  bool _searchComplete = false;
  String _searchStatus = ''; // Pending / Fulfilled / Cancelled / Unfulfilled

  // ── Live escalation state (from backend) ─────────────────────────────────
  int? _activeRequestId;
  double _currentRadiusKm = 5.0;
  double _nextRadiusKm = 10.0;
  int _matchedCount = 0;
  List<Map<String, dynamic>> _matchedDonors = [];
  List<String> _compatibleDonorGroups = [];
  final Map<int, Map<String, dynamic>> _authorizedByMatchId = {};

  // ── Countdown (local, synced from backend every 4 s) ──────────────────────
  static const int _stageDurationSeconds = 120;
  int _secondsUntilExpansion = _stageDurationSeconds;
  bool _awaitingExpansionRefresh = false;
  Timer? _countdownTimer;
  Timer? _recipientLocTimer;
  final LiveMatchSync _liveSync = LiveMatchSync();
  final GlobalKey _decisionSectionKey = GlobalKey();

  // ── Pulse animation ───────────────────────────────────────────────────────
  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAlpha;

  // ── Constants ─────────────────────────────────────────────────────────────
  static const _bloodGroups = [
    'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'
  ];
  static const _urgencies = ['Low', 'Medium', 'Critical'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1100));
    _pulseAlpha =
        Tween<double>(begin: 0.06, end: 0.28).animate(_pulseCtrl);
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestGps());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _isSearching) {
      _fetchLive();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pulseCtrl.dispose();
    _countdownTimer?.cancel();
    _recipientLocTimer?.cancel();
    _liveSync.stopPolling();
    _mapController.dispose();
    super.dispose();
  }

  // ── GPS ───────────────────────────────────────────────────────────────────

  Future<void> _requestGps() async {
    if (!mounted) return;
    setState(() { _gpsLoading = true; _gpsError = ''; });
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission()
            .timeout(const Duration(seconds: 6),
                onTimeout: () => LocationPermission.denied);
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        _applyLocation(_defaultLocation,
            banner: 'Location permission not granted. Using Karachi default.');
        return;
      }
      try {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) {
          _applyLocation(LatLng(last.latitude, last.longitude));
          _refineGps();
          return;
        }
      } catch (_) {}
      final pos = await Geolocator.getCurrentPosition(
              desiredAccuracy: LocationAccuracy.medium)
          .timeout(const Duration(seconds: 10));
      _applyLocation(LatLng(pos.latitude, pos.longitude));
    } catch (_) {
      _applyLocation(_defaultLocation,
          banner: 'GPS unavailable — using Karachi default location.');
    }
  }

  void _applyLocation(LatLng loc, {String? banner, bool animate = false}) {
    if (!mounted) return;
    setState(() {
      _deviceLocation = loc;
      _gpsLoading = false;
      _gpsError = banner ?? '';
    });
    if (_mapReady) {
      if (animate) {
        MapLocationService.animateMapTo(_mapController, target: loc, zoom: 14);
      } else {
        _mapController.move(loc, 12.0);
      }
    }
    // Load nearby blood banks so they show as pins on the map right away.
    if (_banks.isEmpty) _loadBanks();
  }

  Future<void> _refineGps() async {
    try {
      final pos = await Geolocator.getCurrentPosition(
              desiredAccuracy: LocationAccuracy.high)
          .timeout(const Duration(seconds: 10));
      if (mounted) {
        final loc = LatLng(pos.latitude, pos.longitude);
        setState(() => _deviceLocation = loc);
        if (_mapReady) {
          MapLocationService.animateMapTo(_mapController, target: loc, zoom: 14);
        }
      }
    } catch (_) {}
  }

  // ── Search ────────────────────────────────────────────────────────────────

  Future<void> _startSearch() async {
    if (_deviceLocation == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('GPS location not yet available.')));
      return;
    }
    setState(() {
      _isSearching = true;
      _searchComplete = false;
      _searchStatus = 'Pending';
      _activeRequestId = null;
      _currentRadiusKm = 5.0;
      _nextRadiusKm = 10.0;
      _secondsUntilExpansion = _stageDurationSeconds;
      _awaitingExpansionRefresh = false;
      _matchedCount = 0;
      _matchedDonors = [];
    });
    _liveSync.reset();
    _pulseCtrl.repeat(reverse: true);

    try {
      final res = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}/api/requests/create'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${widget.token}',
            },
            body: json.encode({
              'blood_group_needed': _selectedBloodGroup,
              'units_required': _unitsRequired,
              'urgency_level': _selectedUrgency,
              'request_latitude': _deviceLocation!.latitude,
              'request_longitude': _deviceLocation!.longitude,
              if (_selectedBank != null) ...{
                'meeting_bank_name': _selectedBank!['name'],
                'meeting_bank_lat': _selectedBank!['latitude'],
                'meeting_bank_lon': _selectedBank!['longitude'],
              },
            }),
          )
          .timeout(const Duration(seconds: 20));

      if (!mounted) return;

      if (res.statusCode == 201) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        await _applyLivePayload(data);
        _syncMapRadius();

        if (_searchStatus == 'Pending') {
          _startCountdown();
          _startLivePolling();
        } else {
          _endSearch(fromBackend: true);
        }
      } else {
        final err = json.decode(res.body);
        _failSearch(err['detail']?.toString() ?? 'Server error (${res.statusCode})');
      }
    } catch (e) {
      _failSearch('Connection error — check ${ApiConfig.baseUrl}');
    }
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_isSearching) return;
      setState(() {
        if (_secondsUntilExpansion > 0) {
          _secondsUntilExpansion--;
          _awaitingExpansionRefresh = false;
        } else if (!_awaitingExpansionRefresh) {
          _awaitingExpansionRefresh = true;
          _fetchLive();
        }
      });
    });
  }

  /// While a request is active, push the recipient's live GPS every 15s so an
  /// accepted donor can navigate to where they actually are (not the fixed
  /// posting point). Mirrors the donor-side location sync.
  void _startRecipientLocationPush() {
    _recipientLocTimer?.cancel();
    _pushRecipientLocation(); // immediate first push
    _recipientLocTimer = Timer.periodic(
        const Duration(seconds: 15), (_) => _pushRecipientLocation());
  }

  Future<void> _pushRecipientLocation() async {
    final reqId = _activeRequestId;
    if (!mounted || reqId == null) return;
    try {
      final pos = await Geolocator.getCurrentPosition(
              desiredAccuracy: LocationAccuracy.high)
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      setState(() => _deviceLocation = LatLng(pos.latitude, pos.longitude));
      await http
          .put(
            Uri.parse(
                '${ApiConfig.baseUrl}/api/requests/$reqId/recipient-location'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${widget.token}',
            },
            body: json.encode({
              'gps_latitude': pos.latitude,
              'gps_longitude': pos.longitude,
            }),
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  void _startLivePolling() {
    _startRecipientLocationPush();
    _liveSync.startWebSocket(
      token: widget.token,
      onWsMatch: (match) {
        if (!mounted) return;
        setState(() {
          final id = match['match_id'];
          if (id != null &&
              !_matchedDonors.any((d) => d['match_id'] == id)) {
            _matchedDonors = [..._matchedDonors, match];
            _matchedCount = _matchedDonors.length;
          }
        });
        unawaited(_triggerMatchPopups([match]));
      },
      // Instant flip to "Donor Found" the moment a donor accepts.
      onAccepted: (_) => unawaited(_fetchLive()),
    );
    _liveSync.startPolling(
      isActive: () => mounted && _isSearching && _activeRequestId != null,
      pollOnce: _fetchLive,
    );
  }

  /// Records match events as seen. Deliberately silent: a donor being alerted
  /// is not a found donor. The "donor accepted" notice and contact details are
  /// shown by [_hydrateAcceptedContacts] once the donor really accepts.
  Future<void> _triggerMatchPopups(List<Map<String, dynamic>> events) async {
    if (!mounted) return;
    for (final match in events) {
      final id = match['match_id'] as int?;
      if (id != null) _liveSync.markMatchSeen(id);
    }
  }

  /// Donors who accepted: fetch their contact details (recipient-authorised)
  /// and show them once.
  Future<void> _hydrateAcceptedContacts() async {
    for (final d in List<Map<String, dynamic>>.from(_matchedDonors)) {
      final id = d['match_id'] as int?;
      final status = d['status']?.toString() ?? '';
      if (id == null ||
          (status != 'ACCEPTED' && status != 'COMPLETED') ||
          _authorizedByMatchId.containsKey(id)) {
        continue;
      }
      final res = await MatchResponseService.detail(widget.token, id);
      if (!mounted) return;
      final auth = res.data['authorized'];
      if (res.ok && auth is Map) {
        final contact = Map<String, dynamic>.from(auth);
        setState(() => _authorizedByMatchId[id] = contact);
        await MatchFoundOverlay.notifyUser();
        if (!mounted) return;
        await _showContactUnlockedSheet(contact);
      }
    }
  }

  Future<void> _showContactUnlockedSheet(Map<String, dynamic> auth) async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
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
                auth['exchange'] == true
                    ? 'A replacement donor offered to help'
                    : 'A donor accepted your request!',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: Colors.green[800],
                    ),
              ),
              const SizedBox(height: 12),
              DonorContactBlock(
                authorized: auth,
                title: 'Donor contact',
                completed: (auth['status']?.toString() == 'COMPLETED'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _applyLivePayload(Map<String, dynamic> data) async {
    if (!mounted) return;
    setState(() {
      _activeRequestId = data['request_id'] as int? ?? _activeRequestId;
      _currentRadiusKm =
          (data['current_radius_km'] as num?)?.toDouble() ?? _currentRadiusKm;
      _nextRadiusKm =
          (data['next_radius_km'] as num?)?.toDouble() ?? _nextRadiusKm;
      _secondsUntilExpansion = data['seconds_until_expansion'] as int? ??
          _secondsUntilExpansion;
      _awaitingExpansionRefresh = false;
      _matchedCount = data['matched_count'] as int? ?? 0;
      _matchedDonors = (data['matched_donors'] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      _compatibleDonorGroups = (data['compatible_donor_groups'] as List? ?? [])
          .map((e) => e.toString())
          .toList();
      _searchStatus = data['status'] as String? ?? _searchStatus;
    });
    await _hydrateAcceptedContacts();
  }

  List<Map<String, dynamic>> _parseNewMatchEvents(Map<String, dynamic> data) {
    return (data['new_match_events'] as List? ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<void> _fetchLive() async {
    if (_activeRequestId == null || !mounted) return;
    try {
      final seen = _liveSync.seenMatchIds.join(',');
      final uri = Uri.parse(
        '${ApiConfig.baseUrl}/api/requests/$_activeRequestId/live'
        '${seen.isNotEmpty ? '?seen_match_ids=$seen' : ''}',
      );
      final res = await http.get(
        uri,
        headers: {'Authorization': 'Bearer ${widget.token}'},
      ).timeout(const Duration(seconds: 10));
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        final newStatus = data['status'] as String? ?? 'Pending';
        final newEvents = _parseNewMatchEvents(data);
        await _applyLivePayload(data);
        _syncMapRadius();

        if (newEvents.isNotEmpty && mounted) {
          await _triggerMatchPopups(newEvents);
        }

        if (newStatus != 'Pending') {
          _endSearch(fromBackend: true);
        }
      }
    } catch (_) {}
  }

  /// True only once a donor has actually accepted this request.
  bool get _donorFound => _matchedDonors.any((d) {
        final s = d['status']?.toString() ?? '';
        return s == 'ACCEPTED' || s == 'COMPLETED';
      });

  /// Card to feature: the accepted donor. Null (no card) while still searching.
  Map<String, dynamic>? get _featuredMatch {
    for (final d in _matchedDonors) {
      final status = d['status']?.toString() ?? '';
      if (status == 'ACCEPTED' || status == 'COMPLETED') return d;
    }
    return null;
  }

  Future<void> _cancelSearch() async {
    if (_activeRequestId == null) return;
    var cancelled = false;
    try {
      final res = await http.post(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/requests/$_activeRequestId/cancel'),
        headers: {'Authorization': 'Bearer ${widget.token}'},
      ).timeout(const Duration(seconds: 8));
      cancelled = res.statusCode == 200;
    } catch (_) {}
    if (!cancelled) {
      // Donors would still see the request, so do not claim it is gone.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not cancel. Please try again.')));
      }
      return;
    }
    _endSearch(fromBackend: false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Search cancelled.')));
    }
  }

  void _endSearch({required bool fromBackend}) {
    _countdownTimer?.cancel();
    _recipientLocTimer?.cancel();
    _liveSync.stopPolling();
    _liveSync.stopWebSocket();
    _pulseCtrl.stop();
    if (!mounted) return;
    setState(() {
      _isSearching = false;
      _searchComplete = fromBackend && _searchStatus == 'Fulfilled';
    });
    if (fromBackend && _searchStatus != 'Cancelled') {
      _syncMapRadius();
    }
  }

  void _failSearch(String msg) {
    _pulseCtrl.stop();
    if (!mounted) return;
    setState(() { _isSearching = false; });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _clearResults() {
    _recipientLocTimer?.cancel();
    _liveSync.reset();
    setState(() {
        _searchComplete = false;
        _searchStatus = '';
        _matchedDonors = [];
        _matchedCount = 0;
        _compatibleDonorGroups = [];
        _activeRequestId = null;
        _authorizedByMatchId.clear();
        _currentRadiusKm = 5.0;
        _nextRadiusKm = 10.0;
      });
  }

  void _syncMapRadius() {
    if (!_mapReady || _deviceLocation == null) return;
    _mapController.move(_deviceLocation!, _zoomForRadius(_currentRadiusKm));
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  double _zoomForRadius(double km) {
    if (km <= 5) return 12.0;
    if (km <= 10) return 11.5;
    if (km <= 20) return 10.5;
    if (km <= 30) return 9.5;
    return 8.5;
  }

  Color _urgencyColor(String u) => switch (u) {
        'Critical' => Colors.red,
        'Medium' => Colors.orange,
        _ => Colors.green,
      };

  String get _compatibilitySearchLabel {
    if (_compatibleDonorGroups.isEmpty) return '';
    return 'Alerting donors of all blood groups · compatible for transfusion: '
        '${_compatibleDonorGroups.join(', ')}';
  }

  String get _countdownLabel {
    final m = _secondsUntilExpansion ~/ 60;
    final s = _secondsUntilExpansion % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  // ── Map circle layers ─────────────────────────────────────────────────────

  List<CircleMarker> _buildCircles(LatLng center, double pulse) {
    if (!_isSearching && !_searchComplete) return [];
    final isComplete = !_isSearching && _searchComplete;
    final color = isComplete
        ? (_donorFound ? Colors.green : Colors.grey)
        : Colors.blue;
    return [
      CircleMarker(
        point: center,
        radius: _currentRadiusKm * 1000,
        useRadiusInMeter: true,
        color: color.withAlpha(
            isComplete ? 25 : (pulse * 255).toInt().clamp(15, 60)),
        borderColor: color.withAlpha(isComplete ? 200 : 160),
        borderStrokeWidth: 2.0,
      ),
    ];
  }

  List<Marker> _buildMarkers(LatLng center) => [
        Marker(
          point: center,
          width: 36,
          height: 36,
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFFB71C1C),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2.5),
              boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
            ),
            child: const Icon(Icons.person_pin, color: Colors.white, size: 18),
          ),
        ),
        ..._matchedDonors
            .where((d) => d['latitude'] != null && d['longitude'] != null)
            .map((d) {
          final lat = (d['latitude'] as num).toDouble();
          final lon = (d['longitude'] as num).toDouble();
          return Marker(
            point: LatLng(lat, lon),
            width: 28,
            height: 28,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.blue[700],
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: const Icon(Icons.bloodtype, color: Colors.white, size: 13),
            ),
          );
        }),
        // Nearby blood banks — tap a pin to set it as the meeting point.
        ..._banks.map((b) {
          final lat = (b['latitude'] as num).toDouble();
          final lon = (b['longitude'] as num).toDouble();
          final selected = _selectedBank != null && _selectedBank!['id'] == b['id'];
          return Marker(
            point: LatLng(lat, lon),
            width: selected ? 40 : 30,
            height: selected ? 40 : 30,
            child: GestureDetector(
              onTap: () {
                setState(() => _selectedBank = b);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Meeting point: ${b['name']}'),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              child: Container(
                decoration: BoxDecoration(
                  color: selected ? const Color(0xFF2E7D32) : Colors.teal[700],
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: selected ? Colors.white : Colors.white70,
                      width: selected ? 3 : 2),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 4)
                  ],
                ),
                child: Icon(Icons.local_hospital,
                    color: Colors.white, size: selected ? 20 : 15),
              ),
            ),
          );
        }),
      ];

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.embedInShell
          ? null
          : AppBar(
              title: const Text('Emergency Blood Search'),
              actions: [
                IconButton(
                  icon: const Icon(Icons.info_outline),
                  tooltip: 'How it works',
                  onPressed: _showInfoDialog,
                ),
              ],
            ),
      body: Column(
        children: [
          _buildFilterBar(),
          Expanded(child: _buildMapBody()),
          if (_searchComplete) _buildResultPanel(),
        ],
      ),
    );
  }

  /// True on the website's desktop/tablet shell, where the floating chat
  /// button sits in the map's bottom-right corner (phones have no such button).
  bool _chatButtonSharesCorner(BuildContext context) =>
      widget.embedInShell && MediaQuery.sizeOf(context).width >= 700;

  void _showInfoDialog() => showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('How the Search Works'),
          content: const Text(
              '1. Starts scanning at 5 km from your GPS position.\n\n'
              '2. If no compatible donors accept within 2 minutes, the '
              'radius expands by +5 km (→ 10, 15, 20 … up to 50 km).\n\n'
              '3. The search stops as soon as enough donors are found, '
              'you press Cancel, or the 50 km ceiling is reached.\n\n'
              'Open to all users — both Donors and Recipients can request blood.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Got it')),
          ],
        ),
      );

  // ── Filter bar ────────────────────────────────────────────────────────────

  Widget _buildFilterBar() =>
      widget.embedInShell ? _buildWebFilterBar() : _buildAppFilterBar();

  // Mobile app: unchanged layout (chips on the left, search on the right).
  Widget _buildAppFilterBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          // The chips share the space left of the button; Expanded keeps them
          // at the left edge and stops a long value from overflowing.
          Expanded(
            child: Row(
              children: [
                Flexible(
                    child: _infoChip('Blood Type', _selectedBloodGroup,
                        Colors.red.shade700)),
                const SizedBox(width: 8),
                Flexible(
                    child: _infoChip('Urgency', _selectedUrgency,
                        _urgencyColor(_selectedUrgency))),
              ],
            ),
          ),
          SizedBox(
            height: 40,
            child: ElevatedButton.icon(
              onPressed: (_isSearching || _gpsLoading) ? null : _startSearch,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: _isSearching
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.search, size: 18),
              label: Text(_isSearching ? 'Searching…' : 'Search'),
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(
            width: 34,
            height: 34,
            child: IconButton(
              padding: EdgeInsets.zero,
              icon: const Icon(Icons.tune, size: 20),
              onPressed: _isSearching ? null : _showConfigSheet,
            ),
          ),
        ],
      ),
    );
  }

  // Website: a toolbar - what you are searching for on the left, the actions
  // grouped together on the right.
  Widget _buildWebFilterBar() {
    final busy = _isSearching || _gpsLoading;
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < 560;
      return Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
        ),
        padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 20, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _webFilterPill(Icons.bloodtype_outlined, 'Blood type',
                      _selectedBloodGroup, Colors.red.shade700),
                  _webFilterPill(Icons.priority_high_rounded, 'Urgency',
                      _selectedUrgency, _urgencyColor(_selectedUrgency)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (compact)
              IconButton.outlined(
                tooltip: 'Search options',
                onPressed: _isSearching ? null : _showConfigSheet,
                icon: const Icon(Icons.tune, size: 20),
              )
            else
              OutlinedButton.icon(
                onPressed: _isSearching ? null : _showConfigSheet,
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('Options'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF334155),
                  side: const BorderSide(color: Color(0xFFE2E8F0)),
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: busy ? null : _startSearch,
              icon: _isSearching
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.search, size: 20),
              label: Text(_isSearching ? 'Searching…' : 'Search donors'),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 22),
                textStyle: const TextStyle(
                    fontSize: 14.5, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _webFilterPill(
          IconData icon, String label, String value, Color color) =>
      Material(
        color: color.withAlpha(18),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: color.withAlpha(90)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _isSearching ? null : _showConfigSheet,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 6),
                Text('$label: ',
                    style: const TextStyle(
                        fontSize: 12.5, color: Color(0xFF64748B))),
                Text(value,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: color)),
              ],
            ),
          ),
        ),
      );

  Widget _infoChip(String label, String value, Color color) => GestureDetector(
        onTap: _isSearching ? null : _showConfigSheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: const TextStyle(fontSize: 9, color: Colors.grey)),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: color.withAlpha(25),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: color.withAlpha(100)),
              ),
              child: Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.bold,
                      fontSize: 13)),
            ),
          ],
        ),
      );

  /// Loads nearby blood banks and auto-selects the closest as the default
  /// meeting point. [setSheet] (optional) refreshes an open config sheet.
  Future<void> _loadBanks([void Function(void Function())? setSheet]) async {
    if (_deviceLocation == null || _banksLoading) return;
    setState(() => _banksLoading = true);
    setSheet?.call(() {});
    final banks = await BloodBankService.nearby(
      widget.token,
      _deviceLocation!.latitude,
      _deviceLocation!.longitude,
    );
    if (!mounted) return;
    setState(() {
      _banks = banks;
      _banksLoading = false;
      _selectedBank ??= banks.isNotEmpty ? banks.first : null;
    });
    setSheet?.call(() {});
  }

  void _showBankPicker(void Function(void Function()) setSheet) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (ctx, scroll) => Column(
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Choose a meeting blood bank',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            if (_banks.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                    'No blood banks found nearby. You can still post the '
                    'request and agree a place by phone after a donor accepts.',
                    textAlign: TextAlign.center),
              ),
            Expanded(
              child: ListView.separated(
                controller: scroll,
                itemCount: _banks.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final b = _banks[i];
                  final selected = _selectedBank != null &&
                      _selectedBank!['id'] == b['id'];
                  return ListTile(
                    leading: Icon(Icons.local_hospital,
                        color: selected
                            ? const Color(0xFFB71C1C)
                            : Colors.grey[600]),
                    title: Text(b['name']?.toString() ?? 'Blood bank'),
                    subtitle: Text([
                      formatDistance(b['distance_km'] as num?, away: true),
                      if (b['address'] != null) b['address'].toString(),
                    ].join(' · ')),
                    trailing: selected
                        ? const Icon(Icons.check_circle,
                            color: Color(0xFFB71C1C))
                        : null,
                    onTap: () {
                      setState(() => _selectedBank = b);
                      setSheet(() {});
                      Navigator.pop(ctx);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showConfigSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) {
          if (_banks.isEmpty && !_banksLoading) _loadBanks(setSheet);
          return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Configure Search',
                  style:
                      TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: _selectedBloodGroup,
                decoration:
                    const InputDecoration(labelText: 'Blood Group Required'),
                items: _bloodGroups
                    .map((g) => DropdownMenuItem(value: g, child: Text(g)))
                    .toList(),
                onChanged: (v) {
                  setState(() => _selectedBloodGroup = v!);
                  setSheet(() {});
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _selectedUrgency,
                decoration:
                    const InputDecoration(labelText: 'Urgency Level'),
                items: _urgencies
                    .map((u) => DropdownMenuItem(value: u, child: Text(u)))
                    .toList(),
                onChanged: (v) {
                  setState(() => _selectedUrgency = v!);
                  setSheet(() {});
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Text('Units required:'),
                  const SizedBox(width: 12),
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: _unitsRequired > 1
                        ? () {
                            setState(() => _unitsRequired--);
                            setSheet(() {});
                          }
                        : null,
                  ),
                  Text('$_unitsRequired',
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold)),
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline),
                    onPressed: _unitsRequired < 5
                        ? () {
                            setState(() => _unitsRequired++);
                            setSheet(() {});
                          }
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // ── Meeting blood bank ──────────────────────────────────────
              const Text('Meeting blood bank',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              InkWell(
                onTap: _banksLoading ? null : () => _showBankPicker(setSheet),
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey.shade400),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.local_hospital,
                          color: Color(0xFFB71C1C)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _banksLoading
                            ? const Text('Finding nearby blood banks…')
                            : Text(
                                _selectedBank?['name']?.toString() ??
                                    (_banks.isEmpty
                                        ? 'None found — tap to retry (optional)'
                                        : 'Tap to choose a meeting point'),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600),
                              ),
                      ),
                      if (_banksLoading)
                        const SizedBox(
                            width: 18,
                            height: 18,
                            child:
                                CircularProgressIndicator(strokeWidth: 2))
                      else
                        const Icon(Icons.chevron_right),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Apply')),
            ],
          ),
        );
        },
      ),
    );
  }

  // ── Map body ──────────────────────────────────────────────────────────────

  Widget _buildMapBody() {
    if (_gpsLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: Color(0xFFB71C1C)),
            SizedBox(height: 14),
            Text('Acquiring GPS location…',
                style: TextStyle(color: Colors.grey)),
            SizedBox(height: 6),
            Text('Takes up to 10 seconds.',
                style: TextStyle(fontSize: 11, color: Colors.grey)),
          ],
        ),
      );
    }

    final center = _deviceLocation!;
    return Stack(
      children: [
        // ── Map ──────────────────────────────────────────────────────────
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: center,
            initialZoom: 12.0,
            interactionOptions:
                const InteractionOptions(flags: InteractiveFlag.all),
            onMapReady: () {
              _mapReady = true;
              _mapController.move(center, 12.0);
            },
          ),
          children: [
            TileLayer(
              urlTemplate:
                  'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.example.ibdms_frontend',
            ),
            if (_isSearching || _searchComplete)
              AnimatedBuilder(
                animation: _pulseAlpha,
                builder: (_, _) => CircleLayer(
                    circles: _buildCircles(center, _pulseAlpha.value)),
              ),
            MarkerLayer(markers: _buildMarkers(center)),
          ],
        ),

        // ── GPS banner (dismissible) ──────────────────────────────────────
        if (_gpsError.isNotEmpty)
          Positioned(
            top: 8, left: 12, right: 12,
            child: Material(
              elevation: 4,
              borderRadius: BorderRadius.circular(10),
              color: Colors.orange[800],
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    const Icon(Icons.location_off,
                        color: Colors.white, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(_gpsError,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 11))),
                    GestureDetector(
                        onTap: () => setState(() => _gpsError = ''),
                        child: const Icon(Icons.close,
                            color: Colors.white, size: 16)),
                  ],
                ),
              ),
            ),
          ),

        // ── Live status card (active search) ─────────────────────────────
        if (_isSearching) _buildLiveStatusCard(center),

        // ── My Location FAB ───────────────────────────────────────────────
        Positioned(
          // Website: the floating chat button owns the bottom-right corner, so
          // the location button stacks above it, centred on the same line.
          right: _chatButtonSharesCorner(context) ? 4 : 16,
          bottom: _chatButtonSharesCorner(context) ? 84 : 24,
          child: MyLocationFab(
            mapController: _mapController,
            mapReady: _mapReady,
            onLocationUpdated: (loc) => setState(() => _deviceLocation = loc),
            onLocationResolved: (msg) {
              if (msg != null && msg.isNotEmpty) {
                setState(() => _gpsError = msg);
              }
            },
          ),
        ),
      ],
    );
  }

  // ── Live status card ──────────────────────────────────────────────────────

  Widget _buildLiveStatusCard(LatLng center) {
    final isAtCeiling = _currentRadiusKm >= 50.0;
    return Positioned(
      top: _gpsError.isNotEmpty ? 54 : 12,
      left: 12,
      right: 12,
      child: Card(
        elevation: 8,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Row 1: spinner + title + cancel button
              Row(
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Color(0xFFB71C1C)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _donorFound
                          ? 'Donor Found'
                          : 'Searching for Donors within ${_currentRadiusKm.toInt()} km…',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                  ),
                  // ── CANCEL BUTTON ──────────────────────────────────────
                  TextButton.icon(
                    onPressed: _cancelSearch,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.red,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.cancel_outlined, size: 16),
                    label: const Text('Cancel',
                        style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              if (_compatibilitySearchLabel.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.bloodtype_outlined,
                        size: 14, color: Colors.red[700]),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _compatibilitySearchLabel,
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey[800],
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 10),

              // Row 2: countdown bar
              if (!isAtCeiling) ...[
                Row(
                  children: [
                    Icon(Icons.timer_outlined,
                        size: 14, color: Colors.grey[600]),
                    const SizedBox(width: 6),
                    Text(
                      'Expanding to ${_nextRadiusKm.toInt()} km in  ',
                      style: TextStyle(
                          fontSize: 12, color: Colors.grey[700]),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFFB71C1C).withAlpha(20),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            color: const Color(0xFFB71C1C).withAlpha(80)),
                      ),
                      child: Text(
                        _countdownLabel,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'monospace',
                          color: Color(0xFFB71C1C),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                // Mini progress bar (2-min stage)
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: 1.0 -
                        (_secondsUntilExpansion.clamp(0, _stageDurationSeconds) /
                            _stageDurationSeconds),
                    minHeight: 4,
                    backgroundColor: Colors.grey[200],
                    color: const Color(0xFFB71C1C),
                  ),
                ),
                const SizedBox(height: 6),
              ] else ...[
                Row(children: [
                  Icon(Icons.warning_amber_outlined,
                      size: 14, color: Colors.orange[700]),
                  const SizedBox(width: 6),
                  Text('Maximum radius (50 km) reached.',
                      style: TextStyle(
                          fontSize: 12, color: Colors.orange[700])),
                ]),
                const SizedBox(height: 6),
              ],

              // Row 3: matched donors
              Row(
                children: [
                  Icon(
                    _donorFound
                        ? Icons.check_circle
                        : (_matchedCount > 0
                            ? Icons.hourglass_top
                            : Icons.person_search_outlined),
                    size: 14,
                    color: _donorFound
                        ? Colors.green[700]
                        : (_matchedCount > 0
                            ? Colors.orange[800]
                            : Colors.grey[500]),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _donorFound
                          ? 'A donor accepted your request'
                          : (_matchedCount > 0
                              ? 'Awaiting Donor Response — $_matchedCount eligible donor(s) alerted within ${_currentRadiusKm.toInt()} km'
                              : 'No donors in range yet — expanding soon…'),
                      style: TextStyle(
                        fontSize: 12,
                        color: _donorFound
                            ? Colors.green[700]
                            : (_matchedCount > 0
                                ? Colors.orange[800]
                                : Colors.grey[500]),
                      ),
                    ),
                  ),
                ],
              ),

              if (_featuredMatch != null) ...[
                const SizedBox(height: 12),
                KeyedSubtree(
                  key: _decisionSectionKey,
                  child: MatchDecisionCard(
                    match: _featuredMatch!,
                    authorized: _authorizedByMatchId[
                        _featuredMatch!['match_id'] as int? ?? -1],
                  ),
                ),
              ],

              // Stage breadcrumb
              const SizedBox(height: 6),
              _buildStageCrumbs(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStageCrumbs() {
    final stages = [5, 10, 15, 20, 25, 30, 35, 40, 45, 50];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: stages.map((s) {
          final reached = _currentRadiusKm >= s;
          final isCurrent = _currentRadiusKm.toInt() == s;
          return Container(
            margin: const EdgeInsets.only(right: 4),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: isCurrent
                  ? const Color(0xFFB71C1C)
                  : reached
                      ? Colors.red[100]
                      : Colors.grey[200],
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${s}km',
              style: TextStyle(
                fontSize: 9,
                fontWeight:
                    isCurrent ? FontWeight.bold : FontWeight.normal,
                color: isCurrent ? Colors.white : Colors.grey[700],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  // ── Result panel ──────────────────────────────────────────────────────────

  Widget _buildResultPanel() {
    final fulfilled = _searchStatus == 'Fulfilled';
    final statusColor = fulfilled ? Colors.green[800] : Colors.grey[700];
    final msg = fulfilled
        ? 'Donor Found — ${_matchedDonors.where((d) => d['status'] == 'ACCEPTED' || d['status'] == 'COMPLETED').length} donor(s) accepted.'
        : _searchStatus == 'Unfulfilled'
            ? 'No donors found within 50 km — Admin notified.'
            : 'Search completed.';

    return Container(
      color: Colors.white,
      // Cap the panel so a tall result (accepted donor + contact + action
      // buttons) scrolls inside this area instead of overflowing the screen.
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.55,
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: SingleChildScrollView(
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                fulfilled ? Icons.check_circle : Icons.info_outline,
                color: statusColor,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(msg,
                    style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: statusColor)),
              ),
              TextButton(
                  onPressed: _clearResults, child: const Text('Clear')),
            ],
          ),
          if (_featuredMatch != null) ...[
            const SizedBox(height: 10),
            MatchDecisionCard(
              match: _featuredMatch!,
              authorized: _authorizedByMatchId[
                  _featuredMatch!['match_id'] as int? ?? -1],
            ),
          ],
          if (_matchedDonors.isNotEmpty) ...[
            const Divider(height: 8),
            SizedBox(
              height: 148,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _matchedDonors.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (_, i) => _donorCard(_matchedDonors[i]),
              ),
            ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _donorCard(Map<String, dynamic> d) {
    final matchId = d['match_id'] as int?;
    final status = d['status']?.toString() ?? 'FOUND';
    final auth = matchId != null ? _authorizedByMatchId[matchId] : null;
    final name =
        d['donor_alias']?.toString() ?? d['name']?.toString() ?? 'Donor';
    final dist = d['distance_label']?.toString() ??
        formatDistance(d['distance_km'] as num?);
    final blood = d['blood_group']?.toString();
    final phone = auth?['phone']?.toString();
    final showPhone =
        (status == 'ACCEPTED' || status == 'COMPLETED') && phone != null;
    final trust = (status == 'ACCEPTED' || status == 'COMPLETED')
        ? TrustFactor.fromJson(d['trust'] ?? auth?['trust'])
        : null;

    Color badgeBg;
    Color badgeFg;
    String badgeLabel;
    switch (status) {
      case 'ACCEPTED':
      case 'COMPLETED':
        badgeBg = Colors.green[100]!;
        badgeFg = Colors.green[800]!;
        badgeLabel = 'Accepted';
        break;
      case 'CONTINUED_SEARCH':
        badgeBg = Colors.blue[100]!;
        badgeFg = Colors.blue[800]!;
        badgeLabel = 'Backup';
        break;
      default:
        badgeBg = Colors.orange[100]!;
        badgeFg = Colors.orange[800]!;
        badgeLabel = 'Awaiting reply';
    }

    return Container(
        width: 176,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.blue[50],
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.blue[200]!),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              Icon(Icons.bloodtype, size: 13, color: Colors.red[700]),
              const SizedBox(width: 4),
              Expanded(
                child: Text(name,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 12),
                    overflow: TextOverflow.ellipsis),
              ),
            ]),
            if (blood != null) ...[
              const SizedBox(height: 2),
              Text(blood, style: const TextStyle(fontSize: 11)),
            ],
            const SizedBox(height: 3),
            Text('📍 $dist', style: const TextStyle(fontSize: 11)),
            if (showPhone)
              Text('📞 $phone',
                  style: const TextStyle(fontSize: 11),
                  overflow: TextOverflow.ellipsis)
            else
              Text('🔒 Unlocks when donor accepts',
                  style: TextStyle(fontSize: 10, color: Colors.grey[600])),
            if (trust != null) ...[
              const SizedBox(height: 6),
              TrustFactorBar(trust: trust),
            ],
            const Spacer(),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: badgeBg, borderRadius: BorderRadius.circular(4)),
              child: Text(badgeLabel,
                  style: TextStyle(fontSize: 10, color: badgeFg)),
            ),
          ],
        ),
      );
  }
}
