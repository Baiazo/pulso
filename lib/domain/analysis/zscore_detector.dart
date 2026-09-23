import 'dart:collection';

// O piso de σ depende do passo de quantização declarado no catálogo de PIDs
// (§8) — ver `stdDevFloorFor`. É o mesmo tipo de dependência que
// `analysis_engine.dart` já tem sobre `data/repositories/`: código puro,
// sem Flutter, então a regra 3 do §2.1 continua valendo.
import '../../data/obd/pids/pid_decoder.dart' show findPidByKey;
import '../entities/enums.dart';

/// Amostras mínimas antes de avaliar (§12.4, guarda 1) — com poucas
/// amostras, σ é uma estimativa ruim.
const int minSamplesForEvaluation = 100;

/// Pisos de desvio padrão por PID (§12.4, guarda 2) — sem isso, um
/// parâmetro quase constante (ex.: tensão com o motor parado) gera σ≈0 e
/// qualquer flutuação de leitura vira Z-score infinito.
const Map<String, double> stdDevFloors = {
  'engine_rpm': 25,
  'vehicle_speed': 1.0,
  'coolant_temp': 0.8,
  'throttle_position': 1.0,
  'engine_load': 1.5,
  'control_module_voltage': 0.15,
  'maf_rate': 0.5,
};

/// Piso genérico para PIDs sem piso explícito no §12.4 — o documento só
/// lista 7; sem isso, os demais parâmetros ficariam sem guarda nenhuma.
const double defaultStdDevFloor = 0.05;

/// Piso efetivo de σ: o maior entre o piso declarado no §12.4 e o passo de
/// quantização do próprio PID (`PidDefinition.resolution`).
///
/// Por que o passo entra aqui. O valor que chega do veículo não é contínuo:
/// ele anda de `resolution` em `resolution`. Um parâmetro que fica muito
/// tempo no mesmo degrau acumula baseline com σ próximo de zero — e, no
/// limite, exatamente zero. Quando ele finalmente sobe um degrau, o
/// Z-score divide essa mudança mínima por um piso menor que ela e produz
/// um valor alto sem que nada tenha acontecido no veículo. Foi o que
/// aconteceu com `fuel_level`, cujo passo é 100/255 ≈ 0,392 contra o piso
/// genérico de 0,05: um único degrau dava |z| = 7,84, crítico e
/// permanente. Não era defeito do detector — era o piso especificado
/// abaixo da granularidade do dado.
///
/// Por que `resolution` e não `resolution/√12`. O ruído de quantização tem
/// σ = q/√12 ≈ 0,289·q, que é o desvio da distribuição uniforme dentro de
/// um degrau. Usar isso como piso faria um degrau inteiro valer
/// |z| = √12 ≈ 3,46 — ainda acima do limiar de atenção. Com piso `q`, o
/// mesmo degrau vale |z| = 1: a menor mudança observável deixa de ser, por
/// construção, um evento estatisticamente extremo. É o comportamento que
/// se quer, e o preço é perder sensibilidade a desvios menores que um
/// degrau — que, por definição, não são observáveis neste PID.
///
/// Os sete pisos explícitos do §12.4 continuam valendo onde já são maiores
/// que o passo: `engine_rpm` mantém 25 (o passo é 0,25), `engine_load`
/// mantém 1,5 (passo 0,392). O piso só sobe, nunca desce.
///
/// PIDs derivados pelo motor de análise (`consumo_lh`, `consumo_kml`) não
/// estão no catálogo e não têm passo de quantização próprio — caem no
/// piso declarado, como antes.
double stdDevFloorFor(String pidKey) {
  final declarado = stdDevFloors[pidKey] ?? defaultStdDevFloor;
  final passo = quantizationStepFor(pidKey);
  return passo > declarado ? passo : declarado;
}

/// Passo de quantização do PID conforme o catálogo (§8), ou 0 para chaves
/// que não são PIDs lidos do veículo (os parâmetros derivados do §12.7).
double quantizationStepFor(String pidKey) =>
    findPidByKey(pidKey)?.resolution ?? 0;

/// Resultado de avaliar uma leitura contra a baseline. `evaluated = false`
/// quando ainda não há amostras suficientes ("perfil em construção" na
/// interface) — nesse caso `z` não tem significado.
class ZScoreResult {
  const ZScoreResult({required this.z, required this.evaluated});

  final double z;
  final bool evaluated;

  bool exceedsThreshold(double threshold) => evaluated && z.abs() > threshold;
}

/// `z = (x − μ) / σ`, com as guardas 1 e 2 do §12.4 já aplicadas.
ZScoreResult computeZScore({
  required double value,
  required int n,
  required double mean,
  required double stdDev,
  required String pidKey,
}) {
  if (n < minSamplesForEvaluation) {
    return const ZScoreResult(z: 0, evaluated: false);
  }
  final floor = stdDevFloorFor(pidKey);
  final effectiveStdDev = stdDev < floor ? floor : stdDev;
  return ZScoreResult(z: (value - mean) / effectiveStdDev, evaluated: true);
}

/// Severidade por faixa de |z| (§12.4). `null` quando abaixo do limiar de
/// atenção — não é anomalia.
AnomalySeverity? severityFor(
  double absZ, {
  double attentionThreshold = 3.0,
  double seriousThreshold = 4.0,
  double criticalThreshold = 6.0,
}) {
  if (absZ >= criticalThreshold) return AnomalySeverity.critico;
  if (absZ >= seriousThreshold) return AnomalySeverity.serio;
  if (absZ >= attentionThreshold) return AnomalySeverity.atencao;
  return null;
}

/// Guarda 3 do §12.4: só alerta o usuário depois de 5 amostras com |z| >
/// limiar dentro de uma janela das últimas 10 — um pico isolado é ruído de
/// comunicação, não anomalia mecânica.
///
/// Importante: essa guarda decide só se o usuário É AVISADO. Se uma
/// leitura pontual excede o limiar, ela continua fora da baseline (§12.5)
/// mesmo que o debounce não dispare o alerta — um blip isolado não deve
/// contaminar a média mesmo que não vire notificação.
class DebounceTracker {
  static const windowSize = 10;
  static const requiredFlags = 5;

  final Map<String, Queue<bool>> _windows = {};

  /// Registra se a amostra atual excedeu o limiar e devolve `true` quando
  /// a janela já acumulou amostras suficientes para alertar.
  bool registerAndCheck(String key, {required bool exceededThreshold}) {
    final window = _windows.putIfAbsent(key, Queue<bool>.new);
    window.addLast(exceededThreshold);
    if (window.length > windowSize) window.removeFirst();
    return window.where((flagged) => flagged).length >= requiredFlags;
  }

  void reset(String key) => _windows.remove(key);
}

/// Chave composta `(pidKey, contexto)` usada pelo [DebounceTracker] — a
/// baseline é por contexto (§12.2), então o debounce também precisa ser.
String debounceKey(String pidKey, OperatingContext contexto) =>
    '$pidKey|${contexto.name}';
