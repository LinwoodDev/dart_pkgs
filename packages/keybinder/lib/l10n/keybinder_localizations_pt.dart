// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'keybinder_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Portuguese (`pt`).
class KeybinderLocalizationsPt extends KeybinderLocalizations {
  KeybinderLocalizationsPt([String locale = 'pt']) : super(locale);

  @override
  String get clickToSet => 'Clique para definir um atalho';

  @override
  String get pressAnyKey => 'Prima qualquer tecla…';

  @override
  String get controlKey => 'Ctrl';

  @override
  String get shiftKey => 'Shift';

  @override
  String get altKey => 'Alt';

  @override
  String get metaKey => 'Meta';

  @override
  String get reset => 'Repor';

  @override
  String get spaceKey => 'Espaço';

  @override
  String get mediaTrackPreviousKey => 'Faixa anterior';

  @override
  String get mediaTrackNextKey => 'Faixa seguinte';
}

/// The translations for Portuguese, as used in Brazil (`pt_BR`).
class KeybinderLocalizationsPtBr extends KeybinderLocalizationsPt {
  KeybinderLocalizationsPtBr() : super('pt_BR');

  @override
  String get clickToSet => 'Clique para definir um atalho';

  @override
  String get pressAnyKey => 'Pressione qualquer tecla…';

  @override
  String get controlKey => 'Ctrl';

  @override
  String get shiftKey => 'Shift';

  @override
  String get altKey => 'Alt';

  @override
  String get metaKey => 'Meta';

  @override
  String get reset => 'Redefinir';

  @override
  String get spaceKey => 'Espaço';

  @override
  String get mediaTrackPreviousKey => 'Faixa anterior';

  @override
  String get mediaTrackNextKey => 'Próxima faixa';
}
