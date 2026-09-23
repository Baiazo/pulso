import 'pid_definition.dart';

/// Catálogo do Modo 01 (SAE J1979) — tabela do §8 do PROJETO-OBD-II.md.
///
/// `fuel_pressure` (0A), `absolute_load` (43) e `ambient_air_temp` (46) não
/// aparecem na tabela de prioridades do §10 (que cobre só 20 dos 23 PIDs
/// desta tabela — e 0A ali se refere ao Modo de serviço 0A, não a este PID,
/// como o próprio documento avisa). Ficaram em `baixa` por serem parâmetros
/// secundários de variação lenta, na falta de uma prioridade explícita.
const List<PidDefinition> pidCatalog = [
  PidDefinition(
    mode: 0x01,
    pid: 0x04,
    key: 'engine_load',
    label: 'Carga calculada do motor',
    unit: '%',
    byteCount: 1,
    decode: _engineLoad,
    resolution: _resEngineLoad,
    min: 0,
    max: 100,
    priority: SamplingPriority.alta,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x05,
    key: 'coolant_temp',
    label: 'Temperatura do arrefecimento (ECT)',
    unit: '°C',
    byteCount: 1,
    decode: _coolantTemp,
    resolution: _resCoolantTemp,
    min: -40,
    max: 215,
    priority: SamplingPriority.media,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x06,
    key: 'short_fuel_trim_1',
    label: 'Correção de curto prazo, banco 1',
    unit: '%',
    byteCount: 1,
    decode: _fuelTrim,
    resolution: _resFuelTrim,
    min: -100,
    max: 99.2,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x07,
    key: 'long_fuel_trim_1',
    label: 'Correção de longo prazo, banco 1',
    unit: '%',
    byteCount: 1,
    decode: _fuelTrim,
    resolution: _resFuelTrim,
    min: -100,
    max: 99.2,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x0A,
    key: 'fuel_pressure',
    label: 'Pressão do combustível',
    unit: 'kPa',
    byteCount: 1,
    decode: _fuelPressure,
    resolution: _resFuelPressure,
    min: 0,
    max: 765,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x0B,
    key: 'intake_map',
    label: 'Pressão absoluta do coletor (MAP)',
    unit: 'kPa',
    byteCount: 1,
    decode: _singleByteIdentity,
    resolution: _resSingleByteIdentity,
    min: 0,
    max: 255,
    priority: SamplingPriority.media,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x0C,
    key: 'engine_rpm',
    label: 'Rotação do motor',
    unit: 'rpm',
    byteCount: 2,
    decode: _engineRpm,
    resolution: _resEngineRpm,
    min: 0,
    max: 16383.75,
    priority: SamplingPriority.alta,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x0D,
    key: 'vehicle_speed',
    label: 'Velocidade do veículo',
    unit: 'km/h',
    byteCount: 1,
    decode: _singleByteIdentity,
    resolution: _resSingleByteIdentity,
    min: 0,
    max: 255,
    priority: SamplingPriority.alta,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x0E,
    key: 'timing_advance',
    label: 'Avanço de ignição',
    unit: '°',
    byteCount: 1,
    decode: _timingAdvance,
    resolution: _resTimingAdvance,
    min: -64,
    max: 63.5,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x0F,
    key: 'intake_air_temp',
    label: 'Temperatura do ar admitido (IAT)',
    unit: '°C',
    byteCount: 1,
    decode: _coolantTemp,
    resolution: _resCoolantTemp,
    min: -40,
    max: 215,
    priority: SamplingPriority.media,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x10,
    key: 'maf_rate',
    label: 'Fluxo de massa de ar (MAF)',
    unit: 'g/s',
    byteCount: 2,
    decode: _mafRate,
    resolution: _resMafRate,
    min: 0,
    max: 655.35,
    priority: SamplingPriority.media,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x11,
    key: 'throttle_position',
    label: 'Posição do acelerador (TPS)',
    unit: '%',
    byteCount: 1,
    decode: _engineLoad,
    resolution: _resEngineLoad,
    min: 0,
    max: 100,
    priority: SamplingPriority.alta,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x1F,
    key: 'run_time_since_start',
    label: 'Tempo desde a partida',
    unit: 's',
    byteCount: 2,
    decode: _twoByteBigEndian,
    resolution: _resTwoByteBigEndian,
    min: 0,
    max: 65535,
    priority: SamplingPriority.sobDemanda,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x21,
    key: 'distance_with_mil',
    label: 'Distância com MIL ligada',
    unit: 'km',
    byteCount: 2,
    decode: _twoByteBigEndian,
    resolution: _resTwoByteBigEndian,
    min: 0,
    max: 65535,
    priority: SamplingPriority.sobDemanda,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x2F,
    key: 'fuel_level',
    label: 'Nível do tanque',
    unit: '%',
    byteCount: 1,
    decode: _engineLoad,
    resolution: _resEngineLoad,
    min: 0,
    max: 100,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x33,
    key: 'barometric_pressure',
    label: 'Pressão barométrica absoluta',
    unit: 'kPa',
    byteCount: 1,
    decode: _singleByteIdentity,
    resolution: _resSingleByteIdentity,
    min: 0,
    max: 255,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x3C,
    key: 'catalyst_temp_b1s1',
    label: 'Temperatura do catalisador B1S1',
    unit: '°C',
    byteCount: 2,
    decode: _catalystTemp,
    resolution: _resCatalystTemp,
    min: -40,
    max: 6513.5,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x42,
    key: 'control_module_voltage',
    label: 'Tensão do módulo de controle',
    unit: 'V',
    byteCount: 2,
    decode: _controlModuleVoltage,
    resolution: _resControlModuleVoltage,
    min: 0,
    max: 65.535,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x43,
    key: 'absolute_load',
    label: 'Valor absoluto de carga',
    unit: '%',
    byteCount: 2,
    decode: _absoluteLoad,
    resolution: _resAbsoluteLoad,
    min: 0,
    max: 25700,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x44,
    key: 'commanded_equiv_ratio',
    label: 'Razão lambda comandada',
    unit: '',
    byteCount: 2,
    decode: _commandedEquivRatio,
    resolution: _resCommandedEquivRatio,
    min: 0,
    max: 2,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x46,
    key: 'ambient_air_temp',
    label: 'Temperatura do ar ambiente',
    unit: '°C',
    byteCount: 1,
    decode: _coolantTemp,
    resolution: _resCoolantTemp,
    min: -40,
    max: 215,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x5C,
    key: 'engine_oil_temp',
    label: 'Temperatura do óleo do motor',
    unit: '°C',
    byteCount: 1,
    decode: _coolantTemp,
    resolution: _resCoolantTemp,
    min: -40,
    max: 210,
    priority: SamplingPriority.baixa,
  ),
  PidDefinition(
    mode: 0x01,
    pid: 0x5E,
    key: 'fuel_rate',
    label: 'Taxa de consumo de combustível',
    unit: 'L/h',
    byteCount: 2,
    decode: _fuelRate,
    resolution: _resFuelRate,
    min: 0,
    max: 3276.75,
    priority: SamplingPriority.media,
  ),
];

