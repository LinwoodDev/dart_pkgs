part of 'svg.dart';

/// Return null when a run cannot be drawn with a matching PDF font.
/// Weight is a CSS value between 100 and 900.
typedef PdfSvgTextResolver = Future<PdfSvgTextMetrics?> Function(
  String text,
  String? family,
  double size,
  int weight,
  PdfRgba color,
);

/// Metrics in untransformed SVG units. Provide TrueType data for embedded
/// fonts or a standard PDF font name for text covered by that font.
class PdfSvgTextMetrics {
  const PdfSvgTextMetrics({
    required this.width,
    required this.ascent,
    required this.descent,
    this.outline,
    this.image,
    this.fontData,
    this.fontName = 'Helvetica',
  }) : assert(outline == null || image == null);
  final double width, ascent, descent;
  final Uint8List? fontData;
  final String fontName;

  /// Glyph contours relative to the left baseline, in y-up SVG units.
  /// Supplying an outline emits a filled path without embedding a font.
  final PdfVectorPath? outline;

  /// Optional exact rendering for a run that needs font fallback or shaping.
  /// Its transform maps the unit square into y-up text baseline coordinates.
  final PdfDrawImage? image;
}

// Anchor a whole chunk (including relative tspan advances) at once, as in
// vector_graphics. An absolute position starts a new chunk.
class _TextLayout {
  _TextLayout(this.objects);
  final List<_Place> objects;
  final _pending = <void Function(double shift)>[];
  final _boxes = <PdfRect>[];
  double _x = 0, _y = 0, _origin = 0, _anchor = 0, _end = 0;
  var _matrix = const PdfAffineTransform.identity();

  void position(vg.TextPosition p) {
    if (p.reset || p.x != null || p.y != null) flush();
    _x = (p.x ?? (p.reset ? 0 : _x)) + (p.dx ?? 0);
    _y = (p.y ?? (p.reset ? 0 : _y)) + (p.dy ?? 0);
    _matrix = _affine(p.transform);
  }

  void add(vg.TextConfig config, PdfSvgTextMetrics metrics, PdfRgba color) {
    if (config.xAnchorMultiplier != _anchor) flush();
    if (_pending.isEmpty) {
      _origin = _x;
      _anchor = config.xAnchorMultiplier;
    }
    final x = _x, y = _y, matrix = _matrix;
    _pending.add((shift) {
      final baseline = matrix.multiply(
        PdfAffineTransform(1, 0, 0, -1, x - shift, y),
      );
      _boxes.add(
        baseline.transformRect(
          PdfRect(0, metrics.ascent, metrics.width, -metrics.descent),
        ),
      );
      objects.add((placement) {
        final transform = placement.multiply(baseline);
        final outline = metrics.outline;
        if (outline != null) {
          return PdfDrawPath(outline, fill: color, transform: transform);
        }
        final image = metrics.image;
        if (image != null) {
          return PdfDrawImage(
            image.rgba,
            width: image.width,
            height: image.height,
            transform: transform.multiply(image.transform),
          );
        }
        return PdfDrawText(
          config.text,
          fontSize: config.fontSize,
          fontName: metrics.fontName,
          fontData: metrics.fontData,
          color: color,
          transform: transform,
        );
      });
    });
    _x += metrics.width;
    _end = _x;
  }

  void flush() {
    final shift = (_end - _origin) * _anchor;
    for (final emit in _pending) {
      emit(shift);
    }
    _pending.clear();
  }

  bool fits(double width, double height) => _boxes.every(
    (b) => b.left >= 0 && b.bottom >= 0 && b.right <= width && b.top <= height,
  );
}
