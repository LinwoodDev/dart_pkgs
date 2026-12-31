import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;

import 'package:glyph_path/glyph_path.dart';

import '../display_metrics.dart';

import 'lw_sysapi_stub.dart'
    if (dart.library.io) 'lw_sysapi_io.dart'
    if (dart.library.js_interop) 'lw_sysapi_web.dart';

abstract class SysAPIPlatform {
  FutureOr<List<String>?> getFonts();

  Future<Float64List?> textOutline(
    String text,
    String family,
    int weight,
    List<double>? advances,
  ) async {
    // GDI expects integer advances. Round positions to avoid cumulative drift.
    Int32List? dx;
    if (advances != null && advances.length == text.length) {
      dx = Int32List(text.length);
      var x = 0.0;
      for (var i = 0; i < advances.length; i++) {
        final next = x + advances[i] * 1024;
        if (!next.isFinite || next.abs() > 0x3fffffff) return null;
        dx[i] = next.round() - x.round();
        x = next;
      }
    }
    const channel = MethodChannel('linwood.dev/lw_sysapi');
    return channel.invokeMethod<Float64List>('getTextOutline', {
      'text': text,
      'family': family,
      'weight': weight,
      'advances': ?dx,
    });
  }

  FutureOr<DisplayMetrics?> getDisplayMetrics() => null;

  FutureOr<ClipboardManager> getClipboardManager() =>
      UnsupportedClipboardManager();
}

typedef ClipboardContent = ({String type, Uint8List data});

abstract final class ClipboardMimeTypes {
  static const text = 'text/plain';
  static const html = 'text/html';
  static const uriList = 'text/uri-list';
  static const png = 'image/png';
  static const jpeg = 'image/jpeg';
  static const gif = 'image/gif';
  static const webp = 'image/webp';
  static const tiff = 'image/tiff';
  static const bmp = 'image/bmp';
  static const ico = 'image/x-icon';
  static const heic = 'image/heic';
  static const heif = 'image/heif';
  static const avif = 'image/avif';
  static const pdf = 'application/pdf';
  static const svg = 'image/svg+xml';
  static const json = 'application/json';
  static const csv = 'text/csv';
  static const rtf = 'application/rtf';
  static const zip = 'application/zip';
  static const gzip = 'application/gzip';
  static const tar = 'application/x-tar';
  static const sevenZip = 'application/x-7z-compressed';
  static const mp3 = 'audio/mpeg';
  static const wav = 'audio/wav';
  static const mp4 = 'video/mp4';
  static const webm = 'video/webm';

  static const defaultTypes = [
    png,
    jpeg,
    gif,
    webp,
    tiff,
    bmp,
    svg,
    pdf,
    text,
    html,
    json,
    csv,
    rtf,
    zip,
    gzip,
    tar,
    sevenZip,
    ico,
    heic,
    heif,
    avif,
    mp3,
    wav,
    mp4,
    webm,
  ];
}

abstract class ClipboardManager {
  FutureOr<ClipboardContent?> getContent({Iterable<String>? types});
  FutureOr<bool> setContent(ClipboardContent content);
}

class SysAPIBase extends SysAPIPlatform {
  @override
  List<String>? getFonts() {
    return null;
  }

  @override
  ClipboardManager getClipboardManager() => UnsupportedClipboardManager();

  @override
  FutureOr<DisplayMetrics?> getDisplayMetrics() => null;
}

class InternalClipboardManager implements ClipboardManager {
  ClipboardContent? _content;

  @override
  ClipboardContent? getContent({Iterable<String>? types}) {
    final content = _content;
    if (content == null) return null;
    if (types != null && !types.contains(content.type)) return null;
    return content;
  }

  @override
  bool setContent(ClipboardContent content) {
    _content = content;
    return true;
  }
}

class UnsupportedClipboardManager implements ClipboardManager {
  @override
  ClipboardContent? getContent({Iterable<String>? types}) => null;

  @override
  bool setContent(ClipboardContent content) => false;
}

SysAPIPlatform _instance = createInstance();

/// Base class for getting system information
class SysAPI {
  /// Physical pixel density for the display containing the plugin's app view.
  ///
  /// Available on Android, Linux, macOS and Windows when the platform reports
  /// physical display information. Returns null when unavailable, including
  /// iOS and Web. No nominal 96/160-DPI fallback is used.
  ///
  /// Query again after moving the window to another display. Device pixel ratio
  /// is supplied separately by the caller from its current Flutter view.
  static FutureOr<DisplayMetrics?> getDisplayMetrics() =>
      _instance.getDisplayMetrics();

  ///Get all system fonts
  ///Available on Windows, Linux and Web
  ///
  ///Returns null on error
  static FutureOr<List<String>?> getFonts() => _instance.getFonts();

  static FutureOr<ClipboardManager> getClipboardManager({
    bool internal = false,
  }) {
    if (internal) return InternalClipboardManager();
    return _instance.getClipboardManager();
  }

  /// Request a font outline at 1024 units per em, relative to a
  /// left-aligned baseline, with y increasing downwards. The platform may
  /// substitute fonts. Check the result against the intended rendering.
  ///
  /// Each verb is followed by x,y pairs: 0 move, 1 line, 2 cubic (3 pairs),
  /// 3 close, 4 quadratic (2 pairs). Null means no outline is available.
  /// [fontData] uses the supplied face directly, without system lookup.
  /// [advances] optionally supplies one advance per UTF-16 unit, in ems.
  static Future<Float64List?> getTextOutline(
    String text, {
    required String family,
    required int weight,
    Uint8List? fontData,
    List<double>? advances,
  }) async {
    if (text.isEmpty ||
        text.length > 4096 ||
        text.contains('\u0000') ||
        family.contains('\u0000') ||
        weight < 1 ||
        weight > 1000) {
      return null;
    }
    try {
      if (fontData != null) return outlineFromFont(text, fontData);
      return await _instance.textOutline(text, family, weight, advances);
    } catch (_) {
      // Missing plugin, denied local font access or unsupported font format.
      return null;
    }
  }
}

final _fonts = Expando<Font>();
Float64List outlineFromFont(String text, Uint8List bytes) {
  final font = _fonts[bytes] ??= Font.parse(bytes);
  final path = font.generateGlyphPaths(text, fontSize: 1024);
  final data = <double>[];
  for (final c in path.commands) {
    switch (c) {
      case MoveTo():
        data.addAll([0, c.x, -c.y]);
      case LineTo():
        data.addAll([1, c.x, -c.y]);
      case QuadTo():
        data.addAll([4, c.controlX, -c.controlY, c.x, -c.y]);
      case CubicTo():
        data.addAll([
          2,
          c.control1X,
          -c.control1Y,
          c.control2X,
          -c.control2Y,
          c.x,
          -c.y,
        ]);
      case ClosePath():
        data.add(3);
    }
  }
  return Float64List.fromList(data);
}
