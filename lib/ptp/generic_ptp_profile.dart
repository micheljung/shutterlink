import 'camera_client.dart';
import 'camera_profile.dart';
import 'dataset.dart';
import 'initiate_capture_shutter.dart';
import 'ptp_constants.dart';
import 'ptp_session.dart';
import 'remote_control.dart';
import 'shutter_control.dart';

/// Standard PTP only, for cameras no vendor profile claims. New shots are
/// found by re-scanning folders, and only JPEGs are shown.
class GenericPtpProfile implements CameraProfile {
  const GenericPtpProfile({
    this.shutterBusyRetry = InitiateCaptureShutter.defaultBusyRetry,
  });

  final RetryPolicy shutterBusyRetry;

  @override
  String get id => 'generic-ptp';

  @override
  Set<int> get usbVendorIds => const {};

  @override
  bool matches(PtpDeviceInfo info) => true;

  @override
  Future<ProfileConnection> attach(
    PtpSession session,
    PtpDeviceInfo info,
    ProfileOptions options,
  ) async => _GenericConnection(
    id,
    InitiateCaptureShutter.from(session, info, busyRetry: shutterBusyRetry),
  );
}

class _GenericConnection implements ProfileConnection {
  _GenericConnection(this.profileId, this.shutter);

  @override
  final String profileId;

  @override
  final ShutterControl? shutter;

  @override
  RemoteControl? get remoteControl => null;

  @override
  Stream<ProfileEvent> get events => const Stream.empty();

  @override
  CameraObjectKind? kindOf(int format, String filename) => switch (format) {
    PtpObjectFormat.exifJpeg || PtpObjectFormat.jfif => CameraObjectKind.jpeg,
    _ => null,
  };

  @override
  Future<DateTime?> fallbackCameraTime() async => null;

  @override
  RetryPolicy get deleteBusyRetry =>
      const RetryPolicy(attempts: 3, delay: Duration(milliseconds: 200));

  @override
  ReconnectPolicy? get reconnectPolicy => null;

  @override
  Future<void> detach() async {}
}
