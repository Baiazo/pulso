import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/anomaly.dart';
import '../../domain/entities/baseline.dart' as domain;
import '../../domain/entities/enums.dart';
import '../connection/connection_state.dart';
import '../driving/driving_mode_disclaimer.dart';
import '../driving/driving_mode_screen.dart';
import '../parameters/parameter_detail_screen.dart';
import '../providers/active_session_controller.dart';
import '../providers/live_data_providers.dart';
import '../theme/colors.dart';
import '../theme/spacing.dart';
import '../theme/typography.dart';
import '../widgets/arc_gauge.dart';
import '../widgets/context_label.dart';
import '../widgets/severity_colors.dart';
import '../widgets/stat_tile.dart';

/// Faixa de exibição do gauge — não é o mínimo/máximo físico do PID
/// (§8: RPM vai até 16383,75 na fórmula, ninguém dirige lá): é a faixa
/// que faz sentido no mostrador.
const _rpmDisplayRange = (min: 0.0, max: 7000.0);
const _speedDisplayRange = (min: 0.0, max: 220.0);
const _coolantDisplayRange = (min: 40.0, max: 130.0);

/// Item 12 — "03 · PAINEL AO VIVO" do mockup: rotação em destaque,
/// velocidade e temperatura em gauges secundários, o resto em stat tiles.
/// Tudo reativo — vem direto do banco (Drift `.watch()`), o mesmo dado
/// que o agendador (item 8) está gravando neste instante.
class LiveDashboardScreen extends ConsumerWidget {
  const LiveDashboardScreen({
    super.key,
    required this.connection,
    this.sessionEnded = false,
    this.onSessionEnded,
  });

  final ConnectionEstablished connection;

  /// A sessão desta conexão já foi encerrada pelo botão do painel — sem
  /// isso, a tela sem sessão ativa diria "Descobrindo parâmetros…" para
  /// sempre, como se a coleta ainda fosse começar.
  final bool sessionEnded;

  /// Chamado depois que a sessão foi encerrada no banco — a casca do app
  /// usa para levar à lista de viagens, onde ela acabou de aparecer.
  final VoidCallback? onSessionEnded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeSession = ref.watch(activeSessionProvider);

