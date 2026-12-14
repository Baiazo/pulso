// Mede o RNF06 — "uma sessão de 1 h a 2 Hz não deve ocupar mais que ~50 MB".
//
// NÃO faz parte do aplicativo: vive em `tool/`, fora de `lib/`.
//
// Uso:
//
//     flutter test tool/medir_rnf06.dart
//
// (Mesmo motivo de `gerar_sessoes.dart` para não ser `dart run`: o pacote é
// um app Flutter e `database.dart` arrasta `dart:ui` via `path_provider`.)
//
// O que faz: roda sessões inteiras de 1 h de tempo simulado contra um
// SQLite EM DISCO — não em memória —, fecha o banco e mede o arquivo. É
// medição, não estimativa: as linhas são gravadas pelos repositórios reais
// (`LocalReadingRepository` etc.), passam pelo `AnalysisEngine`, e portanto
// carregam o mesmo custo de UUID, índice composto e linhas de baseline e
// anomalia que teriam no aparelho.
//
// Três cenários, porque "1 h a 2 Hz" admite mais de uma leitura:
//
//   A · literal do RNF06 — TODOS os PIDs suportados a 2 Hz por 1 h.
//   B · regime real do app — o rodízio por prioridade do §10 (ciclo de
//       200 ms: alta todo ciclo, média a cada 5, baixa a cada 30), que é o
//       que `SamplingScheduler` de fato faz.
//   C · regime real com o modo de validação ligado (RF22), que grava um
//       `raw_frame` por consulta — a tabela mais verbosa do esquema.
//
// Escreve `evidencias/rnf06.md`.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movva/data/db/database.dart';
import 'package:movva/data/obd/elm327/elm327_client.dart';
import 'package:movva/data/obd/pids/pid_definition.dart';
import 'package:movva/data/obd/pids/supported_pids.dart';
import 'package:movva/data/obd/transport/mock/mock_vehicle.dart';
import 'package:movva/data/obd/transport/mock_transport.dart';
import 'package:movva/data/repositories/anomaly_repository.dart';
import 'package:movva/data/repositories/baseline_repository.dart';
import 'package:movva/data/repositories/raw_frame_repository.dart';
import 'package:movva/data/repositories/reading_repository.dart';
import 'package:movva/data/repositories/session_repository.dart';
import 'package:movva/data/repositories/trend_watch_repository.dart';
import 'package:movva/data/repositories/vehicle_repository.dart';
import 'package:movva/domain/analysis/analysis_engine.dart';
import 'package:movva/domain/analysis/context_classifier.dart';
import 'package:movva/domain/entities/enums.dart';

/// A meta do RNF06.
const int metaBytes = 50 * 1024 * 1024;

const Duration duracaoSessao = Duration(hours: 1);

/// Cenário A: 2 Hz literais.
const Duration passoDoisHz = Duration(milliseconds: 500);

/// Cenário B/C: o ciclo do `SamplingScheduler` (§10).
const Duration cicloAgendador = Duration(milliseconds: 200);

/// Perfil do simulador. `urbano` é o pior caso de volume entre os quatro:
/// o veículo se move, então o motor de análise deriva `consumo_kml` além de
/// `consumo_lh` (§12.7) — duas linhas extras por leitura de `fuel_rate`, em
/// vez de uma.
const MockProfile perfil = MockProfile.urbano;

final DateTime instanteBase = DateTime.utc(2026, 3, 2, 8, 0, 0);

const String saida = 'evidencias/rnf06.md';
const String dirTrabalho = 'build/rnf06';

class Medicao {
  Medicao({
    required this.rotulo,
    required this.descricao,
    required this.leituras,
    required this.baselines,
    required this.anomalias,
    required this.quadrosBrutos,
    required this.bytesPrincipal,
    required this.bytesSidecar,
    required this.sidecars,
    required this.bytesAposVacuum,
    required this.segundos,
  });

  final String rotulo;
  final String descricao;
  final int leituras;
  final int baselines;
  final int anomalias;
  final int quadrosBrutos;
  final int bytesPrincipal;
  final int bytesSidecar;
  final List<String> sidecars;
  final int bytesAposVacuum;
  final int segundos;

