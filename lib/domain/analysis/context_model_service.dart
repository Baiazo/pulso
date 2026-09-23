import '../../data/repositories/anomaly_repository.dart';
import '../../data/repositories/context_model_repository.dart';
import '../../data/repositories/reading_repository.dart';
import '../../data/repositories/session_repository.dart';
import '../entities/enums.dart';
import '../entities/reading.dart';
import 'analysis_engine.dart';
import 'context_clustering.dart';
import 'context_tracker.dart';

/// Sessões encerradas necessárias antes do primeiro treino. Até lá — e
/// sempre que o treino não encontrar um k viável — a regra do §12.2 opera
/// sozinha: é a partida a frio.
const int sessoesParaTreino = 3;

/// O que aconteceu na ativação do agrupamento, para log e evidência.
class ContextActivation {
  const ContextActivation({
    required this.model,
    required this.sessoesUsadas,
    required this.ciclosExcluidos,
    required this.leiturasMigradas,
    required this.baselinesMigradas,
  });

  /// `null` quando nenhum k foi viável — continua na regra.
  final ContextModel? model;
  final int sessoesUsadas;

  /// Ciclos fora do treino por terem anomalia pontual numa variável do
  /// agrupamento — o modelo não deve aprender um regime de falha como
  /// "normal". O casamento é pelo instante gravado, que tem resolução de
  /// segundo: no app (ciclo de 200 ms) uma anomalia tira do treino todos
  /// os ciclos daquele segundo. É conservador de propósito — a anomalia
  /// não guarda o id da leitura que a disparou.
  final int ciclosExcluidos;

  final int leiturasMigradas;
  final int baselinesMigradas;
}

/// Parte as leituras de uma sessão (na ordem de gravação) em ciclos de
/// amostragem.
///
/// Em cada ciclo o agendador grava primeiro um bloco com as entradas do
/// contexto, na ordem de [inputPids] (`ContextTracker.inputPids`), e
/// depois o resto. Um ciclo novo começa numa entrada que vem depois de
/// uma leitura que não é entrada, ou que não avança na ordem de
/// [inputPids] dentro do bloco atual.
///
/// Não basta abrir ciclo em cada `vehicle_speed`: quando a velocidade
/// responde NO DATA o agendador não a grava, e o ciclo seria fundido ao
/// anterior — a migração observaria as entradas dos dois antes de
/// classificar, e as leituras do primeiro receberiam rpm/carga do segundo.
/// Um ciclo sem nenhuma entrada gravada continua fundido ao anterior, e
/// isso é correto: sem entrada nova, o online classificou aquelas leituras
/// com os mesmos valores.
///
/// Limite conhecido: o banco não guarda o número do ciclo. Uma rajada de
/// NO DATA que atravesse a fronteira — o ciclo `c` perde as leituras que
/// não são entrada, o `c + 1` perde as primeiras entradas — deixa a
/// gravação indistinguível de um ciclo só, e as leituras de `c` são
/// reclassificadas com as entradas de `c + 1` (no máximo um ciclo, 200 ms
/// no app). Fechar isso exigiria gravar o ciclo em `readings`.
List<List<Reading>> splitIntoCycles(
  List<Reading> readingsInOrder, {
  required List<String> inputPids,
}) {
  final cycles = <List<Reading>>[];
  var ultimaEntrada = -1; // posição em inputPids da última entrada do bloco
  var depoisDoBloco = false; // já passou alguma leitura que não é entrada
  for (final r in readingsInOrder) {
    final i = inputPids.indexOf(r.pidKey);
    final abre = cycles.isEmpty || (i >= 0 && (depoisDoBloco || i <= ultimaEntrada));
    if (abre) {
      cycles.add([]);
      ultimaEntrada = -1;
      depoisDoBloco = false;
    }
    cycles.last.add(r);
    if (i >= 0) {
      ultimaEntrada = i;
    } else {
      depoisDoBloco = true;
    }
  }
  return cycles;
}

