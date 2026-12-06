/// Fires a camera's shutter over PTP, so a cable can stand in for a remote.
abstract interface class ShutterControl {
  /// Takes one photo at the camera's own shutter speed. Completes once the
  /// camera accepted the command, not when the exposure ended. Throws
  /// [ShutterHeldException] when the button may be left pressed.
  Future<void> capture();

  /// Whether [capture] works on this camera.
  bool get supportsPhoto;

  /// Whether [bulbStart] and [bulbEnd] work on this camera.
  bool get supportsBulb;

  /// Opens a BULB exposure; the camera must be on BULB. Throws
  /// [ShutterHeldException] when it failed but may have opened one.
  Future<void> bulbStart();

  /// Closes the exposure [bulbStart] opened, or lets go of a button
  /// [ShutterHeldException] reported.
  Future<void> bulbEnd();
}

/// The command failed and the camera may still hold the shutter button,
/// so an exposure may be running until [ShutterControl.bulbEnd] succeeds.
class ShutterHeldException implements Exception {
  const ShutterHeldException(this.cause);

  final Object cause;

  @override
  String toString() => 'ShutterHeldException($cause)';
}
