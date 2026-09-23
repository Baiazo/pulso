import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulso/core/errors.dart';
import 'package:pulso/core/result.dart';
import 'package:pulso/data/db/database.dart' show AppDatabase;
import 'package:pulso/data/obd/elm327/elm327_client.dart';
import 'package:pulso/data/obd/pids/pid_definition.dart';
import 'package:pulso/data/obd/pids/supported_pids.dart';
import 'package:pulso/data/obd/sampling/sampling_scheduler.dart';
import 'package:pulso/data/obd/transport/mock/mock_vehicle.dart';
import 'package:pulso/data/obd/transport/mock_transport.dart';
import 'package:pulso/data/repositories/anomaly_repository.dart';
import 'package:pulso/data/repositories/baseline_repository.dart';
import 'package:pulso/data/repositories/reading_repository.dart';
import 'package:pulso/data/repositories/session_repository.dart';
import 'package:pulso/data/repositories/trend_watch_repository.dart';
import 'package:pulso/data/repositories/vehicle_repository.dart';
import 'package:pulso/domain/analysis/analysis_engine.dart';
import 'package:pulso/domain/analysis/context_clustering.dart';
import 'package:pulso/domain/analysis/context_model_service.dart';
import 'package:pulso/domain/analysis/context_tracker.dart';
import 'package:pulso/domain/entities/enums.dart';
import 'package:pulso/domain/entities/reading.dart';

// ---------------------------------------------------------------------------
// Agendador com o agrupamento de contexto, contra o simulador
// ---------------------------------------------------------------------------

/// Instante da partida do motor simulado — o relógio do simulador parte
/// daqui, como em `tool/gerar_sessoes.dart`.
final DateTime _partida = DateTime.utc(2026, 3, 2, 8);

/// Relógio injetado no `MockTransport`: o teste o adianta, e o `t` do
/// modelo físico é a distância dele até [_partida]. O agendador continua
/// carimbando as leituras com o relógio real, como no app.
class _Relogio {
  DateTime agora = _partida;
}

/// Cliente que conta as consultas de cada PID e faz as próximas
/// `falhas[pid]` consultas dele responderem NO DATA — pelo próprio
/// simulador (`forceNoDataOnce`), então a resposta passa pelo parser como
/// a de uma ECU real (§7.4).
class _ClienteInstrumentado extends Elm327Client {
  _ClienteInstrumentado(this._transporte) : super(_transporte);

  final MockTransport _transporte;
  final Map<String, int> consultas = {};
  final Map<String, int> falhas = {};

  @override
  Future<Result<double, ObdError>> readPid(PidDefinition def) {
    consultas.update(def.key, (n) => n + 1, ifAbsent: () => 1);
    final restantes = falhas[def.key] ?? 0;
    if (restantes > 0) {
      falhas[def.key] = restantes - 1;
      _transporte.forceNoDataOnce();
    }
    return super.readPid(def);
  }
}

/// Uma sessão gravada pelo agendador contra o simulador sem latência (sem
/// `Random`, como no gerador de evidências), com o catálogo restrito aos
/// PIDs descobertos (RF03).
class _Coleta {
  _Coleta._(this.db, this.vehicleId, this.sessionId, this.relogio, this.cliente)
      : leituras = LocalReadingRepository(db);

  final AppDatabase db;
  final int vehicleId;
  final int sessionId;
  final _Relogio relogio;
  final _ClienteInstrumentado cliente;
  final LocalReadingRepository leituras;
  late final SamplingScheduler scheduler;

  late final AnalysisEngine motor = AnalysisEngine(
    baselineRepository: LocalBaselineRepository(db),
    anomalyRepository: LocalAnomalyRepository(db),
    readingRepository: leituras,
    trendWatchRepository: LocalTrendWatchRepository(db),
  );

  ContextTracker get tracker => scheduler.contextTracker;

