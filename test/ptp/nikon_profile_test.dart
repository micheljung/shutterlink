import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptp/camera_models.dart';
import 'package:shutterlink/ptp/nikon/nikon_constants.dart';
import 'package:shutterlink/ptp/nikon/nikon_events.dart';
import 'package:shutterlink/ptp/nikon/nikon_profile.dart';
import 'package:shutterlink/ptpip/ptpip.dart';

import '../ptpip/fake_camera.dart';

const _formatUndefined = 0x3000;
const _rootStorage = fakeStorageId;

PtpDeviceInfo _nikon({
  List<int> extraOperations = const [NikonOperation.getEvent],
}) => PtpDeviceInfo(
  standardVersion: 100,
  vendorExtensionId: 0x0A,
  vendorExtensionVersion: 100,
  vendorExtensionDesc: 'nikon.com: 1.0',
  functionalMode: 0,
  operationsSupported: [
    ...FakePtpDevice.defaultOperations.where(
      (op) => op != CanonEosOperation.getEvent,
    ),
    ...extraOperations,
  ],
  eventsSupported: const [],
  devicePropertiesSupported: const [],
  captureFormats: const [],
  imageFormats: const [PtpObjectFormat.exifJpeg, _formatUndefined],
  manufacturer: 'Nikon Corporation',
  model: 'Z 6',
  deviceVersion: '1.0',
  serialNumber: '42',
);

FakeObject _file(int handle, int format, String name) => FakeObject(
  handle: handle,
  format: format,
  filename: name,
  parent: FakeCamera.folderHandle,
  content: Uint8List(8),
);

List<FakeObject> _card(List<FakeObject> files) => [
  FakeObject(
    handle: FakeCamera.dcimHandle,
    format: PtpObjectFormat.association,
    filename: 'DCIM',
  ),
  FakeObject(
    handle: FakeCamera.folderHandle,
    format: PtpObjectFormat.association,
    filename: '100NCZ_6',
    parent: FakeCamera.dcimHandle,
  ),
  ...files,
];

