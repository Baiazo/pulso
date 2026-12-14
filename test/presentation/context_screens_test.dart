import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movva/data/db/database.dart';
import 'package:movva/data/obd/elm327/elm327_client.dart';
import 'package:movva/data/obd/pids/pid_catalog.dart';
import 'package:movva/data/obd/sampling/sampling_scheduler.dart';
import 'package:movva/data/obd/transport/mock_transport.dart';
import 'package:movva/data/repositories/baseline_repository.dart';
import 'package:movva/data/repositories/context_model_repository.dart';
import 'package:movva/data/repositories/reading_repository.dart';
import 'package:movva/data/repositories/session_repository.dart';
import 'package:movva/data/repositories/vehicle_repository.dart';
import 'package:movva/domain/analysis/context_tracker.dart';
import 'package:movva/domain/entities/enums.dart';
import 'package:movva/presentation/connection/connection_state.dart';
import 'package:movva/presentation/dashboard/live_dashboard_screen.dart';
import 'package:movva/presentation/driving/driving_mode_screen.dart';
import 'package:movva/presentation/parameters/parameter_detail_screen.dart';
import 'package:movva/presentation/providers/active_session_controller.dart';
import 'package:movva/presentation/providers/app_providers.dart';
import 'package:movva/presentation/providers/context_strategy_providers.dart';
import 'package:movva/presentation/vehicle/vehicle_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'context_fixtures.dart';

/// Fixa `activeSessionProvider` numa sessão já aberta, sem passar pelo
/// `startFor` real — mesmo padrão de test/presentation/driving_mode_test.dart.
class _FixedActiveSessionController extends ActiveSessionController {
  _FixedActiveSessionController(this._initial);
  final ActiveSession _initial;

  @override
  ActiveSession? build() {
    ref.onDispose(() => _initial.scheduler.stop());
    return _initial;
  }
}

final _grupo1 = OperatingContext.grupo(versao: 1, indice: 0);
final _grupo2 = OperatingContext.grupo(versao: 1, indice: 1);

/// Veículo, uma sessão aberta e as leituras de um trecho urbano pela
/// regra (62 km/h, 92 °C).
Future<({int vehicleId, int sessionId})> _seed(AppDatabase db) async {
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
    iniciadaEm: DateTime(2026, 8, 20, 9),
    protocolo: 'ISO 15765-4 (CAN 11/500)',
    adaptador: 'ELM327',
    origem: SessionOrigin.simulado,
  );
  final readingRepo = LocalReadingRepository(db);
  for (final entry in {
    'vehicle_speed': 62.0,
    'engine_rpm': 1840.0,
    'coolant_temp': 92.0,
    'consumo_kml': 11.0,
  }.entries) {
    await readingRepo.record(
      sessionId: session.id!,
      ts: DateTime(2026, 8, 20, 9, 5),
      pidKey: entry.key,
      valor: entry.value,
      contexto: OperatingContext.urbano,
    );
  }
  return (vehicleId: vehicle.id!, sessionId: session.id!);
}

/// Baseline com amostragem suficiente para as telas exibirem a média.
Future<void> _baseline(
  AppDatabase db,
  int vehicleId,
  String pidKey,
  OperatingContext contexto,
  double media, {
  int n = 150,
}) =>
    LocalBaselineRepository(db).upsert(
      vehicleId: vehicleId,
      pidKey: pidKey,
      contexto: contexto,
      n: n,
      media: media,
      m2: n * 25.0,
      atualizadoEm: DateTime(2026, 8, 20, 9),
    );

/// Container com a sessão de [ids] ativa e um agendador (nunca
/// `.start()`-ado) que carrega [tracker].
ProviderContainer _withActiveSession(
  AppDatabase db,
  ({int vehicleId, int sessionId}) ids,
  ContextTracker tracker,
) {
  final scheduler = SamplingScheduler(
    client: Elm327Client(MockTransport()),
    readingRepository: LocalReadingRepository(db),
    supportedCatalog: const [],
    contextTracker: tracker,
  );
  return ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      activeSessionProvider.overrideWith(
        () => _FixedActiveSessionController(
          ActiveSession(
            vehicleId: ids.vehicleId,
            sessionId: ids.sessionId,
            scheduler: scheduler,
            supportedCatalog: const [],
          ),
        ),
      ),
    ],
  );
}

