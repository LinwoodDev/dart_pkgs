import 'dart:io';

import 'package:flutter/services.dart';

import '../display_metrics.dart';
import 'display_metrics_channel.dart';
import 'lw_sysapi_base.dart';
import 'lw_sysapi_windows.dart';
import 'lw_sysapi_linux.dart';

SysAPIPlatform createInstance() {
  if (Platform.isWindows) {
    return SysAPIWindows();
  } else if (Platform.isLinux) {
    return SysAPILinux();
  } else if (Platform.isAndroid) {
    return SysAPIAndroid();
  } else if (Platform.isIOS || Platform.isMacOS) {
    return SysAPIApple();
  } else {
    return SysAPIBase();
  }
}

class SysAPIAndroid extends SysAPIBase {
  @override
  Future<DisplayMetrics?> getDisplayMetrics() => getNativeDisplayMetrics();

  @override
  ClipboardManager getClipboardManager() => AndroidClipboardManager();
}

class AndroidClipboardManager implements ClipboardManager {
  static const _platform = MethodChannel('linwood.dev/lw_sysapi');

  @override
  Future<ClipboardContent?> getContent({Iterable<String>? types}) async {
    types ??= ClipboardMimeTypes.defaultTypes;
    if (types.isEmpty) return null;
    final result = await _platform.invokeMapMethod<String, Object?>(
      'readClipboard',
      {'types': types.toList()},
    );
    if (result == null) return null;
    final type = result['type'];
    final data = result['data'];
    if (type is! String || data is! Uint8List) return null;
    return (type: type, data: data);
  }

  @override
  Future<ClipboardWriteResult> setContent(
    Iterable<ClipboardContent> contents,
  ) async {
    final rawResult = await _platform.invokeListMethod<String>(
      'writeClipboard',
      {
        'contents': [
          for (final c in contents) {'type': c.type, 'data': c.data},
        ],
      },
    );
    return rawResult != null
        ? (writtenTypes: rawResult.toSet())
        : (writtenTypes: <String>{});
  }
}

class SysAPIApple extends SysAPIBase {
  @override
  Future<DisplayMetrics?> getDisplayMetrics() => getNativeDisplayMetrics();

  @override
  ClipboardManager getClipboardManager() => AppleClipboardManager();
}

class AppleClipboardManager implements ClipboardManager {
  static const _platform = MethodChannel('linwood.dev/lw_sysapi');

  @override
  Future<ClipboardContent?> getContent({Iterable<String>? types}) async {
    types ??= ClipboardMimeTypes.defaultTypes;
    if (types.isEmpty) return null;
    final result = await _platform.invokeMapMethod<String, Object?>(
      'readClipboard',
      {'types': types.toList()},
    );
    if (result == null) return null;
    final type = result['type'];
    final data = result['data'];
    if (type is! String || data is! Uint8List) return null;
    return (type: type, data: data);
  }

  @override
  Future<ClipboardWriteResult> setContent(
    Iterable<ClipboardContent> contents,
  ) async {
    final resultBool = await _platform.invokeMethod<bool>('writeClipboard', {
      'type': contents.first.type,
      'data': contents.first.data,
    });
    return resultBool == true
        ? (writtenTypes: {contents.first.type})
        : (writtenTypes: <String>{});
  }
}
