import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulso/data/db/database.dart' show AppDatabase;
import 'package:pulso/data/obd/pids/pid_catalog.dart';
import 'package:pulso/data/repositories/anomaly_repository.dart';
import 'package:pulso/data/repositories/baseline_repository.dart';
import 'package:pulso/data/repositories/context_model_repository.dart';
import 'package:pulso/data/repositories/reading_repository.dart';
import 'package:pulso/data/repositories/session_repository.dart';
import 'package:pulso/data/repositories/trend_watch_repository.dart';
import 'package:pulso/data/repositories/vehicle_repository.dart';
import 'package:pulso/domain/analysis/analysis_engine.dart';
import 'package:pulso/domain/analysis/context_clustering.dart';
import 'package:pulso/domain/analysis/context_model_service.dart';
import 'package:pulso/domain/analysis/context_tracker.dart';
import 'package:pulso/domain/entities/baseline.dart';
import 'package:pulso/domain/entities/enums.dart';
import 'package:pulso/domain/entities/reading.dart';

// ---------------------------------------------------------------------------
// Sessões sintéticas
// ---------------------------------------------------------------------------
//
// Geradas por fórmula (nada de `Random` nem `DateTime.now()`), com o
// relógio andando 1 s por ciclo, e gravadas na MESMA ordem do
// `SamplingScheduler`: em cada ciclo, primeiro as entradas do contexto na
// ordem de `ContextTracker.inputPids` (velocidade à frente), depois o
// resto. As prioridades imitam o catálogo (§10): arrefecimento e consumo a
// cada 5 ciclos, tempo desde a partida só no ciclo 0 (`sobDemanda`).
//
// O instante é sempre um segundo inteiro: o banco guarda `DateTime` em
// segundos, e a reclassificação do histórico usa o `ts` gravado.

final DateTime _base = DateTime.utc(2026, 3, 2, 8);

/// PIDs fora do contexto, na ordem em que o ciclo os lê depois das
/// entradas.
const List<String> _demais = [
  'intake_air_temp',
  'throttle_position',
  'control_module_voltage',
  'fuel_rate',
];

class _Plano {
  const _Plano(
    this.indice, {
    this.ciclos = 360,
    this.cargaSemDadosAte = 0,
    this.picoAdmissao = const [],
    this.desvioTensao = const [],
    this.trechoNovo = false,
    this.velocidadeSemDados = const {},
  });

  /// Dia da sessão (cada sessão é uma partida nova) e fase do ruído.
  final int indice;
  final int ciclos;

  /// `engine_load` responde NO DATA nos ciclos `[0, cargaSemDadosAte)` —
  /// o agrupamento não tem ponto e cai na regra por falta de dado.
  final int cargaSemDadosAte;

  /// Ciclos com a temperatura de admissão 50 °C acima do normal: leitura
  /// com |z| alto, que a guarda do §12.5 deixa fora da baseline.
  final List<int> picoAdmissao;

  /// Ciclos com a tensão do módulo 0,5 V acima dos 14 V constantes. Com
  /// σ = 0 vale o piso de 0,15 V (§12.4), então |z| ≈ 3,3: acima do
  /// limiar de atenção e abaixo do de sério — o desvio moderado que só a
  /// guarda com o limiar certo deixa fora da baseline.
  final List<int> desvioTensao;

  /// Trecho final a 135 km/h, fora de tudo que o modelo viu no treino.
  final bool trechoNovo;

  /// Ciclos em que `vehicle_speed` responde NO DATA (o agendador não
  /// grava nada e o ciclo segue).
  final Set<int> velocidadeSemDados;

  DateTime ts(int k) => _base.add(Duration(days: indice, seconds: k));

  Map<String, double> _valores(int k) {
    final s = indice.toDouble();
    final double v;
    final double rpm;
    final double carga;
    if (k < ciclos * 0.25) {
      v = 0;
      rpm = 800 + 20 * math.sin(k * 0.7 + s);
      carga = 20 + 1.5 * math.cos(k * 1.3 + s);
    } else if (k < ciclos * 0.625) {
      v = 35 + 10 * math.sin(k * 0.37 + s);
      rpm = 1900 + 150 * math.cos(k * 0.53 + s);
      carga = 40 + 4 * math.sin(k * 0.91 + s);
    } else if (trechoNovo && k >= ciclos * 0.83) {
      v = 135 + 2 * math.sin(k * 0.3);
      rpm = 3600 + 50 * math.cos(k * 0.4);
      carga = 75 + 2 * math.sin(k * 0.5);
    } else {
      v = 100 + 4 * math.sin(k * 0.41 + s);
      rpm = 2800 + 80 * math.cos(k * 0.29 + s);
      carga = 55 + 3 * math.sin(k * 1.1 + s);
    }
    return {
      if (!velocidadeSemDados.contains(k)) 'vehicle_speed': v,
      if (k % 5 == 0) 'coolant_temp': math.min(90, 30 + k * 0.5) + (k % 3),
      'engine_rpm': rpm,
      if (k >= cargaSemDadosAte) 'engine_load': carga,
      if (k == 0) 'run_time_since_start': 3 + s,
      'intake_air_temp':
          25 + 3 * math.sin(k * 0.23 + s) + (picoAdmissao.contains(k) ? 50 : 0),
      'throttle_position': carga * 0.6 + 2 * math.cos(k * 0.77),
      'control_module_voltage': 14 + (desvioTensao.contains(k) ? 0.5 : 0),
      if (k % 5 == 0) 'fuel_rate': 0.8 + carga * 0.05,
    };
  }

  /// Leituras do ciclo [k] na ordem de gravação do agendador.
  List<(String, double)> ciclo(int k, List<String> entradas) {
    final v = _valores(k);
    return [
      for (final pid in entradas)
        if (v[pid] case final x?) (pid, x),
      for (final pid in _demais)
        if (v[pid] case final x?) (pid, x),
    ];
  }
}

