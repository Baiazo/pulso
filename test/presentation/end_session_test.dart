import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movva/data/db/database.dart';
import 'package:movva/data/obd/transport/mock_transport.dart';
import 'package:movva/data/repositories/reading_repository.dart';
import 'package:movva/data/repositories/session_repository.dart';
import 'package:movva/data/repositories/vehicle_repository.dart';
import 'package:movva/domain/entities/enums.dart';
import 'package:movva/presentation/connection/connection_controller.dart';
import 'package:movva/presentation/connection/connection_flow_screen.dart';
import 'package:movva/presentation/connection/connection_state.dart';
import 'package:movva/presentation/providers/active_session_controller.dart';
import 'package:movva/presentation/providers/app_providers.dart';
import 'package:movva/presentation/trips/trip_detail_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// RF17 — encerrar a sessão pelo painel ao vivo. Antes, nada na interface
/// chamava `ActiveSessionController.stop()`: nenhuma sessão era concluída,
/// a lista de viagens (que só mostra sessões encerradas) ficava vazia para
/// sempre e os botões de exportar (RF20), que só existem no detalhe da
/// viagem, eram inalcançáveis.
void main() {
  // `startFor` lê a estratégia de contexto das preferências; sem canal de
  // plataforma, o SharedPreferences real nunca responde no teste de widget.
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpFor(WidgetTester tester, Duration total) async {
    // Nada de pumpAndSettle: com sessão ativa, o Timer.periodic do
    // agendador nunca "assenta".
    for (var t = Duration.zero; t < total; t += const Duration(milliseconds: 100)) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  // `skipOffstage: false`: com o detalhe da viagem empilhado por cima, a
  // tela de baixo fica fora do palco.
  ProviderContainer containerOf(WidgetTester tester) => ProviderScope.containerOf(
        tester.element(find.byType(ConnectionFlowScreen, skipOffstage: false)),
      );

  /// Conecta em modo demonstração e espera o painel ao vivo com sessão.
  Future<void> openDashboard(WidgetTester tester, AppDatabase db) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: ConnectionFlowScreen()),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('VER EM MODO DEMONSTRAÇÃO'));
    await pumpFor(tester, const Duration(seconds: 3));
    expect(find.text('RPM'), findsOneWidget, reason: 'painel ao vivo com sessão');
    expect(containerOf(tester).read(activeSessionProvider), isNotNull);
  }

  /// Toca "ENCERRAR SESSÃO" no painel e confirma no diálogo.
  Future<void> endSessionFromDashboard(WidgetTester tester) async {
    await tester.tap(find.text('ENCERRAR SESSÃO'));
    await tester.pump();
    expect(find.text('Encerrar a sessão?'), findsOneWidget, reason: 'pede confirmação');
    await tester.tap(find.text('Encerrar'));
    await pumpFor(tester, const Duration(seconds: 1));
  }

  /// A aba visível da casca do app (IndexedStack).
  int visibleTab(WidgetTester tester) =>
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index!;

  Future<void> tearDownApp(WidgetTester tester) async {
    // Mesmo cuidado do teste de ponta a ponta da conexão: desmontar e dar
    // tempo para os timers de limpeza do Drift e do cliente ELM327.
    await pumpFor(tester, const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  }

  testWidgets('encerrar pelo painel leva a sessão para a lista de viagens, '
      'e o detalhe dela (com os botões de exportar) abre', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await openDashboard(tester, db);

    final sessionId = containerOf(tester).read(activeSessionProvider)!.sessionId;
    // Deixa a sessão gravar algo antes de encerrar.
    await pumpFor(tester, const Duration(seconds: 2));

    // Cancelar no diálogo não encerra.
    await tester.tap(find.text('ENCERRAR SESSÃO'));
    await tester.pump();
    await tester.tap(find.text('Cancelar'));
    await tester.pump();
    expect(containerOf(tester).read(activeSessionProvider), isNotNull);

    await endSessionFromDashboard(tester);

    expect(containerOf(tester).read(activeSessionProvider), isNull);
    final session = await LocalSessionRepository(db).byId(sessionId);
    expect(session!.encerradaEm, isNotNull);

    // Nenhuma leitura entra depois do encerramento: o ciclo do agendador
    // que estava em andamento no `stop` é abandonado.
    final readings = LocalReadingRepository(db);
    final countAtEnd = (await readings.forSession(sessionId)).length;
    expect(countAtEnd, greaterThan(0));
    await pumpFor(tester, const Duration(seconds: 2));
    expect((await readings.forSession(sessionId)).length, countAtEnd);

    // Foi levado à aba Viagens, onde a sessão aparece.
    expect(visibleTab(tester), 2);
    expect(find.text('Nenhuma viagem gravada'), findsNothing);
    final tile = find.textContaining('→');
    expect(tile, findsOneWidget, reason: 'a viagem encerrada, com início → fim');

    await tester.tap(tile);
    await pumpFor(tester, const Duration(seconds: 1));
    expect(find.byType(TripDetailScreen), findsOneWidget);
    expect(find.text('Exportar CSV'), findsOneWidget);
    expect(find.text('Exportar JSON'), findsOneWidget);

    await tearDownApp(tester);
  });

  testWidgets('encerrar funciona com o adaptador caído no meio da viagem',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await openDashboard(tester, db);
    final sessionId = containerOf(tester).read(activeSessionProvider)!.sessionId;
    await pumpFor(tester, const Duration(seconds: 1));

    // Queda abrupta do Bluetooth: comandos novos falham e o que estava em
    // voo nunca responde (só volta pelo timeout do cliente).
    final connection =
        containerOf(tester).read(connectionControllerProvider) as ConnectionEstablished;
    final transport = connection.transport as MockTransport;
    transport.simulateDisconnect();
    await pumpFor(tester, const Duration(seconds: 2));

    await endSessionFromDashboard(tester);

    expect(containerOf(tester).read(activeSessionProvider), isNull);
    expect((await LocalSessionRepository(db).byId(sessionId))!.encerradaEm, isNotNull);
    expect(visibleTab(tester), 2);
    expect(find.textContaining('→'), findsOneWidget);

    await tearDownApp(tester);
  });

  testWidgets('sessão deixada aberta por uma execução anterior é encerrada '
      'ao abrir a próxima, no instante da última leitura, e aparece na lista',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    // Execução anterior: o app morreu no meio da coleta.
    final vehicle = await LocalVehicleRepository(db).create(
      vin: 'YV1MZ7B2XPB123456',
      apelido: 'Meu Volvo',
      modelo: 'V40 2019',
      ano: 2019,
      cilindradaL: 2.0,
      tipoCombustivel: FuelType.flex,
    );
    final inicio = DateTime(2026, 9, 30, 7, 40);
    final orphan = await LocalSessionRepository(db).start(
      vehicleId: vehicle.id!,
      iniciadaEm: inicio,
      protocolo: 'ISO 15765-4 (CAN 11/500)',
      adaptador: 'ELM327',
      origem: SessionOrigin.real,
    );
    final readings = LocalReadingRepository(db);
    for (var s = 0; s <= 600; s += 60) {
      await readings.record(
        sessionId: orphan.id!,
        ts: inicio.add(Duration(seconds: s)),
        pidKey: 'vehicle_speed',
        valor: 36,
        contexto: OperatingContext.urbano,
      );
    }

    await openDashboard(tester, db);

    final closed = (await LocalSessionRepository(db).byId(orphan.id!))!;
    expect(closed.encerradaEm, inicio.add(const Duration(minutes: 10)),
        reason: 'fim = última leitura, não a hora em que o app foi reaberto');
    expect(closed.distanciaKm, closeTo(6, 1e-9), reason: '36 km/h por 10 min');
    expect(containerOf(tester).read(activeSessionProvider)!.sessionId, isNot(orphan.id),
        reason: 'a sessão nova continua aberta');

    // Na aba Viagens, sem encerrar a sessão nova: a órfã já está lá.
    // A navegação inferior vem depois das abas na árvore; o título da
    // lista de viagens também diz "Viagens".
    await tester.tap(find.text('Viagens').last);
    await tester.pump();
    final tile = find.textContaining('07:40 → 07:50');
    expect(tile, findsOneWidget);
    await tester.tap(tile);
    await pumpFor(tester, const Duration(seconds: 1));
    expect(find.byType(TripDetailScreen), findsOneWidget);
    expect(find.text('Exportar CSV'), findsOneWidget);

    await containerOf(tester).read(activeSessionProvider.notifier).stop();
    await tearDownApp(tester);
  });
}
