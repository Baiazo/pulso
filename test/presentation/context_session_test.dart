import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movva/core/errors.dart';
import 'package:movva/core/result.dart';
import 'package:movva/data/db/database.dart' hide ContextModel;
import 'package:movva/data/obd/elm327/elm327_client.dart';
import 'package:movva/data/obd/transport/mock_transport.dart';
import 'package:movva/data/obd/transport/obd_transport.dart';
import 'package:movva/data/repositories/context_model_repository.dart';
import 'package:movva/data/repositories/reading_repository.dart';
import 'package:movva/data/repositories/session_repository.dart';
import 'package:movva/data/repositories/vehicle_repository.dart';
import 'package:movva/domain/analysis/context_clustering.dart';
import 'package:movva/domain/analysis/context_tracker.dart';
import 'package:movva/domain/entities/enums.dart';
import 'package:movva/presentation/providers/active_session_controller.dart';
import 'package:movva/presentation/providers/app_providers.dart';
import 'package:movva/presentation/providers/context_strategy_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'context_fixtures.dart';

/// Delega ao repositório local, mas deixa o teste segurar ou derrubar a
/// PRÓXIMA consulta `latest` — a primeira coisa que o treino de
/// `ContextModelService.afterSession` faz. Só a próxima: as seguintes
/// (o rastreador de uma sessão nova, por exemplo) passam direto.
class _ControllableModelRepository implements ContextModelRepository {
  _ControllableModelRepository(this._inner);

  final ContextModelRepository _inner;

  Completer<void>? holdNext;
  Object? failNext;

  @override
  Future<StoredContextModel?> latest({
    required int vehicleId,
    required ContextStrategy estrategia,
  }) async {
    final hold = holdNext;
    final fail = failNext;
    holdNext = null;
    failNext = null;
    if (hold != null) await hold.future;
    if (fail != null) throw fail;
    return _inner.latest(vehicleId: vehicleId, estrategia: estrategia);
  }

  @override
  Future<StoredContextModel> save({
    required int vehicleId,
    required ContextStrategy estrategia,
    required ContextModel model,
    required DateTime criadoEm,
  }) =>
      _inner.save(vehicleId: vehicleId, estrategia: estrategia, model: model, criadoEm: criadoEm);
}

/// O simulador com alguns PIDs a menos: apaga os bits deles nas respostas
/// de PIDs suportados (`0100`, `0120`, `0140`, `0160` — §7.5), como faria
/// um ECU que não os expõe. O resto passa direto.
class _HidingPidsTransport implements ObdTransport {
  _HidingPidsTransport(this._inner, this.hiddenPids);

  final MockTransport _inner;
  final Set<int> hiddenPids;
  String _lastCommand = '';

  static final _bitmap = RegExp(
    r'41( ?)(00|20|40|60)\1([0-9A-F]{2})\1([0-9A-F]{2})\1([0-9A-F]{2})\1([0-9A-F]{2})',
  );

  @override
  Stream<String> get incoming => _inner.incoming.map((chunk) {
        if (!RegExp(r'^01(00|20|40|60)$').hasMatch(_lastCommand)) return chunk;
        return chunk.replaceFirstMapped(_bitmap, (m) {
          final sep = m[1]!;
          final base = int.parse(m[2]!, radix: 16);
          var bits = 0;
          for (var i = 3; i <= 6; i++) {
            bits = (bits << 8) | int.parse(m[i]!, radix: 16);
          }
          for (final pid in hiddenPids) {
            final offset = pid - base;
            if (offset >= 1 && offset <= 31) bits &= ~(1 << (32 - offset));
          }
          final bytes = [
            for (var shift = 24; shift >= 0; shift -= 8)
              ((bits >> shift) & 0xFF).toRadixString(16).toUpperCase().padLeft(2, '0'),
          ];
          return ['41', m[2]!, ...bytes].join(sep);
        });
      });

  @override
  Future<Result<void, ObdError>> write(String command) {
    _lastCommand = command.trim().toUpperCase();
    return _inner.write(command);
  }

  @override
  Future<Result<void, ObdError>> connect() => _inner.connect();

  @override
  bool get isConnected => _inner.isConnected;

  @override
  Future<void> dispose() => _inner.dispose();
}

class _Harness {
  _Harness(this.db, this.container, this.models, this.vehicleId, this.client);

  final AppDatabase db;
  final ProviderContainer container;
  final _ControllableModelRepository models;
  final int vehicleId;
  final Elm327Client client;

  ActiveSessionController get controller => container.read(activeSessionProvider.notifier);
  ActiveSession? get session => container.read(activeSessionProvider);

  Future<void> start() => controller.startFor(
        client,
        protocolDescription: 'ISO 15765-4 (CAN 11/500)',
        origem: SessionOrigin.simulado,
      );

