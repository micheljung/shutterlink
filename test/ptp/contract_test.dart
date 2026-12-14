import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptpip/ptpip.dart';
import 'package:shutterlink/usb/usb_bulk_transport.dart';

import '../fakes/fake_profile.dart';
import '../fakes/fake_usb_pipe.dart';
import '../ptpip/fake_camera.dart';
import 'camera_client_contract.dart';

final _fakeInfo = PtpDeviceInfo(
  standardVersion: 100,
  vendorExtensionId: 0,
  vendorExtensionVersion: 0,
  vendorExtensionDesc: '',
  functionalMode: 0,
  operationsSupported: FakeCamera.defaultOperations,
  eventsSupported: const [],
  devicePropertiesSupported: const [],
  captureFormats: const [],
  imageFormats: const [PtpObjectFormat.exifJpeg],
  manufacturer: 'Fake',
  model: 'Fake One',
  deviceVersion: '1',
  serialNumber: '1',
);

Future<(PtpCameraClient, FakeCamera)> _openOverPtpIp(
  FakeProfile profile,
) async {
  final camera = FakeCamera(deviceInfo: _fakeInfo);
  await camera.start();
  addTearDown(camera.stop);
  final connection = await PtpIpConnection.open(
    host: InternetAddress.loopbackIPv4.address,
    port: camera.port,
    identity: pairedIdentity,
  );
  final client = await PtpCameraClient.open(
    PtpIpTransport(connection),
    registry: ProfileRegistry([profile]),
    responseTimeout: testResponseTimeout,
  );
  return (client, camera);
}

