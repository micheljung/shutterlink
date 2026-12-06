import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptp/canon/canon_eos_profile.dart';
import 'package:shutterlink/ptp/nikon/nikon_constants.dart';
import 'package:shutterlink/ptp/nikon/nikon_profile.dart';
import 'package:shutterlink/ptp/shutter_control.dart';
import 'package:shutterlink/ptpip/ptpip.dart';

import '../ptpip/fake_camera.dart';

const _shutterOps = [
  PtpOperation.initiateCapture,
  CanonEosOperation.remoteReleaseOn,
  CanonEosOperation.remoteReleaseOff,
  CanonEosOperation.bulbStart,
  CanonEosOperation.bulbEnd,
];

PtpDeviceInfo _info(
  String manufacturer,
  int extensionId,
  List<int> operations,
) => PtpDeviceInfo(
  standardVersion: 100,
  vendorExtensionId: extensionId,
  vendorExtensionVersion: 100,
  vendorExtensionDesc: '',
  functionalMode: 0,
  operationsSupported: operations,
  eventsSupported: const [],
  devicePropertiesSupported: const [],
  captureFormats: const [],
  imageFormats: const [PtpObjectFormat.exifJpeg],
  manufacturer: manufacturer,
  model: 'Test',
  deviceVersion: '1',
  serialNumber: '1',
);

List<int> _base([List<int> extra = const []]) => [
  ...FakePtpDevice.defaultOperations.where((op) => !_shutterOps.contains(op)),
  ...extra,
];

/// Retries without the real waits, so the tests do not sleep.
const _fastRetry = RetryPolicy(attempts: 3, delay: Duration(milliseconds: 1));
const _fastRegistry = ProfileRegistry([
  CanonEosProfile(
    quirks: CanonEosQuirks(
      shutterBusyRetry: _fastRetry,
      releaseRetryDelay: Duration(milliseconds: 1),
    ),
  ),
  NikonProfile(shutterBusyRetry: _fastRetry),
], fallback: GenericPtpProfile(shutterBusyRetry: _fastRetry));

String _command(int opcode, List<int> params) =>
    '0x${opcode.toRadixString(16)} ${params.toList()}';

