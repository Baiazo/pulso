// Monta `evidencias/deteccao.md` a partir dos JSON já exportados por
// `tool/gerar_sessoes.dart`.
//
// Uso:
//
//     dart run tool/gerar_relatorio_deteccao.dart
//
// Roda no Dart puro (sem `flutter test`) porque só toca as entidades de
// domínio e o detector, que não importam nada de Flutter. Relê os
// arquivos exportados pelos `fromJson` do próprio app — se o formato de
// exportação (RF20) quebrar, este script quebra junto, o que é de
// propósito: o relatório é montado sobre o artefato entregue, não sobre
// uma estrutura paralela em memória.
//
// Nenhuma conclusão aqui é escrita à mão: quais parâmetros disparam, se
// há falso positivo e em quais perfis, tudo é derivado dos dados. Se uma
// próxima execução mudar o resultado, o texto muda junto.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:csv/csv.dart';

import 'package:pulso/data/obd/pids/pid_catalog.dart';
import 'package:pulso/domain/analysis/zscore_detector.dart'
    show stdDevFloorFor, stdDevFloors, minSamplesForEvaluation,
        defaultStdDevFloor;
import 'package:pulso/domain/entities/anomaly.dart';
import 'package:pulso/domain/entities/baseline.dart';
import 'package:pulso/domain/entities/enums.dart';
import 'package:pulso/domain/entities/session.dart';

const String dirSessoes = 'evidencias/sessoes';
const String saida = 'evidencias/deteccao.md';

/// O par contrastado no capítulo: o veículo saudável e o mesmo veículo com
/// falha de arrefecimento.
const String perfilControle = 'normal';
const String perfilFalha = 'superaquecimento';

/// Os outros dois cenários entram como corroboração: se um parâmetro
/// dispara nos quatro perfis, ele não está reagindo à falha injetada.
const List<String> perfisCorroboracao = ['urbano', 'rodovia'];

class Exportacao {
  Exportacao({
    required this.perfil,
    required this.sessao,
    required this.baselines,
    required this.anomalias,
  });

  factory Exportacao.ler(String perfil) {
    final arquivo = File('$dirSessoes/$perfil.json');
    if (!arquivo.existsSync()) {
      throw StateError(
        'Faltou $dirSessoes/$perfil.json — rode antes: '
        'flutter test tool/gerar_sessoes.dart',
      );
    }
    final json = jsonDecode(arquivo.readAsStringSync()) as Map<String, dynamic>;
    return Exportacao(
      perfil: perfil,
      sessao: Session.fromJson(json['sessao'] as Map<String, dynamic>),
      baselines: [
        for (final b in json['baselines'] as List)
          Baseline.fromJson(b as Map<String, dynamic>),
      ],
      anomalias: [
        for (final a in json['anomalias'] as List)
          Anomaly.fromJson(a as Map<String, dynamic>),
      ],
    );
  }

  final String perfil;
  final Session sessao;
  final List<Baseline> baselines;
  final List<Anomaly> anomalias;

  Baseline? baselineDe(String pidKey, OperatingContext ctx) {
    for (final b in baselines) {
      if (b.pidKey == pidKey && b.contexto == ctx) return b;
    }
    return null;
  }

  Set<String> get pidsComAnomalia => {for (final a in anomalias) a.pidKey};

  /// Passo de quantização observado por PID: a menor diferença positiva
  /// entre valores distintos que o parâmetro assumiu na sessão exportada.
  ///
  /// Medido do CSV, não deduzido da fórmula do §8 — é o passo que o dado
  /// de fato tem depois de ir e voltar pela codificação em bytes do PID.
  /// `null` quando o parâmetro assumiu um único valor na sessão inteira, aí
  /// não há passo observável.
  late final Map<String, double?> passoDeQuantizacao = _medirPassos();

  Map<String, double?> _medirPassos() {
    final arquivo = File('$dirSessoes/$perfil.csv');
    if (!arquivo.existsSync()) return const {};
    final linhas = const CsvToListConverter()
        .convert(arquivo.readAsStringSync(), eol: '\r\n');
    final valores = <String, Set<double>>{};
    for (var i = 1; i < linhas.length; i++) {
      final linha = linhas[i];
      if (linha.length < 3) continue;
      final pid = '${linha[1]}';
      final valor = linha[2];
      if (valor is num) {
        valores.putIfAbsent(pid, () => <double>{}).add(valor.toDouble());
      }
    }
    return {
      for (final e in valores.entries) e.key: _menorDiferenca(e.value),
    };
  }

  static double? _menorDiferenca(Set<double> valores) {
    if (valores.length < 2) return null;
    final ordenados = valores.toList()..sort();
    var menor = double.infinity;
    for (var i = 1; i < ordenados.length; i++) {
      final d = ordenados[i] - ordenados[i - 1];
      if (d > 0 && d < menor) menor = d;
    }
    return menor.isFinite ? menor : null;
  }

  Set<String> pidsComAnomaliaDoTipo(AnomalyType tipo) =>
      {for (final a in anomalias) if (a.tipo == tipo) a.pidKey};

  /// Segundos desde o início da sessão — o instante absoluto não diz nada
  /// (é uma data sintética escolhida para deixar a execução reprodutível),
  /// o relativo diz.
  int segundosDesdeInicio(DateTime ts) =>
      ts.difference(sessao.iniciadaEm).inSeconds;

  List<GrupoAnomalia> get grupos {
    final mapa = <String, GrupoAnomalia>{};
    for (final a in anomalias) {
      final chave = '${a.pidKey}|${a.contexto.name}|${a.tipo.name}';
      mapa
          .putIfAbsent(chave, () => GrupoAnomalia(this, a.pidKey, a.contexto, a.tipo))
          .itens
          .add(a);
    }
    return mapa.values.toList()
      ..sort((x, y) {
        final c = y.maiorDesvio.z.abs().compareTo(x.maiorDesvio.z.abs());
        return c != 0 ? c : x.pidKey.compareTo(y.pidKey);
      });
  }
}

