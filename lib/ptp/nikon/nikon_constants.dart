abstract final class NikonOperation {
  /// Polled for events, as libgphoto2 does for Nikon bodies.
  static const getEvent = 0x90C7;
}

abstract final class NikonEvent {
  static const objectAdded = 0x4002;
  static const objectRemoved = 0x4003;
  static const storeAdded = 0x4004;
  static const storeRemoved = 0x4005;
  static const storageInfoChanged = 0x400C;
}