  int get bytesTotal => bytesPrincipal + bytesSidecar;
  int get linhasTotal => leituras + baselines + anomalias + quadrosBrutos;
  double get mb => bytesTotal / (1024 * 1024);
  double get mbVacuum => bytesAposVacuum / (1024 * 1024);
  double get bytesPorLeitura => leituras == 0 ? 0 : bytesTotal / leituras;
  double get fracaoDaMeta => bytesTotal / metaBytes;
}

void main() {
  test(
    'mede o footprint de 1 h de coleta (RNF06)',
    () async {
      Directory(dirTrabalho).createSync(recursive: true);
      Directory('evidencias').createSync(recursive: true);

      final medicoes = <Medicao>[
        await _medir(
          rotulo: 'A · 2 Hz em todos os PIDs',
          descricao:
              'Leitura literal do RNF06: todos os PIDs suportados amostrados '
              'a 2 Hz durante 1 h.',
          arquivo: '$dirTrabalho/cenario_a.sqlite',
          passo: passoDoisHz,
          usarRodizio: false,
          modoValidacao: false,
        ),
        await _medir(
          rotulo: 'B · regime real do app (§10)',
          descricao:
              'O que o `SamplingScheduler` de fato faz: ciclo de 200 ms, PIDs '
              'de prioridade alta a cada ciclo, média a cada 5, baixa a cada 30.',
          arquivo: '$dirTrabalho/cenario_b.sqlite',
          passo: cicloAgendador,
          usarRodizio: true,
          modoValidacao: false,
        ),
        await _medir(
          rotulo: 'C · regime real + modo de validação',
          descricao:
              'Igual ao B, com o modo de validação (RF22) ligado a sessão '
              'inteira: um `raw_frame` gravado por consulta.',
          arquivo: '$dirTrabalho/cenario_c.sqlite',
          passo: cicloAgendador,
          usarRodizio: true,
          modoValidacao: true,
        ),
      ];

      // Guarda os números medidos: assim dá para reescrever o texto do
      // relatório sem repetir as três sessões de 1 h.
      File('$dirTrabalho/medicoes.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert([
          for (final m in medicoes)
            {
              'rotulo': m.rotulo,
              'leituras': m.leituras,
              'baselines': m.baselines,
              'anomalias': m.anomalias,
              'quadros_brutos': m.quadrosBrutos,
              'bytes_principal': m.bytesPrincipal,
              'bytes_sidecar': m.bytesSidecar,
              'bytes_apos_vacuum': m.bytesAposVacuum,
              'segundos': m.segundos,
            },
        ]),
      );
      _escreverRelatorio(medicoes);
      // ignore: avoid_print
      print('\nEscrito: $saida');
    },
    timeout: const Timeout(Duration(minutes: 180)),
  );
}

