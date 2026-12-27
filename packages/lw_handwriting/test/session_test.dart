@TestOn('vm')
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:lw_handwriting/lw_handwriting.dart';
import 'package:onnx_runtime_dart/onnx_proto.dart';
import 'package:test/test.dart';

import 'onnx_fixture.dart';

class _Line implements RecognitionLine {
  const _Line();
  @override
  Float32List sampleStrokes({
    required int pointsPerUnit,
    required int maxPoints,
  }) => sampleStrokeFeatures(
    const [
      [Point(0.0, 0.0), Point(10.0, 0.0), Point(10.0, 10.0)],
    ],
    pointsPerUnit: pointsPerUnit,
    maxPoints: maxPoints,
  );
  @override
  Future<({Uint8List pixels, int width})> rasterize({
    required int height,
    required int maxWidth,
    int widthMultiple = 1,
  }) => throw UnsupportedError('Stroke test');
}

LoadedModel _strokeModel() {
  // An identity graph treats dx, dy and pen-down as the three CTC scores.
  final model = ModelProto.fromBuffer(flattenModel());
  final graph = model.graph;
  graph.node.single
    ..opType = 'Identity'
    ..attribute.clear();
  final dims = graph.input.single.type.tensorType.shape.dim;
  dims[0] = dims.removeLast();
  dims[2].dimValue = dims[1].dimValue * 3;
  graph.output.single.type = graph.input.single.type;
  const profile = HandwritingModel(
    profile: 'ctc-strokes-v1',
    height: 1,
    maxWidth: 256,
    vocabulary: ['x', 'y', ''],
    blankIndex: 2,
  );
  final weights = model.writeToBuffer();

  return (profile: profile, weights: weights);
}

void main() {
  const ink = [_Line()];
  var loads = 0;
  Future<LoadedModel> load(String id) async {
    loads++;
    return _strokeModel();
  }

  setUp(() => loads = 0);
  test(
    'a stroke profile passes ordered pen movements to the runtime',
    () async {
      final data = _strokeModel();
      final (:profile, :weights) = data;
      validateModelPayload(profile, weights);
      expect(
        () => validateModelPayload(
          profile.copyWith(profile: 'ctc-line-v1'),
          weights,
        ),
        throwsFormatException,
      );
      expect(await recognizeHandwriting(ink, data), 'xy');
    },
  );

  test(
    'one shared session yields to a selection before the next line',
    () async {
      final first = BackgroundRecognition(load);
      final second = BackgroundRecognition(load);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.prepare('id');
      await second.prepare('id');
      final line = ink.single;
      expect(await first.recognize(line), 'xy');
      expect(await second.recognize(line), 'xy');
      expect(loads, 1);

      final order = <String>[];
      Future<void> record(String label, Future<String> result) async {
        expect(await result, 'xy');
        order.add(label);
      }

      await Future.wait([
        record('running', first.recognize(line)),
        record('queued', second.recognize(line)),
        record('manual', recognizeHandwriting(ink, _strokeModel())),
      ]);
      expect(order, ['running', 'manual', 'queued']);
      expect(loads, 2);
    },
  );

  test('cancelling queued work preserves the active session', () async {
    final active = BackgroundRecognition(load);
    final queued = BackgroundRecognition(load);
    addTearDown(active.close);
    await active.prepare('id');
    final line = ink.single;
    final running = active.recognize(line);
    final cancelled = expectLater(queued.prepare('id'), throwsStateError);
    queued.close();
    expect(await running, 'xy');
    await cancelled;
    expect(await active.recognize(line), 'xy');
    expect(loads, 1);
  });

  test('unused weights expire and closed clients can prepare again', () {
    fakeAsync((clock) {
      final first = BackgroundRecognition(load);
      final second = BackgroundRecognition(load);
      first.prepare('id').then((_) => first.prepare('id'));
      clock.flushMicrotasks();
      expect(loads, 1);
      clock.elapse(const Duration(seconds: 11));
      second.prepare('id');
      clock.flushMicrotasks();
      expect(loads, 2);
      first.close();
      second.close();
      expect(first.recognize(ink.single), throwsStateError);
      first.prepare('id');
      clock.flushMicrotasks();
      expect(loads, 3);
      first.close();
    });
  });
}
