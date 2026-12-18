import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/feature/gallery/thumbnail_cache.dart';
import 'package:shutterlink/feature/remote_shooting/remote_shooting_cubit.dart';
import 'package:shutterlink/ptp/remote_control.dart';
import 'package:shutterlink/ptpip/camera_client.dart';

import '../../fakes/exif_jpeg.dart';
import '../../fakes/fake_camera_client.dart';
import '../../fakes/fake_cr3.dart';
import '../../fakes/fake_remote_control.dart';

class _CountingClient extends FakeCameraClient {
  _CountingClient(super.objects);

  int diffs = 0;
  Object? failBaseline;
  Completer<void>? baselineGate;
  Completer<void>? infoGate;

  /// Thrown by the next [download].
  Object? failDownload;

  @override
  Future<void> download(
    CameraObject object,
    ChunkWriter write, {
    int offset = 0,
    int? length,
    TransferProgress? onProgress,
    CancelToken? cancelToken,
    int? chunkSize,
  }) {
    final failure = failDownload;
    failDownload = null;
    if (failure != null) throw failure;
    return super.download(
      object,
      write,
      offset: offset,
      length: length,
      onProgress: onProgress,
      cancelToken: cancelToken,
      chunkSize: chunkSize,
    );
  }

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
    await infoGate?.future;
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
    client = _CountingClient([cameraObject(1, 'IMG_0001.JPG')])
      // Turning thumbnails upright has tests of its own.
      ..thumbnailsUpright = true;
    remote = FakeRemoteControl();
    client.remoteControl = remote;
  });

  tearDown(() async {
    if (!cubit.isClosed) await cubit.close();
  });

  Future<void> start({ThumbnailCache? cache}) async {
    cubit = RemoteShootingCubit(
      client,
      settleDelay: _settle,
      detectorInterval: const Duration(days: 1),
      thumbnailCache: cache,
    );
    await cubit.start();
  }

  /// A remote with live view, touch AF and zoom.
  FakeLiveView withLiveView() {
    final liveView = FakeLiveView();
    client.remoteControl = remote = FakeRemoteControl(
      liveView: liveView,
      canTouchAf: true,
      zoomLevels: const [1, 5, 10],
    );
    return liveView;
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

    test('is not tried again once the cubit is detached', () {
      fakeAsync((async) {
        shootWithFailures(async, 1);

        cubit.detach();
        async.elapse(RemoteShootingCubit.thumbnailRetryDelay * 3);

        expect(client.thumbnailRequests, [2]);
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

  test('detaching stops a pending baseline retry', () {
    fakeAsync((async) {
      client.failBaseline = const PtpResponseException(0x2019, 0);
      unawaited(start());
      async.flushMicrotasks();

      cubit.detach();
      async.elapse(RemoteShootingCubit.baselineRetryDelay * 2);

      expect(client.diffs, 1);
      unawaited(cubit.close());
      async.flushMicrotasks();
    });
  });

  test('a shot that resolves after the detach asks nothing more', () async {
    await start();
    final gate = client.infoGate = Completer<void>();
    client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
    client.emitAdded(2);
    await pumpEventQueue();

    cubit.detach();
    gate.complete();
    await pumpEventQueue();

    expect(cubit.state.latest, isNull);
    expect(client.thumbnailRequests, isEmpty);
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

  group('lifecycle', () {
    test('start opens the remote and starts live view; close stops live '
        'view, then closes the remote', () async {
      final liveView = withLiveView();
      await start();

      expect(remote.calls, ['open']);
      expect(liveView.calls, ['start']);
      expect(cubit.state.liveView, LiveViewStatus.running);

      await cubit.close();
      expect(liveView.calls, ['start', 'stop']);
      expect(remote.calls, ['open', 'close']);
    });

    test('pause hands the camera back; resume takes it again', () async {
      final liveView = withLiveView();
      await start();

      await cubit.pause();
      expect(cubit.state.liveView, LiveViewStatus.off);
      expect(liveView.calls, ['start', 'stop']);
      expect(remote.calls, ['open', 'close']);

      await cubit.resume();
      expect(cubit.state.liveView, LiveViewStatus.running);
      expect(liveView.calls, ['start', 'stop', 'start']);
      expect(remote.calls, ['open', 'close', 'open']);
    });

    test('a resume while the pause still stops live view takes the camera '
        'once the pause is done', () async {
      final liveView = withLiveView();
      await start();
      final gate = liveView.stopGate = Completer<void>();

      final pausing = cubit.pause();
      await pumpEventQueue();
      final resuming = cubit.resume();
      await pumpEventQueue();
      gate.complete();
      await Future.wait([pausing, resuming]);

      expect(remote.calls, ['open', 'close', 'open']);
      expect(liveView.calls, ['start', 'stop', 'start']);
      expect(liveView.isRunning, isTrue);
      expect(cubit.state.liveView, LiveViewStatus.running);
    });

    test(
      'pause, resume, pause while the first stop runs ends handed back',
      () async {
        final liveView = withLiveView();
        await start();
        final gate = liveView.stopGate = Completer<void>();

        final pausing = cubit.pause();
        await pumpEventQueue();
        expect(liveView.calls, ['start', 'stop']);
        final steps = [pausing, cubit.resume(), cubit.pause()];
        gate.complete();
        await Future.wait(steps);

        // The resume is superseded; the second pause stops again.
        expect(liveView.calls, ['start', 'stop', 'stop']);
        expect(remote.calls, ['open', 'close', 'close']);
        expect(liveView.isRunning, isFalse);
        expect(cubit.state.liveView, LiveViewStatus.off);
      },
    );

    test(
      'a close while live view starts stops it once it has started',
      () async {
        final liveView = withLiveView();
        final gate = liveView.startGate = Completer<void>();
        cubit = RemoteShootingCubit(
          client,
          detectorInterval: const Duration(days: 1),
        );
        final starting = cubit.start();
        await pumpEventQueue();

        final closing = cubit.close();
        await pumpEventQueue();
        gate.complete();
        await Future.wait([starting, closing]);

        expect(liveView.calls, ['start', 'stop']);
        expect(liveView.isRunning, isFalse);
        expect(remote.calls, ['open', 'close']);
      },
    );

    test('a demo camera without live view still opens', () async {
      await start();

      expect(remote.calls, ['open']);
      expect(cubit.state.liveView, LiveViewStatus.off);
    });

    test('once detached, as while reconnecting, nothing is asked of the '
        'camera, resume included', () async {
      final liveView = withLiveView();
      await start();

      cubit.detach();
      await cubit.resume();
      await cubit.pause();
      await cubit.close();

      expect(remote.calls, ['open']);
      expect(liveView.calls, ['start']);
    });

    test('a pause queued behind a start asks nothing once detached, nor '
        'does the close', () async {
      final liveView = withLiveView();
      final gate = liveView.startGate = Completer<void>();
      final starting = start();
      await pumpEventQueue();

      final pausing = cubit.pause();
      cubit.detach();
      gate.complete();
      await Future.wait([starting, pausing]);
      await cubit.close();

      expect(remote.calls, ['open']);
      expect(liveView.calls, ['start']);
    });

    test('a detach while the pause stops live view leaves the remote open, '
        'as does a close queued behind it', () async {
      final liveView = withLiveView();
      await start();
      final gate = liveView.stopGate = Completer<void>();

      final pausing = cubit.pause();
      await pumpEventQueue();
      final closing = cubit.close();
      cubit.detach();
      gate.complete();
      await Future.wait([pausing, closing]);

      expect(remote.calls, ['open']);
      expect(liveView.calls, ['start', 'stop']);
    });

    test('a dropped client detaches the cubit', () async {
      final liveView = withLiveView();
      await start();

      client.simulateDisconnect();
      await pumpEventQueue();
      await cubit.close();

      expect(remote.calls, ['open']);
      expect(liveView.calls, ['start']);
    });

    test('a cubit detached before it starts asks nothing', () async {
      final liveView = withLiveView();
      cubit = RemoteShootingCubit(client)..detach();

      await cubit.start();
      await cubit.close();

      expect(remote.calls, isEmpty);
      expect(liveView.calls, isEmpty);
      expect(client.diffs, 0);
    });

    test('a camera gone while closing does not fail the close', () async {
      withLiveView();
      await start();
      remote.callFailure = const CameraDisconnectedException();

      await cubit.close();
      expect(remote.calls, ['open', 'close']);
      expect(remote.callFailure, isNull);
      expect(cubit.isClosed, isTrue);
    });
  });

  group('live view', () {
    test(
      'frames are passed on, and an error shows as failed until resumed',
      () async {
        final liveView = withLiveView();
        await start();
        final frames = <Uint8List>[];
        cubit.frames.listen(frames.add);

        liveView.add(Uint8List.fromList([1]));
        await pumpEventQueue();
        expect(frames, [
          [1],
        ]);

        liveView.addError(const PtpResponseException(0x9153, 0x2002));
        await pumpEventQueue();
        expect(cubit.state.liveView, LiveViewStatus.failed);

        await cubit.resume();
        expect(cubit.state.liveView, LiveViewStatus.running);
      },
    );

    test('a refused start shows as failed', () async {
      final liveView = withLiveView()
        ..startFailure = const PtpResponseException(0x9110, 0x2019);
      await start();

      expect(cubit.state.liveView, LiveViewStatus.failed);
      expect(liveView.calls, ['start']);
    });

    test('the average fps rolls over the last 30 s', () {
      fakeAsync((async) {
        final liveView = withLiveView();
        unawaited(start());
        async.flushMicrotasks();
        expect(cubit.averageFps, 0);

        // 10 fps for 10 s: the average is over those 10 s.
        for (var i = 0; i < 100; i++) {
          async.elapse(const Duration(milliseconds: 100));
          liveView.add(Uint8List(1));
          async.flushMicrotasks();
        }
        expect(cubit.averageFps, closeTo(10, 0.01));

        // Then 20 fps for 30 s: the first 10 s have rolled out.
        for (var i = 0; i < 600; i++) {
          async.elapse(const Duration(milliseconds: 50));
          liveView.add(Uint8List(1));
          async.flushMicrotasks();
        }
        expect(cubit.averageFps, closeTo(20, 0.01));
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });

    test('a reset starts the average fps over', () {
      fakeAsync((async) {
        final liveView = withLiveView();
        unawaited(start());
        async.flushMicrotasks();
        for (var i = 0; i < 10; i++) {
          async.elapse(const Duration(milliseconds: 100));
          liveView.add(Uint8List(1));
          async.flushMicrotasks();
        }
        expect(cubit.averageFps, closeTo(10, 0.01));

        cubit.resetFps();
        expect(cubit.averageFps, 0);
        async.elapse(const Duration(milliseconds: 500));
        liveView.add(Uint8List(1));
        async.flushMicrotasks();

        // One frame in the half second since the reset.
        expect(cubit.averageFps, closeTo(2, 0.01));
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });

    test('a trigger takes no hold of its own, so frames come once the '
        "remote's capture hold is released", () async {
      final liveView = withLiveView();
      await start();
      shootsInto(cameraObject(2, 'IMG_0002.JPG'));
      final frames = <Uint8List>[];
      cubit.frames.listen(frames.add);

      expect(await cubit.trigger(), TriggerResult.fired);
      await pumpEventQueue();
      liveView.add(Uint8List.fromList([7]));
      await pumpEventQueue();

      expect(cubit.state.thumbnail, Uint8List.fromList([2]));
      expect(liveView.holdsTaken, 0);
      expect(liveView.isHeld, isFalse);
      expect(frames, [
        [7],
      ]);
    });
  });

  test('a capture that ends diffs at once, as the shot is on the card only '
      'then', () async {
    await start();
    final diffs = client.diffs;
    client.objects.add(cameraObject(2, 'IMG_0002.JPG'));

    remote.emitCaptureEnded();
    await pumpEventQueue();

    expect(client.diffs, diffs + 1);
    expect(cubit.state.latest?.jpeg?.handle, 2);
  });

  group('settings', () {
    const iso400 = RemoteSettingState(
      setting: RemoteSetting.iso,
      value: RemoteSettingValue(0x58, '400'),
      allowed: [
        RemoteSettingValue(0x48, '100'),
        RemoteSettingValue(0x58, '400'),
      ],
      locked: false,
    );
    const tvLocked = RemoteSettingState(
      setting: RemoteSetting.shutterSpeed,
      value: RemoteSettingValue(0x60, '1/60'),
      allowed: [],
      locked: true,
    );

    test(
      'show what the camera reports, in order, and follow the body',
      () async {
        remote.states[RemoteSetting.iso] = iso400;
        await start();
        expect(cubit.state.settings, [iso400]);

        remote.report(tvLocked);
        await pumpEventQueue();
        expect(cubit.state.settings, [tvLocked, iso400]);
        expect(cubit.state.settings.first.locked, isTrue);
      },
    );

    test('a change is sent to the camera', () async {
      remote.states[RemoteSetting.iso] = iso400;
      await start();

      await cubit.set(RemoteSetting.iso, 0x48);
      expect(remote.sets, [(RemoteSetting.iso, 0x48)]);
    });
  });

  group('touch AF', () {
    test('focuses where asked', () async {
      withLiveView();
      await start();

      await cubit.focusAt(const NormalizedPoint(0.2, 0.7));

      expect(remote.focusPoints, [const NormalizedPoint(0.2, 0.7)]);
      expect(cubit.state.afPoint, const NormalizedPoint(0.2, 0.7));
      expect(cubit.state.afFailed, isFalse);
    });

    test('a refused focus shows as failed; the next tap clears it', () async {
      withLiveView();
      await start();
      remote.callFailure = const PtpResponseException(0x9154, 0x2002);

      await cubit.focusAt(NormalizedPoint.center);
      expect(cubit.state.afFailed, isTrue);

      await cubit.focusAt(const NormalizedPoint(0.1, 0.1));
      expect(cubit.state.afFailed, isFalse);
    });

    test('a focus cut off by a disconnect is no AF failure', () async {
      withLiveView();
      await start();
      remote.callFailure = const CameraDisconnectedException();

      await cubit.focusAt(NormalizedPoint.center);
      expect(cubit.state.afFailed, isFalse);
    });

    test('a release that finds no focus shows as afFailed', () async {
      await start();
      remote.results.add(TriggerResult.afFailed);

      expect(await cubit.trigger(), TriggerResult.afFailed);
      expect(cubit.state.lastTrigger, TriggerResult.afFailed);
      expect(cubit.state.afFailed, isTrue);

      expect(await cubit.trigger(), TriggerResult.fired);
      expect(cubit.state.afFailed, isFalse);
    });
  });

  group('zoom', () {
    test('a level the camera takes shows; one it refuses does not', () async {
      withLiveView();
      await start();

      await cubit.zoom(5, const NormalizedPoint(0.3, 0.4));
      expect(cubit.state.zoomLevel, 5);
      expect(remote.zooms, [(5, const NormalizedPoint(0.3, 0.4))]);

      remote.callFailure = const PtpResponseException(0x9158, 0x2002);
      await cubit.zoom(10, NormalizedPoint.center);
      expect(cubit.state.zoomLevel, 5);
    });

    /// Starts Remote with live view, focused and zoomed in.
    Future<FakeLiveView> zoomedIn() async {
      final liveView = withLiveView();
      await start();
      await cubit.focusAt(const NormalizedPoint(0.2, 0.7));
      await cubit.zoom(5, NormalizedPoint.center);
      return liveView;
    }

    test('a pause starts over unzoomed and without an AF point', () async {
      await zoomedIn();

      await cubit.pause();

      expect(cubit.state.zoomLevel, 1);
      expect(cubit.state.afPoint, isNull);
    });

    test('a resume after a pause starts over unzoomed', () async {
      await zoomedIn();
      await cubit.pause();

      await cubit.resume();

      expect(cubit.state.liveView, LiveViewStatus.running);
      expect(cubit.state.zoomLevel, 1);
      expect(cubit.state.afPoint, isNull);
    });

    test('a resume while live view runs, as after the notification shade, '
        'keeps zoom and AF point', () async {
      await zoomedIn();

      await cubit.resume();

      expect(cubit.state.liveView, LiveViewStatus.running);
      expect(cubit.state.zoomLevel, 5);
      expect(cubit.state.afPoint, const NormalizedPoint(0.2, 0.7));
    });

    test('a pause a resume supersedes keeps zoom and AF point', () async {
      final liveView = await zoomedIn();

      await Future.wait([cubit.pause(), cubit.resume()]);

      expect(liveView.calls, ['start', 'start']);
      expect(cubit.state.liveView, LiveViewStatus.running);
      expect(cubit.state.zoomLevel, 5);
      expect(cubit.state.afPoint, const NormalizedPoint(0.2, 0.7));
    });

    test('a resume after a failed live view starts over unzoomed', () async {
      final liveView = await zoomedIn();
      liveView.addError(const PtpResponseException(0x9153, 0x2002));
      await pumpEventQueue();

      await cubit.resume();

      expect(cubit.state.zoomLevel, 1);
      expect(cubit.state.afPoint, isNull);
    });
  });

  group('upright thumbnails', () {
    late MemoryThumbnailCache cache;

    setUp(() {
      client.thumbnailsUpright = false;
      cache = MemoryThumbnailCache();
    });

    test('a portrait JPEG is turned by its own orientation, which the grid '
        'then knows too', () async {
      final jpeg = exifJpeg(orientation: 6);
      final object = cameraObject(2, 'IMG_0002.JPG', size: jpeg.length);
      client
        ..objects.add(object)
        ..contentOverrides[2] = jpeg;
      await start(cache: cache);

      client.emitAdded(2);
      await pumpEventQueue();

      expect(cubit.state.thumbnail, Uint8List.fromList([2]));
      expect(cubit.state.thumbnailTurns, 1);
      expect(client.requestedOffsets[2], [0]);
      expect(cache.turnsOf(object), 1);
    });

    test('turns the grid already knows need no read', () async {
      final object = cameraObject(2, 'IMG_0002.JPG');
      await cache.rememberTurns(object, 3);
      client.objects.add(object);
      await start(cache: cache);

      client.emitAdded(2);
      await pumpEventQueue();

      expect(cubit.state.thumbnailTurns, 3);
      expect(client.requestedOffsets[2], isNull);
    });

    test('a CR3 is turned by the orientation in the head it read', () async {
      final cr3 = fakeCr3(orientation: 8);
      client
        ..objects.add(cameraObject(2, 'IMG_0002.CR3', size: cr3.length))
        ..contentOverrides[2] = cr3;
      await start(cache: cache);

      client.emitAdded(2);
      await pumpEventQueue();

      expect(cubit.state.thumbnail, Uint8List.fromList(fakePreviewJpeg));
      expect(cubit.state.thumbnailTurns, 3);
    });

    test(
      'a head that cannot be parsed leaves the thumbnail as stored',
      () async {
        client
          ..objects.add(cameraObject(2, 'IMG_0002.JPG'))
          ..failDownload = RangeError('malformed EXIF');
        await start(cache: cache);

        client.emitAdded(2);
        await pumpEventQueue();

        expect(cubit.state.thumbnail, Uint8List.fromList([2]));
        expect(cubit.state.thumbnailTurns, 0);
        expect(client.failDownload, isNull);
      },
    );

    test('a photo without an orientation stays as stored', () async {
      client.objects.add(cameraObject(2, 'IMG_0002.JPG'));
      await start();

      client.emitAdded(2);
      await pumpEventQueue();

      expect(cubit.state.thumbnail, Uint8List.fromList([2]));
      expect(cubit.state.thumbnailTurns, 0);
    });

    test('a camera with upright thumbnails is not asked', () async {
      client
        ..thumbnailsUpright = true
        ..objects.add(cameraObject(2, 'IMG_0002.JPG'));
      await start(cache: cache);

      client.emitAdded(2);
      await pumpEventQueue();

      expect(cubit.state.thumbnailTurns, 0);
      expect(client.requestedOffsets[2], isNull);
    });
  });
}
