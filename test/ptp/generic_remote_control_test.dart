import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptp/camera_client.dart';
import 'package:shutterlink/ptp/camera_profile.dart';
import 'package:shutterlink/ptp/dataset.dart';
import 'package:shutterlink/ptp/generic_ptp_profile.dart';
import 'package:shutterlink/ptp/generic_remote_control.dart';
import 'package:shutterlink/ptp/profile_registry.dart';
import 'package:shutterlink/ptp/ptp_camera_client.dart';
import 'package:shutterlink/ptp/ptp_constants.dart';
import 'package:shutterlink/ptp/ptp_session.dart';
import 'package:shutterlink/ptp/ptp_transport.dart';
import 'package:shutterlink/ptp/remote_control.dart';
import 'package:shutterlink/usb/usb_camera_client.dart';
import 'package:shutterlink/usb/usb_pipe.dart';

import '../fakes/fake_ptp_device.dart';
import '../fakes/fake_usb_pipe.dart';
import '../ptpip/fake_camera.dart' show testResponseTimeout;

const _fastRetry = RetryPolicy(attempts: 3, delay: Duration(milliseconds: 1));
const _f56 = 560;
const _f8 = 800;
const _iso100 = 100;
const _iso200 = 200;
const _deadline = Duration(seconds: 5);
const _stringDataType = 0xFFFF;

const _operations = [
  PtpOperation.getDeviceInfo,
  PtpOperation.openSession,
  PtpOperation.getStorageIds,
  PtpOperation.getObjectHandles,
  PtpOperation.getObjectInfo,
  PtpOperation.initiateCapture,
  PtpOperation.getDevicePropDesc,
  PtpOperation.getDevicePropValue,
  PtpOperation.setDevicePropValue,
];

const _properties = [
  PtpDeviceProperty.fNumber,
  PtpDeviceProperty.exposureIndex,
  PtpDeviceProperty.exposureTime,
  PtpDeviceProperty.whiteBalance,
  PtpDeviceProperty.dateTime,
];

PtpDeviceInfo _info({
  List<int> operations = _operations,
  List<int> properties = _properties,
}) => PtpDeviceInfo(
  standardVersion: 100,
  vendorExtensionId: 0x11,
  vendorExtensionVersion: 100,
  vendorExtensionDesc: '',
  functionalMode: 0,
  operationsSupported: operations,
  eventsSupported: const [],
  devicePropertiesSupported: properties,
  captureFormats: const [],
  imageFormats: const [PtpObjectFormat.exifJpeg],
  manufacturer: 'Sony',
  model: 'ILCE-7M3',
  deviceVersion: '1.0',
  serialNumber: '42',
);

const _descs = [
  PtpDevicePropDesc(
    property: PtpDeviceProperty.fNumber,
    dataType: PtpDataType.uint16,
    writable: true,
    factoryDefault: _f56,
    current: _f56,
    form: PtpPropForm.enumeration,
    values: [_f56, _f8, 1100],
  ),
  PtpDevicePropDesc(
    property: PtpDeviceProperty.exposureIndex,
    dataType: PtpDataType.uint16,
    writable: true,
    factoryDefault: _iso100,
    current: _iso100,
    form: PtpPropForm.range,
    range: (min: _iso100, max: 400, step: _iso100),
  ),
  PtpDevicePropDesc(
    property: PtpDeviceProperty.exposureTime,
    dataType: PtpDataType.uint32,
    writable: false,
    factoryDefault: 40,
    current: 40,
    form: PtpPropForm.enumeration,
    values: [40, 80],
  ),
  PtpDevicePropDesc(
    property: PtpDeviceProperty.whiteBalance,
    dataType: PtpDataType.uint16,
    writable: true,
    factoryDefault: 2,
    current: 2,
  ),
];

FakePtpDevice _device({
  List<int> operations = _operations,
  List<int> properties = _properties,
}) => FakePtpDevice(
  deviceInfo: _info(operations: operations, properties: properties),
)..devicePropertyDescs.addAll({for (final d in _descs) d.property: d});

Future<PtpCameraClient> _connect(FakePtpDevice device) async {
  final client = await connectUsb(
    BulkLink(FakeUsbPipe(device)),
    registry: const ProfileRegistry([
      GenericPtpProfile(shutterBusyRetry: _fastRetry),
    ]),
    responseTimeout: testResponseTimeout,
  );
  addTearDown(client.close);
  return client;
}

