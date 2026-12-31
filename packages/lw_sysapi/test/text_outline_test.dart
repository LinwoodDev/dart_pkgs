import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lw_sysapi/lw_sysapi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'outlines use the shared channel with rounded glyph positions',
    () async {
      const channel = MethodChannel('linwood.dev/lw_sysapi');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final path = Float64List.fromList([0, 0, -700, 1, 200, 0, 3]);
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getTextOutline');
        expect(call.arguments, {
          'text': 'OO',
          'family': 'Arial',
          'weight': 400,
          'advances': Int32List.fromList([614, 615]),
        });
        return path;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect(
        await SysAPI.getTextOutline(
          'OO',
          family: 'Arial',
          weight: 400,
          advances: [.6, .6],
        ),
        path,
      );
    },
  );

  test('unavailable plugin leaves the original rendering intact', () async {
    expect(
      await SysAPI.getTextOutline('O', family: 'Arial', weight: 400),
      isNull,
    );
  });
}
