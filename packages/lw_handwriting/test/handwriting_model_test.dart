import 'package:lw_handwriting/lw_handwriting.dart';
import 'package:test/test.dart';

void main() {
  const model = HandwritingModel(
    vocabulary: ['ä', '', '漢', ' '],
    blankIndex: 1,
    height: 64,
    maxWidth: 1024,
    widthMultiple: 4,
    mean: 0,
    std: 1,
    invert: true,
    languages: ['de', 'zh'],
    license: 'Apache-2.0',
  );
  test('stroke profile preserves format and sampling settings', () {
    const strokes = HandwritingModel(
      format: 'other',
      profile: 'ctc-strokes-v1',
      height: 1,
      maxWidth: 8192,
      pointsPerUnit: 24,
      vocabulary: ['', 'a'],
    );
    expect(HandwritingModel.fromJson(strokes.toJson()), strokes);
    for (final change in [
      {'height': 2},
      {'channels': 3},
      {'maxWidth': 8193},
      {'widthMultiple': 2},
      {'pointsPerUnit': 0},
      {'pointsPerUnit': 4.5},
      {'pointsPerUnit': 257},
    ]) {
      expect(
        () => HandwritingModel.fromJson({...strokes.toJson(), ...change}),
        throwsFormatException,
      );
    }
  });

  test('rejects malformed, oversized and incompatible manifests', () {
    for (final change in [
      {'profile': 'unknown'},
      {'outputOrder': 'unknown'},
      {'channels': 2},
      {'minWidth': 4096},
      {'minWidth': 3.5},
      {'task': 'other'},
      {'format': ' '},
      {'height': -1},
      {'height': 64.5},
      {'height': 512, 'maxWidth': 8192},
      {'widthMultiple': 0},
      {'widthMultiple': 3},
      {'std': 0},
      {'blankIndex': 4},
      {
        'vocabulary': ['', 'a' * 65],
      },
      {
        'vocabulary': [''],
      },
      {
        'vocabulary': [null, 'A'],
      },
    ]) {
      expect(
        () => HandwritingModel.fromJson({...model.toJson(), ...change}),
        throwsA(anyOf(isA<FormatException>(), isA<TypeError>())),
        reason: '$change',
      );
    }
  });
}
