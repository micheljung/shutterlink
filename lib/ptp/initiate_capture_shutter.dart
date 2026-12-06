import 'camera_client.dart';
import 'camera_profile.dart';
import 'dataset.dart';
import 'ptp_constants.dart';
import 'ptp_session.dart';
import 'shutter_control.dart';

/// Standard PTP InitiateCapture, for Nikon and generic cameras. No BULB.
class InitiateCaptureShutter implements ShutterControl {
  InitiateCaptureShutter(this._session, {this.busyRetry = defaultBusyRetry});

  static const defaultBusyRetry = RetryPolicy(
    attempts: 3,
    delay: Duration(milliseconds: 200),
  );

  /// Null unless the camera lists InitiateCapture.
  static InitiateCaptureShutter? from(
    PtpSession session,
    PtpDeviceInfo info, {
    RetryPolicy busyRetry = defaultBusyRetry,
  }) => info.operationsSupported.contains(PtpOperation.initiateCapture)
      ? InitiateCaptureShutter(session, busyRetry: busyRetry)
      : null;

  final PtpSession _session;

  /// How often, and how far apart, a busy camera is asked again.
  final RetryPolicy busyRetry;

  /// Storage 0 and format 0 mean the camera's default.
  @override
  Future<void> capture() async {
    for (var attempt = 1; ; attempt++) {
      final result = await _session.execute(
        PtpOperation.initiateCapture,
        params: const [0, 0],
        acceptedCodes: const {PtpResponseCode.ok, PtpResponseCode.deviceBusy},
      );
      if (result.code == PtpResponseCode.ok) {
        return;
      }
      if (attempt >= busyRetry.attempts) {
        throw PtpResponseException(PtpOperation.initiateCapture, result.code);
      }
      await Future<void>.delayed(busyRetry.delay);
    }
  }

  @override
  bool get supportsPhoto => true;

  @override
  bool get supportsBulb => false;

  @override
  Future<void> bulbStart() =>
      Future.error(UnsupportedError('BULB needs a vendor shutter control'));

  @override
  Future<void> bulbEnd() =>
      Future.error(UnsupportedError('BULB needs a vendor shutter control'));
}
