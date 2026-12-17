import 'dart:io';

import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

bool isFullscreen = false;
Future<bool> isFullScreen() async {
  if (Platform.isAndroid || Platform.isIOS) {
    return isFullscreen;
  } else {
    final window = WindowManager.instance.getCurrent();
    try {
      return window?.isFullScreen ?? false;
    } finally {
      window?.dispose();
    }
  }
}

void setupFullScreen() {
  isFullscreen = false;
}

Future<void> setFullScreen(bool fullScreen) async {
  if (Platform.isAndroid || Platform.isIOS) {
    if (fullScreen) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      isFullscreen = true;
    } else {
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      );
      isFullscreen = false;
    }
  } else {
    final window = WindowManager.instance.getCurrent();
    try {
      window?.isFullScreen = fullScreen;
    } finally {
      window?.dispose();
    }
  }
}
