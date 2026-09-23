// Monta `evidencias/contexto_comparacao.md`: a regra fixa de contexto do
// §12.2 contra o agrupamento por veículo
// (`lib/domain/analysis/context_clustering.dart`), sobre as sessões que
// `tool/gerar_sessoes.dart` exporta.
//
// Uso, da raiz do repositório:
//
//     dart run tool/comparar_contexto.dart
//     dart run tool/comparar_contexto.dart <diretório-base>
//
// O diretório base (padrão `evidencias`) é onde ficam `sessoes/` e onde o
// relatório é escrito. O argumento existe para exercitar o caminho inteiro
// contra um diretório de teste sem tocar nas evidências.
//
// Braços comparados, cada um num diretório próprio de `sessoes/`:
//
//     regra_antes_correcao_primeiro_ciclo/  regra, gerador anterior ao
//                                           commit 11399af (preservado)
//     ./                                    regra, gerador atual
//     agrupamento/                          k-means sobre variáveis de demanda
//     agrupamento_ect/                      variante secundária (+ arrefecimento)
//
// Braço ou perfil que ainda não foi gerado vira "não gerado" na célula
// correspondente — o relatório nunca falha por falta de braço, porque os
// braços de agrupamento são gerados depois da regra.
//
// Por que este script NÃO importa `package:pulso`, ao contrário de
// `gerar_relatorio_deteccao.dart`: ele compara execuções feitas em
// momentos diferentes (a regra antes da correção é um arquivo preservado),
// e o que se compara é o artefato exportado (RF20), não a versão de `lib/`
// que está no diretório de trabalho agora. Lê o JSON cru, só com a
// biblioteca padrão, e roda com `dart run` sem depender de `lib/` compilar.
// A única constante do app que isso obriga a duplicar
// ([minSamplesForEvaluation]) é conferida contra o código-fonte.
//
// Nenhuma conclusão aqui é escrita à mão: se o agrupamento detecta a
// falha, se detecta mais tarde, se o falso positivo diminuiu — tudo sai
// dos números. Um resultado negativo sai com a mesma clareza que um
// positivo. Determinístico: nada de relógio, e toda coleção que vira texto
// é ordenada explicitamente.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

const String diretorioBasePadrao = 'evidencias';
const String nomeRelatorio = 'contexto_comparacao.md';

/// Espelha `minSamplesForEvaluation` de
/// `lib/domain/analysis/zscore_detector.dart` (§12.4, guarda 1: nada é
/// avaliado enquanto `n` for menor). Duplicado porque este script não
/// importa o app; [conferirMinimoNoCodigo] compara com o código-fonte e
/// aborta se divergirem.
const int minSamplesForEvaluation = 100;
const String fonteMinimo = 'lib/domain/analysis/zscore_detector.dart';

const List<String> perfis = ['normal', 'urbano', 'rodovia', 'superaquecimento'];
const String perfilFalha = 'superaquecimento';

/// Teto DECLARADO do tempo desde a partida no agrupamento
/// (`clusterFeaturesDemanda` em lib/domain/analysis/context_clustering.dart).
/// Repetido aqui porque este script não importa o pacote do app; o teto
/// efetivo de cada modelo vem do `.modelo.json`.
const double tetoDeclaradoRunTime = 1200;

/// O simulador deriva o óleo do arrefecimento (`engine_oil_temp =
/// coolant − 3`), então a falha move exatamente estes dois parâmetros. No
/// perfil de falha, só anomalia deles é verdadeiro positivo; qualquer outro
/// parâmetro acusado é falso positivo. Nos perfis sem defeito, tudo é.
const List<String> pidsDaFalha = ['coolant_temp', 'engine_oil_temp'];

/// O falso positivo reprodutível do `evidencias/deteccao.md` (§6 de lá):
/// catalisador ainda frio julgado contra a baseline de motor quente.
const String pidCatalisador = 'catalyst_temp_b1s1';

/// Os quatro contextos da regra, na ordem do §12.2.
const List<String> contextosRegra = [
  'parado_frio',
  'parado_quente',
  'urbano',
  'rodovia',
];

/// Mesmo formato de `OperatingContext.grupo`: `g<versão>_<índice>`.
final RegExp padraoGrupo = RegExp(r'^g([1-9][0-9]*)_(0|[1-9][0-9]*)$');

const String naoGerado = 'não gerado';

/// Ordem das severidades do §12.4, da mais branda à mais grave, com o
/// valor exportado (`AnomalySeverityJson.jsonValue`) e o rótulo do texto.
const List<(String, String)> severidades = [
  ('atencao', 'atenção'),
  ('serio', 'sério'),
  ('critico', 'crítico'),
];

int ordemSeveridade(String s) {
  for (var i = 0; i < severidades.length; i++) {
    if (severidades[i].$1 == s) return i;
  }
  return severidades.length;
}

String rotuloSeveridade(String s) {
  for (final (valor, rotulo) in severidades) {
    if (valor == s) return rotulo;
  }
  return s;
}

String rotuloTipo(String t) => t == 'pontual' ? 'pontual' : 'tendência';

// ---------------------------------------------------------------------------
// Braços
// ---------------------------------------------------------------------------

class Braco {
  const Braco({
    required this.id,
    required this.rotulo,
    required this.subdiretorio,
    required this.descricao,
    required this.agrupamento,
  });

  final String id;
  final String rotulo;

  /// Relativo a `<base>/sessoes`; `null` é o próprio `sessoes/`.
  final String? subdiretorio;
  final String descricao;

  /// Braço de agrupamento: tem `<perfil>.modelo.json` ao lado.
  final bool agrupamento;

  String diretorio(String base) =>
      subdiretorio == null ? '$base/sessoes' : '$base/sessoes/$subdiretorio';
}

const Braco bracoRegraAntes = Braco(
  id: 'regra_antes',
  rotulo: 'regra (antes da correção do 1º ciclo)',
  subdiretorio: 'regra_antes_correcao_primeiro_ciclo',
  descricao: 'regra fixa do §12.2, gerada antes do commit que classifica o '
      'contexto só depois de ler velocidade e arrefecimento — preservada '
      'para o antes/depois',
  agrupamento: false,
);

const Braco bracoRegra = Braco(
  id: 'regra',
  rotulo: 'regra',
  subdiretorio: null,
  descricao: 'regra fixa do §12.2, gerador atual (`CONTEXTO=regra`, o padrão)',
  agrupamento: false,
);

const Braco bracoAgrupamento = Braco(
  id: 'agrupamento',
  rotulo: 'agrupamento',
  subdiretorio: 'agrupamento',
  descricao: 'k-means por veículo sobre as variáveis de demanda '
      '(`clusterFeaturesDemanda`), `CONTEXTO=agrupamento`',
  agrupamento: true,
);

const Braco bracoAgrupamentoEct = Braco(
  id: 'agrupamento_ect',
  rotulo: 'agrupamento + ECT',
  subdiretorio: 'agrupamento_ect',
  descricao: 'variante secundária, declarada antes dos resultados: as mesmas '
      'variáveis mais a temperatura de arrefecimento '
      '(`clusterFeaturesComEct`), `CONTEXTO=agrupamento_ect`',
  agrupamento: true,
);

const List<Braco> bracos = [
  bracoRegraAntes,
  bracoRegra,
  bracoAgrupamento,
  bracoAgrupamentoEct,
];

const List<Braco> bracosAgrupamento = [bracoAgrupamento, bracoAgrupamentoEct];

// ---------------------------------------------------------------------------
// Leitura dos arquivos exportados
// ---------------------------------------------------------------------------

/// Instante exportado pelo app. `Session.toJson`/`Anomaly.toJson` gravam
/// ISO 8601 sem fuso ("2026-03-12T05:00:00.000"); lido assim, o Dart
/// interpretaria como hora local da máquina, e a diferença entre dois
/// instantes poderia atravessar uma mudança de horário de verão. Sem fuso
/// explícito, o instante é lido como UTC: só a diferença importa, e ela
/// fica igual em qualquer máquina.
DateTime lerInstante(String s) {
  final temFuso = RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(s);
  return DateTime.parse(temFuso ? s : '${s}Z');
}

double numero(Object? v) => (v as num).toDouble();

class BaselineLida {
  BaselineLida.fromJson(Map<String, dynamic> j)
      : pidKey = j['pid_key'] as String,
        contexto = j['contexto'] as String,
        n = j['n'] as int,
        media = numero(j['media']),
        m2 = numero(j['m2']);

  final String pidKey;
  final String contexto;
  final int n;
  final double media;
  final double m2;

  /// Desvio padrão amostral de Welford (§12.3), sem o piso da guarda 2.
  double get sigma {
    if (n < 2) return 0;
    final v = m2 / (n - 1);
    return v <= 0 ? 0 : math.sqrt(v);
  }

  String get par => '$pidKey@$contexto';
}

class AnomaliaLida {
  AnomaliaLida.fromJson(Map<String, dynamic> j)
      : ts = lerInstante(j['ts'] as String),
        pidKey = j['pid_key'] as String,
        contexto = j['contexto'] as String,
        valor = numero(j['valor']),
        mediaEsperada = numero(j['media_esperada']),
        desvioPadrao = numero(j['desvio_padrao']),
        z = numero(j['z']),
        severidade = j['severidade'] as String,
        tipo = j['tipo'] as String;

  final DateTime ts;
  final String pidKey;
  final String contexto;
  final double valor;
  final double mediaEsperada;
  final double desvioPadrao;
  final double z;
  final String severidade;
  final String tipo;

  bool get pontual => tipo == 'pontual';

  /// Ordem total: instante, parâmetro, contexto, tipo, severidade, z. É o
  /// que torna "a primeira anomalia" e os desempates de "maior |z|"
  /// independentes da ordem em que o banco devolveu as linhas.
  static int comparar(AnomaliaLida a, AnomaliaLida b) {
    var c = a.ts.compareTo(b.ts);
    if (c != 0) return c;
    c = a.pidKey.compareTo(b.pidKey);
    if (c != 0) return c;
    c = compararContexto(a.contexto, b.contexto);
    if (c != 0) return c;
    c = a.tipo.compareTo(b.tipo);
    if (c != 0) return c;
    c = ordemSeveridade(a.severidade).compareTo(ordemSeveridade(b.severidade));
    if (c != 0) return c;
    return a.z.compareTo(b.z);
  }
}

bool ehGrupo(String contexto) => padraoGrupo.hasMatch(contexto);

/// Contextos da regra na ordem do §12.2, depois os grupos por versão e
/// índice, depois qualquer outra coisa em ordem alfabética.
int compararContexto(String a, String b) {
  final ia = contextosRegra.indexOf(a);
  final ib = contextosRegra.indexOf(b);
  if (ia >= 0 && ib >= 0) return ia.compareTo(ib);
  if (ia >= 0) return -1;
  if (ib >= 0) return 1;
  final ma = padraoGrupo.firstMatch(a);
  final mb = padraoGrupo.firstMatch(b);
  if (ma != null && mb != null) {
    final c = int.parse(ma.group(1)!).compareTo(int.parse(mb.group(1)!));
    if (c != 0) return c;
    return int.parse(ma.group(2)!).compareTo(int.parse(mb.group(2)!));
  }
  if (ma != null) return -1;
  if (mb != null) return 1;
  return a.compareTo(b);
}

