import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../camera_client.dart';
import '../ptp_constants.dart';
import '../ptp_session.dart';
import '../remote_control.dart';
import 'canon_constants.dart';
import 'canon_eos_profile.dart';
import 'canon_events.dart';
import 'canon_live_view.dart';
import 'canon_property_values.dart';

const _canonSettings = {
  RemoteSetting.shutterSpeed: CanonEosProperty.shutterSpeed,
  RemoteSetting.aperture: CanonEosProperty.aperture,
  RemoteSetting.iso: CanonEosProperty.iso,
  RemoteSetting.exposureCompensation: CanonEosProperty.exposureCompensation,
  RemoteSetting.whiteBalance: CanonEosProperty.whiteBalance,
  RemoteSetting.driveMode: CanonEosProperty.driveMode,
  RemoteSetting.afMode: CanonEosProperty.afMode,
};

/// Live view's start (2 properties, each with busy retries), the frame in
/// flight and both restores.
const _liveViewCloseTransactions = 2 * canonLiveViewBusyAttempts + 1 + 2;

/// Zoom (0x9158) levels: off, 5x and 10x.
const canonZoomLevels = [1, 5, 10];

/// Where [point] of the live-view image lies in the coordinates
/// SetLiveAfFrame (0x915A) and ZoomPosition (0x9159) take.
///
/// Unverified on hardware: this assumes the camera counts sensor pixels
/// ([space], 6720 x 4480 on the EOS R) from the image's top-left corner,
/// and that the position names the centre of the AF frame or magnified
/// area. The EOS R answered OK to the centre (3360, 2240), but nobody saw
/// where the frame went. If it wants another scale, or the frame's
/// top-left corner, change it here. The far edges map to the last pixel,
/// not one past it.
({int x, int y}) canonLiveViewPosition(
  NormalizedPoint point,
  ({int width, int height}) space,
) => (
  x: min((point.x * space.width).round(), space.width - 1),
  y: min((point.y * space.height).round(), space.height - 1),
);

/// The commands, in order, that magnify live view to [level] around
/// [center]: ZoomPosition first, then Zoom. Going back to [unzoomed] needs
/// no position.
///
/// Unverified on hardware: on the EOS R, Zoom 5 alone answered OK but the
/// frames were not magnified. Whether ZoomPosition must come first, after,
/// or not at all is open; change the order here.
List<(int, List<int>)> canonZoomSteps(
  int level,
  NormalizedPoint center,
  ({int width, int height}) space, {
  required int unzoomed,
}) {
  final (:x, :y) = canonLiveViewPosition(center, space);
  return [
    if (level != unzoomed) (CanonEosOperation.zoomPosition, [x, y]),
    (CanonEosOperation.zoom, [level]),
  ];
}

/// Remote shooting on a Canon EOS, fed by the profile's GetEvent poller.
class CanonRemoteControl implements RemoteControl {
  CanonRemoteControl._(
    this._session,
    Set<int> supported,
    this._quirks, {
    required this._setPollInterval,
    required this._idlePollInterval,
  }) : _canSet = supported.contains(CanonEosOperation.setDevicePropValueEx),
       canTrigger = _canRelease(supported),
       canTouchAf =
           supported.contains(CanonEosOperation.doAf) &&
           (supported.contains(CanonEosOperation.setLiveAfFrame) ||
               supported.contains(CanonEosOperation.zoomPosition)),
       _canSetAfFrame = supported.contains(CanonEosOperation.setLiveAfFrame),
       zoomLevels = supported.contains(CanonEosOperation.zoom)
           ? canonZoomLevels
           : const [],
       liveView =
           supported.contains(CanonEosOperation.getViewFinderData) &&
               supported.contains(CanonEosOperation.setDevicePropValueEx)
           ? CanonLiveView(_session, output: _quirks.liveViewOutput)
           : null;

  static const minRemotePollInterval = Duration(milliseconds: 250);
  static const maxRemotePollInterval = Duration(milliseconds: 500);

