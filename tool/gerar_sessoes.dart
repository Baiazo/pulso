// Gerador de sessões simuladas para o capítulo de Resultados do TCC.
//
// NÃO faz parte do aplicativo: vive em `tool/`, fora de `lib/`, e nada em
// `lib/` importa este arquivo. Ele consome o app como biblioteca.
//
// Uso:
//
//     flutter test tool/gerar_sessoes.dart
//     flutter test tool/gerar_sessoes.dart --dart-define=CONTEXTO=agrupamento
//     flutter test tool/gerar_sessoes.dart --dart-define=CONTEXTO=agrupamento_ect
//
// `CONTEXTO` escolhe o classificador de contexto operacional
// (`ContextStrategy`): a regra fixa do §12.2 (padrão, saída em
// `evidencias/sessoes/`) ou o agrupamento por veículo (saída em
// `evidencias/sessoes/<estratégia>/`). As sessões, o simulador e a ordem
// de tudo são os mesmos nas três execuções — só o contexto muda.
//
// Por que `flutter test` e não `dart run`: o pacote é um app Flutter e
// `lib/data/db/database.dart` importa `path_provider`, que arrasta
// `package:flutter/services.dart` e portanto `dart:ui`. A VM do Dart puro
// não resolve `dart:ui`, então `dart run` falha na compilação mesmo sem
// nenhuma tela envolvida. `flutter test` roda no host (flutter_tester),
// sem emulador e sem aparelho — continua headless, que é o requisito.
//
// ---------------------------------------------------------------------------
// Caminho exercitado
// ---------------------------------------------------------------------------
//
// Cada leitura percorre a MESMA pilha que percorreria com um adaptador de
// verdade no conector do carro:
//
//     MockVehicle (física)
//       → MockTransport._encodePidValue  (valor → bytes do PID, SAE J1979)
//       → resposta hexadecimal no "fio"  ("41 0C 0C 27", com eco e prompt)
//       → Elm327Client.sendCommand       (fila serial, timeout, §7.2)
//       → response_parser.parseResponse  (limpa eco/cabeçalho, agrupa frames)
//       → pid_decoder.decodePidValue     (bytes → unidade de engenharia)
//       → classifyContext (§12.2)
//       → AnalysisEngine (Welford, Z-score, debounce, EWMA)
//       → session_export_formatter (RF20)
//
// Isso importa por dois motivos. Primeiro, é a camada com mais risco de
// divergir num veículo real, e uma evidência que a pulasse não diria nada
// sobre ela. Segundo, o valor volta QUANTIZADO pela resolução do PID — a
// temperatura de arrefecimento tem 1 °C de passo, o nível de combustível
// ~0,39%, e é com esse valor, não com o valor contínuo do modelo, que a
// baseline e o Z-score trabalham num carro de verdade.
//
// Como consequência, este script não precisa (e não tem) nenhuma cópia do
// mapa `pid_key → grandeza física`: quem faz essa tradução é o próprio
// `MockTransport`, exatamente como no app.
//
// O tempo é sintético: `MockTransport` recebe um relógio injetado, e o
// script o avança de 1 s por amostra. Nada espera em tempo real, e a
// latência simulada do adaptador é zerada (`minLatencyMs`/`maxLatencyMs`),
// o que também elimina o único uso de `Random` do transporte — a execução é
// determinística.
//
// O que produz, para cada perfil do simulador:
//
//     evidencias/sessoes/<perfil>.csv    leituras da sessão de avaliação
//     evidencias/sessoes/<perfil>.json   sessão + baselines + anomalias
//
// ambos pelos MESMOS formatadores que o app usa no botão de exportar
// viagem (`lib/domain/export/session_export_formatter.dart`, RF20). Toda
// sessão é gravada com `SessionOrigin.simulado`.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movva/data/db/database.dart';
import 'package:movva/data/obd/elm327/elm327_client.dart';
import 'package:movva/data/obd/pids/pid_catalog.dart';
import 'package:movva/data/obd/pids/pid_definition.dart';
import 'package:movva/data/obd/pids/supported_pids.dart';
import 'package:movva/data/obd/transport/mock/mock_vehicle.dart';
import 'package:movva/data/obd/transport/mock_transport.dart';
import 'package:movva/data/repositories/anomaly_repository.dart';
import 'package:movva/data/repositories/baseline_repository.dart';
import 'package:movva/data/repositories/context_model_repository.dart';
import 'package:movva/data/repositories/reading_repository.dart';
import 'package:movva/data/repositories/session_repository.dart';
import 'package:movva/data/repositories/trend_watch_repository.dart';
import 'package:movva/data/repositories/vehicle_repository.dart';
import 'package:movva/domain/analysis/analysis_engine.dart';
import 'package:movva/domain/analysis/context_clustering.dart';
import 'package:movva/domain/analysis/context_model_service.dart';
import 'package:movva/domain/analysis/context_tracker.dart';
import 'package:movva/domain/analysis/zscore_detector.dart'
    show minSamplesForEvaluation;
