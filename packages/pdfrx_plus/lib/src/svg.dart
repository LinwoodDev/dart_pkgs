import 'dart:convert';
import 'dart:typed_data';

import 'package:pdfrx_engine/pdfrx_engine.dart' show PdfRect;
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vg;

import 'models.dart';

part 'svg_gradient.dart';
part 'svg_text.dart';

typedef _Place = PdfObjectCommand Function(PdfAffineTransform matrix);

PdfAffineTransform _affine(vg.AffineMatrix? m) => m == null
    ? const PdfAffineTransform.identity()
    : PdfAffineTransform(m.a, m.b, m.c, m.d, m.e, m.f);

/// A reusable SVG drawing in top-left, y-down viewport coordinates.
/// Normalize CSS before parsing, just as for flutter_svg.
class PdfSvg {
  PdfSvg._(
    this.width,
    this.height,
    this._objects,
    this.segmentCount,
    this.fitsViewport,
  );

  final double width, height;
  final List<_Place> _objects;

  /// Number of path segments and text characters emitted per placement.
  final int segmentCount;

  /// Checks control points and measured text bounds, excluding stroke width.
  final bool fitsViewport;

  static vg.VectorInstructions? _parse(String svg) {
    try {
      return vg.parseWithoutOptimizers(svg, warningsAsErrors: true);
    } catch (_) {
      // The compiler reports unsupported SVG features as well as parse errors.
      return null;
    }
  }

  /// Returns null for unsupported drawings, including text without a font
  /// resolver. Use [tryParseWithText] for SVG labels.
  static PdfSvg? tryParse(String svg) {
    final drawing = _parse(svg);
    if (drawing == null || drawing.text.isNotEmpty) {
      return null;
    }
    return _compile(drawing, const {});
  }

  /// Resolve only the fonts and metrics actually needed for this graphic.
  static Future<PdfSvg?> tryParseWithText(
    String svg, {
    required PdfSvgTextResolver resolveText,
  }) async {
    final drawing = _parse(svg);
    if (drawing == null) {
      return null;
    }
    final runs = <(int, int), PdfSvgTextMetrics>{};
    for (final command in drawing.commands) {
      if (command.type != vg.DrawCommandType.text) continue;
      final key = (command.objectId!, command.paintId!);
      if (runs.containsKey(key)) continue;
      final config = drawing.text[key.$1];
      final paint = drawing.paints[key.$2];
      if (paint.stroke != null ||
          paint.fill == null ||
          paint.fill!.shader != null) {
        return null;
      }
      if (config.decoration != vg.TextDecoration.none ||
          !config.fontSize.isFinite ||
          config.fontSize <= 0) {
        return null;
      }
      final metrics = await resolveText(
        config.text,
        config.fontFamily,
        config.fontSize,
        (config.fontWeight.index + 1) * 100,
        _color(paint.fill!.color)!,
      );
      if (metrics == null ||
          !metrics.width.isFinite ||
          !metrics.ascent.isFinite ||
          !metrics.descent.isFinite ||
          metrics.width < 0) {
        return null;
      }
      runs[key] = metrics;
    }
    return _compile(drawing, runs);
  }

