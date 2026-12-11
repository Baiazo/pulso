import 'dart:async';

import '../../../domain/analysis/context_tracker.dart';
import '../../../domain/entities/reading.dart';
import '../../repositories/reading_repository.dart';
import '../elm327/elm327_client.dart';
import '../pids/pid_definition.dart';

/// Rodízio por prioridade (§10) — nunca mantém lista própria de PIDs: lê
/// `PidDefinition.priority` do catálogo já restrito aos PIDs suportados
/// (item 6), então incluir um parâmetro novo no catálogo nunca fica
/// esquecido no agendamento.
///
/// `sobDemanda` fica fora do rodízio regular — é acionado por ação do
/// usuário ou início/fim de sessão (§10), não por este ciclo.
class SamplingScheduler {
  SamplingScheduler({
    required this._client,
    required this._readingRepository,
    required List<PidDefinition> supportedCatalog,
    this.cycleInterval = const Duration(milliseconds: 200),
    this.onReading,
    ContextTracker? contextTracker,
  })  : _catalog = supportedCatalog,
        contextTracker = contextTracker ?? ContextTracker();

  final Elm327Client _client;
  final ReadingRepository _readingRepository;
  final List<PidDefinition> _catalog;
  final Duration cycleInterval;

  /// Chamado depois de cada leitura persistida — é o que alimenta o
  /// motor de análise (item 10) sem o agendador precisar conhecê-lo;
  /// quem monta o app decide o que fazer com cada leitura.
  final Future<void> Function(Reading reading)? onReading;

  Timer? _timer;
  int? _sessionId;
  int _cycle = 0;

  /// Contexto operacional (§12.2) de cada leitura: regra fixa ou
  /// agrupamento, conforme o rastreador que quem monta a sessão passar.
  /// Guarda os últimos valores lidos das entradas do contexto.
  final ContextTracker contextTracker;

  final Map<String, int> _sampleCounts = {};

  /// Consultas feitas a cada entrada `sobDemanda` do contexto nesta sessão.
  final Map<String, int> _tentativasSobDemanda = {};

  /// Quantos ciclos seguidos uma entrada `sobDemanda` do contexto é pedida
  /// enquanto não responder. Um PID suportado que falha sempre não pode
  /// ocupar o barramento a sessão inteira.
  static const int maxTentativasSobDemanda = 10;
  final Map<String, DateTime> _firstSampleAt = {};

  bool get isRunning => _sessionId != null;

  /// Taxa efetiva medida por PID (§10: "a resposta precisa ser medida, não
  /// estimada") — amostras / tempo decorrido desde a primeira amostra
  /// daquele PID nesta sessão.
  Map<String, double> effectiveHzByPid({DateTime Function()? now}) {
    final clock = now ?? DateTime.now;
    final result = <String, double>{};
    for (final entry in _sampleCounts.entries) {
      final firstAt = _firstSampleAt[entry.key];
      if (firstAt == null) continue;
      final elapsedS = clock().difference(firstAt).inMilliseconds / 1000.0;
      result[entry.key] = elapsedS <= 0 ? 0 : entry.value / elapsedS;
    }
    return result;
  }

  /// Associa uma sessão sem armar o `Timer` — usado em teste, onde os
  /// ciclos são disparados manualmente via [tick] (determinístico, sem
  /// depender de relógio real).
  void attachSession(int sessionId) {
    _sessionId = sessionId;
    _cycle = 0;
    _tentativasSobDemanda.clear();
    _sampleCounts.clear();
    _firstSampleAt.clear();
  }