import 'package:movva/domain/entities/enums.dart';
import 'package:movva/domain/export/session_export_formatter.dart';
import 'package:uuid/data.dart';
import 'package:uuid/rng.dart';
import 'package:uuid/uuid.dart';

// ---------------------------------------------------------------------------
// Parâmetros do experimento
// ---------------------------------------------------------------------------

/// Amostragem de 1 Hz: o instante da amostra `k` é `início + k segundos`, e
/// é para esse instante que o relógio do simulador é adiantado antes de
/// consultar os PIDs.
const Duration intervaloAmostragem = Duration(seconds: 1);

/// ~15 min a 1 Hz → ~900 amostras por PID na sessão exportada.
const int amostrasSessaoAvaliacao = 900;

const int amostrasSessaoAquecimento = 900;

/// Sessões que só constroem baseline, com o perfil de REFERÊNCIA (veja
/// [perfilDeReferencia]). Sem isso o Z-score nunca avalia nada: o §12.4
/// exige n ≥ 100 por `(pid, contexto)` antes de julgar, e um parâmetro que
/// varia devagar (a temperatura de arrefecimento é o caso) teria como
/// "normal" a própria curva de falha se a baseline fosse construída dentro
/// da mesma sessão que se quer avaliar.
///
/// São oito, e não duas ou três, por causa do contexto mais escasso do
/// conjunto: no perfil `urbano` o veículo só fica parado com o motor frio
/// em ~4% da sessão, então `parado_frio` acumula ~33 amostras por sessão.
/// Oito sessões levam esse pior caso a ~264 — bem acima do mínimo de 100.
/// Os contextos dominantes passam de 4.000.
const int sessoesDeAquecimento = 8;

/// Sessões com o perfil ALVO. A última é a exportada. São três porque
/// `AnalysisThresholds.trendSustainedSessions` = 3: o detector de
/// tendência (§12.5, `ewma_trend_detector`) só registra anomalia depois de
/// três sessões seguidas com a EWMA desviada.
const int sessoesDeAvaliacao = 3;

/// Perfis exigidos pelo capítulo de Resultados.
const List<MockProfile> perfisAvaliados = [
  MockProfile.normal,
  MockProfile.urbano,
  MockProfile.rodovia,
  MockProfile.superaquecimento,
];

/// Qual perfil constrói a baseline de cada cenário.
///
/// Para `superaquecimento` a referência é `normal`: a baseline representa
/// o histórico saudável do veículo, e a anomalia é o afastamento dela.
/// Os dois perfis compartilham a mesma física (motor ligado, veículo
/// parado) e diferem só no arrefecimento — que é exatamente a variável em
/// teste. Para os demais, cada perfil é sua própria referência: eles não
/// têm defeito injetado, então servem para mostrar que o detector fica
/// calado quando o veículo se comporta como aprendeu.
MockProfile perfilDeReferencia(MockProfile alvo) =>
    alvo == MockProfile.superaquecimento ? MockProfile.normal : alvo;

