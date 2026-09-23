/// Agrupamento não supervisionado do contexto operacional — alternativa à
/// regra fixa do §12.2, escolhida por opção (`ContextStrategy`).
///
/// Por que existe. A regra divide o espaço em quatro compartimentos fixos,
/// e um compartimento que o veículo visita pouco amadurece devagar: o
/// §12.4 não avalia nada enquanto `n < 100`, então o detector fica cego
/// ali. O k-means faz o contrário — os grupos nascem onde o veículo passa
/// tempo, e a restrição [participacaoMinimaGrupo] garante que todo grupo
/// receba uma fração mínima das leituras.
///
/// Dart puro, sem dependência nova (RNF08: nada sai do aparelho) e sem
/// número aleatório: a inicialização é determinística ([kMeans]), para que
/// os geradores de `tool/` continuem reproduzindo as evidências.
library;

import 'dart:math' as math;

/// Uma variável de agrupamento: o PID de onde sai, a escala que a
/// normaliza e um teto opcional.
///
/// A escala é FIXA e declarada, não o desvio padrão dos dados: num veículo
/// que só fica parado, a velocidade tem desvio zero e a padronização
/// dividiria por zero. Cada escala diz "quanto desta grandeza vale uma
/// unidade de distância" — é uma escolha de projeto, documentada como tal.
class ClusterFeature {
  const ClusterFeature(this.pidKey, this.scale, {this.cap});

  final String pidKey;
  final double scale;

  /// Valores acima do teto contam como o teto. Usado no tempo desde a
  /// partida, que cresce sem limite: depois de 20 min o motor já aqueceu,
  /// e 40 min não é um regime diferente de 20.
  ///
  /// No modelo treinado, o teto é o MENOR entre este e o maior valor visto
  /// no treino (`trainContextModel`): o modelo não sabe nada sobre o que
  /// vem depois do que viu, e sem isso uma viagem mais longa que as de
  /// treino se afastaria de todo centróide pelo tempo e cairia inteira no
  /// portão de novidade — com sessões de treino de 15 min, a partir de uns
  /// 17 min de motor.
  final double? cap;

  double normalize(double value) {
    final c = cap;
    return (c != null && value > c ? c : value) / scale;
  }

  Map<String, dynamic> toJson() => {
        'pid_key': pidKey,
        'escala': scale,
        'teto': cap,
      };

  factory ClusterFeature.fromJson(Map<String, dynamic> json) => ClusterFeature(
        json['pid_key'] as String,
        (json['escala'] as num).toDouble(),
        cap: (json['teto'] as num?)?.toDouble(),
      );
}

/// Conjunto principal: só variáveis de DEMANDA (o que o motorista pede e o
/// motor entrega) mais a fase de aquecimento. A temperatura de
/// arrefecimento fica de fora de propósito: ela é resposta, não demanda —
/// e uma falha térmica que move a variável que define o contexto consegue
/// empurrar as próprias leituras para outro compartimento
/// (`evidencias/deteccao.md`, §6: no superaquecimento, "o parâmetro não é
/// afetado pela falha; o instante da transição de contexto é").
///
/// Escalas: 50 km/h (a distância entre trânsito urbano e rodovia),
/// 1000 rpm, 25 % de carga, 300 s de funcionamento (a ordem de grandeza de
/// um aquecimento), com teto de 1200 s.
const List<ClusterFeature> clusterFeaturesDemanda = [
  ClusterFeature('vehicle_speed', 50),
  ClusterFeature('engine_rpm', 1000),
  ClusterFeature('engine_load', 25),
  ClusterFeature('run_time_since_start', 300, cap: 1200),
];

/// Variante secundária, declarada antes de qualquer resultado: o conjunto
/// principal mais a temperatura de arrefecimento (escala 20 °C). Existe
/// para medir o efeito de incluir a variável térmica, não para substituir
/// o principal.
const List<ClusterFeature> clusterFeaturesComEct = [
  ...clusterFeaturesDemanda,
  ClusterFeature('coolant_temp', 20),
];

/// Faixa de k avaliada na escolha do número de grupos.
const int kMinGrupos = 2;
const int kMaxGrupos = 6;

