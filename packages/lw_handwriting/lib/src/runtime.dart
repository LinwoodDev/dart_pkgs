import 'dart:typed_data';

import 'handwriting_model.dart';
import 'onnx_validation.dart';
import 'runtime_native.dart'
    if (dart.library.js_interop) 'runtime_web.dart'
    as onnx;

export 'onnx_validation.dart' show maxScoreCount;

typedef _Backend = ({
  void Function(HandwritingModel, Uint8List) validate,
  Future<RecognitionRuntime> Function(Uint8List) open,
});

// Model files can only select a built-in backend.
const _runtimes = <String, _Backend>{
  'onnx': (validate: validateOnnx, open: onnx.openRuntime),
};

/// Whether a built-in runtime handles this format.
bool supportsModelFormat(String format) => _runtimes.containsKey(format);

_Backend _backend(String format) =>
    _runtimes[format] ??
    (throw FormatException('Unsupported model format: $format'));

/// Check the profile and graph before accepting a model from a trusted source.
/// Dynamic tensor sizes may still exceed the available memory during inference.
void validateModelPayload(HandwritingModel config, Uint8List weights) {
  config.validate();
  _backend(config.format).validate(config, weights);
}

/// Open weights already checked by [validateModelPayload].
/// Web callers must serve the module worker at `pkg/recognition.js` relative to
/// the document base URL. Opening a session may transfer ownership of [weights].
Future<RecognitionRuntime> openRecognitionRuntime(
  String format,
  Uint8List weights,
) => _backend(format).open(weights);

/// A session processes one line at a time. Always call [close] when done.
abstract interface class RecognitionRuntime {
  Future<({Float32List data, List<int> shape})> run(
    Float32List input,
    List<int> shape,
  );

  Future<void> close();
}
