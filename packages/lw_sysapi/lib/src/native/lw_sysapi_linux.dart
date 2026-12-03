import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:lw_sysapi/src/native/lw_sysapi_base.dart';
import 'package:collection/collection.dart';

import '../display_metrics.dart';
import 'display_metrics_channel.dart';

typedef _FcInitNative = ffi.Void Function();
typedef _FcInitDart = void Function();
typedef _FcPatternCreateNative = ffi.Pointer Function();
typedef _FcObjectSetBuildNative =
    ffi.Pointer Function(ffi.Pointer<Utf8> object, ffi.Int32 first);
typedef _FcObjectSetBuildDart =
    ffi.Pointer Function(ffi.Pointer<Utf8> object, int first);
typedef _FcPatternGetStringNative =
    ffi.Int32 Function(
      ffi.Pointer pattern,
      ffi.Pointer<Utf8> object,
      ffi.Int32 n,
      ffi.Pointer<ffi.Pointer<ffi.Int8>> value,
    );
typedef _FcPatternGetStringDart =
    int Function(
      ffi.Pointer pattern,
      ffi.Pointer<Utf8> object,
      int n,
      ffi.Pointer<ffi.Pointer<ffi.Int8>> value,
    );
typedef _FcFontSetDestroyNative = ffi.Void Function(ffi.Pointer fontSet);
typedef _FcFontSetDestroyDart = void Function(ffi.Pointer fontSet);
typedef _FcPatternDestroyNative = ffi.Void Function(ffi.Pointer pattern);
typedef _FcPatternDestroyDart = void Function(ffi.Pointer pattern);
typedef _FcObjectSetDestroyNative = ffi.Void Function(ffi.Pointer objectSet);
typedef _FcObjectSetDestroyDart = void Function(ffi.Pointer objectSet);
typedef _GdkAtomNameNative = ffi.Pointer<Utf8> Function(ffi.Pointer atom);
typedef _GdkAtomNameDart = ffi.Pointer<Utf8> Function(ffi.Pointer atom);
typedef _GdkAtomInternNative =
    ffi.Pointer Function(ffi.Pointer<Utf8> atomName, ffi.Int32 onlyIfExists);
typedef _GdkAtomInternDart =
    ffi.Pointer Function(ffi.Pointer<Utf8> atomName, int onlyIfExists);
typedef _GtkClipboardGetNative = ffi.Pointer Function(ffi.Pointer selection);
typedef _GtkClipboardGetDart = ffi.Pointer Function(ffi.Pointer selection);
typedef _GtkClipboardWaitForTargetsNative =
    ffi.Int32 Function(
      ffi.Pointer clipboard,
      ffi.Pointer<ffi.Pointer<ffi.Pointer>> targets,
      ffi.Pointer<ffi.Int32> nTargets,
    );
typedef _GtkClipboardWaitForTargetsDart =
    int Function(
      ffi.Pointer clipboard,
      ffi.Pointer<ffi.Pointer<ffi.Pointer>> targets,
      ffi.Pointer<ffi.Int32> nTargets,
    );
typedef _GtkClipboardWaitForContentsNative =
    ffi.Pointer Function(ffi.Pointer clipboard, ffi.Pointer target);
typedef _GtkClipboardWaitForContentsDart =
    ffi.Pointer Function(ffi.Pointer clipboard, ffi.Pointer target);
typedef _GtkSelectionDataGetDataNative =
    ffi.Pointer<ffi.Uint8> Function(ffi.Pointer selectionData);
typedef _GtkSelectionDataGetDataDart =
    ffi.Pointer<ffi.Uint8> Function(ffi.Pointer selectionData);
typedef _GtkSelectionDataGetLengthNative =
    ffi.Int32 Function(ffi.Pointer selectionData);
typedef _GtkSelectionDataGetLengthDart =
    int Function(ffi.Pointer selectionData);
typedef _GtkSelectionDataGetTargetNative =
    ffi.Pointer Function(ffi.Pointer selectionData);
typedef _GtkSelectionDataGetTargetDart =
    ffi.Pointer Function(ffi.Pointer selectionData);
