@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote_parser/onenote_parser.dart';

void main() {
  setUpAll(() => RustLib.init());
  tearDownAll(RustLib.dispose);

  test('concurrent malformed imports return parser errors', () async {
    await Future.wait([
      expectLater(
        parseSectionBytes(data: const [], fileName: 'empty.one'),
        throwsA(contains('Unexpected end of file')),
      ),
      expectLater(
        parsePackageBytes(data: const []),
        throwsA(contains('Malformed OneNote package')),
      ),
    ]);
  });
}
