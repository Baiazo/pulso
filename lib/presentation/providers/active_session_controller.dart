import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/obd/elm327/elm327_client.dart';
import '../../data/obd/pids/pid_catalog.dart';
import '../../data/obd/pids/pid_definition.dart';
import '../../data/obd/pids/supported_pids.dart';
import '../../data/obd/sampling/sampling_scheduler.dart';
import '../../data/repositories/reading_repository.dart';
import '../../domain/analysis/analysis_engine.dart';
import '../../domain/analysis/context_model_service.dart';
import '../../domain/entities/enums.dart';
import '../foreground/foreground_service.dart';
import 'app_providers.dart';
import 'context_strategy_providers.dart';

/// Uma sessão de coleta em andamento, com o agendador já rodando — é o
/// que o painel ao vivo (item 12) observa pra saber o `sessionId` a
/// consultar nos repositórios reativos.
class ActiveSession {
  const ActiveSession({
    required this.vehicleId,
    required this.sessionId,
    required this.scheduler,
    required this.supportedCatalog,
    this.validationMode = false,
  });

  final int vehicleId;
  final int sessionId;
  final SamplingScheduler scheduler;
  final List<PidDefinition> supportedCatalog;

  /// Espelha `Elm327Client.onRawFrame` estar ligado ou não — a tela do
  /// modo de validação (item 16, RF22) observa este campo pra decidir se
  /// mostra a lista de quadros capturados.
  final bool validationMode;
}

final activeSessionProvider =
    NotifierProvider<ActiveSessionController, ActiveSession?>(ActiveSessionController.new);

/// Orquestra a ponta a ponta descrita no §17: descobre PIDs suportados
/// (item 6), abre a sessão (§11), liga o agendador (item 8) ao motor de
/// análise (item 10) via o hook `onReading` — nenhum dos dois precisa
/// conhecer o outro.
class ActiveSessionController extends Notifier<ActiveSession?> {
  // Espelham o que `state` carrega, em campos Dart puros: dentro de um
  // callback de onDispose não dá pra ler `state` nem usar `ref` (passa
  // pelo Ref, que recusa uso durante o próprio ciclo de dispose —
  // "Cannot use Ref or modify other providers inside life-cycles/selectors").
  SamplingScheduler? _runningScheduler;
  AnalysisEngine? _runningEngine;
  Elm327Client? _runningClient;

  /// Serviço do agrupamento de contexto da sessão em andamento, com a
  /// estratégia fixada em `startFor` — é ele, e não a preferência atual,
  /// que decide o treino no fim da sessão, porque foi ele que classificou
  /// as leituras dela. Já carrega os repositórios: o treino roda depois
  /// do `stop` sem voltar a passar pelo `ref`.
  ContextModelService? _runningContextService;

  /// Treino/migração disparado pelo último `stop`, em andamento ou já
  /// concluído. Nunca completa com erro (ver [_trainContextModel]).
  Future<void>? _contextTraining;

  /// Encerramento em andamento — um segundo `stop` (toque duplo no botão
  /// do painel) espera este em vez de finalizar a sessão de novo.
  Future<void>? _stopping;

  /// Para teste: espera o treino/migração disparado pelo último `stop`.
  @visibleForTesting
  Future<void> get contextTraining => _contextTraining ?? Future<void>.value();

  @override
  ActiveSession? build() {
    // Sem isso, o Timer.periodic do agendador (item 8) continua rodando
    // mesmo depois do provider ser descartado — vaza em produção e
    // derruba teste de widget com "Timer ainda pendente".
    ref.onDispose(() => _runningScheduler?.stop());
    return null;
  }