  /// Null unless the camera reports events and can be released or set.
  /// [setPollInterval] changes the profile's GetEvent interval; the remote
  /// returns it to [idlePollInterval] on [close].
  static CanonRemoteControl? from(
    PtpSession session,
    Set<int> supported,
    CanonEosQuirks quirks, {
    required void Function(Duration interval) setPollInterval,
    required Duration idlePollInterval,
  }) {
    assert(
      quirks.remotePollInterval >= minRemotePollInterval &&
          quirks.remotePollInterval <= maxRemotePollInterval,
      'The remote poll interval must be within 250-500 ms',
    );
    final offersAny =
        _canRelease(supported) ||
        supported.contains(CanonEosOperation.setDevicePropValueEx);
    if (!supported.contains(CanonEosOperation.getEvent) || !offersAny) {
      return null;
    }
    return CanonRemoteControl._(
      session,
      supported,
      quirks,
      setPollInterval: setPollInterval,
      idlePollInterval: idlePollInterval,
    );
  }

  static bool _canRelease(Set<int> supported) =>
      supported.contains(CanonEosOperation.remoteReleaseOn) &&
      supported.contains(CanonEosOperation.remoteReleaseOff);

  final PtpSession _session;
  final CanonEosQuirks _quirks;
  final void Function(Duration interval) _setPollInterval;
  final Duration _idlePollInterval;
  final bool _canSet;
  final bool _canSetAfFrame;

  @override
  final CanonLiveView? liveView;

  @override
  final bool canTrigger;

  @override
  final bool canTouchAf;

  @override
  final List<int> zoomLevels;

  final _values = <int, int>{};
  final _allowed = <int, List<int>>{};
  final _settingChanges = StreamController<RemoteSettingState>.broadcast();
  final _captureStarted = StreamController<void>.broadcast();
  final _captureEnded = StreamController<void>.broadcast();
  final _events = StreamController<CanonEvent>.broadcast(sync: true);
  bool _open = false;
  bool _triggering = false;

  /// Set by [close] until the next [open]; a trigger meanwhile is busy.
  bool _closing = false;

  /// Completes once a running trigger has let go of its buttons.
  Completer<void>? _pressing;
  bool _disposed = false;

  /// Whether this camera sent CameraStatusChanged in this session.
  bool _sawStatus = false;

  /// The last CameraStatusChanged said a capture runs.
  bool _capturing = false;

  /// A press was sent and no release has succeeded since.
  bool _halfHeld = false;
  bool _fullHeld = false;

  /// Takes the events of one GetEvent batch, the attach dump included.
  void noteEvents(List<CanonEvent> events) {
    if (_disposed) {
      return;
    }
    // Before the events are handed on, so a status later in this batch
    // already counts.
    _sawStatus |= events.any((event) => event is CanonCameraStatusChanged);
    final before = {
      for (final setting in RemoteSetting.values) setting: current(setting),
    };
    for (final event in events) {
      switch (event) {
        case CanonPropertyChanged(:final property, u32: final value?):
          _values[property] = value;
        case CanonAllowedValues(:final property, :final values):
          _allowed[property] = values;
        case CanonCameraStatusChanged(status: CanonCameraStatus.capturing):
          _capturing = true;
          _captureStarted.add(null);
        case CanonCameraStatusChanged(status: CanonCameraStatus.idle)
            when _capturing:
          _capturing = false;
          _captureEnded.add(null);
        default:
          break;
      }
      _events.add(event);
    }
    for (final setting in RemoteSetting.values) {
      final now = current(setting);
      if (now != null && now != before[setting]) {
        _settingChanges.add(now);
      }
    }
  }

  @override
  List<RemoteSetting> get settings => [
    for (final MapEntry(key: setting, value: property)
        in _canonSettings.entries)
      if (_values.containsKey(property)) setting,
  ];

  @override
  RemoteSettingState? current(RemoteSetting setting) {
    final property = _canonSettings[setting]!;
    final value = _values[property];
    if (value == null) {
      return null;
    }
    final allowed = _allowed[property] ?? const [];
    RemoteSettingValue labelled(int raw) =>
        RemoteSettingValue(raw, canonValueLabel(property, raw));
    return RemoteSettingState(
      setting: setting,
      value: labelled(value),
      allowed: allowed.map(labelled).toList(),
      locked:
          !_canSet ||
          allowed.length <= 1 ||
          canonLockedByMode(property, _values[CanonEosProperty.aeMode]),
    );
  }

  @override
  Stream<RemoteSettingState> get settingChanges => _settingChanges.stream;

  @override
  Future<void> set(RemoteSetting setting, int value) async {
    final state = current(setting);
    if (state == null || state.locked) {
      throw StateError('${setting.name} cannot be changed now');
    }
    if (!state.allowed.any((allowed) => allowed.raw == value)) {
      throw ArgumentError.value(value, 'value', 'not allowed now');
    }
    await _executeRetryingBusy(
      CanonEosOperation.setDevicePropValueEx,
      dataOut: canonPropertyPayload(_canonSettings[setting]!, value),
    );
  }

