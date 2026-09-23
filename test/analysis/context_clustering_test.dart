import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:pulso/domain/analysis/context_clustering.dart';

// Todos os dados daqui são gerados por fórmula (seno/cosseno do índice),
// nunca por `Random`: o próprio agrupamento promete determinismo, e um
// teste com semente não provaria nada sobre isso.

/// Variáveis de escala 1 — as coordenadas dos testes já são as
/// coordenadas normalizadas, o que deixa as distâncias legíveis.
const List<ClusterFeature> _xy = [ClusterFeature('x', 1), ClusterFeature('y', 1)];

/// [n] pontos espalhados em torno de ([cx], [cy]) com raio até [spread].
/// O ângulo anda pelo ângulo áureo, que espalha bem sem repetir.
List<List<double>> _cloud(double cx, double cy, int n, double spread) => [
      for (var j = 0; j < n; j++)
        [
          cx + math.cos(j * 2.39996) * spread * ((j % 7) + 1) / 7,
          cy + math.sin(j * 2.39996) * spread * ((j % 7) + 1) / 7,
        ],
    ];

List<double> _mean(List<List<double>> pts) => [
      for (var d = 0; d < pts.first.length; d++)
        pts.map((p) => p[d]).reduce((a, b) => a + b) / pts.length,
    ];

double _dist(List<double> a, List<double> b) {
  var s = 0.0;
  for (var d = 0; d < a.length; d++) {
    s += (a[d] - b[d]) * (a[d] - b[d]);
  }
  return math.sqrt(s);
}

int _compareLex(List<double> a, List<double> b) {
  for (var d = 0; d < a.length; d++) {
    final c = a[d].compareTo(b[d]);
    if (c != 0) return c;
  }
  return 0;
}

/// Três regimes de condução em unidade de engenharia, na ordem de
/// [clusterFeaturesDemanda] (velocidade, rpm, carga, tempo desde a
/// partida): marcha lenta, trânsito urbano, rodovia.
List<List<double>> _regimesDeConducao() => [
      for (var j = 0; j < 120; j++)
        [0, 800 + 30 * math.sin(j * 0.7), 20 + 2 * math.cos(j * 1.3), 30.0 + j],
      for (var j = 0; j < 150; j++)
        [
          35 + 10 * math.sin(j * 0.37),
          1900 + 200 * math.cos(j * 0.53),
          40 + 5 * math.sin(j * 0.91),
          150.0 + j,
        ],
      for (var j = 0; j < 130; j++)
        [
          100 + 5 * math.sin(j * 0.41),
          2800 + 100 * math.cos(j * 0.29),
          55 + 4 * math.sin(j * 1.1),
          300.0 + j,
        ],
    ];

