import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ptp/ptp_camera_client.dart';
import '../../ptp/ptp_session.dart';
import '../../ptp/remote_control.dart';
import '../../ptpip/camera_client.dart';
import '../spacing.dart';
import 'remote_shooting_cubit.dart';

/// Live-view numbers for the hardware runs: the 30 s fps average the ship
/// bars are measured by, how long each frame took on the link, and the
/// live view's own [LiveViewCounters]. Shown only outside release builds.
/// Copy puts the numbers on the clipboard; Reset counts from zero, the
/// fps average included.
///
/// It is the sole owner of the session's [PtpSession.onTiming] tap while
/// mounted. A frame arrives right after its own transaction's response, so
/// the timing reported last before a frame is that frame's.
class LiveViewDebugOverlay extends StatefulWidget {
  const LiveViewDebugOverlay({
    super.key,
    required this.client,
    required this.cubit,
  });

  /// How often the numbers refresh while frames come.
  static const refreshInterval = Duration(milliseconds: 500);

  static const copyLabel = 'Copy stats';
  static const resetLabel = 'Reset';

  final CameraClient client;
  final RemoteShootingCubit cubit;

  @override
  State<LiveViewDebugOverlay> createState() => _LiveViewDebugOverlayState();
}

class _LiveViewDebugOverlayState extends State<LiveViewDebugOverlay> {
  static const _samples = 300;
  static const _percentile = 0.95;
  static const _overlayAlpha = 0.7;
  static const _overlayRadius = 12.0;
  static const _bytesPerKilobyte = 1024;

  PtpSession? _session;
  LiveView? get _liveView => widget.client.remoteControl?.liveView;
  StreamSubscription<Uint8List>? _frames;
  Timer? _refresh;
  PtpTiming? _pending;
  int _frameCount = 0;
  int? _lastFrameBytes;
  final _firstByte = ListQueue<Duration>();
  final _transfer = ListQueue<Duration>();
  final _overhead = ListQueue<Duration>();

  @override
  void initState() {
    super.initState();
    final session = _session = switch (widget.client) {
      final PtpCameraClient client => client.session,
      _ => null,
    };
    session?.onTiming = _tap;
    _frames = widget.cubit.frames.listen(_onFrame);
  }

  @override
  void dispose() {
    final session = _session;
    // Another owner may have taken the tap since; theirs stays.
    if (session != null && session.onTiming == _tap) {
      session.onTiming = null;
    }
    unawaited(_frames?.cancel());
    _refresh?.cancel();
    super.dispose();
  }

  void _tap(int _, PtpTiming timing) => _pending = timing;

  void _onFrame(Uint8List frame) {
    _frameCount++;
    _lastFrameBytes = frame.length;
    final timing = _pending;
    _pending = null;
    if (timing != null) {
      final firstByte = timing.firstByte;
      if (firstByte != null) {
        _add(_firstByte, firstByte);
        _add(_transfer, timing.response - firstByte);
      }
      final overhead = timing.channelOverhead;
      if (overhead != null) _add(_overhead, overhead);
    }
    // Refreshes only while frames come, so an idle screen settles.
    _refresh ??= Timer(LiveViewDebugOverlay.refreshInterval, () {
      _refresh = null;
      if (mounted) setState(() {});
    });
  }

  static void _add(ListQueue<Duration> samples, Duration sample) {
    samples.add(sample);
    if (samples.length > _samples) samples.removeFirst();
  }

  static String _ms(Duration duration) =>
      '${(duration.inMicroseconds / Duration.microsecondsPerMillisecond).toStringAsFixed(1)} ms';

  static String _spread(ListQueue<Duration> samples) {
    if (samples.isEmpty) return '-';
    final sorted = samples.sorted((a, b) => a.compareTo(b));
    final mean = Duration(
      microseconds:
          samples.map((sample) => sample.inMicroseconds).sum ~/ samples.length,
    );
    final p95 = sorted[((sorted.length * _percentile).ceil() - 1)];
    return 'mean ${_ms(mean)}, p95 ${_ms(p95)}';
  }

  void _reset() {
    _liveView?.resetCounters();
    widget.cubit.resetFps();
    _frameCount = 0;
    _lastFrameBytes = null;
    _pending = null;
    _firstByte.clear();
    _transfer.clear();
    _overhead.clear();
    setState(() {});
  }

  String get _text {
    final bytes = _lastFrameBytes;
    final counters = _liveView?.counters ?? LiveViewCounters.zero;
    return [
      'FPS       ${widget.cubit.averageFps.toStringAsFixed(1)} '
          '(${RemoteShootingCubit.fpsWindow.inSeconds} s avg)',
      'Frames    $_frameCount',
      'Frame     ${bytes == null ? '-' : '${(bytes / _bytesPerKilobyte).toStringAsFixed(1)} KB'}',
      'TTFB      ${_spread(_firstByte)}',
      'Transfer  ${_spread(_transfer)}',
      'Overhead  ${_spread(_overhead)}',
      'Not ready ${counters.notReady}',
      'Busy      ${counters.busy}',
      'Errors    ${counters.errors}',
      'Watchdog  ${counters.watchdogAborts}',
    ].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = _text;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: _overlayAlpha),
        borderRadius: BorderRadius.circular(_overlayRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Spacing.small),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IgnorePointer(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                  fontFeatures: const [ui.FontFeature.tabularFigures()],
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: () =>
                      unawaited(Clipboard.setData(ClipboardData(text: _text))),
                  child: const Text(LiveViewDebugOverlay.copyLabel),
                ),
                TextButton(
                  onPressed: _reset,
                  child: const Text(LiveViewDebugOverlay.resetLabel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