  @override
  Stream<void> get captureStarted => _captureStarted.stream;

  /// 0xC18B back to 0 after a capture. The EOS R sends 0xC185 as the
  /// capture starts, before the file is on the card; by now it is expected
  /// to be there, and the periodic diff is the backstop.
  @override
  Stream<void> get captureEnded => _captureEnded.stream;

  /// Half press, full press, then both released. The shot counts once the
  /// camera reports a capture (0xC18B = 1, or 0xC185 on a body that sends
  /// no status): the EOS R accepts the release and stays silent when
  /// autofocus fails. Live view is held from the press until the camera is
  /// idle again (0xC18B = 0), or the exposure time plus a margin. The EOS R
  /// sends 0xC185 at the start of a capture, before the file is saved.
  @override
  Future<TriggerResult> trigger() async {
    if (!canTrigger) {
      throw UnsupportedError('This camera offers no remote release');
    }
    if (_triggering || _closing) {
      return TriggerResult.busy;
    }
    _triggering = true;
    final pressing = _pressing = Completer<void>();
    void Function() release = () {};
    _CaptureWatch? capture;
    var handedOver = false;
    try {
      release = liveView?.hold() ?? release;
      final exposure = _exposure();
      _halfHeld = true;
      final half = await _press(CanonRemoteRelease.halfPress);
      if (half == PtpResponseCode.deviceBusy) {
        _halfHeld = false;
        return TriggerResult.busy;
      }
      if (half != PtpResponseCode.ok) {
        await _releaseButtons();
        return TriggerResult.afFailed;
      }
      try {
        // Opened only now: events during autofocus are not this shot.
        capture = _CaptureWatch(_events.stream, () => _sawStatus);
        _fullHeld = true;
        final full = await _press(CanonRemoteRelease.fullPress, exposure);
        if (full == PtpResponseCode.deviceBusy) {
          _fullHeld = false;
          return TriggerResult.busy;
        }
        if (full != PtpResponseCode.ok) {
          throw PtpResponseException(CanonEosOperation.remoteReleaseOn, full);
        }
      } finally {
        await _releaseButtons(exposure);
        _endPressing(pressing);
      }
      final started = await capture.started
          .timeout(_quirks.captureStartTimeout + exposure)
          .then((_) => true, onError: (_) => false);
      if (!started) {
        return TriggerResult.afFailed;
      }
      handedOver = true;
      final watch = capture;
      watch.ended
          .timeout(exposure + _quirks.captureHoldMargin)
          .then<void>((_) {}, onError: (_) {})
          .whenComplete(() {
            watch.cancel();
            release();
          });
      return TriggerResult.fired;
    } finally {
      _triggering = false;
      _endPressing(pressing);
      if (!handedOver) {
        capture?.cancel();
        release();
      }
    }
  }

  void _endPressing(Completer<void> pressing) {
    if (!pressing.isCompleted) {
      pressing.complete();
    }
    if (identical(_pressing, pressing)) {
      _pressing = null;
    }
  }

  /// Lets go of every button still held, full press first. Best effort: a
  /// button whose release fails stays marked, for [close] to try again.
  Future<void> _releaseButtons([Duration exposure = Duration.zero]) async {
    if (_fullHeld) {
      await _letGo(
        CanonRemoteRelease.fullPress,
        exposure,
      ).then<void>((_) => _fullHeld = false, onError: (_) {});
    }
    if (_halfHeld) {
      await _letGo(CanonRemoteRelease.halfPress)
          .then<void>((_) => _halfHeld = false, onError: (_) {});
    }
  }

  Duration _exposure() {
    final tv = _values[CanonEosProperty.shutterSpeed];
    return (tv == null ? null : canonShutterDuration(tv)) ?? Duration.zero;
  }

  /// A per-call timeout covering a long exposure the release may wait for.
  Duration? _releaseTimeout(Duration exposure) {
    final needed = exposure + _quirks.captureHoldMargin;
    return needed > _session.responseTimeout ? needed : null;
  }