  static Future<_Coleta> abrir({
    required MockProfile perfil,
    required ContextTracker tracker,
    Future<void> Function(_Coleta c, Reading r)? onReading,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final relogio = _Relogio();
    final transporte = MockTransport(
      profile: perfil,
      clock: () => relogio.agora,
      minLatencyMs: 0,
      maxLatencyMs: 0,
    );
    await transporte.connect();
    final cliente = _ClienteInstrumentado(transporte);
    await cliente.handshake();
    final descoberta = await discoverSupportedPids(cliente);
    final catalogo = filterSupportedCatalog(descoberta.valueOrNull!);

    final vehicle = await LocalVehicleRepository(db).create(
      vin: 'YV1MZ7B2XPB123456',
      apelido: 'Meu Volvo',
      modelo: 'V40 2019',
      ano: 2019,
      cilindradaL: 2.0,
      tipoCombustivel: FuelType.flex,
    );
    final sessao = await LocalSessionRepository(db).start(
      vehicleId: vehicle.id!,
      iniciadaEm: DateTime.now(),
      protocolo: 'ISO 15765-4 (CAN 11/500)',
      adaptador: 'ELM327 v1.5',
      origem: SessionOrigin.simulado,
    );
    final c = _Coleta._(db, vehicle.id!, sessao.id!, relogio, cliente);
    c.scheduler = SamplingScheduler(
      client: cliente,
      readingRepository: c.leituras,
      supportedCatalog: catalogo,
      contextTracker: tracker,
      onReading: onReading == null ? null : (r) => onReading(c, r),
    );
    c.scheduler.attachSession(sessao.id!);
    cliente.consultas.clear();
    return c;
  }

  /// Um ciclo do rodízio, com o simulador [avanco] adiante.
  Future<void> ciclo({Duration avanco = const Duration(seconds: 1)}) async {
    relogio.agora = relogio.agora.add(avanco);
    await scheduler.tick();
  }

  Future<List<Reading>> emOrdem() async =>
      (await leituras.forSession(sessionId))..sort((a, b) => a.id!.compareTo(b.id!));
}

/// Modelo treinado com pontos do próprio simulador no perfil urbano: um
/// por segundo nos 3 primeiros minutos de motor, em unidade de engenharia.
ContextModel _modeloUrbano() {
  final v = MockVehicle(profile: MockProfile.urbano);
  return trainContextModel(
    [
      for (var t = 0.0; t < 180; t++)
        [v.speedKmh(t), v.engineRpm(t), v.engineLoadPct(t), t],
    ],
    features: clusterFeaturesDemanda,
    versao: 1,
  )!;
}

/// Ida e volta: o contexto que a migração (`classifyHistory`) reconstrói
/// só a partir do que ficou gravado tem de ser o que o agendador gravou,
/// leitura por leitura. Devolve as leituras gravadas em grupo.
Future<List<Reading>> _confereIdaEVolta(_Coleta c, ContextModel modelo) async {
  final gravadas = await c.emOrdem();
  String desc(Reading r, OperatingContext ctx) => '#${r.id} ${r.pidKey} ${ctx.jsonValue}';
  final emGrupo = [
    for (final r in gravadas)
      if (r.contexto.isGrupo) r,
  ];
  expect(
    [
      for (final (r, ctx) in classifyHistory(
        gravadas,
        features: clusterFeaturesDemanda,
        model: modelo,
      ))
        desc(r, ctx),
    ],
    [for (final r in emGrupo) desc(r, r.contexto)],
  );
  return emGrupo;
}

void main() {
  group('SamplingScheduler — gravação de sessão ponta a ponta contra o mock '
      '(item 8, §17)', () {
    test('rodízio por prioridade grava alta todo ciclo, media a cada 5, '
        'baixa a cada 30 (§10)', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      // latência mínima: este teste dispara dezenas de comandos em
      // sequência (fila serial), e a realidade de 30-80ms/comando (§13)
      // faria o teste levar minutos sem exercitar nada a mais.
      final transport = MockTransport(
        profile: MockProfile.normal,
        minLatencyMs: 0,
        maxLatencyMs: 1,
      );
      await transport.connect();
      final client = Elm327Client(transport);
      await client.handshake();

      final discovery = await discoverSupportedPids(client);
      final supportedCatalog = filterSupportedCatalog(discovery.valueOrNull!);

      final vehicle = await LocalVehicleRepository(db).create(
        vin: 'YV1MZ7B2XPB123456',
        apelido: 'Meu Volvo',
        modelo: 'V40 2019',
        ano: 2019,
        cilindradaL: 2.0,
        tipoCombustivel: FuelType.flex,
      );
      final session = await LocalSessionRepository(db).start(
        vehicleId: vehicle.id!,
        iniciadaEm: DateTime.now(),
        protocolo: 'ISO 15765-4 (CAN 11/500)',
        adaptador: 'ELM327 v1.5',
        origem: SessionOrigin.simulado,
      );

      final readingRepository = LocalReadingRepository(db);
      final scheduler = SamplingScheduler(
        client: client,
        readingRepository: readingRepository,
        supportedCatalog: supportedCatalog,
      );

      scheduler.attachSession(session.id!);
      // 35 ciclos: cobre alta (todo ciclo), media (%5) e baixa (%30) pelo
      // menos duas vezes cada uma das duas primeiras.
      for (var i = 0; i < 35; i++) {
        await scheduler.tick();
      }
      scheduler.stop();

      final rpmReadings =
          await readingRepository.forSession(session.id!, pidKey: 'engine_rpm');
      expect(rpmReadings, hasLength(35), reason: 'alta: todo ciclo');

      final ectReadings =
          await readingRepository.forSession(session.id!, pidKey: 'coolant_temp');
      expect(ectReadings, hasLength(7), reason: 'media: ciclos 0,5,...,30 = 7');

      final voltageReadings = await readingRepository.forSession(
        session.id!,
        pidKey: 'control_module_voltage',
      );
      expect(voltageReadings, hasLength(2), reason: 'baixa: ciclos 0 e 30');

      // sobDemanda nunca entra no rodízio regular (§10)
      final runTimeReadings = await readingRepository.forSession(
        session.id!,
        pidKey: 'run_time_since_start',
      );
      expect(runTimeReadings, isEmpty);
    });

    test('contexto persistido bate com velocidade/ECT conhecidos no momento '
        'da leitura (§12.2)', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      // latência mínima: este teste dispara dezenas de comandos em
      // sequência (fila serial), e a realidade de 30-80ms/comando (§13)
      // faria o teste levar minutos sem exercitar nada a mais.
      final transport = MockTransport(
        profile: MockProfile.normal,
        minLatencyMs: 0,
        maxLatencyMs: 1,
      );
      await transport.connect();
      final client = Elm327Client(transport);
      await client.handshake();

      final discovery = await discoverSupportedPids(client);
      final supportedCatalog = filterSupportedCatalog(discovery.valueOrNull!);

      final vehicle = await LocalVehicleRepository(db).create(
        vin: 'YV1MZ7B2XPB123456',
        apelido: 'Meu Volvo',
        modelo: 'V40 2019',
        ano: 2019,
        cilindradaL: 2.0,
        tipoCombustivel: FuelType.flex,
      );
      final session = await LocalSessionRepository(db).start(
        vehicleId: vehicle.id!,
        iniciadaEm: DateTime.now(),
        protocolo: 'ISO 15765-4 (CAN 11/500)',
        adaptador: 'ELM327 v1.5',
        origem: SessionOrigin.simulado,
      );

      final readingRepository = LocalReadingRepository(db);
      final scheduler = SamplingScheduler(
        client: client,
        readingRepository: readingRepository,
        supportedCatalog: supportedCatalog,
      );

      scheduler.attachSession(session.id!);
      // perfil "normal" fica parado (speed=0) e recém-ligado (ECT baixo)
      // — os ciclos rodam quase instantaneamente no teste, então o motor
      // não teve tempo de esquentar: parado_frio.
      await scheduler.tick();
      scheduler.stop();

      final speedReadings = await readingRepository.forSession(
        session.id!,
        pidKey: 'vehicle_speed',
      );
      expect(speedReadings.single.contexto, OperatingContext.paradoFrio);
    });

    test('primeiro ciclo de uma sessão em rodovia não gera leitura em '
        'parado_* — velocidade e arrefecimento são lidos antes dos demais',
        () async {
      // Regressão: no primeiro ciclo, os PIDs que vêm antes de
      // `vehicle_speed` no catálogo eram classificados com os valores
      // iniciais do agendador (0 km/h, 90 °C). Um veículo que nunca para
      // ganhava leituras em parado_quente/parado_frio — e baselines que
      // nunca chegavam a n = 100 (evidencias/sessoes/log_geracao.txt).
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final transport = MockTransport(
        profile: MockProfile.rodovia,
        minLatencyMs: 0,
        maxLatencyMs: 1,
      );
      await transport.connect();
      final client = Elm327Client(transport);
      await client.handshake();

      final discovery = await discoverSupportedPids(client);
      final supportedCatalog = filterSupportedCatalog(discovery.valueOrNull!);

      final vehicle = await LocalVehicleRepository(db).create(
        vin: 'YV1MZ7B2XPB123456',
        apelido: 'Meu Volvo',
        modelo: 'V40 2019',
        ano: 2019,
        cilindradaL: 2.0,
        tipoCombustivel: FuelType.flex,
      );
      final session = await LocalSessionRepository(db).start(
        vehicleId: vehicle.id!,
        iniciadaEm: DateTime.now(),
        protocolo: 'ISO 15765-4 (CAN 11/500)',
        adaptador: 'ELM327 v1.5',
        origem: SessionOrigin.simulado,
      );

      final readingRepository = LocalReadingRepository(db);
      final scheduler = SamplingScheduler(
        client: client,
        readingRepository: readingRepository,
        supportedCatalog: supportedCatalog,
      );

      scheduler.attachSession(session.id!);
      await scheduler.tick(); // ciclo 0: alta + media + baixa
      scheduler.stop();

      final readings = await readingRepository.forSession(session.id!);
      // O ciclo 0 lê PIDs de todas as prioridades — inclusive os que vêm
      // antes de vehicle_speed no catálogo, que eram os afetados.
      expect(readings.map((r) => r.pidKey), contains('engine_load'));
      expect(readings.map((r) => r.pidKey), contains('coolant_temp'));
      expect(
        readings.map((r) => r.contexto).toSet(),
        {OperatingContext.rodovia},
      );
    });

    test('effectiveHzByPid mede taxa não-negativa para PIDs amostrados',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      // latência mínima: este teste dispara dezenas de comandos em
      // sequência (fila serial), e a realidade de 30-80ms/comando (§13)
      // faria o teste levar minutos sem exercitar nada a mais.
      final transport = MockTransport(
        profile: MockProfile.normal,
        minLatencyMs: 0,
        maxLatencyMs: 1,
      );
      await transport.connect();
      final client = Elm327Client(transport);
      await client.handshake();

      final discovery = await discoverSupportedPids(client);
      final supportedCatalog = filterSupportedCatalog(discovery.valueOrNull!);

      final vehicle = await LocalVehicleRepository(db).create(
        vin: 'YV1MZ7B2XPB123456',
        apelido: 'Meu Volvo',
        modelo: 'V40 2019',
        ano: 2019,
        cilindradaL: 2.0,
        tipoCombustivel: FuelType.flex,
      );
      final session = await LocalSessionRepository(db).start(
        vehicleId: vehicle.id!,
        iniciadaEm: DateTime.now(),
        protocolo: 'ISO 15765-4 (CAN 11/500)',
        adaptador: 'ELM327 v1.5',
        origem: SessionOrigin.simulado,
      );

      final scheduler = SamplingScheduler(
        client: client,
        readingRepository: LocalReadingRepository(db),
        supportedCatalog: supportedCatalog,
      );

      scheduler.attachSession(session.id!);
      for (var i = 0; i < 5; i++) {
        await scheduler.tick();
      }
      scheduler.stop();

      final hz = scheduler.effectiveHzByPid();
      expect(hz, isNotEmpty);
      expect(hz['engine_rpm'], isNotNull);
      for (final value in hz.values) {
        expect(value, greaterThanOrEqualTo(0));
      }
    });
  });

  group('SamplingScheduler com o agrupamento de contexto — entrada '
      'sobDemanda e ida e volta com a migração', () {
    List<Reading> doPid(List<Reading> leituras, String pid) =>
        [for (final r in leituras) if (r.pidKey == pid) r];

    test('o tempo desde a partida (sobDemanda) é lido no primeiro ciclo e '
        'não mais', () async {
      final c = await _Coleta.abrir(
        perfil: MockProfile.urbano,
        tracker: ContextTracker(features: clusterFeaturesDemanda),
      );
      for (var i = 0; i < 12; i++) {
        await c.ciclo();
      }
      expect(c.cliente.consultas['run_time_since_start'], 1);
      expect(c.cliente.consultas['engine_rpm'], 12);

      final gravadas = await c.emOrdem();
      final tempo = doPid(gravadas, 'run_time_since_start').single;
      expect(tempo.valor, 1, reason: '1 s de motor no relógio do simulador');
      // No bloco de entradas do ciclo 0: antes da segunda velocidade.
      expect(tempo.id, lessThan(doPid(gravadas, 'vehicle_speed')[1].id!));
    });

    test('se a primeira consulta falhar, o tempo desde a partida é pedido de '
        'novo no ciclo seguinte — e a migração reproduz a sessão', () async {
      final modelo = _modeloUrbano();
      final c = await _Coleta.abrir(
        perfil: MockProfile.urbano,
        tracker: ContextTracker(features: clusterFeaturesDemanda, model: modelo),
      );
      c.cliente.falhas['run_time_since_start'] = 1;
      for (var i = 0; i < 8; i++) {
        await c.ciclo();
      }
      expect(c.cliente.consultas['run_time_since_start'], 2);

      final gravadas = await c.emOrdem();
      final velocidades = doPid(gravadas, 'vehicle_speed');
      final tempo = doPid(gravadas, 'run_time_since_start').single;
      expect(tempo.id, greaterThan(velocidades[1].id!), reason: 'ciclo 1');
      expect(tempo.id, lessThan(velocidades[2].id!), reason: 'ciclo 1');
      // Ciclo 0 sem o tempo desde a partida: falta de dado, cai na regra.
      final ciclo0 = [
        for (final r in gravadas)
          if (r.id! < velocidades[1].id!) r,
      ];
      expect(ciclo0.where((r) => r.contexto.isGrupo), isEmpty);
      expect(c.tracker.fallbackSemDados, ciclo0.length);

      expect(await _confereIdaEVolta(c, modelo), isNotEmpty);
    });

    test('tempo desde a partida que nunca responde é pedido no máximo '
        'maxTentativasSobDemanda vezes', () async {
      final c = await _Coleta.abrir(
        perfil: MockProfile.urbano,
        tracker: ContextTracker(features: clusterFeaturesDemanda),
      );
      c.cliente.falhas['run_time_since_start'] = 1 << 30; // PID suportado que falha sempre
      const ciclos = SamplingScheduler.maxTentativasSobDemanda + 5;
      for (var i = 0; i < ciclos; i++) {
        await c.ciclo();
      }
      expect(
        c.cliente.consultas['run_time_since_start'],
        SamplingScheduler.maxTentativasSobDemanda,
      );
      expect(c.cliente.consultas['engine_rpm'], ciclos, reason: 'o rodízio segue');
      expect(doPid(await c.emOrdem(), 'run_time_since_start'), isEmpty);
    });

    test('ida e volta: classifyHistory sobre as leituras gravadas reproduz o '
        'contexto de cada leitura em grupo (perfil urbano, NO DATA na '
        'velocidade)', () async {
      final modelo = _modeloUrbano();
      final c = await _Coleta.abrir(
        perfil: MockProfile.urbano,
        tracker: ContextTracker(features: clusterFeaturesDemanda, model: modelo),
        // O motor de análise grava consumo_lh/consumo_kml no meio do ciclo,
        // como no app — a migração reclassifica essas também.
        onReading: (c, r) => c.motor.processReading(
          vehicleId: c.vehicleId,
          sessionId: c.sessionId,
          reading: r,
        ),
      );
      // Velocidade NO DATA em alguns ciclos: o bloco de entradas desses
      // ciclos começa na rotação (ou no arrefecimento).
      const semVelocidade = {15, 17, 31, 44};
      const ciclos = 60;
      for (var k = 0; k < ciclos; k++) {
        c.cliente.falhas['vehicle_speed'] = semVelocidade.contains(k) ? 1 : 0;
        // 3 s de simulador por ciclo: 3 min de trânsito urbano.
        await c.ciclo(avanco: Duration(seconds: k == 0 ? 0 : 3));
      }

      final gravadas = await c.emOrdem();
      final velocidades = doPid(gravadas, 'vehicle_speed');
      expect(velocidades, hasLength(ciclos - semVelocidade.length));
      expect(doPid(gravadas, 'consumo_kml'), isNotEmpty);

      final emGrupo = await _confereIdaEVolta(c, modelo);
      expect(emGrupo.length, greaterThan(gravadas.length ~/ 2));
      expect({for (final r in emGrupo) r.contexto}.length, greaterThanOrEqualTo(2));
      // O ciclo 0 inteiro em grupo: é nele que o tempo desde a partida é
      // gravado, e onde uma ordem de gravação diferente da de inputPids
      // separaria as entradas na migração.
      final ciclo0 = [
        for (final r in gravadas)
          if (r.id! < velocidades[1].id!) r,
      ];
      expect(ciclo0.map((r) => r.pidKey), contains('run_time_since_start'));
      expect(ciclo0.every((r) => r.contexto.isGrupo), isTrue);
    });

    test('cada leitura é gravada com o instante em que foi lida: atraso entre '
        'ler e gravar não muda o contexto na migração', () async {
      // Motor em marcha lenta há 464 s (o relógio do simulador fica
      // parado aí). Dois grupos que diferem só no tempo desde a partida,
      // com a fronteira em 464,5 s: o tempo lido cai no grupo 0 e, um
      // segundo de relógio real depois, extrapolado, no grupo 1.
      const t = 464.0;
      final v = MockVehicle(profile: MockProfile.normal);
      final modelo = ContextModel(
        versao: 1,
        features: clusterFeaturesDemanda,
        centroids: [
          [0, v.engineRpm(t) / 1000, v.engineLoadPct(t) / 25, (t + 0.5 - 150) / 300],
          [0, v.engineRpm(t) / 1000, v.engineLoadPct(t) / 25, (t + 0.5 + 150) / 300],
        ],
        raios: const [2, 2], // sem faixa de novidade entre os dois
        participacao: const [0.5, 0.5],
        silhueta: 0.5,
        candidatos: const [
          CandidatoK(k: 2, silhueta: 0.5, menorParticipacao: 0.5, viavel: true),
        ],
        pontosTreino: 100,
      );
      // A primeira velocidade gravada demora 2,1 s para ser processada (um
      // motor de análise lento, um banco ocupado). As outras entradas do
      // ciclo 0 — o tempo desde a partida inclusive — já foram lidas nessa
      // hora, e só são gravadas depois.
      var atrasou = false;
      final c = await _Coleta.abrir(
        perfil: MockProfile.normal,
        tracker: ContextTracker(features: clusterFeaturesDemanda, model: modelo),
        onReading: (c, r) async {
          if (atrasou || r.pidKey != 'vehicle_speed') return;
          atrasou = true;
          await Future<void>.delayed(const Duration(milliseconds: 2100));
        },
      );
      await c.ciclo(avanco: const Duration(seconds: 464));
      for (var i = 0; i < 3; i++) {
        await c.ciclo(avanco: Duration.zero);
      }

      final gravadas = await c.emOrdem();
      final tempo = doPid(gravadas, 'run_time_since_start').single;
      expect(tempo.valor, t);
      // Lidos com milissegundos de diferença: no máximo a virada de um
      // segundo entre os dois instantes gravados, apesar dos 2,1 s entre
      // gravar um e o outro.
      final velocidade = doPid(gravadas, 'vehicle_speed').first;
      expect(tempo.ts.difference(velocidade.ts).inSeconds, lessThanOrEqualTo(1));

      final emGrupo = await _confereIdaEVolta(c, modelo);
      expect(emGrupo, hasLength(gravadas.length), reason: 'sem novidade nem falta de dado');
      // A sessão cruzou a fronteira — é aí que 1 s de diferença entre o
      // instante lido e o gravado trocaria o grupo na migração.
      expect({for (final r in emGrupo) r.contexto.jsonValue}, {'g1_0', 'g1_1'});
    });
  });
}