// ---------------------------------------------------------------------------
// Banco em memória com repositórios reais (padrão de analysis_engine_test)
// ---------------------------------------------------------------------------

class _Banco {
  _Banco._(this.db, this.vehicleId, {BaselineRepository? baselines})
      : readings = LocalReadingRepository(db),
        baselines = baselines ?? LocalBaselineRepository(db),
        anomalies = LocalAnomalyRepository(db),
        sessions = LocalSessionRepository(db),
        models = LocalContextModelRepository(db) {
    engine = AnalysisEngine(
      baselineRepository: this.baselines,
      anomalyRepository: anomalies,
      readingRepository: readings,
      trendWatchRepository: LocalTrendWatchRepository(db),
    );
  }

  final AppDatabase db;
  final int vehicleId;
  final ReadingRepository readings;
  final BaselineRepository baselines;
  final AnomalyRepository anomalies;
  final SessionRepository sessions;
  final ContextModelRepository models;
  late final AnalysisEngine engine;

  static Future<_Banco> abrir({
    BaselineRepository Function(BaselineRepository local)? envolverBaselines,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final vehicle = await LocalVehicleRepository(db).create(
      vin: 'YV1MZ7B2XPB123456',
      apelido: 'Meu Volvo',
      modelo: 'V40 2019',
      ano: 2019,
      cilindradaL: 2.0,
      tipoCombustivel: FuelType.flex,
    );
    return _Banco._(
      db,
      vehicle.id!,
      baselines: envolverBaselines?.call(LocalBaselineRepository(db)),
    );
  }

  ContextModelService servico(ContextStrategy strategy) => ContextModelService(
        strategy: strategy,
        models: models,
        sessions: sessions,
        readings: readings,
        anomalies: anomalies,
        engine: engine,
      );

  /// Uma sessão inteira como o agendador faz: em cada ciclo observa todas
  /// as entradas do contexto, depois grava cada leitura com o contexto do
  /// instante e (se [processar]) passa pelo motor de análise.
  Future<int> rodar(
    _Plano p,
    ContextTracker tracker, {
    bool processar = true,
    bool encerrar = true,
  }) async {
    final sessao = await sessions.start(
      vehicleId: vehicleId,
      iniciadaEm: p.ts(0),
      protocolo: 'ISO 15765-4 (CAN 11/500)',
      adaptador: 'sintético',
      origem: SessionOrigin.simulado,
    );
    for (var k = 0; k < p.ciclos; k++) {
      final ts = p.ts(k);
      final ciclo = p.ciclo(k, tracker.inputPids);
      for (final (pid, valor) in ciclo) {
        if (tracker.isInput(pid)) tracker.observe(pid, valor, ts);
      }
      for (final (pid, valor) in ciclo) {
        final r = await readings.record(
          sessionId: sessao.id!,
          ts: ts,
          pidKey: pid,
          valor: valor,
          contexto: tracker.classify(ts),
        );
        if (processar) {
          await engine.processReading(vehicleId: vehicleId, sessionId: sessao.id!, reading: r);
        }
      }
    }
    if (encerrar) await sessions.end(sessao.id!, encerradaEm: p.ts(p.ciclos));
    return sessao.id!;
  }

  Future<List<Reading>> leiturasEmOrdem(int sessionId) async =>
      (await readings.forSession(sessionId))..sort((a, b) => a.id!.compareTo(b.id!));

  /// Estado de Welford por `pid@contexto`, filtrado por [grupo].
  Future<Map<String, (int, double, double, DateTime)>> baselinesOnde({
    required bool grupo,
  }) async =>
      {
        for (final b in await baselines.forVehicle(vehicleId))
          if (b.contexto.isGrupo == grupo)
            '${b.pidKey}@${b.contexto.jsonValue}': (b.n, b.media, b.m2, b.atualizadoEm),
      };

  Future<int> modelosSalvos() async => (await db.select(db.contextModels).get()).length;
}

/// Repositório de baselines que derruba o `upsert` número [falharNo]
/// enquanto [armado] — simula o app morrendo no meio da migração.
class _BaselinesQueCaem implements BaselineRepository {
  _BaselinesQueCaem(this._inner);

  final BaselineRepository _inner;
  bool armado = false;
  int falharNo = 5;
  int _upserts = 0;

  @override
  Future<Baseline?> find({
    required int vehicleId,
    required String pidKey,
    required OperatingContext contexto,
  }) =>
      _inner.find(vehicleId: vehicleId, pidKey: pidKey, contexto: contexto);

  @override
  Future<Baseline> upsert({
    required int vehicleId,
    required String pidKey,
    required OperatingContext contexto,
    required int n,
    required double media,
    required double m2,
    required DateTime atualizadoEm,
  }) {
    if (armado && ++_upserts >= falharNo) throw StateError('app morreu na migração');
    return _inner.upsert(
      vehicleId: vehicleId,
      pidKey: pidKey,
      contexto: contexto,
      n: n,
      media: media,
      m2: m2,
      atualizadoEm: atualizadoEm,
    );
  }

  @override
  Future<List<Baseline>> forVehicle(int vehicleId) => _inner.forVehicle(vehicleId);

  @override
  Future<void> deleteContexts({
    required int vehicleId,
    required List<OperatingContext> contextos,
  }) =>
      _inner.deleteContexts(vehicleId: vehicleId, contextos: contextos);

