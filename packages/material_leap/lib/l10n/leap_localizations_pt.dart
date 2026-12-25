// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'leap_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Portuguese (`pt`).
class LeapLocalizationsPt extends LeapLocalizations {
  LeapLocalizationsPt([String locale = 'pt']) : super(locale);

  @override
  String get color => 'Cor';

  @override
  String get red => 'Vermelho';

  @override
  String get green => 'Verde';

  @override
  String get blue => 'Azul';

  @override
  String get minimize => 'Minimizar';

  @override
  String get maximize => 'Maximizar';

  @override
  String get close => 'Fechar';

  @override
  String get exitAlwaysOnTop => 'Desativar «Sempre no topo»';

  @override
  String get alwaysOnTop => 'Sempre no topo';

  @override
  String get exitFullScreen => 'Sair do ecrã inteiro';

  @override
  String get fullScreen => 'Ecrã inteiro';

  @override
  String get restore => 'Restaurar';

  @override
  String get copyMessage => 'Copiado para a área de transferência';

  @override
  String get reset => 'Repor';

  @override
  String get shouldNotEmpty => 'Este campo não pode ficar vazio';

  @override
  String get alreadyExists => 'Este nome já está a ser utilizado';

  @override
  String get create => 'Criar';

  @override
  String get enterName => 'Introduza um nome';

  @override
  String get name => 'Nome';

  @override
  String get invalidName => 'Nome inválido';
}

/// The translations for Portuguese, as used in Brazil (`pt_BR`).
class LeapLocalizationsPtBr extends LeapLocalizationsPt {
  LeapLocalizationsPtBr() : super('pt_BR');

  @override
  String get color => 'Cor';

  @override
  String get red => 'Vermelho';

  @override
  String get green => 'Verde';

  @override
  String get blue => 'Azul';

  @override
  String get minimize => 'Minimizar';

  @override
  String get maximize => 'Maximizar';

  @override
  String get close => 'Fechar';

  @override
  String get exitAlwaysOnTop => 'Desativar “Sempre no topo”';

  @override
  String get alwaysOnTop => 'Sempre no topo';

  @override
  String get exitFullScreen => 'Sair da tela cheia';

  @override
  String get fullScreen => 'Tela cheia';

  @override
  String get restore => 'Restaurar';

  @override
  String get copyMessage => 'Copiado para a área de transferência';

  @override
  String get reset => 'Redefinir';

  @override
  String get shouldNotEmpty => 'Este campo não pode ficar vazio';

  @override
  String get alreadyExists => 'Este nome já está em uso';

  @override
  String get create => 'Criar';

  @override
  String get enterName => 'Digite um nome';

  @override
  String get name => 'Nome';

  @override
  String get invalidName => 'Nome inválido';
}