// Passo de quantização de cada fórmula do §8, declarado ao lado da função
// de que deriva: é o coeficiente que multiplica o valor bruto. Alimenta
// `PidDefinition.resolution` — ver a documentação lá.

double _singleByteIdentity(List<int> b) => b[0].toDouble();

/// `A` — o byte cru já é o valor.
const double _resSingleByteIdentity = 1;

double _engineLoad(List<int> b) => b[0] * 100 / 255;

/// `A·100/255`.
const double _resEngineLoad = 100 / 255;

double _coolantTemp(List<int> b) => (b[0] - 40).toDouble();

/// `A − 40` — deslocamento não muda o passo.
const double _resCoolantTemp = 1;

double _fuelTrim(List<int> b) => (b[0] - 128) * 100 / 128;

/// `(A − 128)·100/128`.
const double _resFuelTrim = 100 / 128;

double _fuelPressure(List<int> b) => (b[0] * 3).toDouble();

/// `A·3`.
const double _resFuelPressure = 3;

double _engineRpm(List<int> b) => (256 * b[0] + b[1]) / 4;

/// `(256A + B)/4`.
const double _resEngineRpm = 1 / 4;

double _timingAdvance(List<int> b) => b[0] / 2 - 64;

/// `A/2 − 64`.
const double _resTimingAdvance = 1 / 2;

double _mafRate(List<int> b) => (256 * b[0] + b[1]) / 100;

/// `(256A + B)/100`.
const double _resMafRate = 1 / 100;

double _twoByteBigEndian(List<int> b) => (256 * b[0] + b[1]).toDouble();

/// `256A + B` — contagem inteira.
const double _resTwoByteBigEndian = 1;

double _catalystTemp(List<int> b) => (256 * b[0] + b[1]) / 10 - 40;

/// `(256A + B)/10 − 40`.
const double _resCatalystTemp = 1 / 10;

double _controlModuleVoltage(List<int> b) => (256 * b[0] + b[1]) / 1000;

/// `(256A + B)/1000`.
const double _resControlModuleVoltage = 1 / 1000;

double _absoluteLoad(List<int> b) => (256 * b[0] + b[1]) * 100 / 255;

/// `(256A + B)·100/255`.
const double _resAbsoluteLoad = 100 / 255;

double _commandedEquivRatio(List<int> b) => (256 * b[0] + b[1]) / 32768;

/// `(256A + B)/32768`.
const double _resCommandedEquivRatio = 1 / 32768;

double _fuelRate(List<int> b) => (256 * b[0] + b[1]) / 20;

/// `(256A + B)/20`.
const double _resFuelRate = 1 / 20;