/// Treino, persistência e migração do modelo de agrupamento de contexto.
///
/// Ciclo de vida, por veículo:
///
/// 1. **Partida a frio.** Sem modelo, [trackerFor] devolve um rastreador
///    que classifica pela regra — o sistema funciona desde a primeira
///    leitura, exatamente como antes.
/// 2. **Treino.** Ao fim de cada sessão, [afterSession] verifica se já há
///    [sessoesParaTreino] sessões encerradas com dados das variáveis do
///    agrupamento. Havendo, treina sobre um ponto por ciclo de amostragem
///    de todas elas.
/// 3. **Migração, não recomeço.** O histórico inteiro do veículo é
///    reprocessado com o modelo novo ([AnalysisEngine.rebuildBaselines]),
///    e cada `(pid, grupo)` já nasce com as leituras que lhe caberiam.
///    Recomeçar deixaria o detector cego por duas sessões sem necessidade;
///    converter as baselines da regra é impossível, porque as partições
///    não se correspondem. As baselines da regra ficam intactas — o portão
///    de novidade e a opção de voltar à regra dependem delas.
/// 4. **Congelamento.** O modelo não é retreinado sozinho: rótulo que muda
///    de significado entre sessões não acumula baseline.
class ContextModelService {
  ContextModelService({
    required this.strategy,
    required this._models,
    required this._sessions,
    required this._readings,
    required this._anomalies,
    required this._engine,
  });

  final ContextStrategy strategy;
  final ContextModelRepository _models;
  final SessionRepository _sessions;
  final ReadingRepository _readings;
  final AnomalyRepository _anomalies;
  final AnalysisEngine _engine;

  Future<ContextModel?> activeModel(int vehicleId) async {
    if (strategy.clusterFeatures == null) return null;
    final stored = await _models.latest(vehicleId: vehicleId, estrategia: strategy);
    return stored?.model;
  }

  /// Rastreador de contexto para uma sessão nova do veículo.
  Future<ContextTracker> trackerFor(int vehicleId) async => ContextTracker(
        features: strategy.clusterFeatures,
        model: await activeModel(vehicleId),
      );