  /// Alguns ciclos do agendador da sessão aberta, disparados à mão: uma
  /// sessão só conta para o treino se rendeu ponto de treino, isto é, se
  /// gravou as variáveis do agrupamento (`ContextModelService.afterSession`).
  /// Sem isso, `start` seguido de `stop` encerra uma sessão vazia — o
  /// `Timer.periodic` do agendador não chega a disparar.
  Future<void> collect({int cycles = 3}) async {
    for (var i = 0; i < cycles; i++) {
      await session!.scheduler.tick();
    }
  }

  /// Encerra a sessão e espera o treino que o `stop` solta — nada pode
  /// continuar escrevendo no banco depois do `db.close` do fim do teste.
  Future<void> stopAndSettle() async {
    await controller.stop();
    await controller.contextTraining;
  }
}

/// Banco em memória com um veículo (o `startFor` pega o primeiro) e um
/// cliente ELM327 já negociado contra o mock, sem latência — que não
/// informa [hiddenPids] na descoberta de PIDs suportados.
Future<_Harness> _harness({Set<int> hiddenPids = const {}}) async {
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
  final models = _ControllableModelRepository(LocalContextModelRepository(db));
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      contextModelRepositoryProvider.overrideWithValue(models),
    ],
  );
  // Registrado depois do `db.close`, roda antes dele.
  addTearDown(container.dispose);

  final transport = _HidingPidsTransport(
    MockTransport(minLatencyMs: 0, maxLatencyMs: 1),
    hiddenPids,
  );
  await transport.connect();
  final client = Elm327Client(transport);
  await client.handshake();
  return _Harness(db, container, models, vehicle.id!, client);
}

/// Sessão encerrada com 40 ciclos em dois regimes bem separados (metade
/// parado, metade a 80 km/h), gravados na ordem do agendador: entradas do
/// contexto primeiro, velocidade à frente de cada ciclo.
Future<void> _closedSessionWithTwoRegimes(AppDatabase db, int vehicleId, DateTime inicio) async {
  final sessions = LocalSessionRepository(db);
  final readings = LocalReadingRepository(db);
  final session = await sessions.start(
    vehicleId: vehicleId,
    iniciadaEm: inicio,
    protocolo: 'ISO 15765-4 (CAN 11/500)',
    adaptador: 'ELM327',
    origem: SessionOrigin.simulado,
  );
  for (var i = 0; i < 40; i++) {
    final parado = i < 20;
    final ts = inicio.add(Duration(seconds: i));
    for (final (pidKey, valor) in [
      ('vehicle_speed', parado ? 0.0 : 80.0),
      ('engine_rpm', parado ? 800.0 : 2500.0),
      ('engine_load', parado ? 20.0 : 60.0),
      ('run_time_since_start', 600.0 + i),
    ]) {
      await readings.record(
        sessionId: session.id!,
        ts: ts,
        pidKey: pidKey,
        valor: valor,
        contexto: parado ? OperatingContext.paradoQuente : OperatingContext.rodovia,
      );
    }
  }
  await sessions.end(session.id!, encerradaEm: inicio.add(const Duration(minutes: 1)));
}