  Future<void> startFor(
    Elm327Client client, {
    required String protocolDescription,
    required SessionOrigin origem,
  }) async {
    final vehicleRepo = ref.read(vehicleRepositoryProvider);
    final sessionRepo = ref.read(sessionRepositoryProvider);
    final readingRepo = ref.read(readingRepositoryProvider);

    final vehicles = await vehicleRepo.all();
    final vehicle = vehicles.isNotEmpty
        ? vehicles.first
        : await vehicleRepo.create(
            vin: 'YV1MZ7B2XPB123456',
            apelido: 'Meu Volvo',
            modelo: 'V40 2019',
            ano: 2019,
            cilindradaL: 2.0,
            tipoCombustivel: FuelType.flex,
          );

    final discovery = await discoverSupportedPids(client);
    final supportedPids = discovery.valueOrNull ?? const <int>{};
    await vehicleRepo.updateSupportedPids(vehicle.id!, supportedPids.toList());
    // Descoberta que falhou (resposta fora do formato esperado, timeout)
    // não pode virar sessão sem nenhuma leitura: sem lista de suportados,
    // consulta o catálogo inteiro — o que o veículo não tiver responde
    // NO DATA e é pulado pelo agendador, como qualquer falha de leitura.
    final supportedCatalog =
        supportedPids.isEmpty ? pidCatalog : filterSupportedCatalog(supportedPids);

    final engine = AnalysisEngine(
      baselineRepository: ref.read(baselineRepositoryProvider),
      anomalyRepository: ref.read(anomalyRepositoryProvider),
      readingRepository: readingRepo,
      trendWatchRepository: ref.read(trendWatchRepositoryProvider),
    );

    // Antes de abrir a sessão nova: nenhuma sessão de execuções anteriores
    // pode continuar aberta, senão ela fica invisível na lista de viagens
    // (que só mostra sessões encerradas) e os botões de exportar dela,
    // inalcançáveis (RF17/RF20).
    await _closeOrphanSessions(engine);

    final session = await sessionRepo.start(
      vehicleId: vehicle.id!,
      iniciadaEm: DateTime.now(),
      protocolo: protocolDescription,
      adaptador: 'ELM327',
      origem: origem,
    );
    _runningEngine = engine;

    // Contexto operacional (§12.2) das leituras desta sessão: regra fixa
    // ou agrupamento, conforme a preferência lida AGORA e fixada até o
    // fim da sessão. Sem modelo treinado para o veículo, o rastreador
    // classifica pela regra (partida a frio), mas já com as variáveis do
    // agrupamento — a ordem de leitura de cada ciclo, e portanto os
    // pontos de treino, é a mesma antes e depois do treino.
    final strategy = await ref.read(contextStrategyProvider.future);
    final contextService = ContextModelService(
      strategy: strategy,
      models: ref.read(contextModelRepositoryProvider),
      sessions: sessionRepo,
      readings: readingRepo,
      anomalies: ref.read(anomalyRepositoryProvider),
      engine: engine,
    );
    // Um treino disparado pelo `stop` anterior pode ainda estar migrando
    // baselines. Se este rastreador já pegasse o modelo novo, esta sessão
    // atualizaria as baselines dos grupos enquanto a migração as
    // reescreve — e a migração, que grava por último, apagaria o que a
    // sessão acumulou. Só acontece quando uma sessão começa logo depois de
    // outra terminar; quem chama `startFor` não espera por ele
    // (`unawaited`), então a UI não trava.
    await _contextTraining;
    final contextTracker = await contextService.trackerFor(vehicle.id!);
    _runningContextService = contextService;

    final scheduler = SamplingScheduler(
      client: client,
      readingRepository: readingRepo,
      supportedCatalog: supportedCatalog,
      contextTracker: contextTracker,
      onReading: (reading) => engine.processReading(
        vehicleId: vehicle.id!,
        sessionId: session.id!,
        reading: reading,
      ),
    );
    scheduler.start(session.id!);
    _runningScheduler = scheduler;
    _runningClient = client;

    // RNF10: sem isso, o Android mata o isolate (e o Timer.periodic do
    // agendador junto) quando a tela apaga ou o app vai pro plano de
    // fundo — a notificação é o que mantém o processo vivo. Sem `await`
    // de propósito: a coleta em si já está rodando (scheduler.start acima),
    // e o pedido de permissão de notificação não pode travar o começo da
    // sessão — mesmo raciocínio do `unawaited(startFor(...))` de quem
    // chama este método.
    unawaited(startCollectionForegroundService());

    state = ActiveSession(
      vehicleId: vehicle.id!,
      sessionId: session.id!,
      scheduler: scheduler,
      supportedCatalog: supportedCatalog,
    );
  }