  static PdfSvg? _compile(
    vg.VectorInstructions drawing,
    Map<(int, int), PdfSvgTextMetrics> runs,
  ) {
    final width = drawing.width, height = drawing.height;
    if (!width.isFinite ||
        !height.isFinite ||
        width <= 0 ||
        height <= 0 ||
        drawing.commands.isEmpty) {
      return null;
    }

    final objects = <_Place>[];
    final text = _TextLayout(objects);
    var fits = true, count = 0;
    for (final command in drawing.commands) {
      if (command.patternId != null) {
        return null;
      }
      final id = command.objectId;
      if (id == null) {
        return null;
      }
      if (command.type == vg.DrawCommandType.textPosition) {
        text.position(drawing.textPositions[id]);
        continue;
      }
      if (command.type != vg.DrawCommandType.path &&
          command.type != vg.DrawCommandType.text) {
        return null;
      }
      final paint = drawing.paints[command.paintId!];
      if (paint.blendMode != vg.BlendMode.srcOver ||
          paint.filterBlurX != null ||
          paint.filterBlurY != null) {
        return null;
      }
      final fill = paint.fill, stroke = paint.stroke;
      if (command.type == vg.DrawCommandType.text) {
        if (stroke != null || fill == null || fill.shader != null) {
          return null;
        }
        final config = drawing.text[id];
        text.add(config, runs[(id, command.paintId!)]!, _color(fill.color)!);
        count += config.text.length;
        continue;
      }
      text.flush();
      final source = drawing.paths[id];
      if (source.commands.firstOrNull is! vg.MoveToCommand) {
        return null;
      }
      final b = source.bounds();
      if (!b.left.isFinite ||
          !b.top.isFinite ||
          !b.right.isFinite ||
          !b.bottom.isFinite) {
        return null;
      }
      if (b.left < 0 || b.top < 0 || b.right > width || b.bottom > height) {
        fits = false;
      }
      final weight = stroke?.width ?? 1;
      if ((stroke == null && fill == null) ||
          stroke?.miterLimit != null ||
          !weight.isFinite ||
          weight <= 0) {
        return null;
      }
      count += source.commands.length;
      final solid = fill?.shader == null && stroke?.shader == null;
      // Preserve fill-before-stroke order even when only one uses a shader.
      if (solid) {
        objects.add(_solid(source, fill, stroke));
        continue;
      }
      for (final isStroke in [false, true]) {
        if (isStroke ? stroke == null : fill == null) continue;
        final shader = isStroke ? stroke!.shader : fill!.shader;
        if (shader == null) {
          objects.add(
            _solid(source, isStroke ? null : fill, isStroke ? stroke : null),
          );
          continue;
        }
        final alpha = isStroke ? stroke!.color.a : fill!.color.a;
        final Uint8List bytes;
        try {
          final data = _gradientPage(
            width,
            height,
            source,
            shader,
            alpha,
            stroke: isStroke ? stroke : null,
          );
          if (data == null) {
            return null;
          }
          bytes = data;
        } on FormatException {
          return null;
        }
        objects.add(
          (matrix) => PdfPlacePage(
            bytes,
            pageIndex: 0,
            transform: matrix,
            copyAnnotations: false,
          ),
        );
      }
    }
    text.flush();
    if (objects.isEmpty) {
      return null;
    }
    return PdfSvg._(
      width,
      height,
      objects,
      count,
      fits && text.fits(width, height),
    );
  }

  /// Maps viewport coordinates into PDF user space, preserving drawing order.
  /// By default the bottom left of the SVG is placed at the PDF origin.
  List<PdfObjectCommand> draw({PdfAffineTransform? transform}) {
    final matrix = transform ?? PdfAffineTransform(1, 0, 0, -1, 0, height);
    return [for (final place in _objects) place(matrix)];
  }

  static _Place _solid(vg.Path source, vg.Fill? fill, vg.Stroke? stroke) {
    final path = _path(source);
    return (matrix) => PdfDrawPath(
      path,
      fill: _color(fill?.color),
      stroke: _color(stroke?.color),
      strokeWidth: stroke?.width ?? 1,
      lineCap: (stroke?.cap ?? vg.StrokeCap.butt).index,
      lineJoin: (stroke?.join ?? vg.StrokeJoin.miter).index,
      evenOdd: source.fillType == vg.PathFillType.evenOdd,
      transform: matrix,
    );
  }

  static PdfRgba? _color(vg.Color? color) =>
      color == null ? null : PdfRgba(color.r, color.g, color.b, color.a);

  static PdfVectorPath _path(vg.Path source) {
    final path = PdfVectorPath();
    for (final command in source.commands) {
      switch (command) {
        case vg.MoveToCommand():
          path.moveTo(command.x, command.y);
        case vg.LineToCommand():
          path.lineTo(command.x, command.y);
        case vg.CubicToCommand():
          path.cubicTo(
            command.x1,
            command.y1,
            command.x2,
            command.y2,
            command.x3,
            command.y3,
          );
        case vg.CloseCommand():
          path.close();
        default:
          throw UnsupportedError('Unknown SVG command: $command');
      }
    }
    return path;
  }
}