void main() {
  group('kMeans', () {
    test('recupera três nuvens bem separadas (partição e centróides)', () {
      final nuvens = [
        _cloud(0, 0, 30, 2),
        _cloud(20, 0, 30, 2),
        _cloud(0, 20, 30, 2),
      ];
      final pontos = [for (final n in nuvens) ...n];
      final rotulo = [
        for (var c = 0; c < nuvens.length; c++) ...List.filled(nuvens[c].length, c),
      ];

      final r = kMeans(pontos, 3);
      expect(r.centroids, hasLength(3));
      expect(r.assignments, hasLength(pontos.length));

      // Mesma partição, a menos de renomear os grupos: cada nuvem cai
      // inteira num grupo, e nuvens diferentes em grupos diferentes.
      final grupoDaNuvem = <int, int>{};
      for (var i = 0; i < pontos.length; i++) {
        final g = grupoDaNuvem.putIfAbsent(rotulo[i], () => r.assignments[i]);
        expect(r.assignments[i], g, reason: 'ponto $i saiu da nuvem ${rotulo[i]}');
      }
      expect(grupoDaNuvem.values.toSet(), hasLength(3));

      // Centróide = média exata da nuvem; inércia = soma dos quadrados.
      var inercia = 0.0;
      for (var c = 0; c < nuvens.length; c++) {
        final media = _mean(nuvens[c]);
        final centroide = r.centroids[grupoDaNuvem[c]!];
        expect(centroide[0], closeTo(media[0], 1e-9));
        expect(centroide[1], closeTo(media[1], 1e-9));
        for (final p in nuvens[c]) {
          inercia += math.pow(_dist(p, media), 2);
        }
      }
      expect(r.inertia, closeTo(inercia, 1e-9));
    });

    test('devolve menos centróides que k quando não há pontos distintos '
        'suficientes', () {
      final r = kMeans(List.generate(10, (_) => [1.0, 2.0]), 3);
      expect(r.centroids, hasLength(1));
      expect(r.assignments, everyElement(0));
      expect(r.inertia, 0);
    });

    test('rejeita entrada vazia e k < 1', () {
      expect(() => kMeans(const [], 2), throwsArgumentError);
      expect(() => kMeans(const [[1.0]], 0), throwsArgumentError);
    });
  });

  group('silhouette', () {
    test('grupos compactos e distantes ficam perto de 1; um grupo só vale 0', () {
      final pontos = [..._cloud(0, 0, 20, 0.1), ..._cloud(50, 0, 20, 0.1)];
      final dois = [...List.filled(20, 0), ...List.filled(20, 1)];
      expect(silhouette(pontos, dois, 2), greaterThan(0.99));
      expect(silhouette(pontos, List.filled(40, 0), 1), 0);
    });
  });

  group('trainContextModel — determinismo e rótulos canônicos', () {
    test('duas execuções sobre os mesmos pontos dão o mesmo toJson', () {
      final regimes = _regimesDeConducao();
      final a = trainContextModel(regimes, features: clusterFeaturesDemanda, versao: 1);
      final b = trainContextModel(regimes, features: clusterFeaturesDemanda, versao: 1);
      expect(a, isNotNull);
      expect(jsonEncode(a!.toJson()), jsonEncode(b!.toJson()));

      // Pontos num anel não têm estrutura de grupo: a partição depende só
      // da inicialização. É o caso em que uma inicialização aleatória
      // daria respostas diferentes a cada execução.
      final anel = [
        for (var j = 0; j < 120; j++)
          [math.cos(j * 2 * math.pi / 120) * 5, math.sin(j * 2 * math.pi / 120) * 5],
      ];
      final c = trainContextModel(anel, features: _xy, versao: 1);
      final d = trainContextModel(anel, features: _xy, versao: 1);
      expect(c, isNotNull);
      expect(jsonEncode(c!.toJson()), jsonEncode(d!.toJson()));
      for (var k = kMinGrupos; k <= kMaxGrupos; k++) {
        expect(kMeans(anel, k).assignments, kMeans(anel, k).assignments);
      }
    });

    test('com grupos bem separados, permutar a ordem dos pontos não muda '
        'centróides, raios nem participação', () {
      // Só vale com grupos bem separados: sem estrutura clara, a
      // inicialização (empate pelo menor índice) e a subamostra da
      // silhueta dependem da ordem, e uma permutação pode dar outro modelo
      // (ContextModel documenta isso). No app a ordem é fixa.
      // Duas nuvens espelhadas em torno de x = 5, com coordenadas inteiras
      // e 64 pontos: a média é exata, e os dois pontos mais próximos dela
      // (um em cada nuvem) empatam de verdade. O empate vai para o menor
      // índice, então a ordem de entrada decide qual nuvem vira o grupo 0
      // do k-means — é a ordem canônica que tem de desfazer isso.
      final a = [
        for (var j = 0; j < 32; j++) [(j % 5 - 2).toDouble(), (j ~/ 5 % 7 - 3).toDouble()],
      ];
      final b = [for (final p in a) [10 - p[0], p[1]]];
      final direto = [...a, ...b];
      final invertido = direto.reversed.toList();
      // Uma permutação que não é só a reversão: intercala as nuvens.
      final intercalado = [
        for (var j = 0; j < 32; j++) ...[b[j], a[31 - j]],
      ];

      final m1 = trainContextModel(direto, features: _xy, versao: 1)!;
      for (final perm in [invertido, intercalado]) {
        final m2 = trainContextModel(perm, features: _xy, versao: 1)!;
        expect(m2.k, m1.k);
        for (var c = 0; c < m1.k; c++) {
          for (var d = 0; d < 2; d++) {
            expect(m2.centroids[c][d], closeTo(m1.centroids[c][d], 1e-9));
          }
          expect(m2.raios[c], closeTo(m1.raios[c], 1e-9));
          expect(m2.participacao[c], closeTo(m1.participacao[c], 1e-12));
        }
        expect(m2.silhueta, closeTo(m1.silhueta, 1e-9));
      }
      expect(m1.k, 2);
      expect(m1.centroids[0][0], lessThan(m1.centroids[1][0]),
          reason: 'grupo 0 é o de menor x');

      // O mesmo vale para dados de condução, com permutação arbitrária.
      final regimes = _regimesDeConducao();
      final embaralhado = [
        for (var i = 0; i < regimes.length; i++) regimes[(i * 37) % regimes.length],
      ];
      expect(embaralhado.toSet(), hasLength(regimes.length));
      final r1 = trainContextModel(regimes, features: clusterFeaturesDemanda, versao: 1)!;
      final r2 = trainContextModel(embaralhado, features: clusterFeaturesDemanda, versao: 1)!;
      expect(r2.k, r1.k);
      for (var c = 0; c < r1.k; c++) {
        for (var d = 0; d < clusterFeaturesDemanda.length; d++) {
          expect(r2.centroids[c][d], closeTo(r1.centroids[c][d], 1e-9));
        }
        expect(r2.participacao[c], closeTo(r1.participacao[c], 1e-12));
      }
    });

    test('centróides saem em ordem lexicográfica, com raios e participação '
        'acompanhando cada centróide', () {
      // A maior nuvem fica perto da média e NÃO é a lexicograficamente
      // menor: a inicialização maximin a escolhe primeiro, então sem a
      // ordenação canônica ela seria o grupo 0.
      final grande = _cloud(10, 0, 50, 1);
      final media = _cloud(0, 0, 30, 1.5);
      final pequena = _cloud(5, 10, 20, 0.5);
      final pontos = [...grande, ...media, ...pequena];

      final m = trainContextModel(pontos, features: _xy, versao: 1)!;
      expect(m.k, 3);
      for (var c = 1; c < m.k; c++) {
        expect(_compareLex(m.centroids[c - 1], m.centroids[c]), lessThan(0));
      }

      // Recalcula participação e raio de cada grupo por fora, a partir do
      // centróide mais próximo — têm de bater índice a índice.
      final contagem = List<int>.filled(m.k, 0);
      final raio = List<double>.filled(m.k, 0);
      for (final p in pontos) {
        var melhor = 0;
        for (var c = 1; c < m.k; c++) {
          if (_dist(p, m.centroids[c]) < _dist(p, m.centroids[melhor])) melhor = c;
        }
        contagem[melhor]++;
        raio[melhor] = math.max(raio[melhor], _dist(p, m.centroids[melhor]));
      }
      for (var c = 0; c < m.k; c++) {
        expect(m.participacao[c], closeTo(contagem[c] / pontos.length, 1e-12));
        expect(m.raios[c], closeTo(raio[c], 1e-9));
      }
      // (0,0) → 30 %, (5,10) → 20 %, (10,0) → 50 %.
      expect(m.participacao, [
        closeTo(0.3, 1e-12),
        closeTo(0.2, 1e-12),
        closeTo(0.5, 1e-12),
      ]);
      expect(m.pontosTreino, pontos.length);
      expect(m.versao, 1);
    });
  });

  group('trainContextModel — escolha de k', () {
    test('o k de maior silhueta com um grupo abaixo de 10 % é marcado '
        'inviável e não é escolhido', () {
      // A (100 pts) e B (90 pts) grandes; C (10 pts = 5 %) compacta e
      // separada de B. Com k = 3 cada nuvem vira um grupo — a melhor
      // silhueta —, mas C fica com 5 %. Com k = 2, C é absorvida por B.
      final pontos = [
        ..._cloud(0, 0, 100, 0.3),
        ..._cloud(10, 0, 90, 0.3),
        ..._cloud(17, 0, 10, 0.3),
      ];

      final k3 = kMeans(pontos, 3);
      final silhuetaK3 = silhouette(pontos, k3.assignments, 3);

      final m = trainContextModel(pontos, features: _xy, versao: 1)!;
      final candidato3 = m.candidatos.singleWhere((c) => c.k == 3);
      expect(candidato3.viavel, isFalse);
      expect(candidato3.silhueta, isNull);
      expect(candidato3.menorParticipacao, closeTo(0.05, 1e-12));

      expect(m.k, isNot(3));
      expect(m.k, 2);
      expect(silhuetaK3, greaterThan(m.silhueta),
          reason: 'sem a restrição, k = 3 venceria');
      expect(m.participacao.reduce(math.min),
          greaterThanOrEqualTo(participacaoMinimaGrupo));

      // Todo candidato viável respeita a restrição; o escolhido tem a
      // maior silhueta entre os viáveis.
      final viaveis = m.candidatos.where((c) => c.viavel).toList();
      expect(viaveis, isNotEmpty);
      for (final c in m.candidatos) {
        expect(c.viavel, c.menorParticipacao >= participacaoMinimaGrupo && c.silhueta != null);
      }
      final melhor = viaveis.map((c) => c.silhueta!).reduce(math.max);
      expect(m.silhueta, melhor);
      expect([for (final c in m.candidatos) c.k], [2, 3, 4, 5, 6]);
    });

    test('devolve null quando nenhum k é viável', () {
      // Todos os pontos idênticos: não há dois pontos distintos.
      final parado = List.generate(50, (_) => [0.0, 800.0, 20.0, 60.0]);
      expect(trainContextModel(parado, features: clusterFeaturesDemanda, versao: 1), isNull);

      // Dois valores distintos, um com 5 %: k = 2 viola a participação e
      // k ≥ 3 não tem pontos distintos suficientes.
      final quaseParado = [
        ...List.generate(95, (_) => [0.0, 800.0, 20.0, 60.0]),
        ...List.generate(5, (_) => [30.0, 1800.0, 40.0, 60.0]),
      ];
      expect(
        trainContextModel(quaseParado, features: clusterFeaturesDemanda, versao: 1),
        isNull,
      );

      // Menos pontos que o menor k.
      expect(trainContextModel(const [], features: _xy, versao: 1), isNull);
      expect(trainContextModel(const [[1.0, 1.0]], features: _xy, versao: 1), isNull);
    });
  });

  group('ContextModel.assign e serialização', () {
    // Dois grupos: o 0 com raio 1, o 1 com raio abaixo do mínimo (usa
    // raioMinimoNovidade). A variável y tem escala 2 — o teste confere que
    // assign normaliza antes de medir.
    const modelo = ContextModel(
      versao: 3,
      features: [ClusterFeature('x', 1), ClusterFeature('y', 2, cap: 20)],
      centroids: [
        [0, 0],
        [10, 0],
      ],
      raios: [1.0, 0.1],
      participacao: [0.6, 0.4],
      silhueta: 0.8,
      candidatos: [
        CandidatoK(k: 2, silhueta: 0.8, menorParticipacao: 0.4, viavel: true),
        CandidatoK(k: 3, silhueta: null, menorParticipacao: 0.02, viavel: false),
      ],
      pontosTreino: 500,
    );

    ContextAssignment at(ContextModel m, double? x, double? y) =>
        m.assign((pid) => switch (pid) { 'x' => x, 'y' => y, _ => null });

    int? grupo(ContextAssignment a) => a is AssignedToGroup ? a.index : null;

    test('ponto perto de um centróide cai no grupo', () {
      expect(grupo(at(modelo, 0, 0)), 0);
      expect(grupo(at(modelo, 0.5, 0)), 0);
      expect(grupo(at(modelo, 9.9, 0)), 1);
      // Dentro de fatorNovidade × raio (1,25 × 1).
      expect(grupo(at(modelo, 1.2, 0)), 0);
      // y = 2 vale 1 unidade normalizada (escala 2).
      expect(grupo(at(modelo, 0, 2)), 0);
      // Grupo 1: raio 0,1 < raioMinimoNovidade → limite 1,25 × 0,25.
      expect(grupo(at(modelo, 10.3, 0)), 1);
    });

    test('ponto longe de tudo volta para a regra (novidade)', () {
      expect(at(modelo, 5, 0), isA<NoveltyFallback>());
      expect(at(modelo, 1.3, 0), isA<NoveltyFallback>());
      expect(at(modelo, 0, 2.6), isA<NoveltyFallback>(),
          reason: '2,6 / 2 = 1,3 > 1,25');
      expect(at(modelo, 10.4, 0), isA<NoveltyFallback>(),
          reason: 'raio mínimo 0,25 → limite 0,3125');
      expect(at(modelo, -40, 30), isA<NoveltyFallback>());
    });

    test('variável ausente devolve MissingFeatureFallback', () {
      expect(at(modelo, null, 0), isA<MissingFeatureFallback>());
      expect(at(modelo, 0, null), isA<MissingFeatureFallback>());
      expect(at(modelo, null, null), isA<MissingFeatureFallback>());
    });

    test('toJson/fromJson ida e volta preserva a classificação', () {
      final volta = ContextModel.fromJson(
        jsonDecode(jsonEncode(modelo.toJson())) as Map<String, dynamic>,
      );
      expect(jsonEncode(volta.toJson()), jsonEncode(modelo.toJson()));
      expect(volta.versao, 3);
      expect(volta.features[1].cap, 20);
      expect(volta.candidatos[1].silhueta, isNull);

      String descreve(ContextAssignment a) => switch (a) {
            AssignedToGroup(:final index) => 'g$index',
            NoveltyFallback() => 'novidade',
            MissingFeatureFallback() => 'sem dados',
          };
      final vistos = <String>{};
      for (var x = -2.0; x <= 12; x += 0.1) {
        for (var y = -3.0; y <= 3; y += 0.25) {
          final original = descreve(at(modelo, x, y));
          expect(descreve(at(volta, x, y)), original, reason: '($x, $y)');
          vistos.add(original);
        }
      }
      expect(vistos, containsAll(['g0', 'g1', 'novidade']));

      // Também um modelo treinado de verdade.
      final treinado = trainContextModel(
        _regimesDeConducao(),
        features: clusterFeaturesDemanda,
        versao: 1,
      )!;
      final treinadoVolta = ContextModel.fromJson(
        jsonDecode(jsonEncode(treinado.toJson())) as Map<String, dynamic>,
      );
      for (final p in _regimesDeConducao()) {
        final pid = {for (var d = 0; d < 4; d++) clusterFeaturesDemanda[d].pidKey: p[d]};
        expect(
          descreve(treinadoVolta.assign((k) => pid[k])),
          descreve(treinado.assign((k) => pid[k])),
        );
      }
    });

    test('todo ponto de treino cai no próprio grupo (o raio cobre o treino)', () {
      final regimes = _regimesDeConducao();
      final m = trainContextModel(regimes, features: clusterFeaturesDemanda, versao: 1)!;
      for (final p in regimes) {
        final pid = {for (var d = 0; d < 4; d++) clusterFeaturesDemanda[d].pidKey: p[d]};
        expect(m.assign((k) => pid[k]), isA<AssignedToGroup>());
      }
    });

    test('ClusterFeature normaliza pela escala e aplica o teto', () {
      const f = ClusterFeature('run_time_since_start', 300, cap: 1200);
      expect(f.normalize(150), 0.5);
      expect(f.normalize(1200), 4);
      expect(f.normalize(5000), 4);
      expect(modelo.centroidFisico(1), [10, 0]);
      expect(modelo.normalizePoint([3, 50]), [3, 10]);
    });
  });

  group('trainContextModel — teto efetivo do tempo desde a partida', () {
    // Uma sessão de treino, em unidade de engenharia e na ordem de
    // [clusterFeaturesDemanda]: marcha lenta fria logo depois da partida
    // (rotação acelerada), trânsito urbano e, até [ultimoSegundo], marcha
    // lenta com o motor aquecido. Com 15 min de sessão, o maior tempo
    // desde a partida visto no treino é 899 s — abaixo dos 1200 s
    // declarados.
    List<List<double>> sessao({int ultimoSegundo = 899}) => [
          for (var t = 0; t < 120; t++)
            [0, 1000 + 20 * math.sin(t * 0.7), 25 + 1.5 * math.cos(t * 1.3), t.toDouble()],
          for (var t = 120; t < 600; t++)
            [
              35 + 10 * math.sin(t * 0.37),
              1900 + 150 * math.cos(t * 0.53),
              40 + 4 * math.sin(t * 0.91),
              t.toDouble(),
            ],
          for (var t = 600; t <= ultimoSegundo; t++)
            [0, 800 + 20 * math.sin(t * 0.7), 20 + 1.5 * math.cos(t * 1.3), t.toDouble()],
        ];

    ContextAssignment classifica(ContextModel m, List<double> p) => m.assign(
          (pid) => p[clusterFeaturesDemanda.indexWhere((f) => f.pidKey == pid)],
        );

    test('o teto do modelo é o maior tempo visto no treino, e uma viagem mais '
        'longa que as de treino continua no grupo aquecido', () {
      final pontos = sessao();
      final m = trainContextModel(pontos, features: clusterFeaturesDemanda, versao: 1)!;
      expect([for (final f in m.features) f.cap], [null, null, null, 899]);
      expect(
        [for (final f in m.features) (f.pidKey, f.scale)],
        [for (final f in clusterFeaturesDemanda) (f.pidKey, f.scale)],
      );

      // O grupo aquecido é o do último ponto de treino (motor parado, 899 s).
      final aquecido = (classifica(m, pontos.last) as AssignedToGroup).index;
      final centro = m.centroidFisico(aquecido);
      expect(centro[0], closeTo(0, 1e-9));
      expect(centro[3], greaterThan(600));

      // O mesmo regime, com o motor ligado há mais tempo que em qualquer
      // sessão de treino — até 40 min, o dobro do teto declarado. Sem o
      // teto efetivo, 2400 s contaria como 1200 s, a mais de 300 s do
      // centróide (1 unidade normalizada), além do portão de novidade
      // (1,25 × o raio do grupo, que só cobre os 300 s de marcha lenta
      // aquecida do treino): a viagem longa cairia inteira na regra.
      for (final segundos in [899.0, 900.0, 1200.0, 2400.0]) {
        expect(
          classifica(m, [centro[0], centro[1], centro[2], segundos]),
          isA<AssignedToGroup>().having((a) => a.index, 'index', aquecido),
          reason: '$segundos s de motor',
        );
      }

      // O teto efetivo vai junto com o modelo salvo.
      final volta = ContextModel.fromJson(
        jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>,
      );
      expect(volta.features[3].cap, 899);
      expect(
        classifica(volta, [centro[0], centro[1], centro[2], 2400]),
        isA<AssignedToGroup>().having((a) => a.index, 'index', aquecido),
      );
    });

    test('treino mais longo que o teto declarado fica com o declarado', () {
      final m = trainContextModel(
        sessao(ultimoSegundo: 1799),
        features: clusterFeaturesDemanda,
        versao: 1,
      )!;
      expect([for (final f in m.features) f.cap], [null, null, null, 1200]);
    });
  });
}