/// Todo grupo precisa ter pelo menos esta fração dos pontos de treino (um
/// ponto por ciclo de amostragem). É isso que ataca o problema da regra —
/// um compartimento raro, que fica cego por muito tempo — por construção.
///
/// Em leituras por PID, o que isso garante depende do rodízio (§10): no
/// gerador de evidências, que lê todo PID a 1 Hz, sessões de 15 min dão
/// 90 leituras por PID por grupo por sessão, e qualquer grupo chega a
/// `minSamplesForEvaluation = 100` em cerca de duas sessões. No app, os
/// PIDs de prioridade alta amadurecem mais rápido que isso e os de
/// prioridade baixa (1 ciclo em 30) bem mais devagar — a mesma diferença
/// que já existe na regra.
const double participacaoMinimaGrupo = 0.10;

/// A silhueta é O(n²); acima disso ela é calculada numa subamostra
/// determinística (um ponto a cada `ceil(n / max)`).
const int maxPontosSilhueta = 2000;

const int maxIteracoesKMeans = 100;

/// Portão de novidade: um ponto mais distante do centróide mais próximo
/// que `fatorNovidade × max(raio do grupo, raioMinimoNovidade)` não
/// pertence a nenhum grupo aprendido, e a leitura volta para a regra.
/// Sem isso, um modelo treinado só com o carro parado jogaria um trecho de
/// rodovia num grupo de marcha lenta. O raio mínimo (em unidades
/// normalizadas: 12,5 km/h, 250 rpm, 6 % de carga, 75 s) evita que um
/// grupo de pontos idênticos, com raio zero, rejeite qualquer variação.
const double fatorNovidade = 1.25;
const double raioMinimoNovidade = 0.25;

double _dist2(List<double> a, List<double> b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    final d = a[i] - b[i];
    s += d * d;
  }
  return s;
}

int _nearest(List<double> p, List<List<double>> centroids) {
  var best = 0;
  var bestD = _dist2(p, centroids[0]);
  for (var c = 1; c < centroids.length; c++) {
    final d = _dist2(p, centroids[c]);
    if (d < bestD) {
      bestD = d;
      best = c;
    }
  }
  return best;
}

class KMeansResult {
  const KMeansResult({
    required this.centroids,
    required this.assignments,
    required this.inertia,
    required this.iterations,
  });

  final List<List<double>> centroids;
  final List<int> assignments;
  final double inertia;
  final int iterations;
}

/// k-means de Lloyd com inicialização determinística ("maximin"): o
/// primeiro centróide é o ponto mais próximo da média; cada seguinte é o
/// ponto mais distante dos centróides já escolhidos. Empates ficam com o
/// menor índice.
///
/// Por que não k-means++ com semente fixa: `Random(seed)` não tem garantia
/// de produzir a mesma sequência entre versões do SDK, e isso quebraria a
/// reprodução das evidências. Aqui não há número aleatório nenhum.
///
/// Se houver menos pontos distintos que [k], devolve menos centróides —
/// quem chama trata isso como k inviável.
KMeansResult kMeans(
  List<List<double>> points,
  int k, {
  int maxIterations = maxIteracoesKMeans,
}) {
  if (points.isEmpty) throw ArgumentError('kMeans sem pontos');
  if (k < 1) throw ArgumentError('k inválido: $k');
  final n = points.length;
  final dim = points.first.length;

  final mean = List<double>.filled(dim, 0);
  for (final p in points) {
    for (var d = 0; d < dim; d++) {
      mean[d] += p[d] / n;
    }
  }
  var first = 0;
  var firstD = _dist2(points[0], mean);
  for (var i = 1; i < n; i++) {
    final d = _dist2(points[i], mean);
    if (d < firstD) {
      firstD = d;
      first = i;
    }
  }
  final centroids = <List<double>>[List.of(points[first])];
  final minD = [for (final p in points) _dist2(p, centroids[0])];
  while (centroids.length < k) {
    var next = -1;
    var nextD = 0.0;
    for (var i = 0; i < n; i++) {
      if (minD[i] > nextD) {
        nextD = minD[i];
        next = i;
      }
    }
    if (next < 0) break; // todos os pontos já coincidem com um centróide
    centroids.add(List.of(points[next]));
    for (var i = 0; i < n; i++) {
      final d = _dist2(points[i], centroids.last);
      if (d < minD[i]) minD[i] = d;
    }
  }

  final assignments = List<int>.filled(n, -1);
  var iterations = 0;
  for (var iter = 0; iter < maxIterations; iter++) {
    iterations = iter + 1;
    var changed = false;
    for (var i = 0; i < n; i++) {
      final c = _nearest(points[i], centroids);
      if (c != assignments[i]) {
        assignments[i] = c;
        changed = true;
      }
    }
    if (!changed) break;

    final sums = [for (var c = 0; c < centroids.length; c++) List<double>.filled(dim, 0)];
    final counts = List<int>.filled(centroids.length, 0);
    for (var i = 0; i < n; i++) {
      final c = assignments[i];
      counts[c]++;
      for (var d = 0; d < dim; d++) {
        sums[c][d] += points[i][d];
      }
    }
    for (var c = 0; c < centroids.length; c++) {
      if (counts[c] == 0) continue; // grupo vazio mantém o centróide anterior
      centroids[c] = [for (var d = 0; d < dim; d++) sums[c][d] / counts[c]];
    }
  }

  var inertia = 0.0;
  for (var i = 0; i < n; i++) {
    inertia += _dist2(points[i], centroids[assignments[i]]);
  }
  return KMeansResult(
    centroids: centroids,
    assignments: assignments,
    inertia: inertia,
    iterations: iterations,
  );
}

