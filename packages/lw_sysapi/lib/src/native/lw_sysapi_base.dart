import 'dart:async';
import 'dart:typed_data';

import '../display_metrics.dart';

import 'lw_sysapi_stub.dart'
    if (dart.library.io) 'lw_sysapi_io.dart'
    if (dart.library.js_interop) 'lw_sysapi_web.dart';

abstract class SysAPIPlatform {
  FutureOr<List<String>?> getFonts();

  FutureOr<DisplayMetrics?> getDisplayMetrics() => null;

  FutureOr<ClipboardManager> getClipboardManager() =>
      UnsupportedClipboardManager();
}

typedef ClipboardContent = ({String type, Uint8List data});

typedef ClipboardWriteResult = ({Set<String> writtenTypes});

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
  /// [types] declares which formats are recognizable by the consumer. It should be sorted in descending order of preference.
  ///
  /// If [null] is provided a list of defaultTypes will be used.
  FutureOr<ClipboardContent?> getContent({Iterable<String>? types});

  /// Replaces the clipboard contents with [contents].
  /// Multiple entries allow the consumer to pick its preferred format.
  ///
  /// Generally the order does not matter ***with a few exceptions***:
  ///
  /// Web: Formats with MIME-Types [text/plain] or [application/x-] will only be set if they're the first one in iteration order.
  /// The other ones will silently get dropped.
  ///
  /// iOS and macOS: Only the first format will get set. NO SUPPORT for multiple formats.
  ///
  /// Android: If an image should be shown as a preview, then that format has to be the first.
  /// [application/x-] MIME-Types will not be advertised in the [ClipDescription] but are still available via the [ClipboardProvider].
  FutureOr<ClipboardWriteResult> setContent(
    Iterable<ClipboardContent> contents,
  );
}

class SysAPIBase implements SysAPIPlatform {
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
  final List<ClipboardContent> _contents = [];

  @override
  ClipboardContent? getContent({Iterable<String>? types}) {
    types ??= ClipboardMimeTypes.defaultTypes;
    if (types.isEmpty) return null;
    for (final type in types) {
      for (final content in _contents) {
        if (content.type == type) return content;
      }
    }
    return null;
  }

  @override
  ClipboardWriteResult setContent(Iterable<ClipboardContent> contents) {
    _contents.clear();
    final writtenTypes = <String>{};
    for (final content in contents) {
      _contents.add(content);
      writtenTypes.add(content.type);
    }
    return (writtenTypes: writtenTypes);
  }
}

class UnsupportedClipboardManager implements ClipboardManager {
  @override
  ClipboardContent? getContent({Iterable<String>? types}) => null;

  @override
  ClipboardWriteResult setContent(Iterable<ClipboardContent> contents) =>
      (writtenTypes: {});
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
}
