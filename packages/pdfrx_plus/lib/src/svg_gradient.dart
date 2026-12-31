part of 'svg.dart';

// PDFium can place forms but has no public constructor for shading objects.
// Wrap one generated shading in a transparent page for PdfPlacePage. Only
// numbers and fixed PDF syntax enter this stream, never SVG strings or IDs.
Uint8List? _gradientPage(
  double width,
  double height,
  vg.Path path,
  vg.Gradient gradient,
  int opacity, {
  vg.Stroke? stroke,
}) {
  final colors = gradient.colors, offsets = gradient.offsets;
  if (gradient.tileMode != vg.TileMode.clamp ||
      colors == null ||
      offsets == null ||
      colors.length < 2 ||
      colors.length != offsets.length) {
    return null;
  }

  final stops = <(double, vg.Color)>[];
  for (var i = 0; i < colors.length; i++) {
    final t = offsets[i];
    if (!t.isFinite || t < 0 || t > 1 || (i > 0 && t < offsets[i - 1])) {
      return null;
    }
    stops.add((t, colors[i]));
  }
  if (stops.first.$1 > 0) stops.insert(0, (0, colors.first));
  if (stops.last.$1 < 1) stops.add((1, colors.last));

  final flip = PdfAffineTransform(1, 0, 0, -1, 0, height);
  var matrix = flip;
  final int type;
  final List<double> coords;
  if (gradient is vg.LinearGradient) {
    final a = gradient.from, b = gradient.to;
    if (a == b) {
      return null;
    }
    type = 2;
    coords = [a.x, a.y, b.x, b.y];
  } else if (gradient is vg.RadialGradient) {
    final center = gradient.center, start = gradient.focalPoint ?? center;
    if (gradient.radius <= 0 ||
        vg.Point.distance(start, center) >= gradient.radius) {
      return null;
    }
    type = 3;
    coords = [start.x, start.y, 0, center.x, center.y, gradient.radius];
    matrix = flip.multiply(_affine(gradient.transform));
  } else {
    return null;
  }

  String shading({required bool alpha}) {
    String components(vg.Color c) => alpha
        ? _number(c.a / 255)
        : _numbers([c.r / 255, c.g / 255, c.b / 255]);
    final functions = <String>[], bounds = <String>[];
    for (var i = 1; i < stops.length; i++) {
      final (t0, c0) = stops[i - 1];
      final (t1, c1) = stops[i];
      if (t0 == t1) continue; // Hard transition at a shared stop.
      if (functions.isNotEmpty) bounds.add(_number(t0));
      functions.add(
        '<< /FunctionType 2 /Domain [0 1] /N 1 '
        '/C0 [${components(c0)}] /C1 [${components(c1)}] >>',
      );
    }
    final function = functions.length == 1
        ? functions.single
        : '<< /FunctionType 3 /Domain [0 1] /Functions [${functions.join(' ')}] '
              '/Bounds [${bounds.join(' ')}] /Encode [${'0 1 ' * functions.length}] >>';
    return '<< /ShadingType $type /ColorSpace /${alpha ? 'DeviceGray' : 'DeviceRGB'} '
        '/Coords [${_numbers(coords)}] /Extend [true true] /Function $function >>';
  }

  final box = '[0 0 ${_number(width)} ${_number(height)}]';
  final varying = colors.any((c) => c.a != colors.first.a);
  final alpha = _number(opacity / 255 * (varying ? 1 : colors.first.a / 255));
  final mask = varying ? '/SMask << /S /Luminosity /G 5 0 R >>' : '';
  final content = StringBuffer('/GS gs\n');
  if (stroke != null) {
    content.writeln('/Pattern CS /G SCN');
    content.writeln(
      '${_number(stroke.width ?? 1)} w '
      '${stroke.cap?.index ?? 0} J ${stroke.join?.index ?? 0} j',
    );
  }
  for (final c in path.commands) {
    switch (c) {
      case vg.MoveToCommand():
        content.writeln('${_numbers([c.x, height - c.y])} m');
      case vg.LineToCommand():
        content.writeln('${_numbers([c.x, height - c.y])} l');
      case vg.CubicToCommand():
        content.writeln(
          '${_numbers([c.x1, height - c.y1, c.x2, height - c.y2, c.x3, height - c.y3])} c',
        );
      case vg.CloseCommand():
        content.writeln('h');
    }
  }
  final mapping = _numbers(matrix.values);
  if (stroke == null) {
    content.writeln(path.fillType == vg.PathFillType.evenOdd ? 'W* n' : 'W n');
    content.writeln('$mapping cm /G sh');
  } else {
    content.writeln('S');
  }
  final rgb = shading(alpha: false);
  final resource = stroke == null
      ? '/Shading << /G $rgb >>'
      : '/Pattern << /G << /Type /Pattern /PatternType 2 '
            '/Matrix [$mapping] /Shading $rgb >> >>';
  return _singlePage([
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox $box /Contents 4 0 R '
        '/Resources << $resource /ExtGState << /GS << /ca $alpha /CA $alpha $mask >> >> >> >>',
    _stream('', content.toString()),
    if (varying)
      _stream(
        '/Type /XObject /Subtype /Form /BBox $box '
            '/Group << /S /Transparency /CS /DeviceGray /I true >> '
            '/Resources << /Shading << /A ${shading(alpha: true)} >> >>',
        '$mapping cm /A sh\n',
      ),
  ]);
}

String _numbers(List<double> values) => values.map(_number).join(' ');

// PDF numbers cannot use exponential notation.
String _number(double value) {
  if (!value.isFinite || value.abs() > 1e12) {
    throw const FormatException('Invalid gradient coordinate');
  }
  return value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toStringAsFixed(8);
}

String _stream(String dictionary, String data) =>
    '<< $dictionary /Length ${data.length} >>\nstream\n${data}endstream';

Uint8List _singlePage(List<String> objects) {
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (final object in objects) {
    offsets.add(pdf.length);
    pdf.writeln('${offsets.length} 0 obj\n$object\nendobj');
  }
  final xref = pdf.length, size = objects.length + 1;
  pdf.writeln('xref\n0 $size\n0000000000 65535 f ');
  for (final offset in offsets) {
    pdf.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  pdf.writeln(
    'trailer\n<< /Size $size /Root 1 0 R >>\nstartxref\n$xref\n%%EOF',
  );
  return ascii.encode(pdf.toString());
}
