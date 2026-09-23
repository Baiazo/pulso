import '../entities/enums.dart';
import 'context_classifier.dart';
import 'context_clustering.dart';

/// Qual classificador de contexto está em uso. A regra fixa do §12.2
/// continua acessível por opção — o TCC compara as duas.
enum ContextStrategy {
  /// Regra fixa do §12.2 (velocidade 0/60 km/h, arrefecimento 70 °C).
  regra,

  /// Agrupamento por veículo sobre [clusterFeaturesDemanda].
  agrupamento,

  /// Variante secundária: agrupamento sobre [clusterFeaturesComEct].
  agrupamentoComEct,
}

/// Estratégia usada quando o usuário não escolheu nenhuma.
const ContextStrategy defaultContextStrategy = ContextStrategy.regra;

extension ContextStrategyInfo on ContextStrategy {
  String get jsonValue => switch (this) {
        ContextStrategy.regra => 'regra',
        ContextStrategy.agrupamento => 'agrupamento',
        ContextStrategy.agrupamentoComEct => 'agrupamento_ect',
      };

  static ContextStrategy fromJsonValue(String v) => switch (v) {
        'regra' => ContextStrategy.regra,
        'agrupamento' => ContextStrategy.agrupamento,
        'agrupamento_ect' => ContextStrategy.agrupamentoComEct,
        _ => throw ArgumentError('estratégia de contexto desconhecida: $v'),
      };

  /// Variáveis do agrupamento, ou `null` na regra.
  List<ClusterFeature>? get clusterFeatures => switch (this) {
        ContextStrategy.regra => null,
        ContextStrategy.agrupamento => clusterFeaturesDemanda,
        ContextStrategy.agrupamentoComEct => clusterFeaturesComEct,
      };

  /// Variáveis do agrupamento que o veículo não informa, dadas as chaves
  /// dos PIDs suportados (RF03). Vazio na regra, ou quando dá para usar.
  List<String> variaveisAusentes(Set<String> pidsSuportados) => [
        for (final f in clusterFeatures ?? const <ClusterFeature>[])
          if (!pidsSuportados.contains(f.pidKey)) f.pidKey,
      ];

  /// Se a estratégia consegue operar num veículo com esses PIDs.
  bool suportadaPor(Set<String> pidsSuportados) =>
      variaveisAusentes(pidsSuportados).isEmpty;
}

/// Estado do contexto operacional dentro de uma sessão: guarda o último
/// valor lido de cada PID de entrada e classifica cada leitura.
///
/// É o que o `SamplingScheduler` (e o gerador de evidências) consultam
/// antes de gravar uma leitura. Com [model] nulo, é exatamente a regra do
/// §12.2. Com modelo, a leitura vai para o grupo mais próximo — e volta
/// para a regra quando o ponto é novidade para o modelo ou quando alguma
/// variável ainda não foi lida na sessão. Os dois casos são contados, para
/// que a evidência mostre quanto do tempo o agrupamento de fato decidiu.
class ContextTracker {
  ContextTracker({this.features, this.model})
      : assert(
          model == null || features != null,
          'modelo de agrupamento sem variáveis de agrupamento',
        );

  /// Variáveis do agrupamento configurado — definem [inputPids] mesmo
  /// antes de existir modelo, para que a ordem de leitura de cada ciclo
  /// (e portanto os pontos de treino) seja a mesma antes e depois do
  /// treino.
  final List<ClusterFeature>? features;

  final ContextModel? model;

  final Map<String, ({double value, DateTime ts})> _last = {};

  int leiturasEmGrupo = 0;
  int fallbackNovidade = 0;
  int fallbackSemDados = 0;

  /// PIDs que precisam ser lidos antes de classificar qualquer leitura do
  /// ciclo. `vehicle_speed` sempre primeiro: é o PID que marca o início de
  /// um ciclo quando as leituras são reprocessadas a partir do banco.
  List<String> get inputPids => [
        ...contextInputPids,
        for (final f in features ?? const <ClusterFeature>[])
          if (!contextInputPids.contains(f.pidKey)) f.pidKey,
      ];