/// Instante base fixo — nada aqui usa `DateTime.now()`, para que rodar o
/// script duas vezes produza exatamente os mesmos arquivos.
///
/// Duas ressalvas sobre "exatamente": os instantes saem na hora LOCAL da
/// máquina, sem fuso (o drift devolve `DateTime` local e o formatador usa
/// `toIso8601String`), então outra máquina em outro fuso escreve outros
/// bytes; e `log_geracao.txt` traz tempos de execução medidos.
final DateTime instanteBase = DateTime.utc(2026, 3, 2, 8, 0, 0);

/// Classificador de contexto desta execução — `--dart-define=CONTEXTO=`.
final ContextStrategy estrategia = ContextStrategyInfo.fromJsonValue(
  const String.fromEnvironment('CONTEXTO', defaultValue: 'regra'),
);

final String diretorioSaida = estrategia == ContextStrategy.regra
    ? 'evidencias/sessoes'
    : 'evidencias/sessoes/${estrategia.jsonValue}';

/// Unidades dos PIDs derivados pelo motor de análise (§12.7) — espelha
/// `_derivedUnits` de `lib/presentation/export/trip_export.dart`, que é
/// privado num arquivo que depende de Riverpod e `path_provider`. É a
/// única coisa que este script ainda duplica do app, e são duas strings.
const Map<String, String> unidadesDerivadas = {
  'consumo_kml': 'km/l',
  'consumo_lh': 'L/h',
};

/// Gerador de UUID com semente fixa para cada repositório. O app gera UUID
/// v4 aleatório (§2.1) — e era por isso que o `.json` exportado mudava a
/// cada execução do gerador, mesmo com dados idênticos. Aqui a semente é
/// fixa: mesmos arquivos, byte a byte, na mesma versão do SDK
/// (`Random(semente)` não tem sequência garantida entre versões do Dart).
Uuid _uuidDeterministico(int semente) =>
    Uuid(goptions: GlobalOptions(MathRNG(seed: semente)));

String unidadeDe(String pidKey) {
  for (final def in pidCatalog) {
    if (def.key == pidKey) return def.unit;
  }
  return unidadesDerivadas[pidKey] ?? '';
}

// ---------------------------------------------------------------------------
// Execução
// ---------------------------------------------------------------------------

void main() {
  test(
    'gera as quatro sessões simuladas em $diretorioSaida',
    () async {
      Directory(diretorioSaida).createSync(recursive: true);

      final cronometro = Stopwatch()..start();
      for (final perfil in perfisAvaliados) {
        await _gerarPerfil(perfil);
      }
      cronometro.stop();
      // ignore: avoid_print
      print('\nConcluído em ${cronometro.elapsed.inSeconds}s.');
    },
    timeout: const Timeout(Duration(minutes: 180)),
  );
}

