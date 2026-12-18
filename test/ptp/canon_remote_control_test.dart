import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptp/camera_client.dart';
import 'package:shutterlink/ptp/camera_profile.dart';
import 'package:shutterlink/ptp/canon/canon_constants.dart';
import 'package:shutterlink/ptp/canon/canon_eos_profile.dart';
import 'package:shutterlink/ptp/canon/canon_events.dart';
import 'package:shutterlink/ptp/canon/canon_live_view.dart'
    show isWatchdogAbort;
import 'package:shutterlink/ptp/canon/canon_property_values.dart';
import 'package:shutterlink/ptp/canon/canon_remote_control.dart';
import 'package:shutterlink/ptp/profile_registry.dart';
import 'package:shutterlink/ptp/ptp_camera_client.dart';
import 'package:shutterlink/ptp/ptp_constants.dart';
import 'package:shutterlink/ptp/remote_control.dart';
import 'package:shutterlink/usb/usb_camera_client.dart';
import 'package:shutterlink/usb/usb_pipe.dart';

import '../fakes/fake_ptp_device.dart';
import '../fakes/fake_usb_pipe.dart';
import '../ptpip/fake_camera.dart' show testPollInterval, testResponseTimeout;

const _remoteOperations = [
  ...FakePtpDevice.defaultOperations,
  CanonEosOperation.setDevicePropValueEx,
  CanonEosOperation.remoteReleaseOn,
  CanonEosOperation.remoteReleaseOff,
  CanonEosOperation.getViewFinderData,
  CanonEosOperation.doAf,
  CanonEosOperation.zoom,
  CanonEosOperation.zoomPosition,
  CanonEosOperation.setLiveAfFrame,
];

const _quirks = CanonEosQuirks(
  shutterBusyRetry: RetryPolicy(attempts: 3, delay: Duration(milliseconds: 1)),
  remotePollInterval: Duration(milliseconds: 250),
  captureStartTimeout: Duration(milliseconds: 400),
  captureHoldMargin: Duration(milliseconds: 500),
);

const _longHoldQuirks = CanonEosQuirks(
  shutterBusyRetry: RetryPolicy(attempts: 3, delay: Duration(milliseconds: 1)),
  captureStartTimeout: Duration(milliseconds: 400),
  captureHoldMargin: Duration(seconds: 5),
);

const _deadline = Duration(seconds: 5);
const _settle = Duration(milliseconds: 150);
const _tv250 = 0x78;
const _tv30s = 0x10;
const _f56 = 0x30;
const _iso100 = 0x48;
const _iso200 = 0x50;
const _isoAuto = 0;
const _expZero = 0;

const _values = {
  CanonEosProperty.aeMode: CanonAeMode.manual,
  CanonEosProperty.shutterSpeed: _tv250,
  CanonEosProperty.aperture: _f56,
  CanonEosProperty.iso: _iso100,
  CanonEosProperty.exposureCompensation: _expZero,
  CanonEosProperty.whiteBalance: 0,
  CanonEosProperty.driveMode: 1,
  CanonEosProperty.afMode: 0,
};

const _allowed = {
  CanonEosProperty.shutterSpeed: [0x70, _tv250, 0x80],
  CanonEosProperty.aperture: [0x28, _f56, 0x38],
  CanonEosProperty.iso: [_isoAuto, _iso100, _iso200],
  CanonEosProperty.exposureCompensation: [0xF8, _expZero, 0x08],
  CanonEosProperty.whiteBalance: [0, 1, 2],
  CanonEosProperty.driveMode: [0, 1],
  CanonEosProperty.afMode: [0, 1],
};

FakePtpDevice _device({
  List<int> operations = _remoteOperations,
  Map<int, int> values = _values,
  Map<int, List<int>> allowed = _allowed,
}) => FakePtpDevice(
  supportedOperations: operations,
  initialDump: canonSettingsDump(values: values, allowed: allowed),
);

Future<PtpCameraClient> _connect(
  FakePtpDevice device, {
  CanonEosQuirks quirks = _quirks,
  FakeUsbPipe? pipe,
}) async {
  final client = await connectUsb(
    BulkLink(pipe ?? FakeUsbPipe(device)),
    registry: ProfileRegistry([CanonEosProfile(quirks: quirks)]),
    responseTimeout: testResponseTimeout,
    options: const ProfileOptions(eventPollInterval: testPollInterval),
  );
  addTearDown(client.close);
  return client;
}

/// Until the poller has fetched [count] more GetEvent batches.
Future<void> _polls(FakePtpDevice device, int count) =>
    _until(() => true, after: device, polls: count);