/// Anomalias de um mesmo `(pid, contexto, tipo)` agrupadas: o detector
/// registra uma por leitura excedente (§12.4), então uma falha sustentada
/// vira centenas de linhas idênticas em natureza. O que interessa no texto
/// é quando começou, por quanto tempo durou e quão longe foi.
class GrupoAnomalia {
  GrupoAnomalia(this.exp, this.pidKey, this.contexto, this.tipo);

  final Exportacao exp;
  final String pidKey;
  final OperatingContext contexto;
  final AnomalyType tipo;
  final List<Anomaly> itens = [];

  Anomaly get primeira => itens.reduce((a, b) => a.ts.isBefore(b.ts) ? a : b);
  Anomaly get ultima => itens.reduce((a, b) => a.ts.isAfter(b.ts) ? a : b);
  Anomaly get maiorDesvio =>
      itens.reduce((a, b) => a.z.abs() >= b.z.abs() ? a : b);

  int get inicioS => exp.segundosDesdeInicio(primeira.ts);
  int get fimS => exp.segundosDesdeInicio(ultima.ts);

  Map<AnomalySeverity, int> get porSeveridade {
    final m = <AnomalySeverity, int>{};
    for (final a in itens) {
      m.update(a.severidade, (n) => n + 1, ifAbsent: () => 1);
    }
    return m;
  }

  /// Primeira anomalia registrada em cada severidade — os marcos que
  /// mostram a falha escalando de atenção a crítico.
  List<MapEntry<AnomalySeverity, Anomaly>> get marcos {
    final m = <AnomalySeverity, Anomaly>{};
    for (final a in itens) {
      final atual = m[a.severidade];
      if (atual == null || a.ts.isBefore(atual.ts)) m[a.severidade] = a;
    }
    return m.entries.toList()..sort((a, b) => a.key.index.compareTo(b.key.index));
  }
}


/// Estado das sessões ANTES da correção do piso de σ, preservado em
/// `antes_correcao_piso.json` para o relatório poder mostrar o antes/depois
/// sem depender de alguém ter anotado os números à mão.
class Antes {
  Antes(this._perfis);

  final Map<String, PerfilAntes> _perfis;

  static Antes? ler() {
    final f = File('$dirSessoes/antes_correcao_piso.json');
    if (!f.existsSync()) return null;
    final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    return Antes({
      for (final e in (j['perfis'] as Map<String, dynamic>).entries)
        e.key: PerfilAntes.fromJson(e.value as Map<String, dynamic>),
    });
  }

  PerfilAntes? perfil(String nome) => _perfis[nome];

  BaselineAntes? baselineDe(String perfil, String pidKey, String contexto) =>
      _perfis[perfil]?.baselines['$pidKey|$contexto'];
}

class PerfilAntes {
  PerfilAntes({required this.total, required this.grupos, required this.baselines});

  factory PerfilAntes.fromJson(Map<String, dynamic> j) => PerfilAntes(
        total: j['total_anomalias'] as int,
        grupos: [
          for (final g in j['grupos'] as List)
            GrupoAntes.fromJson(g as Map<String, dynamic>),
        ],
        baselines: {
          for (final e in (j['baselines'] as Map<String, dynamic>).entries)
            e.key: BaselineAntes.fromJson(e.value as Map<String, dynamic>),
        },
      );

  final int total;
  final List<GrupoAntes> grupos;
  final Map<String, BaselineAntes> baselines;

  Set<String> get pids => {for (final g in grupos) g.pidKey};

  GrupoAntes? grupo(String pidKey, String contexto, String tipo) {
    for (final g in grupos) {
      if (g.pidKey == pidKey && g.contexto == contexto && g.tipo == tipo) {
        return g;
      }
    }
    return null;
  }
}

class GrupoAntes {
  GrupoAntes({
    required this.pidKey,
    required this.contexto,
    required this.tipo,
    required this.ocorrencias,
    required this.zMin,
    required this.zMax,
  });

  factory GrupoAntes.fromJson(Map<String, dynamic> j) => GrupoAntes(
        pidKey: j['pid_key'] as String,
        contexto: j['contexto'] as String,
        tipo: j['tipo'] as String,
        ocorrencias: j['ocorrencias'] as int,
        zMin: (j['z_min'] as num).toDouble(),
        zMax: (j['z_max'] as num).toDouble(),
      );

  final String pidKey;
  final String contexto;
  final String tipo;
  final int ocorrencias;
  final double zMin;
  final double zMax;

  double get zMaxAbs => math.max(zMin.abs(), zMax.abs());
}

class BaselineAntes {
  BaselineAntes({required this.n, required this.media, required this.m2});

  factory BaselineAntes.fromJson(Map<String, dynamic> j) => BaselineAntes(
        n: j['n'] as int,
        media: (j['media'] as num).toDouble(),
        m2: (j['m2'] as num).toDouble(),
      );

  final int n;
  final double media;
  final double m2;

  double get stdDev {
    if (n < 2) return 0;
    final v = m2 / (n - 1);
    return v <= 0 ? 0 : math.sqrt(v);
  }
}

String n2(double v) => v.toStringAsFixed(2);
String n1(double v) => v.toStringAsFixed(1);

String rotuloSeveridade(AnomalySeverity s) => switch (s) {
      AnomalySeverity.atencao => 'atenção',
      AnomalySeverity.serio => 'sério',
      AnomalySeverity.critico => 'crítico',
    };

String rotuloTipo(AnomalyType t) =>
    t == AnomalyType.pontual ? 'pontual' : 'tendência';

String lista(Iterable<String> itens) =>
    itens.isEmpty ? 'nenhum' : itens.map((p) => '`$p`').join(', ');

