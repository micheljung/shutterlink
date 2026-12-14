import 'dart:async';
import 'dart:typed_data';

import '../camera_client.dart';
import '../camera_profile.dart';
import '../dataset.dart';
import '../ptp_constants.dart';
import '../ptp_session.dart';
import '../remote_control.dart';
import '../shutter_control.dart';
import 'canon_constants.dart';
import 'canon_events.dart';

const _canonVendorExtensionId = 0x0B;
const _canonRawExtensions = ['.CR3', '.CR2', '.CRW'];
const _remoteModeExitTimeout = Duration(seconds: 1);

/// The EOS R refuses connections for 12-15 s after one closes; later
/// retries only wait for the next attempt to succeed.
const _canonReconnectPolicy = ReconnectPolicy(
  first: Duration(seconds: 15),
  repeat: Duration(seconds: 5),
);

/// Per-model behaviour that differs between EOS bodies.
class CanonEosQuirks {
  const CanonEosQuirks({
    this.deleteBusyAttempts = 3,
    this.deleteBusyDelay = const Duration(milliseconds: 200),
    this.shutterBusyRetry = const RetryPolicy(
      attempts: 3,
      delay: Duration(milliseconds: 200),
    ),
    this.releaseRetryDelay = const Duration(milliseconds: 100),
  });

  /// The EOS answers busy while it updates its catalog after a removal.
  final int deleteBusyAttempts;
  final Duration deleteBusyDelay;

  /// The press answered busy, e.g. while the last shot is still saved.
  final RetryPolicy shutterBusyRetry;

  /// The wait before a refused button release is sent again.
  final Duration releaseRetryDelay;
}

class CanonEosProfile implements CameraProfile {
  const CanonEosProfile({
    this.quirks = const CanonEosQuirks(),
    this.modelQuirks = const {},
  });

  final CanonEosQuirks quirks;

  /// Overrides of [quirks], keyed by the DeviceInfo model.
  final Map<String, CanonEosQuirks> modelQuirks;

  @override
  String get id => 'canon-eos';

  @override
  Set<int> get usbVendorIds => const {0x04A9};

  @override
  bool matches(PtpDeviceInfo info) =>
      info.vendorExtensionId == _canonVendorExtensionId ||
      info.manufacturer.startsWith('Canon');

  @override
  Future<ProfileConnection> attach(
    PtpSession session,
    PtpDeviceInfo info,
    ProfileOptions options,
  ) async {
    final supported = info.operationsSupported.toSet();
    Future<void> runIfSupported(int opcode, [List<int> params = const []]) =>
        supported.contains(opcode)
        ? session.execute(opcode, params: params)
        : Future.value();
    await runIfSupported(CanonEosOperation.setRemoteMode, const [
      CanonEosMode.remoteModeOn,
    ]);
    await runIfSupported(CanonEosOperation.setEventMode, const [
      CanonEosMode.eventModeOn,
    ]);
    final chosen = modelQuirks[info.model] ?? quirks;
    final connection = _CanonEosConnection(
      id,
      session,
      supported,
      chosen,
      options.onEventData,
      CanonEosShutter.from(
        session,
        supported,
        busyRetry: chosen.shutterBusyRetry,
        releaseRetryDelay: chosen.releaseRetryDelay,
      ),
    );
    if (supported.contains(CanonEosOperation.getEvent)) {
      final initialEvents = (await session.execute(CanonEosOperation.getEvent))
          .data;
      options.onEventData?.call(initialEvents);
      connection
        .._noteClock(parseCanonEvents(initialEvents))
        .._startPolling(options.eventPollInterval);
    }
    return connection;
  }
}

class _CanonEosConnection implements ProfileConnection {
  _CanonEosConnection(
    this.profileId,
    this._session,
    this._supported,
    this._quirks,
    this._onEventData,
    this.shutter,
  ) {
    _session.disconnected.then((_) => _stop());
  }

  @override
  final String profileId;

  @override
  final CanonEosShutter? shutter;

  @override
  RemoteControl? get remoteControl => null;

  final PtpSession _session;
  final Set<int> _supported;
  final CanonEosQuirks _quirks;
  final void Function(Uint8List data)? _onEventData;
  final _events = StreamController<ProfileEvent>();
  Timer? _pollTimer;
  bool _pollInFlight = false;

