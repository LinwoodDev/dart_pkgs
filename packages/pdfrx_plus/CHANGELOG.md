## Unreleased

* Convert SVG paths, linear and radial gradients and searchable text to PDF.
* Target pdfrx_engine 0.11.1 and run native edits on its document-bound worker.
* Keep vector appearances attached to placed annotations so they can be deleted.
* Support batched annotations and filled pressure-sensitive ink outlines.

## 0.1.0

* Extend existing pdfrx documents with PDFium annotation and object editing.
* Add page composition preserving original vector/text content and annotation
  appearances, with CropBox, rotation, offset and affine transformations.
* Add native-worker and Web-worker backends with integration coverage.

* Reuse embedded fonts within editing batches; support outlined text and path line caps/joins.
