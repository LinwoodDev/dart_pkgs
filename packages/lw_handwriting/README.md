# lw_handwriting

Offline recognition of individual text lines on the Dart VM and web.
Supply your own trusted model and vocabulary. The package includes no trained
weights and has no Flutter dependency.

## Input and recognition

Implement `RecognitionLine` on your line type. Recognition calls only the
method for the chosen profile.

* For `ctc-strokes-v1`, call `sampleStrokeFeatures` with lists of
  `Point<double>` in drawing order. The model receives normalized pen movements.
* For `ctc-line-v1`, rasterize the line into grayscale pixels with the requested
  height, maximum width and width alignment. Use dark ink on a light background.
  Set `channels: 3` for RGB models. The runtime copies normalized pixels into
  three identical planes. Set `minWidth` to pad shorter lines with zeros after
  normalization. Grayscale models default to one plane and no extra padding.

Use `outputOrder: HandwritingOutputOrder.visual` for models trained to emit
characters from left to right across the image. The decoder estimates logical
order for bidirectional text before NFC normalization. Mixed scripts and
punctuation can be ambiguous. The default `logical` preserves token order.

```dart
import 'dart:typed_data';
import 'package:lw_handwriting/lw_handwriting.dart';

Future<String> readLines(
  List<RecognitionLine> lines,
  Map<String, dynamic> manifest,
  Uint8List weights,
) async {
  final profile = HandwritingModel.fromJson(manifest);
  validateModelPayload(profile, weights);
  return recognizeHandwriting(lines, (profile: profile, weights: weights));
}
```

For repeated requests, construct `BackgroundRecognition` with a loader
returning validated models. Use unique content IDs across all clients.
Call `prepare(id)`, then `recognize(line)` for each line and `close()` when
finished. Background clients share an idle session. Manual requests have
priority between lines. On web the worker can take ownership of the input
buffers, so each load must return fresh bytes.

## Web setup

Copy `web/recognition.js` into `pkg/` relative to the application base URL.
Place the following files from `onnxruntime-web` 1.23.2 in the same directory
and distribute the runtime's license with your application.

* `ort.wasm.min.mjs`
* `ort-wasm-simd-threaded.mjs`
* `ort-wasm-simd-threaded.wasm`

Serve the modules as JavaScript and the Wasm file as `application/wasm`.

## Limitations

Validate models before use. The checks restrict supported operators, shapes
and output sizes. They cannot bound every intermediate allocation. Workers
and isolates keep inference off the UI thread and do not provide an OS sandbox.