  /// The last camera-time property and when it arrived.
  ({int seconds, Stopwatch age})? _clock;

  @override
  Stream<ProfileEvent> get events => _events.stream;

  void _startPolling(Duration interval) {
    _pollTimer = Timer.periodic(interval, (_) => _poll());
  }

  void _stop() {
    _pollTimer?.cancel();
    if (!_events.isClosed) {
      _events.close();
    }
  }

  Future<void> _poll() async {
    if (_pollInFlight) {
      return;
    }
    _pollInFlight = true;
    try {
      final result = await _session.execute(CanonEosOperation.getEvent);
      _onEventData?.call(result.data);
      final events = parseCanonEvents(result.data);
      _noteClock(events);
      for (final event in events) {
        final forwarded = switch (event) {
          CanonObjectAdded(:final format)
              when format == PtpObjectFormat.association =>
            null,
          CanonObjectAdded(:final handle) ||
          CanonTransferRequested(:final handle) => ObjectAdded(handle),
          CanonObjectRemoved(:final handle) => ObjectRemoved(handle),
          CanonStorageChanged() => const StorageChanged(),
          CanonPropertyChanged() || CanonAllowedValues() => null,
        };
        if (forwarded != null && !_events.isClosed) {
          _events.add(forwarded);
        }
      }
    } on PtpResponseException {
      return;
    } on CameraDisconnectedException {
      return;
    } finally {
      _pollInFlight = false;
    }
  }

  void _noteClock(List<CanonEvent> events) {
    for (final event in events) {
      if (event case CanonPropertyChanged(
        property: CanonEosProperty.cameraTime,
        u32: final seconds?,
      )) {
        _clock = (seconds: seconds, age: Stopwatch()..start());
      }
    }
  }

  /// The camera-time property advanced by the time since it arrived.
  @override
  Future<DateTime?> fallbackCameraTime() async {
    final clock = _clock;
    if (clock == null) {
      return null;
    }
    final wall = DateTime.fromMillisecondsSinceEpoch(
      clock.seconds * Duration.millisecondsPerSecond +
          clock.age.elapsedMilliseconds,
      isUtc: true,
    );
    return DateTime(
      wall.year,
      wall.month,
      wall.day,
      wall.hour,
      wall.minute,
      wall.second,
      wall.millisecond,
    );
  }

  @override
  CameraObjectKind? kindOf(int format, String filename) => switch (format) {
    PtpObjectFormat.exifJpeg || PtpObjectFormat.jfif => CameraObjectKind.jpeg,
    CanonObjectFormat.crw ||
    CanonObjectFormat.cr2 ||
    CanonObjectFormat.cr3 => CameraObjectKind.raw,
    _ =>
      _canonRawExtensions.any(filename.toUpperCase().endsWith)
          ? CameraObjectKind.raw
          : null,
  };

  @override
  RetryPolicy get deleteBusyRetry => RetryPolicy(
    attempts: _quirks.deleteBusyAttempts,
    delay: _quirks.deleteBusyDelay,
  );

  @override
  ReconnectPolicy get reconnectPolicy => _canonReconnectPolicy;

  /// Lets go of a button the shutter still holds, then hands the camera back
  /// in remote mode, as on connect. Both are best effort.
  @override
  Future<void> detach() async {
    _stop();
    final shutter = this.shutter;
    if (shutter != null && shutter._held) {
      // Its own budget, enough to wait out a transaction still running.
      await shutter
          ._send(shutter._offOp)
          .timeout(_session.responseTimeout + _remoteModeExitTimeout)
          .then<void>((_) => shutter._held = false, onError: (_) {});
    }
    if (!_supported.contains(CanonEosOperation.setRemoteMode)) {
      return;
    }
    await _session
        .execute(
          CanonEosOperation.setRemoteMode,
          params: const [CanonEosMode.remoteModeOn],
        )
        .timeout(_remoteModeExitTimeout)
        .then<void>((_) {}, onError: (_) {});
  }
}

/// Fires an EOS through RemoteRelease (full press held for BULB), or times
/// BULB through BulbStart/BulbEnd on bodies that list only those. Neither
/// is verified on hardware beyond the EOS R's RemoteRelease.
class CanonEosShutter implements ShutterControl {
  CanonEosShutter._(
    this._session,
    this._onOp,
    this._offOp,
    this._params, {
    required this._canClick,
    required this._busyRetry,
    required this._releaseRetryDelay,
  });