int compararBaseline(BaselineLida a, BaselineLida b) {
  final c = a.pidKey.compareTo(b.pidKey);
  return c != 0 ? c : compararContexto(a.contexto, b.contexto);
}

/// `<perfil>.json` de um braço: sessão exportada, baselines do veículo ao
/// fim das onze sessões e anomalias da sessão exportada.
class Exportacao {
  Exportacao.fromJson(this.perfil, Map<String, dynamic> j)
      : sessaoId = (j['sessao'] as Map<String, dynamic>)['id'] as int,
        iniciadaEm = lerInstante(
          (j['sessao'] as Map<String, dynamic>)['iniciada_em'] as String,
        ),
        duracaoS = (j['sessao'] as Map<String, dynamic>)['duracao_s'] as int?,
        origem = (j['sessao'] as Map<String, dynamic>)['origem'] as String,
        baselines = [
          for (final b in j['baselines'] as List<dynamic>)
            BaselineLida.fromJson(b as Map<String, dynamic>),
        ]..sort(compararBaseline),
        anomalias = [
          for (final a in j['anomalias'] as List<dynamic>)
            AnomaliaLida.fromJson(a as Map<String, dynamic>),
        ]..sort(AnomaliaLida.comparar);

  final String perfil;
  final int sessaoId;
  final DateTime iniciadaEm;
  final int? duracaoS;
  final String origem;
  final List<BaselineLida> baselines;
  final List<AnomaliaLida> anomalias;

  /// Segundos desde o início da sessão exportada. O instante absoluto é
  /// uma data sintética fixa; o relativo é o que diz algo. As amostras são
  /// de 1 em 1 s, então a truncagem de `inSeconds` não perde nada.
  int segundos(DateTime ts) => ts.difference(iniciadaEm).inSeconds;

  bool verdadeiroPositivo(AnomaliaLida a) =>
      perfil == perfilFalha && pidsDaFalha.contains(a.pidKey);

  List<BaselineLida> get abaixoDoMinimo =>
      [for (final b in baselines) if (b.n < minSamplesForEvaluation) b];

  int get baselinesEmGrupo =>
      baselines.where((b) => ehGrupo(b.contexto)).length;

  BaselineLida? baseline(String pidKey, String contexto) {
    for (final b in baselines) {
      if (b.pidKey == pidKey && b.contexto == contexto) return b;
    }
    return null;
  }

  Set<String> get contextosComBaseline => {for (final b in baselines) b.contexto};
}

class Ativacao {
  Ativacao.fromJson(Map<String, dynamic> j)
      : sessoesUsadas = j['sessoes_usadas'] as int,
        ciclosExcluidos = j['ciclos_excluidos'] as int,
        leiturasMigradas = j['leituras_migradas'] as int,
        baselinesMigradas = j['baselines_migradas'] as int;

  final int sessoesUsadas;
  final int ciclosExcluidos;
  final int leiturasMigradas;
  final int baselinesMigradas;
}

class VariavelLida {
  VariavelLida.fromJson(Map<String, dynamic> j)
      : pidKey = j['pid_key'] as String,
        escala = numero(j['escala']),
        teto = (j['teto'] as num?)?.toDouble();

  final String pidKey;
  final double escala;
  final double? teto;
}

class CandidatoLido {
  CandidatoLido.fromJson(Map<String, dynamic> j)
      : k = j['k'] as int,
        silhueta = (j['silhueta'] as num?)?.toDouble(),
        menorParticipacao = numero(j['menor_participacao']),
        viavel = j['viavel'] as bool;

  final int k;
  final double? silhueta;
  final double menorParticipacao;
  final bool viavel;
}

/// `ContextModel.toJson` relido sem o app.
class ModeloLido {
  ModeloLido.fromJson(Map<String, dynamic> j)
      : versao = j['versao'] as int,
        variaveis = [
          for (final f in j['features'] as List<dynamic>)
            VariavelLida.fromJson(f as Map<String, dynamic>),
        ],
        centroides = [
          for (final c in j['centroides'] as List<dynamic>)
            [for (final v in c as List<dynamic>) numero(v)],
        ],
        raios = [for (final v in j['raios'] as List<dynamic>) numero(v)],
        participacao = [
          for (final v in j['participacao'] as List<dynamic>) numero(v),
        ],
        silhueta = numero(j['silhueta']),
        candidatos = [
          for (final c in j['candidatos'] as List<dynamic>)
            CandidatoLido.fromJson(c as Map<String, dynamic>),
        ]..sort((a, b) => a.k.compareTo(b.k)),
        pontosTreino = j['pontos_treino'] as int;

  final int versao;
  final List<VariavelLida> variaveis;

  /// Normalizados (valor / escala), em ordem canônica.
  final List<List<double>> centroides;
  final List<double> raios;
  final List<double> participacao;
  final double silhueta;
  final List<CandidatoLido> candidatos;
  final int pontosTreino;

  int get k => centroides.length;

  String rotulo(int indice) => 'g${versao}_$indice';

  int indiceVariavel(String pidKey) {
    for (var d = 0; d < variaveis.length; d++) {
      if (variaveis[d].pidKey == pidKey) return d;
    }
    return -1;
  }
}

class PorSessao {
  PorSessao.fromJson(Map<String, dynamic> j)
      : sessao = j['sessao'] as int,
        perfil = j['perfil'] as String,
        emGrupo = j['leituras_em_grupo'] as int,
        novidade = j['fallback_novidade'] as int,
        semDados = j['fallback_sem_dados'] as int;

  final int sessao;
  final String perfil;
  final int emGrupo;
  final int novidade;
  final int semDados;

  int get total => emGrupo + novidade + semDados;
}

/// `<perfil>.modelo.json`, escrito por `tool/gerar_sessoes.dart` nos
/// braços de agrupamento.
class RelatorioModelo {
  RelatorioModelo.fromJson(Map<String, dynamic> j)
      : estrategia = j['estrategia'] as String,
        sessoesParaTreino = j['sessoes_para_treino'] as int,
        sessaoAtivacao = j['sessao_ativacao'] as int?,
        ativacao = j['ativacao'] == null
            ? null
            : Ativacao.fromJson(j['ativacao'] as Map<String, dynamic>),
        modelo = j['modelo'] == null
            ? null
            : ModeloLido.fromJson(j['modelo'] as Map<String, dynamic>),
        centroidesFisicos = j['centroides_fisicos'] == null
            ? null
            : [
                for (final c in j['centroides_fisicos'] as List<dynamic>)
                  [for (final v in c as List<dynamic>) numero(v)],
              ],
        sessaoExportada = j['sessao_exportada'] as int,
        porSessao = [
          for (final s in j['por_sessao'] as List<dynamic>)
            PorSessao.fromJson(s as Map<String, dynamic>),
        ]..sort((a, b) => a.sessao.compareTo(b.sessao));

  final String estrategia;
  final int sessoesParaTreino;
  final int? sessaoAtivacao;
  final Ativacao? ativacao;
  final ModeloLido? modelo;
  final List<List<double>>? centroidesFisicos;
  final int sessaoExportada;
  final List<PorSessao> porSessao;

  /// Centróide em unidade de engenharia. Usa o que o gerador gravou; se
  /// faltar, desfaz a escala aqui (o teto não se desfaz: o centróide já
  /// está dentro dele).
  List<double> centroideFisico(int indice) {
    final gravados = centroidesFisicos;
    if (gravados != null && indice < gravados.length) return gravados[indice];
    final m = modelo!;
    return [
      for (var d = 0; d < m.variaveis.length; d++)
        m.centroides[indice][d] * m.variaveis[d].escala,
    ];
  }

  PorSessao? sessao(int id) {
    for (final s in porSessao) {
      if (s.sessao == id) return s;
    }
    return null;
  }
}

/// O que o CSV da sessão exportada diz que o JSON não diz: em que contexto
/// cada instante caiu, e a faixa das variáveis que definem o contexto.
class ResumoCsv {
  ResumoCsv({
    required this.instantesPorContexto,
    required this.instantesMistos,
    required this.faixas,
  });

  /// Instantes de amostragem (ts distintos) por contexto. O contexto do
  /// instante é o da primeira linha com aquele ts; [instantesMistos] conta
  /// os instantes em que as linhas discordam, o que não deveria acontecer
  /// (o agendador classifica o ciclo inteiro no mesmo instante).
  final Map<String, int> instantesPorContexto;
  final int instantesMistos;
  final Map<String, (double, double)> faixas;
}

/// PIDs cuja faixa na sessão entra no relatório: as entradas do contexto
/// da regra e do agrupamento.
const List<String> pidsComFaixa = [
  'vehicle_speed',
  'engine_rpm',
  'engine_load',
  'run_time_since_start',
  'coolant_temp',
];

/// Divide uma linha CSV respeitando aspas (o `ListToCsvConverter` do app
/// só as usa quando o campo tem vírgula, aspas ou quebra de linha).
List<String> dividirCsv(String linha) {
  final campos = <String>[];
  final atual = StringBuffer();
  var entreAspas = false;
  for (var i = 0; i < linha.length; i++) {
    final ch = linha[i];
    if (entreAspas) {
      if (ch == '"') {
        if (i + 1 < linha.length && linha[i + 1] == '"') {
          atual.write('"');
          i++;
        } else {
          entreAspas = false;
        }
      } else {
        atual.write(ch);
      }
    } else if (ch == '"') {
      entreAspas = true;
    } else if (ch == ',') {
      campos.add(atual.toString());
      atual.clear();
    } else {
      atual.write(ch);
    }
  }
  campos.add(atual.toString());
  return campos;
}

ResumoCsv? lerCsv(File arquivo) {
  if (!arquivo.existsSync()) return null;
  final linhas = const LineSplitter().convert(arquivo.readAsStringSync());
  if (linhas.isEmpty) return null;
  final cabecalho = dividirCsv(linhas.first);
  final iTs = cabecalho.indexOf('ts');
  final iPid = cabecalho.indexOf('pid_key');
  final iValor = cabecalho.indexOf('valor');
  final iCtx = cabecalho.indexOf('contexto');
  if (iTs < 0 || iPid < 0 || iValor < 0 || iCtx < 0) return null;

  final contextoDoInstante = <String, String>{};
  final mistos = <String>{};
  final faixas = <String, (double, double)>{};
  for (var i = 1; i < linhas.length; i++) {
    if (linhas[i].isEmpty) continue;
    final campos = dividirCsv(linhas[i]);
    if (campos.length <= iCtx) continue;
    final ts = campos[iTs];
    final ctx = campos[iCtx];
    final anterior = contextoDoInstante[ts];
    if (anterior == null) {
      contextoDoInstante[ts] = ctx;
    } else if (anterior != ctx) {
      mistos.add(ts);
    }
    final pid = campos[iPid];
    if (pidsComFaixa.contains(pid)) {
      final v = double.tryParse(campos[iValor]);
      if (v != null) {
        final f = faixas[pid];
        faixas[pid] = f == null
            ? (v, v)
            : (math.min(f.$1, v), math.max(f.$2, v));
      }
    }
  }
  final porContexto = <String, int>{};
  for (final ctx in contextoDoInstante.values) {
    porContexto.update(ctx, (n) => n + 1, ifAbsent: () => 1);
  }
  return ResumoCsv(
    instantesPorContexto: porContexto,
    instantesMistos: mistos.length,
    faixas: faixas,
  );
}