/// Silhueta média (Rousseeuw, 1987): para cada ponto, `(b − a)/max(a, b)`,
/// com `a` a distância média ao próprio grupo e `b` a menor distância
/// média a outro grupo. Ponto sozinho no grupo vale 0. Vai de −1 a 1;
/// quanto maior, mais separados os grupos.
double silhouette(List<List<double>> points, List<int> assignments, int k) {
  final n = points.length;
  if (n < 2) return 0;
  final sizes = List<int>.filled(k, 0);
  for (final a in assignments) {
    sizes[a]++;
  }
  var total = 0.0;
  for (var i = 0; i < n; i++) {
    final own = assignments[i];
    if (sizes[own] <= 1) continue; // s(i) = 0
    final sumTo = List<double>.filled(k, 0);
    for (var j = 0; j < n; j++) {
      if (j == i) continue;
      sumTo[assignments[j]] += math.sqrt(_dist2(points[i], points[j]));
    }
    final a = sumTo[own] / (sizes[own] - 1);
    var b = double.infinity;
    for (var c = 0; c < k; c++) {
      if (c == own || sizes[c] == 0) continue;
      final m = sumTo[c] / sizes[c];
      if (m < b) b = m;
    }
    if (b.isInfinite) continue;
    final den = math.max(a, b);
    total += den == 0 ? 0 : (b - a) / den;
  }
  return total / n;
}

/// Um candidato avaliado na escolha de k — fica no modelo para auditoria.
class CandidatoK {
  const CandidatoK({
    required this.k,
    required this.silhueta,
    required this.menorParticipacao,
    required this.viavel,
  });

  final int k;
  final double? silhueta;
  final double menorParticipacao;

  /// `false` quando algum grupo ficou abaixo de [participacaoMinimaGrupo]
  /// ou quando não havia pontos distintos suficientes para k grupos.
  final bool viavel;

  Map<String, dynamic> toJson() => {
        'k': k,
        'silhueta': silhueta,
        'menor_participacao': menorParticipacao,
        'viavel': viavel,
      };

  factory CandidatoK.fromJson(Map<String, dynamic> json) => CandidatoK(
        k: json['k'] as int,
        silhueta: (json['silhueta'] as num?)?.toDouble(),
        menorParticipacao: (json['menor_participacao'] as num).toDouble(),
        viavel: json['viavel'] as bool,
      );
}

/// Resultado de classificar um ponto contra o modelo.
sealed class ContextAssignment {
  const ContextAssignment();
}

final class AssignedToGroup extends ContextAssignment {
  const AssignedToGroup(this.index);
  final int index;
}

