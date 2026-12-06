import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptp/shutter_control.dart';
import 'package:shutterlink/ptpip/camera_client.dart';
import 'package:shutterlink/remote/shutter_remote.dart';
import 'package:shutterlink/remote/usb_shutter_remote.dart';

import '../fakes/fake_usb_camera_source.dart';

void main() {
  late FakeUsbCameraSource source;
  late FakeShutterControl shutter;
  late UsbShutterRemote remote;

  setUp(() {
    source = FakeUsbCameraSource();
    shutter = FakeShutterControl(supportsBulb: true);
    remote = UsbShutterRemote(source);
  });

  tearDown(() => remote.disconnect());

  test('is disconnected until it follows a camera with a shutter', () async {
    source.plugIn(shutter);
    expect(remote.link, RemoteLink.disconnected);
    await remote.connect();
    expect(remote.link, RemoteLink.connected);
    expect(remote.name, 'Canon EOS R');
  });

  test('follows the cable being pulled and plugged back in', () async {
    await remote.connect();
    final links = <RemoteLink>[];
    remote.links.listen(links.add);
    source.plugIn(shutter);
    source.unplug(reconnecting: true);
    source.unplug();
    source.plugIn(shutter);
    expect(links, [
      RemoteLink.connected,
      RemoteLink.connecting,
      RemoteLink.disconnected,
      RemoteLink.connected,
    ]);
  });

  test('a camera without a shutter is disconnected', () async {
    await remote.connect();
    source.plugIn(null);
    expect(remote.link, RemoteLink.disconnected);
    expect(remote.canBulb, isFalse);
    await expectLater(remote.shoot(), throwsA(isA<RemoteException>()));
  });

  test('disconnect stops following the source', () async {
    source.plugIn(shutter);
    await remote.connect();
    await remote.disconnect();
    expect(remote.link, RemoteLink.disconnected);
    source.plugIn(shutter);
    expect(remote.link, RemoteLink.disconnected);
  });

  test('shoots and times a bulb exposure through the shutter', () async {
    source.plugIn(shutter);
    await remote.connect();
    await remote.shoot();
    await remote.openExposure();
    await remote.closeExposure();
    await remote.wake();
    expect(shutter.calls, ['capture', 'bulbStart', 'bulbEnd']);
    expect(remote.canBulb, isTrue);
    expect(remote.canRecord, isFalse);
  });

  test('refuses bulb where the camera has none', () async {
    final photoOnly = FakeShutterControl();
    source.plugIn(photoOnly);
    await remote.connect();
    expect(remote.canBulb, isFalse);
    await expectLater(remote.openExposure(), throwsA(isA<RemoteException>()));
    await expectLater(remote.closeExposure(), throwsA(isA<RemoteException>()));
    expect(photoOnly.calls, isEmpty);
  });

  test('refuses to record video', () async {
    source.plugIn(shutter);
    await remote.connect();
    await expectLater(
      remote.toggleRecording(),
      throwsA(isA<RemoteException>()),
    );
  });

  test('wraps camera errors in RemoteException', () async {
    source.plugIn(shutter);
    await remote.connect();
    shutter.error = const PtpResponseException(0x100e, 0x2019);
    await expectLater(
      remote.shoot(),
      throwsA(
        isA<RemoteException>().having(
          (e) => e.cause,
          'cause',
          isA<PtpResponseException>(),
        ),
      ),
    );
    shutter.error = const CameraDisconnectedException();
    await expectLater(remote.shoot(), throwsA(isA<RemoteException>()));
  });

  test('a command the camera cannot do is a RemoteException', () async {
    source.plugIn(shutter);
    await remote.connect();
    shutter.error = UnsupportedError('Only BULB.');
    await expectLater(
      remote.shoot(),
      throwsA(
        isA<RemoteException>()
            .having((e) => e.message, 'message', 'Only BULB.')
            .having((e) => e.cause, 'cause', isA<UnsupportedError>()),
      ),
    );
  });

  test('shows the model without control or direction characters', () async {
    source.plugIn(shutter, model: 'EOS\u202E R\u0007\n');
    expect(remote.name, 'EOS R');
    source.plugIn(shutter, model: '\u200F');
    expect(remote.name, UsbShutterRemote.unnamedCamera);
    source.unplug();
    expect(remote.name, UsbShutterRemote.unnamedCamera);
  });

  test('dispose stops following the source and ends the links', () async {
    source.plugIn(shutter);
    await remote.connect();
    var done = false;
    remote.links.listen(null, onDone: () => done = true);
    await remote.dispose();
    expect(done, isTrue);
    expect(remote.link, RemoteLink.disconnected);
    source.unplug(reconnecting: true);
    expect(remote.link, RemoteLink.disconnected);
  });

  test('can shoot only where the camera takes photos', () async {
    source.plugIn(shutter);
    await remote.connect();
    expect(remote.canShoot, isTrue);
    source.plugIn(FakeShutterControl(supportsBulb: true, supportsPhoto: false));
    expect(remote.canShoot, isFalse);
    expect(remote.canBulb, isTrue);
    source.unplug();
    expect(remote.canShoot, isFalse);
  });

  test('a button that may be held is reported as such', () async {
    source.plugIn(shutter);
    await remote.connect();
    shutter.error = const ShutterHeldException('refused');
    await expectLater(remote.shoot(), throwsA(isA<ButtonHeldException>()));
  });
}