Future<void> _gerarPerfil(MockProfile alvo) async {
  final nome = alvo.name;
  final referencia = perfilDeReferencia(alvo);

  // Um banco em memória por perfil: as baselines de um cenário não podem
  // vazar para o outro.
  final db = AppDatabase(NativeDatabase.memory());
  final leiturasRepo = LocalReadingRepository(db, uuid: _uuidDeterministico(1));
  final baselinesRepo = LocalBaselineRepository(db, uuid: _uuidDeterministico(2));
  final anomaliasRepo = LocalAnomalyRepository(db, uuid: _uuidDeterministico(3));
  final tendenciasRepo = LocalTrendWatchRepository(db, uuid: _uuidDeterministico(4));
  final sessoesRepo = LocalSessionRepository(db, uuid: _uuidDeterministico(5));

  final motor = AnalysisEngine(
    baselineRepository: baselinesRepo,
    anomalyRepository: anomaliasRepo,
    readingRepository: leiturasRepo,
    trendWatchRepository: tendenciasRepo,
  );

  // Na regra, o serviço nunca treina nada e o rastreador de cada sessão é
  // a regra do §12.2 — o mesmo caminho de código nas três execuções.
  final contextos = ContextModelService(
    strategy: estrategia,
    models: LocalContextModelRepository(db, uuid: _uuidDeterministico(6)),
    sessions: sessoesRepo,
    readings: leiturasRepo,
    anomalies: anomaliasRepo,
    engine: motor,
  );
  ContextActivation? ativacao;
  int? sessaoAtivacao;
  final porSessao = <Map<String, dynamic>>[];

  final veiculo = await LocalVehicleRepository(db, uuid: _uuidDeterministico(7)).create(
    vin: mockVin,
    apelido: 'Veículo simulado ($nome)',
    modelo: 'MockVehicle §13',
    ano: 2019,
    cilindradaL: 2.0,
    tipoCombustivel: FuelType.flex,
  );

  // ignore: avoid_print
  print(
    '\n=== perfil $nome (referência: ${referencia.name}) · '
    'contexto: ${estrategia.jsonValue} ===',
  );

  // Oito sessões de aquecimento com a referência, depois três com o alvo.
  final plano = [
    for (var i = 0; i < sessoesDeAquecimento; i++)
      ('aquecimento ${i + 1}/$sessoesDeAquecimento', referencia),
    for (var i = 0; i < sessoesDeAvaliacao; i++)
      ('avaliação ${i + 1}/$sessoesDeAvaliacao', alvo),
  ];

  late _ResultadoSessao exportada;
  for (var indiceSessao = 0; indiceSessao < plano.length; indiceSessao++) {
    final (rotulo, perfil) = plano[indiceSessao];
    final resultado = await _rodarSessao(
      rotulo: rotulo,
      perfil: perfil,
      amostras: indiceSessao < sessoesDeAquecimento
          ? amostrasSessaoAquecimento
          : amostrasSessaoAvaliacao,
      indiceSessao: indiceSessao,
      vehicleId: veiculo.id!,
      vehicleRepo: LocalVehicleRepository(db),
      sessoesRepo: sessoesRepo,
      leiturasRepo: leiturasRepo,
      anomaliasRepo: anomaliasRepo,
      motor: motor,
      tracker: await contextos.trackerFor(veiculo.id!),
    );
    exportada = resultado;
    porSessao.add(resultado.toJson());

    // Partida a frio → treino → migração (ContextModelService). Na regra,
    // não faz nada. O instante é o fim sintético da sessão, não o relógio.
    final a = await contextos.afterSession(
      vehicleId: veiculo.id!,
      agora: resultado.encerradaEm,
    );
    if (a != null) {
      ativacao = a;
      if (a.model != null) sessaoAtivacao = resultado.sessionId;
      _logAtivacao(a, resultado.sessionId);
    }
  }
  final sessaoExportada = exportada.sessionId;

  // --- exportação, pelos formatadores do app (RF20) ---------------------
  final sessao = (await sessoesRepo.byId(sessaoExportada))!;
  final leituras = await leiturasRepo.forSession(sessao.id!);
  final baselines = await baselinesRepo.forVehicle(veiculo.id!);
  final anomalias = await anomaliasRepo.forSession(sessao.id!);

  final csv = buildReadingsCsv(readings: leituras, unitFor: unidadeDe);
  File('$diretorioSaida/$nome.csv').writeAsStringSync(csv);

  final json = buildSessionExportJson(
    session: sessao,
    baselines: baselines,
    anomalies: anomalias,
  );
  File('$diretorioSaida/$nome.json')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(json));

  // ignore: avoid_print
  print(
    '  exportado: $nome.csv (${leituras.length} leituras) · '
    '$nome.json (${baselines.length} baselines, ${anomalias.length} anomalias) · '
    'origem=${sessao.origem.jsonValue}',
  );

  if (estrategia != ContextStrategy.regra) {
    final modelo = ativacao?.model;
    final relatorio = {
      'estrategia': estrategia.jsonValue,
      'sessoes_para_treino': sessoesParaTreino,
      'sessao_ativacao': sessaoAtivacao,
      'ativacao': ativacao == null
          ? null
          : {
              'sessoes_usadas': ativacao.sessoesUsadas,
              'ciclos_excluidos': ativacao.ciclosExcluidos,
              'leituras_migradas': ativacao.leiturasMigradas,
              'baselines_migradas': ativacao.baselinesMigradas,
            },
      'modelo': modelo?.toJson(),
      'centroides_fisicos': modelo == null
          ? null
          : [for (var c = 0; c < modelo.k; c++) modelo.centroidFisico(c)],
      'sessao_exportada': sessaoExportada,
      'por_sessao': porSessao,
    };
    File('$diretorioSaida/$nome.modelo.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(relatorio));
  }

  final abaixoDoMinimo =
      baselines.where((b) => b.n < minSamplesForEvaluation).toList();
  if (abaixoDoMinimo.isNotEmpty) {
    // ignore: avoid_print
    print(
      '  AVISO: ${abaixoDoMinimo.length} baseline(s) abaixo de '
      'minSamplesForEvaluation ($minSamplesForEvaluation), nunca avaliadas: '
      '${abaixoDoMinimo.map((b) => '${b.pidKey}@${b.contexto.jsonValue}=${b.n}').join(', ')}',
    );
  }

  await db.close();
}

