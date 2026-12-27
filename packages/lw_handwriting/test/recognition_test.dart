import 'dart:typed_data';

import 'package:lw_handwriting/lw_handwriting.dart';
import 'package:onnx_runtime_dart/onnx_proto.dart';
import 'package:test/test.dart';

import 'onnx_fixture.dart';

void main() {
  const config = HandwritingModel(
    height: 2,
    maxWidth: 12,
    blankIndex: 1,
    vocabulary: ['ä', '', '漢'],
  );

  test('normalizes and optionally inverts grayscale pixels', () {
    final pixels = Uint8List.fromList([0, 255]);
    expect(normalizeInk(pixels, config), [-1, 1]);
    expect(
      normalizeInk(pixels, config.copyWith(invert: true, mean: 0, std: 1)),
      [1, 0],
    );
  });

  test('CTC decodes Unicode repeats separated by blanks', () {
    // Two consecutive ä predictions, blank, ä, 漢.
    final data = Float32List.fromList([
      1,
      0,
      0,
      1,
      0,
      0,
      0,
      1,
      0,
      1,
      0,
      0,
      0,
      0,
      1,
    ]);
    for (final shape in [
      [1, 5, 3],
      [5, 1, 3],
      [5, 3],
    ]) {
      expect(decodeHandwritingLine((data: data, shape: shape), config), 'ää漢');
    }
    for (final shape in [
      [1, 3, 5],
      [2, 5, 3],
      [4, 3],
      <int>[],
    ]) {
      expect(
        () => decodeHandwritingLine((data: data, shape: shape), config),
        throwsFormatException,
      );
    }
    data[2] = double.nan;
    expect(
      () => decodeHandwritingLine((data: data, shape: [5, 3]), config),
      throwsFormatException,
    );
  });

  test(
    'visual CTC output keeps numbers and embedded LTR text in reading order',
    () {
      String decode(String token, {bool visual = true}) {
        final model = HandwritingModel.fromJson({
          'profile': 'ctc-line-v1',
          'height': 48,
          'maxWidth': 320,
          'vocabulary': ['', token],
          if (visual) 'outputOrder': 'visual',
        });
        return decodeHandwritingLine((
          data: Float32List.fromList([0, 1]),
          shape: [1, 1, 2],
        ), model);
      }

      expect(decode('مرحبا 12', visual: false), 'مرحبا 12');
      expect(decode('123 ًابحرم'), 'مرحباً 123');
      expect(decode('١٢ ابحرم'), 'مرحبا ١٢');
      expect(decode('(v2) םולש'), 'שלום (v2)');
      expect(decode('abc םולש xyz'), 'abc שלום xyz');
      expect(decode('👋 ابحرم'), 'مرحبا 👋');
      expect(decode('Cafe\u0301'), 'Café');
    },
  );

  test('RGB input pads each normalized row and preserves wide images', () {
    const model = HandwritingModel(
      channels: 3,
      minWidth: 320,
      height: 48,
      maxWidth: 3200,
      vocabulary: ['', 'x'],
    );
    for (final width in [2, 321]) {
      final pixels = Uint8List(width * 48)..[width] = 255;
      final input = normalizeInk(pixels, model);
      final stride = width < 320 ? 320 : width;
      expect(input, hasLength(stride * 48 * 3));
      for (var c = 0; c < 3; c++) {
        final start = c * stride * 48;
        expect(input[start], -1);
        expect(input[start + stride - 1], width == 2 ? 0 : -1);
        expect(input[start + stride], 1);
      }
    }
  });

  test('fixed ONNX dimensions must match the raster profile', () {
    final model = ModelProto.fromBuffer(flattenModel());
    final dims = model.graph.input.single.type.tensorType.shape.dim;
    dims.last.dimValue = dims[2].dimValue;
    final weights = model.writeToBuffer();
    final fixed = config.copyWith(maxWidth: 2, widthMultiple: 2);
    validateModelPayload(fixed, weights);
    for (final mismatch in [
      fixed.copyWith(height: 8),
      fixed.copyWith(widthMultiple: 1),
      config.copyWith(widthMultiple: 12),
    ]) {
      expect(
        () => validateModelPayload(mismatch, weights),
        throwsFormatException,
      );
    }
  });

  test('wide RGB lines require dynamic time and a fixed class count', () {
    final wide = HandwritingModel(
      channels: 3,
      height: 48,
      minWidth: 320,
      maxWidth: 3200,
      vocabulary: List.filled(3000, 'a'),
    );
    final model = ModelProto.fromBuffer(flattenModel());
    final graph = model.graph;
    final dims = graph.input.single.type.tensorType.shape.dim;
    final scores = graph.output.single.type.tensorType.shape.dim;
    final one = dims.first.dimValue;
    dims[2].dimValue = one * wide.height;
    scores.first.dimValue = one;
    scores[1].dimParam = 'time';
    scores.add(
      TensorShapeProto_Dimension(dimValue: one * wide.vocabulary.length),
    );
    void validate() => validateModelPayload(wide, model.writeToBuffer());
    expect(validate, throwsFormatException);
    dims[1].dimValue = one * 3;
    validate();
    expect(
      () => validateModelPayload(
        wide.copyWith(minWidth: 3000),
        model.writeToBuffer(),
      ),
      throwsFormatException,
    );

    graph.node.single.input[0] = 'squared';
    graph.node.insert(
      0,
      NodeProto(opType: 'Pow', input: ['x', 'power'], output: ['squared']),
    );
    graph.initializer.add(
      TensorProto(name: 'power', dataType: 1, floatData: [2]),
    );
    validate();
    graph.initializer.single.dims.add(one);
    expect(validate, throwsFormatException);
    graph.initializer.single.dims.clear();
    scores[1].dimValue = one * 32;
    expect(validate, throwsFormatException);
    scores[1].dimParam = 'time';
    scores.last.dimParam = 'classes';
    expect(validate, throwsFormatException);
  });

  test('bounds allocation shapes in raw and inline ONNX constants', () {
    final model = ModelProto.fromBuffer(flattenModel());
    final graph = model.graph;
    final two = graph.input.single.type.tensorType.shape.dim[2].dimValue;
    final shape = TensorProto(name: 'shape', dims: [two], dataType: 7);
    graph.initializer.add(shape);
    graph.node.single
      ..opType = 'ConstantOfShape'
      ..input[0] = 'shape'
      ..attribute.clear();
    void validate() => validateModelPayload(config, model.writeToBuffer());
    shape.int64Data.addAll([two, two]);
    validate();
    shape.int64Data[0] = two * 20000000;
    expect(validate, throwsFormatException);
    shape.int64Data.clear();
    final bytes = ByteData(16)
      ..setUint32(0, 8192, Endian.little)
      ..setUint32(8, 8192, Endian.little);
    shape.rawData = bytes.buffer.asUint8List();
    expect(validate, throwsFormatException);
  });

  test('rejects custom operations, control loops and external data', () {
    for (final change in <void Function(GraphProto)>[
      (graph) => graph.node.single.domain = 'custom',
      (graph) => graph.node.single.opType = 'Loop',
      (graph) => graph.initializer.add(
        TensorProto(dataLocation: TensorProto_DataLocation.EXTERNAL),
      ),
      (graph) => graph.node.single.attribute.add(
        AttributeProto(
          t: TensorProto(dataLocation: TensorProto_DataLocation.EXTERNAL),
        ),
      ),
    ]) {
      final model = ModelProto.fromBuffer(flattenModel());
      change(model.graph);
      expect(
        () => validateModelPayload(config, model.writeToBuffer()),
        throwsFormatException,
      );
    }
  });
}