/// Tudo o que foi possível ler de um perfil num braço.
class Carga {
  Carga({
    required this.braco,
    required this.perfil,
    required this.arquivo,
    this.exp,
    this.falta,
    this.modelo,
    this.faltaModelo,
    this.csv,
  });

  final Braco braco;
  final String perfil;
  final String arquivo;
  final Exportacao? exp;

  /// Por que [exp] é nulo.
  final String? falta;
  final RelatorioModelo? modelo;
  final String? faltaModelo;
  final ResumoCsv? csv;
}

/// Lê um JSON; devolve o mapa ou o motivo de não ter lido. Um arquivo que
/// está sendo escrito pelo gerador neste instante aparece como ilegível, e
/// não derruba o relatório.
(Map<String, dynamic>?, String?) lerJson(File f) {
  if (!f.existsSync()) return (null, naoGerado);
  try {
    return (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>, null);
  } on FormatException catch (e) {
    stderr.writeln('ilegível: ${f.path}: ${e.message}');
    return (null, '$naoGerado (arquivo ilegível — incompleto?)');
  }
}

Carga carregar(String base, Braco braco, String perfil) {
  final dir = braco.diretorio(base);
  final caminho = '$dir/$perfil.json';
  final (json, falta) = lerJson(File(caminho));
  Exportacao? exp;
  var motivo = falta;
  if (json != null) {
    try {
      exp = Exportacao.fromJson(perfil, json);
    } on TypeError catch (e) {
      stderr.writeln('formato inesperado: $caminho: $e');
      motivo = '$naoGerado (formato inesperado)';
    }
  }

  RelatorioModelo? modelo;
  String? faltaModelo;
  if (braco.agrupamento) {
    final (jm, fm) = lerJson(File('$dir/$perfil.modelo.json'));
    faltaModelo = fm;
    if (jm != null) {
      try {
        modelo = RelatorioModelo.fromJson(jm);
      } on TypeError catch (e) {
        stderr.writeln('formato inesperado: $dir/$perfil.modelo.json: $e');
        faltaModelo = '$naoGerado (formato inesperado)';
      }
    }
  }

  return Carga(
    braco: braco,
    perfil: perfil,
    arquivo: caminho,
    exp: exp,
    falta: exp == null ? (motivo ?? naoGerado) : null,
    modelo: modelo,
    faltaModelo: faltaModelo,
    csv: exp == null ? null : lerCsv(File('$dir/$perfil.csv')),
  );
}

/// Confere [minSamplesForEvaluation] contra o código do app. Devolve o
/// texto que o relatório usa para dizer se a conferência aconteceu.
String conferirMinimoNoCodigo() {
  final f = File(fonteMinimo);
  if (!f.existsSync()) {
    return 'não conferido: `$fonteMinimo` não foi encontrado a partir do '
        'diretório atual';
  }
  final m = RegExp(r'const\s+int\s+minSamplesForEvaluation\s*=\s*(\d+)\s*;')
      .firstMatch(f.readAsStringSync());
  if (m == null) {
    stderr.writeln('minSamplesForEvaluation não encontrado em $fonteMinimo');
    exit(1);
  }
  final noCodigo = int.parse(m.group(1)!);
  if (noCodigo != minSamplesForEvaluation) {
    stderr.writeln(
      'minSamplesForEvaluation diverge: $noCodigo em $fonteMinimo, '
      '$minSamplesForEvaluation aqui. Atualize este script.',
    );
    exit(1);
  }
  return 'conferido contra `$fonteMinimo`';
}

// ---------------------------------------------------------------------------
// Métricas
// ---------------------------------------------------------------------------

class ContagemAnomalias {
  ContagemAnomalias(Exportacao exp) {
    for (final a in exp.anomalias) {
      final vp = exp.verdadeiroPositivo(a);
      if (vp && a.pontual) vpPontual++;
      if (vp && !a.pontual) vpTendencia++;
      if (!vp && a.pontual) fpPontual++;
      if (!vp && !a.pontual) fpTendencia++;
      if (!vp) pidsFp.add(a.pidKey);
    }
  }

  int vpPontual = 0;
  int vpTendencia = 0;
  int fpPontual = 0;
  int fpTendencia = 0;
  final Set<String> pidsFp = {};

  int get fp => fpPontual + fpTendencia;
  int get vp => vpPontual + vpTendencia;
}

/// Como um parâmetro da falha foi detectado numa sessão.
class DeteccaoPid {
  DeteccaoPid(this.exp, this.pidKey) {
    for (final a in exp.anomalias) {
      if (a.pidKey != pidKey) continue;
      // [Exportacao.anomalias] já está na ordem total: o primeiro que
      // aparece é o mais cedo, e o `>` estrito mantém o mais cedo num
      // empate de |z|.
      if (a.pontual) {
        primeira ??= a;
        ocorrenciasPontuais++;
        marcos.putIfAbsent(a.severidade, () => a);
        final m = maiorPontual;
        if (m == null || a.z.abs() > m.z.abs()) maiorPontual = a;
      } else {
        tendencia ??= a;
      }
    }
  }

  final Exportacao exp;
  final String pidKey;

  /// Primeira anomalia PONTUAL do parâmetro, de qualquer severidade — o
  /// instante em que o usuário é avisado durante a sessão.
  ///
  /// A de tendência fica de fora de propósito: ela só é emitida no
  /// fechamento da sessão (§12.5, `finalizeSession`), mas é gravada com o
  /// `ts` da última leitura daquele `(parâmetro, contexto)` na sessão. Num
  /// grupo que só cobre a primeira metade da sessão, esse `ts` é de antes
  /// da primeira anomalia pontual — e contá-la como "primeira detecção"
  /// anunciaria um alerta que ninguém viu naquele instante.
  AnomaliaLida? primeira;

  /// Primeira anomalia PONTUAL em cada severidade. A de tendência sai do
  /// fechamento da sessão (§12.5) com severidade própria, e misturá-la
  /// aqui faria o marco dizer "quando a EWMA fechou", não "quando o
  /// Z-score cruzou o limiar".
  final Map<String, AnomaliaLida> marcos = {};
  AnomaliaLida? maiorPontual;
  AnomaliaLida? tendencia;
  int ocorrenciasPontuais = 0;

  bool get detectado => primeira != null || tendencia != null;

  int? instante(AnomaliaLida? a) => a == null ? null : exp.segundos(a.ts);
}

/// Critério a critério, o alvo contra a referência na detecção do
/// superaquecimento. Qualquer critério pior entra em [pioras], e basta um
/// para o veredito ser "piorou" — é o que impede de escolher o recorte
/// favorável.
class ComparacaoDeteccao {
  ComparacaoDeteccao(Exportacao ref, Exportacao alvo, String rotuloRef) {
    for (final pid in pidsDaFalha) {
      final r = DeteccaoPid(ref, pid);
      final a = DeteccaoPid(alvo, pid);
      final pior = <String>[];
      final melhor = <String>[];
      if (r.detectado && !a.detectado) {
        pior.add('não detectado (a $rotuloRef detectou'
            '${r.primeira == null ? ' só por tendência' : ' aos ${r.instante(r.primeira)} s'})');
      } else if (!r.detectado && a.detectado) {
        melhor.add('detectado'
            '${a.primeira == null ? ' só por tendência' : ' aos ${a.instante(a.primeira)} s'} '
            '(a $rotuloRef não detectou)');
      } else if (r.detectado) {
        void instante(String marco, int? ir, int? ia) {
          if (ir != null && ia == null) {
            pior.add('sem $marco (a $rotuloRef teve aos $ir s)');
          } else if (ir == null && ia != null) {
            melhor.add('$marco aos $ia s (a $rotuloRef não teve)');
          } else if (ir != null && ia != null && ia != ir) {
            (ia > ir ? pior : melhor).add('$marco aos $ia s contra $ir s '
                '(${(ia - ir).abs()} s mais ${ia > ir ? 'tarde' : 'cedo'})');
          }
        }

        instante('1ª anomalia pontual', r.instante(r.primeira), a.instante(a.primeira));
        for (final (sev, rotulo) in severidades) {
          instante('1ª pontual $rotulo', r.instante(r.marcos[sev]),
              a.instante(a.marcos[sev]));
        }

        final zr = r.maiorPontual?.z.abs();
        final za = a.maiorPontual?.z.abs();
        if (zr != null && za != null) {
          // Comparado com a precisão impressa: uma diferença na 12ª casa
          // não é "|z| menor" para quem lê a tabela.
          final cr = arred2(zr);
          final ca = arred2(za);
          if (ca != cr) {
            (ca < cr ? pior : melhor)
                .add('maior |z| pontual ${n2(za)} contra ${n2(zr)}');
          }
        }

        if (r.tendencia != null && a.tendencia == null) {
          pior.add('sem anomalia de tendência (§12.5), que a $rotuloRef '
              'registrou');
        } else if (r.tendencia == null && a.tendencia != null) {
          melhor.add('anomalia de tendência (§12.5) que a $rotuloRef não '
              'registrou');
        }
      }
      if (pior.isNotEmpty) pioras.add('`$pid` — ${pior.join(', ')}');
      if (melhor.isNotEmpty) melhoras.add('`$pid` — ${melhor.join(', ')}');
    }
  }

  /// Um item por parâmetro da falha, com os critérios em que ficou pior.
  final List<String> pioras = [];

  /// Idem, os critérios em que ficou melhor.
  final List<String> melhoras = [];
}

/// Falso positivo do catalisador numa sessão: todas as anomalias do PID,
/// pontuais e de tendência (nenhum perfil tem defeito no catalisador).
class FalsoPositivoCatalisador {
  FalsoPositivoCatalisador(this.exp) {
    for (final a in exp.anomalias) {
      if (a.pidKey != pidCatalisador) continue;
      itens.add(a);
      if (!a.pontual) tendencias++;
      final m = maior;
      if (m == null || a.z.abs() > m.z.abs()) maior = a;
    }
  }

  final Exportacao exp;
  final List<AnomaliaLida> itens = [];
  int tendencias = 0;
  AnomaliaLida? maior;

  int get ocorrencias => itens.length;

  String get janela => itens.isEmpty
      ? '—'
      : '${exp.segundos(itens.first.ts)}–${exp.segundos(itens.last.ts)} s';

  List<String> get contextos =>
      {for (final a in itens) a.contexto}.toList()..sort(compararContexto);
}

String veredito(int regra, int alvo) =>
    alvo < regra ? 'diminuiu' : (alvo > regra ? 'aumentou' : 'ficou igual');

