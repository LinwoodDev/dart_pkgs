# pdfrx_plus

PDF object editing, annotation data and page composition on existing **pdfrx**
documents. Uses pdfrx's PDFium runtime; no dependency on the unrelated `pdf`
package, no second PDF parser and no additional PDFium binary.

## Initialization

Flutter (native and web):

```dart
import 'package:pdfrx/pdfrx.dart' show pdfrxFlutterInitialize;
import 'package:pdfrx_plus/pdfrx_plus.dart';

configurePdfrxPlus(); // before pdfrx initializes its Web worker
await pdfrxFlutterInitialize();
await initializePdfrxPlus(); // before opening Web documents
```

Dart native: call `pdfrxInitialize()` as usual. PDFium is required; Apple's
optional PDFKit backend does not provide these editing operations.

The caller owns documents and must await edits before disposing them. Reads and
edits on a document are serialized. Existing pdfrx rendering, text extraction,
font configuration, saving and page change notifications remain available.

## Read annotations and edit objects

```dart
final document = await PdfDocument.openData(bytes);
try {
  final page = document.pages.first;
  final annotations = await page.loadAnnotationDetails();
  for (final annotation in annotations) {
    print('${annotation.type}: ${annotation.metadata.content}');
  }
  await page.addObjects([
    PdfDrawPath(PdfVectorPath()..addRect(10, 20, 80, 40),
      stroke: const PdfRgba.black(), strokeWidth: 2),
    const PdfDrawText('Searchable text', fontSize: 12,
      transform: PdfAffineTransform.translation(20, 90)),
  ]);
  await page.addAnnotation(PdfAnnotationSpec(
    type: PdfAnnotationType.text,
    bounds: const PdfRect(20, 120, 40, 100),
    content: 'A comment', title: 'Author',
  ));
  final saved = await document.encodePdf();
} finally {
  await document.dispose();
}
```

Reads return immutable data snapshots without native annotation/object handles.
Metadata includes IDs, contents, author, subject, dates, flags, URI links,
reply/popup IDs, text-markup quads, ink strokes and appearance/color availability.
Object snapshots include type, bounds and transformation matrix. Indices are
zero based and refer to the current page state; reload them after removal.

Writing supports text notes, URI links, free text, squares, circles, highlight,
underline, squiggly, strikeout and ink. Unsupported subtypes fail explicitly.
`updateAnnotation(..., preserveAppearance: true)` keeps original appearance and
color when editing comment metadata. Changing an existing markup's quad count
requires replacement. Null metadata fields leave existing values intact; use an
empty string to clear a string. Reading is broader than writing.

Paths support lines, cubic curves, exact quadratic conversion, fills, strokes,
dashes, configurable line caps/joins, alpha and PDF blend modes. Images accept straight RGBA pixels. Text uses
a standard PDF font or supplied font bytes; callers are responsible for glyph
coverage and shaping/layout. Embedded font resources are reused within an edit
batch. `PdfDrawText.strokeWidth` can add a vector outline for synthetic bold. `PdfTransformObject` and `PdfRemoveObject` operate
on existing top-level objects. A batch is **not transactional**: on failure,
earlier successful commands can remain applied. For atomic export, edit an
owned document copy and discard it on error.

## Draw SVG graphics

`PdfSvg.tryParse` uses the SVG compiler from flutter_svg without requiring
Flutter. Normalize CSS before parsing. Reuse the result across placements.
The default transform places the bottom left at (0, 0).

```dart
final drawing = PdfSvg.tryParse(source);
if (drawing != null && drawing.fitsViewport) {
  await page.addObjects(drawing.draw(
    transform: PdfAffineTransform(
      rect.width / drawing.width, 0, 0, -rect.height / drawing.height,
      rect.left, rect.top,
    ),
  ));
}
```

Solid fills and strokes become PDF paths. Linear and radial gradients use
PDF axial and radial shadings inside placed forms, including multi-stop
colors and variable opacity. Gradient strokes use shading patterns.

