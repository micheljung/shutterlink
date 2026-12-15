import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/feature/remote_shooting/remote_shooting_cubit.dart';
import 'package:shutterlink/ptp/remote_control.dart';
import 'package:shutterlink/ptpip/camera_client.dart';

import '../../fakes/fake_camera_client.dart';
import '../../fakes/fake_cr3.dart';
import '../../fakes/fake_remote_control.dart';

class _CountingClient extends FakeCameraClient {
  _CountingClient(super.objects);

  int diffs = 0;
  Object? failBaseline;
  Completer<void>? baselineGate;
  final failInfo = <int>{};

  @override
  Future<List<int>> newestFolderHandles() async {
    diffs++;
    await baselineGate?.future;
    final failure = failBaseline;
    failBaseline = null;
    if (failure != null) throw failure;
    return super.newestFolderHandles();
  }

  @override
  Future<CameraObject?> objectInfo(int handle) async {
    if (failInfo.remove(handle)) throw const PtpResponseException(0x1008, 0);
    return super.objectInfo(handle);
  }
}

const _settle = Duration(milliseconds: 40);

void main() {
  late _CountingClient client;
  late FakeRemoteControl remote;
  late RemoteShootingCubit cubit;

  setUp(() {
    client = _CountingClient([cameraObject(1, 'IMG_0001.JPG')]);
    remote = FakeRemoteControl();
    client.remoteControl = remote;
  });

  tearDown(() async {
    if (!cubit.isClosed) await cubit.close();
  });

  Future<void> start() async {
    cubit = RemoteShootingCubit(
      client,
      settleDelay: _settle,
      detectorInterval: const Duration(days: 1),
    );
    await cubit.start();
  }

  /// Puts [object] on the card when the next release fires.
  void shootsInto(CameraObject object) =>
      remote.onFired = () => client.objects.add(object);

  test('photos on the card before Remote opened are no shots', () async {
    await start();
    client.emitStorageChanged();
    await pumpEventQueue();

    expect(cubit.state.latest, isNull);
    expect(client.diffs, 2);
  });

  test('a fired trigger diffs at once and shows the shot', () async {
    await start();
    shootsInto(cameraObject(2, 'IMG_0002.JPG'));

    expect(await cubit.trigger(), TriggerResult.fired);
    await pumpEventQueue();

    expect(cubit.state.triggering, isFalse);
    expect(cubit.state.latest?.jpeg?.handle, 2);
    expect(cubit.state.thumbnail, Uint8List.fromList([2]));
    expect(client.thumbnailRequests, [2]);
    expect(client.thumbnailUrgency, [true]);
  });

  test('a trigger that takes nothing does not diff', () async {
    await start();
    final diffs = client.diffs;

    remote.results.addAll([TriggerResult.afFailed, TriggerResult.busy]);
    expect(await cubit.trigger(), TriggerResult.afFailed);
    expect(await cubit.trigger(), TriggerResult.busy);
    await pumpEventQueue();

    expect(client.diffs, diffs);
  });

  test('a running trigger shows, and a failing one ends', () async {
    await start();
    final gate = remote.triggerGate = Completer<void>();
    remote.failure = const CameraDisconnectedException();

    final triggering = cubit.trigger();
    await pumpEventQueue();
    expect(cubit.state.triggering, isTrue);

    gate.complete();
    await expectLater(triggering, throwsA(isA<CameraDisconnectedException>()));
    expect(cubit.state.triggering, isFalse);
  });

  test('a capture the camera reports diffs at once', () async {
    await start();
    client.objects.add(cameraObject(2, 'IMG_0002.JPG'));

    remote.emitCaptureStarted();
    await pumpEventQueue();

    expect(cubit.state.latest?.jpeg?.handle, 2);
  });

  test('an added object shows without a diff', () async {
    await start();
    final diffs = client.diffs;
    client.objects.add(cameraObject(2, 'IMG_0002.JPG'));

    client.emitAdded(2);
    await pumpEventQueue();

    expect(cubit.state.latest?.jpeg?.handle, 2);
    expect(client.diffs, diffs);
  });

  test('RAW+JPEG: one shot, the JPEG thumbnail, Download once both are '
      'seen', () async {
    await start();
    client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
    client.emitAdded(2);
    await pumpEventQueue();
    expect(cubit.state.downloadable, isFalse);

    client.objects.add(cameraObject(3, 'IMG_0002.CR3'));
    client.emitAdded(3);
    await pumpEventQueue();

    final latest = cubit.state.latest!;
    expect(latest.jpeg?.handle, 2);
    expect(latest.raw?.handle, 3);
    expect(cubit.state.downloadable, isTrue);
    expect(cubit.state.thumbnail, Uint8List.fromList([2]));
    expect(client.thumbnailRequests, [2]);
  });

  test('a single part enables Download once no other part came', () {
    fakeAsync((async) {
      unawaited(start());
      async.flushMicrotasks();
      client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
      client.emitAdded(2);
      async.elapse(_settle - const Duration(milliseconds: 1));
      expect(cubit.state.downloadable, isFalse);

      async.elapse(const Duration(milliseconds: 1));

      expect(cubit.state.downloadable, isTrue);
      unawaited(cubit.close());
      async.flushMicrotasks();
    });
  });

  test('a CR3 first shows its embedded preview', () async {
    await start();
    final raw = cameraObject(2, 'IMG_0002.CR3', size: fakeCr3().length);
    client
      ..objects.add(raw)
      ..contentOverrides[2] = fakeCr3();

    client.emitAdded(2);
    await pumpEventQueue();

    expect(cubit.state.thumbnail, Uint8List.fromList(fakePreviewJpeg));
    expect(client.thumbnailRequests, isEmpty);
    expect(client.downloadChunkSizes[2], isNotEmpty);
  });

  group('a thumbnail that fails', () {
    /// Shoots IMG_0002 in fake time; the thumbnail fails [failures] times.
    void shootWithFailures(FakeAsync async, int failures) {
      client.failThumbnails = failures;
      unawaited(start());
      async.flushMicrotasks();
      client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
      client.emitAdded(2);
      async.flushMicrotasks();
    }

    test('is tried once more after a delay', () {
      fakeAsync((async) {
        shootWithFailures(async, 1);
        expect(client.thumbnailRequests, [2]);
        expect(cubit.state.thumbnail, isNull);
        expect(cubit.state.thumbnailFailed, isFalse);

        async.elapse(RemoteShootingCubit.thumbnailRetryDelay);

        expect(client.thumbnailRequests, [2, 2]);
        expect(cubit.state.thumbnail, Uint8List.fromList([2]));
        expect(cubit.state.thumbnailFailed, isFalse);
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });

    test('twice shows as failed and is not asked again', () {
      fakeAsync((async) {
        shootWithFailures(async, 2);

        async.elapse(RemoteShootingCubit.thumbnailRetryDelay * 3);

        expect(client.thumbnailRequests, [2, 2]);
        expect(cubit.state.thumbnail, isNull);
        expect(cubit.state.thumbnailFailed, isTrue);
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });
  });

  test('closing stops a CR3 preview load', () async {
    await start();
    final raw = cameraObject(2, 'IMG_0002.CR3', size: fakeCr3().length);
    final gate = client.chunkGate = Completer<void>();
    client
      ..objects.add(raw)
      ..contentOverrides[2] = fakeCr3();
    client.emitAdded(2);
    await pumpEventQueue();
    final token = client.downloadTokens[2]!.single!;

    final closing = cubit.close();
    expect(token.isCancelled, isTrue);
    gate.complete();
    await closing;
    await pumpEventQueue();

    expect(client.requestedOffsets[2], hasLength(1));
    expect(cubit.state.thumbnail, isNull);
  });

  test('a CR3 without a preview leaves the JPEG to bring one', () async {
    await start();
    client.objects.addAll([
      cameraObject(2, 'IMG_0002.CR3'),
      cameraObject(3, 'IMG_0002.JPG'),
    ]);

    client.emitAdded(2);
    await pumpEventQueue();
    expect(cubit.state.thumbnail, isNull);

    client.emitAdded(3);
    await pumpEventQueue();
    expect(cubit.state.thumbnail, Uint8List.fromList([3]));
  });

  test('a new shot replaces the latest', () {
    fakeAsync((async) {
      unawaited(start());
      async.flushMicrotasks();
      client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
      client.emitAdded(2);
      async.elapse(_settle);
      expect(cubit.state.downloadable, isTrue);

      client.objects.add(cameraObject(3, 'IMG_0003.JPG'));
      client.emitAdded(3);
      async.flushMicrotasks();

      expect(cubit.state.latest?.jpeg?.handle, 3);
      expect(cubit.state.downloadable, isFalse);
      expect(cubit.state.thumbnail, Uint8List.fromList([3]));
      unawaited(cubit.close());
      async.flushMicrotasks();
    });
  });

  test('a failed object info is retried on the next diff', () async {
    await start();
    client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
    client.failInfo.add(2);

    client.emitStorageChanged();
    await pumpEventQueue();
    expect(cubit.state.latest, isNull);

    client.emitStorageChanged();
    await pumpEventQueue();
    expect(cubit.state.latest?.jpeg?.handle, 2);
  });

  test('an older shot resolved late does not replace the latest', () async {
    await start();
    final earlier = DateTime(2026, 12, 15, 10);
    client.objects.addAll([
      cameraObject(2, 'IMG_0002.JPG', captureDate: earlier),
      cameraObject(3, 'IMG_0003.JPG', captureDate: earlier.add(_settle)),
    ]);
    client.failInfo.add(2);

    client.emitStorageChanged();
    await pumpEventQueue();
    expect(cubit.state.latest?.jpeg?.handle, 3);

    client.emitStorageChanged();
    await pumpEventQueue();
    expect(cubit.state.latest?.jpeg?.handle, 3);
    expect(cubit.state.thumbnail, Uint8List.fromList([3]));
    expect(client.thumbnailRequests, [3]);
  });

  test('a camera that fails the baseline follows no shot', () {
    fakeAsync((async) {
      client.failBaseline = const CameraDisconnectedException();
      unawaited(start());
      async.flushMicrotasks();
      client.objects.add(cameraObject(2, 'IMG_0002.JPG'));

      unawaited(cubit.trigger());
      client.emitAdded(2);
      async.elapse(RemoteShootingCubit.baselineRetryDelay * 2);

      expect(cubit.state.latest, isNull);
      expect(client.diffs, 1);
      unawaited(cubit.close());
      async.flushMicrotasks();
    });
  });

  test('a baseline that fails for a moment is taken again', () {
    fakeAsync((async) {
      client.failBaseline = const PtpResponseException(0x2019, 0);
      unawaited(start());
      async.flushMicrotasks();
      expect(client.diffs, 1);

      async.elapse(RemoteShootingCubit.baselineRetryDelay);
      expect(client.diffs, 2);
      client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
      client.emitAdded(2);
      async.flushMicrotasks();

      expect(cubit.state.latest?.jpeg?.handle, 2);
      unawaited(cubit.close());
      async.flushMicrotasks();
    });
  });

  test('closing stops a pending baseline retry', () {
    fakeAsync((async) {
      client.failBaseline = const PtpResponseException(0x2019, 0);
      unawaited(start());
      async.flushMicrotasks();
      unawaited(cubit.close());
      async.flushMicrotasks();

      async.elapse(RemoteShootingCubit.baselineRetryDelay * 2);
      expect(client.diffs, 1);
    });
  });

  test('closing while the baseline is taken starts no detector', () async {
    final gate = client.baselineGate = Completer<void>();
    final starting = start();
    await pumpEventQueue();

    final closing = cubit.close();
    gate.complete();
    await Future.wait([starting, closing]);
    client.baselineGate = null;

    client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
    client.emitStorageChanged();
    await pumpEventQueue();
    expect(client.diffs, 1);
  });

  test('the cubit is ready once the baseline is taken', () async {
    final gate = client.baselineGate = Completer<void>();
    final starting = start();
    await pumpEventQueue();
    expect(cubit.state.ready, isFalse);

    gate.complete();
    await starting;
    expect(cubit.state.ready, isTrue);
  });

  test('start runs once', () async {
    await start();
    await cubit.start();

    expect(client.diffs, 1);
  });
}