int _count(FakePtpDevice device, int opcode) =>
    device.receivedOpcodes.where((op) => op == opcode).length;

Uint8List _u16(int value) => (PtpDataWriter()..u16(value)).toBytes();

/// Answers OK to everything but GetDevicePropDesc, which throws a
/// [StateError], or with [stall] never answers until the link is dropped.
class _DescFailingTransport implements PtpTransport {
  _DescFailingTransport({this.stall = false});

  final bool stall;
  final _disconnected = Completer<void>();
  Object? _cause;

  @override
  Future<PtpTransactionResult> transact(
    int opcode,
    List<int> params,
    int transactionId, {
    Uint8List? dataOut,
  }) async {
    if (opcode == PtpOperation.getDevicePropDesc) {
      if (!stall) {
        throw StateError('broken');
      }
      await _disconnected.future;
      throw CameraDisconnectedException(_cause);
    }
    return PtpTransactionResult(
      code: PtpResponseCode.ok,
      params: const [],
      data: Uint8List(0),
    );
  }

  @override
  Stream<PtpEvent> get events => const Stream.empty();

  @override
  Future<void> get disconnected => _disconnected.future;

  @override
  bool get isConnected => !_disconnected.isCompleted;

  @override
  Object? get disconnectCause => _cause;

  @override
  set onActivity(void Function()? callback) {}

  @override
  set onTransferTiming(
    void Function(int transactionId, Duration channelOverhead)? callback,
  ) {}

  @override
  Duration? get minimumResponseTimeout => null;

  @override
  void abort(Object cause) {
    _cause = cause;
    close();
  }

  @override
  void close() {
    if (!_disconnected.isCompleted) {
      _disconnected.complete();
    }
  }
}