  @override
  Stream<Baseline?> watch({
    required int vehicleId,
    required String pidKey,
    required OperatingContext contexto,
  }) =>
      _inner.watch(vehicleId: vehicleId, pidKey: pidKey, contexto: contexto);
}

String _desc(Reading r, OperatingContext ctx) =>
    '${r.ts.toIso8601String()} ${r.pidKey}=${r.valor} → ${ctx.jsonValue}';

/// Pontos de treino de uma sessão, como o serviço os extrai: um por
/// ciclo, depois de observar todas as entradas do ciclo.
List<List<double>> _pontos(_Plano p, List<ClusterFeature> features) {
  final t = ContextTracker(features: features);
  final out = <List<double>>[];
  for (var k = 0; k < p.ciclos; k++) {
    for (final (pid, v) in p.ciclo(k, t.inputPids)) {
      if (t.isInput(pid)) t.observe(pid, v, p.ts(k));
    }
    final v = t.featureVector(p.ts(k));
    if (v != null) out.add(v);
  }
  return out;
}

Reading _r(int id, String pid, [int s = 0]) => Reading(
      id: id,
      uuid: 'u$id',
      sessionId: 1,
      ts: _base.add(Duration(seconds: s)),
      pidKey: pid,
      valor: id.toDouble(),
      contexto: OperatingContext.urbano,
    );

/// Ordem das entradas do contexto no bloco de cada ciclo, para o
/// agrupamento de demanda — a mesma que o agendador grava.
final List<String> _entradas = ContextTracker(features: clusterFeaturesDemanda).inputPids;

/// Repositório de leituras que conta as consultas por sessão — é assim que
/// o teste enxerga se o serviço percorreu o histórico.
class _LeiturasContadas implements ReadingRepository {
  _LeiturasContadas(this._inner);

  final ReadingRepository _inner;
  int consultasPorSessao = 0;

  @override
  Future<Reading> record({
    required int sessionId,
    required DateTime ts,
    required String pidKey,
    required double valor,
    required OperatingContext contexto,
  }) =>
      _inner.record(
        sessionId: sessionId,
        ts: ts,
        pidKey: pidKey,
        valor: valor,
        contexto: contexto,
      );

  @override
  Future<List<Reading>> forSession(int sessionId, {String? pidKey}) {
    consultasPorSessao++;
    return _inner.forSession(sessionId, pidKey: pidKey);
  }

  @override
  Stream<List<Reading>> watchForSession(int sessionId, {String? pidKey}) =>
      _inner.watchForSession(sessionId, pidKey: pidKey);

