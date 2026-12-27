import 'package:bidi/bidi.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

/// Reorder the raw CTC text before composing combining marks.
String reorderVisual(String raw) {
  // Keep the reordering work bounded even for multi-character model tokens.
  if (raw.length > 8192) {
    throw const FormatException('Visual text line too long');
  }
  final text = raw.replaceAll(
    RegExp(r'[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]'),
    '',
  );
  final chars = text.runes.toList();
  bool isRtl(int c) => switch (getCharacterType(c)) {
    CharacterType.al || CharacterType.rtl => true,
    _ => false,
  };
  if (!chars.any(isRtl)) return unicode.nfc(text);

  // Approximate inverse BiDi like ICU's INVERSE_LIKE_DIRECT. Use one BMP
  // representative per letter to prevent Arabic shaping, ligatures and
  // composition from changing the number or order of source code points.
  int proxy(int c) => switch (getCharacterType(c)) {
    CharacterType.ltr => 0x41,
    CharacterType.al => 0x061f,
    CharacterType.rtl => 0x05d0,
    CharacterType.nonspacingMark => 0x034f,
    _ when c > 0xffff || getDecompositionMapping(c) != null => 0x3d,
    _ => c,
  };
  // For visual input either edge may be the start. Choose an RTL base if
  // either outermost strong letter is RTL, preserving LTR text around a
  // quoted RTL word. The algorithm drops the leading direction mark.
  bool strong(int c) => isRtl(c) || getCharacterType(c) == CharacterType.ltr;
  final rtl = isRtl(chars.firstWhere(strong)) || isRtl(chars.lastWhere(strong));
  final mapped = String.fromCharCodes([
    rtl ? 0x200f : 0x200e,
    ...chars.map(proxy),
  ]);
  final indexes = <int>[];
  final visual = logicalToVisual2(mapped, indexes, []).runes.iterator;
  final logical = StringBuffer();
  for (final offset in indexes) {
    visual.moveNext();
    final source = chars[offset - 1];
    // Keep mirrored brackets while restoring the exact original letters.
    logical.writeCharCode(source == proxy(source) ? visual.current : source);
  }
  return unicode.nfc(logical.toString());
}
