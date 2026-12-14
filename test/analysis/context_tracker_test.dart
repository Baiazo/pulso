import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movva/data/db/database.dart' show AppDatabase;
import 'package:movva/data/obd/pids/pid_catalog.dart';
import 'package:movva/data/repositories/reading_repository.dart';
import 'package:movva/data/repositories/session_repository.dart';
import 'package:movva/data/repositories/vehicle_repository.dart';
import 'package:movva/domain/analysis/context_classifier.dart';
import 'package:movva/domain/analysis/context_clustering.dart';
import 'package:movva/domain/analysis/context_model_service.dart';
import 'package:movva/domain/analysis/context_tracker.dart';
import 'package:movva/domain/entities/enums.dart';

final DateTime _t0 = DateTime.utc(2026, 3, 2, 8);

DateTime _at(int segundos) => _t0.add(Duration(seconds: segundos));

/// Modelo montado à mão sobre [clusterFeaturesDemanda] (unidades
/// normalizadas: km/h ÷ 50, rpm ÷ 1000, carga ÷ 25, s ÷ 300). Os dois
/// grupos diferem SÓ no tempo desde a partida — marcha lenta com o motor
/// recém-ligado (30 s) e com o motor aquecido (900 s) —, o que isola o
/// efeito da extrapolação de `run_time_since_start`.
const ContextModel _modeloAquecimento = ContextModel(
  versao: 2,
  features: clusterFeaturesDemanda,
  centroids: [
    [0, 0.8, 0.8, 0.1],
    [0, 0.8, 0.8, 3.0],
  ],
  raios: [0.3, 1.0],
  participacao: [0.4, 0.6],
  silhueta: 0.7,
  candidatos: [
    CandidatoK(k: 2, silhueta: 0.7, menorParticipacao: 0.4, viavel: true),
  ],
  pontosTreino: 1000,
);

void _observaMarchaLenta(ContextTracker t, DateTime ts, {double runTime = 30}) {
  t.observe('vehicle_speed', 0, ts);
  t.observe('coolant_temp', 40, ts);
  t.observe('engine_rpm', 800, ts);
  t.observe('engine_load', 20, ts);
  t.observe('run_time_since_start', runTime, ts);
}