Future<Medicao> _medir({
  required String rotulo,
  required String descricao,
  required String arquivo,
  required Duration passo,
  required bool usarRodizio,
  required bool modoValidacao,
}) async {
  final f = File(arquivo);
  for (final sufixo in ['', '-wal', '-shm', '-journal']) {
    final antigo = File('$arquivo$sufixo');
    if (antigo.existsSync()) antigo.deleteSync();
  }

  final db = AppDatabase(NativeDatabase(f));

  // Só durabilidade, nunca layout. Com os pragmas padrão do SQLite (que é o
  // que o app usa em produção — `database.dart` não mexe em nenhum deles), o
  // motor de análise faz um punhado de transações implícitas por leitura, e
  // cada uma custa um fsync mais a criação e remoção do arquivo de journal:
  // 1 h de coleta levaria mais de uma hora de relógio para ser medida.
  //
  // `synchronous = OFF` e `journal_mode = MEMORY` eliminam o fsync e o
  // journal em disco. Nenhum dos dois muda quais páginas são escritas no
  // arquivo principal, que é a única coisa que esta medição observa — muda
  // só o que acontece se faltar energia no meio. O número de bytes é o
  // mesmo; o tempo de execução cai de horas para minutos.
  await db.customStatement('PRAGMA synchronous = OFF');
  await db.customStatement('PRAGMA journal_mode = MEMORY');

  final leiturasRepo = LocalReadingRepository(db);
  final baselinesRepo = LocalBaselineRepository(db);
  final anomaliasRepo = LocalAnomalyRepository(db);
  final quadrosRepo = LocalRawFrameRepository(db);
  final sessoesRepo = LocalSessionRepository(db);

  final motor = AnalysisEngine(
    baselineRepository: baselinesRepo,
    anomalyRepository: anomaliasRepo,
    readingRepository: leiturasRepo,
    trendWatchRepository: LocalTrendWatchRepository(db),
  );

  final veiculo = await LocalVehicleRepository(db).create(
    vin: mockVin,
    apelido: 'Veículo simulado (RNF06)',
    modelo: 'MockVehicle §13',
    ano: 2019,
    cilindradaL: 2.0,
    tipoCombustivel: FuelType.flex,
  );

  var agora = instanteBase;
  final transporte = MockTransport(
    profile: perfil,
    clock: () => agora,
    minLatencyMs: 0,
    maxLatencyMs: 0,
  );
  await transporte.connect();
  final client = Elm327Client(transporte);
  await client.handshake();

  // Buffer dos quadros brutos: `onRawFrame` é síncrono, e o app faz
  // `unawaited(record(...))`. Aqui os pares são acumulados e gravados logo
  // depois de cada consulta — o mesmo número de linhas, com escrita
  // determinística em vez de disparada e esquecida.
  final pendentes = <(String, String)>[];
  if (modoValidacao) {
    await client.setHeadersEnabled(true);
    client.onRawFrame = (comando, resposta) => pendentes.add((comando, resposta));
  }

  final descoberta = await discoverSupportedPids(client);
  final catalogo = filterSupportedCatalog(descoberta.valueOrNull ?? const {});

  final sessao = await sessoesRepo.start(
    vehicleId: veiculo.id!,
    iniciadaEm: instanteBase,
    protocolo: 'ISO 15765-4 (CAN 11/500)',
    adaptador: 'MockTransport/${perfil.name} (simulador §13)',
    origem: SessionOrigin.simulado,
  );

  var ultimaVelocidade = 0.0;
  var ultimoArrefecimento = 90.0;

  final passos = duracaoSessao.inMilliseconds ~/ passo.inMilliseconds;
  final cronometro = Stopwatch()..start();

  for (var ciclo = 0; ciclo < passos; ciclo++) {
    agora = instanteBase.add(passo * ciclo);
    final devidos = usarRodizio ? _devidosNoCiclo(catalogo, ciclo) : catalogo;

    for (final def in devidos) {
      final resultado = await client.readPid(def);

      if (modoValidacao) {
        for (final (comando, resposta) in pendentes) {
          await quadrosRepo.record(
            sessionId: sessao.id!,
            ts: agora,
            comando: comando,
            respostaBruta: resposta,
          );
        }
        pendentes.clear();
      }

      final valor = resultado.valueOrNull;
      if (valor == null) continue;

      if (def.key == 'vehicle_speed') ultimaVelocidade = valor;
      if (def.key == 'coolant_temp') ultimoArrefecimento = valor;

      final leitura = await leiturasRepo.record(
        sessionId: sessao.id!,
        ts: agora,
        pidKey: def.key,
        valor: valor,
        contexto: classifyContext(
          speedKmh: ultimaVelocidade,
          coolantTempC: ultimoArrefecimento,
        ),
      );
      await motor.processReading(
        vehicleId: veiculo.id!,
        sessionId: sessao.id!,
        reading: leitura,
      );
    }
  }

  await motor.finalizeSession(vehicleId: veiculo.id!, sessionId: sessao.id!);
  await sessoesRepo.end(
    sessao.id!,
    encerradaEm: instanteBase.add(duracaoSessao),
    duracaoS: duracaoSessao.inSeconds,
  );
  cronometro.stop();

  final leituras = await _contar(db, 'readings');
  final baselines = await _contar(db, 'baselines');
  final anomalias = await _contar(db, 'anomalies');
  final quadros = await _contar(db, 'raw_frames');

  await transporte.dispose();
  await db.close();

  // Depois de fechar: o sqlite3 faz o checkpoint e remove o WAL, mas
  // medimos os sidecars mesmo assim, porque se sobrar algum ele conta como
  // espaço ocupado no aparelho.
  final sidecars = <String>[];
  var bytesSidecar = 0;
  for (final sufixo in ['-wal', '-shm', '-journal']) {
    final lateral = File('$arquivo$sufixo');
    if (lateral.existsSync()) {
      sidecars.add(sufixo);
      bytesSidecar += lateral.lengthSync();
    }
  }
  final bytesPrincipal = f.lengthSync();

  // Segunda medida, depois de VACUUM: é o piso do que o dado ocupa, sem a
  // fragmentação que o SQLite deixa. O número honesto para "quanto ocupa no
  // aparelho" é o de cima; este serve de referência.
  final db2 = AppDatabase(NativeDatabase(f));
  await db2.customStatement('VACUUM');
  await db2.close();
  final bytesVacuum = f.lengthSync();

  final m = Medicao(
    rotulo: rotulo,
    descricao: descricao,
    leituras: leituras,
    baselines: baselines,
    anomalias: anomalias,
    quadrosBrutos: quadros,
    bytesPrincipal: bytesPrincipal,
    bytesSidecar: bytesSidecar,
    sidecars: sidecars,
    bytesAposVacuum: bytesVacuum,
    segundos: cronometro.elapsed.inSeconds,
  );

  // ignore: avoid_print
  print(
    '  $rotulo · ${m.leituras} leituras · ${m.quadrosBrutos} quadros · '
    '${m.mb.toStringAsFixed(2)} MB '
    '(${(m.fracaoDaMeta * 100).toStringAsFixed(1)}% da meta) · ${m.segundos}s',
  );
  return m;
}