void main() {
  group('attach with failing descriptions', () {
    test('an unexpected failure leaves the settings out', () async {
      final session = PtpSession(
        _DescFailingTransport(),
        responseTimeout: testResponseTimeout,
      );

      final remote = await GenericRemoteControl.attach(session, _info(), null);

      expect(remote, isNotNull);
      expect(remote!.settings, isEmpty);
    });

    test('a camera that stops answering fails the attach', () async {
      final session = PtpSession(
        _DescFailingTransport(stall: true),
        responseTimeout: const Duration(milliseconds: 50),
      );

      await expectLater(
        GenericRemoteControl.attach(session, _info(), null),
        throwsA(isA<CameraDisconnectedException>()),
      );
    });
  });

  test('offers trigger and settings, never live view, AF or zoom', () async {
    final remote = (await _connect(_device())).remoteControl!;

    expect(remote.canTrigger, isTrue);
    expect(remote.liveView, isNull);
    expect(remote.canTouchAf, isFalse);
    expect(remote.zoomLevels, isEmpty);
    expect(await remote.captureStarted.isEmpty, isTrue);
    expect(await remote.captureEnded.isEmpty, isTrue);
    await expectLater(
      remote.focusAt(NormalizedPoint.center),
      throwsUnsupportedError,
    );
    await expectLater(
      remote.zoom(1, NormalizedPoint.center),
      throwsUnsupportedError,
    );
  });

  test(
    'no remote control without InitiateCapture or SetDevicePropValue',
    () async {
      final client = await _connect(
        _device(
          operations: const [
            PtpOperation.getDeviceInfo,
            PtpOperation.openSession,
            PtpOperation.getDevicePropDesc,
          ],
        ),
      );
      expect(client.remoteControl, isNull);
    },
  );

  test('without GetDevicePropDesc only the trigger is offered', () async {
    final remote = (await _connect(
      _device(
        operations: const [
          PtpOperation.getDeviceInfo,
          PtpOperation.openSession,
          PtpOperation.initiateCapture,
        ],
      ),
    )).remoteControl!;

    expect(remote.settings, isEmpty);
    expect(remote.canTrigger, isTrue);
  });

  test('the listed standard settings are complete after attach', () async {
    final remote = (await _connect(_device())).remoteControl!;

    expect(remote.settings, [
      RemoteSetting.shutterSpeed,
      RemoteSetting.aperture,
      RemoteSetting.iso,
      RemoteSetting.whiteBalance,
    ]);
    expect(
      remote.current(RemoteSetting.aperture),
      const RemoteSettingState(
        setting: RemoteSetting.aperture,
        value: RemoteSettingValue(_f56, 'f/5.6'),
        allowed: [
          RemoteSettingValue(_f56, 'f/5.6'),
          RemoteSettingValue(_f8, 'f/8.0'),
          RemoteSettingValue(1100, 'f/11'),
        ],
        locked: false,
      ),
    );
    expect(remote.current(RemoteSetting.iso)!.allowed.map((v) => v.raw), [
      100,
      200,
      300,
      400,
    ]);
    final tv = remote.current(RemoteSetting.shutterSpeed)!;
    expect(tv.value.label, '1/250');
    expect(tv.locked, isTrue, reason: 'get-only');
    final wb = remote.current(RemoteSetting.whiteBalance)!;
    expect(wb.value.label, 'Auto');
    expect(wb.locked, isTrue, reason: 'no allowed values');
    expect(remote.current(RemoteSetting.driveMode), isNull);
  });

  test(
    'a property the camera refuses or cannot describe is left out',
    () async {
      final device = _device(
        properties: [..._properties, PtpDeviceProperty.focusMode],
      );
      device.devicePropertyDescs.remove(PtpDeviceProperty.whiteBalance);
      device.rawDevicePropertyDescs[PtpDeviceProperty.focusMode] =
          (PtpDataWriter()
                ..u16(PtpDeviceProperty.focusMode)
                ..u16(_stringDataType)
                ..u8(1))
              .toBytes();
      final remote = (await _connect(device)).remoteControl!;

      expect(remote.settings, [
        RemoteSetting.shutterSpeed,
        RemoteSetting.aperture,
        RemoteSetting.iso,
      ]);
    },
  );

  group('set', () {
    test('sends SetDevicePropValue and reads the setting back', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;
      final change = remote.settingChanges.first.timeout(_deadline);

      await remote.set(RemoteSetting.iso, _iso200);

      expect(
        device.devicePropertyValues[PtpDeviceProperty.exposureIndex],
        _u16(_iso200),
      );
      expect((await change).value, const RemoteSettingValue(_iso200, '200'));
      expect(remote.current(RemoteSetting.iso)!.value.raw, _iso200);
    });

    test('asks a busy camera again, then gives up', () async {
      final device = _device()..setDevicePropValueBusyResponses = 2;
      final remote = (await _connect(device)).remoteControl!;

      await remote.set(RemoteSetting.aperture, _f8);
      expect(_count(device, PtpOperation.setDevicePropValue), 3);

      device.setDevicePropValueBusyResponses = 5;
      await expectLater(
        remote.set(RemoteSetting.aperture, _f56),
        throwsA(isA<PtpResponseException>()),
      );
    });

    test('refuses a locked setting and a value not allowed', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;

      await expectLater(
        remote.set(RemoteSetting.shutterSpeed, 80),
        throwsStateError,
      );
      await expectLater(
        remote.set(RemoteSetting.driveMode, 1),
        throwsStateError,
      );
      await expectLater(
        remote.set(RemoteSetting.iso, 150),
        throwsArgumentError,
      );
      expect(_count(device, PtpOperation.setDevicePropValue), 0);
    });

    test('every setting is locked without SetDevicePropValue', () async {
      final remote = (await _connect(
        _device(
          operations: _operations
              .where((op) => op != PtpOperation.setDevicePropValue)
              .toList(),
        ),
      )).remoteControl!;

      expect(remote.current(RemoteSetting.aperture)!.locked, isTrue);
    });
  });

  test('settingChanges ends when the client closes', () async {
    final client = await _connect(_device());
    final ended = client.remoteControl!.settingChanges.drain<void>();

    await client.close();

    await ended.timeout(_deadline);
  });

  test('settingChanges ends when the camera is lost, never opened', () async {
    final device = _device();
    final pipe = FakeUsbPipe(device);
    final client = await connectUsb(
      BulkLink(pipe),
      registry: const ProfileRegistry([GenericPtpProfile()]),
      responseTimeout: testResponseTimeout,
    );
    addTearDown(client.close);
    final remote = client.remoteControl!;
    final ended = remote.settingChanges.drain<void>();

    pipe.unplug();

    await ended.timeout(_deadline);
    await remote.open();
    await Future<void>.delayed(GenericRemoteControl.defaultPollInterval * 2);
    expect(_count(device, PtpOperation.getDevicePropDesc), 4);
  });

  group('polling', () {
    test('a body change shows within one poll while open', () {
      fakeAsync((async) {
        final device = _device();
        late PtpCameraClient client;
        _connect(device).then((c) => client = c);
        async.elapse(testResponseTimeout);
        final remote = client.remoteControl!;
        final changes = <RemoteSettingState>[];
        remote.settingChanges.listen(changes.add);

        device.devicePropertyValues[PtpDeviceProperty.fNumber] = _u16(_f8);
        async.elapse(GenericRemoteControl.defaultPollInterval * 3);
        expect(changes, isEmpty, reason: 'nothing is polled while closed');

        remote
          ..open()
          ..open();
        async.elapse(GenericRemoteControl.defaultPollInterval);
        expect(changes.map((s) => s.value.raw), [_f8]);

        remote.close();
        final reads = _count(device, PtpOperation.getDevicePropDesc);
        async.elapse(GenericRemoteControl.defaultPollInterval * 3);
        expect(_count(device, PtpOperation.getDevicePropDesc), reads);
        client.close();
        async.elapse(_deadline);
      });
    });

    test('polling stops when the camera is gone', () async {
      final device = _device();
      final pipe = FakeUsbPipe(device);
      final client = await connectUsb(
        BulkLink(pipe),
        registry: const ProfileRegistry([GenericPtpProfile()]),
        responseTimeout: testResponseTimeout,
      );
      addTearDown(client.close);
      await client.remoteControl!.open();
      pipe.unplug();
      await client.disconnected;
      await Future<void>.delayed(GenericRemoteControl.defaultPollInterval * 2);

      final reads = _count(device, PtpOperation.getDevicePropDesc);
      await Future<void>.delayed(GenericRemoteControl.defaultPollInterval * 2);
      expect(_count(device, PtpOperation.getDevicePropDesc), reads);
    });
  });

  group('trigger', () {
    test('fires InitiateCapture', () async {
      final device = _device();
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.fired);
      expect(_count(device, PtpOperation.initiateCapture), 1);
    });

    test('reports a camera that stays busy', () async {
      final device = _device()..initiateCaptureBusyResponses = 10;
      final remote = (await _connect(device)).remoteControl!;

      expect(await remote.trigger(), TriggerResult.busy);
    });

    test('rethrows any other refusal', () async {
      final device = _device()
        ..shutterFailureCode = PtpResponseCode.generalError;
      final remote = (await _connect(device)).remoteControl!;

      await expectLater(remote.trigger(), throwsA(isA<PtpResponseException>()));
    });

    test('settings only: no trigger', () async {
      final remote = (await _connect(
        _device(
          operations: _operations
              .where((op) => op != PtpOperation.initiateCapture)
              .toList(),
        ),
      )).remoteControl!;

      expect(remote.canTrigger, isFalse);
      await expectLater(remote.trigger(), throwsUnsupportedError);
    });
  });

  group('labels', () {
    Future<String> label(
      int property,
      int dataType,
      int value, {
      RemoteSetting? setting,
    }) async {
      final device = _device(properties: [property])
        ..devicePropertyDescs[property] = PtpDevicePropDesc(
          property: property,
          dataType: dataType,
          writable: true,
          factoryDefault: value,
          current: value,
        );
      final remote = (await _connect(device)).remoteControl!;
      return remote.current(remote.settings.single)!.value.label;
    }

    test('show standard units, unknown codes in hex', () async {
      const u16 = PtpDataType.uint16;
      const exposureTime = PtpDeviceProperty.exposureTime;
      const bias = PtpDeviceProperty.exposureBiasCompensation;
      expect(await label(exposureTime, PtpDataType.uint32, 20000), '2"');
      expect(await label(exposureTime, PtpDataType.uint32, 13000), '1.3"');
      expect(await label(exposureTime, PtpDataType.uint32, 0), '0x0');
      expect(await label(bias, PtpDataType.int16, -1333), '-1.3');
      expect(await label(bias, PtpDataType.int16, 700), '+0.7');
      expect(await label(bias, PtpDataType.int16, 0), '0');
      expect(await label(PtpDeviceProperty.exposureIndex, u16, 6400), '6400');
      expect(
        await label(PtpDeviceProperty.whiteBalance, u16, 0x8001),
        '0x8001',
      );
      expect(await label(PtpDeviceProperty.focusMode, u16, 2), 'Auto');
      expect(await label(PtpDeviceProperty.focusMode, u16, 9), '0x9');
      expect(await label(PtpDeviceProperty.stillCaptureMode, u16, 2), 'Burst');
      expect(await label(PtpDeviceProperty.stillCaptureMode, u16, 9), '0x9');
    });
  });

  test(
    'a wide range is offered as at most 256 values, the ends kept',
    () async {
      final device = _device(properties: [PtpDeviceProperty.exposureIndex])
        ..devicePropertyDescs[PtpDeviceProperty.exposureIndex] =
            const PtpDevicePropDesc(
              property: PtpDeviceProperty.exposureIndex,
              dataType: PtpDataType.uint16,
              writable: true,
              factoryDefault: 100,
              current: 100,
              form: PtpPropForm.range,
              range: (min: 100, max: 1100, step: 1),
            );
      final remote = (await _connect(device)).remoteControl!;
      final allowed = remote.current(RemoteSetting.iso)!.allowed;

      expect(allowed.length, lessThanOrEqualTo(257));
      expect(allowed.first.raw, 100);
      expect(allowed.last.raw, 1100);
    },
  );

  test('a range without a step offers only its minimum', () async {
    final device = _device(properties: [PtpDeviceProperty.exposureIndex])
      ..devicePropertyDescs[PtpDeviceProperty.exposureIndex] =
          const PtpDevicePropDesc(
            property: PtpDeviceProperty.exposureIndex,
            dataType: PtpDataType.uint16,
            writable: true,
            factoryDefault: 100,
            current: 100,
            form: PtpPropForm.range,
            range: (min: 100, max: 400, step: 0),
          );
    final remote = (await _connect(device)).remoteControl!;

    expect(remote.current(RemoteSetting.iso)!.locked, isTrue);
  });

  group('PtpDevicePropDesc', () {
    test('round-trips every integer type', () {
      for (final (type, value) in [
        (PtpDataType.int8, -3),
        (PtpDataType.uint8, 200),
        (PtpDataType.int16, -1333),
        (PtpDataType.uint16, 60000),
        (PtpDataType.int32, -70000),
        (PtpDataType.uint32, 0xFFFFFFF0),
        (PtpDataType.int64, -5),
        (PtpDataType.uint64, 1 << 40),
      ]) {
        final desc = PtpDevicePropDesc.parse(
          PtpDevicePropDesc(
            property: 0x5010,
            dataType: type,
            writable: false,
            factoryDefault: value,
            current: value,
            form: PtpPropForm.enumeration,
            values: [value, 0],
          ).encode(),
        );
        expect(desc.current, value, reason: 'type $type');
        expect(desc.factoryDefault, value);
        expect(desc.values, [value, 0]);
        expect(desc.writable, isFalse);
      }
    });

    test('reads a range and a description without a form byte', () {
      final range = PtpDevicePropDesc.parse(
        const PtpDevicePropDesc(
          property: 0x500F,
          dataType: PtpDataType.uint16,
          writable: true,
          factoryDefault: 100,
          current: 200,
          form: PtpPropForm.range,
          range: (min: 100, max: 800, step: 100),
        ).encode(),
      );
      expect(range.form, PtpPropForm.range);
      expect(range.range, (min: 100, max: 800, step: 100));

      final bare =
          (PtpDataWriter()
                ..u16(0x5005)
                ..u16(PtpDataType.uint16)
                ..u8(1)
                ..u16(2)
                ..u16(4))
              .toBytes();
      final parsed = PtpDevicePropDesc.parse(bare);
      expect(parsed.form, PtpPropForm.none);
      expect(parsed.current, 4);
    });

    test('rejects a type that is not an integer', () {
      final string =
          (PtpDataWriter()
                ..u16(0x5005)
                ..u16(0xFFFF)
                ..u8(1))
              .toBytes();
      expect(() => PtpDevicePropDesc.parse(string), throwsFormatException);
      expect(
        () => PtpDataWriter().value(_stringDataType, 1),
        throwsArgumentError,
      );
    });
  });
}
