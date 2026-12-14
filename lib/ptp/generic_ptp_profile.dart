import 'camera_client.dart';
import 'camera_profile.dart';
import 'dataset.dart';
import 'generic_remote_control.dart';
import 'initiate_capture_shutter.dart';
import 'ptp_constants.dart';
import 'ptp_session.dart';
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

  /// Reads the standard exposure properties when the camera can be
  /// released or set remotely.
  @override
  Future<ProfileConnection> attach(
    PtpSession session,
    PtpDeviceInfo info,
    ProfileOptions options,
  ) async {
    final shutter = InitiateCaptureShutter.from(
      session,
      info,
      busyRetry: shutterBusyRetry,
    );
    return _GenericConnection(
      id,
      shutter,
      await GenericRemoteControl.attach(session, info, shutter),
    );
  }
}

class _GenericConnection implements ProfileConnection {
  _GenericConnection(this.profileId, this.shutter, this.remoteControl);

  @override
  final String profileId;

  @override
  final ShutterControl? shutter;

  @override
  final GenericRemoteControl? remoteControl;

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
  Future<void> detach() async => remoteControl?.dispose();
}
