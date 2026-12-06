import 'dart:async';

import 'package:flutter/material.dart';

/// Rebuilds [builder] every second with the seconds left, down to zero.
///
/// Give either an absolute [deadline] or the [seconds] the server reported; a
/// new server value restarts the count from it. The time left is derived from
/// the clock, so it stays right after the app has been in the background.
class LiveCountdown extends StatefulWidget {
  const LiveCountdown({
    super.key,
    this.deadline,
    this.seconds,
    required this.builder,
    this.onExpired,
    this.now = DateTime.now,
  });

  final DateTime? deadline;
  final int? seconds;
  final Widget Function(BuildContext context, int? secondsLeft) builder;
  final VoidCallback? onExpired;
  final DateTime Function() now;

  @override
  State<LiveCountdown> createState() => _LiveCountdownState();
}

class _LiveCountdownState extends State<LiveCountdown> {
  Timer? _timer;
  DateTime? _deadline;

  int? get _left {
    final deadline = _deadline;
    if (deadline == null) return null;
    final ms = deadline.difference(widget.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(LiveCountdown old) {
    super.didUpdateWidget(old);
    if (old.deadline != widget.deadline || old.seconds != widget.seconds) {
      _restart();
    }
  }

  void _restart() {
    _timer?.cancel();
    final seconds = widget.seconds;
    _deadline = widget.deadline ??
        (seconds == null ? null : widget.now().add(Duration(seconds: seconds)));
    if ((_left ?? 0) <= 0) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      setState(() {});
      if (_left == 0) {
        timer.cancel();
        widget.onExpired?.call();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _left);
}
