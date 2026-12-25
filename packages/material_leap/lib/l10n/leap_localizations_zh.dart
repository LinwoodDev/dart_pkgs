// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'leap_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class LeapLocalizationsZh extends LeapLocalizations {
  LeapLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get color => '颜色';

  @override
  String get red => '红色';

  @override
  String get green => '绿色';

  @override
  String get blue => '蓝色';

  @override
  String get minimize => '最小化';

  @override
  String get maximize => '最大化';

  @override
  String get close => '关闭';

  @override
  String get exitAlwaysOnTop => '取消置顶';

  @override
  String get alwaysOnTop => '窗口置顶';

  @override
  String get exitFullScreen => '退出全屏';

  @override
  String get fullScreen => '全屏';

  @override
  String get restore => '还原';

  @override
  String get copyMessage => '已复制到剪贴板';

  @override
  String get reset => '重置';

  @override
  String get shouldNotEmpty => '此项不能为空';

  @override
  String get alreadyExists => '该名称已被使用';

  @override
  String get create => '创建';

  @override
  String get enterName => '请输入名称';

  @override
  String get name => '名称';

  @override
  String get invalidName => '名称无效';
}

/// The translations for Chinese, using the Han script (`zh_Hant`).
class LeapLocalizationsZhHant extends LeapLocalizationsZh {
  LeapLocalizationsZhHant() : super('zh_Hant');

  @override
  String get color => '顏色';

  @override
  String get red => '紅色';

  @override
  String get green => '綠色';

  @override
  String get blue => '藍色';

  @override
  String get minimize => '最小化';

  @override
  String get maximize => '最大化';

  @override
  String get close => '關閉';

  @override
  String get exitAlwaysOnTop => '取消置頂';

  @override
  String get alwaysOnTop => '視窗置頂';

  @override
  String get exitFullScreen => '結束全螢幕模式';

  @override
  String get fullScreen => '全螢幕';

  @override
  String get restore => '還原';

  @override
  String get copyMessage => '已複製到剪貼簿';

  @override
  String get reset => '重設';

  @override
  String get shouldNotEmpty => '此欄位必填';

  @override
  String get alreadyExists => '此名稱已被使用';

  @override
  String get create => '建立';

  @override
  String get enterName => '請輸入名稱';

  @override
  String get name => '名稱';

  @override
  String get invalidName => '名稱無效';
}