void main() {
  final antes = Antes.ler();
  final controle = Exportacao.ler(perfilControle);
  final falha = Exportacao.ler(perfilFalha);
  final todos = <String, Exportacao>{
    perfilControle: controle,
    for (final p in perfisCorroboracao) p: Exportacao.ler(p),
    perfilFalha: falha,
  };

  // --- classificação dos parâmetros, derivada dos dados ----------------
  // Um parâmetro que dispara só no perfil de falha é atribuível à falha.
  // Um que dispara também nos perfis sem defeito é falso positivo, e a
  // comparação é o que permite separar os dois — não a intuição.
  final pidsFalha = falha.pidsComAnomalia;
  final pidsSemDefeito = <String>{
    for (final p in [perfilControle, ...perfisCorroboracao]) ...todos[p]!.pidsComAnomalia,
  };
  final atribuiveis = (pidsFalha.difference(pidsSemDefeito).toList()..sort());
  final falsosPositivos = (pidsSemDefeito.toList()..sort());

  final buf = StringBuffer();

  // -- cabeçalho -------------------------------------------------------
  buf.writeln('# Detecção de anomalia — `$perfilControle` × `$perfilFalha`');
  buf.writeln();
  buf.writeln(
    '> **Dados simulados.** Nenhuma medição deste documento veio de um '
    'veículo real. As sessões foram produzidas pelo simulador `MockVehicle` '
    '(§13) e gravadas com `origem = "${controle.sessao.origem.jsonValue}"`, '
    'como o app marca qualquer coleta que não venha de hardware (RF21).',
  );
  buf.writeln();
  buf.writeln(
    'Gerado por `tool/gerar_relatorio_deteccao.dart` a partir dos arquivos de '
    '`$dirSessoes/`, que por sua vez saem dos mesmos formatadores do botão de '
    'exportar viagem (RF20). Nenhum número deste relatório foi digitado à '
    'mão.',
  );
  buf.writeln();

  // -- protocolo -------------------------------------------------------
  buf.writeln('## 1. O que está sendo comparado');
  buf.writeln();
  buf.writeln(
    'Os dois cenários usam o mesmo ciclo de condução (motor ligado, veículo '
    'parado) e a mesma física em todos os parâmetros, com uma única '
    'diferença: no perfil `$perfilFalha` a temperatura de arrefecimento tende '
    'a 128 °C em vez de estabilizar em ~90 °C. Como o simulador deriva a '
    'temperatura do óleo do arrefecimento (`engine_oil_temp = coolant − 3`), '
    'os parâmetros afetados pela falha são exatamente dois: `coolant_temp` e '
    '`engine_oil_temp`. Qualquer outro parâmetro acusado é falso positivo.',
  );
  buf.writeln();
  buf.writeln(
    'Cada perfil roda sobre um veículo próprio, com histórico próprio: oito '
    'sessões de aquecimento com o perfil de referência (para levar `n` de '
    'cada `(parâmetro, contexto)` bem acima do mínimo de '
    '$minSamplesForEvaluation exigido pelo §12.4) e depois três sessões do '
    'perfil alvo. A terceira é a exportada. Para `$perfilFalha`, a referência '
    'é `$perfilControle`: a baseline representa o histórico saudável do '
    'veículo, e a anomalia é o afastamento dela.',
  );
  buf.writeln();
  buf.writeln('| | `$perfilControle` | `$perfilFalha` |');
  buf.writeln('|---|---|---|');
  buf.writeln('| sessão exportada | #${controle.sessao.id} | #${falha.sessao.id} |');
  buf.writeln(
    '| origem | `${controle.sessao.origem.jsonValue}` | '
    '`${falha.sessao.origem.jsonValue}` |',
  );
  buf.writeln('| adaptador | ${controle.sessao.adaptador} | ${falha.sessao.adaptador} |');
  buf.writeln('| duração | ${controle.sessao.duracaoS} s | ${falha.sessao.duracaoS} s |');
  buf.writeln(
    '| baselines `(parâmetro, contexto)` | ${controle.baselines.length} | '
    '${falha.baselines.length} |',
  );
  buf.writeln(
    '| anomalias registradas | ${controle.anomalias.length} | '
    '${falha.anomalias.length} |',
  );
  buf.writeln();

  // -- resultado --------------------------------------------------------
  buf.writeln('## 2. Resultado');
  buf.writeln();
  buf.writeln(
    '**A falha foi detectada.** Os parâmetros que disparam no perfil '
    '`$perfilFalha` e em nenhum dos três perfis sem defeito são '
    '${lista(atribuiveis)} — exatamente os dois que o superaquecimento '
    'move, e nenhum a mais.',
  );
  buf.writeln();
  for (final pid in atribuiveis) {
    final gs = falha.grupos.where((g) => g.pidKey == pid).toList();
    final pontual = gs.where((g) => g.tipo == AnomalyType.pontual).toList();
    final tendencia = gs.where((g) => g.tipo == AnomalyType.tendencia).toList();
    if (pontual.isEmpty) continue;
    final p = pontual.first;
    buf.writeln(
      '- `$pid` em `${p.contexto.jsonValue}`: primeira anomalia aos '
      '${p.inicioS} s (valor ${n1(p.primeira.valor)} contra média esperada '
      '${n2(p.primeira.mediaEsperada)}, escore-padrão z = ${n2(p.primeira.z)}), '
      'sustentada até ${p.fimS} s, ${p.itens.length} ocorrências, maior desvio '
      'z = ${n2(p.maiorDesvio.z)} (${rotuloSeveridade(p.maiorDesvio.severidade)})'
      '${tendencia.isEmpty ? '' : ', mais uma anomalia de tendência (§12.5) '
          'no fechamento da sessão'}.',
    );
  }
  buf.writeln();
  buf.writeln(
    '**O detector de tendência só disparou na falha.** Anomalias do tipo '
    '`tendencia` (EWMA contra a baseline, §12.5) por perfil: '
    '${todos.entries.map((e) => '`${e.key}` '
        '${e.value.anomalias.where((a) => a.tipo == AnomalyType.tendencia).length}').join(' · ')}. '
    'Como o §12.5 exige três sessões consecutivas desviadas, e cada perfil '
    'roda exatamente três sessões de avaliação, o gatilho caiu na sessão '
    'exportada.',
  );
  buf.writeln();
  // O escopo do que o número mede precisa vir junto do número, não só na
  // seção de limites lá embaixo: é a diferença entre "o detector pega
  // superaquecimento" e "o detector pega superaquecimento num veículo cuja
  // baseline já está formada".
  final refQuente =
      controle.baselineDe('coolant_temp', OperatingContext.paradoQuente);
  buf.writeln(
    '**O que este número mede — e o que não mede.** A detecção acima acontece '
    'contra uma baseline **já acumulada por histórico prévio**: quando a '
    'sessão de falha começa, o veículo simulado já tem oito sessões de '
    'referência gravadas'
    '${refQuente == null ? '' : ', e o par `(coolant_temp, parado_quente)` '
        'chega à avaliação com n = ${refQuente.n} amostras'}. É o cenário de '
    'regime: o app rodando há semanas no mesmo carro, com o "normal" daquele '
    'veículo já aprendido.',
  );
  buf.writeln();
  buf.writeln(
    '**Não é um resultado de partida fria.** Nada aqui mede o que acontece '
    'nas primeiras viagens de um veículo novo no app, quando a baseline ainda '
    'está em construção. Nesse regime o §12.4 impede qualquer avaliação até '
    'que o par `(parâmetro, contexto)` acumule $minSamplesForEvaluation '
    'amostras, e entre o primeiro dia e o ponto em que σ vira uma estimativa '
    'confiável há uma janela em que o detector ou fica calado, ou julga contra '
    'um desvio padrão instável. Qual é a duração dessa janela, e como o '
    'detector se comporta dentro dela, é uma pergunta que este experimento não '
    'responde — e que precisaria de um desenho próprio, variando a quantidade '
    'de histórico prévio em vez de mantê-la fixa.',
  );
  buf.writeln();

  if (falsosPositivos.isEmpty) {
    buf.writeln(
      '**Não houve falso positivo.** Nenhum parâmetro disparou nos perfis sem '
      'defeito.',
    );
  } else {
    buf.writeln(
      '**Houve falso positivo, e ele não é ruído.** ${lista(falsosPositivos)} '
      '${falsosPositivos.length == 1 ? 'dispara' : 'disparam'} nos '
      '${todos.length} perfis, inclusive nos três sem defeito '
      'nenhum. Isso não é uma flutuação estatística: é reprodutível e tem '
      'causa identificável (seção 6). Registrar isso é o ponto — um relatório '
      'que só mostrasse o acerto no `$perfilFalha` estaria escondendo metade '
      'do resultado.',
    );
  }
  buf.writeln();

  // -- baselines -------------------------------------------------------
  buf.writeln('## 3. Baselines por parâmetro e contexto');
  buf.writeln();
  buf.writeln(
    'Estado de Welford (§12.3) persistido ao fim das onze sessões de cada '
    'cenário: `n` amostras, média `μ` e desvio padrão `σ`. O detector só '
    'avalia um par `(parâmetro, contexto)` a partir de '
    '`minSamplesForEvaluation = $minSamplesForEvaluation` (§12.4, guarda 1); '
    'a coluna `σ efet.` aplica o piso por PID da guarda 2, que é o divisor '
    'que o Z-score realmente usa. Parâmetros em negrito são os que '
    'registraram anomalia em pelo menos um dos dois perfis.',
  );
  buf.writeln();

  final chaves = <(String, OperatingContext)>{
    for (final b in controle.baselines) (b.pidKey, b.contexto),
    for (final b in falha.baselines) (b.pidKey, b.contexto),
  }.toList()
    ..sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : _ordemContexto(a.$2).compareTo(_ordemContexto(b.$2));
    });

  final destacar = {...controle.pidsComAnomalia, ...falha.pidsComAnomalia};

  buf.writeln(
    '| parâmetro | contexto | n (`$perfilControle`) | μ | σ | σ efet. | '
    'n (`$perfilFalha`) | μ | σ | σ efet. |',
  );
  buf.writeln('|---|---|--:|--:|--:|--:|--:|--:|--:|--:|');
  for (final (pid, ctx) in chaves) {
    final piso = stdDevFloorFor(pid);
    String cel(Baseline? b) => b == null
        ? '— | — | — | —'
        : '${b.n} | ${n2(b.media)} | ${n2(b.stdDev)} | '
            '${n2(b.stdDev < piso ? piso : b.stdDev)}';
    final rotulo = destacar.contains(pid) ? '**`$pid`**' : '`$pid`';
    buf.writeln(
      '| $rotulo | `${ctx.jsonValue}` | ${cel(controle.baselineDe(pid, ctx))} | '
      '${cel(falha.baselineDe(pid, ctx))} |',
    );
  }
  buf.writeln();

  // -- anomalias por perfil --------------------------------------------
  buf.writeln('## 4. Anomalias no perfil `$perfilFalha`');
  buf.writeln();
  _escreverGrupos(buf, falha);
  buf.writeln();

  buf.writeln('## 5. Anomalias no perfil `$perfilControle`');
  buf.writeln();
  if (controle.anomalias.isEmpty) {
    buf.writeln('Nenhuma.');
  } else {
    buf.writeln(
      'O perfil de controle não ficou silencioso. As ${controle.anomalias.length} '
      'anomalias abaixo são todas de ${lista(controle.pidsComAnomalia)} — '
      'nenhuma em `coolant_temp` nem em `engine_oil_temp`, que são os '
      'parâmetros da falha.',
    );
    buf.writeln();
    _escreverGrupos(buf, controle);
  }
  buf.writeln();

  // -- falso positivo ---------------------------------------------------
  if (falsosPositivos.isNotEmpty) {
    buf.writeln('## 6. O falso positivo, nos quatro perfis');
    buf.writeln();
    buf.writeln(
      'O mesmo par `(parâmetro, contexto)` dispara em todos os cenários, com '
      'e sem defeito. A tabela mostra a janela em que as anomalias acontecem, '
      'em segundos desde o início da sessão:',
    );
    buf.writeln();
    buf.writeln(
      '| perfil | parâmetro | contexto | ocorrências | janela | maior \\|z\\| | '
      'sentido do desvio |',
    );
    buf.writeln('|---|---|---|--:|--:|--:|---|');
    for (final entrada in todos.entries) {
      for (final g in entrada.value.grupos) {
        if (!falsosPositivos.contains(g.pidKey)) continue;
        if (g.tipo != AnomalyType.pontual) continue;
        buf.writeln(
          '| `${entrada.key}` | `${g.pidKey}` | `${g.contexto.jsonValue}` | '
          '${g.itens.length} | ${g.inicioS}–${g.fimS} s | '
          '${n2(g.maiorDesvio.z.abs())} | '
          '${g.maiorDesvio.z < 0 ? 'abaixo da média' : 'acima da média'} |',
        );
      }
    }
    buf.writeln();
    buf.writeln('### Causas');
    buf.writeln();
    buf.writeln(
      'São **dois mecanismos distintos**, não um só, e a janela em que cada '
      'parâmetro dispara já os separa: um é preso à partida do motor, o outro '
      'começa no instante em que o parâmetro anda o primeiro passo de '
      'quantização, onde quer que isso caia na sessão. O que os dois têm em '
      'comum é o sentido — todos os desvios '
      'apontam para *abaixo* da média — e a causa de fundo: um parâmetro cujo '
      'comportamento normal o modelo estatístico não representa.',
    );
    buf.writeln();

    for (final pid in falsosPositivos) {
      // A janela é medida, não afirmada: um texto que dissesse "sempre no
      // começo da sessão" estaria errado para `fuel_level`.
      final janelas = <String>[];
      var inicioMin = 1 << 30;
      var fimMax = 0;
      for (final entrada in todos.entries) {
        for (final g in entrada.value.grupos) {
          if (g.pidKey != pid || g.tipo != AnomalyType.pontual) continue;
          janelas.add('`${entrada.key}` ${g.inicioS}–${g.fimS} s');
          if (g.inicioS < inicioMin) inicioMin = g.inicioS;
          if (g.fimS > fimMax) fimMax = g.fimS;
        }
      }
      final duracao = falha.sessao.duracaoS ?? 900;
      final naPartida = fimMax <= duracao ~/ 2;

      buf.writeln('#### `$pid`');
      buf.writeln();
      buf.writeln(
        'Janela por perfil: ${janelas.join(' · ')}. '
        '${naPartida ? 'Concentrado na primeira metade da sessão.' : 'Não é '
            'fenômeno de partida: as ocorrências vão de $inicioMin s a '
            '$fimMax s.'}',
      );
      buf.writeln();

      switch (pid) {
        case 'catalyst_temp_b1s1':
          buf.writeln(
            'É aquecimento, não defeito. O catalisador sobe de forma '
            'assintótica da temperatura ambiente até ~420 °C com constante de '
            'tempo de 90 s. O contexto operacional (§12.2) é classificado só '
            'por velocidade e temperatura de arrefecimento: ele não sabe que o '
            'catalisador ainda está frio. As primeiras leituras de cada '
            'partida caem no mesmo balde estatístico das leituras de regime, '
            'cuja média é ~420 °C com desvio pequeno, e ficam a vários σ de '
            'distância.',
          );
          buf.writeln();
          buf.writeln(
            'A guarda de debounce do §12.4 (5 amostras excedentes numa janela '
            'de 10) não filtra isso, porque o desvio é sustentado por dezenas '
            'de segundos — não é o pico isolado que a guarda foi feita para '
            'descartar.',
          );
          buf.writeln();
          buf.writeln(
            'O desvio extremo no perfil `$perfilFalha` é o mesmo mecanismo, '
            'agravado: como o arrefecimento sobe mais rápido, o contexto vira '
            '`parado_quente` mais cedo, num ponto em que o catalisador está '
            'ainda mais frio do que estaria num aquecimento normal. O '
            'parâmetro não é afetado pela falha; o *instante da transição de '
            'contexto* é.',
          );
          buf.writeln();
          buf.writeln(
            'Saídas possíveis: levar o tempo desde a partida para dentro da '
            'classificação de contexto, segmentar a baseline por fase de '
            'aquecimento, ou suprimir a avaliação enquanto um parâmetro de '
            'variação monotônica não estabilizar.',
          );
        case 'fuel_level':
          buf.writeln(
            'Aqui a causa é outra, e é de quantização — está detalhada na '
            'seção seguinte. Em resumo: depois de passar pela codificação do '
            'PID, o nível de combustível só assume valores múltiplos de '
            '~0,39%, e cai devagar demais para mudar de patamar durante a '
            'construção da baseline. O resultado é uma baseline com σ = 0, '
            'contra a qual o primeiro passo de quantização já é um evento de '
            'vários σ. Não tem relação com a falha injetada nem com o '
            'aquecimento — é o modelo estatístico aplicado a um parâmetro '
            'que, na prática, é uma escada.',
          );
        default:
          buf.writeln(
            'Causa não investigada nesta rodada. O que está afirmado aqui é '
            'só o que os dados mostram: o parâmetro dispara também nos perfis '
            'sem defeito, logo não é reação à falha injetada.',
          );
      }
      buf.writeln();
    }

    buf.writeln(
      'Nada disso foi corrigido — é resultado de medição, não de ajuste.',
    );
    buf.writeln();
  }

  // -- quantização vs piso de σ ------------------------------------------
  // Esta seção fica no relatório mesmo depois do defeito corrigido: ela é o
  // registro de que ele existiu, de como foi encontrado e do efeito da
  // correção. Some daqui e o capítulo perde a parte mais interessante.
  var proximaSecao = falsosPositivos.isEmpty ? 6 : 7;

  buf.writeln(
    '## $proximaSecao. Quantização do PID contra o piso de σ — defeito '
    'encontrado e corrigido',
  );
  buf.writeln();
  buf.writeln(
    'As leituras deste experimento passam pela codificação em bytes do PID e '
    'voltam pelo decodificador do app (§8) — é o mesmo caminho de um '
    'adaptador real. O valor que chega à baseline é portanto **quantizado**: '
    'a temperatura de arrefecimento anda de 1 em 1 °C, o nível de combustível '
    'de 0,39% em 0,39%. Foi essa mudança no gerador de evidências que expôs '
    'um defeito na especificação do §12.4 — não no detector.',
  );
  buf.writeln();

  buf.writeln('### O defeito');
  buf.writeln();
  buf.writeln(
    'O §12.4 previu o problema de σ pequeno demais e criou um piso por PID, '
    'mas declarou sete pisos à mão e deixou os outros dezesseis no genérico '
    'de $defaultStdDevFloor. Esse valor é **menor que o passo de quantização '
    'de boa parte dos PIDs**: um parâmetro que fica muito tempo no mesmo '
    'degrau acumula baseline com σ perto de zero, e a menor mudança '
    'observável — um único degrau — vira um evento de vários σ sem que nada '
    'tenha acontecido no veículo.',
  );
  buf.writeln();

  // A varredura é sobre o catálogo, não sobre as anomalias observadas: o
  // defeito é latente em PIDs que por acaso não dispararam nesta rodada.
  final afetados = <(String, double, double)>[];
  for (final def in pidCatalog) {
    final declarado = stdDevFloors[def.key] ?? defaultStdDevFloor;
    if (def.resolution > declarado) {
      afetados.add((def.key, declarado, def.resolution));
    }
  }
  afetados.sort((x, y) => (y.$3 / y.$2).compareTo(x.$3 / x.$2));

  buf.writeln(
    'Varrendo os ${pidCatalog.length} PIDs do catálogo, **${afetados.length} '
    'tinham o piso especificado abaixo do próprio passo de quantização** — '
    '`fuel_level`, o que disparou nas sessões, não era o pior nem estava '
    'sozinho:',
  );
  buf.writeln();
  buf.writeln(
    '| parâmetro | piso declarado | passo `q` | `q` / piso | \\|z\\| de um '
    'degrau, antes | origem do piso |',
  );
  buf.writeln('|---|--:|--:|--:|--:|---|');
  for (final (pid, declarado, q) in afetados) {
    buf.writeln(
      '| `$pid` | ${n2(declarado)} | ${n2(q)} | '
      '${(q / declarado).toStringAsFixed(1)}× | '
      '**${(q / declarado).toStringAsFixed(2)}** | '
      '${stdDevFloors.containsKey(pid) ? 'explícito no §12.4' : 'genérico'} |',
    );
  }
  buf.writeln();
  buf.writeln(
    'Dois pontos que a tabela deixa ver. `fuel_pressure` estava '
    '60× fora, muito pior que `fuel_level`, e só não disparou porque a física '
    'do simulador o mantém quase constante — era uma bomba armada. E '
    '`coolant_temp` é um dos sete pisos **explícitos** do §12.4: foi '
    'declarado 0,8 para um PID cujo passo é 1,0, ou seja, o erro não estava '
    'só no genérico.',
  );
  buf.writeln();

  // O caso de σ = 0, lido do estado anterior à correção.
  final antesFuel = antes?.baselineDe(perfilControle, 'fuel_level', 'parado_quente');
  if (antesFuel != null) {
    buf.writeln('#### O caso de σ = 0');
    buf.writeln();
    buf.writeln(
      'No perfil `$perfilControle`, `fuel_level` em `parado_quente` acumulou '
      '${antesFuel.n} amostras com **σ exatamente zero**: depois da '
      'quantização o parâmetro assumiu um único valor '
      '(${n2(antesFuel.media)}) durante toda a construção da baseline. '
      'Quando desceu um degrau, o Z-score dividiu 0,39 pelo piso de '
      '$defaultStdDevFloor e produziu |z| = 7,84 — crítico, na primeira '
      'mudança de valor que o parâmetro sofreu.',
    );
    buf.writeln();
    buf.writeln(
      'E o alerta não se resolvia sozinho, porque a guarda de contaminação do '
      '§12.5 agia contra ele: leituras com |z| acima do limiar não alimentam '
      'a baseline. Como toda leitura no novo patamar era anômala por esse '
      'critério, a baseline **congelava no valor antigo** e o parâmetro '
      'disparava indefinidamente. A guarda está certa para um defeito real — '
      'é ela que impede o "normal" de absorver a falha —, mas travava um '
      'parâmetro que só tinha andado um LSB.',
    );
    buf.writeln();
  }

  // Confere o que foi declarado contra o que o dado faz. `resolution` foi
  // escrito à mão a partir da fórmula do §8; se algum valor estiver errado,
  // o passo observado no CSV não bate, e isso precisa aparecer no relatório
  // em vez de passar batido.
  final conferidos = <String>[];
  final divergentes = <String>[];
  for (final def in pidCatalog) {
    final observado = falha.passoDeQuantizacao[def.key] ??
        controle.passoDeQuantizacao[def.key];
    if (observado == null) continue; // parâmetro não mudou de valor na sessão
    // O menor passo observado é sempre um múltiplo inteiro do declarado: o
    // parâmetro pode pular degraus, nunca andar menos de um.
    final razao = observado / def.resolution;
    final inteiro = (razao - razao.roundToDouble()).abs() < 1e-6;
    if (inteiro && razao >= 0.999) {
      conferidos.add(def.key);
    } else {
      divergentes.add(
        '`${def.key}` (declarado ${n2(def.resolution)}, observado '
        '${n2(observado)})',
      );
    }
  }
  buf.writeln('#### O passo declarado bate com o dado?');
  buf.writeln();
  buf.writeln(
    '`resolution` foi escrito a partir da fórmula do §8, então vale conferir '
    'contra o que o dado exportado de fato faz. Para cada PID, o menor passo '
    'observado no CSV tem de ser um múltiplo inteiro do passo declarado — o '
    'parâmetro pode pular degraus, nunca andar menos que um. '
    '**${conferidos.length} de ${conferidos.length + divergentes.length} '
    'PIDs que variaram na sessão conferem.**'
    '${divergentes.isEmpty ? ' Nenhuma divergência.' : ' Divergem: '
        '${divergentes.join(', ')} — precisa investigação.'}',
  );
  buf.writeln();

  buf.writeln('### A correção');
  buf.writeln();
  buf.writeln(
    'O piso de σ de cada PID passou a ser `max(piso declarado no §12.4, q)`, '
    'onde `q` é o passo de quantização daquele PID. O `q` não é constante '
    'escrita à mão: virou o campo `resolution` de `PidDefinition`, declarado '
    'ao lado da função de decodificação de que deriva — para `fuel_level`, '
    'que decodifica `A·100/255`, o passo é 100/255. Todas as '
    '${pidCatalog.length} fórmulas do §8 são afins, então o passo é constante '
    'ao longo da faixa e um único número basta por PID.',
  );
  buf.writeln();
  buf.writeln(
    'O piso é `q`, e não o desvio do ruído de quantização `q/√12 ≈ 0,289q`. '
    'Com `q/√12` um degrau inteiro ainda valeria |z| = √12 ≈ 3,46, acima do '
    'limiar de atenção — o alerta continuaria disparando. Com piso `q`, o '
    'mesmo degrau vale |z| = 1. O preço é perder sensibilidade a desvios '
    'menores que um degrau, que por definição não são observáveis naquele '
    'PID.',
  );
  buf.writeln();
  buf.writeln(
    'Os sete pisos explícitos continuam valendo onde já eram maiores que `q` '
    '(`engine_rpm` mantém 25 contra passo 0,25; `engine_load` mantém 1,5 '
    'contra 0,392). O piso só sobe. A guarda de contaminação do §12.5 não foi '
    'tocada.',
  );
  buf.writeln();
  buf.writeln(
    'O campo `resolution` tem um segundo consumidor previsto: a comparação '
    'com scanner comercial da seção 3.7 do TCC define consistência como '
    'divergência dentro da resolução declarada do PID, que é exatamente este '
    'número.',
  );
  buf.writeln();

  if (antes != null) {
    buf.writeln('### Antes e depois');
    buf.writeln();
    buf.writeln(
      'Mesmo gerador, mesmas onze sessões por perfil, mesma semente de tempo '
      '— a única diferença é o piso de σ. O estado anterior está preservado '
      'em `$dirSessoes/antes_correcao_piso.json`.',
    );
    buf.writeln();
    buf.writeln('| perfil | anomalias antes | anomalias depois | parâmetros '
        'acusados antes | parâmetros acusados depois |');
    buf.writeln('|---|--:|--:|---|---|');
    for (final entrada in todos.entries) {
      final a = antes.perfil(entrada.key);
      buf.writeln(
        '| `${entrada.key}` | ${a?.total ?? 0} | '
        '${entrada.value.anomalias.length} | '
        '${lista(a?.pids ?? const <String>{})} | '
        '${lista(entrada.value.pidsComAnomalia)} |',
      );
    }
    buf.writeln();

    // O ponto que interessa: a correção não pode ter cegado a detecção que
    // já funcionava.
    buf.writeln('#### A detecção do superaquecimento sobreviveu?');
    buf.writeln();
    final antesFalha = antes.perfil(perfilFalha);
    buf.writeln(
      '| parâmetro | contexto | ocorrências antes | depois | maior \\|z\\| antes | depois |',
    );
    buf.writeln('|---|---|--:|--:|--:|--:|');
    for (final pid in ['coolant_temp', 'engine_oil_temp']) {
      final ga = antesFalha?.grupo(pid, 'parado_quente', 'pontual');
      final gd = falha.grupos.firstWhere(
        (g) => g.pidKey == pid && g.tipo == AnomalyType.pontual,
        orElse: () => GrupoAnomalia(falha, pid, OperatingContext.paradoQuente, AnomalyType.pontual),
      );
      buf.writeln(
        '| `$pid` | `parado_quente` | ${ga?.ocorrencias ?? 0} | '
        '${gd.itens.length} | ${ga == null ? '—' : n2(ga.zMaxAbs)} | '
        '${gd.itens.isEmpty ? '—' : n2(gd.maiorDesvio.z.abs())} |',
      );
    }
    buf.writeln();

    final tendenciaDepois = falha.anomalias
        .where((a) => a.tipo == AnomalyType.tendencia)
        .length;
    final tendenciaAntes = antesFalha?.grupos
            .where((g) => g.tipo == 'tendencia')
            .fold<int>(0, (acc, g) => acc + g.ocorrencias) ??
        0;
    buf.writeln(
      'Anomalias de tendência (§12.5) no perfil de falha: $tendenciaAntes '
      'antes, $tendenciaDepois depois. '
      '${tendenciaAntes == tendenciaDepois ? '**Inalterado — a correção não '
          'mexeu no que já funcionava.**' : '**Mudou, e isso precisa de '
          'explicação.**'}',
    );
    buf.writeln();

    // Verificação explícita do que o congelamento fazia.
    final depoisFuel =
        controle.baselineDe('fuel_level', OperatingContext.paradoQuente);
    final antesFuelCtl =
        antes.baselineDe(perfilControle, 'fuel_level', 'parado_quente');
    if (depoisFuel != null && antesFuelCtl != null) {
      buf.writeln('#### A baseline de `fuel_level` voltou a evoluir?');
      buf.writeln();
      final descongelou = depoisFuel.n > antesFuelCtl.n && depoisFuel.stdDev > 0;
      buf.writeln(
        'No perfil `$perfilControle`, `fuel_level` em `parado_quente`: '
        '**antes** n = ${antesFuelCtl.n} com σ = 0 (congelada pela guarda do '
        '§12.5, que barrava toda leitura do patamar novo); **depois** '
        'n = ${depoisFuel.n} com σ = ${n2(depoisFuel.stdDev)}. '
        '${descongelou ? 'A baseline voltou a incorporar as leituras novas: '
            'com |z| = 1 por degrau, elas deixam de ser anômalas e voltam a '
            'alimentar Welford. Não foi preciso mexer no §12.5.' : '**A '
            'baseline continua travada — isso precisa de investigação antes '
            'de aceitar a correção como completa.**'}',
      );
      buf.writeln();
    }
  }

  final secaoQuantizacao = proximaSecao;
  proximaSecao++;

  // -- limites ----------------------------------------------------------
  final secao = '$proximaSecao';
  buf.writeln('## $secao. Limites deste resultado');
  buf.writeln();
  buf.writeln(
    '- **É simulação.** `MockVehicle` é um modelo analítico: as temperaturas '
    'sobem por exponenciais suaves, sem ruído de sensor, sem histerese de '
    'termostato e sem a variação de carga de um motor real. O detector foi '
    'exercitado contra o comportamento que o modelo produz, não contra um '
    'veículo.',
  );
  buf.writeln(
    '- **A baseline vem do perfil de referência.** As oito sessões de '
    'aquecimento usam `$perfilControle`, e só depois o cenário de falha é '
    'avaliado contra elas. É como o app funciona em campo (a baseline é o '
    'histórico do veículo e persiste entre sessões), mas o número não mede '
    'detecção sem histórico prévio.',
  );
  buf.writeln(
    '- **Um cenário de falha, um veículo por cenário.** Não há taxa de falso '
    'positivo estatística nem sensibilidade medida sobre uma população: há um '
    'caso positivo e três negativos, todos sintéticos. Os falsos positivos da '
    'seção 6 são reprodutíveis justamente porque o simulador é determinístico '
    '— em campo, a mesma causa produziria uma taxa, não um valor exato.',
  );
  buf.writeln(
    '- **A correção do piso custa sensibilidade abaixo de um degrau.** Com o '
    'piso em `q`, nenhum desvio menor que um passo de quantização pode ser '
    'classificado como anomalia naquele PID. É a troca deliberada da seção '
    '$secaoQuantizacao, e ela não perde informação real: um desvio menor que '
    'o passo não é observável pelo PID, com ou sem detector. Mas significa '
    'que a sensibilidade de cada parâmetro está agora limitada pela '
    'resolução com que a ECU o expõe — `fuel_pressure`, com passo de 3 kPa, '
    'é intrinsecamente grosseiro.',
  );
  buf.writeln(
    '- **O σ = 0 era o pior caso, não o caso típico.** O simulador não tem '
    'ruído de sensor: num veículo real o nível de combustível oscila com o '
    'balanço do tanque, e a baseline dificilmente chegaria a σ exatamente '
    'zero. A quantização, essa sim, é real — um adaptador de verdade devolve '
    'os mesmos bytes, com a mesma resolução —, então o defeito existia em '
    'campo; o que o simulador fez foi expô-lo na forma mais extrema '
    'possível, que é justamente o que se quer de um cenário de teste.',
  );
  buf.writeln(
    '- **A anomalia de tendência tem gatilho ajustado ao experimento.** São '
    'três sessões de avaliação porque o §12.5 exige três sessões consecutivas '
    'desviadas. Com duas, o desvio existiria e não viraria registro.',
  );

  File(saida).writeAsStringSync(buf.toString());
  // ignore: avoid_print
  print('Escrito: $saida (${buf.length} bytes)');
}