/// Duas sessões de treino encerradas: com a sessão aberta pelo `startFor`
/// — desde que ela grave as variáveis do agrupamento ([_Harness.collect])
/// —, o `stop` completa as três de `sessoesParaTreino`.
Future<void> _twoClosedSessions(_Harness h) async {
  await _closedSessionWithTwoRegimes(h.db, h.vehicleId, DateTime(2026, 8, 1, 8));
  await _closedSessionWithTwoRegimes(h.db, h.vehicleId, DateTime(2026, 8, 2, 8));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('contextStrategyProvider (preferência "contexto_estrategia")', () {
    test('lê a estratégia gravada', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento_ect'});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(
        await container.read(contextStrategyProvider.future),
        ContextStrategy.agrupamentoComEct,
      );
    });

    test('sem preferência gravada, vale a regra fixa', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(await container.read(contextStrategyProvider.future), ContextStrategy.regra);
    });

    test('valor que esta versão não conhece cai na regra em vez de falhar', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'kmeans_v9'});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(await container.read(contextStrategyProvider.future), ContextStrategy.regra);
    });

    test('select grava o jsonValue e sobrevive a um container novo', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await container.read(contextStrategyProvider.future);
      await container
          .read(contextStrategyProvider.notifier)
          .select(ContextStrategy.agrupamentoComEct);

      expect(container.read(contextStrategyProvider).value, ContextStrategy.agrupamentoComEct);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(contextStrategyPrefKey), 'agrupamento_ect');

      final reopened = ProviderContainer();
      addTearDown(reopened.dispose);
      expect(
        await reopened.read(contextStrategyProvider.future),
        ContextStrategy.agrupamentoComEct,
      );
    });
  });

  group('ActiveSessionController com a estratégia de contexto', () {
    test('startFor entrega ao agendador o rastreador da estratégia escolhida, '
        'com o modelo salvo do veículo', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final h = await _harness();
      await LocalContextModelRepository(h.db).save(
        vehicleId: h.vehicleId,
        estrategia: ContextStrategy.agrupamento,
        model: twoGroupModel(),
        criadoEm: DateTime(2026, 8, 3),
      );

      await h.start();
      final tracker = h.session!.scheduler.contextTracker;

      expect(tracker.features, same(clusterFeaturesDemanda));
      expect(tracker.model, isNotNull);
      expect(tracker.model!.k, 2);

      await h.stopAndSettle();
    });

    test('na regra, o agendador classifica pela regra mesmo com modelo de '
        'agrupamento salvo', () async {
      SharedPreferences.setMockInitialValues({});
      final h = await _harness();
      await LocalContextModelRepository(h.db).save(
        vehicleId: h.vehicleId,
        estrategia: ContextStrategy.agrupamento,
        model: twoGroupModel(),
        criadoEm: DateTime(2026, 8, 3),
      );

      await h.start();
      final tracker = h.session!.scheduler.contextTracker;

      expect(tracker.features, isNull);
      expect(tracker.model, isNull);

      await h.stopAndSettle();
    });

    test('stop treina o modelo quando completa as sessões necessárias e as '
        'telas passam a vê-lo', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final h = await _harness();
      await _twoClosedSessions(h);

      // Lido (e guardado em cache) antes do treino, como a tela do veículo
      // faria — tem de ser invalidado quando o modelo for gravado.
      expect(await h.container.read(storedContextModelProvider(h.vehicleId).future), isNull);

      await h.start();
      await h.collect();
      await h.stopAndSettle();

      final stored = await LocalContextModelRepository(h.db).latest(
        vehicleId: h.vehicleId,
        estrategia: ContextStrategy.agrupamento,
      );
      expect(stored, isNotNull);
      // As duas sessões semeadas rendem 80 pontos; o resto veio dos ciclos
      // da sessão que o `stop` encerrou.
      expect(stored!.model.pontosTreino, greaterThan(80));
      expect(
        await h.container.read(storedContextModelProvider(h.vehicleId).future),
        isNotNull,
      );
    });

    test('stop encerra a sessão sem esperar o treino terminar', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final h = await _harness();
      await _twoClosedSessions(h);
      await h.start();
      await h.collect();
      final sessionId = h.session!.sessionId;

      final hold = Completer<void>();
      h.models.holdNext = hold;
      await h.controller.stop().timeout(const Duration(seconds: 5));

      expect(h.session, isNull);
      final ended = await LocalSessionRepository(h.db).byId(sessionId);
      expect(ended!.encerradaEm, isNotNull);

      hold.complete();
      await h.controller.contextTraining;
      expect(
        await LocalContextModelRepository(h.db).latest(
          vehicleId: h.vehicleId,
          estrategia: ContextStrategy.agrupamento,
        ),
        isNotNull,
      );
    });

    // Veículo sem o tempo desde a partida (PID 1F): o `stop` repassa os
    // PIDs suportados e `afterSession` desiste antes de olhar o histórico.
    // As sessões semeadas TÊM o PID (gravadas, digamos, com outro ECU) e
    // bastariam para treinar — é isso que torna visível que o filtro veio
    // do `stop`, e não da falta de pontos.
    test('stop não treina o agrupamento num veículo que não informa uma '
        'variável dele', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final h = await _harness(hiddenPids: {0x1F});
      await _twoClosedSessions(h);
      await _closedSessionWithTwoRegimes(h.db, h.vehicleId, DateTime(2026, 8, 3, 8));

      await h.start();
      expect(
        h.session!.supportedCatalog.map((d) => d.key),
        allOf(contains('vehicle_speed'), isNot(contains('run_time_since_start'))),
      );
      await h.collect();
      await h.stopAndSettle();

      expect(
        await LocalContextModelRepository(h.db).latest(
          vehicleId: h.vehicleId,
          estrategia: ContextStrategy.agrupamento,
        ),
        isNull,
      );
    });

    test('erro no treino não escapa do stop', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final h = await _harness();
      await h.start();

      h.models.failNext = StateError('banco indisponível');
      await h.controller.stop();
      await expectLater(h.controller.contextTraining, completes);

      expect(h.session, isNull);
    });

    test('sessão aberta logo depois de outra espera o treino dela antes de '
        'montar o rastreador', () async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final h = await _harness();
      await _twoClosedSessions(h);
      await h.start();
      await h.collect();

      final hold = Completer<void>();
      h.models.holdNext = hold;
      await h.controller.stop();

      final second = h.start();
      // Tempo de sobra para a descoberta de PIDs contra o mock sem
      // latência: se `startFor` não esperasse o treino, a sessão nova já
      // estaria no ar aqui, com o rastreador sem modelo.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(h.session, isNull);

      hold.complete();
      await second;

      expect(h.session!.scheduler.contextTracker.model, isNotNull);
      await h.stopAndSettle();
    });
  });
}