  @override
  Stream<Reading?> watchLatest({required int sessionId, required String pidKey}) =>
      _inner.watchLatest(sessionId: sessionId, pidKey: pidKey);
}

void main() {
  // Os testes de equivalência abrem dois bancos ao mesmo tempo, de
  // propósito — cada um com o seu executor em memória, sem nada
  // compartilhado. O aviso do drift é para o caso de mesmo executor.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('splitIntoCycles', () {
    test('abre um ciclo a cada vehicle_speed', () {
      final leituras = [
        _r(1, 'vehicle_speed', 0),
        _r(2, 'coolant_temp', 0),
        _r(3, 'engine_rpm', 0),
        _r(4, 'vehicle_speed', 1),
        _r(5, 'engine_rpm', 1),
        _r(6, 'consumo_lh', 1),
        _r(7, 'vehicle_speed', 2),
        _r(8, 'vehicle_speed', 3),
        _r(9, 'intake_air_temp', 3),
      ];
      final ciclos = splitIntoCycles(leituras, inputPids: _entradas);
      expect(
        [for (final c in ciclos) [for (final r in c) r.id]],
        [
          [1, 2, 3],
          [4, 5, 6],
          [7],
          [8, 9],
        ],
      );
    });

    test('leituras antes da primeira velocidade formam um ciclo; lista '
        'vazia não tem ciclo', () {
      final ciclos = splitIntoCycles([
        _r(1, 'engine_rpm'),
        _r(2, 'engine_load'),
        _r(3, 'vehicle_speed', 1),
      ], inputPids: _entradas);
      expect([for (final c in ciclos) c.length], [2, 1]);
      expect(splitIntoCycles(const [], inputPids: _entradas), isEmpty);
    });

    test('ciclo cuja velocidade respondeu NO DATA não é fundido ao anterior',
        () {
      // Bloco de entradas na ordem de ContextTracker.inputPids; sem
      // vehicle_speed no segundo ciclo, o que marca o começo dele é a
      // entrada que vem depois de uma leitura que não é entrada.
      final ciclos = splitIntoCycles([
        _r(1, 'vehicle_speed', 0),
        _r(2, 'engine_rpm', 0),
        _r(3, 'engine_load', 0),
        _r(4, 'intake_air_temp', 0),
        _r(5, 'engine_rpm', 1), // velocidade NO DATA neste ciclo
        _r(6, 'engine_load', 1),
        _r(7, 'intake_air_temp', 1),
        _r(8, 'engine_load', 2), // velocidade e rpm NO DATA; sem saída
        _r(9, 'engine_rpm', 3), // ciclo só de entradas: não avança a ordem
        _r(10, 'intake_air_temp', 4), // ciclo sem entrada: fica no anterior
      ], inputPids: _entradas);
      expect(
        [for (final c in ciclos) [for (final r in c) r.id]],
        [
          [1, 2, 3, 4],
          [5, 6, 7],
          [8],
          [9, 10],
        ],
      );
    });
  });

  group('migração para o agrupamento — equivalência com o processamento '
      'online', () {
    const features = clusterFeaturesDemanda;

    // Sessão 1 limpa; sessão 2 começa sem carga por 3 ciclos (falta de
    // dado); sessão 3 tem, no trecho urbano e depois de a baseline do
    // grupo já ter n ≥ 100, um pico de temperatura de admissão (|z| alto)
    // e um desvio moderado de tensão (3 < |z| < 4), e termina num trecho a
    // 135 km/h que o modelo não viu (novidade).
    const planos = [
      _Plano(0),
      _Plano(1, cargaSemDadosAte: 3),
      _Plano(
        2,
        picoAdmissao: [150, 151, 152, 153, 154, 155, 156, 157],
        desvioTensao: [170, 171, 172, 173, 174, 175],
        trechoNovo: true,
      ),
    ];

    test('(A) online com o modelo desde a primeira sessão == (B) online pela '
        'regra + classifyHistory + rebuildBaselines', () async {
      // Modelo treinado só com a sessão 1: é o que torna o trecho a
      // 135 km/h da sessão 3 novidade.
      final modelo = trainContextModel(_pontos(planos[0], features), features: features, versao: 1)!;
      expect(modelo.k, greaterThanOrEqualTo(2));

      // (A) online com o modelo.
      final a = await _Banco.abrir();
      final trackersA = <ContextTracker>[];
      final sessoesA = <int>[];
      for (final p in planos) {
        final t = ContextTracker(features: features, model: modelo);
        trackersA.add(t);
        sessoesA.add(await a.rodar(p, t));
      }

      // (B) online pela regra, com as mesmas variáveis (mesma ordem de
      // leitura), e depois a migração.
      final b = await _Banco.abrir();
      final sessoesB = <int>[];
      for (final p in planos) {
        sessoesB.add(await b.rodar(p, ContextTracker(features: features)));
      }
      expect(await b.baselinesOnde(grupo: true), isEmpty);
      final regraAntes = await b.baselinesOnde(grupo: false);

      final entradas = <(Reading, OperatingContext)>[];
      for (final id in sessoesB) {
        entradas.addAll(
          classifyHistory(await b.leiturasEmOrdem(id), features: features, model: modelo),
        );
      }
      final gravadas = await b.engine.rebuildBaselines(vehicleId: b.vehicleId, entries: entradas);

      // Leitura por leitura: o mesmo contexto de grupo, na mesma ordem.
      final grupoA = <String>[
        for (final id in sessoesA)
          for (final r in await a.leiturasEmOrdem(id))
            if (r.contexto.isGrupo) _desc(r, r.contexto),
      ];
      expect([for (final (r, ctx) in entradas) _desc(r, ctx)], grupoA);

      // Baselines de grupo idênticas — n, média, M2 e instante, bit a bit.
      final baselinesA = await a.baselinesOnde(grupo: true);
      final baselinesB = await b.baselinesOnde(grupo: true);
      expect(baselinesB, baselinesA);
      expect(gravadas, baselinesA.length);

      // As baselines da regra ficam intactas na migração.
      expect(await b.baselinesOnde(grupo: false), regraAntes);

      // O cenário exercitou o que tinha de exercitar.
      final grupos = {for (final k in baselinesA.keys) k.split('@').last};
      expect(grupos.length, greaterThanOrEqualTo(2));
      expect(baselinesA.values.where((x) => x.$1 >= 100), isNotEmpty);
      expect(trackersA.map((t) => t.fallbackSemDados).reduce((x, y) => x + y), greaterThan(0));
      expect(trackersA[2].fallbackNovidade, greaterThan(0));
      // Guarda de contaminação (§12.5): leituras de grupo que ficaram fora
      // da baseline. Sem isso o teste não distinguiria a reconstrução
      // correta de "Welford em tudo".
      final nNasBaselines = baselinesA.values.map((x) => x.$1).reduce((x, y) => x + y);
      expect(grupoA.length - nNasBaselines, greaterThanOrEqualTo(8));
      final admissao = baselinesA.entries
          .where((e) => e.key.startsWith('intake_air_temp@'))
          .map((e) => e.value.$1)
          .reduce((x, y) => x + y);
      final admissaoLida = grupoA.where((d) => d.contains(' intake_air_temp=')).length;
      expect(admissaoLida - admissao, greaterThanOrEqualTo(8));
      final tensao = baselinesA.entries
          .where((e) => e.key.startsWith('control_module_voltage@'))
          .map((e) => e.value.$1)
          .reduce((x, y) => x + y);
      final tensaoLida = grupoA.where((d) => d.contains(' control_module_voltage=')).length;
      expect(tensaoLida - tensao, 6, reason: 'as seis leituras com |z| ≈ 3,3');
      final anomaliasGrupo = [
        for (final id in sessoesA)
          for (final an in await a.anomalies.forSession(id))
            if (an.contexto.isGrupo && an.pidKey == 'intake_air_temp') an,
      ];
      expect(anomaliasGrupo, isNotEmpty);
    });

    test('(A) online com o modelo == (B) ContextModelService.afterSession '
        'depois de 3 sessões pela regra', () async {
      final b = await _Banco.abrir();
      final servico = b.servico(ContextStrategy.agrupamento);
      ContextActivation? ativacao;
      for (final p in planos) {
        final t = await servico.trackerFor(b.vehicleId);
        expect(t.model, isNull, reason: 'partida a frio: a regra opera');
        await b.rodar(p, t);
        ativacao = await servico.afterSession(vehicleId: b.vehicleId, agora: p.ts(p.ciclos));
      }
      final modelo = ativacao!.model!;

      final a = await _Banco.abrir();
      final sessoesA = <int>[];
      for (final p in planos) {
        sessoesA.add(await a.rodar(p, ContextTracker(features: features, model: modelo)));
      }

      final baselinesA = await a.baselinesOnde(grupo: true);
      expect(await b.baselinesOnde(grupo: true), baselinesA);
      final leiturasGrupoA = [
        for (final id in sessoesA)
          for (final r in await a.leiturasEmOrdem(id))
            if (r.contexto.isGrupo) r,
      ];
      expect(ativacao.leiturasMigradas, leiturasGrupoA.length);
      expect(ativacao.baselinesMigradas, baselinesA.length);
      expect(ativacao.sessoesUsadas, 3);
      expect(baselinesA.length, greaterThan(0));
    });

    test('velocidade com NO DATA não funde ciclos na migração', () async {
      // O agendador pula a gravação de um PID que respondeu NO DATA e
      // segue o ciclo. Se for a velocidade, o ciclo gravado não tem a
      // leitura que marca o início dele.
      final modelo = trainContextModel(_pontos(planos[0], features), features: features, versao: 1)!;
      // Falhas exatamente nas trocas de regime (marcha lenta → urbano →
      // rodovia), onde o contexto do ciclo anterior difere do seguinte.
      const plano = _Plano(1, velocidadeSemDados: {90, 225});

      final a = await _Banco.abrir();
      final idA = await a.rodar(plano, ContextTracker(features: features, model: modelo));
      final b = await _Banco.abrir();
      final idB = await b.rodar(plano, ContextTracker(features: features));

      final esperado = [
        for (final r in await a.leiturasEmOrdem(idA))
          if (r.contexto.isGrupo) _desc(r, r.contexto),
      ];
      final migrado = [
        for (final (r, ctx) in classifyHistory(
          await b.leiturasEmOrdem(idB),
          features: features,
          model: modelo,
        ))
          _desc(r, ctx),
      ];
      expect(migrado, esperado);
    });

    test('instantes com fração de segundo (ciclo de 200 ms) não mudam o '
        'contexto na migração', () async {
      // O agendador carimba cada leitura com `DateTime.now()` e roda a cada
      // 200 ms; o banco guarda o instante em segundos inteiros. O grupo
      // abaixo depende só do tempo desde a partida, que é extrapolado a
      // partir do instante da leitura.
      const modelo = ContextModel(
        versao: 1,
        features: clusterFeaturesDemanda,
        centroids: [
          [0, 0.8, 0.8, 0.1], // marcha lenta, 30 s de motor
          [0, 0.8, 0.8, 3.0], // marcha lenta, 900 s de motor
        ],
        raios: [2, 2], // sem faixa de novidade entre os dois
        participacao: [0.5, 0.5],
        silhueta: 0.5,
        candidatos: [CandidatoK(k: 2, silhueta: 0.5, menorParticipacao: 0.5, viavel: true)],
        pontosTreino: 100,
      );
      // Fronteira em 465 s. O motor já tem 460,5 s na primeira leitura,
      // que acontece 800 ms depois de um segundo cheio.
      final t0 = _base.add(const Duration(milliseconds: 800));
      Future<List<String>> rodar(_Banco b, ContextTracker t) async {
        final sessao = await b.sessions.start(
          vehicleId: b.vehicleId,
          iniciadaEm: t0,
          protocolo: 'ISO 15765-4 (CAN 11/500)',
          adaptador: 'sintético',
          origem: SessionOrigin.simulado,
        );
        for (var k = 0; k < 40; k++) {
          final ts = t0.add(Duration(milliseconds: 200 * k));
          final ciclo = [
            ('vehicle_speed', 0.0),
            if (k % 5 == 0) ('coolant_temp', 85.0),
            ('engine_rpm', 800.0),
            ('engine_load', 20.0),
            if (k == 0) ('run_time_since_start', 460.5),
            ('intake_air_temp', 30.0),
          ];
          for (final (pid, v) in ciclo) {
            if (t.isInput(pid)) t.observe(pid, v, ts);
          }
          for (final (pid, v) in ciclo) {
            await b.readings.record(
              sessionId: sessao.id!,
              ts: ts,
              pidKey: pid,
              valor: v,
              contexto: t.classify(ts),
            );
          }
        }
        return [
          for (final r in await b.leiturasEmOrdem(sessao.id!)) '${r.pidKey}=${r.valor}',
        ];
      }

      final a = await _Banco.abrir();
      final leiturasA = await rodar(a, ContextTracker(features: features, model: modelo));
      final ctxA = [
        for (final r in await a.leiturasEmOrdem(1)) r.contexto.jsonValue,
      ];
      expect(ctxA.toSet(), {'g1_0', 'g1_1'}, reason: 'a sessão cruza a fronteira');

      final b = await _Banco.abrir();
      final leiturasB = await rodar(b, ContextTracker(features: features));
      expect(leiturasB, leiturasA);
      final migrado = classifyHistory(await b.leiturasEmOrdem(1), features: features, model: modelo);
      expect(migrado, hasLength(ctxA.length));
      expect([for (final (_, ctx) in migrado) ctx.jsonValue], ctxA);
    });
  });

  group('ContextModelService.afterSession — ciclo de vida do modelo', () {
    // Sessões curtas: aqui só importa quantas são e se estão encerradas.
    const curta = 120;

    Future<void> rodarSessoes(_Banco b, ContextModelService s, int quantas, {int desde = 0}) async {
      for (var i = desde; i < desde + quantas; i++) {
        final p = _Plano(i, ciclos: curta);
        await b.rodar(p, await s.trackerFor(b.vehicleId), processar: false);
      }
    }

    test('com menos de 3 sessões encerradas devolve null e não salva modelo', () async {
      final b = await _Banco.abrir();
      final s = b.servico(ContextStrategy.agrupamento);
      for (var i = 0; i < 2; i++) {
        await rodarSessoes(b, s, 1, desde: i);
        expect(await s.afterSession(vehicleId: b.vehicleId, agora: _base), isNull);
        expect(await b.modelosSalvos(), 0);
        expect(await s.activeModel(b.vehicleId), isNull);
      }
      // A terceira sessão ainda aberta não conta.
      await b.rodar(const _Plano(2, ciclos: curta), await s.trackerFor(b.vehicleId),
          processar: false, encerrar: false);
      expect(await s.afterSession(vehicleId: b.vehicleId, agora: _base), isNull);
      expect(await b.modelosSalvos(), 0);
    });

    test('com 3 treina, salva e congela: a segunda chamada não retreina', () async {
      final b = await _Banco.abrir();
      final s = b.servico(ContextStrategy.agrupamento);
      await rodarSessoes(b, s, 3);

      // Anomalias da segunda sessão: só a pontual numa variável do
      // agrupamento tira o ciclo do treino.
      final sessoes = (await b.sessions.forVehicle(b.vehicleId))
        ..sort((x, y) => x.id!.compareTo(y.id!));
      const segunda = _Plano(1, ciclos: curta);
      for (final (pid, tipo, ts) in [
        ('engine_rpm', AnomalyType.pontual, segunda.ts(50)),
        ('engine_rpm', AnomalyType.tendencia, segunda.ts(60)),
        ('intake_air_temp', AnomalyType.pontual, segunda.ts(70)),
      ]) {
        await b.anomalies.record(
          sessionId: sessoes[1].id!,
          ts: ts,
          pidKey: pid,
          contexto: OperatingContext.urbano,
          valor: 0,
          mediaEsperada: 0,
          desvioPadrao: 1,
          z: 5,
          severidade: AnomalySeverity.serio,
          tipo: tipo,
        );
      }

      final agora = DateTime.utc(2026, 3, 5, 12);
      final ativacao = await s.afterSession(vehicleId: b.vehicleId, agora: agora);
      expect(ativacao, isNotNull);
      final modelo = ativacao!.model!;
      expect(modelo.versao, 1);
      // Mesmas variáveis e escalas; o teto do tempo desde a partida vira o
      // maior valor do treino — aqui 3 + 2 (fase da 3ª sessão) + 119 s de
      // extrapolação —, bem abaixo dos 1200 s declarados.
      expect([for (final f in modelo.features) (f.pidKey, f.scale)],
          [for (final f in clusterFeaturesDemanda) (f.pidKey, f.scale)]);
      expect([for (final f in modelo.features) f.cap], [null, null, null, 3 + 2 + curta - 1]);
      expect(ativacao.sessoesUsadas, 3);
      expect(ativacao.ciclosExcluidos, 1);
      expect(modelo.pontosTreino, 3 * curta - 1);
      expect(ativacao.leiturasMigradas, greaterThan(0));
      expect(ativacao.baselinesMigradas, greaterThan(0));

      final salvo = await b.models.latest(
        vehicleId: b.vehicleId,
        estrategia: ContextStrategy.agrupamento,
      );
      expect(salvo, isNotNull);
      expect(salvo!.criadoEm.isAtSameMomentAs(agora), isTrue);
      expect(jsonEncode(salvo.model.toJson()), jsonEncode(modelo.toJson()));
      expect(await b.modelosSalvos(), 1);
      expect((await s.trackerFor(b.vehicleId)).model, isNotNull);
      // Outra estratégia de agrupamento não enxerga este modelo.
      expect(await b.servico(ContextStrategy.agrupamentoComEct).activeModel(b.vehicleId), isNull);

      // Congelado: nem a mesma chamada de novo, nem sessões novas
      // retreinam.
      final baselinesAntes = await b.baselinesOnde(grupo: true);
      expect(await s.afterSession(vehicleId: b.vehicleId, agora: agora), isNull);
      await rodarSessoes(b, s, 1, desde: 3);
      expect(await s.afterSession(vehicleId: b.vehicleId, agora: agora), isNull);
      expect(await b.modelosSalvos(), 1);
      expect(await b.baselinesOnde(grupo: true), baselinesAntes);
      final ativo = (await s.activeModel(b.vehicleId))!;
      expect(jsonEncode(ativo.toJson()), jsonEncode(modelo.toJson()));
    });

    test('com a estratégia regra nunca treina', () async {
      final b = await _Banco.abrir();
      final s = b.servico(ContextStrategy.regra);
      for (var i = 0; i < 4; i++) {
        final t = await s.trackerFor(b.vehicleId);
        expect(t.features, isNull);
        expect(t.model, isNull);
        await b.rodar(_Plano(i, ciclos: curta), t, processar: false);
        expect(await s.afterSession(vehicleId: b.vehicleId, agora: _base), isNull);
      }
      expect(await b.modelosSalvos(), 0);
      expect(await s.activeModel(b.vehicleId), isNull);
      expect(await b.baselinesOnde(grupo: true), isEmpty);
    });

    test('sessões gravadas na regra não contam para o treino: sem tempo '
        'desde a partida, não rendem ponto', () async {
      final b = await _Banco.abrir();
      // Três sessões na regra: o agendador nunca pede run_time_since_start.
      for (var i = 0; i < 3; i++) {
        await b.rodar(_Plano(i, ciclos: curta), ContextTracker(), processar: false);
      }
      final s = b.servico(ContextStrategy.agrupamento);
      expect(await s.afterSession(vehicleId: b.vehicleId, agora: _base), isNull);
      expect(await b.modelosSalvos(), 0);

      // Depois da troca, só as sessões com as variáveis do agrupamento
      // contam: duas não bastam, a terceira ativa.
      await rodarSessoes(b, s, 2, desde: 3);
      expect(await s.afterSession(vehicleId: b.vehicleId, agora: _base), isNull);
      await rodarSessoes(b, s, 1, desde: 5);
      final ativacao = await s.afterSession(vehicleId: b.vehicleId, agora: _base);
      expect(ativacao?.model, isNotNull);
      expect(ativacao!.sessoesUsadas, 3);
      expect(ativacao.model!.pontosTreino, 3 * curta);
    });

    test('agrupamento e agrupamento_ect no mesmo veículo não compartilham '
        'grupos: a segunda variante recebe versão nova', () async {
      final b = await _Banco.abrir();
      final ect = b.servico(ContextStrategy.agrupamentoComEct);
      final demanda = b.servico(ContextStrategy.agrupamento);
      // Sessões com as entradas da variante com ECT — superconjunto das
      // de demanda, então as duas estratégias têm dados de treino.
      await rodarSessoes(b, ect, 3);

      final m1 = (await demanda.afterSession(vehicleId: b.vehicleId, agora: _base))!.model!;
      final m2 = (await ect.afterSession(vehicleId: b.vehicleId, agora: _base))!.model!;
      expect(m1.versao, 1);
      expect(m2.versao, 2);

      // Cada baseline de grupo da versão 2 tem no máximo as leituras que a
      // migração lhe deu (a guarda do §12.5 pode deixar algumas de fora) —
      // nunca mais: somar a da versão 1 passaria disso.
      final sessoes = (await b.sessions.forVehicle(b.vehicleId))
        ..sort((x, y) => x.id!.compareTo(y.id!));
      final porContexto = <String, int>{};
      for (final sessao in sessoes) {
        for (final (r, ctx) in classifyHistory(
          await b.leiturasEmOrdem(sessao.id!),
          features: clusterFeaturesComEct,
          model: m2,
        )) {
          final k = '${r.pidKey}@${ctx.jsonValue}';
          porContexto[k] = (porContexto[k] ?? 0) + 1;
        }
      }
      final grupos = await b.baselinesOnde(grupo: true);
      final v2 = {
        for (final e in grupos.entries)
          if (e.key.contains('@g2_')) e.key: e.value.$1,
      };
      expect(v2, isNotEmpty);
      for (final MapEntry(:key, value: n) in v2.entries) {
        expect(n, lessThanOrEqualTo(porContexto[key]!), reason: key);
      }
      expect(grupos.keys.where((k) => k.contains('@g1_')), isNotEmpty);
    });

    test('migração interrompida não deixa modelo salvo e é refeita do zero '
        'na próxima sessão', () async {
      late _BaselinesQueCaem queCaem;
      final b = await _Banco.abrir(
        envolverBaselines: (local) => queCaem = _BaselinesQueCaem(local),
      );
      final s = b.servico(ContextStrategy.agrupamento);
      await rodarSessoes(b, s, 3);

      queCaem.armado = true;
      await expectLater(
        s.afterSession(vehicleId: b.vehicleId, agora: _base),
        throwsStateError,
      );
      expect(await b.modelosSalvos(), 0,
          reason: 'sem modelo salvo, a migração é tentada de novo');
      expect(await s.activeModel(b.vehicleId), isNull);
      expect(await b.baselinesOnde(grupo: true), isNotEmpty,
          reason: 'a tentativa interrompida chegou a gravar alguns grupos');

      queCaem.armado = false;
      final ativacao = await s.afterSession(vehicleId: b.vehicleId, agora: _base);
      expect(ativacao?.model, isNotNull);
      expect(await b.modelosSalvos(), 1);

      // Mesmo resultado de uma migração que nunca foi interrompida.
      final limpo = await _Banco.abrir();
      final sl = limpo.servico(ContextStrategy.agrupamento);
      await rodarSessoes(limpo, sl, 3);
      await sl.afterSession(vehicleId: limpo.vehicleId, agora: _base);
      expect(await b.baselinesOnde(grupo: true), await limpo.baselinesOnde(grupo: true));
    });

    test('grupos que uma tentativa interrompida deixou e o modelo novo não '
        'tem são apagados na migração', () async {
      final b = await _Banco.abrir();
      final s = b.servico(ContextStrategy.agrupamento);
      await rodarSessoes(b, s, 3);
      // Rastro de uma tentativa anterior com mais grupos (k maior) que não
      // chegou a salvar o modelo: g1_5 não existe em nenhum k que caiba
      // nestes dados, e a regra continua intocada.
      await b.baselines.upsert(
        vehicleId: b.vehicleId,
        pidKey: 'engine_rpm',
        contexto: OperatingContext.grupo(versao: 1, indice: 5),
        n: 999,
        media: 1,
        m2: 1,
        atualizadoEm: _base,
      );
      final regraAntes = await b.baselinesOnde(grupo: false);

      final modelo = (await s.afterSession(vehicleId: b.vehicleId, agora: _base))!.model!;
      expect(modelo.versao, 1);
      expect(modelo.k, lessThan(6));
      final grupos = await b.baselinesOnde(grupo: true);
      expect(grupos.keys.where((k) => k.endsWith('@g1_5')), isEmpty);
      expect(
        grupos.keys.map((k) => OperatingContextJson.fromJsonValue(k.split('@').last).indiceGrupo!),
        everyElement(lessThan(modelo.k)),
      );
      expect(await b.baselinesOnde(grupo: false), regraAntes);
    });

    test('veículo que não informa uma variável do agrupamento: devolve null '
        'sem percorrer o histórico nem salvar modelo', () async {
      final b = await _Banco.abrir();
      // Sessões com todas as variáveis gravadas — sem pidsSuportados, elas
      // bastariam para treinar.
      await rodarSessoes(b, b.servico(ContextStrategy.agrupamento), 3);
      final contadas = _LeiturasContadas(b.readings);
      ContextModelService servico(ContextStrategy e) => ContextModelService(
            strategy: e,
            models: b.models,
            sessions: b.sessions,
            readings: contadas,
            anomalies: b.anomalies,
            engine: b.engine,
          );
      final todos = {for (final def in pidCatalog) def.key};

      // ECU sem o PID 1F (tempo desde a partida), o caso típico; e, na
      // variante com ECT, sem a temperatura de arrefecimento.
      expect(
        await servico(ContextStrategy.agrupamento).afterSession(
          vehicleId: b.vehicleId,
          agora: _base,
          pidsSuportados: todos.difference({'run_time_since_start'}),
        ),
        isNull,
      );
      expect(
        await servico(ContextStrategy.agrupamentoComEct).afterSession(
          vehicleId: b.vehicleId,
          agora: _base,
          pidsSuportados: todos.difference({'coolant_temp'}),
        ),
        isNull,
      );
      expect(contadas.consultasPorSessao, 0, reason: 'nenhuma leitura do histórico');
      expect(await b.modelosSalvos(), 0);
      expect(await b.baselinesOnde(grupo: true), isEmpty);

      // Com os mesmos dados e as variáveis presentes, treina: quem decidiu
      // foi pidsSuportados. A temperatura de arrefecimento não é variável
      // do agrupamento de demanda — faltar não impede.
      final ativacao = await servico(ContextStrategy.agrupamento).afterSession(
        vehicleId: b.vehicleId,
        agora: _base,
        pidsSuportados: todos.difference({'coolant_temp'}),
      );
      expect(ativacao?.model, isNotNull);
      expect(contadas.consultasPorSessao, greaterThan(0));
    });

    test('sessão nunca encerrada (app morto no meio da coleta) entra na '
        'migração, mas não no treino', () async {
      // A segunda sessão nunca foi encerrada: o app morreu, e nem o
      // encerramento nem o afterSession aconteceram. As leituras dela
      // passaram pelo motor online e estão nas baselines da regra.
      const historico = [_Plano(0), _Plano(1), _Plano(2), _Plano(3)];
      const aberta = 1;
      final b = await _Banco.abrir();
      final s = b.servico(ContextStrategy.agrupamento);
      ContextActivation? ativacao;
      for (var i = 0; i < historico.length; i++) {
        final p = historico[i];
        await b.rodar(p, await s.trackerFor(b.vehicleId), encerrar: i != aberta);
        if (i == aberta) continue;
        ativacao = await s.afterSession(vehicleId: b.vehicleId, agora: p.ts(p.ciclos));
        if (i < historico.length - 1) {
          expect(ativacao, isNull, reason: 'a sessão aberta não conta para as 3');
        }
      }
      final modelo = ativacao!.model!;
      expect(ativacao.sessoesUsadas, 3);
      // Um ponto por ciclo das três encerradas — nenhum da aberta.
      expect(modelo.pontosTreino + ativacao.ciclosExcluidos, 3 * 360);

      // (A) online com o mesmo modelo desde a primeira sessão, inclusive a
      // que ficou aberta.
      final a = await _Banco.abrir();
      final sessoesA = <int>[];
      for (var i = 0; i < historico.length; i++) {
        sessoesA.add(await a.rodar(
          historico[i],
          ContextTracker(features: clusterFeaturesDemanda, model: modelo),
          encerrar: i != aberta,
        ));
      }
      final leiturasGrupoA = [
        for (final id in sessoesA)
          for (final r in await a.leiturasEmOrdem(id))
            if (r.contexto.isGrupo) r,
      ];
      expect(
        leiturasGrupoA.where((r) => r.sessionId == sessoesA[aberta]),
        isNotEmpty,
        reason: 'a sessão aberta tem leituras em grupo a migrar',
      );

      final baselinesA = await a.baselinesOnde(grupo: true);
      expect(await b.baselinesOnde(grupo: true), baselinesA);
      expect(ativacao.leiturasMigradas, leiturasGrupoA.length);
      expect(ativacao.baselinesMigradas, baselinesA.length);
    });

    test('grupo de índice menor que k deixado por uma tentativa interrompida '
        'com OUTRO modelo é apagado: o resultado é o de um banco limpo',
        () async {
      final b = await _Banco.abrir();
      final s = b.servico(ContextStrategy.agrupamento);
      await rodarSessoes(b, s, 3);
      // Rastro de uma tentativa que treinou outro modelo (com mais dados,
      // ou a outra variante) e morreu antes de salvá-lo: nele, g1_1 era um
      // regime com o veículo andando, com consumo em km/L (§12.6). Estas
      // sessões não passaram pelo motor (processar: false), então não há
      // leitura de consumo_kml para a migração reconstruir — o par
      // (consumo_kml, g1_1) não é reescrito por rebuildBaselines, e só a
      // limpeza o tira dali. engine_rpm@g1_0, ao contrário, é reescrito.
      for (final (pid, indice) in [('consumo_kml', 1), ('engine_rpm', 0)]) {
        await b.baselines.upsert(
          vehicleId: b.vehicleId,
          pidKey: pid,
          contexto: OperatingContext.grupo(versao: 1, indice: indice),
          n: 999,
          media: 12,
          m2: 30,
          atualizadoEm: _base,
        );
      }

      final modelo = (await s.afterSession(vehicleId: b.vehicleId, agora: _base))!.model!;
      expect(modelo.versao, 1);
      expect(modelo.k, greaterThan(1), reason: 'o índice 1 existe no modelo novo');

      final limpo = await _Banco.abrir();
      final sl = limpo.servico(ContextStrategy.agrupamento);
      await rodarSessoes(limpo, sl, 3);
      final modeloLimpo =
          (await sl.afterSession(vehicleId: limpo.vehicleId, agora: _base))!.model!;
      expect(jsonEncode(modelo.toJson()), jsonEncode(modeloLimpo.toJson()));

      final grupos = await b.baselinesOnde(grupo: true);
      expect(grupos.keys, isNot(contains('consumo_kml@g1_1')));
      expect(grupos, await limpo.baselinesOnde(grupo: true));
    });
  });
}