typedef _GtkSelectionDataFreeNative = ffi.Void Function(ffi.Pointer data);
typedef _GtkSelectionDataFreeDart = void Function(ffi.Pointer data);
typedef _GtkClipboardStoreNative = ffi.Void Function(ffi.Pointer clipboard);
typedef _GtkClipboardStoreDart = void Function(ffi.Pointer clipboard);
typedef _GtkClipboardSetWithDataNative =
    ffi.Int32 Function(
      ffi.Pointer clipboard,
      ffi.Pointer<_GtkTargetEntry> targets,
      ffi.Uint32 targetCount,
      ffi.Pointer<ffi.NativeFunction<_GtkClipboardGetFuncNative>> getFunc,
      ffi.Pointer<ffi.NativeFunction<_GtkClipboardClearFuncNative>> clearFunc,
      ffi.Pointer userData,
    );
typedef _GtkClipboardSetWithDataDart =
    int Function(
      ffi.Pointer clipboard,
      ffi.Pointer<_GtkTargetEntry> targets,
      int targetCount,
      ffi.Pointer<ffi.NativeFunction<_GtkClipboardGetFuncNative>> getFunc,
      ffi.Pointer<ffi.NativeFunction<_GtkClipboardClearFuncNative>> clearFunc,
      ffi.Pointer userData,
    );
typedef _GtkSelectionDataSetNative =
    ffi.Void Function(
      ffi.Pointer selectionData,
      ffi.Pointer type,
      ffi.Int32 format,
      ffi.Pointer<ffi.Uint8> data,
      ffi.Int32 length,
    );
typedef _GtkSelectionDataSetDart =
    void Function(
      ffi.Pointer selectionData,
      ffi.Pointer type,
      int format,
      ffi.Pointer<ffi.Uint8> data,
      int length,
    );
typedef _GtkClipboardGetFuncNative =
    ffi.Void Function(
      ffi.Pointer clipboard,
      ffi.Pointer selectionData,
      ffi.Uint32 info,
      ffi.Pointer userData,
    );
typedef _GtkClipboardClearFuncNative =
    ffi.Void Function(ffi.Pointer clipboard, ffi.Pointer userData);

// typedef struct _FcFontSet {
//         int nfont;
//         int sfont;
//         FcPattern **fonts;
// } FcFontSet;

final class _FcFontSet extends ffi.Struct {
  @ffi.Int32()
  external int nfont;

  @ffi.Int32()
  external int sfont;

  external ffi.Pointer<ffi.Pointer> fonts;
}

final class _GtkTargetEntry extends ffi.Struct {
  external ffi.Pointer<Utf8> target;

  @ffi.Uint32()
  external int flags;

  @ffi.Uint32()
  external int info;
}

typedef _FcFontListNative =
    ffi.Pointer<_FcFontSet> Function(
      ffi.Pointer config,
      ffi.Pointer pattern,
      ffi.Pointer objectSet,
    );

class SysAPILinux extends SysAPIPlatform {
  @override
  Future<DisplayMetrics?> getDisplayMetrics() => getNativeDisplayMetrics();

  static const String _libPath = 'libfontconfig.so.1';
  final ffi.DynamicLibrary _dylib;
  late final _FcInitDart _fcInit;
  late final _FcPatternCreateNative _fcPatternCreate;
  late final _FcObjectSetBuildDart _fcObjectSetBuild;
  late final _FcFontListNative _fcFontList;
  late final _FcPatternGetStringDart _fcPatternGetString;
  late final _FcFontSetDestroyDart _fcFontSetDestroy;
  late final _FcPatternDestroyDart _fcPatternDestroy;
  late final _FcObjectSetDestroyDart _fcObjectSetDestroy;

  SysAPILinux() : _dylib = ffi.DynamicLibrary.open(_libPath) {
    _fcInit = _dylib.lookupFunction<_FcInitNative, _FcInitDart>('FcInit');
    _fcPatternCreate = _dylib
        .lookupFunction<_FcPatternCreateNative, _FcPatternCreateNative>(
          'FcPatternCreate',
        );
    _fcObjectSetBuild = _dylib
        .lookupFunction<_FcObjectSetBuildNative, _FcObjectSetBuildDart>(
          'FcObjectSetBuild',
        );
    _fcFontList = _dylib.lookupFunction<_FcFontListNative, _FcFontListNative>(
      'FcFontList',
    );
    _fcPatternGetString = _dylib
        .lookupFunction<_FcPatternGetStringNative, _FcPatternGetStringDart>(
          'FcPatternGetString',
        );
    _fcFontSetDestroy = _dylib
        .lookupFunction<_FcFontSetDestroyNative, _FcFontSetDestroyDart>(
          'FcFontSetDestroy',
        );
    _fcPatternDestroy = _dylib
        .lookupFunction<_FcPatternDestroyNative, _FcPatternDestroyDart>(
          'FcPatternDestroy',
        );
    _fcObjectSetDestroy = _dylib
        .lookupFunction<_FcObjectSetDestroyNative, _FcObjectSetDestroyDart>(
          'FcObjectSetDestroy',
        );
  }