  /// The response code of RemoteReleaseOn, after busy retries.
  Future<int> _press(int button, [Duration exposure = Duration.zero]) async {
    for (var attempt = 1; ; attempt++) {
      int code;
      try {
        code = (await _session.execute(
          CanonEosOperation.remoteReleaseOn,
          params: [button, CanonRemoteRelease.withAutofocus],
          acceptedCodes: const {PtpResponseCode.ok, PtpResponseCode.deviceBusy},
          timeout: _releaseTimeout(exposure),
        )).code;
      } on PtpResponseException catch (error) {
        code = error.responseCode;
      }
      if (code != PtpResponseCode.deviceBusy ||
          attempt >= _quirks.shutterBusyRetry.attempts) {
        return code;
      }
      await Future<void>.delayed(_quirks.shutterBusyRetry.delay);
    }
  }

  Future<void> _letGo(int button, [Duration exposure = Duration.zero]) async {
    await _session.execute(
      CanonEosOperation.remoteReleaseOff,
      params: [button],
      timeout: _releaseTimeout(exposure),
    );
  }

  Future<void> _executeRetryingBusy(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
  }) async {
    for (var attempt = 1; ; attempt++) {
      final result = await _session.execute(
        opcode,
        params: params,
        dataOut: dataOut,
        acceptedCodes: const {PtpResponseCode.ok, PtpResponseCode.deviceBusy},
      );
      if (result.code == PtpResponseCode.ok) {
        return;
      }
      if (attempt >= _quirks.shutterBusyRetry.attempts) {
        throw PtpResponseException(opcode, result.code);
      }
      await Future<void>.delayed(_quirks.shutterBusyRetry.delay);
    }
  }

  /// Moves the AF frame with SetLiveAfFrame, or with ZoomPosition when the
  /// camera refuses it, then runs DoAf.
  @override
  Future<void> focusAt(NormalizedPoint point) async {
    if (!canTouchAf) {
      throw UnsupportedError('This camera offers no touch AF');
    }
    final (:x, :y) = canonLiveViewPosition(point, _quirks.liveViewSpace);
    var placed = false;
    if (_canSetAfFrame) {
      try {
        await _executeRetryingBusy(
          CanonEosOperation.setLiveAfFrame,
          dataOut: canonAfFramePayload(x, y),
        );
        placed = true;
      } on PtpResponseException catch (error) {
        // Some bodies refuse it; ZoomPosition moves the frame instead.
        if (error.responseCode == PtpResponseCode.deviceBusy) {
          rethrow;
        }
      }
    }
    if (!placed) {
      await _executeRetryingBusy(
        CanonEosOperation.zoomPosition,
        params: [x, y],
      );
    }
    await _executeRetryingBusy(CanonEosOperation.doAf);
  }

  /// Moves the magnified area to [center] first, then sets the level.
  @override
  Future<void> zoom(int level, NormalizedPoint center) async {
    if (!zoomLevels.contains(level)) {
      throw ArgumentError.value(level, 'level', 'not one of $zoomLevels');
    }
    for (final (opcode, params) in canonZoomSteps(
      level,
      center,
      _quirks.liveViewSpace,
      unzoomed: zoomLevels.first,
    )) {
      await _executeRetryingBusy(opcode, params: params);
    }
  }

  /// Polls GetEvent at the remote interval, so changes on the body show
  /// fast.
  @override
  Future<void> open() async {
    _closing = false;
    if (_open) {
      return;
    }
    _open = true;
    _setPollInterval(_quirks.remotePollInterval);
  }

  /// Stops live view, which hands the view back to the camera's screen,
  /// and polls at the idle interval again. Until the next [open], [trigger]
  /// answers busy. A trigger still pressing is let
  /// finish its press and release first, so the two never interleave; its
  /// wait for the capture afterwards does not hold [close] up.
  @override
  Future<void> close() async {
    _closing = true;
    if (_open) {
      _open = false;
      _setPollInterval(_idlePollInterval);
    }
    await _pressing?.future;
    await _releaseButtons();
    await liveView?.stop();
  }

  /// The longest [close] can take on a camera that answers within
  /// [responseTimeout]: a running trigger's half presses and release, its
  /// full presses and release on the exposure's timeout, then live view's
  /// queued start with its busy retries, the frame in flight and both
  /// restores.
  Duration closeBudget(Duration responseTimeout) {
    final exposure = _releaseTimeout(_exposure()) ?? responseTimeout;
    final perButton = _quirks.shutterBusyRetry.attempts + 1;
    return responseTimeout * (perButton + _liveViewCloseTransactions) +
        exposure * perButton +
        _quirks.shutterBusyRetry.delay *
            (2 * _quirks.shutterBusyRetry.attempts) +
        canonLiveViewBusyRetryDelay * canonLiveViewBusyAttempts * 2;
  }

  /// Ends every stream once the session is over.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unawaited(_settingChanges.close());
    unawaited(_captureStarted.close());
    unawaited(_captureEnded.close());
    unawaited(_events.close());
    liveView?._dispose();
  }
}