    if (activeSession == null && sessionEnded) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(PulsoSpacing.s6),
          child: Text(
            'Sessão encerrada. A viagem está na aba Viagens, onde pode ser '
            'exportada.',
            style: PulsoTypography.body,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    if (activeSession == null) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: PulsoColors.accent),
            ),
            SizedBox(height: PulsoSpacing.s3),
            Text('Descobrindo parâmetros suportados…', style: PulsoTypography.body),
          ],
        ),
      );
    }

    final sessionId = activeSession.sessionId;
    final vehicleId = activeSession.vehicleId;

    final speedReading = ref.watch(
      latestReadingProvider((sessionId: sessionId, pidKey: 'vehicle_speed')),
    );
    final coolantReading = ref.watch(
      latestReadingProvider((sessionId: sessionId, pidKey: 'coolant_temp')),
    );
    final rpmReading = ref.watch(
      latestReadingProvider((sessionId: sessionId, pidKey: 'engine_rpm')),
    );
    final loadReading = ref.watch(
      latestReadingProvider((sessionId: sessionId, pidKey: 'engine_load')),
    );
    final throttleReading = ref.watch(
      latestReadingProvider((sessionId: sessionId, pidKey: 'throttle_position')),
    );
    final voltageReading = ref.watch(
      latestReadingProvider((sessionId: sessionId, pidKey: 'control_module_voltage')),
    );
    final consumptionReading = ref.watch(
      latestReadingProvider((sessionId: sessionId, pidKey: 'consumo_kml')),
    );

    final speed = speedReading.value?.valor ?? 0;
    final coolant = coolantReading.value?.valor ?? 90;
    // Contexto do rastreador da sessão, não reclassificado a partir das
    // leituras: com o agrupamento, a baseline de referência é a do grupo
    // em que o agendador está gravando agora — a mesma do Z-score. O
    // rastreador não é reativo, mas esta tela reconstrói a cada leitura
    // nova observada acima, e ele é atualizado antes de a leitura ser
    // gravada. `current`, não `classify`: exibição não entra na contagem
    // de decisões do rastreador, que é só de leituras gravadas.
    final contexto = activeSession.scheduler.contextTracker.current(DateTime.now());

    final rpmBaseline = ref.watch(
      baselineProvider((vehicleId: vehicleId, pidKey: 'engine_rpm', contexto: contexto)),
    );
    final coolantBaseline = ref.watch(
      baselineProvider((vehicleId: vehicleId, pidKey: 'coolant_temp', contexto: contexto)),
    );

    final anomalies = ref.watch(sessionAnomaliesProvider(sessionId)).value ?? const [];
    final rpmSeverity = _currentSeverityFor(anomalies, 'engine_rpm');
    final coolantSeverity = _currentSeverityFor(anomalies, 'coolant_temp');
    final activeAlert = anomalies.isEmpty ? null : anomalies.first;

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: PulsoSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: PulsoSpacing.s2),
          Row(
            children: [
              TextButton.icon(
                onPressed: () => _confirmAndEndSession(context, ref),
                icon: const Icon(Icons.stop_circle_outlined, color: PulsoColors.ink2),
                label: Text(
                  'ENCERRAR SESSÃO',
                  style: PulsoTypography.label.copyWith(color: PulsoColors.ink2),
                ),
              ),
              const Spacer(),
              IconButton(
                onPressed: () => _openDrivingMode(context),
                icon: const Icon(Icons.speed, color: PulsoColors.ink2),
                tooltip: 'Modo direção',
              ),
            ],
          ),
          if (activeAlert != null) ...[
            const SizedBox(height: PulsoSpacing.s2),
            _AlertBanner(anomaly: activeAlert),
          ],
          const SizedBox(height: PulsoSpacing.s6),
          Center(
            child: GestureDetector(
              onTap: () => _openParameterDetail(context, vehicleId, sessionId, 'engine_rpm'),
              child: ArcGauge(
                diameter: 212,
                value: rpmReading.value?.valor ?? _rpmDisplayRange.min,
                min: _rpmDisplayRange.min,
                max: _rpmDisplayRange.max,
                mean: _stableMean(rpmBaseline.value),
                severity: rpmSeverity,
                child: _GaugeCenter(
                  value: _fmt(rpmReading.value?.valor, decimals: 0),
                  unit: 'RPM',
                  caption: _meanCaption(rpmBaseline.value, contexto),
                ),
              ),
            ),
          ),
          const SizedBox(height: PulsoSpacing.s7),
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: () =>
                      _openParameterDetail(context, vehicleId, sessionId, 'vehicle_speed'),
                  child: ArcGauge(
                    diameter: 142,
                    value: speed,
                    min: _speedDisplayRange.min,
                    max: _speedDisplayRange.max,
                    child: _GaugeCenter(
                      value: _fmt(speedReading.value?.valor, decimals: 0),
                      unit: 'KM/H',
                      caption: 'VELOCIDADE',
                      labelFirst: true,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: GestureDetector(
                  onTap: () =>
                      _openParameterDetail(context, vehicleId, sessionId, 'coolant_temp'),
                  child: ArcGauge(
                    diameter: 142,
                    value: coolant,
                    min: _coolantDisplayRange.min,
                    max: _coolantDisplayRange.max,
                    mean: _stableMean(coolantBaseline.value),
                    severity: coolantSeverity,
                    child: _GaugeCenter(
                      value: _fmt(coolantReading.value?.valor, decimals: 0),
                      unit: '°C',
                      caption: _stableMean(coolantBaseline.value) != null
                          ? 'MÉD ${_stableMean(coolantBaseline.value)!.round()}'
                          : 'MOTOR',
                      labelFirst: true,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: PulsoSpacing.s7),
          Text('SECUNDÁRIOS', style: PulsoTypography.titleSection),
          const SizedBox(height: PulsoSpacing.s3),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: PulsoSpacing.s3,
            crossAxisSpacing: PulsoSpacing.s3,
            childAspectRatio: 1.6,
            children: [
              GestureDetector(
                onTap: () =>
                    _openParameterDetail(context, vehicleId, sessionId, 'engine_load'),
                child: StatTile(
                  label: 'Carga do motor',
                  value: _fmt(loadReading.value?.valor, decimals: 0),
                  unit: '%',
                ),
              ),
              GestureDetector(
                onTap: () =>
                    _openParameterDetail(context, vehicleId, sessionId, 'throttle_position'),
                child: StatTile(
                  label: 'Acelerador',
                  value: _fmt(throttleReading.value?.valor, decimals: 0),
                  unit: '%',
                ),
              ),
              GestureDetector(
                onTap: () => _openParameterDetail(
                    context, vehicleId, sessionId, 'control_module_voltage'),
                child: StatTile(
                  label: 'Bateria',
                  value: _fmt(voltageReading.value?.valor, decimals: 1),
                  unit: 'V',
                ),
              ),
              StatTile(
                label: 'Consumo',
                value: _fmt(consumptionReading.value?.valor, decimals: 1),
                unit: 'km/l',
              ),
            ],
          ),
          const SizedBox(height: PulsoSpacing.s6),
        ],
      ),
    );
  }

  /// Só mostra a média com amostragem mínima razoável — antes disso o
  /// número oscila demais pra significar algo (o Z-score em si só avalia
  /// a partir de 100 amostras, §12.4; a marca visual usa um piso menor,
  /// 30, só pra não ficar em branco o tempo todo enquanto calibra).
  double? _stableMean(domain.Baseline? baseline) {
    if (baseline == null || baseline.n < 30) return null;
    return baseline.media;
  }

  /// RF17: encerrar é o que leva a sessão para a lista de viagens e libera
  /// a exportação (RF20). Pede confirmação porque não tem volta — a
  /// sessão encerrada não pode ser retomada, e a coleta desta conexão para
  /// ali. Não depende do adaptador responder (ver
  /// `ActiveSessionController.stop`).
  Future<void> _confirmAndEndSession(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: PulsoColors.surface,
        title: const Text('Encerrar a sessão?', style: PulsoTypography.titleScreen),
        content: const Text(
          'A coleta para e a viagem vai para a lista de viagens, de onde pode '
          'ser exportada. Uma sessão encerrada não pode ser retomada.',
          style: PulsoTypography.body,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Encerrar'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await ref.read(activeSessionProvider.notifier).stop();
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('Não foi possível encerrar a sessão: $error')),
        );
      }
      return;
    }
    onSessionEnded?.call();
  }

  Future<void> _openDrivingMode(BuildContext context) async {
    await showDrivingModeDisclaimerIfNeeded(context);
    if (!context.mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const DrivingModeScreen()),
    );
  }

  String? _meanCaption(domain.Baseline? baseline, OperatingContext contexto) {
    final mean = _stableMean(baseline);
    if (mean == null) return 'Calibrando';
    final label = contexto.isGrupo
        ? contextGroupLabel(contexto.indiceGrupo!)
        : contexto.name.toUpperCase();
    return 'MÉD $label ${mean.round()}';
  }

  AnomalySeverity? _currentSeverityFor(
    List<Anomaly> anomalies,
    String pidKey, {
    DateTime Function()? now,
  }) {
    final clock = now ?? DateTime.now;
    final cutoff = clock().subtract(const Duration(seconds: 90));
    for (final anomaly in anomalies) {
      if (anomaly.pidKey != pidKey) continue;
      if (anomaly.tipo != AnomalyType.pontual) continue;
      if (anomaly.ts.isBefore(cutoff)) continue;
      return anomaly.severidade;
    }
    return null;
  }
}

