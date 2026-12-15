import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shutterlink/data/download_history.dart';
import 'package:shutterlink/data/settings_repository.dart';
import 'package:shutterlink/feature/download/download_cubit.dart';
import 'package:shutterlink/feature/download/download_state.dart';
import 'package:shutterlink/feature/gallery/photo_group.dart';
import 'package:shutterlink/feature/remote_shooting/remote_shooting_cubit.dart';
import 'package:shutterlink/ptp/camera_profile.dart';
import 'package:shutterlink/ptp/canon/canon_constants.dart';
import 'package:shutterlink/ptp/canon/canon_eos_profile.dart';
import 'package:shutterlink/ptp/profile_registry.dart';
import 'package:shutterlink/ptp/ptp_constants.dart';
import 'package:shutterlink/usb/usb_camera_client.dart';
import 'package:shutterlink/usb/usb_pipe.dart';

import '../../fakes/fake_camera_client.dart' show RecordingPhotoSaver;
import '../../fakes/fake_ptp_device.dart';
import '../../fakes/fake_usb_pipe.dart';
import '../../ptpip/fake_camera.dart'
    show testPollInterval, testResponseTimeout;

const _deadline = Duration(seconds: 10);

void main() {
  late Directory root;
  late DownloadCubit downloads;
  late RecordingPhotoSaver saver;

  setUp(() {
    root = Directory.systemTemp.createTempSync('remote_download');
    saver = RecordingPhotoSaver();
    downloads = DownloadCubit(
      saver: saver,
      workDirectory: Directory(p.join(root.path, 'work')),
      history: DownloadHistoryRepository(
        File(p.join(root.path, DownloadHistoryRepository.fileName)),
      ),
    );
  });

  tearDown(() async {
    await downloads.close();
    root.deleteSync(recursive: true);
  });

  test('a Remote download runs while live view keeps sending frames', () async {
    final device = FakePtpDevice(
      supportedOperations: const [
        ...FakePtpDevice.defaultOperations,
        CanonEosOperation.setDevicePropValueEx,
        CanonEosOperation.getViewFinderData,
      ],
    );
    device.liveViewFrames.addAll([
      for (var i = 0; i < 100000; i++) patternBytes(16, seed: i),
    ]);
    final client = await connectUsb(
      BulkLink(FakeUsbPipe(device)),
      registry: ProfileRegistry([CanonEosProfile()]),
      responseTimeout: testResponseTimeout,
      options: const ProfileOptions(eventPollInterval: testPollInterval),
    );
    addTearDown(client.close);
    final liveView = client.remoteControl!.liveView!;
    final frames = <Uint8List>[];
    final subscription = liveView.frames.listen(frames.add);
    addTearDown(subscription.cancel);
    await liveView.start();
    await liveView.frames.first.timeout(_deadline);

    final large = (await client.objectInfo(FakePtpDevice.largeJpegHandle))!;
    final framesBefore = frames.length;
    device.receivedOpcodes.clear();
    await downloads
        .start(
          client,
          groupPhotos([large]),
          DownloadFormat.jpeg,
          chunkSize: remoteDownloadChunkSize,
          origin: DownloadOrigin.remote,
        )
        .timeout(_deadline);
    final framesDuring = frames.length - framesBefore;
    await liveView.stop();

    expect(downloads.state.status, DownloadStatus.completed);
    expect(saver.saved, [(jpeg: 'IMG_0003.JPG', raw: null)]);
    expect(
      saver.savedBytes['IMG_0003.JPG'],
      device.objects
          .firstWhere((o) => o.handle == FakePtpDevice.largeJpegHandle)
          .content,
    );
    final ops = device.receivedOpcodes;
    final chunks = [
      for (final (index, op) in ops.indexed)
        if (op == PtpOperation.getPartialObject) index,
    ];
    expect(
      chunks.length,
      (FakePtpDevice.largeSize / remoteDownloadChunkSize).ceil(),
    );
    // A frame goes between every two chunks, not only before or after them.
    for (var i = 1; i < chunks.length; i++) {
      expect(
        ops.sublist(chunks[i - 1], chunks[i]),
        contains(CanonEosOperation.getViewFinderData),
        reason: 'no frame between chunks ${i - 1} and $i',
      );
    }
    expect(framesDuring, greaterThan(0));
  });
}