Future<void> _pump(WidgetTester tester, ProviderContainer container, Widget home) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: home),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('contexto atual vem do rastreador da sessão', () {
    // As leituras gravadas dizem "urbano" pela regra; o rastreador, com
    // modelo, diz GRUPO 2. A média exibida tem de ser a do grupo — é
    // contra ela que o Z-score da sessão está sendo calculado.
    testWidgets('painel ao vivo mostra a média do grupo, não a da regra', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ids = await _seed(db);
      await _baseline(db, ids.vehicleId, 'engine_rpm', _grupo2, 2345);
      await _baseline(db, ids.vehicleId, 'engine_rpm', OperatingContext.urbano, 1111);

      final container = _withActiveSession(db, ids, trackerInGroup2(model: twoGroupModel()));
      addTearDown(container.dispose);

      final transport = MockTransport();
      await _pump(
        tester,
        container,
        Scaffold(
          body: LiveDashboardScreen(
            connection: ConnectionEstablished(
              protocolDescription: 'ISO 15765-4 (CAN 11/500)',
              transport: transport,
              client: Elm327Client(transport),
            ),
          ),
        ),
      );

      expect(find.text('MÉD GRUPO 2 2345'), findsOneWidget);
      expect(find.textContaining('1111'), findsNothing);
    });

    testWidgets('modo direção mostra a média do grupo, não a da regra', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ids = await _seed(db);
      await _baseline(db, ids.vehicleId, 'coolant_temp', _grupo2, 95);
      await _baseline(db, ids.vehicleId, 'coolant_temp', OperatingContext.urbano, 88);

      final container = _withActiveSession(db, ids, trackerInGroup2(model: twoGroupModel()));
      addTearDown(container.dispose);

      await _pump(tester, container, const DrivingModeScreen());

      expect(find.text('MÉD 95'), findsOneWidget);
      expect(find.text('MÉD 88'), findsNothing);
    });
  });

  group('baselines por contexto com agrupamento em operação', () {
    testWidgets('detalhe do parâmetro lista os grupos do modelo da sessão', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ids = await _seed(db);
      await _baseline(db, ids.vehicleId, 'engine_rpm', _grupo1, 810);
      await _baseline(db, ids.vehicleId, 'engine_rpm', _grupo2, 2345);
      await _baseline(db, ids.vehicleId, 'engine_rpm', OperatingContext.urbano, 1111);

      final container = _withActiveSession(db, ids, trackerInGroup2(model: twoGroupModel()));
      addTearDown(container.dispose);

      await _pump(
        tester,
        container,
        ParameterDetailScreen(
          vehicleId: ids.vehicleId,
          sessionId: ids.sessionId,
          pidKey: 'engine_rpm',
        ),
      );

      expect(find.text('GRUPO 1'), findsOneWidget);
      expect(find.text('GRUPO 2'), findsOneWidget);
      expect(find.text('URBANO'), findsNothing);
      expect(find.text('810.0 rpm'), findsOneWidget);

      await tester.tap(find.text('GRUPO 2'));
      await tester.pumpAndSettle();

      expect(find.text('2345.0 rpm'), findsOneWidget);
    });

    testWidgets('detalhe do parâmetro sem modelo mantém as abas da regra', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ids = await _seed(db);
      await _baseline(db, ids.vehicleId, 'engine_rpm', OperatingContext.urbano, 1111);

      final container = _withActiveSession(db, ids, trackerInGroup2());
      addTearDown(container.dispose);

      await _pump(
        tester,
        container,
        ParameterDetailScreen(
          vehicleId: ids.vehicleId,
          sessionId: ids.sessionId,
          pidKey: 'engine_rpm',
        ),
      );

      expect(find.text('URBANO'), findsOneWidget);
      expect(find.text('RODOVIA'), findsOneWidget);
      expect(find.text('PARADO'), findsOneWidget);
      expect(find.text('GRUPO 1'), findsNothing);
      expect(find.text('1111.0 rpm'), findsOneWidget);
    });

    /// Veículo sem sessão ativa, com um modelo de `agrupamento` salvo e a
    /// baseline de rotação de cada grupo.
    Future<ProviderContainer> vehicleWithStoredModel(AppDatabase db) async {
      final container = ProviderContainer(overrides: [databaseProvider.overrideWithValue(db)]);
      final vehicle = await container.read(vehicleRepositoryProvider).create(
            vin: 'YV1MZ7B2XPB123456',
            apelido: 'Meu Volvo',
            modelo: 'Volvo V40 2019',
            ano: 2019,
            cilindradaL: 2.0,
            tipoCombustivel: FuelType.flex,
          );
      await LocalContextModelRepository(db).save(
        vehicleId: vehicle.id!,
        estrategia: ContextStrategy.agrupamento,
        model: twoGroupModel(),
        criadoEm: DateTime(2026, 8, 20, 10),
      );
      await _baseline(db, vehicle.id!, 'engine_rpm', _grupo1, 810);
      await _baseline(db, vehicle.id!, 'engine_rpm', _grupo2, 2345, n: 40);
      await _baseline(db, vehicle.id!, 'engine_rpm', OperatingContext.urbano, 1800, n: 62);
      return container;
    }

    testWidgets('tela do veículo mostra os grupos quando o agrupamento escolhido tem modelo',
        (tester) async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = await vehicleWithStoredModel(db);
      addTearDown(container.dispose);

      await _pump(tester, container, const VehicleScreen());
      await tester.scrollUntilVisible(find.text('EM OPERAÇÃO · 2 GRUPOS'), 200);

      expect(find.text('Perfil grupo 1'), findsOneWidget);
      expect(find.text('Perfil grupo 2'), findsOneWidget);
      // Legenda de cada grupo pelo centróide (`describeContextGroup`),
      // com a fase de aquecimento.
      expect(
        find.text('~0 KM/H · 800 RPM · ~20 MIN DE MOTOR · 150 AMOSTRAS'),
        findsOneWidget,
      );
      expect(find.textContaining('~60 KM/H · 2000 RPM · ~20 MIN DE MOTOR · FALTAM'), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      expect(find.text('Perfil urbano'), findsNothing);
      expect(find.text('62%'), findsNothing);
    });

    // O modelo é por estratégia: voltar para a regra (a comparação do TCC)
    // tem de trazer de volta os perfis da regra, mesmo com um modelo de
    // agrupamento salvo para o veículo.
    testWidgets('tela do veículo na regra ignora o modelo de agrupamento salvo', (tester) async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'regra'});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = await vehicleWithStoredModel(db);
      addTearDown(container.dispose);

      await _pump(tester, container, const VehicleScreen());
      await tester.scrollUntilVisible(find.text('Perfil urbano'), 200);

      expect(find.text('62%'), findsOneWidget);
      expect(find.text('Perfil grupo 1'), findsNothing);
    });

    // O modelo salvo não faz o agrupamento operar sem a variável: toda
    // leitura cairia na regra por falta de dado.
    testWidgets('variável ausente prevalece sobre o modelo salvo', (tester) async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: 'agrupamento'});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = await vehicleWithStoredModel(db);
      addTearDown(container.dispose);
      final vehicle = (await container.read(vehicleRepositoryProvider).all()).single;
      await container.read(vehicleRepositoryProvider).updateSupportedPids(vehicle.id!, [
        for (final def in pidCatalog)
          if (def.pid != 0x1F) def.pid,
      ]);

      await _pump(tester, container, const VehicleScreen());
      await tester.scrollUntilVisible(find.textContaining('INDISPONÍVEL NESTE VEÍCULO'), 200);

      expect(find.textContaining('EM OPERAÇÃO'), findsNothing);
    });
  });

  group('escolha da estratégia na tela do veículo', () {
    testWidgets('tocar numa opção grava a preferência e mostra o estado do treino',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(overrides: [databaseProvider.overrideWithValue(db)]);
      addTearDown(container.dispose);
      await container.read(vehicleRepositoryProvider).create(
            vin: 'YV1MZ7B2XPB123456',
            apelido: 'Meu Volvo',
            modelo: 'Volvo V40 2019',
            ano: 2019,
            cilindradaL: 2.0,
            tipoCombustivel: FuelType.flex,
          );

      await _pump(tester, container, const VehicleScreen());
      await tester.scrollUntilVisible(find.text('Agrupamento com temperatura'), 200);

      expect(find.text('EXPERIMENTAL'), findsOneWidget);
      expect(find.textContaining('A regra fixa continua disponível'), findsOneWidget);
      expect(find.textContaining('REGRA EM USO'), findsNothing);

      // `scrollUntilVisible` para assim que o alvo é montado — o que, numa
      // ListView, inclui a faixa de cache abaixo da tela.
      await tester.ensureVisible(find.text('Agrupamento'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Agrupamento'));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(contextStrategyPrefKey), 'agrupamento');
      // Veículo que nunca conectou (sem PIDs suportados conhecidos): não
      // dá para dizer que falta variável — vale o texto do treino.
      expect(
        find.text('REGRA EM USO · O TREINO PRECISA DE 3 SESSÕES ENCERRADAS '
            'COM O AGRUPAMENTO ESCOLHIDO'),
        findsOneWidget,
      );
      expect(find.textContaining('INDISPONÍVEL'), findsNothing);
    });

    /// Veículo com os PIDs suportados do catálogo menos [ausentes], e a
    /// tela do veículo aberta com [estrategia] escolhida.
    Future<void> pumpVehicleWithout(
      WidgetTester tester,
      Set<int> ausentes,
      String estrategia,
    ) async {
      SharedPreferences.setMockInitialValues({contextStrategyPrefKey: estrategia});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(overrides: [databaseProvider.overrideWithValue(db)]);
      addTearDown(container.dispose);
      final vehicleRepo = container.read(vehicleRepositoryProvider);
      final vehicle = await vehicleRepo.create(
        vin: 'YV1MZ7B2XPB123456',
        apelido: 'Meu Volvo',
        modelo: 'Volvo V40 2019',
        ano: 2019,
        cilindradaL: 2.0,
        tipoCombustivel: FuelType.flex,
      );
      await vehicleRepo.updateSupportedPids(vehicle.id!, [
        for (final def in pidCatalog)
          if (!ausentes.contains(def.pid)) def.pid,
      ]);

      await _pump(tester, container, const VehicleScreen());
      await tester.scrollUntilVisible(find.textContaining('REGRA EM USO'), 200);
    }

    testWidgets('veículo sem o tempo desde a partida: agrupamento indisponível, '
        'com o PID que falta', (tester) async {
      await pumpVehicleWithout(tester, {0x1F}, 'agrupamento');

      expect(
        find.text('REGRA EM USO · INDISPONÍVEL NESTE VEÍCULO, '
            'SEM PID 1F (TEMPO DESDE A PARTIDA)'),
        findsOneWidget,
      );
      expect(find.textContaining('O TREINO PRECISA'), findsNothing);
    });

    // A falta é por estratégia: a temperatura só é variável da variante
    // com temperatura.
    testWidgets('veículo sem a temperatura de arrefecimento: só a variante '
        'com temperatura fica indisponível', (tester) async {
      await pumpVehicleWithout(tester, {0x05}, 'agrupamento_ect');

      expect(
        find.text('REGRA EM USO · INDISPONÍVEL NESTE VEÍCULO, '
            'SEM PID 05 (TEMPERATURA DO ARREFECIMENTO (ECT))'),
        findsOneWidget,
      );

      await tester.ensureVisible(find.text('Agrupamento'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Agrupamento'));
      await tester.pumpAndSettle();

      expect(find.textContaining('INDISPONÍVEL'), findsNothing);
      expect(find.textContaining('O TREINO PRECISA DE 3 SESSÕES'), findsOneWidget);
    });
  });
}