void main() {
  late FakeCamera camera;
  PtpIpCameraClient? client;

  Future<PtpIpCameraClient> start(PtpDeviceInfo info) async {
    camera = FakeCamera(deviceInfo: info);
    await camera.start();
    return client = await connectTo(camera, registry: _fastRegistry);
  }

  List<String> shutterCommands() => [
    for (final r in camera.receivedRequests)
      if (_shutterOps.contains(r.opcode)) _command(r.opcode, r.params),
  ];

  tearDown(() async {
    await client?.close();
    client = null;
    await camera.stop();
  });

  group('Canon', () {
    test('capture is a full press and release', () async {
      final c = await start(
        _info(
          'Canon Inc.',
          0x0B,
          _base([
            CanonEosOperation.remoteReleaseOn,
            CanonEosOperation.remoteReleaseOff,
          ]),
        ),
      );
      final shutter = c.shutter!;
      expect(shutter.supportsBulb, isTrue);
      await shutter.capture();
      expect(shutterCommands(), [
        _command(CanonEosOperation.remoteReleaseOn, const [3]),
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
      ]);
    });

    test('a failed release is tried once more', () async {
      final c = await start(
        _info(
          'Canon Inc.',
          0x0B,
          _base([
            CanonEosOperation.remoteReleaseOn,
            CanonEosOperation.remoteReleaseOff,
          ]),
        ),
      );
      camera.device.remoteReleaseOffFailures = 1;
      await c.shutter!.capture();
      expect(shutterCommands(), [
        _command(CanonEosOperation.remoteReleaseOn, const [3]),
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
      ]);
    });

    test('BULB holds the full press', () async {
      final c = await start(
        _info(
          'Canon Inc.',
          0x0B,
          _base([
            CanonEosOperation.remoteReleaseOn,
            CanonEosOperation.remoteReleaseOff,
            CanonEosOperation.bulbStart,
            CanonEosOperation.bulbEnd,
          ]),
        ),
      );
      await c.shutter!.bulbStart();
      expect(shutterCommands(), [
        _command(CanonEosOperation.remoteReleaseOn, const [3]),
      ]);
      await c.shutter!.bulbEnd();
      expect(
        shutterCommands().last,
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
      );
    });

    test(
      'falls back to BulbStart and BulbEnd when only those are listed',
      () async {
        final c = await start(
          _info(
            'Canon Inc.',
            0x0B,
            _base([CanonEosOperation.bulbStart, CanonEosOperation.bulbEnd]),
          ),
        );
        expect(c.shutter!.supportsBulb, isTrue);
        await c.shutter!.bulbStart();
        await c.shutter!.bulbEnd();
        // They take no parameters, and cannot take a photo.
        expect(shutterCommands(), [
          _command(CanonEosOperation.bulbStart, const []),
          _command(CanonEosOperation.bulbEnd, const []),
        ]);
        expect(c.shutter!.supportsPhoto, isFalse);
        await expectLater(c.shutter!.capture(), throwsUnsupportedError);
        expect(shutterCommands(), hasLength(2));
      },
    );

    PtpDeviceInfo releaseCamera() => _info(
      'Canon Inc.',
      0x0B,
      _base([
        CanonEosOperation.remoteReleaseOn,
        CanonEosOperation.remoteReleaseOff,
      ]),
    );

    test('a busy press is tried again', () async {
      final c = await start(releaseCamera());
      camera.device.remoteReleaseOnBusyResponses = 2;
      await c.shutter!.capture();
      expect(shutterCommands(), [
        _command(CanonEosOperation.remoteReleaseOn, const [3]),
        _command(CanonEosOperation.remoteReleaseOn, const [3]),
        _command(CanonEosOperation.remoteReleaseOn, const [3]),
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
      ]);
    });

    test('a press busy three times fails and is released', () async {
      final c = await start(releaseCamera());
      camera.device.remoteReleaseOnBusyResponses = 5;
      await expectLater(
        c.shutter!.capture(),
        throwsA(
          isA<PtpResponseException>().having(
            (e) => e.responseCode,
            'code',
            PtpResponseCode.deviceBusy,
          ),
        ),
      );
      expect(shutterCommands(), [
        for (var i = 0; i < 3; i++)
          _command(CanonEosOperation.remoteReleaseOn, const [3]),
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
      ]);
    });

    test(
      'a release with nothing held is sent, and its refusal ignored',
      () async {
        final c = await start(releaseCamera());
        camera.device.shutterFailureCode = PtpResponseCode.generalError;
        await c.shutter!.bulbEnd();
        expect(shutterCommands(), [
          _command(CanonEosOperation.remoteReleaseOff, const [3]),
        ]);
      },
    );

    List<String> detachCommands() => [
      for (final r in camera.receivedRequests)
        if (r.opcode == CanonEosOperation.remoteReleaseOff ||
            r.opcode == CanonEosOperation.setRemoteMode)
          _command(r.opcode, r.params),
    ];

    test('a held button that would not release is released on close', () async {
      final c = await start(releaseCamera());
      await c.shutter!.bulbStart();
      camera.device.remoteReleaseOffFailures = 2;
      await expectLater(
        c.shutter!.bulbEnd(),
        throwsA(isA<PtpResponseException>()),
      );
      final before = detachCommands().length;
      await c.close();
      client = null;
      expect(detachCommands().skip(before), [
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
        _command(CanonEosOperation.setRemoteMode, const [
          CanonEosMode.remoteModeOn,
        ]),
      ]);
    });

    test('a released button is not released again on close', () async {
      final c = await start(releaseCamera());
      await c.shutter!.bulbStart();
      await c.shutter!.bulbEnd();
      final before = detachCommands().length;
      await c.close();
      client = null;
      expect(detachCommands().skip(before), [
        _command(CanonEosOperation.setRemoteMode, const [
          CanonEosMode.remoteModeOn,
        ]),
      ]);
    });

    test('has no shutter when a pair is incomplete or absent', () async {
      final c = await start(
        _info('Canon Inc.', 0x0B, _base([CanonEosOperation.remoteReleaseOn])),
      );
      expect(c.shutter, isNull);
    });

    test(
      'a press and release both refused may leave the button held',
      () async {
        final c = await start(releaseCamera());
        camera.device.shutterFailureCode = PtpResponseCode.generalError;
        await expectLater(
          c.shutter!.capture(),
          throwsA(
            isA<ShutterHeldException>().having(
              (e) => e.cause,
              'cause',
              isA<PtpResponseException>().having(
                (e) => e.responseCode,
                'code',
                PtpResponseCode.generalError,
              ),
            ),
          ),
        );
        expect(shutterCommands(), [
          _command(CanonEosOperation.remoteReleaseOn, const [3]),
          _command(CanonEosOperation.remoteReleaseOff, const [3]),
          _command(CanonEosOperation.remoteReleaseOff, const [3]),
        ]);
      },
    );

    test(
      'a photo whose release is refused may leave the button held',
      () async {
        final c = await start(releaseCamera());
        camera.device.remoteReleaseOffFailures = 2;
        await expectLater(
          c.shutter!.capture(),
          throwsA(isA<ShutterHeldException>()),
        );
        // The release BULB would send lets go of it.
        await c.shutter!.bulbEnd();
        expect(shutterCommands(), [
          _command(CanonEosOperation.remoteReleaseOn, const [3]),
          for (var i = 0; i < 3; i++)
            _command(CanonEosOperation.remoteReleaseOff, const [3]),
        ]);
      },
    );

    test('a failed BULB press is released too', () async {
      final c = await start(releaseCamera());
      camera.device.remoteReleaseOnBusyResponses = 5;
      await expectLater(
        c.shutter!.bulbStart(),
        throwsA(isA<PtpResponseException>()),
      );
      expect(
        shutterCommands().last,
        _command(CanonEosOperation.remoteReleaseOff, const [3]),
      );
    });

    test('says whether it can take a photo', () async {
      final c = await start(releaseCamera());
      expect(c.shutter!.supportsPhoto, isTrue);
    });
  });

  for (final (name, manufacturer, extension) in [
    ('Nikon', 'Nikon Corporation', 0x0A),
    ('generic PTP', 'Sony', 0x11),
  ]) {
    group(name, () {
      Future<PtpIpCameraClient> startWith(List<int> extra) =>
          start(_info(manufacturer, extension, _base(extra)));
      final capture = _command(PtpOperation.initiateCapture, const [0, 0]);

      test(
        'capture sends InitiateCapture with default storage and format',
        () async {
          final c = await startWith([
            PtpOperation.initiateCapture,
            NikonOperation.getEvent,
          ]);
          expect(c.shutter!.supportsBulb, isFalse);
          expect(c.shutter!.supportsPhoto, isTrue);
          await c.shutter!.capture();
          expect(shutterCommands(), [
            _command(PtpOperation.initiateCapture, const [0, 0]),
          ]);
        },
      );

      test('has no shutter without InitiateCapture', () async {
        final c = await startWith(const []);
        expect(c.shutter, isNull);
      });

      test('retries DeviceBusy and then succeeds', () async {
        final c = await startWith([PtpOperation.initiateCapture]);
        camera.device.initiateCaptureBusyResponses = 2;
        await c.shutter!.capture();
        expect(shutterCommands(), List.filled(3, capture));
      });

      test('gives up after three busy answers', () async {
        final c = await startWith([PtpOperation.initiateCapture]);
        camera.device.initiateCaptureBusyResponses = 5;
        await expectLater(
          c.shutter!.capture(),
          throwsA(
            isA<PtpResponseException>().having(
              (e) => e.responseCode,
              'code',
              PtpResponseCode.deviceBusy,
            ),
          ),
        );
        expect(shutterCommands(), List.filled(3, capture));
      });

      test('other failures are not retried', () async {
        final c = await startWith([PtpOperation.initiateCapture]);
        camera.device.shutterFailureCode = PtpResponseCode.generalError;
        await expectLater(
          c.shutter!.capture(),
          throwsA(isA<PtpResponseException>()),
        );
        expect(shutterCommands(), [capture]);
      });

      test('BULB is unsupported', () async {
        final c = await startWith([PtpOperation.initiateCapture]);
        await expectLater(c.shutter!.bulbStart(), throwsUnsupportedError);
        await expectLater(c.shutter!.bulbEnd(), throwsUnsupportedError);
        expect(shutterCommands(), isEmpty);
      });
    });
  }
}