void main() {
  group('ContextStrategy', () {
    test('jsonValue ida e volta, variáveis por estratégia e padrão = regra', () {
      for (final s in ContextStrategy.values) {
        expect(ContextStrategyInfo.fromJsonValue(s.jsonValue), s);
      }
      expect(ContextStrategy.agrupamentoComEct.jsonValue, 'agrupamento_ect');
      expect(ContextStrategy.regra.clusterFeatures, isNull);
      expect(ContextStrategy.agrupamento.clusterFeatures, clusterFeaturesDemanda);
      expect(ContextStrategy.agrupamentoComEct.clusterFeatures, clusterFeaturesComEct);
      expect(defaultContextStrategy, ContextStrategy.regra);
      expect(() => ContextStrategyInfo.fromJsonValue('kmeans'), throwsArgumentError);
    });
  });

  group('ContextTracker sem modelo — é a regra do §12.2', () {
    test('classifica igual a classifyContext em toda a grade', () {
      for (final features in [null, clusterFeaturesDemanda, clusterFeaturesComEct]) {
        final t = ContextTracker(features: features);
        var s = 0;
        for (final v in const <double>[-1, 0, 0.5, 30, 60, 60.5, 120]) {
          for (final ect in const <double>[20, 69, 70, 95]) {
            t.observe('vehicle_speed', v, _at(s));
            t.observe('coolant_temp', ect, _at(s));
            // Variáveis do agrupamento lidas não mudam nada sem modelo.
            t.observe('engine_rpm', 3000, _at(s));
            final esperado = classifyContext(speedKmh: v, coolantTempC: ect);
            expect(t.classify(_at(s)), esperado, reason: 'v=$v ect=$ect');
            expect(t.current(_at(s)), esperado);
            expect(t.ruleContext(), esperado);
            s++;
          }
        }
        expect(t.leiturasEmGrupo + t.fallbackNovidade + t.fallbackSemDados, 0);
      }
    });

    test('antes de qualquer leitura usa os valores iniciais de sempre '
        '(0 km/h, 90 °C)', () {
      final t = ContextTracker();
      expect(t.classify(_t0), classifyContext(speedKmh: 0, coolantTempC: 90));
      expect(t.classify(_t0), OperatingContext.paradoQuente);

      // Só a velocidade lida: o arrefecimento continua no valor inicial.
      t.observe('vehicle_speed', 0, _t0);
      expect(t.classify(_t0), OperatingContext.paradoQuente);
      t.observe('coolant_temp', 30, _t0);
      expect(t.classify(_t0), OperatingContext.paradoFrio);
    });
  });

  group('ContextTracker com modelo — contagem de decisões', () {
    test('conta grupo, novidade e falta de dado, e cai na regra nos dois '
        'últimos', () {
      final t = ContextTracker(features: clusterFeaturesDemanda, model: _modeloAquecimento);

      // Nada lido → sem dados; a regra decide (valores iniciais).
      expect(t.classify(_t0), OperatingContext.paradoQuente);
      // Velocidade e arrefecimento lidos, mas rpm/carga/tempo não.
      t.observe('vehicle_speed', 0, _t0);
      t.observe('coolant_temp', 40, _t0);
      expect(t.classify(_t0), OperatingContext.paradoFrio);
      expect((t.leiturasEmGrupo, t.fallbackNovidade, t.fallbackSemDados), (0, 0, 2));

      // Tudo lido, perto do grupo 0 → grupo, três leituras.
      _observaMarchaLenta(t, _t0);
      for (var i = 0; i < 3; i++) {
        expect(t.classify(_t0), OperatingContext.grupo(versao: 2, indice: 0));
      }
      expect((t.leiturasEmGrupo, t.fallbackNovidade, t.fallbackSemDados), (3, 0, 2));

      // Rodovia: longe dos dois grupos → novidade; a regra decide.
      t.observe('vehicle_speed', 110, _at(1));
      t.observe('engine_rpm', 3000, _at(1));
      t.observe('engine_load', 60, _at(1));
      expect(t.classify(_at(1)), OperatingContext.rodovia);
      expect((t.leiturasEmGrupo, t.fallbackNovidade, t.fallbackSemDados), (3, 1, 2));
    });

    test('current() dá o mesmo contexto que classify() sem mexer nos '
        'contadores', () {
      final t = ContextTracker(features: clusterFeaturesDemanda, model: _modeloAquecimento);
      void semMudanca(OperatingContext esperado) {
        final antes = (t.leiturasEmGrupo, t.fallbackNovidade, t.fallbackSemDados);
        for (var i = 0; i < 5; i++) {
          expect(t.current(_at(1)), esperado);
        }
        expect((t.leiturasEmGrupo, t.fallbackNovidade, t.fallbackSemDados), antes);
      }

      semMudanca(OperatingContext.paradoQuente); // sem dados
      _observaMarchaLenta(t, _at(1));
      semMudanca(OperatingContext.grupo(versao: 2, indice: 0)); // grupo
      t.observe('vehicle_speed', 110, _at(1));
      semMudanca(OperatingContext.rodovia); // novidade
      expect((t.leiturasEmGrupo, t.fallbackNovidade, t.fallbackSemDados), (0, 0, 0));
    });
  });

  group('ContextTracker — valores no instante da leitura', () {
    test('run_time_since_start é extrapolado pelo tempo decorrido; os '
        'demais PIDs não', () {
      final t = ContextTracker(features: clusterFeaturesDemanda);
      expect(t.valueAt('run_time_since_start', _t0), isNull);

      t.observe('run_time_since_start', 100, _t0);
      t.observe('engine_rpm', 800, _t0);
      expect(t.valueAt('run_time_since_start', _t0), 100);
      expect(t.valueAt('run_time_since_start', _at(50)), 150);
      // Contado em segundos inteiros, a resolução do banco: a migração
      // reextrapola a partir dos instantes gravados, e online e migração
      // precisam dar o mesmo valor.
      expect(
        t.valueAt('run_time_since_start', _t0.add(const Duration(milliseconds: 1500))),
        101,
      );
      // Instante anterior à leitura (relógio fora de ordem): não recua.
      expect(t.valueAt('run_time_since_start', _at(-10)), 100);
      expect(t.valueAt('engine_rpm', _at(50)), 800);

      // Nova leitura do PID recomeça a extrapolação a partir dela.
      t.observe('run_time_since_start', 400, _at(60));
      expect(t.valueAt('run_time_since_start', _at(70)), 410);
    });

    test('a extrapolação muda o grupo: motor lido uma vez recém-ligado '
        'passa ao grupo aquecido com o passar do tempo', () {
      final t = ContextTracker(features: clusterFeaturesDemanda, model: _modeloAquecimento);
      // Lido uma vez só, no início da sessão (sobDemanda, §10).
      _observaMarchaLenta(t, _t0, runTime: 30);
      expect(t.classify(_t0), OperatingContext.grupo(versao: 2, indice: 0));

      // 870 s depois, as outras entradas são relidas; o tempo desde a
      // partida, não — e mesmo assim já vale 900 s.
      t.observe('vehicle_speed', 0, _at(870));
      t.observe('engine_rpm', 800, _at(870));
      t.observe('engine_load', 20, _at(870));
      expect(t.featureVector(_at(870)), [0, 800, 20, 900]);
      expect(t.classify(_at(870)), OperatingContext.grupo(versao: 2, indice: 1));

      // Bem depois do teto (1200 s): continua no grupo aquecido.
      expect(t.classify(_at(5000)), OperatingContext.grupo(versao: 2, indice: 1));
    });

    test('featureVector é null até todas as variáveis serem lidas', () {
      final t = ContextTracker(features: clusterFeaturesDemanda);
      t.observe('vehicle_speed', 20, _t0);
      t.observe('engine_rpm', 1500, _t0);
      t.observe('engine_load', 30, _t0);
      expect(t.featureVector(_t0), isNull);
      t.observe('run_time_since_start', 10, _t0);
      expect(t.featureVector(_at(5)), [20, 1500, 30, 15]);
      expect(ContextTracker().featureVector(_t0), isNull,
          reason: 'sem variáveis de agrupamento não há ponto');
    });
  });

  group('ContextTracker.inputPids', () {
    test('vehicle_speed vem primeiro, sem repetição', () {
      expect(ContextTracker().inputPids, ['vehicle_speed', 'coolant_temp']);
      expect(ContextTracker(features: clusterFeaturesDemanda).inputPids, [
        'vehicle_speed',
        'coolant_temp',
        'engine_rpm',
        'engine_load',
        'run_time_since_start',
      ]);
      final comEct = ContextTracker(features: clusterFeaturesComEct).inputPids;
      expect(comEct.first, 'vehicle_speed');
      expect(comEct.toSet(), hasLength(comEct.length));
      expect(comEct.toSet(), {
        'vehicle_speed',
        'coolant_temp',
        'engine_rpm',
        'engine_load',
        'run_time_since_start',
      });

      final t = ContextTracker(features: clusterFeaturesDemanda);
      expect(t.isInput('run_time_since_start'), isTrue);
      expect(t.isInput('intake_air_temp'), isFalse);
      expect(ContextTracker().isInput('engine_rpm'), isFalse);
    });
  });

  group('ContextStrategy — variáveis que o veículo precisa informar (RF03)', () {
    test('variaveisAusentes e suportadaPor', () {
      final todos = {for (final def in pidCatalog) def.key};
      for (final s in ContextStrategy.values) {
        expect(s.variaveisAusentes(todos), isEmpty, reason: s.jsonValue);
        expect(s.suportadaPor(todos), isTrue, reason: s.jsonValue);
      }

      // O caso típico: ECU sem o PID 1F (tempo desde a partida).
      final sem1F = todos.difference({'run_time_since_start'});
      expect(ContextStrategy.agrupamento.variaveisAusentes(sem1F), ['run_time_since_start']);
      expect(ContextStrategy.agrupamento.suportadaPor(sem1F), isFalse);
      expect(ContextStrategy.agrupamentoComEct.suportadaPor(sem1F), isFalse);

      // A temperatura de arrefecimento só é variável da variante com ECT;
      // a ordem das ausentes é a das variáveis do agrupamento.
      final semEctNemCarga = todos.difference({'coolant_temp', 'engine_load'});
      expect(ContextStrategy.agrupamento.variaveisAusentes(semEctNemCarga), ['engine_load']);
      expect(
        ContextStrategy.agrupamentoComEct.variaveisAusentes(semEctNemCarga),
        ['engine_load', 'coolant_temp'],
      );
      expect(
        ContextStrategy.agrupamento.suportadaPor(todos.difference({'coolant_temp'})),
        isTrue,
      );

      // A regra não depende de variável de agrupamento nenhuma.
      expect(ContextStrategy.regra.variaveisAusentes(const {}), isEmpty);
      expect(ContextStrategy.regra.suportadaPor(const {}), isTrue);
    });
  });

  group('ContextTracker — segundos inteiros, a resolução do banco', () {
    test('leitura observada às S,990 e classificação às S+1,010 extrapolam '
        '1 s, o mesmo que a migração vê a partir dos instantes gravados',
        () async {
      // Dois grupos que diferem só no tempo desde a partida, com a
      // fronteira em 100,5 s: 100 s cai no grupo 0, 101 s no grupo 1.
      const modelo = ContextModel(
        versao: 1,
        features: clusterFeaturesDemanda,
        centroids: [
          [0, 0.8, 0.8, (100.5 - 150) / 300],
          [0, 0.8, 0.8, (100.5 + 150) / 300],
        ],
        raios: [2, 2], // sem faixa de novidade entre os dois
        participacao: [0.5, 0.5],
        silhueta: 0.5,
        candidatos: [CandidatoK(k: 2, silhueta: 0.5, menorParticipacao: 0.5, viavel: true)],
        pontosTreino: 100,
      );
      final lido = _t0.add(const Duration(milliseconds: 990));
      final depois = _t0.add(const Duration(seconds: 1, milliseconds: 10));
      final ciclos = [
        (
          lido,
          const [
            ('vehicle_speed', 0.0),
            ('engine_rpm', 800.0),
            ('engine_load', 20.0),
            ('run_time_since_start', 100.0),
          ],
        ),
        (
          depois,
          const [('vehicle_speed', 0.0), ('engine_rpm', 800.0), ('engine_load', 20.0)],
        ),
      ];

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
      final sessao = await LocalSessionRepository(db).start(
        vehicleId: vehicle.id!,
        iniciadaEm: _t0,
        protocolo: 'ISO 15765-4 (CAN 11/500)',
        adaptador: 'sintético',
        origem: SessionOrigin.simulado,
      );
      final leituras = LocalReadingRepository(db);

      // Online, como o agendador: observa as entradas do ciclo, depois
      // grava cada leitura com o contexto do instante em que foi lida.
      final online = ContextTracker(features: clusterFeaturesDemanda, model: modelo);
      final contextosOnline = <String>[];
      for (final (ts, ciclo) in ciclos) {
        for (final (pid, v) in ciclo) {
          online.observe(pid, v, ts);
        }
        for (final (pid, v) in ciclo) {
          final ctx = online.classify(ts);
          contextosOnline.add(ctx.jsonValue);
          await leituras.record(
            sessionId: sessao.id!,
            ts: ts,
            pidKey: pid,
            valor: v,
            contexto: ctx,
          );
        }
      }
      // 20 ms depois da leitura, mas já no segundo seguinte: 1 s a mais.
      expect(online.valueAt('run_time_since_start', lido), 100);
      expect(online.valueAt('run_time_since_start', depois), 101);
      expect(contextosOnline, [...List.filled(4, 'g1_0'), ...List.filled(3, 'g1_1')]);

      // O banco guarda segundos inteiros — é deles que a migração parte.
      final gravadas = (await leituras.forSession(sessao.id!))
        ..sort((a, b) => a.id!.compareTo(b.id!));
      final s = _t0.millisecondsSinceEpoch;
      expect([for (final r in gravadas) r.ts.millisecondsSinceEpoch - s], [0, 0, 0, 0, 1000, 1000, 1000]);
      final migracao = ContextTracker(features: clusterFeaturesDemanda);
      for (final r in gravadas) {
        migracao.observe(r.pidKey, r.valor, r.ts);
      }
      expect(migracao.valueAt('run_time_since_start', gravadas.last.ts), 101);
      expect(
        [
          for (final (_, ctx) in classifyHistory(
            gravadas,
            features: clusterFeaturesDemanda,
            model: modelo,
          ))
            ctx.jsonValue,
        ],
        contextosOnline,
      );
    });
  });
}
