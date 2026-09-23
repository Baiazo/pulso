import 'package:flutter_test/flutter_test.dart';
import 'package:pulso/domain/analysis/context_clustering.dart';

const List<ClusterFeature> _xy = [ClusterFeature('x', 1), ClusterFeature('y', 1)];

void main() {
  test('ponto de treino equidistante de dois centróides: raio e participação '
      'seguem a mesma atribuição de assign', () {
    // Caso achado na revisão: com k = 4, (0,1) fica a d² = 4 de (0,3) e de
    // (2,1). O k-means o dava a um grupo e assign (menor índice canônico)
    // ao outro, de raio 0 — o próprio ponto de treino virava novidade e a
    // participação gravada não batia com a classificação.
    const pontos = [
      [3.0, 1.0], [0.0, 3.0], [2.0, 3.0], [0.0, 1.0], [3.0, 1.0], [2.0, 3.0],
      [6.0, 3.0], [6.0, 1.0], [2.0, 1.0], [3.0, 3.0], [0.0, 3.0], [2.0, 1.0],
    ];
    final m = trainContextModel(pontos, features: _xy, versao: 1)!;
    expect(m.k, 4, reason: 'o empate só existe com este k');
    final contagem = List<int>.filled(m.k, 0);
    for (final p in pontos) {
      final a = m.assign((pid) => pid == 'x' ? p[0] : p[1]);
      expect(a, isA<AssignedToGroup>(), reason: 'ponto de treino $p');
      contagem[(a as AssignedToGroup).index]++;
    }
    expect([for (final c in contagem) c / pontos.length], m.participacao);
  });
}