  void start(int sessionId) {
    attachSession(sessionId);
    _timer?.cancel();
    _timer = Timer.periodic(cycleInterval, (_) => tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _sessionId = null;
  }

  List<PidDefinition> _duePidsForCycle(int cycle) {
    final due = <PidDefinition>[];
    for (final def in _catalog) {
      switch (def.priority) {
        case SamplingPriority.alta:
          due.add(def);
        case SamplingPriority.media:
          if (cycle % 5 == 0) due.add(def);
        case SamplingPriority.baixa:
          if (cycle % 30 == 0) due.add(def);
        case SamplingPriority.sobDemanda:
          break;
      }
    }
    return due;
  }

  bool _tickInProgress = false;

  /// Um ciclo do rodízio. Público para que os testes disparem ciclos sem
  /// depender de `Timer` real — a lógica é a mesma que o `Timer.periodic`
  /// de [start] chama.
  ///
  /// Reentrância guardada: `Timer.periodic` não espera o callback anterior
  /// terminar, e o ciclo inteiro (todos os PIDs `alta` + o que mais
  /// vencer) pode legitimamente demorar mais que `cycleInterval` — sem a
  /// guarda, dois ciclos correndo ao mesmo tempo disputam `_cycle` e
  /// produzem contagem errada (foi exatamente o bug encontrado ao testar
  /// isso com 35 ciclos).
  Future<void> tick() async {
    if (_tickInProgress) return;
    final sessionId = _sessionId;
    if (sessionId == null) return;

    _tickInProgress = true;
    try {
      await _runCycle(sessionId);
    } finally {
      _tickInProgress = false;
    }
  }

  Future<void> _runCycle(int sessionId) async {
    final duePids = _duePidsForCycle(_cycle);
    _cycle++;

    // Duas etapas: primeiro as entradas do contexto, na ordem de
    // `ContextTracker.inputPids` (velocidade à frente), depois o resto. As
    // entradas só são gravadas depois que TODAS as do ciclo foram lidas —
    // senão a própria leitura de velocidade do primeiro ciclo seria
    // classificada com o arrefecimento inicial inventado. Entrada
    // `sobDemanda` (o tempo desde a partida, usado pelo agrupamento) é
    // lida no começo da sessão — o "início de sessão" do §10 — e
    // extrapolada pelo relógio dali em diante. Se a consulta falhar
    // (NO DATA, timeout), é repetida nos ciclos seguintes até
    // [maxTentativasSobDemanda]: sem ela a sessão inteira ficaria sem
    // agrupamento.
    final byKey = {for (final d in _catalog) d.key: d};
    final inputDefs = <PidDefinition>[
      for (final key in contextTracker.inputPids)
        if (byKey[key] case final def?)
          if (duePids.contains(def) || _pedirSobDemanda(def)) def,
    ];

    // Cada leitura é gravada com o instante em que foi LIDA, o mesmo que o
    // rastreador observou: a migração reconstrói o contexto a partir do
    // instante gravado, e um segundo virando entre ler e gravar faria o
    // tempo desde a partida extrapolado diferir de 1 s entre os dois
    // caminhos.
    final inputs = <(PidDefinition, double, DateTime)>[];
    for (final def in inputDefs) {
      if (_sessionId != sessionId) return; // sessão encerrada no meio do ciclo
      final value = (await _client.readPid(def)).valueOrNull;
      if (value == null) continue; // NO DATA/timeout — não persiste, ciclo segue
      final ts = DateTime.now();
      contextTracker.observe(def.key, value, ts);
      inputs.add((def, value, ts));
    }
    for (final (def, value, ts) in inputs) {
      await _persist(sessionId, def, value, ts);
    }

    for (final def in duePids.where((d) => !inputDefs.contains(d))) {
      if (_sessionId != sessionId) return;
      final value = (await _client.readPid(def)).valueOrNull;
      if (value == null) continue;
      await _persist(sessionId, def, value, DateTime.now());
    }
  }

  bool _pedirSobDemanda(PidDefinition def) {
    if (def.priority != SamplingPriority.sobDemanda) return false;
    if (contextTracker.hasObserved(def.key)) return false;
    final tentativas = _tentativasSobDemanda[def.key] ?? 0;
    if (tentativas >= maxTentativasSobDemanda) return false;
    _tentativasSobDemanda[def.key] = tentativas + 1;
    return true;
  }

  Future<void> _persist(
    int sessionId,
    PidDefinition def,
    double value,
    DateTime ts,
  ) async {
    // [stop] não espera o ciclo em andamento terminar — com o adaptador
    // caído, cada consulta pendente só volta no timeout, e encerrar a
    // sessão não pode depender disso. O que esse ciclo ainda ler depois
    // do `stop` é descartado aqui: a sessão já foi fechada no banco, com
    // resumo e tendência (§12.5) calculados, e uma leitura gravada depois
    // ficaria fora deles.
    if (_sessionId != sessionId) return;
    final reading = await _readingRepository.record(
      sessionId: sessionId,
      ts: ts,
      pidKey: def.key,
      valor: value,
      contexto: contextTracker.classify(ts),
    );
    await onReading?.call(reading);

    _sampleCounts.update(def.key, (n) => n + 1, ifAbsent: () => 1);
    _firstSampleAt.putIfAbsent(def.key, DateTime.now);
  }
}
