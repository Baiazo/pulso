import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/analysis/context_clustering.dart';
import '../../domain/analysis/context_tracker.dart';
import 'app_providers.dart';

/// Chave da preferência — guarda `ContextStrategy.jsonValue`, a mesma
/// string do banco (`context_models.estrategia`) e do gerador de
/// evidências (`--dart-define=CONTEXTO=...`), nunca o índice do enum
/// (mesmo motivo do §2.1, regra 4: reordenar o enum não pode mudar o que
/// já está gravado).
const contextStrategyPrefKey = 'contexto_estrategia';

/// Classificador de contexto escolhido pelo usuário — regra fixa do §12.2
/// ou agrupamento por veículo —, persistido entre aberturas do app.
///
/// Vale a partir da PRÓXIMA sessão: `ActiveSessionController.startFor` lê
/// este valor uma vez e fixa o rastreador da sessão. Trocar de
/// classificador no meio de uma sessão misturaria dois particionamentos
/// nas leituras de uma mesma viagem.
final contextStrategyProvider =
    AsyncNotifierProvider<ContextStrategyController, ContextStrategy>(
  ContextStrategyController.new,
);

class ContextStrategyController extends AsyncNotifier<ContextStrategy> {
  @override
  Future<ContextStrategy> build() async {
    // Preferência ilegível não pode impedir uma sessão de coleta de
    // começar (`startFor` espera por este valor): sem canal de plataforma
    // ou com um valor que esta versão do app não conhece, vale a
    // estratégia padrão — a regra fixa, que funciona sem treino nenhum.
    // Capturar aqui também evita o retry automático do Riverpod 3 sobre
    // um provider que lançou.
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(contextStrategyPrefKey);
      return stored == null ? defaultContextStrategy : ContextStrategyInfo.fromJsonValue(stored);
    } catch (_) {
      return defaultContextStrategy;
    }
  }

  Future<void> select(ContextStrategy strategy) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(contextStrategyPrefKey, strategy.jsonValue);
    if (!ref.mounted) return;
    state = AsyncData(strategy);
  }
}

/// Modelo de agrupamento treinado para o veículo com a estratégia
/// escolhida, ou `null` — na regra, ou antes do treino (partida a frio:
/// menos de `sessoesParaTreino` sessões encerradas que renderam ponto de
/// treino).
///
/// Mesma consulta de `ContextModelService.activeModel`, feita direto no
/// repositório: montar o serviço exigiria um `AnalysisEngine` só para
/// responder "existe modelo?".
final storedContextModelProvider =
    FutureProvider.family<ContextModel?, int>((ref, vehicleId) async {
  final strategy = await ref.watch(contextStrategyProvider.future);
  if (strategy.clusterFeatures == null) return null;
  final stored = await ref
      .watch(contextModelRepositoryProvider)
      .latest(vehicleId: vehicleId, estrategia: strategy);
  return stored?.model;
});