// ---------------------------------------------------------------------------
// Formatação
// ---------------------------------------------------------------------------

double arred2(double v) => (v * 100).roundToDouble() / 100;
String n1(double v) => v.toStringAsFixed(1);
String n2(double v) => v.toStringAsFixed(2);
String n3(double v) => v.toStringAsFixed(3);
String pct(int parte, int total) =>
    total == 0 ? '—' : '${(100 * parte / total).toStringAsFixed(1)}%';
String pctFracao(double f) => '${(100 * f).toStringAsFixed(1)}%';

String codigo(String s) => '`$s`';

String lista(Iterable<String> itens) {
  final l = itens.toList()..sort();
  return l.isEmpty ? 'nenhum' : l.map(codigo).join(', ');
}

String listaContextos(Iterable<String> itens) {
  final l = itens.toList()..sort(compararContexto);
  return l.isEmpty ? '—' : l.map(codigo).join(', ');
}

/// Junta itens com vírgula e "e" no último.
String juntar(List<String> itens) {
  if (itens.isEmpty) return '';
  if (itens.length == 1) return itens.first;
  return '${itens.sublist(0, itens.length - 1).join(', ')} e ${itens.last}';
}

// ---------------------------------------------------------------------------
// Relatório
// ---------------------------------------------------------------------------

class Relatorio {
  Relatorio(this.base, this.dados, this.conferenciaMinimo);

  final String base;

  /// braço → perfil → carga.
  final Map<String, Map<String, Carga>> dados;
  final String conferenciaMinimo;
  final StringBuffer buf = StringBuffer();

  Carga carga(Braco b, String perfil) => dados[b.id]![perfil]!;
  Exportacao? exp(Braco b, String perfil) => carga(b, perfil).exp;

  bool gerado(Braco b) => perfis.any((p) => exp(b, p) != null);

  /// Referência das comparações: a regra atual; se ela não estiver lá
  /// para o perfil, a regra de antes da correção, dito explicitamente.
  (Exportacao, Braco)? referencia(String perfil) {
    final r = exp(bracoRegra, perfil);
    if (r != null) return (r, bracoRegra);
    final a = exp(bracoRegraAntes, perfil);
    if (a != null) return (a, bracoRegraAntes);
    return null;
  }

  void l([String s = '']) => buf.writeln(s);

  /// Cabeçalho de tabela com uma coluna por braço.
  void cabecalhoBracos(List<String> primeiras) {
    l('| ${primeiras.join(' | ')} | '
        '${bracos.map((b) => b.rotulo).join(' | ')} |');
    l('|${List.filled(primeiras.length, '---').join('|')}|'
        '${List.filled(bracos.length, '--:').join('|')}|');
  }

