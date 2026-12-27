import 'dart:math';
import 'dart:typed_data';

import 'package:lw_handwriting/lw_handwriting.dart';
import 'package:test/test.dart';

void main() {
  test('keeps the jump to a late dot and counts it against the limit', () {
    const paths = <List<Point<double>>>[
      [Point(10, 10), Point(10, 30)],
      [Point(20, 5)],
    ];
    Float32List sample(int limit) =>
        sampleStrokeFeatures(paths, pointsPerUnit: 2, maxPoints: limit);
    expect(
      sample(4),
      Float32List.fromList([0, 0, 1, 0, .4, 0, 0, .4, 0, .4, -1, 1]),
    );
    expect(() => sample(3), throwsFormatException);
  });

  test('samples at equal arc lengths, skipping repeated points', () {
    const path = <Point<double>>[
      Point(0, 0),
      Point(0, 0),
      Point(3, 0),
      Point(10, 0),
      Point(10, 10),
      Point(10, 10),
    ];
    expect(sampleStrokeFeatures([path], pointsPerUnit: 1, maxPoints: 3), [
      0,
      0,
      1,
      1,
      0,
      0,
      0,
      1,
      0,
    ]);
  });

  test('horizontal ink uses the width as its unit', () {
    const path = <Point<double>>[Point(1, 2), Point(21, 2)];
    expect(sampleStrokeFeatures([path], pointsPerUnit: 1, maxPoints: 2), [
      0,
      0,
      1,
      1,
      0,
      0,
    ]);
  });
}