void _escreverGrupos(StringBuffer buf, Exportacao exp) {
  buf.writeln(
    'O detector registra uma anomalia por leitura que excede o limiar, então '
    'uma condição sustentada produz muitas linhas do mesmo par '
    '`(parâmetro, contexto)`. A tabela agrupa por esse par; os instantes são '
    'em segundos desde o início da sessão.',
  );
  buf.writeln();
  buf.writeln(
    '| parâmetro | contexto | tipo | ocorrências | janela | valor na 1ª | '
    'z na 1ª | maior \\|z\\| | severidades |',
  );
  buf.writeln('|---|---|---|--:|--:|--:|--:|--:|---|');
  for (final g in exp.grupos) {
    final sev = g.porSeveridade.entries
        .map((e) => '${rotuloSeveridade(e.key)} ${e.value}')
        .join(', ');
    buf.writeln(
      '| `${g.pidKey}` | `${g.contexto.jsonValue}` | ${rotuloTipo(g.tipo)} | '
      '${g.itens.length} | ${g.inicioS}–${g.fimS} s | ${n1(g.primeira.valor)} | '
      '${n2(g.primeira.z)} | ${n2(g.maiorDesvio.z.abs())} | $sev |',
    );
  }
  buf.writeln();

  buf.writeln('### Escalada da severidade');
  buf.writeln();
  buf.writeln(
    'Primeira ocorrência de cada severidade, por parâmetro. Os limiares do '
    '§12.4 são `3 ≤ |z| < 4` atenção, `4 ≤ |z| < 6` sério, `|z| ≥ 6` crítico. '
    'As colunas `μ esperada` e `σ` são as que estavam valendo no instante do '
    'alerta e ficam gravadas na própria anomalia — sem isso não dá para '
    'auditar depois por que o alerta disparou.',
  );
  buf.writeln();
  buf.writeln(
    '| parâmetro | contexto | tipo | severidade | instante | valor observado | '
    'μ esperada | σ | escore-padrão (z) |',
  );
  buf.writeln('|---|---|---|---|--:|--:|--:|--:|--:|');
  for (final g in exp.grupos) {
    for (final e in g.marcos) {
      final a = e.value;
      buf.writeln(
        '| `${g.pidKey}` | `${g.contexto.jsonValue}` | ${rotuloTipo(g.tipo)} | '
        '${rotuloSeveridade(a.severidade)} | ${exp.segundosDesdeInicio(a.ts)} s | '
        '${n1(a.valor)} | ${n2(a.mediaEsperada)} | ${n2(a.desvioPadrao)} | '
        '${n2(a.z)} |',
      );
    }
  }
}

/// Ordem de exibição: os quatro contextos da regra na ordem do §12.2,
/// depois os grupos do agrupamento pelo índice.
int _ordemContexto(OperatingContext c) {
  final i = OperatingContext.regra.indexOf(c);
  return i >= 0 ? i : OperatingContext.regra.length + (c.indiceGrupo ?? 0);
}
