# onenote_parser

> Dart and Flutter bindings for [onenote.rs](https://github.com/msiemens/onenote.rs), built with `flutter_rust_bridge` and Native Assets.

## Supported inputs

- Native and web: `.one` and `.onepkg` bytes.

A loose `.onetoc2` notebook references sibling `.one` files, so provide a
`.onepkg` archive when parsing a complete notebook.

## Usage

```dart
import 'dart:typed_data';

import 'package:onenote_parser/onenote_parser.dart';

Future<OneNoteSection> readSection(Uint8List bytes) async {
  await RustLib.init();
  return parseSectionBytes(data: bytes, fileName: 'section.one');
}

Future<OneNoteNotebook> readNotebook(Uint8List onepkgBytes) async {
  await RustLib.init();
  return parsePackageBytes(data: onepkgBytes);
}
```

The returned document tree contains ordinary Dart fields—there are no opaque
handles for notebooks, sections, pages, outlines, text, tables, images,
attachments, or ink. Rust enums are generated as Freezed sealed classes, so
variants can be handled directly:

```dart
for (final entry in notebook.entries) {
  entry.when(
    section: (section) => print(section.displayName),
    sectionGroup: (group) => print(group.displayName),
  );
}
```

The example app opens `.one` and `.onepkg` files with a platform file picker,
walks the typed document tree, and runs on native platforms and web.

## Web builds

Use stable Rust with the `wasm32-unknown-unknown` target and `wasm-pack`.
From the package root, build the assets for the example before running Flutter.

```bash
rustup target add wasm32-unknown-unknown
cargo install wasm-pack --version 0.15.0 --locked
cd rust
wasm-pack build --target no-modules --release --no-typescript --no-pack --out-dir ../example/web/pkg -- --locked
cd ../example
flutter run -d chrome
```

The default `RustLib.init()` loads the script and Wasm from `pkg/` relative
to the app base URL. Call it once before parsing. Apps that load the bridge
as an ES module can use `--target web` and pass their initialized module
through `externalLibrary`.

Initialization and both parser entry points are async so the web bridge
can run without shared memory or cross-origin isolation headers. Parsing
runs on the browser thread and can pause the UI for large notebooks.
Native builds run parsing on a blocking worker.

## Regenerating

The package uses:

- `flutter_rust_bridge` `2.13.0`
- `onenote_parser` `2.1.1`

After changing Rust APIs, run:

```bash
flutter_rust_bridge_codegen generate
```
