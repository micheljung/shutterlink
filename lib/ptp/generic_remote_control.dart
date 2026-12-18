import 'dart:async';
import 'dart:math' show max;

import 'camera_client.dart';
import 'dataset.dart';
import 'initiate_capture_shutter.dart';
import 'ptp_constants.dart';
import 'ptp_session.dart';
import 'remote_control.dart';

const _standardSettings = {
  RemoteSetting.shutterSpeed: PtpDeviceProperty.exposureTime,
  RemoteSetting.aperture: PtpDeviceProperty.fNumber,
  RemoteSetting.iso: PtpDeviceProperty.exposureIndex,
  RemoteSetting.exposureCompensation:
      PtpDeviceProperty.exposureBiasCompensation,
  RemoteSetting.whiteBalance: PtpDeviceProperty.whiteBalance,
  RemoteSetting.driveMode: PtpDeviceProperty.stillCaptureMode,
  RemoteSetting.afMode: PtpDeviceProperty.focusMode,
};

/// A range is offered as at most this many values, evenly spread.
const _maxRangeValues = 256;

const _whiteBalances = {
  1: 'Manual',
  2: 'Auto',
  3: 'One-push auto',
  4: 'Daylight',
  5: 'Fluorescent',
  6: 'Tungsten',
  7: 'Flash',
};
const _focusModes = {1: 'Manual', 2: 'Auto', 3: 'Auto macro'};
const _captureModes = {1: 'Single', 2: 'Burst', 3: 'Timelapse'};
const _fNumberScale = 100;
const _exposureTimeScale = 10000;
const _exposureBiasScale = 1000;
const _wideApertureLimit = 10;

/// Standard PTP remote shooting: InitiateCapture and the standard exposure
/// properties, polled while open. No live view, touch AF, zoom or capture
/// events.
class GenericRemoteControl implements RemoteControl {
  GenericRemoteControl._(
    this._session,
    this._shutter,
    this._properties,
    this._descs, {
    required this._canSet,
    required this.pollInterval,
  });

  static const defaultPollInterval = Duration(milliseconds: 500);

  /// Null unless the camera offers InitiateCapture or SetDevicePropValue.
  /// Reads the descriptions of the standard properties the camera lists.
  static Future<GenericRemoteControl?> attach(
    PtpSession session,
    PtpDeviceInfo info,
    InitiateCaptureShutter? shutter, {
    Duration pollInterval = defaultPollInterval,
  }) async {
    final operations = info.operationsSupported.toSet();
    final canSet = operations.contains(PtpOperation.setDevicePropValue);
    if (shutter == null && !canSet) {
      return null;
    }
    final listed = info.devicePropertiesSupported.toSet();
    final properties = operations.contains(PtpOperation.getDevicePropDesc)
        ? {
            for (final MapEntry(key: setting, value: property)
                in _standardSettings.entries)
              if (listed.contains(property)) setting: property,
          }
        : const <RemoteSetting, int>{};
    final remote = GenericRemoteControl._(
      session,
      shutter,
      properties,
      {},
      canSet: canSet,
      pollInterval: pollInterval,
    );
    unawaited(session.disconnected.then((_) => remote.dispose()));
    await remote._refresh();
    return remote;
  }

  final PtpSession _session;
  final InitiateCaptureShutter? _shutter;
  final Map<RemoteSetting, int> _properties;
  final Map<RemoteSetting, PtpDevicePropDesc> _descs;
  final bool _canSet;

  /// How often the settings are read while open.
  final Duration pollInterval;
  final _settingChanges = StreamController<RemoteSettingState>.broadcast();
  Timer? _poller;
  bool _disposed = false;
  bool _pollInFlight = false;

  @override
  LiveView? get liveView => null;

  @override
  bool get canTouchAf => false;

  @override
  List<int> get zoomLevels => const [];

  @override
  bool get canTrigger => _shutter != null;

  @override
  List<RemoteSetting> get settings => [
    for (final setting in RemoteSetting.values)
      if (_descs.containsKey(setting)) setting,
  ];

  @override
  RemoteSettingState? current(RemoteSetting setting) {
    final desc = _descs[setting];
    if (desc == null) {
      return null;
    }
    final allowed = switch (desc.form) {
      PtpPropForm.enumeration => desc.values,
      PtpPropForm.range => _rangeValues(desc.range!),
      PtpPropForm.none => const <int>[],
    };
    RemoteSettingValue labelled(int raw) =>
        RemoteSettingValue(raw, _label(desc.property, raw));
    return RemoteSettingState(
      setting: setting,
      value: labelled(desc.current),
      allowed: allowed.map(labelled).toList(),
      locked: !_canSet || !desc.writable || allowed.length <= 1,
    );
  }

  @override
  Stream<RemoteSettingState> get settingChanges => _settingChanges.stream;