  @override
  List<String> getFonts() {
    final fcFamily = 'family'.toNativeUtf8();
    _fcInit();
    final pattern = _fcPatternCreate();
    final objectSet = _fcObjectSetBuild(fcFamily, 0);
    final fontList = _fcFontList(ffi.nullptr, pattern, objectSet);
    if (fontList == ffi.nullptr) {
      return [];
    }
    final count = fontList.ref.nfont;
    final fonts = <String>{};
    for (var i = 0; i < count; i++) {
      final font = fontList.ref.fonts[i];
      final fontName = calloc<ffi.Pointer<ffi.Int8>>();
      final result = _fcPatternGetString(font, fcFamily, 0, fontName);
      if (result == 0 && fontName.value != ffi.nullptr) {
        fonts.add(fontName.value.cast<Utf8>().toDartString());
      }
    }
    _fcFontSetDestroy(fontList);
    _fcPatternDestroy(pattern);
    _fcObjectSetDestroy(objectSet);
    calloc.free(fcFamily);

    return fonts.toList();
  }

  @override
  ClipboardManager getClipboardManager() {
    try {
      return LinuxGtkClipboardManager();
    } catch (_) {
      return UnsupportedClipboardManager();
    }
  }
}

class _LinuxClipboardEntry {
  _LinuxClipboardEntry(this.contentFormats, this.targets, this.targetNames);

  final List<ClipboardContent> contentFormats;
  final ffi.Pointer<_GtkTargetEntry> targets;
  final List<ffi.Pointer<Utf8>> targetNames;

  void dispose() {
    for (final targetName in targetNames) {
      calloc.free(targetName);
    }
    calloc.free(targets);
  }
}

class LinuxGtkClipboardManager implements ClipboardManager {
  static final _entries = <int, _LinuxClipboardEntry>{};
  static int _nextEntryId = 1;

  late final ffi.DynamicLibrary _gtk;
  late final _GdkAtomNameDart _gdkAtomName;
  late final _GdkAtomInternDart _gtkAtomIntern;
  late final _GtkClipboardGetDart _gtkClipboardGet;
  late final _GtkClipboardWaitForContentsDart _gtkClipboardWaitForContents;
  late final _GtkClipboardWaitForTargetsDart _gtkClipboardWaitForTargets;
  late final _GtkSelectionDataGetDataDart _gtkSelectionDataGetData;
  late final _GtkSelectionDataGetLengthDart _gtkSelectionDataGetLength;
  late final _GtkSelectionDataFreeDart _gtkSelectionDataFree;
  late final _GtkClipboardStoreDart _gtkClipboardStore;
  late final _GtkClipboardSetWithDataDart _gtkClipboardSetWithData;

  static late _GtkSelectionDataSetDart _gtkSelectionDataSet;
  static late _GtkSelectionDataGetTargetDart _gtkSelectionDataGetTarget;

