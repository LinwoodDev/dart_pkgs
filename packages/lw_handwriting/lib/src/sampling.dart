import 'dart:math';
import 'dart:typed_data';

/// Samples stroke centerlines in drawing order for the ctc-strokes-v1 profile.
///
/// Each nonempty path contributes both endpoints (one sample for a dot).
/// Triples contain normalized x and y displacement from the previous point
/// and a flag set to 1 at the beginning of each stroke, including the first.
Float32List sampleStrokeFeatures(
  List<List<Point<double>>> paths, {
  required int pointsPerUnit,
  required int maxPoints,
}) {
  if (paths.isEmpty || paths.any((path) => path.isEmpty)) {
    throw const FormatException('Expected one or more nonempty strokes');
  }
  if (pointsPerUnit <= 0) {
    throw ArgumentError.value(pointsPerUnit, 'pointsPerUnit');
  }
  var previous = paths.first.first;
  var left = previous.x, right = previous.x;
  var top = previous.y, bottom = previous.y;
  for (final path in paths) {
    for (final p in path) {
      if (!p.x.isFinite || !p.y.isFinite) {
        throw const FormatException('Expected finite stroke coordinates');
      }
      left = min(left, p.x);
      right = max(right, p.x);
      top = min(top, p.y);
      bottom = max(bottom, p.y);
    }
  }
  // Rotation can leave a horizontal stroke with a tiny nonzero vertical span.
  final width = right - left, height = bottom - top;
  final unit = height > width * 1e-12
      ? height
      : width > 0
      ? width
      : 1.0;
  final features = <double>[];
  for (final path in paths) {
    final lengths = Float64List(path.length);
    for (var i = 1; i < path.length; i++) {
      lengths[i] = lengths[i - 1] + path[i].distanceTo(path[i - 1]);
    }
    final intervals = lengths.last * pointsPerUnit / unit;
    if (!intervals.isFinite ||
        intervals > maxPoints - features.length ~/ 3 - 1) {
      throw const FormatException('Stroke sequence exceeds model limit');
    }
    final count = intervals.ceil();
    var end = 1;
    for (var i = 0; i <= count; i++) {
      var point = path.first;
      if (i == count) {
        point = path.last;
      } else if (i > 0) {
        final target = i * lengths.last / count;
        while (end < lengths.length - 1 && lengths[end] < target) {
          end++;
        }
        final start = lengths[end - 1];
        final fraction = (target - start) / (lengths[end] - start);
        point = path[end - 1] + (path[end] - path[end - 1]) * fraction;
      }
      features
        ..add((point.x - previous.x) / unit)
        ..add((point.y - previous.y) / unit)
        ..add(i == 0 ? 1 : 0);
      previous = point;
    }
  }
  return Float32List.fromList(features);
}