/// Longe demais de todo centróide — o veículo está num regime que o
/// modelo não viu no treino.
final class NoveltyFallback extends ContextAssignment {
  const NoveltyFallback();
}

/// Alguma variável do modelo ainda não foi lida nesta sessão.
final class MissingFeatureFallback extends ContextAssignment {
  const MissingFeatureFallback();
}

/// Modelo de agrupamento congelado de um veículo.
///
/// Rótulos estáveis: o modelo não é retreinado sozinho. Uma vez treinado,
/// o grupo `i` da versão `v` é sempre a mesma região do espaço — é isso
/// que deixa a baseline de `(pid, g<v>_<i>)` acumular entre sessões.
///
/// Os centróides são guardados em ordem canônica (lexicográfica, na ordem
/// de [features]). Isso tira dos rótulos a dependência da numeração
/// interna do k-means — não a dependência da ordem dos pontos: a
/// inicialização desempata pelo menor índice e a silhueta usa subamostra
/// por passo, então a mesma sequência de pontos dá sempre o mesmo modelo,
/// mas uma permutação dela pode dar outro (em dados sem grupos bem
/// separados, até outro k). No app e no gerador a ordem é fixa — sessão e
/// leitura em ordem de id.
class ContextModel {
  const ContextModel({
    required this.versao,
    required this.features,
    required this.centroids,
    required this.raios,
    required this.participacao,
    required this.silhueta,
    required this.candidatos,
    required this.pontosTreino,
  });

  final int versao;
  final List<ClusterFeature> features;

  /// Em unidades normalizadas (valor / escala).
  final List<List<double>> centroids;

  /// Maior distância (normalizada) de um ponto de treino ao seu centróide.
  final List<double> raios;

  /// Fração dos pontos de treino em cada grupo.
  final List<double> participacao;

  final double silhueta;
  final List<CandidatoK> candidatos;
  final int pontosTreino;

  int get k => centroids.length;

  /// Centróide em unidade de engenharia (desfaz a escala; o teto não é
  /// desfeito, porque o centróide já está dentro dele).
  List<double> centroidFisico(int indice) => [
        for (var d = 0; d < features.length; d++)
          centroids[indice][d] * features[d].scale,
      ];

  List<double> normalizePoint(List<double> raw) => [
        for (var d = 0; d < features.length; d++) features[d].normalize(raw[d]),
      ];

  /// Classifica um ponto. [valueOf] devolve o valor atual de cada
  /// variável, ou `null` se ela ainda não foi lida.
  ContextAssignment assign(double? Function(String pidKey) valueOf) {
    final raw = <double>[];
    for (final f in features) {
      final v = valueOf(f.pidKey);
      if (v == null) return const MissingFeatureFallback();
      raw.add(v);
    }
    final p = normalizePoint(raw);
    final c = _nearest(p, centroids);
    final dist = math.sqrt(_dist2(p, centroids[c]));
    final limite = fatorNovidade * math.max(raios[c], raioMinimoNovidade);
    if (dist > limite) return const NoveltyFallback();
    return AssignedToGroup(c);
  }

  Map<String, dynamic> toJson() => {
        'versao': versao,
        'features': [for (final f in features) f.toJson()],
        'centroides': centroids,
        'raios': raios,
        'participacao': participacao,
        'silhueta': silhueta,
        'candidatos': [for (final c in candidatos) c.toJson()],
        'pontos_treino': pontosTreino,
      };

  factory ContextModel.fromJson(Map<String, dynamic> json) => ContextModel(
        versao: json['versao'] as int,
        features: [
          for (final f in json['features'] as List)
            ClusterFeature.fromJson(f as Map<String, dynamic>),
        ],
        centroids: [
          for (final c in json['centroides'] as List)
            [for (final v in c as List) (v as num).toDouble()],
        ],
        raios: [for (final v in json['raios'] as List) (v as num).toDouble()],
        participacao: [
          for (final v in json['participacao'] as List) (v as num).toDouble(),
        ],
        silhueta: (json['silhueta'] as num).toDouble(),
        candidatos: [
          for (final c in json['candidatos'] as List)
            CandidatoK.fromJson(c as Map<String, dynamic>),
        ],
        pontosTreino: json['pontos_treino'] as int,
      );
}