void _openParameterDetail(
  BuildContext context,
  int vehicleId,
  int sessionId,
  String pidKey,
) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ParameterDetailScreen(
        vehicleId: vehicleId,
        sessionId: sessionId,
        pidKey: pidKey,
      ),
    ),
  );
}

String _fmt(double? value, {required int decimals}) {
  if (value == null) return '—';
  return value.toStringAsFixed(decimals);
}

class _GaugeCenter extends StatelessWidget {
  const _GaugeCenter({
    required this.value,
    required this.unit,
    this.caption,
    this.labelFirst = false,
  });

  final String value;
  final String unit;
  final String? caption;
  final bool labelFirst;

  @override
  Widget build(BuildContext context) {
    final valueStyle = labelFirst ? PulsoTypography.valueLg : PulsoTypography.displayGauge;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (labelFirst && caption != null)
          Text(caption!, style: PulsoTypography.micro, textAlign: TextAlign.center),
        Text(value, style: valueStyle),
        Text(unit, style: PulsoTypography.micro),
        if (!labelFirst && caption != null)
          Text(caption!, style: PulsoTypography.micro, textAlign: TextAlign.center),
      ],
    );
  }
}

class _AlertBanner extends StatelessWidget {
  const _AlertBanner({required this.anomaly});

  final Anomaly anomaly;

  @override
  Widget build(BuildContext context) {
    final color = severityColor(anomaly.severidade) ?? PulsoColors.ink;
    return Container(
      padding: const EdgeInsets.all(PulsoSpacing.s4),
      decoration: BoxDecoration(
        color: PulsoColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: color, size: 20),
          const SizedBox(width: PulsoSpacing.s3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${severityLabel(anomaly.severidade).toUpperCase()} · ${anomaly.pidKey}',
                  style: PulsoTypography.micro.copyWith(color: color),
                ),
                const SizedBox(height: PulsoSpacing.s1),
                Text(
                  '${anomaly.valor.toStringAsFixed(1)} onde o normal deste carro é '
                  '${anomaly.mediaEsperada.toStringAsFixed(1)} ±${anomaly.desvioPadrao.toStringAsFixed(1)}',
                  style: PulsoTypography.body,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
