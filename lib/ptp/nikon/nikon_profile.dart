import 'dart:async';
import 'dart:typed_data';

import '../camera_client.dart';
import '../camera_profile.dart';
import '../dataset.dart';
import '../initiate_capture_shutter.dart';
import '../ptp_constants.dart';
import '../ptp_protocol_exception.dart';
import '../ptp_session.dart';
import '../remote_control.dart';
import '../shutter_control.dart';
import 'nikon_constants.dart';
import 'nikon_events.dart';

const _nikonVendorExtensionId = 0x0A;
const _nikonRawExtensions = ['.NEF', '.NRW'];

/// Nikon bodies over PTP: NEF files are listed, and new shots arrive through
/// the vendor GetEvent operation when the body offers it.
class NikonProfile implements CameraProfile {
  const NikonProfile({
    this.shutterBusyRetry = InitiateCaptureShutter.defaultBusyRetry,
  });

  final RetryPolicy shutterBusyRetry;

  @override
  String get id => 'nikon';

  @override
  Set<int> get usbVendorIds => const {0x04B0};

  @override
  bool matches(PtpDeviceInfo info) =>
      info.vendorExtensionId == _nikonVendorExtensionId ||
      info.manufacturer.startsWith('Nikon');

  @override
  Future<ProfileConnection> attach(
    PtpSession session,
    PtpDeviceInfo info,
    ProfileOptions options,
  ) async {
    final connection = _NikonConnection(
      id,
      session,
      options.onEventData,
      InitiateCaptureShutter.from(session, info, busyRetry: shutterBusyRetry),
    );
    if (info.operationsSupported.contains(NikonOperation.getEvent)) {
      connection._startPolling(options.eventPollInterval);
    }
    return connection;
  }
}

class _NikonConnection implements ProfileConnection {
  _NikonConnection(
    this.profileId,
    this._session,
    this._onEventData,
    this.shutter,
  ) {
    _session.disconnected.then((_) => _stop());
  }

  @override
  final String profileId;

  @override
  final ShutterControl? shutter;

  @override
  RemoteControl? get remoteControl => null;

  @override
  ReconnectPolicy? get reconnectPolicy => null;

  final PtpSession _session;
  final void Function(Uint8List data)? _onEventData;
  final _events = StreamController<ProfileEvent>();
  Timer? _pollTimer;
  bool _pollInFlight = false;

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
      final result = await _session.execute(NikonOperation.getEvent);
      _onEventData?.call(result.data);
      for (final event in parseNikonEvents(result.data)) {
        if (_events.isClosed) {
          return;
        }
        _events.add(switch (event) {
          NikonObjectAdded(:final handle) => ObjectAdded(handle),
          NikonObjectRemoved(:final handle) => ObjectRemoved(handle),
          NikonStorageChanged() => const StorageChanged(),
        });
      }
    } on PtpResponseException {
      return;
    } on CameraDisconnectedException {
      return;
    } on PtpProtocolException {
      return;
    } finally {
      _pollInFlight = false;
    }
  }

  @override
  CameraObjectKind? kindOf(int format, String filename) {
    if (format == PtpObjectFormat.exifJpeg || format == PtpObjectFormat.jfif) {
      return CameraObjectKind.jpeg;
    }
    final name = filename.toUpperCase();
    return _nikonRawExtensions.any(name.endsWith) ? CameraObjectKind.raw : null;
  }

  @override
  Future<DateTime?> fallbackCameraTime() async => null;

  @override
  RetryPolicy get deleteBusyRetry =>
      const RetryPolicy(attempts: 3, delay: Duration(milliseconds: 200));

  @override
  Future<void> detach() async => _stop();
}