  void linhaBracos(List<String> primeiras, String Function(Exportacao e) cel,
      String perfil) {
    l('| ${primeiras.join(' | ')} | ${bracos.map((b) {
      final e = exp(b, perfil);
      return e == null ? naoGerado : cel(e);
    }).join(' | ')} |');
  }

  String gerar() {
    _cabecalho();
    _protocolo();
    _hipoteses();
    _resultado();
    _baselines();
    _anomalias();
    _superaquecimento();
    _catalisador();
    _antesDepois();
    _modelos();
    _contextosNaSessao();
    _limites();
    return buf.toString();
  }

  // -- cabeçalho ----------------------------------------------------------

  void _cabecalho() {
    l('# Contexto operacional — regra fixa × agrupamento');
    l();
    final origens = <String>{
      for (final b in bracos)
        for (final p in perfis)
          if (exp(b, p) != null) exp(b, p)!.origem,
    }.toList()
      ..sort();
    l('> **Dados simulados.** Nenhuma medição deste documento veio de um '
        'veículo real. As sessões foram produzidas pelo simulador '
        '`MockVehicle` (§13) e gravadas com origem '
        '${origens.isEmpty ? '—' : origens.map((o) => '`"$o"`').join(', ')}, '
        'como o app marca qualquer coleta que não venha de hardware (RF21).');
    l();
    l('Gerado por `tool/comparar_contexto.dart` a partir dos arquivos de '
        '`$base/sessoes/`, exportados por `tool/gerar_sessoes.dart` com os '
        'mesmos formatadores do botão de exportar viagem (RF20). Nenhum número '
        'nem conclusão deste relatório foi digitado à mão: rodar de novo sobre '
        'outros dados muda o texto junto.');
    l();
  }

  // -- 1. protocolo -------------------------------------------------------

  void _protocolo() {
    l('## 1. O que está sendo comparado');
    l();
    l('O contexto operacional decide em qual baseline `(parâmetro, contexto)` '
        'cada leitura entra (§12.2). A regra fixa usa quatro compartimentos '
        '(velocidade e temperatura de arrefecimento); o agrupamento aprende os '
        'compartimentos de cada veículo por k-means depois de '
        '${_sessoesParaTreino() ?? 'algumas'} sessões encerradas, migra o '
        'histórico para eles e deixa a regra como recurso quando um ponto é '
        'novidade para o modelo ou falta uma variável. Todo o resto — '
        'simulador, sessões, ordem de leitura, detector — é o mesmo nos '
        'braços.');
    l();
    l('| braço | classificador | arquivos | situação |');
    l('|---|---|---|---|');
    for (final b in bracos) {
      final presentes = [for (final p in perfis) if (exp(b, p) != null) p];
      final ausentes = [for (final p in perfis) if (exp(b, p) == null) p];
      final situacao = presentes.isEmpty
          ? naoGerado
          : ausentes.isEmpty
              ? '${perfis.length} de ${perfis.length} perfis'
              : '${presentes.length} de ${perfis.length} perfis — '
                  '$naoGerado: ${ausentes.map(codigo).join(', ')}';
      l('| ${b.rotulo} | ${b.descricao} | `${b.diretorio(base)}/` | $situacao |');
    }
    l();
    l('Perfis: ${perfis.map(codigo).join(', ')}. Cada perfil roda num veículo '
        'próprio, com as sessões de aquecimento da referência e depois as de '
        'avaliação do perfil; a última é a exportada. O perfil `$perfilFalha` '
        'usa `normal` como referência: a baseline é o histórico saudável do '
        'veículo.');
    l();
    l('**Verdadeiro e falso positivo.** A falha de `$perfilFalha` move '
        'exatamente ${pidsDaFalha.map(codigo).join(' e ')} (o simulador deriva '
        'o óleo do arrefecimento). Nesse perfil, só anomalia desses dois é '
        'verdadeiro positivo (VP); qualquer outro parâmetro acusado é falso '
        'positivo (FP). Nos perfis sem defeito, toda anomalia é FP. Pontual '
        '(Z-score, §12.4) e tendência (EWMA, §12.5) são contados à parte.');
    l();
    l('**Instantes** são segundos desde `iniciada_em` da sessão exportada. O '
        'app grava os instantes sem fuso; aqui eles são lidos como UTC, para '
        'a diferença não depender do fuso da máquina que roda o script.');
    l();
  }

  int? _sessoesParaTreino() {
    for (final b in bracosAgrupamento) {
      for (final p in perfis) {
        final m = carga(b, p).modelo;
        if (m != null) return m.sessoesParaTreino;
      }
    }
    return null;
  }

  // -- 2. hipóteses -------------------------------------------------------

  void _hipoteses() {
    l('## 2. Hipóteses registradas antes de rodar');
    l();
    l('Escritas antes de existir qualquer resultado do agrupamento, e mantidas '
        'aqui como texto fixo para que o resultado seja lido contra elas — não '
        'o contrário. A variante `agrupamento_ect` também foi declarada antes, '
        'como secundária: mede o efeito de pôr a temperatura de arrefecimento '
        'no agrupamento, não substitui o conjunto principal.');
    l();
    l('1. **Sessões de 900 s ficam inteiras no aquecimento.** Nenhuma sessão '
        'dura o bastante para o tempo desde a partida chegar ao teto da '
        'variável; toda leitura carrega a fase de aquecimento como coordenada.');
    l('2. **No perfil `normal`, velocidade, rotação e carga são constantes**, e '
        'o agrupamento deve fatiar o tempo desde a partida: os grupos serão '
        'fases do aquecimento, não regimes de condução.');
    l('3. **A fatia fria deve ter σ grande para o catalisador.** O grupo do '
        'começo da sessão junta o catalisador a 22 °C e subindo; o desvio '
        'padrão dessa baseline fica grande, e o detector fica cego a um '
        'catalisador frio de verdade.');
    l('4. **A detecção do superaquecimento pode mudar de instante**, porque o '
        'σ do arrefecimento na fatia em que a falha cai muda em relação ao σ '
        'de `parado_quente` da regra.');
    l();
  }

  // -- 3. resultado -------------------------------------------------------

  void _resultado() {
    l('## 3. Resultado');
    l();
    l('Conclusões derivadas das tabelas das seções seguintes.');
    l();

    // 3.1 detecção
    l('### 3.1 Detecção do superaquecimento');
    l();
    final ref = referencia(perfilFalha);
    for (final b in bracosAgrupamento) {
      final alvo = exp(b, perfilFalha);
      final nome = b == bracoAgrupamento
          ? 'O agrupamento'
          : 'A variante com arrefecimento (`agrupamento_ect`)';
      if (alvo == null) {
        l('- **${b.rotulo}:** $naoGerado para `$perfilFalha` — sem veredito.');
        continue;
      }
      if (ref == null) {
        l('- **${b.rotulo}:** sem referência — nenhum braço da regra foi '
            'gerado para `$perfilFalha`.');
        continue;
      }
      final (refExp, refBraco) = ref;
      final rotuloRef = refBraco == bracoRegra ? 'regra' : 'regra (antes da '
          'correção, porque a regra atual não foi gerada)';
      final cmp = ComparacaoDeteccao(refExp, alvo, 'regra');
      if (cmp.pioras.isNotEmpty) {
        l('- **$nome PIOROU a detecção da falha.** Contra a $rotuloRef: '
            '${cmp.pioras.join('; ')}.'
            '${cmp.melhoras.isEmpty ? '' : ' Houve critério com número '
                'melhor (${cmp.melhoras.join('; ')}); fica registrado por '
                'completude e não muda o veredito: bastou um critério pior.'}');
      } else if (cmp.melhoras.isNotEmpty) {
        l('- **$nome melhorou a detecção da falha** em todo critério em que '
            'houve diferença, contra a $rotuloRef: '
            '${cmp.melhoras.join('; ')}. Nenhum critério piorou.');
      } else {
        l('- **$nome deixou a detecção da falha igual** à da $rotuloRef: '
            'mesmos instantes (primeira anomalia e cada severidade), mesmo '
            'maior |z| pontual e mesma presença de tendência nos dois '
            'parâmetros.');
      }
    }
    l();
    l('Critérios, por parâmetro da falha: se foi detectado; instante da '
        'primeira anomalia e da primeira de cada severidade; maior |z| pontual '
        '(com duas casas, a precisão da tabela); e se houve anomalia de '
        'tendência. Qualquer um pior basta para "piorou".');
    l();

    // 3.2 falso positivo
    l('### 3.2 Falso positivo');
    l();
    for (final b in bracosAgrupamento) {
      if (!gerado(b)) {
        l('- **${b.rotulo}:** $naoGerado.');
        continue;
      }
      final porPerfil = <String>[];
      var totalRegra = 0;
      var totalAlvo = 0;
      var fpRegra = 0;
      var fpAlvo = 0;
      final comparados = <String>[];
      final novos = <String>{};
      for (final p in perfis) {
        final alvo = exp(b, p);
        final ref = exp(bracoRegra, p);
        if (alvo == null || ref == null) {
          porPerfil.add('`$p` sem comparação '
              '(${alvo == null ? b.rotulo : 'regra'}: $naoGerado)');
          continue;
        }
        comparados.add(p);
        final cr = FalsoPositivoCatalisador(ref).ocorrencias;
        final ca = FalsoPositivoCatalisador(alvo).ocorrencias;
        totalRegra += cr;
        totalAlvo += ca;
        porPerfil.add('`$p` ${veredito(cr, ca)} ($cr → $ca)');
        final ar = ContagemAnomalias(ref);
        final aa = ContagemAnomalias(alvo);
        fpRegra += ar.fp;
        fpAlvo += aa.fp;
        novos.addAll(aa.pidsFp.difference(ar.pidsFp));
      }
      l('- **${b.rotulo} — `$pidCatalisador`:** ${porPerfil.join('; ')}.'
          '${comparados.isEmpty ? '' : ' ${comparados.length == 1 ? 'No '
              'único perfil comparado' : 'No total dos ${comparados.length} '
              'perfis comparados'}, o falso positivo do catalisador '
              '**${veredito(totalRegra, totalAlvo)}** ($totalRegra → '
              '$totalAlvo ocorrências).'}');
      if (comparados.isNotEmpty) {
        l('- **${b.rotulo} — falso positivo de qualquer parâmetro:** '
            '**${veredito(fpRegra, fpAlvo)}** ($fpRegra → $fpAlvo, somando '
            '${comparados.map(codigo).join(', ')}). '
            '${novos.isEmpty ? 'Nenhum parâmetro passou a ser acusado que a '
                'regra não acusava.' : 'Parâmetros acusados pelo '
                '${b.rotulo} e não pela regra no mesmo perfil: '
                '${lista(novos)} — falso positivo **novo**, criado pelo '
                'agrupamento.'}');
      }
    }
    l();
    l('O veredito do catalisador compara o número de ocorrências (anomalias '
        'registradas do PID na sessão exportada) com o da regra no mesmo '
        'perfil. Janela e maior |z| estão na seção 7.');
    l();

    // 3.3 pares abaixo do mínimo
    l('### 3.3 Pares `(parâmetro, contexto)` abaixo do mínimo');
    l();
    final linhas = <String>[];
    for (final p in perfis) {
      final a = exp(bracoRegraAntes, p);
      final d = exp(bracoRegra, p);
      if (a == null || d == null) continue;
      final sa = {for (final x in a.abaixoDoMinimo) x.par};
      final sd = {for (final x in d.abaixoDoMinimo) x.par};
      if (sa.isEmpty && sd.isEmpty) continue;
      linhas.add('`$p`: ${sa.length} antes, ${sd.length} depois '
          '(${sa.difference(sd).length} sumiram, '
          '${sd.difference(sa).length} surgiram)');
    }
    final semPar = [
      for (final p in perfis)
        if (exp(bracoRegraAntes, p) == null || exp(bracoRegra, p) == null) p,
    ];
    if (semPar.isNotEmpty) {
      l('- **Regra antes × depois da correção do 1º ciclo:** sem comparação '
          'para ${semPar.map(codigo).join(', ')} — um dos dois braços da '
          'regra não foi gerado.');
    }
    if (linhas.isEmpty && semPar.length < perfis.length) {
      l('- **Regra antes × depois da correção do 1º ciclo:** nos perfis '
          'comparados, nenhum par abaixo de $minSamplesForEvaluation em nenhum '
          'dos dois.');
    } else if (linhas.isNotEmpty) {
      l('- **Regra antes × depois da correção do 1º ciclo:** '
          '${linhas.join('; ')}. A explicação está na seção 8.');
    }
    for (final b in bracosAgrupamento) {
      if (!gerado(b)) {
        l('- **${b.rotulo}:** $naoGerado.');
        continue;
      }
      final partes = <String>[];
      for (final p in perfis) {
        final e = exp(b, p);
        final r = exp(bracoRegra, p);
        if (e == null) continue;
        final noGrupo = e.abaixoDoMinimo.where((x) => ehGrupo(x.contexto)).length;
        partes.add('`$p` ${e.abaixoDoMinimo.length}'
            '${noGrupo == 0 ? '' : ' ($noGrupo em grupo)'}'
            '${r == null ? '' : ' contra ${r.abaixoDoMinimo.length} na regra'}');
      }
      l('- **${b.rotulo}:** ${partes.join('; ')}.');
    }
    l();

    // 3.4 hipóteses
    l('### 3.4 As hipóteses contra os dados');
    l();
    _h1();
    _h2();
    _h3();
    _h4();
    l();
  }

  void _h1() {
    final duracoes = <int>{
      for (final b in bracos)
        for (final p in perfis)
          if (exp(b, p)?.duracaoS != null) exp(b, p)!.duracaoS!,
    }.toList()
      ..sort();
    double? maiorRt;
    for (final b in bracos) {
      for (final p in perfis) {
        final f = carga(b, p).csv?.faixas['run_time_since_start'];
        if (f != null && (maiorRt == null || f.$2 > maiorRt)) maiorRt = f.$2;
      }
    }
    // O teto gravado no modelo é o EFETIVO: o menor entre o declarado e o
    // maior valor do treino (ClusterFeature.cap em
    // lib/domain/analysis/context_clustering.dart). A hipótese é sobre o
    // declarado — o efetivo, por construção, é alcançado pelo treino.
    double? tetoEfetivo;
    for (final b in bracosAgrupamento) {
      for (final p in perfis) {
        final m = carga(b, p).modelo?.modelo;
        if (m == null) continue;
        final i = m.indiceVariavel('run_time_since_start');
        if (i >= 0 && m.variaveis[i].teto != null) tetoEfetivo = m.variaveis[i].teto;
      }
    }
    final evidencia = 'Duração das sessões exportadas: '
        '${duracoes.isEmpty ? '—' : duracoes.map((d) => '$d s').join(', ')}. '
        'Maior `run_time_since_start` lido nos CSV: '
        '${maiorRt == null ? '—' : '${n1(maiorRt)} s'}. Teto declarado da '
        'variável: ${n1(tetoDeclaradoRunTime)} s; teto efetivo gravado no modelo '
        '(o menor entre o declarado e o maior valor do treino): '
        '${tetoEfetivo == null ? 'não lido (nenhum modelo gerado)' : '${n1(tetoEfetivo)} s'}.';
    final String status;
    if (maiorRt == null) {
      status = '**Não verificável ainda.**';
    } else if (maiorRt < tetoDeclaradoRunTime) {
      status = '**Confirmada:** nenhuma leitura chega ao teto declarado; a '
          'sessão inteira está dentro da fase que o tempo desde a partida '
          'distingue.';
    } else {
      status = '**Refutada:** há leitura no teto declarado ou acima dele.';
    }
    l('- **H1 (aquecimento).** $evidencia $status');
  }

  void _h2() {
    // Faixa bruta das variáveis de demanda no perfil normal, do braço que
    // tiver CSV (todos rodam o mesmo simulador).
    ResumoCsv? csv;
    for (final b in [bracoRegra, bracoRegraAntes, ...bracosAgrupamento]) {
      csv ??= carga(b, 'normal').csv;
    }
    final faixas = <String>[];
    for (final pid in ['vehicle_speed', 'engine_rpm', 'engine_load']) {
      final f = csv?.faixas[pid];
      if (f != null) faixas.add('`$pid` ${n1(f.$1)}–${n1(f.$2)}');
    }
    l('- **H2 (perfil `normal` fatiado pelo tempo).** Na sessão exportada do '
        'perfil `normal`: ${faixas.isEmpty ? 'CSV não disponível' : faixas.join(', ')}.');
    for (final b in bracosAgrupamento) {
      final m = carga(b, 'normal').modelo?.modelo;
      if (m == null) {
        l('  - ${b.rotulo}: **não verificável** — `normal.modelo.json`: '
            '$naoGerado.');
        continue;
      }
      // Separação entre centróides por variável, em unidades normalizadas:
      // a variável em que os grupos mais se afastam é a que o k-means
      // usou para cortar.
      final spreads = <(String, double, double)>[];
      for (var d = 0; d < m.variaveis.length; d++) {
        var lo = double.infinity;
        var hi = double.negativeInfinity;
        for (final c in m.centroides) {
          lo = math.min(lo, c[d]);
          hi = math.max(hi, c[d]);
        }
        spreads.add((m.variaveis[d].pidKey, hi - lo, (hi - lo) * m.variaveis[d].escala));
      }
      final ordenado = [...spreads]..sort((a, b) {
          final c = b.$2.compareTo(a.$2);
          return c != 0 ? c : a.$1.compareTo(b.$1);
        });
      final dominante = ordenado.first.$1;
      final texto = spreads
          .map((s) => '`${s.$1}` ${n2(s.$2)} (${n1(s.$3)} na unidade do PID)')
          .join(', ');
      l('  - ${b.rotulo}: k = ${m.k}; afastamento máximo entre centróides por '
          'variável, em unidades normalizadas (as que o k-means enxerga): '
          '$texto. Variável que mais separa os grupos: `$dominante`. '
          '${dominante == 'run_time_since_start' ? '**Confirmada.**' : '**Refutada'
              '${b == bracoAgrupamento ? '' : ' nesta variante'}:** o corte '
              'principal não é o tempo desde a partida.'}');
    }
  }

  void _h3() {
    l('- **H3 (σ do catalisador na fatia fria).**');
    final regraNormal = exp(bracoRegra, 'normal') ?? exp(bracoRegraAntes, 'normal');
    final bFrio = regraNormal?.baseline(pidCatalisador, 'parado_frio');
    for (final b in bracosAgrupamento) {
      final carg = carga(b, 'normal');
      final m = carg.modelo?.modelo;
      final e = carg.exp;
      if (m == null || e == null) {
        l('  - ${b.rotulo}: **não verificável** — '
            '`normal${e == null ? '' : '.modelo'}.json`: $naoGerado.');
        continue;
      }
      final iRt = m.indiceVariavel('run_time_since_start');
      if (iRt < 0) {
        l('  - ${b.rotulo}: **não verificável** — o modelo não usa '
            '`run_time_since_start`, então não há "fatia fria" definida.');
        continue;
      }
      var fria = 0;
      for (var c = 1; c < m.k; c++) {
        if (m.centroides[c][iRt] < m.centroides[fria][iRt]) fria = c;
      }
      final sigmas = <(int, BaselineLida?)>[
        for (var c = 0; c < m.k; c++) (c, e.baseline(pidCatalisador, m.rotulo(c))),
      ];
      final descr = sigmas.map((s) {
        final bl = s.$2;
        return '`${m.rotulo(s.$1)}` '
            '(${n1(carg.modelo!.centroideFisico(s.$1)[iRt])} s) '
            '${bl == null ? 'sem baseline' : 'μ = ${n1(bl.media)}, σ = ${n2(bl.sigma)}, n = ${bl.n}'}';
      }).join('; ');
      final bf = sigmas[fria].$2;
      final String status;
      if (bf == null) {
        status = '**Não verificável:** a fatia fria não tem baseline do '
            'catalisador.';
      } else {
        final maiorOutro = sigmas
            .where((s) => s.$1 != fria && s.$2 != null)
            .map((s) => s.$2!.sigma)
            .fold<double>(0, math.max);
        status = bf.sigma > maiorOutro
            ? '**Confirmada:** a fatia fria (`${m.rotulo(fria)}`) tem o maior σ '
                'do catalisador; ali uma leitura só vira anomalia a mais de '
                '3σ = ${n1(3 * bf.sigma)} °C da média do grupo.'
            : '**Refutada:** a fatia fria (`${m.rotulo(fria)}`) não tem o '
                'maior σ do catalisador.';
      }
      l('  - ${b.rotulo}: $descr. '
          '${bFrio == null ? '' : 'Na regra, `parado_frio`: μ = ${n1(bFrio.media)}, '
              'σ = ${n2(bFrio.sigma)}. '}$status');
    }
  }

  void _h4() {
    l('- **H4 (instante da detecção).**');
    final ref = referencia(perfilFalha);
    for (final b in bracosAgrupamento) {
      final alvo = exp(b, perfilFalha);
      if (alvo == null || ref == null) {
        l('  - ${b.rotulo}: **não verificável** — '
            '${alvo == null ? b.rotulo : 'regra'}: $naoGerado para '
            '`$perfilFalha`.');
        continue;
      }
      final partes = <String>[];
      var mudou = false;
      for (final pid in pidsDaFalha) {
        final r = DeteccaoPid(ref.$1, pid);
        final a = DeteccaoPid(alvo, pid);
        final ir = r.instante(r.primeira);
        final ia = a.instante(a.primeira);
        if (ir != ia) mudou = true;
        String desc(DeteccaoPid d, int? i) => d.primeira == null
            ? 'não detectado'
            : '$i s em `${d.primeira!.contexto}` com σ = '
                '${n2(d.primeira!.desvioPadrao)}';
        partes.add('`$pid`: ${ref.$2.rotulo} ${desc(r, ir)}; ${b.rotulo} '
            '${desc(a, ia)}');
      }
      l('  - ${b.rotulo}: ${partes.join(' · ')}. '
          '${mudou ? '**Confirmada: o instante mudou.** Se para melhor ou pior, '
              'é o veredito da seção 3.1.' : '**Não se confirmou:** o instante '
              'da primeira anomalia é o mesmo.'}');
    }
  }

  // -- 4. baselines -------------------------------------------------------

  void _baselines() {
    l('## 4. Baselines criadas e pares abaixo do mínimo');
    l();
    l('Baselines `(parâmetro, contexto)` do veículo ao fim das sessões, como '
        'exportadas. Nos braços de agrupamento, as baselines da regra ficam '
        'intactas depois da ativação (o recurso por novidade ou falta de dado '
        'depende delas), então o total é regra + grupo. Um par abaixo de '
        '`minSamplesForEvaluation = $minSamplesForEvaluation` '
        '($conferenciaMinimo) nunca é avaliado (§12.4, guarda 1): é um '
        'compartimento em que o detector está cego.');
    l();
    cabecalhoBracos(['perfil', 'medida']);
    for (final p in perfis) {
      linhaBracos([codigo(p), 'baselines'], (e) => '${e.baselines.length}', p);
      linhaBracos(['', 'em contexto da regra'],
          (e) => '${e.baselines.length - e.baselinesEmGrupo}', p);
      linhaBracos(['', 'em grupo do agrupamento'], (e) => '${e.baselinesEmGrupo}', p);
      linhaBracos(['', 'abaixo de $minSamplesForEvaluation'],
          (e) => '${e.abaixoDoMinimo.length}', p);
    }
    l();
    l('Quais são os pares abaixo do mínimo:');
    l();
    var algum = false;
    for (final p in perfis) {
      for (final b in bracos) {
        final e = exp(b, p);
        if (e == null || e.abaixoDoMinimo.isEmpty) continue;
        algum = true;
        l('- `$p` · ${b.rotulo}: '
            '${e.abaixoDoMinimo.map((x) => '`${x.par}` (n = ${x.n})').join(', ')}');
      }
    }
    if (!algum) l('- nenhum, em nenhum braço gerado.');
    l();
  }

  // -- 5. anomalias -------------------------------------------------------

  void _anomalias() {
    l('## 5. Anomalias: verdadeiro × falso positivo');
    l();
    l('Anomalias registradas na sessão exportada. VP só existe no perfil '
        '`$perfilFalha` e só para ${pidsDaFalha.map(codigo).join(' e ')}.');
    l();
    cabecalhoBracos(['perfil', 'medida']);
    for (final p in perfis) {
      linhaBracos([codigo(p), 'total'], (e) => '${e.anomalias.length}', p);
      linhaBracos(['', 'VP pontual'], (e) => '${ContagemAnomalias(e).vpPontual}', p);
      linhaBracos(['', 'VP tendência'], (e) => '${ContagemAnomalias(e).vpTendencia}', p);
      linhaBracos(['', 'FP pontual'], (e) => '${ContagemAnomalias(e).fpPontual}', p);
      linhaBracos(['', 'FP tendência'], (e) => '${ContagemAnomalias(e).fpTendencia}', p);
      linhaBracos(['', 'parâmetros com FP'], (e) => lista(ContagemAnomalias(e).pidsFp), p);
    }
    l();
    l('Por parâmetro, contexto e tipo, cada braço:');
    l();
    l('| perfil | braço | parâmetro | contexto | tipo | VP/FP | ocorrências | janela | maior \\|z\\| |');
    l('|---|---|---|---|---|---|--:|--:|--:|');
    for (final p in perfis) {
      for (final b in bracos) {
        final e = exp(b, p);
        if (e == null) continue;
        final grupos = <String, List<AnomaliaLida>>{};
        for (final a in e.anomalias) {
          grupos.putIfAbsent('${a.pidKey}|${a.contexto}|${a.tipo}', () => []).add(a);
        }
        final chaves = grupos.keys.toList()
          ..sort((x, y) {
            final ax = grupos[x]!.first;
            final ay = grupos[y]!.first;
            var c = ax.pidKey.compareTo(ay.pidKey);
            if (c != 0) return c;
            c = compararContexto(ax.contexto, ay.contexto);
            return c != 0 ? c : ax.tipo.compareTo(ay.tipo);
          });
        for (final k in chaves) {
          final itens = grupos[k]!;
          final a0 = itens.first;
          var maior = itens.first;
          for (final a in itens) {
            if (a.z.abs() > maior.z.abs()) maior = a;
          }
          l('| `$p` | ${b.rotulo} | `${a0.pidKey}` | `${a0.contexto}` | '
              '${rotuloTipo(a0.tipo)} | ${e.verdadeiroPositivo(a0) ? 'VP' : 'FP'} | '
              '${itens.length} | ${e.segundos(itens.first.ts)}–'
              '${e.segundos(itens.last.ts)} s | ${n2(maior.z.abs())} |');
        }
      }
    }
    l();
  }

  // -- 6. superaquecimento --------------------------------------------------

  void _superaquecimento() {
    l('## 6. Detecção do superaquecimento');
    l();
    l('Perfil `$perfilFalha`, sessão exportada. Marcos de severidade só com '
        'anomalias pontuais (limiares do §12.4: `3 ≤ |z| < 4` atenção, '
        '`4 ≤ |z| < 6` sério, `|z| ≥ 6` crítico); a de tendência sai no '
        'fechamento da sessão (§12.5) e tem linha própria: ela é gravada com o '
        'instante da última leitura daquele contexto na sessão, não com o '
        'instante em que foi emitida, então não conta como "primeira '
        'detecção". `μ`/`σ` na 1ª são '
        'os valores gravados na própria anomalia — a baseline que estava '
        'valendo quando ela disparou.');
    l();
    cabecalhoBracos(['parâmetro', 'medida']);
    for (final pid in pidsDaFalha) {
      String cel(Exportacao e, String Function(DeteccaoPid d) f) => f(DeteccaoPid(e, pid));
      String inst(DeteccaoPid d, AnomaliaLida? a) =>
          a == null ? '—' : '${d.instante(a)} s';
      void linha(String medida, String Function(DeteccaoPid d) f, {bool primeiro = false}) =>
          linhaBracos([primeiro ? codigo(pid) : '', medida], (e) => cel(e, f), perfilFalha);

      linha('detectado', (d) => d.detectado ? 'sim' : '**não**', primeiro: true);
      linha('1ª anomalia pontual (alerta na sessão)', (d) => inst(d, d.primeira));
      for (final (sev, rotulo) in severidades) {
        linha('1ª pontual $rotulo', (d) => inst(d, d.marcos[sev]));
      }
      linha('contexto da 1ª', (d) => d.primeira == null ? '—' : codigo(d.primeira!.contexto));
      linha('μ / σ na 1ª', (d) => d.primeira == null
          ? '—'
          : '${n2(d.primeira!.mediaEsperada)} / ${n2(d.primeira!.desvioPadrao)}');
      linha('ocorrências pontuais', (d) => '${d.ocorrenciasPontuais}');
      linha('maior \\|z\\| pontual', (d) => d.maiorPontual == null ? '—' : n2(d.maiorPontual!.z.abs()));
      linha('contexto do maior \\|z\\|',
          (d) => d.maiorPontual == null ? '—' : codigo(d.maiorPontual!.contexto));
      linha('instante do maior \\|z\\|', (d) => inst(d, d.maiorPontual));
      linha('tendência (emitida no fechamento)', (d) => d.tendencia == null
          ? 'não'
          : 'sim, z = ${n2(d.tendencia!.z)} em ${codigo(d.tendencia!.contexto)} '
              '(ts gravado ${inst(d, d.tendencia)})');
    }
    l();

    // Baseline do arrefecimento por contexto: é o σ dela que decide quando
    // o Z-score cruza o limiar (H4).
    l('Baseline de `coolant_temp` por contexto ao fim das sessões — o σ que '
        'divide o desvio no Z-score:');
    l();
    l('| braço | contexto | n | μ | σ |');
    l('|---|---|--:|--:|--:|');
    for (final b in bracos) {
      final e = exp(b, perfilFalha);
      if (e == null) {
        l('| ${b.rotulo} | $naoGerado | | | |');
        continue;
      }
      for (final bl in e.baselines.where((x) => x.pidKey == 'coolant_temp')) {
        l('| ${b.rotulo} | `${bl.contexto}` | ${bl.n} | ${n2(bl.media)} | ${n2(bl.sigma)} |');
      }
    }
    l();
  }

  // -- 7. catalisador -----------------------------------------------------

  void _catalisador() {
    l('## 7. Falso positivo do `$pidCatalisador`');
    l();
    l('Catalisador ainda frio julgado contra uma baseline de motor quente '
        '(`evidencias/deteccao.md`, §6). É FP em todos os perfis: nenhum tem '
        'defeito no catalisador. Veredito de cada braço de agrupamento contra '
        'a regra atual no mesmo perfil, pelo número de ocorrências.');
    l();
    cabecalhoBracos(['perfil', 'medida']);
    for (final p in perfis) {
      final ref = exp(bracoRegra, p);
      final cr = ref == null ? null : FalsoPositivoCatalisador(ref).ocorrencias;
      linhaBracos([codigo(p), 'ocorrências'], (e) {
        final f = FalsoPositivoCatalisador(e);
        return f.tendencias == 0
            ? '${f.ocorrencias}'
            : '${f.ocorrencias} (${f.tendencias} de tendência)';
      }, p);
      linhaBracos(['', 'janela'], (e) => FalsoPositivoCatalisador(e).janela, p);
      linhaBracos(['', 'maior \\|z\\|'], (e) {
        final m = FalsoPositivoCatalisador(e).maior;
        return m == null ? '—' : n2(m.z.abs());
      }, p);
      linhaBracos(['', 'contextos'],
          (e) => listaContextos(FalsoPositivoCatalisador(e).contextos), p);
      l('| | veredito × regra | ${bracos.map((b) {
        if (!b.agrupamento) return '—';
        final e = exp(b, p);
        if (e == null) return naoGerado;
        if (cr == null) return 'sem regra';
        return veredito(cr, FalsoPositivoCatalisador(e).ocorrencias);
      }).join(' | ')} |');
    }
    // Total por braço.
    l('| **total** | ocorrências | ${bracos.map((b) {
      final ps = [for (final p in perfis) if (exp(b, p) != null) p];
      if (ps.isEmpty) return naoGerado;
      final t = ps.fold<int>(0, (s, p) => s + FalsoPositivoCatalisador(exp(b, p)!).ocorrencias);
      return ps.length == perfis.length ? '$t' : '$t (só ${ps.length} perfis)';
    }).join(' | ')} |');
    l('| | veredito × regra | ${bracos.map((b) {
      if (!b.agrupamento) return '—';
      final ps = [
        for (final p in perfis)
          if (exp(b, p) != null && exp(bracoRegra, p) != null) p,
      ];
      if (ps.isEmpty) return gerado(b) ? 'sem regra' : naoGerado;
      final tr = ps.fold<int>(0, (s, p) => s + FalsoPositivoCatalisador(exp(bracoRegra, p)!).ocorrencias);
      final ta = ps.fold<int>(0, (s, p) => s + FalsoPositivoCatalisador(exp(b, p)!).ocorrencias);
      return '${veredito(tr, ta)} ($tr → $ta'
          '${ps.length == perfis.length ? '' : ', só ${ps.length} perfis'})';
    }).join(' | ')} |');
    l();
  }

  // -- 8. regra antes × depois ----------------------------------------------

  void _antesDepois() {
    l('## 8. Regra antes × depois da correção do primeiro ciclo');
    l();
    l('Antes do commit 11399af, o primeiro ciclo de cada sessão classificava '
        'os PIDs lidos antes de `vehicle_speed` com os valores iniciais do '
        'agendador, porque velocidade e arrefecimento ainda não tinham sido '
        'lidos. Depois dele, o ciclo lê primeiro as entradas do contexto e só '
        'grava alguma leitura quando conhece todas. Mesmo simulador, mesmas '
        'sessões — só essa ordem mudou.');
    l();
    l('| perfil | baselines antes | depois | abaixo do mínimo antes | depois | '
        'sumiram | surgiram | contextos antes | contextos depois |');
    l('|---|--:|--:|--:|--:|---|---|---|---|');
    for (final p in perfis) {
      final a = exp(bracoRegraAntes, p);
      final d = exp(bracoRegra, p);
      if (a == null || d == null) {
        l('| `$p` | ${a == null ? naoGerado : '${a.baselines.length}'} | '
            '${d == null ? naoGerado : '${d.baselines.length}'} | | | | | | |');
        continue;
      }
      final sa = {for (final x in a.abaixoDoMinimo) x.par};
      final sd = {for (final x in d.abaixoDoMinimo) x.par};
      l('| `$p` | ${a.baselines.length} | ${d.baselines.length} | ${sa.length} | '
          '${sd.length} | ${lista(sa.difference(sd))} | ${lista(sd.difference(sa))} | '
          '${listaContextos(a.contextosComBaseline)} | '
          '${listaContextos(d.contextosComBaseline)} |');
    }
    l();

    for (final p in perfis) {
      final a = exp(bracoRegraAntes, p);
      final d = exp(bracoRegra, p);
      if (a == null || d == null) continue;
      final sumiram = [
        for (final x in a.abaixoDoMinimo)
          if (d.baseline(x.pidKey, x.contexto) == null ||
              d.baseline(x.pidKey, x.contexto)!.n >= minSamplesForEvaluation)
            x,
      ];
      if (sumiram.isEmpty) continue;
      // A assinatura do defeito, conferida nos dados: uma leitura por
      // sessão (n igual ao número de sessões do veículo, que num banco novo
      // por perfil é o id da última) num contexto que o veículo de fato
      // nunca visita.
      final nsIguais = sumiram.every((x) => x.n == a.sessaoId);
      final ctxSumidos = {for (final x in sumiram) x.contexto};
      final ctxAindaExistem = ctxSumidos.intersection(d.contextosComBaseline);
      final ctxDepois = d.contextosComBaseline;
      final buf2 = StringBuffer('**`$p`: ${sumiram.length} '
          '${sumiram.length == 1 ? 'par sumiu' : 'pares sumiram'} da lista '
          'abaixo do mínimo.** ');
      if (nsIguais) {
        buf2.write('Todos tinham n = ${a.sessaoId}, o mesmo que o número de '
            'sessões do veículo até a exportada (#${a.sessaoId}): uma leitura '
            'por sessão. ');
      } else {
        buf2.write('Os n eram ${sumiram.map((x) => '${x.n}').join(', ')}, '
            'que não batem todos com uma leitura por sessão '
            '(${a.sessaoId} sessões). ');
      }
      if (ctxAindaExistem.isEmpty) {
        buf2.write('Depois da correção, ${listaContextos(ctxSumidos)} não '
            '${ctxSumidos.length == 1 ? 'recebe' : 'recebem'} leitura nenhuma '
            'no perfil: as ${d.baselines.length} baselines estão em '
            '${listaContextos(ctxDepois)}. ');
      } else {
        buf2.write('Depois da correção, ${listaContextos(ctxAindaExistem)} '
            'ainda ${ctxAindaExistem.length == 1 ? 'recebe' : 'recebem'} '
            'leitura no perfil. ');
      }
      if (nsIguais && ctxAindaExistem.isEmpty) {
        buf2.write('Eram artefato da inicialização do agendador — o primeiro '
            'ciclo de cada partida classificado antes de conhecer velocidade '
            'e arrefecimento —, e não consequência de o veículo andar só em '
            '`$p`: um veículo que nunca sai desse regime não tem par nenhum '
            'nos outros contextos, nem abaixo nem acima do mínimo.');
      } else {
        buf2.write('A assinatura de artefato do primeiro ciclo não se '
            'confirma inteira nestes dados; a causa precisa de investigação.');
      }
      l(buf2.toString());
      l();
    }

    // A mesma causa vista pelo CSV: com a classificação feita leitura a
    // leitura, um ciclo que cruzasse um limiar do §12.2 saía partido.
    final partidos = <String>[];
    for (final p in perfis) {
      final ca = carga(bracoRegraAntes, p).csv;
      final cd = carga(bracoRegra, p).csv;
      if (ca == null || cd == null) continue;
      if (ca.instantesMistos == 0 && cd.instantesMistos == 0) continue;
      partidos.add('`$p` ${ca.instantesMistos} → ${cd.instantesMistos}');
    }
    if (partidos.isNotEmpty) {
      l('**Ciclos partidos entre contextos na sessão exportada**, antes → '
          'depois (instantes em que leituras do mesmo ciclo caíram em '
          'contextos diferentes, lidos do CSV): ${partidos.join('; ')}. É a '
          'mesma causa vista por outro ângulo: antes da correção, cada '
          'leitura era classificada com o que já tinha sido lido até ela no '
          'ciclo — os valores iniciais, no primeiro ciclo; os do ciclo '
          'anterior, quando o veículo cruzava um limiar do §12.2 entre uma '
          'leitura e outra.');
      l();
    }

    // A correção não pode ter mexido no que já funcionava.
    final a = exp(bracoRegraAntes, perfilFalha);
    final d = exp(bracoRegra, perfilFalha);
    if (a != null && d != null) {
      final cmp = ComparacaoDeteccao(a, d, 'regra antes da correção');
      final aa = ContagemAnomalias(a);
      final ad = ContagemAnomalias(d);
      l('**A detecção do superaquecimento com a correção:** '
          '${cmp.pioras.isEmpty && cmp.melhoras.isEmpty ? 'igual — mesmos '
              'instantes, mesmo maior |z| e mesma tendência.' : 'mudou. '
              '${cmp.pioras.isEmpty ? '' : 'Pior em: ${cmp.pioras.join('; ')}. '}'
              '${cmp.melhoras.isEmpty ? '' : 'Melhor em: ${cmp.melhoras.join('; ')}.'}'} '
          'Anomalias em `$perfilFalha`: VP ${aa.vp} → ${ad.vp}, FP ${aa.fp} → '
          '${ad.fp}.');
      l();
    }
  }

  // -- 9. modelos ---------------------------------------------------------

  void _modelos() {
    l('## 9. Modelo de agrupamento por perfil');
    l();
    l('Lido de `<perfil>.modelo.json`. O modelo é treinado uma vez, sobre um '
        'ponto por ciclo de amostragem das primeiras sessões encerradas '
        '(ciclos com anomalia pontual numa variável do agrupamento ficam de '
        'fora), e congelado. Centróides e raios em unidades normalizadas '
        '(valor / escala); os centróides físicos desfazem a escala. As '
        'leituras "de volta na regra" são as que o modelo recusou — por serem '
        'novidade (longe de todo centróide) ou por faltar uma variável — e '
        'foram classificadas pela regra do §12.2.');
    l();
    for (final b in bracosAgrupamento) {
      l('### ${b.rotulo}');
      l();
      if (!gerado(b) && perfis.every((p) => carga(b, p).modelo == null)) {
        l('Braço $naoGerado.');
        l();
        continue;
      }
      for (final p in perfis) {
        _modelo(b, p);
      }
    }
  }

  void _modelo(Braco b, String perfil) {
    final c = carga(b, perfil);
    final r = c.modelo;
    l('#### `$perfil`');
    l();
    if (r == null) {
      l('`$perfil.modelo.json`: ${c.faltaModelo ?? naoGerado}.');
      l();
      return;
    }
    final e = c.exp;
    if (e != null && e.sessaoId != r.sessaoExportada) {
      l('> **Inconsistência:** o `modelo.json` diz sessão exportada '
          '#${r.sessaoExportada}, o `$perfil.json` diz #${e.sessaoId}. Os dois '
          'arquivos não são da mesma execução do gerador.');
      l();
    }
    final ativ = r.ativacao;
    final m = r.modelo;
    if (ativ == null) {
      l('- Nenhum treino aconteceu: o veículo não chegou a '
          '${r.sessoesParaTreino} sessões encerradas. O braço operou inteiro '
          'na regra.');
    } else if (m == null) {
      l('- O treino, com ${ativ.sessoesUsadas} sessões '
          '(${ativ.ciclosExcluidos} ciclos excluídos), **não achou k viável**: '
          'o braço continuou na regra. Os candidatos não ficam gravados '
          'quando não há modelo.');
    } else {
      l('- Ativado após a sessão #${r.sessaoAtivacao ?? '—'}, treinado com '
          '${ativ.sessoesUsadas} sessões e ${m.pontosTreino} pontos '
          '(${ativ.ciclosExcluidos} ciclos excluídos por anomalia numa '
          'variável do agrupamento).');
      l('- **k = ${m.k}**, silhueta ${n3(m.silhueta)}. Variáveis: '
          '${m.variaveis.map((v) => '`${v.pidKey}` (escala ${_num(v.escala)}'
              '${v.teto == null ? '' : ', teto ${_num(v.teto!)}'})').join(', ')}.');
      l('- Migração: ${ativ.leiturasMigradas} leituras do histórico '
          'reprocessadas, ${ativ.baselinesMigradas} baselines de grupo criadas.');
    }
    final exportada = r.sessao(r.sessaoExportada);
    if (exportada != null) {
      l('- Sessão exportada (#${r.sessaoExportada}): ${exportada.emGrupo} '
          'leituras em grupo (${pct(exportada.emGrupo, exportada.total)}), de '
          'volta na regra por novidade ${exportada.novidade} '
          '(${pct(exportada.novidade, exportada.total)}) e por falta de dado '
          '${exportada.semDados} (${pct(exportada.semDados, exportada.total)}).');
    }
    final depois = [
      for (final s in r.porSessao)
        if (r.sessaoAtivacao != null && s.sessao > r.sessaoAtivacao!) s,
    ];
    if (depois.isNotEmpty) {
      final g = depois.fold<int>(0, (t, s) => t + s.emGrupo);
      final nv = depois.fold<int>(0, (t, s) => t + s.novidade);
      final sd = depois.fold<int>(0, (t, s) => t + s.semDados);
      final tot = g + nv + sd;
      final perfisSess = {for (final s in depois) s.perfil}.toList()..sort();
      l('- Todas as sessões depois da ativação (#${depois.first.sessao}–'
          '#${depois.last.sessao}, perfis ${perfisSess.map(codigo).join(', ')}): '
          'em grupo $g (${pct(g, tot)}), novidade $nv (${pct(nv, tot)}), falta '
          'de dado $sd (${pct(sd, tot)}).');
    }
    l();
    if (m == null) return;

    l('| k | silhueta | menor participação | viável | escolhido |');
    l('|--:|--:|--:|---|---|');
    for (final cand in m.candidatos) {
      l('| ${cand.k} | ${cand.silhueta == null ? '—' : n3(cand.silhueta!)} | '
          '${pctFracao(cand.menorParticipacao)} | ${cand.viavel ? 'sim' : 'não'} | '
          '${cand.k == m.k ? '**sim**' : ''} |');
    }
    l();
    l('| grupo | participação | raio | '
        '${m.variaveis.map((v) => '`${v.pidKey}`').join(' | ')} |');
    l('|---|--:|--:|${List.filled(m.variaveis.length, '--:').join('|')}|');
    for (var i = 0; i < m.k; i++) {
      final fis = r.centroideFisico(i);
      l('| `${m.rotulo(i)}` | ${pctFracao(m.participacao[i])} | ${n3(m.raios[i])} | '
          '${fis.map(n1).join(' | ')} |');
    }
    l();
  }

  String _num(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  String _instantesMistos(int n) => n == 1
      ? '1 instante com o ciclo partido entre dois contextos'
      : '$n instantes com o ciclo partido entre contextos';

  // -- 10. contexto das leituras --------------------------------------------

  void _contextosNaSessao() {
    l('## 10. Em que contexto caiu cada instante da sessão exportada');
    l();
    l('Instantes de amostragem (1 por segundo) por contexto, lidos do CSV da '
        'sessão exportada. Nos braços de agrupamento, instante em contexto da '
        'regra é instante que o modelo recusou.');
    l();
    cabecalhoBracos(['perfil']);
    for (final p in perfis) {
      l('| `$p` | ${bracos.map((b) {
        final c = carga(b, p);
        if (c.exp == null) return naoGerado;
        final csv = c.csv;
        if (csv == null) return 'CSV $naoGerado';
        final ctxs = csv.instantesPorContexto.keys.toList()..sort(compararContexto);
        final texto = ctxs
            .map((k) => '`$k` ${csv.instantesPorContexto[k]}')
            .join(' · ');
        return csv.instantesMistos == 0
            ? texto
            : '$texto (${_instantesMistos(csv.instantesMistos)})';
      }).join(' | ')} |');
    }
    l();

    // As faixas não dependem do classificador (o simulador é o mesmo em
    // todos os braços); saem do primeiro braço que tiver CSV.
    l('Faixa (mínimo–máximo) das variáveis de contexto na sessão exportada, '
        'por perfil — o espaço em que a regra corta e o agrupamento aprende:');
    l();
    l('| perfil | fonte | ${pidsComFaixa.map(codigo).join(' | ')} |');
    l('|---|---|${List.filled(pidsComFaixa.length, '--:').join('|')}|');
    for (final p in perfis) {
      Braco? fonte;
      for (final b in [bracoRegra, bracoRegraAntes, ...bracosAgrupamento]) {
        if (fonte == null && carga(b, p).csv != null) fonte = b;
      }
      if (fonte == null) {
        l('| `$p` | CSV $naoGerado |${List.filled(pidsComFaixa.length, '').join('|')}|');
        continue;
      }
      final faixas = carga(fonte, p).csv!.faixas;
      l('| `$p` | ${fonte.rotulo} | ${pidsComFaixa.map((pid) {
        final f = faixas[pid];
        return f == null ? '—' : '${n1(f.$1)}–${n1(f.$2)}';
      }).join(' | ')} |');
    }
    l();
  }

  // -- 11. limites --------------------------------------------------------

  void _limites() {
    l('## 11. Limites deste resultado');
    l();
    l('- **É simulação.** `MockVehicle` é um modelo analítico, sem ruído de '
        'sensor e sem a variação de carga de um motor real (faixas na seção '
        '10). E é determinístico: cada sessão parte do motor frio (t = 0) '
        'com relógio sintético, então as sessões de um mesmo perfil repetem '
        'o mesmo ciclo. O modelo de agrupamento é treinado sobre sessões '
        'iguais às que depois classifica — o melhor caso possível para um '
        'classificador aprendido. Num veículo real cada viagem é diferente, '
        'e a fração de leituras recusadas por novidade seria outra.');
    l('- **Um veículo por perfil.** Cada perfil é um único veículo, com um '
        'único histórico. Não há taxa de falso positivo nem sensibilidade '
        'medidas sobre uma população: há um caso com falha e três sem, todos '
        'sintéticos e determinísticos. Uma diferença entre braços aqui é um '
        'fato sobre estes quatro veículos, não uma estimativa.');
    l('- **Escalas e limiares do agrupamento são escolhas de projeto.** As '
        'escalas de normalização (velocidade, rotação, carga, tempo desde a '
        'partida e, na variante, arrefecimento), o teto do tempo desde a '
        'partida, a faixa de k, a participação mínima por grupo e o portão de '
        'novidade estão declarados em '
        '`lib/domain/analysis/context_clustering.dart`, com a justificativa '
        'de cada um. Outros valores dariam outros grupos, e este relatório não '
        'varre essa sensibilidade: o resultado vale para estas escolhas.');
    l('- **O modelo é congelado.** Treinado uma vez, sobre as primeiras '
        'sessões encerradas; tudo o que vem depois é classificado contra ele. '
        'Um regime que só aparece depois do treino cai na regra por novidade.');
    l('- **A baseline vem de histórico prévio.** Como em '
        '`evidencias/deteccao.md`, a detecção é medida contra uma baseline já '
        'acumulada, não na partida fria de um veículo novo no app.');
    l('- **As sessões de treino são réplicas.** Cada sessão recomeça em '
        't = 0 e o simulador é função pura de t: os pontos de treino das '
        'sessões usadas (seção 9) são os de uma sessão só, repetidos. k, '
        'silhueta e participação descrevem uma sessão, não a variação entre '
        'viagens.');
    l('- **O gerador lê todo PID a cada amostra (1 Hz).** O app faz rodízio '
        'por prioridade (§10), lê o tempo desde a partida uma vez por sessão e '
        'o extrapola pelo relógio. Nada disso muda os valores deste '
        'experimento, mas a velocidade com que cada `(parâmetro, grupo)` '
        'chega a n = 100 no app depende da prioridade do PID, como já '
        'acontece na regra.');
    l('- **Viagens mais longas que as de treino.** O teto efetivo do tempo '
        'desde a partida é o maior valor do treino (seção 3.4, H1): numa viagem '
        'mais longa, o que vem depois conta como o último instante visto, e '
        'cai no grupo aquecido em vez de virar novidade. Este experimento não '
        'tem sessão mais longa que as de treino, então esse caminho não foi '
        'medido aqui — só testado em `test/analysis/`.');
  }
}

void main(List<String> args) {
  if (args.length > 1) {
    stderr.writeln('uso: dart run tool/comparar_contexto.dart [diretório-base]');
    exit(64);
  }
  final base = args.isEmpty ? diretorioBasePadrao : args.first;
  if (!Directory('$base/sessoes').existsSync()) {
    stderr.writeln('não achei $base/sessoes — o argumento é o diretório que '
        'contém sessoes/ (padrão: $diretorioBasePadrao)');
    exit(66);
  }
  final conferencia = conferirMinimoNoCodigo();

  final dados = <String, Map<String, Carga>>{
    for (final b in bracos)
      b.id: {for (final p in perfis) p: carregar(base, b, p)},
  };

  final texto = Relatorio(base, dados, conferencia).gerar();
  final saida = '$base/$nomeRelatorio';
  File(saida).writeAsStringSync(texto);
  stdout.writeln('Escrito: $saida (${texto.length} caracteres)');
  for (final b in bracos) {
    final faltas = [
      for (final p in perfis)
        if (dados[b.id]![p]!.exp == null) '$p: ${dados[b.id]![p]!.falta}',
    ];
    stdout.writeln('  ${b.id}: ${faltas.isEmpty ? 'completo' : faltas.join('; ')}');
  }
}