For text, use `await PdfSvg.tryParseWithText(source, resolveText: resolver)`.
The resolver receives the text, font family list, size, numeric weight and
color. Return `PdfSvgTextMetrics` with the advance width, ascent and descent
measured by the host, plus matching TrueType bytes or a standard font name.
The result emits searchable text with the original baseline and chunk
alignment. Alternatively, supply an `outline` in y-up baseline coordinates
to draw a filled path without embedding a font. Outlined text is not
searchable. For unsupported runs the resolver may supply an image positioned
relative to the baseline, preserving the surrounding vectors. Return null
if no accurate representation is available.

Unsupported commands such as masks, group layers, repeating gradients,
decorated text and embedded images return null for the whole drawing.
The compiler defines the accepted SVG subset. `fitsViewport` checks path
coordinates and measured text bounds, excluding stroke thickness.

## Preserve and place a source PDF page

```dart
final output = await PdfDocument.createNew(sourceName: 'export.pdf');
try {
  await output.editor.addPage(width: 600, height: 900);
  await output.pages.first.addObjects([
    PdfPlacePage(sourceBytes, pageIndex: 0,
      transform: const PdfAffineTransform(1, 0, 0, -1, 25, 850)),
    // Add Butterfly paths or other objects here, in painting order.
  ]);
  final exported = await output.encodePdf();
} finally {
  await output.dispose();
}
```

Object/annotation coordinates use PDF points, bottom left origin, Y upwards.
`PdfRect` arguments are **left, top, right, bottom**. `PdfPlacePage` is the
exception: its input coordinate space is the **visible source page**, top left
origin, Y downwards. Its matrix maps that space into the destination PDF page.
`loadGeometry().toTopLeft` maps raw PDF coordinates, accounting for CropBox
offsets and all four page rotations. Matrix multiplication applies the right
operand first. Negative scaling, offsets, rotation and shear are supported.

Source bytes are never modified. Original page content is imported as a Form
XObject, preserving text, vectors, images and their resources. Page bounds clip
the result. Annotations are copied by default; set `copyAnnotations: false` to
exclude them. Editable placement keeps self-contained vector appearances in
page coordinates attached to each annotation. PDFium highlights are regenerated
from color and quads. Resource-dependent appearances, widgets, stamps, reply
threads and internal destinations cannot be freely placed. Use a copy of the
document or assemble whole pages to retain the original annotation dictionaries.
Editing encrypted/signed documents does not preserve signatures.

For pressure-sensitive strokes use `PdfAnnotationSpec.inkOutline` with an
opaque color, page-space outline, matching bounds and standard ink centerline.
`PdfAddAnnotation` batches these with drawing commands. PDF readers can
regenerate the outline when a user changes the stroke.

## Web compatibility

The Web backend currently targets **pdfrx 3.9.x / pdfrx_engine 0.11.x** and is
tested with pdfrx 3.9.1. It extends the existing worker with a small, versioned
JavaScript addon and imports the original pdfrx client/worker/WASM assets. It
does not copy the upstream implementation or import private Dart classes.

The upstream worker's `functions`, `disposers` and communicator are internal
interfaces. This adapter validates their presence and required PDFium exports,
but pdfrx upgrades must run the browser and WASM compatibility tests. A public
upstream worker-extension API would remove this coupling. Configure custom
upstream assets with `configurePdfrxPlus(wasmModulesUrl: ...)`. Assets and Blob
workers must be permitted by the application's CSP, as with pdfrx itself.

## Tests

Native (set an installed PDFium library path):

```sh
PDFIUM_TEST_MODULE_PATH=/path/to/libpdfium.so dart test
```

Real upstream Web worker and WASM, without a browser:

```sh
node test/web_worker_test.mjs /path/to/pdfrx-3.9.1/assets
```

Butterfly's `test/integration/pdf_build_smoke_test.dart` additionally exercises
Flutter Web initialization, concurrent documents and saving in a browser.
From Butterfly's `app` directory, run `flutter test test/integration/pdf_build_smoke_test.dart`
for the native test or `flutter run -d chrome --target test/integration/pdf_build_smoke.dart`
for a standalone browser check. A successful run displays "PDF worker integration passed".
