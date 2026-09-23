/// Frequência de amostragem no rodízio do agendador (§10). O agendador lê
/// esse campo do catálogo — nunca mantém lista própria de PIDs, para nunca
/// existir um PID cadastrado e esquecido no rodízio.
enum SamplingPriority {
  alta,
  media,
  baixa,
  sobDemanda,
}

/// Definição de um PID do Modo 01 (SAE J1979), incluindo como decodificar
/// seus bytes de dado para unidade de engenharia. Fonte única de verdade
/// para catálogo (§8), agendamento (§10) e validação de faixa.
class PidDefinition {
  const PidDefinition({
    required this.mode,
    required this.pid,
    required this.key,
    required this.label,
    required this.unit,
    required this.byteCount,
    required this.decode,
    required this.resolution,
    required this.min,
    required this.max,
    required this.priority,
  });

  final int mode;
  final int pid;
  final String key;
  final String label;
  final String unit;
  final int byteCount;
  final double Function(List<int> bytes) decode;

  /// Passo de quantização do PID: a menor diferença possível entre dois
  /// valores decodificados, em unidade de engenharia. É o coeficiente
  /// linear da fórmula do §8 — `engine_rpm` decodifica `(256A+B)/4`, logo
  /// `resolution` é 0,25; `fuel_level` decodifica `A·100/255`, logo é
  /// 100/255 ≈ 0,392. O valor lido nunca é contínuo: ele anda de
  /// `resolution` em `resolution`.
  ///
  /// Declarar isso aqui, ao lado de [decode], evita que os dois divirjam —
  /// e serve a dois consumidores:
  ///
  /// 1. O piso de desvio padrão do §12.4 (`stdDevFloorFor`). Sem ele, um
  ///    parâmetro que passa muito tempo no mesmo degrau acumula baseline
  ///    com σ ≈ 0, e o primeiro degrau seguinte vira anomalia crítica sem
  ///    que nada tenha acontecido no veículo.
  /// 2. A tolerância da comparação com scanner comercial (§14/seção 3.7 do
  ///    TCC), que define consistência como divergência dentro da resolução
  ///    declarada para o PID.
  ///
  /// Todas as fórmulas do §8 são afins (`a·bruto + b`), então o passo é
  /// constante ao longo da faixa. Se algum PID futuro tiver fórmula não
  /// linear, este campo precisa virar função do valor.
  final double resolution;

  final double min;
  final double max;
  final SamplingPriority priority;
}