  bool isInput(String pidKey) => inputPids.contains(pidKey);

  /// Se [pidKey] já foi lido nesta sessão.
  bool hasObserved(String pidKey) => _last.containsKey(pidKey);

  void observe(String pidKey, double value, DateTime ts) {
    _last[pidKey] = (value: value, ts: _naResolucaoDoBanco(ts));
  }

  /// O banco guarda instantes em segundos inteiros (`DateTimeColumn`
  /// padrão do drift), e é desses instantes que a migração reclassifica o
  /// histórico. Se o rastreador usasse a fração de segundo que o agendador
  /// tem na hora (ciclo de 200 ms), a extrapolação do tempo desde a
  /// partida daria valores diferentes online e na migração, e uma leitura
  /// perto da fronteira de um grupo cairia em grupos diferentes nos dois
  /// caminhos. Trabalhando na mesma resolução do banco, os dois coincidem
  /// exatamente. O custo é até 1 s de atraso no tempo de motor extrapolado,
  /// irrelevante contra a escala de 300 s da variável.
  static DateTime _naResolucaoDoBanco(DateTime ts) {
    final ms = ts.millisecondsSinceEpoch;
    return DateTime.fromMillisecondsSinceEpoch(ms - ms % 1000, isUtc: ts.isUtc);
  }

  /// Último valor conhecido de [pidKey] no instante [ts].
  ///
  /// `run_time_since_start` é extrapolado pelo tempo decorrido desde a
  /// última leitura dele: no app esse PID é `sobDemanda` (§10), lido uma
  /// vez no começo da sessão, e o tempo de funcionamento anda junto com o
  /// relógio. Os instantes são contados em segundos inteiros
  /// ([_naResolucaoDoBanco]).
  double? valueAt(String pidKey, DateTime ts) {
    final last = _last[pidKey];
    if (last == null) return null;
    if (pidKey == 'run_time_since_start') {
      final decorrido =
          _naResolucaoDoBanco(ts).difference(last.ts).inMilliseconds / 1000.0;
      return last.value + (decorrido > 0 ? decorrido : 0);
    }
    return last.value;
  }

  /// Contexto pela regra do §12.2, com os mesmos valores iniciais que o
  /// agendador sempre usou quando nada foi lido ainda.
  OperatingContext ruleContext() => classifyContext(
        speedKmh: _last['vehicle_speed']?.value ?? 0,
        coolantTempC: _last['coolant_temp']?.value ?? 90,
      );

  /// Ponto do agrupamento no instante [ts], ou `null` se alguma variável
  /// ainda não foi lida.
  List<double>? featureVector(DateTime ts) {
    final fs = features;
    if (fs == null) return null;
    final v = <double>[];
    for (final f in fs) {
      final x = valueAt(f.pidKey, ts);
      if (x == null) return null;
      v.add(x);
    }
    return v;
  }

  /// Classifica uma leitura feita em [ts] e conta de onde veio a decisão
  /// (grupo, novidade, falta de dado).
  OperatingContext classify(DateTime ts) => _classify(ts, count: true);

  /// Contexto atual, sem contar — para exibição (painel ao vivo, modo
  /// direção), que não é leitura gravada.
  OperatingContext current(DateTime ts) => _classify(ts, count: false);

  OperatingContext _classify(DateTime ts, {required bool count}) {
    final m = model;
    if (m == null) return ruleContext();
    switch (m.assign((pidKey) => valueAt(pidKey, ts))) {
      case AssignedToGroup(:final index):
        if (count) leiturasEmGrupo++;
        return OperatingContext.grupo(versao: m.versao, indice: index);
      case NoveltyFallback():
        if (count) fallbackNovidade++;
        return ruleContext();
      case MissingFeatureFallback():
        if (count) fallbackSemDados++;
        return ruleContext();
    }
  }
}
