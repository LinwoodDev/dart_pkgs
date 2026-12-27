import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'handwriting_model.dart';
import 'runtime.dart';
import 'visual_order.dart';

part 'recognition_slot.dart';

typedef LoadedModel = ({HandwritingModel profile, Uint8List weights});

/// A line in drawing order. Only the method required by the model is called.
abstract interface class RecognitionLine {
  Float32List sampleStrokes({
    required int pointsPerUnit,
    required int maxPoints,
  });

  Future<({Uint8List pixels, int width})> rasterize({
    required int height,
    required int maxWidth,
    int widthMultiple = 1,
  });
}

/// Convert grayscale bytes to NCHW, with zero padding after normalization.
Float32List normalizeInk(Uint8List pixels, HandwritingModel model) {
  final channels = model.channels;
  final width = pixels.length ~/ model.height;
  if (width < 1 ||
      width > model.maxWidth ||
      pixels.length != width * model.height) {
    throw const FormatException('Unexpected raster dimensions');
  }
  final stride = width < model.minWidth ? model.minWidth : width;
  final plane = stride * model.height;
  final input = Float32List(plane * channels);
  for (var i = 0; i < pixels.length; i++) {
    final pixel = model.invert ? 255 - pixels[i] : pixels[i];
    final offset = width == stride ? i : (i ~/ width) * stride + i % width;
    input[offset] = (pixel / 255 - model.mean) / model.std;
  }
  for (var channel = 1; channel < channels; channel++) {
    input.setRange(channel * plane, (channel + 1) * plane, input);
  }
  return input;
}

/// Greedy CTC decoding. A blank separates consecutive identical letters.
/// Both [1, time, classes] and [time, 1, classes] have identical flat layouts.
String decodeHandwritingLine(
  ({Float32List data, List<int> shape}) output,
  HandwritingModel model,
) {
  final (:data, :shape) = output;
  final classes = model.vocabulary.length;
  final steps = switch (shape) {
    [1, final t, _] || [final t, 1, _] || [final t, _] => t,
    _ => 0,
  };
  if (steps <= 0 ||
      steps > model.maxWidth ||
      shape.last != classes ||
      data.length != steps * classes) {
    throw const FormatException('Unexpected CTC output dimensions');
  }
  final text = StringBuffer();
  var previous = model.blankIndex;
  for (var offset = 0; offset < data.length; offset += classes) {
    var best = 0;
    for (var i = 0; i < classes; i++) {
      final score = data[offset + i];
      if (!score.isFinite) throw const FormatException('Invalid CTC score');
      if (score > data[offset + best]) best = i;
    }
    if (best != model.blankIndex && best != previous) {
      text.write(model.vocabulary[best]);
    }
    previous = best;
  }
  final raw = text.toString().trim();
  return model.outputOrder == HandwritingOutputOrder.visual
      ? reorderVisual(raw)
      : raw;
}

const _timeLimit = Duration(minutes: 1);

Future<String> recognizeHandwriting(
  List<RecognitionLine> lines,
  LoadedModel model, {
  bool Function()? cancelled,
}) async {
  if (lines.isEmpty || cancelled?.call() == true) return '';
  return _slot.run(() async {
    if (cancelled?.call() == true) return '';
    final elapsed = Stopwatch()..start();
    final runtime = await openRecognitionRuntime(
      model.profile.format,
      model.weights,
    );
    try {
      return await _recognizeLines(
        lines,
        model.profile,
        runtime,
        elapsed,
        cancelled: cancelled,
      );
    } finally {
      await runtime.close();
    }
  }, manual: true);
}

/// One client per document. Only the lightweight profile is kept here. Model
/// bytes and the worker are shared across clients, and released when idle.
class BackgroundRecognition {
  final Future<LoadedModel> Function(String id) _load;
  String? _id;
  HandwritingModel? _profile;
  int _generation = 0;

  BackgroundRecognition(this._load);

  Future<HandwritingModel> prepare(String modelId) async {
    if (_id == modelId && _profile != null) return _profile!;
    final generation = ++_generation;
    _id = modelId;
    _profile = null;
    return _slot.run(() async {
      _check(generation);
      final model = await _slot.load(this, modelId);
      _check(generation);
      return _profile = model.profile;
    });
  }

  Future<String> recognize(RecognitionLine line) async {
    final generation = _generation;
    final id = _id;
    if (id == null || _profile == null) {
      throw StateError('Prepare a handwriting model first');
    }
    return _slot.run(() async {
      _check(generation);
      final model = await _slot.load(this, id);
      _check(generation);
      final elapsed = Stopwatch()..start();
      final runtime = await model.open();
      _check(generation);
      final text = await _recognizeLines(
        [line],
        model.profile,
        runtime,
        elapsed,
        cancelled: () => generation != _generation,
      );
      _check(generation);
      return text;
    });
  }

  void _check(int generation) {
    if (generation != _generation) throw _RecognitionCancelled();
  }

  void close() {
    _generation++;
    _id = null;
    _profile = null;
    _slot.release(this);
  }
}

/// One minute per selection (or individual indexing line), including startup.
Future<String> _recognizeLines(
  List<RecognitionLine> lines,
  HandwritingModel config,
  RecognitionRuntime runtime,
  Stopwatch elapsed, {
  bool Function()? cancelled,
}) async {
  Duration remaining() {
    final time = _timeLimit - elapsed.elapsed;
    if (time <= Duration.zero) throw TimeoutException('Recognition timed out');
    return time;
  }

  final result = <String>[];
  var charactersLeft = 1024 * 1024;
  for (final line in lines) {
    if (cancelled?.call() == true) return '';
    remaining();
    final Float32List input;
    final List<int> shape;
    switch (config.profile) {
      case 'ctc-strokes-v1':
        input = line.sampleStrokes(
          pointsPerUnit: config.pointsPerUnit,
          maxPoints: config.maxWidth,
        );
        shape = [input.length ~/ 3, 1, 3];
      case 'ctc-line-v1':
        final image = await line
            .rasterize(
              height: config.height,
              maxWidth: config.maxWidth,
              widthMultiple: config.widthMultiple,
            )
            .timeout(remaining());
        if (image.pixels.length != config.height * image.width) {
          throw const FormatException('Unexpected raster dimensions');
        }
        input = normalizeInk(image.pixels, config);
        final width = input.length ~/ (config.channels * config.height);
        shape = [1, config.channels, config.height, width];
      default:
        throw const FormatException('Unsupported handwriting profile');
    }
    if (cancelled?.call() == true) return '';
    final timeout = remaining();
    final scores = await runtime.run(input, shape).timeout(timeout);
    final text = decodeHandwritingLine(scores, config);
    charactersLeft -= text.length + 1;
    if (charactersLeft < 0) {
      throw const FormatException('Recognition result too large');
    }
    result.add(text);
    remaining();
  }
  return result.join('\n').trim();
}