/// Resumo de uma sessão rodada, para o log e para `<perfil>.modelo.json`.
class _ResultadoSessao {
  const _ResultadoSessao({
    required this.sessionId,
    required this.perfil,
    required this.encerradaEm,
    required this.leiturasEmGrupo,
    required this.fallbackNovidade,
    required this.fallbackSemDados,
  });

  final int sessionId;
  final MockProfile perfil;
  final DateTime encerradaEm;
  final int leiturasEmGrupo;
  final int fallbackNovidade;
  final int fallbackSemDados;

  Map<String, dynamic> toJson() => {
        'sessao': sessionId,
        'perfil': perfil.name,
        'leituras_em_grupo': leiturasEmGrupo,
        'fallback_novidade': fallbackNovidade,
        'fallback_sem_dados': fallbackSemDados,
      };
}

void _logAtivacao(ContextActivation a, int sessao) {
  final m = a.model;
  if (m == null) {
    // ignore: avoid_print
    print(
      '  AGRUPAMENTO: treino após a sessão $sessao não achou k viável '
      '(${a.sessoesUsadas} sessões) — continua na regra',
    );
    return;
  }
  String fmt(List<double> v) => v.map((x) => x.toStringAsFixed(1)).join('/');
  String candidato(CandidatoK c) => c.viavel
      ? 'k=${c.k}:${c.silhueta!.toStringAsFixed(3)}'
      : 'k=${c.k}:inviável(${(c.menorParticipacao * 100).toStringAsFixed(1)}%)';
  // ignore: avoid_print
  print(
    '  AGRUPAMENTO ativado após a sessão $sessao: k=${m.k}, '
    'silhueta=${m.silhueta.toStringAsFixed(3)}, ${m.pontosTreino} pontos de '
    '${a.sessoesUsadas} sessões (${a.ciclosExcluidos} ciclos excluídos) · '
    'candidatos: ${m.candidatos.map(candidato).join(' ')}\n'
    '    participação: ${m.participacao.map((p) => '${(p * 100).toStringAsFixed(1)}%').join(' ')}\n'
    '    centróides (${m.features.map((f) => f.pidKey).join('/')}): '
    '${[for (var c = 0; c < m.k; c++) 'g${m.versao}_$c=${fmt(m.centroidFisico(c))}'].join(' ')}\n'
    '    migração: ${a.leiturasMigradas} leituras reprocessadas, '
    '${a.baselinesMigradas} baselines de grupo criadas',
  );
}