  LinuxGtkClipboardManager() {
    _gtk = ffi.DynamicLibrary.open('libgtk-3.so.0');
    _gdkAtomName = _gtk.lookupFunction<_GdkAtomNameNative, _GdkAtomNameDart>(
      'gdk_atom_name',
    );
    _gtkAtomIntern = _gtk
        .lookupFunction<_GdkAtomInternNative, _GdkAtomInternDart>(
          'gdk_atom_intern',
        );
    _gtkClipboardGet = _gtk
        .lookupFunction<_GtkClipboardGetNative, _GtkClipboardGetDart>(
          'gtk_clipboard_get',
        );
    _gtkClipboardWaitForContents = _gtk
        .lookupFunction<
          _GtkClipboardWaitForContentsNative,
          _GtkClipboardWaitForContentsDart
        >('gtk_clipboard_wait_for_contents');
    _gtkClipboardWaitForTargets = _gtk
        .lookupFunction<
          _GtkClipboardWaitForTargetsNative,
          _GtkClipboardWaitForTargetsDart
        >('gtk_clipboard_wait_for_targets');
    _gtkSelectionDataGetData = _gtk
        .lookupFunction<
          _GtkSelectionDataGetDataNative,
          _GtkSelectionDataGetDataDart
        >('gtk_selection_data_get_data');
    _gtkSelectionDataGetLength = _gtk
        .lookupFunction<
          _GtkSelectionDataGetLengthNative,
          _GtkSelectionDataGetLengthDart
        >('gtk_selection_data_get_length');
    _gtkSelectionDataFree = _gtk
        .lookupFunction<_GtkSelectionDataFreeNative, _GtkSelectionDataFreeDart>(
          'gtk_selection_data_free',
        );
    _gtkClipboardStore = _gtk
        .lookupFunction<_GtkClipboardStoreNative, _GtkClipboardStoreDart>(
          'gtk_clipboard_store',
        );
    _gtkClipboardSetWithData = _gtk
        .lookupFunction<
          _GtkClipboardSetWithDataNative,
          _GtkClipboardSetWithDataDart
        >('gtk_clipboard_set_with_data');
    _gtkSelectionDataSet = _gtk
        .lookupFunction<_GtkSelectionDataSetNative, _GtkSelectionDataSetDart>(
          'gtk_selection_data_set',
        );
    _gtkSelectionDataGetTarget = _gtk
        .lookupFunction<
          _GtkSelectionDataGetTargetNative,
          _GtkSelectionDataGetTargetDart
        >('gtk_selection_data_get_target');
  }

  /*

  @override
  ClipboardContent? getContent({
    Iterable<String> types = ClipboardMimeTypes.defaultTypes,
  }) {
    final clipboard = _clipboard;
    if (clipboard == ffi.nullptr) return null;
    for (final type in types) {
      for (final targetName in _targetNamesForType(type)) {
        final target = _atom(targetName);
        if (target == ffi.nullptr) continue;
        final selectionData = _gtkClipboardWaitForContents(clipboard, target);
        if (selectionData == ffi.nullptr) continue;
        try {
          final length = _gtkSelectionDataGetLength(selectionData);
          if (length <= 0) continue;
          final data = _gtkSelectionDataGetData(selectionData);
          if (data == ffi.nullptr) continue;
          return (
            type: type,
            data: Uint8List.fromList(data.asTypedList(length)),
          );
        } finally {
          _gtkSelectionDataFree(selectionData);
        }
      }
    }
    return null;
  }*/
  @override
  ClipboardContent? getContent({
    Iterable<String> types = ClipboardMimeTypes.defaultTypes,
  }) {
    types = ['application/x-butterfly-page'];
    final clipboard = _clipboard;
    if (clipboard == ffi.nullptr) return null;

    final targets = calloc<ffi.Pointer<ffi.Pointer>>();
    final nTargets = calloc<ffi.Int32>();
    try {
      if (_gtkClipboardWaitForTargets(clipboard, targets, nTargets) == 0) {
        return null;
      }
      final atomArray = targets.value;
      try {
        if (atomArray == ffi.nullptr || nTargets.value <= 0) return null;

        final availableFormats = <String>{
          for (var i = 0; i < nTargets.value; i++) ?_atomName(atomArray[i]),
        };

        for (final type in types) {
          final match = _targetNamesForType(
            type,
          ).firstWhereOrNull(availableFormats.contains);
          if (match == null) continue;

          final target = _atom(match);
          if (target == ffi.nullptr) continue;
          final selectionData = _gtkClipboardWaitForContents(clipboard, target);
          if (selectionData == ffi.nullptr) continue;
          try {
            final length = _gtkSelectionDataGetLength(selectionData);
            if (length <= 0) continue;
            final data = _gtkSelectionDataGetData(selectionData);
            if (data == ffi.nullptr) continue;
            return (
              type: type,
              data: Uint8List.fromList(data.asTypedList(length)),
            );
          } finally {
            _gtkSelectionDataFree(selectionData);
          }
        }
        return null;
      } finally {
        calloc.free(atomArray);
      }
    } finally {
      calloc
        ..free(targets)
        ..free(nTargets);
    }
  }