  /// Sends SetDevicePropValue, then reads the setting back.
  @override
  Future<void> set(RemoteSetting setting, int value) async {
    final state = current(setting);
    if (state == null || state.locked) {
      throw StateError('${setting.name} cannot be changed now');
    }
    if (!state.allowed.any((allowed) => allowed.raw == value)) {
      throw ArgumentError.value(value, 'value', 'not allowed now');
    }
    final desc = _descs[setting]!;
    final retry =
        _shutter?.busyRetry ?? InitiateCaptureShutter.defaultBusyRetry;
    for (var attempt = 1; ; attempt++) {
      final result = await _session.execute(
        PtpOperation.setDevicePropValue,
        params: [desc.property],
        dataOut: (PtpDataWriter()..value(desc.dataType, value)).toBytes(),
        acceptedCodes: const {PtpResponseCode.ok, PtpResponseCode.deviceBusy},
      );
      if (result.code == PtpResponseCode.ok) {
        break;
      }
      if (attempt >= retry.attempts) {
        throw PtpResponseException(
          PtpOperation.setDevicePropValue,
          result.code,
        );
      }
      await Future<void>.delayed(retry.delay);
    }
    await _refresh(only: setting);
  }

  @override
  Stream<void> get captureStarted => const Stream.empty();

  @override
  Stream<void> get captureEnded => const Stream.empty();

  /// InitiateCapture; busy once its retries are used up.
  @override
  Future<TriggerResult> trigger() async {
    final shutter = _shutter;
    if (shutter == null) {
      throw UnsupportedError('This camera offers no InitiateCapture');
    }
    try {
      await shutter.capture();
      return TriggerResult.fired;
    } on PtpResponseException catch (error) {
      if (error.responseCode == PtpResponseCode.deviceBusy) {
        return TriggerResult.busy;
      }
      rethrow;
    }
  }

  @override
  Future<void> focusAt(NormalizedPoint point) =>
      Future.error(UnsupportedError('Standard PTP has no touch AF'));

  @override
  Future<void> zoom(int level, NormalizedPoint center) =>
      Future.error(UnsupportedError('Standard PTP has no live-view zoom'));

  /// Reads the settings every [pollInterval], since standard PTP reports no
  /// property changes here.
  @override
  Future<void> open() async {
    if (!_disposed) {
      _poller ??= Timer.periodic(pollInterval, (_) => _poll());
    }
  }

  @override
  Future<void> close() async {
    _poller?.cancel();
    _poller = null;
  }

  /// Stops polling and ends [settingChanges] once the session is over.
  /// Safe to call more than once.
  Future<void> dispose() async {
    _disposed = true;
    await close();
    unawaited(_settingChanges.close());
  }

  Future<void> _poll() async {
    if (_pollInFlight) {
      return;
    }
    _pollInFlight = true;
    try {
      await _refresh();
    } on CameraDisconnectedException {
      await dispose();
    } finally {
      _pollInFlight = false;
    }
  }

  /// Reads the descriptions again and announces what changed. A property
  /// whose description fails for any reason but a lost camera is left out.
  Future<void> _refresh({RemoteSetting? only}) async {
    for (final MapEntry(key: setting, value: property) in _properties.entries) {
      if (only != null && setting != only) {
        continue;
      }
      final before = current(setting);
      try {
        final result = await _session.execute(
          PtpOperation.getDevicePropDesc,
          params: [property],
        );
        _descs[setting] = PtpDevicePropDesc.parse(result.data);
      } on CameraDisconnectedException {
        rethrow;
      } on Object {
        // Refused, malformed or otherwise failed: not offered.
        _descs.remove(setting);
      }
      final now = current(setting);
      if (now != null && now != before && !_settingChanges.isClosed) {
        _settingChanges.add(now);
      }
    }
  }

  static List<int> _rangeValues(({int min, int max, int step}) range) {
    if (range.step <= 0 || range.max < range.min) {
      return [range.min];
    }
    final count = (range.max - range.min) ~/ range.step + 1;
    final stride = max(1, (count / _maxRangeValues).ceil());
    return [
      for (var i = 0; i < count; i += stride) range.min + i * range.step,
      if ((count - 1) % stride != 0) range.max,
    ];
  }

  static String _label(int property, int value) => switch (property) {
    PtpDeviceProperty.fNumber => 'f/${_decimal(value / _fNumberScale)}',
    PtpDeviceProperty.exposureTime => _exposureTime(value),
    PtpDeviceProperty.exposureIndex => '$value',
    PtpDeviceProperty.exposureBiasCompensation => _exposureBias(value),
    PtpDeviceProperty.whiteBalance => _whiteBalances[value] ?? _hex(value),
    PtpDeviceProperty.focusMode => _focusModes[value] ?? _hex(value),
    PtpDeviceProperty.stillCaptureMode => _captureModes[value] ?? _hex(value),
    _ => _hex(value),
  };

  /// One decimal below 10, whole numbers above, as f-numbers are written.
  static String _decimal(double value) => value >= _wideApertureLimit
      ? value.round().toString()
      : value.toStringAsFixed(1);

  /// ExposureTime is in 1/10000 s.
  static String _exposureTime(int value) {
    if (value <= 0) {
      return _hex(value);
    }
    if (value >= _exposureTimeScale) {
      final seconds = value / _exposureTimeScale;
      return seconds == seconds.roundToDouble()
          ? '${seconds.round()}"'
          : '${seconds.toStringAsFixed(1)}"';
    }
    return '1/${(_exposureTimeScale / value).round()}';
  }

  /// ExposureBiasCompensation is in 1/1000 EV.
  static String _exposureBias(int value) {
    if (value == 0) {
      return '0';
    }
    final ev = (value.abs() / _exposureBiasScale).toStringAsFixed(1);
    return '${value < 0 ? '-' : '+'}$ev';
  }

  static String _hex(int value) => '0x${value.toRadixString(16)}';
}
