import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shutterlink/data/intervalometer_repository.dart';
import 'package:shutterlink/feature/intervalometer/interval_plan.dart';
import 'package:shutterlink/feature/intervalometer/interval_presets.dart';
import 'package:shutterlink/feature/intervalometer/interval_run.dart';
import 'package:shutterlink/feature/intervalometer/intervalometer_cubit.dart';
import 'package:shutterlink/remote/shutter_remote.dart';

import '../../fakes/fake_live_service.dart';
import '../../fakes/fake_shutter_remote.dart';
import '../../fakes/fake_usb_camera_source.dart';

void main() {
  const camera = RemoteCamera(id: 'AA:BB', name: 'EOS R');
  late SharedPreferences prefs;
  late IntervalometerRepository repository;
  late FakeRemoteBluetooth bluetooth;
  late FakeLiveService service;
  late int alarms;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    repository = IntervalometerRepository(prefs);
    bluetooth = FakeRemoteBluetooth();
    service = FakeLiveService();
    alarms = 0;
  });

  IntervalometerCubit cubitOf() => IntervalometerCubit(
    repository: repository,
    bluetooth: bluetooth,
    service: service,
    alarm: () => alarms++,
  );

  test('pairing remembers the camera and connects it', () async {
    final cubit = cubitOf();
    await cubit.paired(camera, bluetooth.remote);
    expect(cubit.state.camera, camera);
    expect(cubit.state.link, RemoteLink.connected);
    expect(repository.camera, camera);
    expect(cubitOf().state.camera, camera);
  });

  test('opening reconnects the paired camera, closing lets it go', () async {
    await repository.setCamera(camera);
    final cubit = cubitOf();
    await cubit.opened();
    expect(cubit.state.link, RemoteLink.connected);
    await cubit.closed();
    expect(bluetooth.remote.events, ['connect', 'disconnect']);
  });

  test('pairing lets the saved camera go until the sheet closes', () async {
    await repository.setCamera(camera);
    final cubit = cubitOf();
    await cubit.opened();
    await cubit.suspendForPairing();
    expect(bluetooth.remote.events, ['connect', 'disconnect']);
    expect(cubit.state.link, RemoteLink.disconnected);
    expect(cubit.state.camera, camera);

    // Nothing brings it back while the sheet is open.
    await cubit.reconnect();
    expect(bluetooth.remote.events, ['connect', 'disconnect']);

    await cubit.resumeAfterPairing();
    expect(bluetooth.remote.events, ['connect', 'disconnect', 'connect']);
    expect(cubit.state.link, RemoteLink.connected);
  });

  test('a run keeps its camera while the pairing sheet is open', () {
    fakeAsync((async) {
      final cubit = cubitOf();
      cubit.paired(camera, bluetooth.remote);
      cubit.setPlan(const IntervalPlan(interval: Duration(seconds: 5)));
      async.flushMicrotasks();
      cubit.start();
      async.elapse(Duration.zero);
      cubit.suspendForPairing();
      async.flushMicrotasks();
      expect(bluetooth.remote.events, isNot(contains('disconnect')));
      expect(cubit.state.link, RemoteLink.connected);
      cubit.stop();
      async.elapse(const Duration(seconds: 1));
    });
  });

  test('without Bluetooth access the camera stays disconnected', () async {
    await repository.setCamera(camera);
    bluetooth.granted = false;
    final cubit = cubitOf();
    await cubit.opened();
    expect(cubit.state.link, RemoteLink.disconnected);
  });

  test('presets keep the start delay and the plan is remembered', () async {
    final cubit = cubitOf();
    cubit.setPlan(const IntervalPlan(startDelay: Duration(seconds: 10)));
    cubit.applyPreset(IntervalPreset.stars);
    expect(cubit.state.plan.startDelay, const Duration(seconds: 10));
    expect(cubit.state.preset, IntervalPreset.stars);
    await pumpEventQueue();
    expect(repository.plan, cubit.state.plan);
  });

  test('a run shows in the notification and stops from it', () {
    fakeAsync((async) {
      final cubit = cubitOf();
      cubit.paired(camera, bluetooth.remote);
      cubit.setPlan(
        const IntervalPlan(interval: Duration(seconds: 5), shots: 3),
      );
      async.flushMicrotasks();
      cubit.start();
      async.elapse(Duration.zero);
      expect(service.calls.first, 'start');
      expect(cubit.state.run?.taken, 1);
      expect(service.statuses.last.text, startsWith('Shot 1 of 3'));
      service.stopController.add(null);
      async.flushMicrotasks();
      expect(cubit.state.run?.phase, RunPhase.stopped);
      expect(service.calls.last, 'stop');
    });
  });

  test('losing the camera mid-run sounds the alarm', () {
    fakeAsync((async) {
      final cubit = cubitOf();
      cubit.paired(camera, bluetooth.remote);
      async.flushMicrotasks();
      cubit.start();
      async.elapse(Duration.zero);
      bluetooth.remote.setLink(RemoteLink.connecting);
      async.flushMicrotasks();
      expect(alarms, 1);
      expect(service.statuses.last.text, contains('reconnecting'));
    });
  });

  test('cannot start without a connected camera or with a bad plan', () {
    fakeAsync((async) {
      final cubit = cubitOf();
      expect(cubit.state.canStart, isFalse);
      cubit.paired(camera, bluetooth.remote);
      async.flushMicrotasks();
      expect(cubit.state.canStart, isTrue);
      cubit.setPlan(
        const IntervalPlan(
          control: ExposureControl.bulb,
          exposure: Duration(seconds: 30),
          interval: Duration(seconds: 10),
        ),
      );
      expect(cubit.state.canStart, isFalse);
    });
  });

  const bulb = IntervalPlan(
    control: ExposureControl.bulb,
    exposure: Duration(seconds: 30),
    interval: Duration(seconds: 31),
  );

  // Not in fake time, which cannot complete a subscription's cancel that
  // the run awaits before the camera is let go. The closing click is held
  // by a gate instead of a delay, so nothing depends on timing.
  test('a stop lets the camera go only after closing the exposure', () async {
    final cubit = cubitOf();
    await cubit.paired(camera, bluetooth.remote);
    cubit.setPlan(bulb);
    await cubit.start();
    await pumpEventQueue();
    expect(cubit.state.run?.phase, RunPhase.exposing);
    final gate = bluetooth.remote.clickGate = Completer<void>();
    final stopped = cubit.stop();
    await pumpEventQueue();
    expect(cubit.state.running, isTrue);
    expect(bluetooth.remote.events, ['connect', 'open']);
    gate.complete();
    await stopped;
    await pumpEventQueue();
    expect(cubit.state.run?.phase, RunPhase.stopped);
    expect(cubit.state.run?.closeFailed, isFalse);
    // The screen is not open, so the camera is let go, after the close.
    expect(bluetooth.remote.events, ['connect', 'open', 'close', 'disconnect']);
    await cubit.close();
  });

  test(
    'a stopped run whose exposure may be open stays until dismissed',
    () async {
      final source = FakeUsbCameraSource()
        ..plugIn(FakeShutterControl(supportsBulb: true));
      final cubit = IntervalometerCubit(
        repository: repository,
        bluetooth: bluetooth,
        usb: source,
        service: service,
      );
      await cubit.opened();
      await cubit.useUsb();
      cubit.setPlan(bulb);
      await cubit.start();
      await pumpEventQueue();
      (source.client!.shutter! as FakeShutterControl).error = Exception('no');
      await cubit.stop();
      await cubit.closed();
      await pumpEventQueue();
      expect(cubit.state.usb, isFalse);
      expect(cubit.state.run?.phase, RunPhase.stopped);
      expect(cubit.state.run?.closeFailed, isTrue);
      cubit.dismissRun();
      expect(cubit.state.run, isNull);
      await cubit.close();
    },
  );

  test('a close that fails at the stop shows on the stopped run', () {
    fakeAsync((async) {
      final cubit = cubitOf();
      cubit.paired(camera, bluetooth.remote);
      cubit.setPlan(bulb);
      async.flushMicrotasks();
      cubit.start();
      async.elapse(const Duration(seconds: 2));
      bluetooth.remote.failing = true;
      cubit.stop();
      async.elapse(const Duration(seconds: 1));
      expect(cubit.state.run?.phase, RunPhase.stopped);
      expect(cubit.state.run?.closeFailed, isTrue);
    });
  });

  test('a finished run can be dismissed back to the setup', () {
    fakeAsync((async) {
      final cubit = cubitOf();
      cubit.paired(camera, bluetooth.remote);
      cubit.setPlan(const IntervalPlan(shots: 1));
      async.flushMicrotasks();
      cubit.start();
      async.elapse(const Duration(seconds: 1));
      expect(cubit.state.run?.phase, RunPhase.finished);
      expect(service.calls.last, 'stop');
      cubit.dismissRun();
      expect(cubit.state.run, isNull);
    });
  });

  group('over USB', () {
    late FakeUsbCameraSource source;

    setUp(() => source = FakeUsbCameraSource());

    IntervalometerCubit usbCubit() => IntervalometerCubit(
      repository: repository,
      bluetooth: bluetooth,
      usb: source,
      service: service,
      alarm: () => alarms++,
    );

    test('offers the USB camera only while one can shoot', () async {
      final cubit = usbCubit();
      expect(cubit.state.usbCamera, isNull);
      source.plugIn(null);
      expect(cubit.state.usbCamera, isNull);
      source.plugIn(FakeShutterControl());
      expect(cubit.state.usbCamera?.name, 'Canon EOS R');
      source.unplug();
      expect(cubit.state.usbCamera, isNull);
      await cubit.close();
    });

    test('useUsb attaches it without saving or touching Bluetooth', () async {
      await repository.setCamera(camera);
      source.plugIn(FakeShutterControl());
      final cubit = usbCubit();
      await cubit.useUsb();
      expect(cubit.state.usb, isTrue);
      expect(cubit.state.camera?.id, 'usb');
      expect(cubit.state.link, RemoteLink.connected);
      expect(repository.camera, camera);
      expect(bluetooth.remote.events, isEmpty);

      // Reconnecting does not fall back to Bluetooth, whose camera starts
      // disconnected, so attaching it would record a connect.
      expect(bluetooth.remote.link, RemoteLink.disconnected);
      await cubit.opened();
      await cubit.reconnect();
      expect(bluetooth.remote.events, isEmpty);
      expect(cubit.state.usb, isTrue);
      expect(cubit.state.camera?.id, 'usb');
      expect(cubit.state.link, RemoteLink.connected);

      // The USB camera ends with the screen; the paired one is back.
      await cubit.closed();
      expect(cubit.state.usb, isFalse);
      expect(cubit.state.camera, camera);
      await cubit.close();
    });

    test('useUsb does nothing without a shooting USB camera', () async {
      final cubit = usbCubit();
      await cubit.useUsb();
      expect(cubit.state.usb, isFalse);
      expect(cubit.state.camera, isNull);
      await cubit.close();
    });

    test('forgetting the USB camera leaves nothing selected', () async {
      source.plugIn(FakeShutterControl());
      final cubit = usbCubit();
      await cubit.useUsb();
      await cubit.forgetCamera();
      expect(cubit.state.camera, isNull);
      expect(cubit.state.usb, isFalse);
      await cubit.close();
    });

    test('forgetting the USB camera keeps the paired one', () async {
      await repository.setCamera(camera);
      source.plugIn(FakeShutterControl());
      final cubit = usbCubit();
      await cubit.useUsb();
      await cubit.forgetCamera();
      expect(repository.camera, camera);
      expect(cubit.state.camera, camera);
      expect(cubit.state.usb, isFalse);
      await cubit.close();
    });

    test('the USB camera is back after the pairing sheet closes', () async {
      source.plugIn(FakeShutterControl());
      final cubit = usbCubit();
      await cubit.opened();
      await cubit.useUsb();
      await cubit.suspendForPairing();
      expect(cubit.state.link, RemoteLink.disconnected);
      // The let-go remote no longer follows the cable.
      source.plugIn(FakeShutterControl());
      expect(cubit.state.link, RemoteLink.disconnected);

      await cubit.resumeAfterPairing();
      expect(cubit.state.usb, isTrue);
      expect(cubit.state.link, RemoteLink.connected);
      expect(bluetooth.remote.events, isEmpty);
      await cubit.close();
    });

    test('a swapped camera on the cable updates the name and BULB', () async {
      source.plugIn(FakeShutterControl());
      final cubit = usbCubit();
      await cubit.useUsb();
      expect(cubit.state.canBulb, isFalse);

      // Another body, without the link ever dropping.
      source.plugIn(
        FakeShutterControl(supportsBulb: true),
        model: 'Canon EOS R6\u202E',
      );
      expect(cubit.state.link, RemoteLink.connected);
      expect(cubit.state.camera?.name, 'Canon EOS R6');
      expect(cubit.state.usbCamera?.name, 'Canon EOS R6');
      expect(cubit.state.canBulb, isTrue);
      await cubit.close();
    });

    test('pulling the cable drops the link', () async {
      source.plugIn(FakeShutterControl());
      final cubit = usbCubit();
      await cubit.useUsb();
      source.unplug(reconnecting: true);
      expect(cubit.state.link, RemoteLink.connecting);
      source.unplug();
      expect(cubit.state.link, RemoteLink.disconnected);
      expect(cubit.state.canStart, isFalse);
      await cubit.close();
    });

    test('bulb and video plans need what the camera can do', () async {
      source.plugIn(FakeShutterControl());
      final cubit = usbCubit();
      await cubit.useUsb();
      expect(cubit.state.canStart, isTrue);

      cubit.setPlan(
        const IntervalPlan(
          control: ExposureControl.bulb,
          exposure: Duration(seconds: 5),
          interval: Duration(seconds: 20),
        ),
      );
      expect(cubit.state.startBlock, StartBlock.needsBulb);
      expect(cubit.state.canStart, isFalse);

      cubit.setPlan(
        const IntervalPlan(
          control: ExposureControl.video,
          exposure: Duration(seconds: 5),
          interval: Duration(seconds: 20),
        ),
      );
      expect(cubit.state.startBlock, StartBlock.needsVideo);
      expect(cubit.state.canStart, isFalse);

      cubit.setPlan(const IntervalPlan(interval: Duration(seconds: 5)));
      expect(cubit.state.canStart, isTrue);
      await cubit.close();
    });

    test('a camera that only offers BULB cannot run a photo plan', () async {
      source.plugIn(
        FakeShutterControl(supportsBulb: true, supportsPhoto: false),
      );
      final cubit = usbCubit();
      await cubit.useUsb();
      expect(cubit.state.startBlock, StartBlock.needsPhoto);
      expect(cubit.state.canStart, isFalse);
      cubit.setPlan(bulb);
      expect(cubit.state.startBlock, isNull);
      expect(cubit.state.canStart, isTrue);
      await cubit.close();
    });

    test('a bulb camera can run a bulb plan', () async {
      source.plugIn(FakeShutterControl(supportsBulb: true));
      final cubit = usbCubit();
      await cubit.useUsb();
      cubit.setPlan(
        const IntervalPlan(
          control: ExposureControl.bulb,
          exposure: Duration(seconds: 5),
          interval: Duration(seconds: 20),
        ),
      );
      expect(cubit.state.startBlock, isNull);
      expect(cubit.state.canStart, isTrue);
      await cubit.close();
    });
  });
}