  /// Liga/desliga o modo de validação (item 16, RF22): ATH1 em toda
  /// resposta e cada par comando/resposta bruta gravado em `raw_frames`,
  /// evidência da seção 5.7 do TCC. `client` vem de quem chama (a tela lê
  /// da conexão estabelecida) em vez de guardado aqui, porque este método
  /// pode ser chamado bem depois de `startFor` — pegar de `_runningClient`
  /// arriscaria divergir se o transporte fosse reconectado no meio termo.
  Future<void> setValidationMode(bool enabled, Elm327Client client) async {
    final current = state;
    if (current == null) return;

    await client.setHeadersEnabled(enabled);

    if (enabled) {
      final rawFrameRepo = ref.read(rawFrameRepositoryProvider);
      client.onRawFrame = (comando, respostaBruta) {
        unawaited(
          rawFrameRepo.record(
            sessionId: current.sessionId,
            ts: DateTime.now(),
            comando: comando,
            respostaBruta: respostaBruta,
          ),
        );
      };
    } else {
      client.onRawFrame = null;
    }

    state = ActiveSession(
      vehicleId: current.vehicleId,
      sessionId: current.sessionId,
      scheduler: current.scheduler,
      supportedCatalog: current.supportedCatalog,
      validationMode: enabled,
    );
  }

  /// Encerra a sessão em andamento: para o agendador, avalia a tendência
  /// (§12.5), calcula o resumo da viagem e grava `encerradaEm` — a partir
  /// daí ela aparece na lista de viagens (RF17) e pode ser exportada
  /// (RF20).
  ///
  /// Não fala com o adaptador em nenhum momento: parar o agendador só
  /// cancela o timer (o ciclo em andamento é abandonado, ver
  /// `SamplingScheduler._persist`), e o resto é banco. Por isso encerra
  /// igual com o adaptador caído no meio da viagem.
  Future<void> stop() {
    final inFlight = _stopping;
    if (inFlight != null) return inFlight;
    final stopping = _stop().whenComplete(() => _stopping = null);
    _stopping = stopping;
    return stopping;
  }

  Future<void> _stop() async {
    final current = state;
    if (current == null) return;
    current.scheduler.stop();
    _runningScheduler = null;
    // Mesmo raciocínio do `unawaited` em `startFor`: best-effort, não
    // pode travar o encerramento da sessão.
    unawaited(stopCollectionForegroundService());

    // Defensivo: se este mesmo `Elm327Client` fosse reaproveitado numa
    // sessão seguinte, um `onRawFrame` esquecido gravaria quadro contra
    // um `sessionId` que já encerrou.
    _runningClient?.onRawFrame = null;
    _runningClient = null;

    final readingRepo = ref.read(readingRepositoryProvider);

    // Tendência (§12.5) é avaliada ao fim da sessão, contra a EWMA de
    // tudo que foi observado — precisa acontecer antes da sessão fechar.
    await _runningEngine?.finalizeSession(
      vehicleId: current.vehicleId,
      sessionId: current.sessionId,
    );
    _runningEngine = null;

    final summary = await _computeTripSummary(readingRepo, current.sessionId);
    await ref.read(sessionRepositoryProvider).end(
          current.sessionId,
          encerradaEm: DateTime.now(),
          distanciaKm: summary.distanciaKm,
          consumoMedioKml: summary.consumoMedioKml,
        );

    // Treino do agrupamento só depois de a sessão estar encerrada no
    // banco: `afterSession` só conta sessões com `encerradaEm`, e esta
    // pode ser a que completa as `sessoesParaTreino`. Sem `await` de
    // propósito, mesmo raciocínio do serviço em primeiro plano acima: ao
    // treinar, o histórico inteiro do veículo é reprocessado para migrar
    // as baselines, o que pode levar segundos — e o encerramento da
    // sessão (e a tela que espera por ele) não depende disso.
    //
    // Os PIDs suportados vão junto: num veículo que não informa alguma
    // variável do agrupamento (o tempo desde a partida, PID 1F, é o caso
    // típico), nenhuma sessão rende ponto de treino, e `afterSession`
    // desiste sem percorrer o histórico a cada fim de sessão.
    final contextService = _runningContextService;
    _runningContextService = null;
    if (contextService != null) {
      final training = _trainContextModel(
        contextService,
        current.vehicleId,
        pidsSuportados: {for (final def in current.supportedCatalog) def.key},
      );
      _contextTraining = training;
      unawaited(training);
    }
    state = null;
  }

