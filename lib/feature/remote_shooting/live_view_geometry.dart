import 'dart:math';

import 'package:flutter/painting.dart';

import '../../ptp/remote_control.dart';

/// How far a pinch must go past the viewer's limit to change the camera's
/// zoom, so a pinch that only reaches the limit leaves it alone.
const cameraZoomOvershoot = 1.2;

/// Where an [image] shown with [BoxFit.contain] lies in a [box].
Rect containedRect(Size box, Size image) {
  final fitted = applyBoxFit(BoxFit.contain, image, box);
  return Alignment.center.inscribe(fitted.destination, Offset.zero & box);
}

/// The point of the live-view [image] at [position] in a [box] that shows
/// it with [BoxFit.contain]; null in the bars beside it or without an image.
NormalizedPoint? liveViewPointAt(Offset position, Size box, Size image) {
  if (image.isEmpty || box.isEmpty) return null;
  final rect = containedRect(box, image);
  if (!rect.contains(position)) return null;
  return NormalizedPoint(
    ((position.dx - rect.left) / rect.width).clamp(0, 1),
    ((position.dy - rect.top) / rect.height).clamp(0, 1),
  );
}

/// The viewer scale that shows the live-view [image] in a [box] at one
/// image pixel per screen pixel; at least 1, as the viewer never shrinks.
double oneToOneScale(Size box, Size image, double devicePixelRatio) {
  if (image.isEmpty || box.isEmpty) return 1;
  final shown = containedRect(box, image).width * devicePixelRatio;
  return max(1, image.width / shown);
}

/// The camera zoom level a pinch asks for, or null to keep [current].
///
/// The viewer magnifies the frame itself up to [maxViewerScale] (1:1).
/// A pinch that ends wanting [wantedScale], more than [cameraZoomOvershoot]
/// past that, steps the camera to the next of [levels]; one that wants less
/// than 1 by as much steps it back.
int? cameraZoomAfterPinch({
  required List<int> levels,
  required int current,
  required double wantedScale,
  required double maxViewerScale,
}) {
  final index = levels.indexOf(current);
  if (index < 0) return null;
  if (wantedScale > maxViewerScale * cameraZoomOvershoot &&
      index + 1 < levels.length) {
    return levels[index + 1];
  }
  if (wantedScale < 1 / cameraZoomOvershoot && index > 0) {
    return levels[index - 1];
  }
  return null;
}