/// The capture a release caused, as the GetEvent poller reports it.
/// StorageInfoChanged stands in for the status only on a body that has
/// sent none.
class _CaptureWatch {
  _CaptureWatch(Stream<CanonEvent> events, bool Function() sawStatus) {
    _subscription = events.listen((event) {
      switch (event) {
        case CanonStorageChanged() when !sawStatus():
          _complete(_started);
          _complete(_ended);
        case CanonCameraStatusChanged(status: CanonCameraStatus.capturing):
          _complete(_started);
        case CanonCameraStatusChanged(status: CanonCameraStatus.idle)
            when _started.isCompleted:
          _complete(_ended);
        default:
          break;
      }
    });
  }

  late final StreamSubscription<CanonEvent> _subscription;
  final _started = Completer<void>();
  final _ended = Completer<void>();

  Future<void> get started => _started.future;

  /// The camera idle again after the capture.
  Future<void> get ended => _ended.future;

  static void _complete(Completer<void> completer) {
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  void cancel() => unawaited(_subscription.cancel());
}

/// [LiveView] on [CanonLiveViewLoop], one loop per [start].
class CanonLiveView implements LiveView {
  CanonLiveView(this._session, {required this.output});

  final PtpSession _session;

  /// The EVF output (0xD1B0) while live view runs.
  final int output;
  final _holds = LiveViewHolds();
  final _frames = StreamController<Uint8List>.broadcast();
  CanonLiveViewLoop? _loop;

  /// The counts of loops before [_loop], less those before the last reset.
  LiveViewCounters _counted = LiveViewCounters.zero;

  /// The last start or stop; the next one waits for it, so the property
  /// changes of two loops never interleave.
  Future<void> _pending = Future.value();
  double? _fpsCap;

  /// Whether a hold is outstanding.
  bool get isHeld => _holds.isHeld;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Future<void> start() => _serialize(_start);

  @override
  Future<void> stop() => _serialize(() async => _loop?.stop());

  Future<void> _serialize(Future<void> Function() step) {
    final run = _pending.then((_) => step());
    _pending = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// A loop that failed has stopped itself; its restore runs before the new
  /// loop turns the EVF on.
  Future<void> _start() async {
    final previous = _loop;
    if (previous != null && !previous.isStopping) {
      return;
    }
    if (previous != null) {
      await previous.stop();
      _counted += _countersOf(previous);
    }
    final loop = _loop = CanonLiveViewLoop(
      _session,
      output: output,
      minFrameInterval: _interval(_fpsCap),
      holds: _holds,
    );
    loop.frames.listen(
      (frame) {
        if (!_frames.isClosed) _frames.add(frame);
      },
      onError: (Object error, StackTrace stackTrace) {
        _countWatchdog(error);
        if (!_frames.isClosed) _frames.addError(error, stackTrace);
      },
    );
    try {
      await loop.start();
    } catch (error) {
      _countWatchdog(error);
      rethrow;
    }
  }

  void _countWatchdog(Object error) {
    if (isWatchdogAbort(error)) {
      _counted += const LiveViewCounters(watchdogAborts: 1);
    }
  }

  static LiveViewCounters _countersOf(CanonLiveViewLoop? loop) => loop == null
      ? LiveViewCounters.zero
      : LiveViewCounters(
          notReady: loop.notReadyCount,
          busy: loop.busyCount,
          errors: loop.errorCount,
        );

  @override
  LiveViewCounters get counters => _counted + _countersOf(_loop);

  @override
  void resetCounters() => _counted = LiveViewCounters.zero - _countersOf(_loop);

  @override
  double? get fpsCap => _fpsCap;

  @override
  set fpsCap(double? value) {
    assert(value == null || value > 0, 'fpsCap must be positive');
    _fpsCap = value;
    _loop?.minFrameInterval = _interval(value);
  }

  static Duration? _interval(double? fps) => fps == null
      ? null
      : Duration(microseconds: Duration.microsecondsPerSecond ~/ fps);

  @override
  void Function() hold() => _holds.hold();

  void _dispose() => unawaited(_frames.close());
}