  /// Fecha as sessões que ficaram abertas no banco por uma execução
  /// anterior — o app morreu, foi encerrado pelo sistema, ou (antes do
  /// botão do painel) simplesmente nunca houve como encerrar. A sessão
  /// ativa vive na memória deste processo, então uma sessão aberta no
  /// banco que não é a de [state] não tem mais agendador nem como ser
  /// retomada: está órfã por construção, e não há decisão a pedir ao
  /// usuário.
  ///
  /// Fecha do mesmo jeito que [stop] — tendência (§12.5) e resumo da
  /// viagem — com uma diferença: `encerradaEm` é o instante da última
  /// leitura gravada, não o de agora. Senão a viagem "duraria" até o app
  /// ser aberto de novo, dias depois.
  Future<void> _closeOrphanSessions(AnalysisEngine engine) async {
    final sessionRepo = ref.read(sessionRepositoryProvider);
    final readingRepo = ref.read(readingRepositoryProvider);
    final activeId = state?.sessionId;
    for (final vehicle in await ref.read(vehicleRepositoryProvider).all()) {
      final orphans = (await sessionRepo.forVehicle(vehicle.id!))
          .where((s) => s.emAndamento && s.id != activeId)
          .toList()
        ..sort((a, b) => a.id!.compareTo(b.id!));
      for (final orphan in orphans) {
        final readings = await readingRepo.forSession(orphan.id!);
        await engine.finalizeSession(vehicleId: vehicle.id!, sessionId: orphan.id!);
        final summary = await _computeTripSummary(readingRepo, orphan.id!);
        await sessionRepo.end(
          orphan.id!,
          encerradaEm: readings.isEmpty ? orphan.iniciadaEm : readings.last.ts,
          distanciaKm: summary.distanciaKm,
          consumoMedioKml: summary.consumoMedioKml,
        );
      }
    }
  }

  /// Nunca lança: roda solto depois do `stop`, e um erro aqui — banco
  /// fechado no meio, histórico com dado inesperado — viraria exceção não
  /// tratada na zona do app. Falhar o treino só adia o agrupamento: sem
  /// modelo salvo, a regra continua classificando e `afterSession` tenta
  /// de novo no fim da próxima sessão.
  Future<void> _trainContextModel(
    ContextModelService service,
    int vehicleId, {
    required Set<String> pidsSuportados,
  }) async {
    try {
      final activation = await service.afterSession(
        vehicleId: vehicleId,
        agora: DateTime.now(),
        pidsSuportados: pidsSuportados,
      );
      // O repositório de modelos não é reativo: sem isso, as telas que
      // listam baselines por contexto só veriam os grupos depois de
      // reabrir o app.
      if (activation?.model != null && ref.mounted) {
        ref.invalidate(storedContextModelProvider(vehicleId));
      }
    } catch (error, stack) {
      debugPrint('Treino do agrupamento de contexto falhou: $error\n$stack');
    }
  }

  /// Distância por integração trapezoidal da velocidade ao longo do
  /// tempo, e consumo médio como a média simples das leituras de
  /// `consumo_kml` (§12.7) — não há odômetro nem PID de distância total
  /// acumulada confiável entre adaptadores, então isso é derivado das
  /// próprias leituras já gravadas.
  Future<({double? distanciaKm, double? consumoMedioKml})> _computeTripSummary(
    ReadingRepository readingRepo,
    int sessionId,
  ) async {
    final speedReadings = await readingRepo.forSession(sessionId, pidKey: 'vehicle_speed');
    var distanceKm = 0.0;
    for (var i = 1; i < speedReadings.length; i++) {
      final dtSeconds =
          speedReadings[i].ts.difference(speedReadings[i - 1].ts).inMilliseconds / 1000.0;
      final avgSpeedKmh = (speedReadings[i].valor + speedReadings[i - 1].valor) / 2;
      distanceKm += avgSpeedKmh * dtSeconds / 3600.0;
    }

    final consumptionReadings = await readingRepo.forSession(sessionId, pidKey: 'consumo_kml');
    double? avgConsumption;
    if (consumptionReadings.isNotEmpty) {
      final sum = consumptionReadings.fold<double>(0, (acc, r) => acc + r.valor);
      avgConsumption = sum / consumptionReadings.length;
    }

    return (
      distanciaKm: speedReadings.isEmpty ? null : distanceKm,
      consumoMedioKml: avgConsumption,
    );
  }
}
