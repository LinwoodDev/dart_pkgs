// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'keybinder_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class KeybinderLocalizationsZh extends KeybinderLocalizations {
  KeybinderLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get clickToSet => '点击设置';

  @override
  String get pressAnyKey => '请按任意键……';

  @override
  String get controlKey => 'Ctrl';

  @override
  String get shiftKey => 'Shift';

  @override
  String get altKey => 'Alt';

  @override
  String get metaKey => 'Meta';

  @override
  String get reset => '重置';

  @override
  String get spaceKey => '空格键';

  @override
  String get mediaTrackPreviousKey => '上一曲';

  @override
  String get mediaTrackNextKey => '下一曲';
}

/// The translations for Chinese, using the Han script (`zh_Hant`).
class KeybinderLocalizationsZhHant extends KeybinderLocalizationsZh {
  KeybinderLocalizationsZhHant() : super('zh_Hant');

  @override
  String get clickToSet => '按一下以設定';

  @override
  String get pressAnyKey => '請按任意鍵……';

  @override
  String get controlKey => 'Ctrl';

  @override
  String get shiftKey => 'Shift';

  @override
  String get altKey => 'Alt';

  @override
  String get metaKey => 'Meta';

  @override
  String get reset => '重設';

  @override
  String get spaceKey => '空白鍵';

  @override
  String get mediaTrackPreviousKey => '上一首';

  @override
  String get mediaTrackNextKey => '下一首';
}