  static const defaultBusyRetry = RetryPolicy(
    attempts: 3,
    delay: Duration(milliseconds: 200),
  );
  static const defaultReleaseRetryDelay = Duration(milliseconds: 100);

  /// Null unless the camera lists a usable pair of operations.
  static CanonEosShutter? from(
    PtpSession session,
    Set<int> supported, {
    RetryPolicy busyRetry = defaultBusyRetry,
    Duration releaseRetryDelay = defaultReleaseRetryDelay,
  }) {
    if (supported.contains(CanonEosOperation.remoteReleaseOn) &&
        supported.contains(CanonEosOperation.remoteReleaseOff)) {
      return CanonEosShutter._(
        session,
        CanonEosOperation.remoteReleaseOn,
        CanonEosOperation.remoteReleaseOff,
        const [CanonEosMode.fullPress],
        canClick: true,
        busyRetry: busyRetry,
        releaseRetryDelay: releaseRetryDelay,
      );
    }
    if (supported.contains(CanonEosOperation.bulbStart) &&
        supported.contains(CanonEosOperation.bulbEnd)) {
      // BulbStart and BulbEnd take no parameters and cannot take a photo
      // at the camera's own shutter speed.
      return CanonEosShutter._(
        session,
        CanonEosOperation.bulbStart,
        CanonEosOperation.bulbEnd,
        const [],
        canClick: false,
        busyRetry: busyRetry,
        releaseRetryDelay: releaseRetryDelay,
      );
    }
    return null;
  }

  final PtpSession _session;
  final int _onOp;
  final int _offOp;
  final List<int> _params;
  final RetryPolicy _busyRetry;
  final Duration _releaseRetryDelay;

  /// Whether [capture] works; false where only BulbStart/BulbEnd exist.
  final bool _canClick;

  @override
  bool get supportsPhoto => _canClick;

  /// A press was sent and no release has succeeded since: the camera may
  /// still hold the button, and a BULB exposure stay open.
  bool _held = false;

  Future<void> _send(int opcode) => _session.execute(opcode, params: _params);

  /// Presses the button, trying again while the camera answers busy.
  Future<void> _on() async {
    for (var attempt = 1; ; attempt++) {
      _held = true;
      final result = await _session.execute(
        _onOp,
        params: _params,
        acceptedCodes: const {PtpResponseCode.ok, PtpResponseCode.deviceBusy},
      );
      if (result.code == PtpResponseCode.ok) {
        return;
      }
      if (attempt >= _busyRetry.attempts) {
        throw PtpResponseException(_onOp, result.code);
      }
      await Future<void>.delayed(_busyRetry.delay);
    }
  }

  /// Releases the button, trying once more: a button left held would keep
  /// a BULB exposure open. A release while nothing is held, e.g. after the
  /// session was reopened, is sent too but its refusal is ignored, so a run
  /// cannot wedge on it.
  Future<void> _off() async {
    if (!_held) {
      try {
        await _send(_offOp);
      } on PtpResponseException {
        // Nothing this session pressed is held.
      }
      return;
    }
    try {
      await _send(_offOp);
    } on PtpResponseException {
      await Future<void>.delayed(_releaseRetryDelay);
      await _send(_offOp);
    }
    _held = false;
  }

  @override
  Future<void> capture() async {
    if (!_canClick) {
      throw UnsupportedError(
        'This camera only offers BULB over USB; set a BULB plan.',
      );
    }
    await _press();
    try {
      await _off();
    } on Exception catch (error) {
      throw ShutterHeldException(error);
    }
  }

  /// Presses the button. When that fails, releases it: the press may have
  /// reached the camera before the answer was lost.
  Future<void> _press() async {
    try {
      await _on();
    } catch (error) {
      await _off().then<void>((_) {}, onError: (_) {});
      if (_held) throw ShutterHeldException(error);
      rethrow;
    }
  }

  @override
  bool get supportsBulb => true;

  @override
  Future<void> bulbStart() => _press();

  @override
  Future<void> bulbEnd() => _off();
}