/// Espelha `SamplingScheduler._duePidsForCycle` (§10), que é privado.
List<PidDefinition> _devidosNoCiclo(List<PidDefinition> catalogo, int ciclo) {
  final devidos = <PidDefinition>[];
  for (final def in catalogo) {
    switch (def.priority) {
      case SamplingPriority.alta:
        devidos.add(def);
      case SamplingPriority.media:
        if (ciclo % 5 == 0) devidos.add(def);
      case SamplingPriority.baixa:
        if (ciclo % 30 == 0) devidos.add(def);
      case SamplingPriority.sobDemanda:
        break;
    }
  }
  return devidos;
}

Future<int> _contar(AppDatabase db, String tabela) async {
  final linha =
      await db.customSelect('SELECT COUNT(*) AS n FROM $tabela').getSingle();
  return linha.read<int>('n');
}

String _mb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';

void _escreverRelatorio(List<Medicao> medicoes) {
  final b = StringBuffer();
  final a = medicoes.first;

  b.writeln('# RNF06 — footprint de uma sessão de 1 h');
  b.writeln();
  b.writeln(
    '> **Requisito:** "uma sessão de 1 h a 2 Hz não deve ocupar mais que '
    '~50 MB".',
  );
  b.writeln('>');
  b.writeln(
    '> **Medido: ${_mb(a.bytesTotal)}** no cenário literal do requisito, '
    '${(a.fracaoDaMeta * 100).toStringAsFixed(1)}% da meta — '
    '${a.bytesTotal <= metaBytes ? 'atende, com margem de '
        '${(1 / a.fracaoDaMeta).toStringAsFixed(1)}× dentro da janela de 1 h '
        'que o requisito define' : '**NÃO atende**'}.',
  );
  b.writeln('>');
  b.writeln(
    '> **Dados simulados.** A sessão é do simulador `MockVehicle` (§13), não '
    'de um veículo real. O que está sendo medido, porém, é o esquema do banco '
    'e o volume de linhas — e esses não mudam com a origem do dado.',
  );
  b.writeln();

  b.writeln('## Como foi medido');
  b.writeln();
  b.writeln(
    'Por `tool/medir_rnf06.dart`, com `flutter test tool/medir_rnf06.dart`. '
    'Não é estimativa por regra de três: cada cenário abre um arquivo SQLite '
    'em disco (`NativeDatabase(File(...))`, não `NativeDatabase.memory()`), '
    'roda 1 h de tempo simulado, fecha o banco e mede o arquivo com '
    '`File.lengthSync()`.',
  );
  b.writeln();
  b.writeln('As linhas passam pelo caminho real e completo:');
  b.writeln();
  b.writeln(
    '- as leituras são consultadas via `Elm327Client.readPid` sobre '
    '`MockTransport`, com relógio injetado e latência zerada — mesma pilha de '
    'codificação, parsing e decodificação de `gerar_sessoes.dart`;',
  );
  b.writeln(
    '- os únicos ajustes em relação à configuração de produção são '
    '`PRAGMA synchronous = OFF` e `PRAGMA journal_mode = MEMORY`, que tiram o '
    '`fsync` e o journal em disco do caminho de escrita. Eles mudam o que '
    'acontece se faltar energia no meio da coleta, **não** quais páginas vão '
    'parar no arquivo — e é só o arquivo que está sendo medido. Sem eles a '
    'medição levaria mais de uma hora de relógio para simular uma hora de '
    'coleta, porque o motor de análise abre várias transações implícitas por '
    'leitura;',
  );
  b.writeln(
    '- são gravadas por `LocalReadingRepository.record`, com o UUID e o '
    'índice composto `(session_id, pid_key, ts)` do §11;',
  );
  b.writeln(
    '- passam pelo `AnalysisEngine`, então as linhas de `baselines` e '
    '`anomalies` que ele cria também entram na conta, assim como as leituras '
    'derivadas `consumo_lh`/`consumo_kml` (§12.7).',
  );
  b.writeln();
  b.writeln(
    'O perfil é `${perfil.name}` — o pior caso de volume entre os quatro, '
    'porque o veículo se move e portanto o motor deriva `consumo_kml` além de '
    '`consumo_lh`, duas linhas extras por leitura de `fuel_rate` em vez de uma.',
  );
  b.writeln();

  b.writeln('## Resultado');
  b.writeln();
  b.writeln(
    '| cenário | leituras | quadros brutos | baselines | anomalias | '
    'arquivo | após `VACUUM` | bytes/leitura | % da meta |',
  );
  b.writeln('|---|--:|--:|--:|--:|--:|--:|--:|--:|');
  for (final m in medicoes) {
    b.writeln(
      '| ${m.rotulo} | ${m.leituras} | ${m.quadrosBrutos} | ${m.baselines} | '
      '${m.anomalias} | **${_mb(m.bytesTotal)}** | ${_mb(m.bytesAposVacuum)} | '
      '${m.bytesPorLeitura.toStringAsFixed(0)} | '
      '${(m.fracaoDaMeta * 100).toStringAsFixed(1)}% |',
    );
  }
  b.writeln();
  for (final m in medicoes) {
    b.writeln('**${m.rotulo}** — ${m.descricao}');
    b.writeln();
    b.writeln(
      '- ${m.linhasTotal} linhas no total, ${_mb(m.bytesTotal)} em disco'
      '${m.sidecars.isEmpty ? ' (nenhum arquivo lateral sobrou depois de '
          'fechar o banco)' : ' — inclui ${m.sidecars.join(', ')}'}.',
    );
    b.writeln('- Tempo de execução: ${m.segundos}s de relógio para 1 h simulada.');
    b.writeln();
  }

  b.writeln('## Leitura do resultado');
  b.writeln();
  final bMed = medicoes[1];
  final cMed = medicoes[2];
  b.writeln(
    '**O requisito é atendido.** No cenário literal — todos os PIDs do '
    'catálogo a 2 Hz por 1 h, mais as leituras de consumo que o motor deriva '
    '(§12.7) — a sessão ocupa ${_mb(a.bytesTotal)} contra a meta de 50 MB, '
    'ou ${(a.fracaoDaMeta * 100).toStringAsFixed(1)}% dela.',
  );
  b.writeln();
  b.writeln(
    '**Mas a margem é de ${(1 / a.fracaoDaMeta).toStringAsFixed(1)}×, não é '
    'ilimitada.** O RNF06 fixa a janela em 1 h, e nessa janela sobra espaço. '
    'Extrapolando a taxa medida, o teto de 50 MB seria alcançado em '
    '~${(1 / a.fracaoDaMeta).toStringAsFixed(1)} h de coleta contínua no '
    'regime literal, ~${(1 / medicoes[1].fracaoDaMeta).toStringAsFixed(1)} h '
    'no regime real do app e '
    '~${(1 / medicoes[2].fracaoDaMeta).toStringAsFixed(1)} h com o modo de '
    'validação ligado. Uma viagem longa de estrada cabe nessas faixas, então '
    'a folga existe, mas não é o tipo de folga que dispensa política de '
    'retenção — ela só não é problema dentro do recorte que o requisito '
    'define.',
  );
  b.writeln();
  b.writeln(
    '**O regime real do app é mais leve.** O rodízio por prioridade do '
    '§10 grava ${bMed.leituras} linhas em 1 h (${_mb(bMed.bytesTotal)}), '
    'contra ${a.leituras} do cenário literal: só os quatro PIDs de prioridade '
    'alta são lidos a cada ciclo; os de média entram a cada 5 ciclos e os de '
    'baixa a cada 30.',
  );
  b.writeln();
  b.writeln(
    '**O modo de validação é o que pesa.** Com ele ligado a sessão inteira, o '
    'mesmo regime salta para ${_mb(cMed.bytesTotal)} — '
    '${(cMed.bytesTotal / bMed.bytesTotal).toStringAsFixed(1)}× o cenário B — '
    'por causa das ${cMed.quadrosBrutos} linhas de `raw_frames`, que guardam '
    'o texto bruto do comando e da resposta. Continua abaixo dos 50 MB '
    '(${(cMed.fracaoDaMeta * 100).toStringAsFixed(1)}% da meta), mas é a '
    'única via pela qual o requisito se aproximaria do limite. A decisão de '
    'projeto de só gravar `raw_frames` com o modo de validação ligado '
    '(`active_session_controller.dart`) é o que segura esse custo.',
  );
  b.writeln();
  b.writeln(
    'O custo por leitura fica em torno de '
    '${a.bytesPorLeitura.toStringAsFixed(0)} bytes. Boa parte disso não é o '
    'dado: a tabela `readings` guarda um `uuid` de 36 caracteres por linha '
    '(campo de sincronização da Fase 2, §11) e mantém o índice composto '
    '`(session_id, pid_key, ts)`. O valor em si são 8 bytes.',
  );
  b.writeln();

  b.writeln('## Ressalvas');
  b.writeln();
  b.writeln(
    '- **Uma sessão, não o banco inteiro.** O RNF06 fala de uma sessão, e é '
    'isso que está medido: cada cenário parte de um arquivo novo. O banco no '
    'aparelho acumula sessões, e não há política de retenção nem purga em '
    '`lib/` — o crescimento ao longo de meses não está coberto nem pelo '
    'requisito nem por esta medição.',
  );
  b.writeln(
    '- **Sem fragmentação de uso prolongado.** A coluna `após VACUUM` mostra '
    'o piso do que o dado ocupa; a diferença para o arquivo medido é a '
    'folga que o SQLite mantém. Num banco que já sofreu remoções a diferença '
    'seria maior.',
  );
  b.writeln(
    '- **O número de anomalias afeta o total.** O perfil `${perfil.name}` '
    'gera ${medicoes[1].anomalias} anomalias em 1 h no regime real; um '
    'veículo com defeito ativo gravaria mais linhas. O peso é pequeno perto '
    'de `readings`, mas não é zero.',
  );

  File(saida).writeAsStringSync(b.toString());
}