  @override
  bool setContent(Iterable<ClipboardContent> contents) {
    if (contents.isEmpty) return false;
    final clipboard = _clipboard;
    if (clipboard == ffi.nullptr) return false;
    final contentList = contents.toList();
    final id = _nextEntryId++;
    final targetContentIndex = <int>[];
    final targetNames = <ffi.Pointer<Utf8>>[];
    for (var c = 0; c < contentList.length; c++) {
      for (final name in _targetNamesForType(contentList[c].type)) {
        targetNames.add(name.toNativeUtf8());
        targetContentIndex.add(c);
      }
    }

    final targets = calloc<_GtkTargetEntry>(targetNames.length);
    for (var i = 0; i < targetNames.length; i++) {
      targets[i]
        ..target = targetNames[i]
        ..flags = 0
        ..info = targetContentIndex[i];
    }
    _entries[id] = _LinuxClipboardEntry(contentList, targets, targetNames);
    final result = _gtkClipboardSetWithData(
      clipboard,
      targets,
      targetNames.length,
      ffi.Pointer.fromFunction<_GtkClipboardGetFuncNative>(_getClipboardData),
      ffi.Pointer.fromFunction<_GtkClipboardClearFuncNative>(
        _clearClipboardData,
      ),
      ffi.Pointer.fromAddress(id),
    );
    if (result == 0) {
      _entries.remove(id)?.dispose();
      return false;
    }
    _gtkClipboardStore(clipboard);
    return true;
  }

  ffi.Pointer get _clipboard {
    final atom = _atom('CLIPBOARD');
    if (atom == ffi.nullptr) return ffi.nullptr;
    return _gtkClipboardGet(atom);
  }

  ffi.Pointer _atom(String name) {
    final pointer = name.toNativeUtf8();
    try {
      return _gtkAtomIntern(pointer, 0);
    } finally {
      calloc.free(pointer);
    }
  }

  static void _getClipboardData(
    ffi.Pointer clipboard,
    ffi.Pointer selectionData,
    int info,
    ffi.Pointer userData,
  ) {
    final entry = _entries[userData.address];
    if (entry == null || info >= entry.contentFormats.length) return;
    final content = entry.contentFormats[info];
    //final atom = _gtkSelectionDataGetTarget(selectionData);
    final type = content.type.toNativeUtf8();
    final data = calloc<ffi.Uint8>(content.data.length);
    try {
      data.asTypedList(content.data.length).setAll(0, content.data);
      final atom = ffi.DynamicLibrary.open('libgtk-3.so.0')
          .lookupFunction<_GdkAtomInternNative, _GdkAtomInternDart>(
            'gdk_atom_intern',
          )(type, 0);
      _gtkSelectionDataSet(selectionData, atom, 8, data, content.data.length);
    } finally {
      calloc.free(data);
      calloc.free(type);
    }
  }

  static void _clearClipboardData(ffi.Pointer clipboard, ffi.Pointer userData) {
    _entries.remove(userData.address)?.dispose();
  }

  String? _atomName(ffi.Pointer atom) {
    if (atom == ffi.nullptr) return null;
    final namePtr = _gdkAtomName(atom);
    try {
      if (namePtr == ffi.nullptr) return null;
      return namePtr.toDartString();
    } finally {
      calloc.free(namePtr);
    }
  }

  static List<String> _targetNamesForType(String type) {
    switch (type) {
      case ClipboardMimeTypes.text:
        return [ClipboardMimeTypes.text, 'UTF8_STRING', 'TEXT', 'STRING'];
      case ClipboardMimeTypes.html:
        return [ClipboardMimeTypes.html, 'text/html;charset=utf-8'];
      case ClipboardMimeTypes.jpeg:
        return [ClipboardMimeTypes.jpeg, 'image/jpg'];
      case ClipboardMimeTypes.bmp:
        return [ClipboardMimeTypes.bmp, 'image/x-bmp', 'image/x-MS-bmp'];
      case ClipboardMimeTypes.rtf:
        return [ClipboardMimeTypes.rtf, 'text/rtf'];
      case ClipboardMimeTypes.tar:
        return [ClipboardMimeTypes.tar, 'application/tar'];
      default:
        return [type];
    }
  }
}