void main() {
  cameraClientContract('PTP/IP', () async {
    final (client, camera) = await _openOverPtpIp(FakeProfile());
    return (client, camera.device);
  });

  cameraClientContract('USB bulk', () async {
    final device = FakePtpDevice(deviceInfo: _fakeInfo);
    // 16 KiB reads put container boundaries inside reads.
    final transport = await UsbBulkTransport.open(
      FakeUsbPipe(device, maxTransfer: 16384),
    );
    final client = await PtpCameraClient.open(
      transport,
      registry: ProfileRegistry([FakeProfile()]),
      responseTimeout: testResponseTimeout,
    );
    return (client, device);
  });

  test('profile events reach the client', () async {
    final profile = FakeProfile();
    final (client, _) = await _openOverPtpIp(profile);
    addTearDown(client.close);
    final added = client.addedObjects.first;
    final changed = client.storageChanged.first;

    profile.events
      ..add(const ObjectAdded(FakeCamera.jpegHandle))
      ..add(const StorageChanged());

    expect(await added, FakeCamera.jpegHandle);
    await changed;
  });

  group('folder info cache', () {
    const otherStorage = 0x00030001;
    const newFolderHandle = 0x12;
    const newShotHandle = 0x40;
    late FakePtpDevice device;
    late FakeProfile profile;

    Future<PtpCameraClient> open({
      FolderInfoCachePolicy policy = defaultFolderInfoCachePolicy,
    }) async {
      device = FakePtpDevice(deviceInfo: _fakeInfo);
      profile = FakeProfile();
      final client = await PtpCameraClient.open(
        await UsbBulkTransport.open(FakeUsbPipe(device)),
        registry: ProfileRegistry([profile]),
        responseTimeout: testResponseTimeout,
        folderInfoCachePolicy: policy,
      );
      addTearDown(client.close);
      return client;
    }

    /// The GetObjectInfo calls [diff] makes.
    Future<int> infosFor(Future<Object?> Function() diff) async {
      device.receivedOpcodes.clear();
      await diff();
      return device.receivedOpcodes
          .where((op) => op == PtpOperation.getObjectInfo)
          .length;
    }

    // Root holds DCIM and ROOT.JPG, DCIM holds 100CANON.
    const coldInfos = 3;

    FakeObject folder(int handle, String name, {int? storageId}) => FakeObject(
      handle: handle,
      format: PtpObjectFormat.association,
      filename: name,
      parent: FakePtpDevice.dcimHandle,
      storageId: storageId ?? fakeStorageId,
    );

    FakeObject shot(int handle, int parent, {int? storageId}) => FakeObject(
      handle: handle,
      format: PtpObjectFormat.exifJpeg,
      filename: 'IMG_${handle.toRadixString(16)}.JPG',
      parent: parent,
      storageId: storageId ?? fakeStorageId,
    );

    test('a warm diff reads no info of a known folder', () async {
      final client = await open();
      final cold = await client.newestFolderHandles();

      expect(await infosFor(client.newestFolderHandles), 0);
      expect(
        device.receivedOpcodes.where((op) => op != PtpOperation.getObjectInfo),
        hasLength(4),
        reason: 'GetStorageIds and three GetObjectHandles',
      );
      expect(await client.newestFolderHandles(), cold);
    });

    test('a new folder is fetched once and becomes the newest', () async {
      final client = await open();
      await client.newestFolderHandles();
      device.objects.addAll([
        folder(newFolderHandle, '101CANON'),
        shot(newShotHandle, newFolderHandle),
      ]);

      expect(await infosFor(client.newestFolderHandles), 1);
      expect(await client.newestFolderHandles(), [newShotHandle]);
    });

    test('a storage change clears the cache', () async {
      final client = await open();
      await client.newestFolderHandles();
      final changed = client.storageChanged.first;
      profile.events.add(const StorageChanged());
      await changed;

      expect(await infosFor(client.newestFolderHandles), coldInfos);
    });

    test('the fallback keeps the cache across a storage change', () async {
      final client = await open(
        policy: FolderInfoCachePolicy.keepAcrossStorageChange,
      );
      await client.newestFolderHandles();
      final changed = client.storageChanged.first;
      profile.events.add(const StorageChanged());
      await changed;

      expect(
        await infosFor(client.newestFolderHandles),
        1,
        reason: 'only the newest folder is read again',
      );
    });

    test('the fallback clears the cache for a new storage', () async {
      final client = await open(
        policy: FolderInfoCachePolicy.keepAcrossStorageChange,
      );
      await client.newestFolderHandles();
      device.storageIds = [fakeStorageId, otherStorage];

      expect(await infosFor(client.newestFolderHandles), coldInfos);
      expect(await infosFor(client.newestFolderHandles), 1);
    });

    test('the fallback finds a swapped card that reuses handles', () async {
      final client = await open(
        policy: FolderInfoCachePolicy.keepAcrossStorageChange,
      );
      FakeObject rename(FakeObject o, String name) => FakeObject(
        handle: o.handle,
        format: o.format,
        filename: name,
        parent: o.parent,
      );
      final old = device.objects.firstWhere(
        (o) => o.handle == FakePtpDevice.folderHandle,
      );
      device.objects
        ..remove(old)
        ..add(rename(old, '105CANON'));
      await client.newestFolderHandles();

      // The new card has the same DCIM and folder handles, other names.
      device.objects
        ..removeWhere((o) => o.parent == FakePtpDevice.folderHandle)
        ..removeWhere((o) => o.handle == FakePtpDevice.folderHandle)
        ..addAll([
          rename(old, '100CANON'),
          folder(newFolderHandle, '101CANON'),
          shot(newShotHandle, newFolderHandle),
        ]);

      expect(await client.newestFolderHandles(), [newShotHandle]);
    });

    test('the fallback finds a newer folder that reuses a handle', () async {
      final client = await open(
        policy: FolderInfoCachePolicy.keepAcrossStorageChange,
      );
      device.objects.add(folder(newFolderHandle, '101CANON'));
      expect(await client.newestFolderHandles(), isEmpty);

      // The new card keeps both handles and the other folder's name, but its
      // first folder is now the newest.
      final first = device.objects.firstWhere(
        (o) => o.handle == FakePtpDevice.folderHandle,
      );
      device.objects
        ..remove(first)
        ..add(
          FakeObject(
            handle: first.handle,
            format: first.format,
            filename: '102CANON',
            parent: first.parent,
          ),
        );

      expect(
        await client.newestFolderHandles(),
        unorderedEquals([
          for (final o in device.objects)
            if (o.parent == FakePtpDevice.folderHandle) o.handle,
        ]),
      );
    });

    test('a walk that began before a clear stores nothing', () async {
      final client = await open();
      final walk = client.newestFolderHandles();
      client.forgetFolderInfo();
      await walk;

      expect(await infosFor(client.newestFolderHandles), coldInfos);
    });

    for (final policy in FolderInfoCachePolicy.values) {
      group(policy.name, () {
        test('an error clears the cache and the next diff works', () async {
          final client = await open(policy: policy);
          final handles = await client.newestFolderHandles();
          device.responseOverrides[PtpOperation.getObjectHandles] =
              PtpResponseCode.invalidObjectHandle;

          await expectLater(
            client.newestFolderHandles(),
            throwsA(isA<PtpResponseException>()),
          );
          device.responseOverrides.clear();
          expect(await infosFor(client.newestFolderHandles), coldInfos);
          expect(await client.newestFolderHandles(), handles);
        });

        test('a vanished root handle clears the cache', () async {
          final client = await open(policy: policy);
          await client.newestFolderHandles();
          device.objects.removeWhere(
            (o) => o.handle == FakePtpDevice.rootJpegHandle,
          );

          expect(await infosFor(client.newestFolderHandles), 2);
        });

        test(
          'a swapped card with new handles is read within one diff',
          () async {
            final client = await open(policy: policy);
            await client.newestFolderHandles();
            device.objects
              ..removeWhere((o) => o.handle == FakePtpDevice.folderHandle)
              ..addAll([
                folder(newFolderHandle, '100CANON'),
                shot(newShotHandle, newFolderHandle),
              ]);

            expect(await client.newestFolderHandles(), [newShotHandle]);
          },
        );
      });
    }

    test('one handle on two storages does not collide', () async {
      final client = await open();
      await client.newestFolderHandles();
      // The card in the first slot is gone; the second reuses the DCIM
      // handle for a folder that is not DCIM but holds a DCF-named one.
      device
        ..storageIds = [otherStorage]
        ..objects.clear()
        ..objects.addAll([
          FakeObject(
            handle: FakePtpDevice.dcimHandle,
            format: PtpObjectFormat.association,
            filename: 'MISC',
            storageId: otherStorage,
          ),
          folder(newFolderHandle, '100CANON', storageId: otherStorage),
          shot(newShotHandle, newFolderHandle, storageId: otherStorage),
        ]);

      expect(await client.newestFolderHandles(), isEmpty);
    });
  });
}