Future<_ResultadoSessao> _rodarSessao({
  required String rotulo,
  required MockProfile perfil,
  required int amostras,
  required int indiceSessao,
  required int vehicleId,
  required VehicleRepository vehicleRepo,
  required SessionRepository sessoesRepo,
  required ReadingRepository leiturasRepo,
  required AnomalyRepository anomaliasRepo,
  required AnalysisEngine motor,
  required ContextTracker tracker,
}) async {
  // Cada sessão começa num dia diferente, com o motor frio (t = 0) — é uma
  // partida nova, não a continuação da anterior.
  final inicio = instanteBase.add(Duration(days: indiceSessao));

  // Relógio sintético: a closure devolve `agora`, e o laço de amostragem
  // adianta `agora` de 1 s por vez. É de onde `MockTransport` deriva o
  // instante `t` do modelo físico, então o veículo "envelhece" na
  // velocidade que este script mandar, sem esperar em tempo real.
  var agora = inicio;
  final transporte = MockTransport(
    profile: perfil,
    clock: () => agora,
    // Sem latência: além de não gastar tempo de relógio, zera o único uso
    // de `Random` do transporte, deixando a execução determinística.
    minLatencyMs: 0,
    maxLatencyMs: 0,
  );

  final conexao = await transporte.connect();
  if (conexao.isErr) {
    throw StateError('MockTransport não conectou no perfil ${perfil.name}');
  }
  final client = Elm327Client(transporte);

  // §7.1 — mesma sequência ATZ/ATE0/ATL0/ATS0/ATH0/ATSP6/0100/ATDP/ATAT1
  // que a tela de conexão dispara.
  final handshake = await client.handshake();
  final protocolo = handshake.valueOrNull ?? 'Protocolo desconhecido';

  // RF03 — descobre os PIDs suportados pelos bitmaps 0100/0120/0140/0160 e
  // restringe o catálogo, como `ActiveSessionController.startFor` faz.
  final descoberta = await discoverSupportedPids(client);
  final suportados = descoberta.valueOrNull ?? const <int>{};
  await vehicleRepo.updateSupportedPids(vehicleId, suportados.toList());
  final catalogo = filterSupportedCatalog(suportados);

  final sessao = await sessoesRepo.start(
    vehicleId: vehicleId,
    iniciadaEm: inicio,
    protocolo: protocolo,
    adaptador: 'MockTransport/${perfil.name} (simulador §13)',
    origem: SessionOrigin.simulado, // RF21 — nenhuma sessão aqui é real
  );

  // Mesmo estado que `SamplingScheduler` mantém (item 8): o contexto de
  // cada leitura sai dos últimos valores JÁ LIDOS das entradas do contexto
  // (`tracker`), não de uma consulta ao modelo por fora.
  final byKey = {for (final d in catalogo) d.key: d};
  final entradas = [
    for (final key in tracker.inputPids) ?byKey[key],
  ];
  final ordemLeitura = [
    ...entradas,
    ...catalogo.where((d) => !entradas.contains(d)),
  ];

  final porContexto = <OperatingContext, int>{};
  final falhasPorPid = <String, int>{};
  var distanciaKm = 0.0;
  var litros = 0.0;

  final cronometro = Stopwatch()..start();

  for (var k = 0; k < amostras; k++) {
    agora = inicio.add(intervaloAmostragem * k);
    final ts = agora;

    // Mesmas duas etapas do `SamplingScheduler`: as entradas do contexto
    // (§12.2) são lidas antes dos demais PIDs, e nenhuma leitura da
    // amostra é classificada antes de todas elas serem conhecidas — senão
    // a primeira amostra de cada sessão sairia com os valores iniciais
    // inventados (0 km/h, 90 °C).
    final lidos = <(PidDefinition, double)>[];
    for (final def in ordemLeitura) {
      final resultado = await client.readPid(def);
      final valor = resultado.valueOrNull;
      if (valor == null) {
        // Num veículo real isto seria NO DATA/timeout e o ciclo seguiria
        // (é o que o agendador faz). Aqui não deveria acontecer nunca:
        // se acontecer, é divergência entre o codificador do simulador e
        // o decodificador do app, e o número aparece no resumo da sessão.
        falhasPorPid.update(def.key, (n) => n + 1, ifAbsent: () => 1);
        continue;
      }
      if (entradas.contains(def)) tracker.observe(def.key, valor, ts);
      lidos.add((def, valor));
    }

    OperatingContext? contextoDaAmostra;
    for (final (def, valor) in lidos) {
      // §12.2 — o contexto é o do instante da leitura.
      final contexto = tracker.classify(ts);
      contextoDaAmostra ??= contexto;

      final leitura = await leiturasRepo.record(
        sessionId: sessao.id!,
        ts: ts,
        pidKey: def.key,
        valor: valor,
        contexto: contexto,
      );
      await motor.processReading(
        vehicleId: vehicleId,
        sessionId: sessao.id!,
        reading: leitura,
      );

      // Integra a viagem a partir dos MESMOS valores decodificados que
      // foram persistidos, não do modelo contínuo.
      final passoH = intervaloAmostragem.inMilliseconds / 3600000.0;
      if (def.key == 'vehicle_speed') distanciaKm += valor * passoH;
      if (def.key == 'fuel_rate') litros += valor * passoH;
    }

    // Contexto representativo do instante, só para o resumo de console.
    if (contextoDaAmostra != null) {
      porContexto.update(contextoDaAmostra, (n) => n + 1, ifAbsent: () => 1);
    }
  }

  // §12.5 — fecha a sessão: EWMA da sessão contra a baseline, e streak de
  // sessões desviadas.
  await motor.finalizeSession(vehicleId: vehicleId, sessionId: sessao.id!);

  final duracaoS =
      (amostras * intervaloAmostragem.inMilliseconds / 1000).round();
  await sessoesRepo.end(
    sessao.id!,
    encerradaEm: inicio.add(intervaloAmostragem * amostras),
    distanciaKm: distanciaKm,
    duracaoS: duracaoS,
    // §12.6: km/L é indefinido com o veículo parado. Nos perfis em que a
    // velocidade é sempre zero a distância também é, e `0 / litros` daria
    // um `0.0` que se lê como "zero de eficiência" em vez de "não se
    // aplica" — por isso `null`, como o app faz.
    consumoMedioKml:
        (litros <= 0 || distanciaKm <= 0) ? null : distanciaKm / litros,
  );

  cronometro.stop();
  await transporte.dispose();

  final leituras = await leiturasRepo.forSession(sessao.id!);
  final anomalias = await anomaliasRepo.forSession(sessao.id!);
  final contextos =
      porContexto.entries.map((e) => '${e.key.jsonValue}=${e.value}').join(' ');
  final agrupamento = tracker.model == null
      ? ''
      : ' · leituras em grupo ${tracker.leiturasEmGrupo}, na regra por '
          'novidade ${tracker.fallbackNovidade}, por falta de dado '
          '${tracker.fallbackSemDados}';
  final falhas = falhasPorPid.isEmpty
      ? ''
      : ' · FALHAS DE LEITURA: ${falhasPorPid.entries.map((e) => '${e.key}×${e.value}').join(', ')}';

  // ignore: avoid_print
  print(
    '  $rotulo [${perfil.name}] sessão ${sessao.id} · '
    '${catalogo.length} PIDs suportados · ${leituras.length} leituras · '
    '${anomalias.length} anomalias · contextos: $contextos · '
    '${cronometro.elapsed.inSeconds}s$falhas$agrupamento',
  );

  return _ResultadoSessao(
    sessionId: sessao.id!,
    perfil: perfil,
    encerradaEm: inicio.add(intervaloAmostragem * amostras),
    leiturasEmGrupo: tracker.leiturasEmGrupo,
    fallbackNovidade: tracker.fallbackNovidade,
    fallbackSemDados: tracker.fallbackSemDados,
  );
}
