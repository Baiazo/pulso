import 'package:flutter_test/flutter_test.dart';
import 'package:pulso/domain/analysis/context_clustering.dart';
import 'package:pulso/presentation/widgets/context_label.dart';

/// Modelo montado à mão com [centroids] em unidade normalizada, na ordem
/// de [features] (por padrão `clusterFeaturesDemanda`: velocidade/50,
/// rotação/1000, carga/25, tempo desde a partida/300).
ContextModel _model(
  List<List<double>> centroids, {
  List<ClusterFeature> features = clusterFeaturesDemanda,
}) =>
    ContextModel(
      versao: 1,
      features: features,
      centroids: centroids,
      raios: [for (final _ in centroids) 0.5],
      participacao: [for (final _ in centroids) 1 / centroids.length],
      silhueta: 0.5,
      candidatos: const [],
      pontosTreino: 100,
    );

void main() {
  group('describeContextGroup', () {
    test('mostra velocidade, rotação e a fase de aquecimento em minutos', () {
      // 48 km/h, 1900 rpm, 35 % de carga, 225 s de motor.
      final model = _model([
        [0.96, 1.9, 1.4, 0.75],
      ]);

      expect(describeContextGroup(model, 0), '~48 km/h · 1900 rpm · ~4 min de motor');
    });

    // O caso dos modelos treinados com dados reais: mesma velocidade e
    // rotação, um grupo logo depois da partida e outro com o motor quente.
    test('grupos que só diferem no tempo desde a partida têm legendas diferentes', () {
      final model = _model([
        [0, 0.8, 0.8, 0.75], // 225 s
        [0, 0.8, 0.8, 2.25], // 675 s
      ]);

      expect(describeContextGroup(model, 0), '~0 km/h · 800 rpm · ~4 min de motor');
      expect(describeContextGroup(model, 1), '~0 km/h · 800 rpm · ~11 min de motor');
    });

    test('menos de meio minuto de motor não vira "~0 min"', () {
      final model = _model([
        [0, 0.8, 0.8, 0.05], // 15 s
      ]);

      expect(describeContextGroup(model, 0), '~0 km/h · 800 rpm · <1 min de motor');
    });

    test('na variante com temperatura, a temperatura do centróide entra na legenda', () {
      final model = _model(
        [
          [0, 0.8, 0.8, 2.25, 4.4], // 88 °C
        ],
        features: clusterFeaturesComEct,
      );

      expect(describeContextGroup(model, 0), '~0 km/h · 800 rpm · ~11 min de motor · 88 °C');
    });

    // Carga só aparece quando é ela que separa os grupos: aqui os grupos 0
    // e 1 coincidem em tudo o que a legenda mostra, o 2 não.
    test('carga entra só nos grupos que sem ela teriam a mesma legenda', () {
      final model = _model([
        [0, 0.8, 0.8, 4], // 20 % de carga
        [0, 0.8, 2.0, 4], // 50 % de carga
        [1.2, 2.0, 2.0, 4],
      ]);

      expect(
        describeContextGroup(model, 0),
        '~0 km/h · 800 rpm · 20 % de carga · ~20 min de motor',
      );
      expect(
        describeContextGroup(model, 1),
        '~0 km/h · 800 rpm · 50 % de carga · ~20 min de motor',
      );
      expect(describeContextGroup(model, 2), '~60 km/h · 2000 rpm · ~20 min de motor');
    });

    test('centróides diferentes além do arredondamento nunca dão a mesma legenda', () {
      // Um grupo por variável, cada um a um passo visível do grupo 0.
      final model = _model(
        [
          [0, 0.8, 0.8, 2.0, 4.5],
          [0.1, 0.8, 0.8, 2.0, 4.5], // +5 km/h
          [0, 0.9, 0.8, 2.0, 4.5], // +100 rpm
          [0, 0.8, 1.2, 2.0, 4.5], // +10 % de carga
          [0, 0.8, 0.8, 3.0, 4.5], // +5 min
          [0, 0.8, 0.8, 2.0, 4.0], // −10 °C
        ],
        features: clusterFeaturesComEct,
      );

      final legendas = [for (var i = 0; i < model.k; i++) describeContextGroup(model, i)];
      expect(legendas.toSet(), hasLength(model.k), reason: legendas.join('\n'));
    });
  });
}
