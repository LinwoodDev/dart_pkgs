import 'package:pdfrx_plus/pdfrx_plus.dart';
import 'package:test/test.dart';

void main() {
  test('viewBox and nested transforms are baked into cubic paths', () {
    final svg = PdfSvg.tryParse('''
<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50" viewBox="0 0 20 10">
  <g transform="translate(2 1)" fill="#123456">
    <path d="M0 0 C1 2 3 4 5 6 Z" fill-rule="evenodd" fill-opacity="0.5"/>
  </g>
</svg>''')!;
    expect(svg.width, 20);
    expect(svg.height, 10);
    expect(svg.fitsViewport, isTrue);
    final path = svg.draw().single as PdfDrawPath;
    expect(path.fill!.values.take(3), [18, 52, 86]);
    expect(path.fill!.alpha, closeTo(127.5, 0.5));
    expect(path.evenOdd, isTrue);
    expect(path.path.commands, [
      [0, 2, 1],
      [2, 3, 3, 5, 5, 7, 7],
      [3],
    ]);
    expect(path.transform.values, [1, 0, 0, -1, 0, 10]);
  });

  test('paths keep order, independent paint, caps, joins and placement', () {
    final svg = PdfSvg.tryParse('''
<svg width="100" height="80">
  <circle cx="20" cy="30" r="10" fill="red"/>
  <path d="M0 0 L50 40 L100 0" fill="none" stroke="#0080ff"
    stroke-width="4" stroke-linecap="square" stroke-linejoin="round"/>
</svg>''')!;
    const matrix = PdfAffineTransform(-2, 0, 0, -3, 250, 300);
    final paths = svg.draw(transform: matrix).cast<PdfDrawPath>();
    expect(paths, hasLength(2));
    expect(paths.first.fill!.values, [255, 0, 0, 255]);
    expect(paths.last.fill, isNull);
    expect(paths.last.stroke!.values, [0, 128, 255, 255]);
    expect(paths.last.strokeWidth, 4);
    expect(paths.last.lineCap, 2);
    expect(paths.last.lineJoin, 1);
    expect(paths.last.transform, matrix);
  });

  test('text anchors include relative spans and preserve run order', () async {
    final svg = await PdfSvg.tryParseWithText(
      '''
      <svg width="100" height="50">
        <text transform="translate(2 1)" x="50" y="12" font-size="12"
              text-anchor="middle">ABC<tspan fill="red">DEF</tspan></text>
      </svg>''',
      resolveText: (text, family, size, weight, color) async =>
          PdfSvgTextMetrics(width: text.length * 6, ascent: 9, descent: 3),
    );
    expect(svg!.fitsViewport, isTrue);
    final runs = svg.draw().cast<PdfDrawText>();
    expect(runs.map((r) => r.text), ['ABC', 'DEF']);
    expect(runs.first.transform.values, [1, 0, 0, 1, 34, 37]);
    expect(runs.last.transform.values, [1, 0, 0, 1, 52, 37]);
    expect(runs.last.color.values, [255, 0, 0, 255]);
  });

  test(
    'font outlines follow SVG anchors and baseline without embedding text',
    () async {
      final svg = await PdfSvg.tryParseWithText(
        '<svg width="100" height="50"><text x="60" y="35" text-anchor="end" '
        'fill="red">A</text></svg>',
        resolveText: (text, family, size, weight, color) async =>
            PdfSvgTextMetrics(
              width: 10,
              ascent: 9,
              descent: 2,
              outline: PdfVectorPath()
                ..moveTo(0, 0)
                ..lineTo(5, 9)
                ..lineTo(10, 0)
                ..close(),
            ),
      );
      final path = svg!.draw().single as PdfDrawPath;
      expect(path.transform.values, [1, 0, 0, 1, 50, 15]);
      expect(path.fill!.values, [255, 0, 0, 255]);
    },
  );

  test('out-of-viewport geometry is flagged for cropped exports', () {
    final svg = PdfSvg.tryParse(
      '<svg width="10" height="10"><rect width="20" height="4"/></svg>',
    )!;
    expect(svg.fitsViewport, isFalse);
  });

  test('unsupported content cannot produce partial vector output', () {
    for (final content in [
      '<text x="1" y="7">Text</text>',
      '<defs><linearGradient spreadMethod="repeat" id="g"><stop stop-color="red" offset="0"/>'
          '<stop stop-color="blue" offset="1"/></linearGradient></defs>'
          '<rect width="10" height="10" fill="url(#g)"/>',
      '<g opacity=".5"><circle cx="4" cy="4" r="3"/>'
          '<circle cx="6" cy="6" r="3"/></g>',
      '<clipPath id="c"><circle cx="4" cy="4" r="3"/></clipPath>'
          '<rect width="10" height="10" clip-path="url(#c)"/>',
    ]) {
      expect(
        PdfSvg.tryParse(
          '<svg width="10" height="10">'
          '<rect width="5" height="5"/>$content</svg>',
        ),
        isNull,
        reason: content,
      );
    }
    expect(PdfSvg.tryParse('<svg'), isNull);
  });
}
