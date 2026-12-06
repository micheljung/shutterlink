import 'dart:async';

import 'package:shutterlink/remote/remote_bluetooth.dart';
import 'package:shutterlink/remote/shutter_remote.dart';

/// Records clicks; the test drives the link.
class FakeShutterRemote implements ShutterRemote {
  FakeShutterRemote({this.link = RemoteLink.connected});

  final events = <String>[];
  final _links = StreamController<RemoteLink>.broadcast(sync: true);

  /// Clicks throw while set.
  bool failing = false;

  /// Each click takes this long to reach the camera.
  Duration clickTime = Duration.zero;

  /// Each click waits for this while set.
  Completer<void>? clickGate;

  /// Failing clicks report the button as possibly still held.
  bool failsHeld = false;

  @override
  String get name => 'EOS R';

  @override
  RemoteLink link;

  @override
  Stream<RemoteLink> get links => _links.stream;

  void setLink(RemoteLink link) {
    this.link = link;
    _links.add(link);
  }

  /// The next connects fail with this, as a refusing camera's would.
  RemoteException? connectError;

  @override
  Future<void> connect() async {
    if (link == RemoteLink.connected) return;
    events.add('connect');
    final error = connectError;
    if (error != null) {
      setLink(RemoteLink.refused);
      throw error;
    }
    setLink(RemoteLink.connected);
  }

  @override
  Future<void> disconnect() async {
    events.add('disconnect');
    setLink(RemoteLink.disconnected);
  }

  Future<void> _click(String event) async {
    if (clickTime > Duration.zero) await Future<void>.delayed(clickTime);
    await clickGate?.future;
    if (failing) {
      throw failsHeld
          ? ButtonHeldException('$event failed')
          : RemoteException('$event failed');
    }
    events.add(event);
  }

  @override
  Future<void> shoot() => _click('shoot');

  @override
  Future<void> openExposure() => _click('open');

  @override
  Future<void> closeExposure() => _click('close');

  @override
  bool canBulb = true;

  @override
  bool canShoot = true;

  @override
  bool canRecord = true;

  @override
  Future<void> toggleRecording() => _click('record');

  @override
  Future<void> wake() async => events.add('wake');
}

/// Finds [cameras] and hands out [remote] for any of them.
class FakeRemoteBluetooth implements RemoteBluetooth {
  FakeRemoteBluetooth({FakeShutterRemote? remote, this.cameras = const []})
    : remote = remote ?? FakeShutterRemote(link: RemoteLink.disconnected);

  final FakeShutterRemote remote;
  final List<RemoteCamera> cameras;
  final states$ = StreamController<BluetoothState>.broadcast();
  bool granted = true;

  @override
  Stream<BluetoothState> get states => states$.stream;

  @override
  Future<bool> requestAccess() async => granted;

  @override
  Future<void> openSettings() async {}

  @override
  Stream<List<RemoteCamera>> scan() => Stream.value(cameras);

  @override
  ShutterRemote remoteFor(RemoteCamera camera) => remote;
}
