@TestOn('vm')
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:lw_handwriting/lw_handwriting.dart';
import 'package:test/test.dart';

import 'onnx_fixture.dart';

void main() {
  test('runs different line widths in a single session', () async {
    final runtime = await openRecognitionRuntime('onnx', flattenModel());
    addTearDown(runtime.close);
    for (final width in [3, 5]) {
      final pixels = Float32List.fromList(
        List.generate(width * 2, (i) => i / 2),
      );
      final result = await runtime.run(pixels, [1, 1, 2, width]);
      expect(result.shape, [2, width]);
      expect(result.data, pixels);
    }
  });

  test('reports invalid weights during worker startup', () async {
    await expectLater(
      openRecognitionRuntime('onnx', Uint8List(3)),
      throwsA(isA<RemoteError>()),
    );
  });

  test('reports incompatible input shapes during inference', () async {
    final runtime = await openRecognitionRuntime('onnx', flattenModel());
    addTearDown(runtime.close);
    await expectLater(
      runtime.run(Float32List(9), [1, 1, 3, 3]),
      throwsA(isA<RemoteError>()),
    );
  });
}
