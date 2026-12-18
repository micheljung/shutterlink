import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/feature/remote_shooting/live_view_geometry.dart';
import 'package:shutterlink/ptp/remote_control.dart';

void main() {
  group('liveViewPointAt', () {
    // A 3:2 frame in a 400 x 100 box shows as 150 x 100, from x = 125.
    const box = Size(400, 100);
    const image = Size(960, 640);

    test('maps the shown frame to 0..1 from its top left', () {
      expect(
        liveViewPointAt(const Offset(200, 50), box, image),
        NormalizedPoint.center,
      );
      expect(
        liveViewPointAt(const Offset(125, 0), box, image),
        const NormalizedPoint(0, 0),
      );
      final point = liveViewPointAt(const Offset(162.5, 75), box, image)!;
      expect(point.x, closeTo(0.25, 1e-9));
      expect(point.y, closeTo(0.75, 1e-9));
    });

    test('a tap in the bars beside the frame is no point', () {
      expect(liveViewPointAt(const Offset(100, 50), box, image), isNull);
      expect(liveViewPointAt(const Offset(300, 50), box, image), isNull);
    });

    test('a frame letterboxed top and bottom', () {
      // 960 x 640 in 300 x 400 shows as 300 x 200, from y = 100.
      final point = liveViewPointAt(
        const Offset(75, 250),
        const Size(300, 400),
        image,
      )!;
      expect(point.x, closeTo(0.25, 1e-9));
      expect(point.y, closeTo(0.75, 1e-9));
      expect(
        liveViewPointAt(const Offset(150, 50), const Size(300, 400), image),
        isNull,
      );
    });

    test('nothing to point at without a frame or a box', () {
      expect(liveViewPointAt(Offset.zero, box, Size.zero), isNull);
      expect(liveViewPointAt(Offset.zero, Size.zero, image), isNull);
    });
  });

  group('oneToOneScale', () {
    test('is where one frame pixel fills one screen pixel', () {
      // 960 px shown 240 logical px wide at 2x: 480 screen px, so 2x.
      expect(oneToOneScale(const Size(240, 400), const Size(960, 640), 2), 2);
    });

    test('is never below 1', () {
      expect(oneToOneScale(const Size(800, 600), const Size(96, 64), 3), 1);
      expect(oneToOneScale(Size.zero, const Size(96, 64), 3), 1);
    });
  });

  group('cameraZoomAfterPinch', () {
    const levels = [1, 5, 10];

    int? after(int current, double wanted) => cameraZoomAfterPinch(
      levels: levels,
      current: current,
      wantedScale: wanted,
      maxViewerScale: 2,
    );

    test('past 1:1 by enough, the camera zooms one step in', () {
      expect(after(1, 2 * cameraZoomOvershoot + 0.01), 5);
      expect(after(5, 10), 10);
    });

    test('reaching 1:1 only, or past the last level, keeps the zoom', () {
      expect(after(1, 2), isNull);
      expect(after(10, 10), isNull);
    });

    test('pinching below the frame by enough steps back', () {
      expect(after(10, 0.5), 5);
      expect(after(5, 0.5), 1);
      expect(after(1, 0.5), isNull);
      expect(after(5, 0.9), isNull);
    });

    test('an unknown level keeps the zoom', () {
      expect(after(3, 10), isNull);
    });
  });
}
