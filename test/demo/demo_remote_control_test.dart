import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shutterlink/demo/demo_camera_client.dart';
import 'package:shutterlink/demo/demo_remote_control.dart';
import 'package:shutterlink/demo/phone_camera.dart';
import 'package:shutterlink/ptp/remote_control.dart';

class _GatedPhoneCamera implements PhoneCamera {
  _GatedPhoneCamera(this.shot);

  File? shot;
  Completer<void>? gate;
  Object? failure;
  int opened = 0;

  @override
  Future<File?> takePhoto() async {
    opened++;
    await gate?.future;
    final error = failure;
    if (error != null) {
      failure = null;
      throw error;
    }
    return shot;
  }
}

void main() {
  late Directory directory;
  late _GatedPhoneCamera camera;
  late DemoCameraClient client;
  late RemoteControl remote;
  late List<int> added;

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('shutterlink_demo_remote');
    final shot = File(p.join(directory.path, 'PXL_0001.jpg'))
      ..writeAsBytesSync(List.generate(32, (i) => i));
    camera = _GatedPhoneCamera(shot);
    client = await DemoCameraClient.open(const [], phoneCamera: camera);
    remote = client.remoteControl;
    added = [];
    client.addedObjects.listen(added.add);
  });

  tearDown(() async {
    await client.close();
    directory.deleteSync(recursive: true);
  });

  test('the demo camera offers a trigger-only remote', () async {
    expect(remote, isA<DemoRemoteControl>());
    expect(identical(client.remoteControl, remote), isTrue);
    expect(remote.liveView, isNull);
    expect(remote.canTrigger, isTrue);
    expect(remote.canTouchAf, isFalse);
    expect(remote.zoomLevels, isEmpty);
    expect(remote.settings, isEmpty);
    expect(remote.current(RemoteSetting.iso), isNull);
    expect(await remote.settingChanges.isEmpty, isTrue);
    expect(await remote.captureStarted.isEmpty, isTrue);
    expect(await remote.captureEnded.isEmpty, isTrue);
    await expectLater(remote.set(RemoteSetting.iso, 100), throwsArgumentError);
    await expectLater(
      remote.focusAt(NormalizedPoint.center),
      throwsUnsupportedError,
    );
    await expectLater(
      remote.zoom(5, NormalizedPoint.center),
      throwsUnsupportedError,
    );
  });

  test('a trigger takes a photo and adds it to the card', () async {
    expect(await remote.trigger(), TriggerResult.fired);
    await pumpEventQueue();

    expect(camera.opened, 1);
    expect(added, [1]);
    final photos = await client.listPhotos();
    expect(photos.single.filename, 'PXL_0001.jpg');
    expect(await client.newestFolderHandles(), [1]);
  });

  test('backing out of the camera adds nothing', () async {
    camera.shot = null;

    expect(await remote.trigger(), TriggerResult.cancelled);
    await pumpEventQueue();

    expect(added, isEmpty);
    expect(await client.listPhotos(), isEmpty);
  });

  test('a second trigger while the camera is open is busy', () async {
    final gate = camera.gate = Completer<void>();
    final first = remote.trigger();
    await pumpEventQueue();

    expect(await remote.trigger(), TriggerResult.busy);
    expect(camera.opened, 1);

    gate.complete();
    expect(await first, TriggerResult.fired);
    expect(await remote.trigger(), TriggerResult.fired);
    expect(camera.opened, 2);
  });

  test('close during the trigger does not abort it', () async {
    final gate = camera.gate = Completer<void>();
    final taking = remote.trigger();
    await pumpEventQueue();

    // The system camera sent the app to the background and back.
    await remote.close();
    await remote.close();
    await remote.open();
    await remote.close();
    gate.complete();

    expect(await taking, TriggerResult.fired);
    await pumpEventQueue();
    expect(added, [1]);
    expect(await client.listPhotos(), hasLength(1));
  });

  test('a failing camera throws and the next trigger works', () async {
    camera.failure = PlatformException(code: 'camera_access_denied');

    await expectLater(remote.trigger(), throwsA(isA<PlatformException>()));
    expect(await remote.trigger(), TriggerResult.fired);
    expect(camera.opened, 2);
  });
}