int _compareLex(List<double> a, List<double> b) {
  for (var d = 0; d < a.length; d++) {
    final c = a[d].compareTo(b[d]);
    if (c != 0) return c;
  }
  return 0;
}

/// Treina o modelo de contexto sobre pontos em unidade de engenharia (na
/// ordem de [features]).
///
/// Escolha de k: para cada k em [kMinGrupos]..[kMaxGrupos], roda
/// [kMeans]; descarta os k em que algum grupo tem menos que
/// [participacaoMinimaGrupo] dos pontos; entre os que sobram, fica o de
/// maior silhueta (empate: o menor k). Devolve `null` se nenhum k for
/// viável — o sistema continua na regra e tenta de novo depois.
ContextModel? trainContextModel(
  List<List<double>> rawPoints, {
  required List<ClusterFeature> features,
  required int versao,
}) {
  if (rawPoints.length < kMinGrupos) return null;
  // Teto efetivo das variáveis com teto: o menor entre o declarado e o
  // maior valor do treino (ver [ClusterFeature.cap]).
  features = [
    for (var d = 0; d < features.length; d++)
      if (features[d].cap case final cap?)
        ClusterFeature(
          features[d].pidKey,
          features[d].scale,
          cap: math.min(cap, rawPoints.map((p) => p[d]).reduce(math.max)),
        )
      else
        features[d],
  ];
  final points = [
    for (final raw in rawPoints)
      [for (var d = 0; d < features.length; d++) features[d].normalize(raw[d])],
  ];
  final n = points.length;
  final stride = (n / maxPontosSilhueta).ceil();
  final sampleIdx = [for (var i = 0; i < n; i += stride) i];
  final sample = [for (final i in sampleIdx) points[i]];

  final candidatos = <CandidatoK>[];
  KMeansResult? melhor;
  double? melhorSilhueta;
  for (var k = kMinGrupos; k <= kMaxGrupos; k++) {
    final r = kMeans(points, k);
    if (r.centroids.length < k) {
      candidatos.add(CandidatoK(k: k, silhueta: null, menorParticipacao: 0, viavel: false));
      continue;
    }
    final counts = List<int>.filled(k, 0);
    for (final a in r.assignments) {
      counts[a]++;
    }
    final menor = counts.reduce(math.min) / n;
    if (menor < participacaoMinimaGrupo) {
      candidatos.add(CandidatoK(k: k, silhueta: null, menorParticipacao: menor, viavel: false));
      continue;
    }
    final s = silhouette(sample, [for (final i in sampleIdx) r.assignments[i]], k);
    candidatos.add(CandidatoK(k: k, silhueta: s, menorParticipacao: menor, viavel: true));
    if (melhorSilhueta == null || s > melhorSilhueta) {
      melhorSilhueta = s;
      melhor = r;
    }
  }
  if (melhor == null) return null;

  // Ordem canônica dos grupos: lexicográfica nos centróides.
  final k = melhor.centroids.length;
  final ordem = List<int>.generate(k, (i) => i)
    ..sort((a, b) => _compareLex(melhor!.centroids[a], melhor.centroids[b]));
  final centroids = [for (final i in ordem) melhor.centroids[i]];
  // Raios e participação pela MESMA regra de atribuição que
  // [ContextModel.assign] usa (menor índice canônico no empate), não pela
  // do k-means (menor índice interno): num ponto equidistante de dois
  // centróides as duas regras divergem, e o raio gravado não descreveria o
  // que o portão de novidade faz. Fora de empates, é a mesma atribuição.
  final raios = List<double>.filled(k, 0);
  final counts = List<int>.filled(k, 0);
  for (var i = 0; i < n; i++) {
    final c = _nearest(points[i], centroids);
    counts[c]++;
    final d = math.sqrt(_dist2(points[i], centroids[c]));
    if (d > raios[c]) raios[c] = d;
  }

  return ContextModel(
    versao: versao,
    features: features,
    centroids: centroids,
    raios: raios,
    participacao: [for (final c in counts) c / n],
    silhueta: melhorSilhueta!,
    candidatos: candidatos,
    pontosTreino: n,
  );
}
