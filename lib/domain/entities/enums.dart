/// Enums compartilhados entre entidades (§11) — cada um vira uma coluna
/// TEXT no banco (guardando `.name`) e uma chave `snake_case` no JSON
/// (§2.1, regra 4), nunca o índice numérico: renumerar o enum no código
/// não pode corromper dado já persistido.
library;

/// Contexto operacional do veículo no momento da leitura (§12.2) — a
/// baseline é segmentada por isso, não por parâmetro sozinho.
///
/// Era um `enum` com os quatro contextos da regra fixa. Virou classe
/// porque o contexto agora pode vir de duas fontes, escolhidas por opção
/// (`ContextStrategy`):
///
/// - a regra do §12.2 — os quatro valores constantes abaixo;
/// - o agrupamento por veículo (`context_clustering.dart`) — um grupo
///   `g<versão>_<índice>` por centróide do modelo treinado. O número de
///   grupos não é fixo, então não cabe num enum.
///
/// A identidade é o próprio [jsonValue], que é o que vai para a coluna
/// `contexto` do banco e para o JSON exportado (§2.1, regra 4). Os quatro
/// valores da regra continuam gravados com as mesmas strings de antes,
/// então nenhum dado já persistido muda de significado.
final class OperatingContext {
  const OperatingContext._(this.jsonValue);

  /// Grupo [indice] do modelo de agrupamento [versao] de um veículo.
  factory OperatingContext.grupo({required int versao, required int indice}) {
    if (versao < 1 || indice < 0) {
      throw ArgumentError('grupo inválido: versão $versao, índice $indice');
    }
    return OperatingContext._('g${versao}_$indice');
  }

  static const OperatingContext paradoFrio = OperatingContext._('parado_frio');
  static const OperatingContext paradoQuente = OperatingContext._('parado_quente');
  static const OperatingContext urbano = OperatingContext._('urbano');
  static const OperatingContext rodovia = OperatingContext._('rodovia');

  /// Os quatro contextos da regra fixa do §12.2, na ordem do antigo enum.
  static const List<OperatingContext> regra = [
    paradoFrio,
    paradoQuente,
    urbano,
    rodovia,
  ];

  static final RegExp _grupoPattern = RegExp(r'^g([1-9][0-9]*)_(0|[1-9][0-9]*)$');

  final String jsonValue;

  /// Compatível com o `.name` do antigo enum para os quatro contextos da
  /// regra (`paradoFrio`...); para grupos, o próprio [jsonValue]. Só é
  /// usado em chaves em memória (debounce), nunca persistido.
  String get name => switch (jsonValue) {
        'parado_frio' => 'paradoFrio',
        'parado_quente' => 'paradoQuente',
        _ => jsonValue,
      };

  bool get isGrupo => _grupoPattern.hasMatch(jsonValue);

  /// Versão do modelo de agrupamento, ou `null` para contexto da regra.
  int? get versaoGrupo {
    final m = _grupoPattern.firstMatch(jsonValue);
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// Índice do grupo dentro do modelo, ou `null` para contexto da regra.
  int? get indiceGrupo {
    final m = _grupoPattern.firstMatch(jsonValue);
    return m == null ? null : int.parse(m.group(2)!);
  }

  @override
  bool operator ==(Object other) =>
      other is OperatingContext && other.jsonValue == jsonValue;

  @override
  int get hashCode => jsonValue.hashCode;

  @override
  String toString() => 'OperatingContext.$name';
}

enum FuelType { gasolinaComum, gasolinaAditivada, etanol, flex }

enum SessionOrigin { real, simulado }

enum DtcEventType { ativo, pendente, permanente }

enum AnomalyType { pontual, tendencia }

/// §12.4: `3 ≤ |z| < 4` atenção · `4 ≤ |z| < 6` sério · `|z| ≥ 6` crítico.
enum AnomalySeverity { atencao, serio, critico }

extension OperatingContextJson on OperatingContext {
  static OperatingContext fromJsonValue(String v) {
    for (final c in OperatingContext.regra) {
      if (c.jsonValue == v) return c;
    }
    final m = OperatingContext._grupoPattern.firstMatch(v);
    if (m != null) {
      return OperatingContext.grupo(
        versao: int.parse(m.group(1)!),
        indice: int.parse(m.group(2)!),
      );
    }
    throw ArgumentError('contexto desconhecido: $v');
  }
}

extension FuelTypeJson on FuelType {
  String get jsonValue => switch (this) {
        FuelType.gasolinaComum => 'gasolina_comum',
        FuelType.gasolinaAditivada => 'gasolina_aditivada',
        FuelType.etanol => 'etanol',
        FuelType.flex => 'flex',
      };

  static FuelType fromJsonValue(String v) => switch (v) {
        'gasolina_comum' => FuelType.gasolinaComum,
        'gasolina_aditivada' => FuelType.gasolinaAditivada,
        'etanol' => FuelType.etanol,
        'flex' => FuelType.flex,
        _ => throw ArgumentError('tipo_combustivel desconhecido: $v'),
      };
}

extension SessionOriginJson on SessionOrigin {
  String get jsonValue => switch (this) {
        SessionOrigin.real => 'real',
        SessionOrigin.simulado => 'simulado',
      };

  static SessionOrigin fromJsonValue(String v) => switch (v) {
        'real' => SessionOrigin.real,
        'simulado' => SessionOrigin.simulado,
        _ => throw ArgumentError('origem desconhecida: $v'),
      };
}

extension DtcEventTypeJson on DtcEventType {
  String get jsonValue => switch (this) {
        DtcEventType.ativo => 'ativo',
        DtcEventType.pendente => 'pendente',
        DtcEventType.permanente => 'permanente',
      };

  static DtcEventType fromJsonValue(String v) => switch (v) {
        'ativo' => DtcEventType.ativo,
        'pendente' => DtcEventType.pendente,
        'permanente' => DtcEventType.permanente,
        _ => throw ArgumentError('tipo de DTC desconhecido: $v'),
      };
}

extension AnomalyTypeJson on AnomalyType {
  String get jsonValue => switch (this) {
        AnomalyType.pontual => 'pontual',
        AnomalyType.tendencia => 'tendencia',
      };

  static AnomalyType fromJsonValue(String v) => switch (v) {
        'pontual' => AnomalyType.pontual,
        'tendencia' => AnomalyType.tendencia,
        _ => throw ArgumentError('tipo de anomalia desconhecido: $v'),
      };
}

extension AnomalySeverityJson on AnomalySeverity {
  String get jsonValue => switch (this) {
        AnomalySeverity.atencao => 'atencao',
        AnomalySeverity.serio => 'serio',
        AnomalySeverity.critico => 'critico',
      };

  static AnomalySeverity fromJsonValue(String v) => switch (v) {
        'atencao' => AnomalySeverity.atencao,
        'serio' => AnomalySeverity.serio,
        'critico' => AnomalySeverity.critico,
        _ => throw ArgumentError('severidade desconhecida: $v'),
      };
}
