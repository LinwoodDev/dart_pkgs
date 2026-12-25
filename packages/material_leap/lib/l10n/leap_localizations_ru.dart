// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'leap_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class LeapLocalizationsRu extends LeapLocalizations {
  LeapLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get color => 'Цвет';

  @override
  String get red => 'Красный';

  @override
  String get green => 'Зелёный';

  @override
  String get blue => 'Синий';

  @override
  String get minimize => 'Свернуть';

  @override
  String get maximize => 'Развернуть';

  @override
  String get close => 'Закрыть';

  @override
  String get exitAlwaysOnTop => 'Отключить режим «Поверх всех окон»';

  @override
  String get alwaysOnTop => 'Поверх всех окон';

  @override
  String get exitFullScreen => 'Выйти из полноэкранного режима';

  @override
  String get fullScreen => 'Во весь экран';

  @override
  String get restore => 'Восстановить';

  @override
  String get copyMessage => 'Скопировано в буфер обмена';

  @override
  String get reset => 'Сбросить';

  @override
  String get shouldNotEmpty => 'Поле не может быть пустым';

  @override
  String get alreadyExists => 'Это имя уже занято';

  @override
  String get create => 'Создать';

  @override
  String get enterName => 'Введите имя';

  @override
  String get name => 'Имя';

  @override
  String get invalidName => 'Недопустимое имя';
}