  /// Chamado depois que uma sessão foi finalizada e encerrada. Devolve
  /// `null` quando não há nada a fazer (regra, modelo já treinado,
  /// sessões insuficientes, ou veículo que não informa alguma variável do
  /// agrupamento).
  ///
  /// [pidsSuportados], quando informado, são as chaves dos PIDs que o
  /// veículo suporta (RF03). Sem alguma variável do agrupamento — o caso
  /// típico é o tempo desde a partida (PID 1F), que nem todo ECU expõe —
  /// nenhuma sessão rende ponto de treino, e percorrer o histórico a cada
  /// fim de sessão só para descobrir isso de novo é custo sem retorno.
  Future<ContextActivation?> afterSession({
    required int vehicleId,
    required DateTime agora,
    Set<String>? pidsSuportados,
  }) async {
    final features = strategy.clusterFeatures;
    if (features == null) return null;
    if (pidsSuportados != null && !strategy.suportadaPor(pidsSuportados)) {
      return null;
    }
    if (await activeModel(vehicleId) != null) return null;

    final sessions = (await _sessions.forVehicle(vehicleId))
        .where((s) => s.encerradaEm != null)
        .toList()
      ..sort((a, b) => a.id!.compareTo(b.id!));
    if (sessions.length < sessoesParaTreino) return null;

    final featurePids = {for (final f in features) f.pidKey};
    final inputPids = ContextTracker(features: features).inputPids;
    final points = <List<double>>[];
    var excluidos = 0;
    // Só conta como sessão de treino a que rendeu algum ponto. Uma sessão
    // gravada na regra não tem `run_time_since_start` (é `sobDemanda`, e a
    // regra não o pede), então não gera ponto nenhum — sem esta contagem,
    // quem trocasse para o agrupamento depois de 3 sessões na regra teria
    // um modelo treinado só com a primeira sessão nova.
    //
    // Duas passadas: esta só extrai os pontos, uma sessão por vez, sem
    // guardar as leituras; a migração relê o histórico só se o treino
    // acontecer. Assim um veículo que ainda não tem sessões suficientes
    // não carrega o histórico inteiro na memória a cada fim de sessão.
    var sessoesComPontos = 0;
    for (final s in sessions) {
      final readings = await _orderedReadings(s.id!);
      final anomalyTs = {
        for (final a in await _anomalies.forSession(s.id!))
          if (a.tipo == AnomalyType.pontual && featurePids.contains(a.pidKey))
            a.ts.millisecondsSinceEpoch,
      };
      final tracker = ContextTracker(features: features);
      final antes = points.length;
      for (final cycle in splitIntoCycles(readings, inputPids: inputPids)) {
        for (final r in cycle.where((r) => tracker.isInput(r.pidKey))) {
          tracker.observe(r.pidKey, r.valor, r.ts);
        }
        final contaminado = cycle.any(
          (r) =>
              featurePids.contains(r.pidKey) &&
              anomalyTs.contains(r.ts.millisecondsSinceEpoch),
        );
        final v = tracker.featureVector(cycle.first.ts);
        if (v == null) continue;
        if (contaminado) {
          excluidos++;
          continue;
        }
        points.add(v);
      }
      if (points.length > antes) sessoesComPontos++;
    }
    if (sessoesComPontos < sessoesParaTreino) return null;

    // Versão nova em relação a TODAS as estratégias do veículo: os grupos
    // `g<versão>_*` de `agrupamento` e de `agrupamento_ect` não podem
    // coincidir, senão trocar de variante misturaria as baselines das duas.
    var versao = 1;
    for (final e in ContextStrategy.values) {
      final m = await _models.latest(vehicleId: vehicleId, estrategia: e);
      if (m != null && m.model.versao >= versao) versao = m.model.versao + 1;
    }

    final model = trainContextModel(points, features: features, versao: versao);
    if (model == null) {
      return ContextActivation(
        model: null,
        sessoesUsadas: sessoesComPontos,
        ciclosExcluidos: excluidos,
        leiturasMigradas: 0,
        baselinesMigradas: 0,
      );
    }

    // Migração ANTES de gravar o modelo: se o app morrer no meio, não há
    // modelo salvo e a próxima sessão encerrada tenta de novo, com a mesma
    // versão. Como nenhum modelo dessa versão foi salvo, toda baseline de
    // grupo dela só pode ter vindo de uma tentativa interrompida — que
    // pode ter treinado outro modelo (com mais dados, ou outra variante),
    // em que `g<versão>_1` era outro regime. Apaga tudo antes de
    // reconstruir.
    await _engine.discardBaselines(
      vehicleId: vehicleId,
      contextos: [
        for (var i = 0; i < kMaxGrupos; i++)
          OperatingContext.grupo(versao: versao, indice: i),
      ],
    );
    // A migração reprocessa TODAS as sessões do veículo, inclusive as que
    // nunca foram encerradas (o app morreu no meio da coleta): as leituras
    // delas passaram pelo motor online e estão nas baselines da regra; sem
    // elas, as de grupo ficariam com menos histórico do que o online teria
    // acumulado. O treino, esse sim, usa só sessões encerradas.
    final todas = (await _sessions.forVehicle(vehicleId))
      ..sort((a, b) => a.id!.compareTo(b.id!));
    final entries = <(Reading, OperatingContext)>[];
    for (final s in todas) {
      entries.addAll(
        classifyHistory(await _orderedReadings(s.id!), features: features, model: model),
      );
    }
    final baselines = await _engine.rebuildBaselines(
      vehicleId: vehicleId,
      entries: entries,
    );
    await _models.save(
      vehicleId: vehicleId,
      estrategia: strategy,
      model: model,
      criadoEm: agora,
    );
    return ContextActivation(
      model: model,
      sessoesUsadas: sessoesComPontos,
      ciclosExcluidos: excluidos,
      leiturasMigradas: entries.length,
      baselinesMigradas: baselines,
    );
  }

  Future<List<Reading>> _orderedReadings(int sessionId) async =>
      (await _readings.forSession(sessionId))..sort((a, b) => a.id!.compareTo(b.id!));
}

/// Contexto que cada leitura de uma sessão teria recebido com [model] — a
/// mesma sequência do agendador: em cada ciclo, primeiro todas as entradas
/// do contexto são observadas, depois cada leitura é classificada no seu
/// instante. Leituras que caem de volta na regra (novidade, variável
/// ausente) ficam de fora: a baseline da regra já as contém.
List<(Reading, OperatingContext)> classifyHistory(
  List<Reading> readingsInOrder, {
  required List<ClusterFeature> features,
  required ContextModel model,
}) {
  final tracker = ContextTracker(features: features, model: model);
  final out = <(Reading, OperatingContext)>[];
  for (final cycle in splitIntoCycles(readingsInOrder, inputPids: tracker.inputPids)) {
    for (final r in cycle.where((r) => tracker.isInput(r.pidKey))) {
      tracker.observe(r.pidKey, r.valor, r.ts);
    }
    for (final r in cycle) {
      final ctx = tracker.classify(r.ts);
      if (ctx.isGrupo) out.add((r, ctx));
    }
  }
  return out;
}
