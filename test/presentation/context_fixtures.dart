import 'package:pulso/domain/analysis/context_clustering.dart';
import 'package:pulso/domain/analysis/context_tracker.dart';

/// Modelo de agrupamento com dois grupos bem separados, montado à mão
/// (sem treino) para os testes de tela. Centróides em unidade
/// normalizada, na ordem de `clusterFeaturesDemanda` (velocidade/50,
/// rotação/1000, carga/25, tempo desde a partida/300 com teto de 1200 s):
///
/// - grupo 0 (GRUPO 1): parado, 800 rpm, 20 % de carga;
/// - grupo 1 (GRUPO 2): 60 km/h, 2000 rpm, 50 % de carga.
ContextModel twoGroupModel() => const ContextModel(
      versao: 1,
      features: clusterFeaturesDemanda,
      centroids: [
        [0, 0.8, 0.8, 4],
        [1.2, 2.0, 2.0, 4],
      ],
      raios: [0.5, 0.5],
      participacao: [0.5, 0.5],
      silhueta: 0.9,
      candidatos: [],
      pontosTreino: 200,
    );

/// Rastreador com [model] que já observou um ponto exatamente no
/// centróide do grupo 1 (GRUPO 2) — ou, sem modelo, só a velocidade e o
/// arrefecimento de um trecho urbano pela regra.
///
/// O tempo desde a partida vai acima do teto (1500 s > 1200 s): a
/// extrapolação pelo relógio em `ContextTracker.valueAt` não tira o ponto
/// do centróide, qualquer que seja o instante da consulta.
ContextTracker trackerInGroup2({ContextModel? model}) {
  final tracker = ContextTracker(features: clusterFeaturesDemanda, model: model);
  final ts = DateTime(2026, 8, 20, 9, 5);
  tracker
    ..observe('vehicle_speed', 60, ts)
    ..observe('coolant_temp', 92, ts)
    ..observe('engine_rpm', 2000, ts)
    ..observe('engine_load', 50, ts)
    ..observe('run_time_since_start', 1500, ts);
  return tracker;
}