Uint8List _events(List<(int, int)> records) {
  final data = ByteData(2 + records.length * 6)
    ..setUint16(0, records.length, Endian.little);
  for (var i = 0; i < records.length; i++) {
    data
      ..setUint16(2 + i * 6, records[i].$1, Endian.little)
      ..setUint32(4 + i * 6, records[i].$2, Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  late FakeCamera camera;
  PtpIpCameraClient? client;

  Future<PtpIpCameraClient> start(FakeCamera fake) async {
    camera = fake;
    await camera.start();
    return client = await connectTo(camera);
  }

  tearDown(() async {
    await client?.close();
    client = null;
    await camera.stop();
  });

  group('Nikon profile', () {
    test('is chosen for a Nikon and claims the Nikon USB vendor', () async {
      final c = await start(FakeCamera(deviceInfo: _nikon()));
      expect(c.profileId, 'nikon');
      expect(const NikonProfile().usbVendorIds, {0x04B0});
      expect(defaultProfileRegistry.claimsUsbVendor(0x04B0), isTrue);
    });

    test('lists JPEG and NEF, and hides other files', () async {
      final c = await start(
        FakeCamera(
          deviceInfo: _nikon(),
          objects: _card([
            _file(0x21, PtpObjectFormat.exifJpeg, 'DSC_0001.JPG'),
            _file(0x22, _formatUndefined, 'DSC_0001.NEF'),
            _file(0x23, _formatUndefined, 'DSC_0002.nrw'),
            _file(0x24, _formatUndefined, 'DSC_0003.MOV'),
            _file(0x25, _formatUndefined, 'NIKON001.DSC'),
          ]),
        ),
      );
      final photos = await c.listPhotos();
      expect(
        {for (final p in photos) p.filename: p.kind},
        {
          'DSC_0001.JPG': CameraObjectKind.jpeg,
          'DSC_0001.NEF': CameraObjectKind.raw,
          'DSC_0002.nrw': CameraObjectKind.raw,
        },
      );
    });

    test('announces new shots and card changes', () async {
      final c = await start(FakeCamera(deviceInfo: _nikon()));
      final added = <int>[];
      var changes = 0;
      c.addedObjects.listen(added.add);
      c.storageChanged.listen((_) => changes++);
      camera.device.nikonEventQueue.addAll([
        _events([
          (NikonEvent.objectAdded, 0x30),
          (0xC101, 0x99),
          (NikonEvent.objectRemoved, 0x21),
          (NikonEvent.storageInfoChanged, _rootStorage),
        ]),
      ]);
      await Future<void>.delayed(testPollInterval * 4);
      expect(added, [0x30]);
      expect(changes, 1);
    });

    test('keeps polling after a truncated event response', () async {
      final c = await start(FakeCamera(deviceInfo: _nikon()));
      final added = <int>[];
      c.addedObjects.listen(added.add);
      final bad = _events([(NikonEvent.objectAdded, 0x30)])
        ..buffer.asByteData().setUint16(0, 3, Endian.little);
      camera.device.nikonEventQueue.addAll([
        bad,
        _events([(NikonEvent.objectAdded, 0x31)]),
      ]);
      await Future<void>.delayed(testPollInterval * 5);
      expect(added, [0x30, 0x31]);
    });

    test('never polls a body without the GetEvent operation', () async {
      await start(FakeCamera(deviceInfo: _nikon(extraOperations: const [])));
      await Future<void>.delayed(testPollInterval * 3);
      expect(camera.receivedOpcodes, isNot(contains(NikonOperation.getEvent)));
    });

    test('stops polling when the client closes', () async {
      final c = await start(FakeCamera(deviceInfo: _nikon()));
      await Future<void>.delayed(testPollInterval * 3);
      await c.close();
      final polls = camera.receivedOpcodes
          .where((op) => op == NikonOperation.getEvent)
          .length;
      await Future<void>.delayed(testPollInterval * 4);
      expect(polls, greaterThan(0));
      expect(
        camera.receivedOpcodes.where((op) => op == NikonOperation.getEvent),
        hasLength(polls),
      );
    });

    test('never sends a Canon operation', () async {
      final c = await start(FakeCamera(deviceInfo: _nikon()));
      await c.listPhotos();
      await c.close();
      expect(
        camera.receivedOpcodes.toSet().intersection({
          CanonEosOperation.setRemoteMode,
          CanonEosOperation.setEventMode,
          CanonEosOperation.getEvent,
        }),
        isEmpty,
      );
    });
  });

  group('Canon RAW formats', () {
    test('lists CR2, CRW and CR3, also when named but not typed', () async {
      final c = await start(
        FakeCamera(
          objects: _card([
            _file(0x21, CanonObjectFormat.cr2, 'IMG_0001.CR2'),
            _file(0x22, CanonObjectFormat.crw, 'IMG_0002.CRW'),
            _file(0x23, CanonObjectFormat.cr3, 'IMG_0003.CR3'),
            _file(0x24, _formatUndefined, 'IMG_0004.cr2'),
            _file(0x25, _formatUndefined, 'IMG_0005.THM'),
          ]),
        ),
      );
      expect(
        {for (final p in await c.listPhotos()) p.filename: p.kind},
        {
          'IMG_0001.CR2': CameraObjectKind.raw,
          'IMG_0002.CRW': CameraObjectKind.raw,
          'IMG_0003.CR3': CameraObjectKind.raw,
          'IMG_0004.cr2': CameraObjectKind.raw,
        },
      );
    });
  });

  group('parseNikonEvents', () {
    test('an empty response has no events', () {
      expect(parseNikonEvents(Uint8List(0)), isEmpty);
      expect(parseNikonEvents(_events(const [])), isEmpty);
    });

    test('a response shorter than its count keeps the whole records', () {
      final truncated = _events([
        (NikonEvent.objectAdded, 1),
        (NikonEvent.objectAdded, 2),
      ])..buffer.asByteData().setUint16(0, 3, Endian.little);
      expect(parseNikonEvents(truncated), const [
        NikonObjectAdded(1),
        NikonObjectAdded(2),
      ]);
      expect(parseNikonEvents(Uint8List.sublistView(truncated, 0, 10)), const [
        NikonObjectAdded(1),
      ]);
    });

    test('store changes collapse to one kind of event', () {
      expect(
        parseNikonEvents(
          _events([(NikonEvent.storeAdded, 1), (NikonEvent.storeRemoved, 1)]),
        ),
        const [NikonStorageChanged(), NikonStorageChanged()],
      );
    });
  });

  group('supported camera models', () {
    final doc = File('${Directory.current.path}/docs/supported-cameras.md')
        .readAsStringSync();

    test('every model is listed in the docs', () {
      for (final model in supportedCameraModels) {
        expect(doc, contains('| ${model.name} | ${model.year} |'));
      }
    });

    test('names are unique within a brand', () {
      final keys = supportedCameraModels.map((m) => (m.brand, m.name));
      expect(keys.toSet().length, keys.length);
    });

    test('every body was announced within the last 20 years', () {
      for (final model in supportedCameraModels) {
        expect(model.year, greaterThanOrEqualTo(2007));
      }
    });

    test('both brands and body types are covered', () {
      for (final brand in CameraBrand.values) {
        for (final body in CameraBodyType.values) {
          expect(
            supportedCameraModels.any(
              (m) => m.brand == brand && m.body == body,
            ),
            isTrue,
          );
        }
      }
    });
  });
}
