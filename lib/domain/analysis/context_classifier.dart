import '../entities/enums.dart';

/// PIDs de que o contexto de uma leitura depende. Em cada ciclo de
/// amostragem eles são lidos ANTES dos demais, e só então as leituras do
/// ciclo são classificadas e gravadas.
///
/// Sem isso, no primeiro ciclo de toda sessão os PIDs que vêm antes de
/// `vehicle_speed` no catálogo (`engine_load`, `coolant_temp`,
/// `short_fuel_trim_1`...) eram classificados com os valores iniciais
/// inventados do agendador (0 km/h, 90 °C): um veículo que só anda em
/// rodovia ganhava uma leitura por sessão em `parado_frio`/`parado_quente`,
/// e cada uma criava uma baseline que nunca chegava a n = 100.
const List<String> contextInputPids = ['vehicle_speed', 'coolant_temp'];

bool isContextInput(String pidKey) => contextInputPids.contains(pidKey);

/// Classifica o contexto operacional (§12.2) — pré-requisito de
/// `SamplingScheduler` (item 8): toda leitura persistida precisa de um
/// contexto, então essa parte do motor de análise (item 10) precisou vir
/// antes do previsto na ordem do §17. O resto do motor (Welford, Z-score,
/// EWMA) continua no item 10.
///
/// Dart puro — nenhum import de `package:flutter/...` (§2.1, regra 3):
/// roda em teste unitário sem framework, e o serviço Python da Fase 3 vai
/// reimplementar o mesmo contrato.
OperatingContext classifyContext({
  required double speedKmh,
  required double coolantTempC,
}) {
  if (speedKmh <= 0) {
    return coolantTempC < 70
        ? OperatingContext.paradoFrio
        : OperatingContext.paradoQuente;
  }
  return speedKmh <= 60 ? OperatingContext.urbano : OperatingContext.rodovia;
}