/// Until [done] holds, checked every few milliseconds, failing after
/// [within]; with [after], not before the device answered [polls] more
/// GetEvents.
Future<void> _until(
  bool Function() done, {
  FakePtpDevice? after,
  int polls = 0,
  Duration within = _deadline,
}) async {
  final target = (after?.getEventCount ?? 0) + polls;
  final clock = Stopwatch()..start();
  while (!done() || (after != null && after.getEventCount < target)) {
    if (clock.elapsed > within) {
      fail('Timed out waiting');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Each vendor call as its opcode followed by its parameters.
List<List<int>> _calls(FakePtpDevice device) => [
  for (final call in device.vendorCalls) [call.opcode, ...call.params],
];

int _count(FakePtpDevice device, int opcode) =>
    device.receivedOpcodes.where((op) => op == opcode).length;

(int, int) _decodeProperty(Uint8List payload) {
  final view = ByteData.sublistView(payload);
  return (view.getUint32(4, Endian.little), view.getUint32(8, Endian.little));
}

void main() {
  group('streams', () {
    for (final (name, end) in [
      ('closing the client', (PtpCameraClient c, FakeUsbPipe p) => c.close()),
      ('a lost camera', (PtpCameraClient c, FakeUsbPipe p) async => p.unplug()),
    ]) {
      test('end on $name', () async {
        final device = _device();
        final pipe = FakeUsbPipe(device);
        final client = await connectUsb(
          BulkLink(pipe),
          registry: ProfileRegistry([const CanonEosProfile(quirks: _quirks)]),
          responseTimeout: testResponseTimeout,
          options: const ProfileOptions(eventPollInterval: testPollInterval),
        );
        addTearDown(client.close);
        final remote = client.remoteControl!;
        final ended = Future.wait([
          remote.settingChanges.drain<void>(),
          remote.captureStarted.drain<void>(),
          remote.captureEnded.drain<void>(),
          remote.liveView!.frames.drain<void>(),
        ]);

        await end(client, pipe);

        await ended.timeout(_deadline);
        (remote as CanonRemoteControl).noteEvents(const [
          CanonCameraStatusChanged(CanonCameraStatus.capturing),
        ]);
      });
    }
  });

  group('capabilities', () {
    test('a full EOS offers everything, each on its own', () async {
      final remote = (await _connect(_device())).remoteControl!;

      expect(remote.liveView, isNotNull);
      expect(remote.canTouchAf, isTrue);
      expect(remote.zoomLevels, canonZoomLevels);
      expect(remote.canTrigger, isTrue);
    });

    test('release only: a trigger but no live view, settings locked', () async {
      final remote = (await _connect(
        _device(
          operations: const [
            ...FakePtpDevice.defaultOperations,
            CanonEosOperation.remoteReleaseOn,
            CanonEosOperation.remoteReleaseOff,
          ],
        ),
      )).remoteControl!;

      expect(remote.liveView, isNull);
      expect(remote.canTouchAf, isFalse);
      expect(remote.zoomLevels, isEmpty);
      expect(remote.canTrigger, isTrue);
      expect(remote.current(RemoteSetting.iso)!.locked, isTrue);
      await expectLater(
        remote.focusAt(NormalizedPoint.center),
        throwsUnsupportedError,
      );
    });

    test(
      'touch AF through ZoomPosition when SetLiveAfFrame is missing',
      () async {
        final remote = (await _connect(
          _device(
            operations: const [
              ...FakePtpDevice.defaultOperations,
              CanonEosOperation.setDevicePropValueEx,
              CanonEosOperation.doAf,
              CanonEosOperation.zoomPosition,
            ],
          ),
        )).remoteControl!;

        expect(remote.canTouchAf, isTrue);
        await remote.focusAt(NormalizedPoint.center);
      },
    );

    test('settings only: no trigger', () async {
      final remote = (await _connect(
        _device(
          operations: const [
            ...FakePtpDevice.defaultOperations,
            CanonEosOperation.setDevicePropValueEx,
          ],
        ),
      )).remoteControl!;

      expect(remote.canTrigger, isFalse);
      expect(remote.current(RemoteSetting.iso)!.locked, isFalse);
      await expectLater(remote.trigger(), throwsUnsupportedError);
    });

    test('a camera with neither offers no remote control', () async {
      final client = await _connect(
        _device(operations: FakePtpDevice.defaultOperations),
      );
      expect(client.remoteControl, isNull);
    });

    test('a camera without GetEvent offers no remote control', () async {
      final client = await _connect(
        _device(
          operations: _remoteOperations
              .where((op) => op != CanonEosOperation.getEvent)
              .toList(),
        ),
      );
      expect(client.remoteControl, isNull);
    });
  });

  group('settings', () {
    test('are complete right after attach', () async {
      final remote = (await _connect(_device())).remoteControl!;

      expect(remote.settings, RemoteSetting.values);
      expect(
        remote.current(RemoteSetting.iso),
        const RemoteSettingState(
          setting: RemoteSetting.iso,
          value: RemoteSettingValue(_iso100, '100'),
          allowed: [
            RemoteSettingValue(_isoAuto, 'Auto'),
            RemoteSettingValue(_iso100, '100'),
            RemoteSettingValue(_iso200, '200'),
          ],
          locked: false,
        ),
      );
      expect(remote.current(RemoteSetting.shutterSpeed)!.value.label, '1/250');
      expect(remote.current(RemoteSetting.aperture)!.value.label, 'f/5.6');
      expect(
        remote
            .current(RemoteSetting.exposureCompensation)!
            .allowed
            .map((v) => v.label),
        ['-1', '0', '+1'],
      );
      expect(
        remote.current(RemoteSetting.driveMode)!.value.label,
        'Continuous',
      );
    });

    test('a setting the camera did not report is missing', () async {
      final remote = (await _connect(
        _device(values: const {CanonEosProperty.iso: _iso100}),
      )).remoteControl!;

      expect(remote.settings, [RemoteSetting.iso]);
      expect(remote.current(RemoteSetting.aperture), isNull);
    });

    test('a mode or a single allowed value locks a setting', () async {
      final remote = (await _connect(
        _device(
          values: {..._values, CanonEosProperty.aeMode: CanonAeMode.program},
          allowed: {
            ..._allowed,
            CanonEosProperty.iso: const [_iso100],
          },
        ),
      )).remoteControl!;

      expect(remote.current(RemoteSetting.shutterSpeed)!.locked, isTrue);
      expect(remote.current(RemoteSetting.aperture)!.locked, isTrue);
      expect(remote.current(RemoteSetting.iso)!.locked, isTrue);
      expect(remote.current(RemoteSetting.afMode)!.locked, isFalse);
    });

    test('turning the mode dial unlocks Tv', () async {
      final device = _device(
        values: {
          ..._values,
          CanonEosProperty.aeMode: CanonAeMode.aperturePriority,
        },
      );
      final remote = (await _connect(device)).remoteControl!;
      expect(remote.current(RemoteSetting.shutterSpeed)!.locked, isTrue);
      expect(remote.current(RemoteSetting.aperture)!.locked, isFalse);
      final change = remote.settingChanges.first.timeout(_deadline);

      device.queueEventRecord(
        propertyChangedRecord(CanonEosProperty.aeMode, CanonAeMode.manual),
      );

      final state = await change;
      expect(state.setting, RemoteSetting.shutterSpeed);
      expect(state.locked, isFalse);
    });

    test('a new allowed list shows as a change', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;
      final change = remote.settingChanges.first.timeout(_deadline);

      device.queueEventRecord(
        allowedValuesRecord(CanonEosProperty.iso, 3, const [_iso100]),
      );

      final state = await change;
      expect(state.setting, RemoteSetting.iso);
      expect(state.locked, isTrue);
    });

    test('set sends SetDevicePropValueEx and the echo arrives', () async {
      final device = _device()..echoCanonProperties = true;
      final remote = (await _connect(device)).remoteControl!;
      final change = remote.settingChanges.first.timeout(_deadline);

      await remote.set(RemoteSetting.iso, _iso200);

      expect(device.canonPropertyPayloads.map(_decodeProperty), [
        (CanonEosProperty.iso, _iso200),
      ]);
      final state = await change;
      expect(state.value, const RemoteSettingValue(_iso200, '200'));
      expect(remote.current(RemoteSetting.iso)!.value.raw, _iso200);
    });

    test('set asks a busy camera again', () async {
      final device = _device()..setCanonPropertyBusyResponses = 2;
      final remote = (await _connect(device)).remoteControl!;

      await remote.set(RemoteSetting.iso, _iso200);

      expect(_count(device, CanonEosOperation.setDevicePropValueEx), 3);
      expect(device.canonProperties[CanonEosProperty.iso], _iso200);
    });

    test('set gives up on a camera that stays busy', () async {
      final device = _device()..setCanonPropertyBusyResponses = 5;
      final remote = (await _connect(device)).remoteControl!;

      await expectLater(
        remote.set(RemoteSetting.iso, _iso200),
        throwsA(
          isA<PtpResponseException>().having(
            (e) => e.responseCode,
            'responseCode',
            PtpResponseCode.deviceBusy,
          ),
        ),
      );
      expect(
        _count(device, CanonEosOperation.setDevicePropValueEx),
        _quirks.shutterBusyRetry.attempts,
      );
    });

    test('set refuses a locked setting and a value not allowed', () async {
      final device = _device(
        values: {..._values, CanonEosProperty.aeMode: CanonAeMode.program},
      );
      final remote = (await _connect(device)).remoteControl!;

      await expectLater(
        remote.set(RemoteSetting.shutterSpeed, 0x80),
        throwsStateError,
      );
      await expectLater(
        remote.set(RemoteSetting.iso, 0x99),
        throwsArgumentError,
      );
      expect(device.canonPropertyPayloads, isEmpty);
    });
  });

  group('poll interval', () {
    void run(
      void Function(FakeAsync async, FakePtpDevice device, RemoteControl remote)
      body,
    ) {
      fakeAsync((async) {
        final device = _device();
        late PtpCameraClient client;
        connectUsb(
          BulkLink(FakeUsbPipe(device)),
          registry: ProfileRegistry([const CanonEosProfile()]),
          responseTimeout: testResponseTimeout,
        ).then((c) => client = c);
        // Just past an idle poll, so the next one is a second away.
        async.elapse(
          ProfileOptions.defaultEventPollInterval +
              const Duration(milliseconds: 100),
        );
        body(async, device, client.remoteControl!);
        client.close();
        async.elapse(_deadline);
      });
    }

    test('a body change reaches settingChanges within one poll', () {
      run((async, device, remote) {
        final changes = <RemoteSettingState>[];
        remote.settingChanges.listen(changes.add);
        remote.open();
        async.elapse(const CanonEosQuirks().remotePollInterval);
        expect(changes, isEmpty);

        device.queueEventRecord(
          propertyChangedRecord(CanonEosProperty.iso, _iso200),
        );
        async.elapse(const CanonEosQuirks().remotePollInterval);

        expect(changes.map((s) => s.value.raw), [_iso200]);
      });
    });

    test('open polls faster and close restores the idle interval', () {
      run((async, device, remote) {
        int polls(Duration window) {
          final before = _count(device, CanonEosOperation.getEvent);
          async.elapse(window);
          return _count(device, CanonEosOperation.getEvent) - before;
        }

        const window = Duration(seconds: 7);
        final idle =
            window.inMilliseconds ~/
            ProfileOptions.defaultEventPollInterval.inMilliseconds;
        final fast =
            window.inMilliseconds ~/
            const CanonEosQuirks().remotePollInterval.inMilliseconds;
        expect(polls(window), idle);

        remote
          ..open()
          ..open();
        expect(polls(window), fast);

        remote
          ..close()
          ..close();
        async.elapse(ProfileOptions.defaultEventPollInterval);
        expect(polls(window), idle);
      });
    });
  });

  group('trigger', () {
    test('half press, full press, released; a shot counts', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;
      final started = remote.captureStarted.first.timeout(_deadline);

      expect(await remote.trigger(), TriggerResult.fired);
      await started;

      expect(_calls(device), [
        [
          CanonEosOperation.remoteReleaseOn,
          CanonRemoteRelease.halfPress,
          CanonRemoteRelease.withAutofocus,
        ],
        [
          CanonEosOperation.remoteReleaseOn,
          CanonRemoteRelease.fullPress,
          CanonRemoteRelease.withAutofocus,
        ],
        [CanonEosOperation.remoteReleaseOff, CanonRemoteRelease.fullPress],
        [CanonEosOperation.remoteReleaseOff, CanonRemoteRelease.halfPress],
      ]);
    });

    test('a release without any capture is an AF failure', () async {
      final device = _device()..failedAutofocusReleases = 1;
      final remote = (await _connect(device)).remoteControl!;
      final liveView = remote.liveView! as CanonLiveView;

      expect(await remote.trigger(), TriggerResult.afFailed);
      expect(liveView.isHeld, isFalse);
      expect(
        device.vendorCalls.last.opcode,
        CanonEosOperation.remoteReleaseOff,
      );
    });

    test(
      'a refused half press is an AF failure, without a full press',
      () async {
        final device = _device()..halfPressFailureCode = 0xA008;
        final remote = (await _connect(device)).remoteControl!;

        expect(await remote.trigger(), TriggerResult.afFailed);
        expect(_calls(device), [
          [
            CanonEosOperation.remoteReleaseOn,
            CanonRemoteRelease.halfPress,
            CanonRemoteRelease.withAutofocus,
          ],
          [CanonEosOperation.remoteReleaseOff, CanonRemoteRelease.halfPress],
        ]);
      },
    );

    test('a camera that stays busy reports busy', () async {
      final device = _device()..remoteReleaseOnBusyResponses = 10;
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.busy);
      expect(
        device.receivedOpcodes.where(
          (op) => op == CanonEosOperation.remoteReleaseOn,
        ),
        hasLength(_quirks.shutterBusyRetry.attempts),
      );
      expect(_count(device, CanonEosOperation.remoteReleaseOff), 0);
    });

    test('a busy camera is asked again', () async {
      final device = _device()..remoteReleaseOnBusyResponses = 2;
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.fired);
    });

    test('a refused full press lets go of the half press and throws', () async {
      final device = _device()..fullPressFailureCode = 0xA008;
      final remote = (await _connect(device)).remoteControl!;

      await expectLater(
        remote.trigger(),
        throwsA(
          isA<PtpResponseException>().having(
            (e) => e.responseCode,
            'responseCode',
            0xA008,
          ),
        ),
      );
      expect(_calls(device).last, [
        CanonEosOperation.remoteReleaseOff,
        CanonRemoteRelease.halfPress,
      ]);
    });

    test('a busy full press lets go of the half press', () async {
      final device = _device()
        ..fullPressFailureCode = PtpResponseCode.deviceBusy;
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.busy);
      expect(_calls(device).last, [
        CanonEosOperation.remoteReleaseOff,
        CanonRemoteRelease.halfPress,
      ]);
    });

    test('a late status during autofocus does not count as the shot', () async {
      final device = _device()
        ..remoteReleaseOnBusyResponses = 1
        ..failedAutofocusReleases = 1
        ..recordsOnHalfPress.add(
          cameraStatusRecord(CanonCameraStatus.capturing),
        );
      final remote = (await _connect(
        device,
        quirks: const CanonEosQuirks(
          shutterBusyRetry: RetryPolicy(
            attempts: 3,
            delay: Duration(milliseconds: 200),
          ),
          remotePollInterval: Duration(milliseconds: 250),
          captureStartTimeout: Duration(milliseconds: 400),
        ),
      )).remoteControl!;

      expect(await remote.trigger(), TriggerResult.afFailed);
    });

    test('a failing release still lets go of the half press', () async {
      final device = _device()..remoteReleaseOffFailures = 1;
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.fired);
      expect(_calls(device).last, [
        CanonEosOperation.remoteReleaseOff,
        CanonRemoteRelease.halfPress,
      ]);
    });

    test('a failed release after an AF failure is retried on close', () async {
      final device = _device()
        ..halfPressFailureCode = 0xA008
        ..remoteReleaseOffFailures = 1;
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.afFailed);
      expect(_count(device, CanonEosOperation.remoteReleaseOff), 1);

      await remote.close();
      await remote.close();
      expect(_count(device, CanonEosOperation.remoteReleaseOff), 2);
    });

    test(
      'close waits for a running trigger to let go of its buttons',
      () async {
        final device = _device()..remoteReleaseOnBusyResponses = 1;
        final remote = (await _connect(
          device,
          quirks: const CanonEosQuirks(
            shutterBusyRetry: RetryPolicy(
              attempts: 3,
              delay: Duration(milliseconds: 200),
            ),
            remotePollInterval: Duration(milliseconds: 250),
            captureStartTimeout: Duration(milliseconds: 400),
          ),
        )).remoteControl!;

        final shot = remote.trigger();
        await _until(
          () => _count(device, CanonEosOperation.remoteReleaseOn) == 1,
        );
        await remote.close();

        expect(_calls(device), [
          [
            CanonEosOperation.remoteReleaseOn,
            CanonRemoteRelease.halfPress,
            CanonRemoteRelease.withAutofocus,
          ],
          [
            CanonEosOperation.remoteReleaseOn,
            CanonRemoteRelease.fullPress,
            CanonRemoteRelease.withAutofocus,
          ],
          [CanonEosOperation.remoteReleaseOff, CanonRemoteRelease.fullPress],
          [CanonEosOperation.remoteReleaseOff, CanonRemoteRelease.halfPress],
        ]);
        expect(await shot, TriggerResult.fired);
      },
    );

    test('a trigger after close is busy until the next open', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;
      await remote.open();

      final closing = remote.close();
      expect(await remote.trigger(), TriggerResult.busy);
      await closing;
      expect(await remote.trigger(), TriggerResult.busy);
      expect(device.vendorCalls, isEmpty);

      await remote.open();
      expect(await remote.trigger(), TriggerResult.fired);
    });

    test('close while idle sends no release', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;

      await remote.close().timeout(_deadline);

      expect(device.vendorCalls, isEmpty);
    });

    test('a second trigger while one runs is busy', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;

      final first = remote.trigger();
      expect(await remote.trigger(), TriggerResult.busy);
      expect(await first, TriggerResult.fired);
    });

    test('a long exposure still counts and fires', () async {
      final device = _device(
        values: {..._values, CanonEosProperty.shutterSpeed: _tv30s},
      );
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.fired);
    });

    test('captureStarted reports a shot taken on the body', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;
      final started = remote.captureStarted.first.timeout(_deadline);

      device.queueEventRecord(cameraStatusRecord(CanonCameraStatus.capturing));

      await started;
    });

    test('captureEnded reports the camera idle after a capture only', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;
      final ends = <void>[];
      remote.captureEnded.listen(ends.add);
      final started = remote.captureStarted.first.timeout(_deadline);

      // Idle without a capture before it is no capture ending.
      device.queueEventRecord(cameraStatusRecord(CanonCameraStatus.idle));
      device.queueEventRecord(cameraStatusRecord(CanonCameraStatus.capturing));
      await started;
      expect(ends, isEmpty);

      final ended = remote.captureEnded.first.timeout(_deadline);
      device.queueEventRecord(cameraStatusRecord(CanonCameraStatus.idle));
      await ended;
      // A second idle, seen before the next capture starts, ends nothing.
      final again = remote.captureStarted.first.timeout(_deadline);
      device
        ..queueEventRecord(cameraStatusRecord(CanonCameraStatus.idle))
        ..queueEventRecord(cameraStatusRecord(CanonCameraStatus.capturing));
      await again;
      expect(ends, hasLength(1));
    });
  });

  group('capture hold', () {
    late FakePtpDevice device;
    late RemoteControl remote;
    late CanonLiveView liveView;

    Future<void> startLiveView(CanonEosQuirks quirks) async {
      device = _device();
      device.liveViewFrames.addAll([
        for (var i = 0; i < 100000; i++) patternBytes(16, seed: i),
      ]);
      remote = (await _connect(device, quirks: quirks)).remoteControl!;
      liveView = remote.liveView! as CanonLiveView;
      liveView.frames.listen(null);
      await liveView.start();
      await liveView.frames.first.timeout(_deadline);
    }

    int frameRequests() => _count(device, CanonEosOperation.getViewFinderData);

    Future<bool> framesFlow() async {
      final before = frameRequests();
      await Future<void>.delayed(_settle);
      return frameRequests() > before + 1;
    }

    test('frames resume only when every hold is released', () async {
      const exposure = Duration(milliseconds: 900);
      await startLiveView(
        const CanonEosQuirks(
          shutterBusyRetry: RetryPolicy(
            attempts: 3,
            delay: Duration(milliseconds: 1),
          ),
          captureStartTimeout: Duration(milliseconds: 400),
          captureHoldMargin: Duration(seconds: 5),
        ),
      );
      device
        ..exposureTime = exposure
        ..captureObjectDelay = const Duration(milliseconds: 600);
      final other = liveView.hold();

      expect(await remote.trigger(), TriggerResult.fired);
      other();
      other();

      expect(liveView.isHeld, isTrue);
      expect(await framesFlow(), isFalse);
      await Future<void>.delayed(exposure);
      expect(liveView.isHeld, isTrue, reason: '0xC185 is not the end');
      await Future<void>.delayed(
        device.captureObjectDelay + device.captureIdleDelay + _settle,
      );
      expect(liveView.isHeld, isFalse);
      expect(await framesFlow(), isTrue);
    });

    for (final storageFirst in [false, true]) {
      test('0xC185 in the batch of 0xC18B = 1 does not end the hold '
          '(0xC185 first: $storageFirst)', () async {
        await startLiveView(_longHoldQuirks);
        // The shot never ends by itself; the test sends the idle status.
        device
          ..storageChangedBeforeStatus = storageFirst
          ..captureObjectDelay = const Duration(hours: 1);

        expect(await remote.trigger(), TriggerResult.fired);
        await _polls(device, 2);
        expect(liveView.isHeld, isTrue);

        device.queueEventRecord(cameraStatusRecord(CanonCameraStatus.idle));
        // Well inside the 5 s hold margin, so only the idle status can
        // have ended the hold.
        await _until(
          () => !liveView.isHeld,
          within: _longHoldQuirks.captureHoldMargin ~/ 5,
        );
      });
    }

    test('a body without a status ends the hold on 0xC185', () async {
      await startLiveView(_longHoldQuirks);
      device.captureSendsStatus = false;

      expect(await remote.trigger(), TriggerResult.fired);
      await Future<void>.delayed(_settle);
      expect(liveView.isHeld, isFalse);
    });

    test('the hold ends after the exposure plus a margin at most', () async {
      await startLiveView(_quirks);
      device.exposureTime = const Duration(seconds: 30);

      expect(await remote.trigger(), TriggerResult.fired);
      expect(liveView.isHeld, isTrue);
      await Future<void>.delayed(
        _quirks.captureHoldMargin + const Duration(milliseconds: 100),
      );
      expect(liveView.isHeld, isFalse);
      expect(await framesFlow(), isTrue);
    });

    test('without StorageInfoChanged the hold ends when idle', () async {
      await startLiveView(
        const CanonEosQuirks(
          shutterBusyRetry: RetryPolicy(
            attempts: 3,
            delay: Duration(milliseconds: 1),
          ),
          captureStartTimeout: Duration(milliseconds: 400),
          captureHoldMargin: Duration(seconds: 5),
        ),
      );
      device.captureSendsStorageChanged = false;

      expect(await remote.trigger(), TriggerResult.fired);
      expect(liveView.isHeld, isTrue);
      await Future<void>.delayed(
        device.captureObjectDelay + device.captureIdleDelay + _settle,
      );
      expect(liveView.isHeld, isFalse);
    });

    test('a failed trigger releases its hold at once', () async {
      await startLiveView(_quirks);
      device.halfPressFailureCode = 0xA008;

      expect(await remote.trigger(), TriggerResult.afFailed);
      expect(liveView.isHeld, isFalse);
    });
  });

  group('live view', () {
    test('start and stop are idempotent and restartable', () async {
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      final frame = patternBytes(32);
      device.liveViewFrames.add(frame);
      final first = liveView.frames.first.timeout(_deadline);

      await Future.wait([liveView.start(), liveView.start()]);
      expect(await first, frame);
      await liveView.stop();
      await liveView.stop();

      expect(
        device.canonProperties[CanonEosProperty.evfMode],
        CanonEvfMode.off,
      );
      expect(
        device.canonProperties[CanonEosProperty.evfOutputDevice],
        CanonEvfOutput.tft,
      );

      final second = patternBytes(32, seed: 2);
      device.liveViewFrames.add(second);
      final next = liveView.frames.first.timeout(_deadline);
      await liveView.start();
      expect(await next, second);
    });

    test('a start right after a stop waits for the restore', () async {
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      liveView.frames.listen(null);
      await liveView.start();

      final stopped = liveView.stop();
      await liveView.start();
      await stopped;

      expect(device.canonPropertyPayloads.map(_decodeProperty).skip(2), [
        (CanonEosProperty.evfOutputDevice, CanonEvfOutput.tft),
        (CanonEosProperty.evfMode, CanonEvfMode.off),
        (CanonEosProperty.evfMode, CanonEvfMode.on),
        (CanonEosProperty.evfOutputDevice, CanonEvfOutput.pc),
      ]);
      device.liveViewFrames.add(patternBytes(8));
      await liveView.frames.first.timeout(_deadline);
    });

    test('a stop during a pending start, then a start, ends running', () async {
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      liveView.frames.listen(null);

      await Future.wait([liveView.start(), liveView.stop(), liveView.start()]);

      expect(
        device.canonPropertyPayloads
            .map(_decodeProperty)
            .toList()
            .reversed
            .take(2),
        [
          (CanonEosProperty.evfOutputDevice, CanonEvfOutput.pc),
          (CanonEosProperty.evfMode, CanonEvfMode.on),
        ],
      );
      device.liveViewFrames.add(patternBytes(8));
      await liveView.frames.first.timeout(_deadline);
    });

    test('a start right after a failure waits for its restore', () async {
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      final error = liveView.frames.first;
      await liveView.start();
      device.viewFinderCodes.add(PtpResponseCode.generalError);
      await expectLater(
        error.timeout(_deadline),
        throwsA(isA<PtpResponseException>()),
      );

      await liveView.start();

      expect(device.canonProperties[CanonEosProperty.evfMode], CanonEvfMode.on);
      expect(
        device.canonProperties[CanonEosProperty.evfOutputDevice],
        CanonEvfOutput.pc,
      );
    });

    test('a busy camera is asked again to start live view', () async {
      final device = _device()..setCanonPropertyBusyResponses = 2;
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      liveView.frames.listen(null);

      await liveView.start();

      expect(device.canonProperties[CanonEosProperty.evfMode], CanonEvfMode.on);
    });

    test('a refused start throws and can be tried again', () async {
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      device.responseOverrides[CanonEosOperation.setDevicePropValueEx] =
          PtpResponseCode.generalError;

      await expectLater(liveView.start(), throwsA(isA<PtpResponseException>()));

      device.responseOverrides.clear();
      await liveView.start();
      expect(device.canonProperties[CanonEosProperty.evfMode], CanonEvfMode.on);
    });

    test('an error arrives on frames and live view can start again', () async {
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      final error = liveView.frames.first.timeout(_deadline);
      await liveView.start();

      device.viewFinderCodes.add(PtpResponseCode.generalError);

      await expectLater(error, throwsA(isA<PtpResponseException>()));
      await Future<void>.delayed(_settle);
      device.liveViewFrames.add(patternBytes(8));
      final frame = liveView.frames.first.timeout(_deadline);
      await liveView.start();
      expect(await frame, hasLength(8));
    });

    test('counters add up across restarts until reset', () async {
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      expect(liveView.counters, LiveViewCounters.zero);
      final error = liveView.frames.first.timeout(_deadline);
      device.viewFinderCodes.addAll([
        CanonEosResponseCode.deviceNotReady,
        PtpResponseCode.deviceBusy,
        PtpResponseCode.deviceBusy,
        PtpResponseCode.generalError,
      ]);
      await liveView.start();
      await expectLater(error, throwsA(isA<PtpResponseException>()));
      await Future<void>.delayed(_settle);

      expect(
        liveView.counters,
        const LiveViewCounters(notReady: 1, busy: 2, errors: 1),
      );

      device.viewFinderCodes.add(PtpResponseCode.deviceBusy);
      await liveView.start();
      await _until(() => liveView.counters.busy == 3);
      expect(liveView.counters.errors, 1);

      liveView.resetCounters();
      expect(liveView.counters.busy, 0);
      expect(liveView.counters.errors, 0);
      await liveView.stop();
      device.responseOverrides[CanonEosOperation.setDevicePropValueEx] =
          PtpResponseCode.generalError;
      await expectLater(liveView.start(), throwsA(isA<PtpResponseException>()));
      expect(liveView.counters.errors, 1);
      expect(liveView.counters.watchdogAborts, 0);
    });

    test('a frame request the watchdog cuts off counts as a watchdog '
        'abort', () async {
      final device = _device();
      final pipe = FakeUsbPipe(device);
      final liveView = (await _connect(
        device,
        pipe: pipe,
      )).remoteControl!.liveView!;
      liveView.frames.listen(null, onError: (_) {});
      device.liveViewFrames.add(patternBytes(8));
      final frame = liveView.frames.first.timeout(_deadline);
      await liveView.start();
      await frame;

      // The watchdog cuts off whichever transaction is waiting and drops
      // the link; the next frame request fails on it either way.
      pipe.hang = true;

      await _until(() => liveView.counters.errors == 1);
      expect(liveView.counters.watchdogAborts, 1);
    });

    test('a start the watchdog cuts off counts as a watchdog abort', () async {
      final device = _device();
      final pipe = FakeUsbPipe(device);
      final liveView = (await _connect(
        device,
        pipe: pipe,
      )).remoteControl!.liveView!;
      liveView.frames.listen(null, onError: (_) {});

      pipe.hang = true;

      await expectLater(
        liveView.start(),
        throwsA(predicate<Object>(isWatchdogAbort)),
      );
      expect(liveView.counters.errors, 1);
      expect(liveView.counters.watchdogAborts, 1);
    });

    test('an fps cap spaces the frames', () async {
      const fps = 10.0;
      final device = _device();
      final liveView = (await _connect(device)).remoteControl!.liveView!;
      device.liveViewFrames.addAll([
        for (var i = 0; i < 3; i++) patternBytes(8),
      ]);
      liveView.fpsCap = fps;
      expect(liveView.fpsCap, fps);
      final clock = Stopwatch()..start();
      final arrivals = <Duration>[];
      final done = liveView.frames
          .take(3)
          .forEach((_) => arrivals.add(clock.elapsed));

      await liveView.start();
      liveView.fpsCap = fps;
      await done.timeout(_deadline);

      const interval = Duration(milliseconds: 95);
      expect(arrivals[2] - arrivals[1], greaterThanOrEqualTo(interval));
      liveView.fpsCap = null;
    });

    test('close leaves live view', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;
      await remote.open();
      remote.liveView!.frames.listen(null);
      await remote.liveView!.start();

      await remote.close();

      expect(
        device.canonProperties[CanonEosProperty.evfMode],
        CanonEvfMode.off,
      );
    });

    test('closing the client restores live view before the remote mode', () {
      fakeAsync((async) {
        // Enough queued work that closing takes longer than a few
        // response timeouts: a trigger's busy presses and live view's
        // busy start, each USB read taking 300 ms of fake time.
        final device = _device()
          ..setCanonPropertyBusyResponses = 2
          ..remoteReleaseOnBusyResponses = 2;
        late PtpCameraClient client;
        connectUsb(
          BulkLink(
            FakeUsbPipe(device, readDelay: const Duration(milliseconds: 300)),
          ),
          registry: ProfileRegistry([const CanonEosProfile(quirks: _quirks)]),
          responseTimeout: testResponseTimeout,
          options: const ProfileOptions(eventPollInterval: Duration(hours: 1)),
        ).then((c) => client = c);
        async.elapse(_deadline);
        final remote = client.remoteControl!;
        final liveView = remote.liveView!..frames.listen(null);
        liveView.start();
        remote.trigger();
        var closed = false;
        client.close().then((_) => closed = true);
        async.elapse(const Duration(minutes: 1));

        expect(closed, isTrue);
        final opcodes = device.receivedOpcodes;
        expect(
          opcodes.lastIndexOf(CanonEosOperation.setRemoteMode),
          greaterThan(
            opcodes.lastIndexOf(CanonEosOperation.setDevicePropValueEx),
          ),
        );
        expect(
          device.canonPropertyPayloads
              .map(_decodeProperty)
              .toList()
              .reversed
              .take(2),
          [
            (CanonEosProperty.evfMode, CanonEvfMode.off),
            (CanonEosProperty.evfOutputDevice, CanonEvfOutput.tft),
          ],
        );
      });
    });

    test('closing the client leaves live view', () async {
      final device = _device();
      final client = await _connect(device);
      client.remoteControl!.liveView!.frames.listen(null);
      await client.remoteControl!.liveView!.start();

      await client.close();

      expect(
        device.canonProperties[CanonEosProperty.evfMode],
        CanonEvfMode.off,
      );
      expect(
        device.canonProperties[CanonEosProperty.evfOutputDevice],
        CanonEvfOutput.tft,
      );
    });
  });

  group('touch AF and zoom', () {
    test('a live-view point is in sensor pixels from the top left', () {
      const space = (width: 6720, height: 4480);

      expect(canonLiveViewPosition(NormalizedPoint.center, space), (
        x: 3360,
        y: 2240,
      ));
      expect(canonLiveViewPosition(const NormalizedPoint(0, 0), space), (
        x: 0,
        y: 0,
      ));
      expect(canonLiveViewPosition(const NormalizedPoint(1, 0.25), space), (
        x: 6719,
        y: 1120,
      ));
      expect(canonLiveViewPosition(const NormalizedPoint(0.25, 1), space), (
        x: 1680,
        y: 4479,
      ));
    });

    test('zooming in positions first; zooming out only zooms', () {
      const space = (width: 100, height: 50);
      List<List<int>> steps(int level, NormalizedPoint center) => [
        for (final (opcode, params) in canonZoomSteps(
          level,
          center,
          space,
          unzoomed: 1,
        ))
          [opcode, ...params],
      ];

      expect(steps(5, const NormalizedPoint(0.5, 0.2)), [
        [CanonEosOperation.zoomPosition, 50, 10],
        [CanonEosOperation.zoom, 5],
      ]);
      expect(steps(1, NormalizedPoint.center), [
        [CanonEosOperation.zoom, 1],
      ]);
    });

    test(
      'focusAt moves the AF frame in sensor coordinates, then focuses',
      () async {
        final device = _device();
        final remote = (await _connect(device)).remoteControl!;

        await remote.focusAt(const NormalizedPoint(0.25, 0.5));

        final (width, height) = (
          canonEosRLiveViewSpace.width,
          canonEosRLiveViewSpace.height,
        );
        expect(device.vendorCalls.map((call) => call.opcode), [
          CanonEosOperation.setLiveAfFrame,
          CanonEosOperation.doAf,
        ]);
        final frame = ByteData.sublistView(device.vendorCalls.first.dataOut!);
        expect(frame.getUint32(0, Endian.little), width ~/ 4);
        expect(frame.getUint32(4, Endian.little), height ~/ 2);
      },
    );

    test('a busy AF frame is asked again, not replaced', () async {
      final device = _device()
        ..busyResponses[CanonEosOperation.setLiveAfFrame] = 1;
      final remote = (await _connect(device)).remoteControl!;

      await remote.focusAt(NormalizedPoint.center);

      expect(_count(device, CanonEosOperation.setLiveAfFrame), 2);
      expect(_count(device, CanonEosOperation.zoomPosition), 0);

      device.busyResponses[CanonEosOperation.setLiveAfFrame] = 10;
      await expectLater(
        remote.focusAt(NormalizedPoint.center),
        throwsA(isA<PtpResponseException>()),
      );
      expect(_count(device, CanonEosOperation.zoomPosition), 0);
    });

    test('a refused AF frame falls back to ZoomPosition', () async {
      final device = _device()
        ..responseOverrides[CanonEosOperation.setLiveAfFrame] =
            PtpResponseCode.generalError;
      final remote = (await _connect(device)).remoteControl!;

      await remote.focusAt(const NormalizedPoint(1, 0));

      expect(_calls(device), [
        [CanonEosOperation.zoomPosition, canonEosRLiveViewSpace.width - 1, 0],
        [CanonEosOperation.doAf],
      ]);
    });

    test('zoom moves to the point, then magnifies', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;

      await remote.zoom(10, const NormalizedPoint(0.5, 0.5));
      await remote.zoom(1, NormalizedPoint.center);

      expect(_calls(device), [
        [
          CanonEosOperation.zoomPosition,
          canonEosRLiveViewSpace.width ~/ 2,
          canonEosRLiveViewSpace.height ~/ 2,
        ],
        [CanonEosOperation.zoom, 10],
        [CanonEosOperation.zoom, 1],
      ]);
      await expectLater(
        remote.zoom(3, NormalizedPoint.center),
        throwsArgumentError,
      );
    });
  });
}
