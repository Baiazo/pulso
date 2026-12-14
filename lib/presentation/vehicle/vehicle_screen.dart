import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/obd/pids/pid_catalog.dart';
import '../../data/obd/pids/pid_decoder.dart' show findPidByKey;
import '../../data/obd/pids/pid_definition.dart';
import '../../domain/analysis/context_clustering.dart';
import '../../domain/analysis/context_model_service.dart';
import '../../domain/analysis/context_tracker.dart';
import '../../domain/entities/baseline.dart' as domain;
import '../../domain/entities/enums.dart';
import '../../domain/entities/session.dart';
import '../../domain/entities/vehicle.dart';
import '../providers/app_providers.dart';
import '../providers/context_strategy_providers.dart';
import '../providers/live_data_providers.dart';
import '../theme/colors.dart';
import '../theme/spacing.dart';
import '../theme/typography.dart';
import '../validation/validation_mode_screen.dart';
import '../widgets/calibration_bar.dart';
import '../widgets/context_label.dart';

const _monthAbbrev = [
  'jan', 'fev', 'mar', 'abr', 'mai', 'jun',
  'jul', 'ago', 'set', 'out', 'nov', 'dez',
];

String _formatShortDate(DateTime date) => '${date.day} ${_monthAbbrev[date.month - 1]}';

/// Intervalo do rodízio (§10) — `engine_rpm` é prioridade `alta`, então é
/// amostrado a cada ciclo sem exceção (`SamplingScheduler._duePidsForCycle`);
/// é essa taxa que converte "faltam N amostras" em tempo de condução.
const _samplingCycleInterval = Duration(milliseconds: 200);

String _fuelLabel(FuelType tipo) => switch (tipo) {
      FuelType.gasolinaComum => 'Gasolina comum',
      FuelType.gasolinaAditivada => 'Gasolina aditivada',
      FuelType.etanol => 'Etanol',
      FuelType.flex => 'Flex',
    };

/// "40 min" ou "2 h 10 min" — usado tanto no rótulo de calibração quanto,
/// futuramente, em qualquer outra estimativa de tempo restante (§10).
String _formatRemaining(Duration remaining) {
  final totalMinutes = (remaining.inMilliseconds / 60000).round();
  if (totalMinutes < 60) return '~$totalMinutes min';
  final hours = totalMinutes ~/ 60;
  final minutes = totalMinutes % 60;
  return '~$hours h $minutes min';
}

/// Percentual e amostras restantes de uma baseline rumo aos 100 usados
/// como "calibrado" (não há um `n` alvo formal no schema — §12.3 só
/// acumula Welford indefinidamente — 100 é a meta de exibição da tela).
({int percent, int remainingSamples}) _calibrationStats(domain.Baseline? baseline) {
  final n = baseline?.n ?? 0;
  final percent = n > 100 ? 100 : n;
  final remaining = 100 - n;
  return (percent: percent, remainingSamples: remaining < 0 ? 0 : remaining);
}

/// "09 · VEÍCULO" do mockup: dados somente-leitura do veículo (Fase 1 não
/// tem tela de edição — §19) e o progresso de calibração de baseline por
/// contexto (§12.3), pra o motorista entender por que o painel ainda não
/// mostra desvio em algum parâmetro.
class VehicleScreen extends ConsumerWidget {
  const VehicleScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vehicleAsync = ref.watch(defaultVehicleProvider);

    // Sem Scaffold/AppBar próprio — as outras abas (Painel, Viagens,
    // Falhas, Alertas) também não têm; o AppShell já dá o Scaffold e o
    // ConnectionChip fixo únicos pra todas, e o título entra como texto
    // normal no topo da lista (mesmo padrão de trips_list_screen.dart).
    return vehicleAsync.when(
      loading: () => const Center(
        child: CircularProgressIndicator(strokeWidth: 2, color: MovvaColors.accent),
      ),
      error: (error, stack) => Center(child: Text('$error', style: MovvaTypography.body)),
      data: (vehicle) {
        if (vehicle == null) return const _EmptyVehicle();
        return _VehicleBody(vehicle: vehicle);
      },
    );
  }
}

class _EmptyVehicle extends StatelessWidget {
  const _EmptyVehicle();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Text('Nenhum veículo configurado ainda.', style: MovvaTypography.titleScreen),
    );
  }
}

class _VehicleData {
  const _VehicleData({
    required this.sessions,
    required this.urbano,
    required this.rodovia,
    required this.paradoQuente,
    required this.groups,
  });

  final List<Session> sessions;
  final domain.Baseline? urbano;
  final domain.Baseline? rodovia;
  final domain.Baseline? paradoQuente;

  /// Com o agrupamento em operação, o modelo e a baseline de rotação de
  /// cada grupo, na ordem dos índices; `null` quando é a regra que decide.
  final ({ContextModel model, List<domain.Baseline?> baselines})? groups;
}

class _VehicleBody extends ConsumerWidget {
  const _VehicleBody({required this.vehicle});

  final Vehicle vehicle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final modelInUse = ref.watch(contextModelInUseProvider(vehicle.id!));
    if (modelInUse.isLoading && !modelInUse.hasValue) {
      return const Center(
        child: CircularProgressIndicator(strokeWidth: 2, color: MovvaColors.accent),
      );
    }
    return FutureBuilder<_VehicleData>(
      future: _loadVehicleData(ref, vehicle.id!, modelInUse.value),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(
            child: CircularProgressIndicator(strokeWidth: 2, color: MovvaColors.accent),
          );
        }
        return _VehicleContent(vehicle: vehicle, data: snapshot.data!);
      },
    );
  }

  Future<_VehicleData> _loadVehicleData(
    WidgetRef ref,
    int vehicleId,
    ContextModel? model,
  ) async {
    final sessionRepo = ref.read(sessionRepositoryProvider);
    final baselineRepo = ref.read(baselineRepositoryProvider);
    final groupBaselines = model == null
        ? null
        : await Future.wait([
            for (var i = 0; i < model.k; i++)
              baselineRepo.find(
                vehicleId: vehicleId,
                pidKey: 'engine_rpm',
                contexto: OperatingContext.grupo(versao: model.versao, indice: i),
              ),
          ]);
    final results = await Future.wait([
      sessionRepo.forVehicle(vehicleId),
      baselineRepo.find(
        vehicleId: vehicleId,
        pidKey: 'engine_rpm',
        contexto: OperatingContext.urbano,
      ),
      baselineRepo.find(
        vehicleId: vehicleId,
        pidKey: 'engine_rpm',
        contexto: OperatingContext.rodovia,
      ),
      // "Parado" usa o contexto quente (mesma escolha de
      // `parameter_detail_screen._ruleTabs`): é o que melhor
      // representa "carro ligado parado" pro motorista.
      baselineRepo.find(
        vehicleId: vehicleId,
        pidKey: 'engine_rpm',
        contexto: OperatingContext.paradoQuente,
      ),
    ]);
    return _VehicleData(
      sessions: results[0] as List<Session>,
      urbano: results[1] as domain.Baseline?,
      rodovia: results[2] as domain.Baseline?,
      paradoQuente: results[3] as domain.Baseline?,
      groups: model == null ? null : (model: model, baselines: groupBaselines!),
    );
  }
}

class _VehicleContent extends StatelessWidget {
  const _VehicleContent({required this.vehicle, required this.data});

  final Vehicle vehicle;
  final _VehicleData data;

  @override
  Widget build(BuildContext context) {
    // `forVehicle` ordena por `iniciadaEm` decrescente (ver
    // `LocalSessionRepository.forVehicle`) — o primeiro é o mais recente,
    // o último é o mais antigo.
    final mostRecentSession = data.sessions.isEmpty ? null : data.sessions.first;
    final earliestSession = data.sessions.isEmpty ? null : data.sessions.last;

    final supportedPids = [
      for (final def in pidCatalog)
        if (vehicle.pidsSuportados.contains(def.pid)) def,
    ];

    return ListView(
      padding: const EdgeInsets.all(MovvaSpacing.s4),
      children: [
        const Text('Veículo', style: MovvaTypography.titleScreen),
        const SizedBox(height: MovvaSpacing.s5),
        _InfoCard(
          vehicle: vehicle,
          protocolo: mostRecentSession?.protocolo,
        ),
        const SizedBox(height: MovvaSpacing.s6),
        Text('PARÂMETROS EXPOSTOS', style: MovvaTypography.titleSection),
        const SizedBox(height: MovvaSpacing.s1),
        Text(
          '${supportedPids.length} de ${pidCatalog.length}',
          style: MovvaTypography.micro,
        ),
        const SizedBox(height: MovvaSpacing.s3),
        for (final def in supportedPids) _PidRow(def: def),
        const SizedBox(height: MovvaSpacing.s7),
        Text('PERFIL', style: MovvaTypography.titleSection),
        const SizedBox(height: MovvaSpacing.s4),
        // Com o agrupamento em operação, os perfis são os grupos: as
        // baselines da regra só recebem as leituras que o modelo não
        // reconhece, e o progresso delas deixaria de dizer quando o
        // detector passa a avaliar.
        if (data.groups case (:final model, :final baselines))
          for (var i = 0; i < model.k; i++) ...[
            if (i > 0) const SizedBox(height: MovvaSpacing.s5),
            _GroupBar(model: model, indice: i, baseline: baselines[i]),
          ]
        else ...[
          _UrbanoBar(baseline: data.urbano),
          const SizedBox(height: MovvaSpacing.s5),
          _RodoviaBar(baseline: data.rodovia),
          const SizedBox(height: MovvaSpacing.s5),
          _ParadoBar(baseline: data.paradoQuente, earliestSession: earliestSession),
        ],
        const SizedBox(height: MovvaSpacing.s7),
        _ContextStrategySection(
          vehicleId: vehicle.id!,
          // Lista vazia é "ainda não se sabe" — veículo que nunca conectou,
          // ou descoberta que falhou (`startFor` grava o que conseguiu) —,
          // não "o veículo não informa nada".
          supportedPidKeys: vehicle.pidsSuportados.isEmpty
              ? null
              : {for (final def in supportedPids) def.key},
        ),
        const SizedBox(height: MovvaSpacing.s7),
        SizedBox(
          height: 52,
          child: OutlinedButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ValidationModeScreen()),
            ),
            child: const Text('Modo de validação'),
          ),
        ),
        const SizedBox(height: MovvaSpacing.s6),
      ],
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.vehicle, required this.protocolo});

  final Vehicle vehicle;
  final String? protocolo;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(MovvaSpacing.s4),
      decoration: BoxDecoration(
        color: MovvaColors.surface,
        borderRadius: BorderRadius.circular(MovvaRadius.card),
        border: Border.all(color: MovvaColors.hairline),
      ),
      child: Column(
        children: [
          _InfoRow(label: 'Modelo', value: Text(vehicle.modelo, style: _valueStyle)),
          const _InfoDivider(),
          _InfoRow(label: 'VIN', value: Text(vehicle.vin, style: MovvaTypography.monoCode)),
          const _InfoDivider(),
          _InfoRow(
            label: 'Combustível em uso',
            value: Text(_fuelLabel(vehicle.tipoCombustivel), style: _valueStyle),
          ),
          const _InfoDivider(),
          _InfoRow(
            label: 'Protocolo',
            value: Text(protocolo ?? '—', style: MovvaTypography.monoCode),
          ),
        ],
      ),
    );
  }

  static final _valueStyle =
      MovvaTypography.body.copyWith(color: MovvaColors.ink, fontWeight: FontWeight.w600);
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(label, style: MovvaTypography.label),
        value,
      ],
    );
  }
}

class _InfoDivider extends StatelessWidget {
  const _InfoDivider();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: MovvaSpacing.s3),
      child: SizedBox(height: 1, child: ColoredBox(color: MovvaColors.hairline)),
    );
  }
}

String _pidHex(PidDefinition def) => def.pid.toRadixString(16).toUpperCase().padLeft(2, '0');

class _PidRow extends StatelessWidget {
  const _PidRow({required this.def});

  final PidDefinition def;

  @override
  Widget build(BuildContext context) {
    final hex = _pidHex(def);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: MovvaSpacing.s3),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: MovvaColors.hairline)),
      ),
      child: Row(
        children: [
          SizedBox(width: 40, child: Text(hex, style: MovvaTypography.monoCode)),
          const SizedBox(width: MovvaSpacing.s3),
          Expanded(child: Text(def.label, style: MovvaTypography.body)),
        ],
      ),
    );
  }
}

class _UrbanoBar extends StatelessWidget {
  const _UrbanoBar({required this.baseline});

  final domain.Baseline? baseline;

  @override
  Widget build(BuildContext context) {
    final stats = _calibrationStats(baseline);
    final remaining = Duration(milliseconds: stats.remainingSamples * _samplingCycleInterval.inMilliseconds);
    return CalibrationBar(
      label: 'Perfil urbano',
      percent: stats.percent,
      caption: 'FALTAM ${_formatRemaining(remaining)} DE CONDUÇÃO'.toUpperCase(),
    );
  }
}

class _RodoviaBar extends StatelessWidget {
  const _RodoviaBar({required this.baseline});

  final domain.Baseline? baseline;

  @override
  Widget build(BuildContext context) {
    final stats = _calibrationStats(baseline);
    final remaining = Duration(milliseconds: stats.remainingSamples * _samplingCycleInterval.inMilliseconds);
    return CalibrationBar(
      label: 'Perfil rodovia',
      percent: stats.percent,
      caption: 'FALTAM ${_formatRemaining(remaining)} ACIMA DE 80 KM/H'.toUpperCase(),
    );
  }
}

class _ParadoBar extends StatelessWidget {
  const _ParadoBar({required this.baseline, required this.earliestSession});

  final domain.Baseline? baseline;
  final Session? earliestSession;

  @override
  Widget build(BuildContext context) {
    final stats = _calibrationStats(baseline);
    final n = baseline?.n ?? 0;

    if (n < 100) {
      final remaining = Duration(milliseconds: stats.remainingSamples * _samplingCycleInterval.inMilliseconds);
      return CalibrationBar(
        label: 'Perfil parado',
        percent: stats.percent,
        caption: 'FALTAM ${_formatRemaining(remaining)} PARADO COM O MOTOR LIGADO'.toUpperCase(),
      );
    }

    final since = earliestSession != null ? ' · DESDE ${_formatShortDate(earliestSession!.iniciadaEm)}' : '';
    return CalibrationBar(
      label: 'Perfil parado',
      percent: stats.percent,
      caption: '$n AMOSTRAS$since'.toUpperCase(),
    );
  }
}

/// Barra de calibração de um grupo do agrupamento, com a mesma meta de 100
/// amostras das barras da regra. O grupo não tem nome, então a legenda diz
/// onde ele fica (`describeContextGroup`: velocidade, rotação e fase de
/// aquecimento do centróide).
class _GroupBar extends StatelessWidget {
  const _GroupBar({required this.model, required this.indice, required this.baseline});

  final ContextModel model;
  final int indice;
  final domain.Baseline? baseline;

  @override
  Widget build(BuildContext context) {
    final stats = _calibrationStats(baseline);
    final remaining = Duration(milliseconds: stats.remainingSamples * _samplingCycleInterval.inMilliseconds);
    final progress = stats.remainingSamples > 0
        ? 'FALTAM ${_formatRemaining(remaining)} NESTE REGIME'
        : '${baseline?.n ?? 0} AMOSTRAS';
    return CalibrationBar(
      label: 'Perfil ${contextGroupLabel(indice).toLowerCase()}',
      percent: stats.percent,
      caption: '${describeContextGroup(model, indice)} · $progress'.toUpperCase(),
    );
  }
}

String _strategyTitle(ContextStrategy strategy) => switch (strategy) {
      ContextStrategy.regra => 'Regra fixa',
      ContextStrategy.agrupamento => 'Agrupamento',
      ContextStrategy.agrupamentoComEct => 'Agrupamento com temperatura',
    };

String _strategyDescription(ContextStrategy strategy) => switch (strategy) {
      ContextStrategy.regra => 'Parado, urbano ou rodovia por limites fixos de velocidade e '
          'temperatura do motor.',
      ContextStrategy.agrupamento => 'Grupos aprendidos com o uso deste veículo: velocidade, '
          'rotação, carga e tempo desde a partida.',
      ContextStrategy.agrupamentoComEct => 'O agrupamento acima, mais a temperatura do motor.',
    };

/// Escolha do classificador de contexto (§12.2 × agrupamento). Fica na
/// tela do veículo porque o app não tem tela de configurações e porque é
/// aqui que o efeito aparece: as barras de perfil acima trocam os
/// contextos da regra pelos grupos quando o modelo entra em operação — e
/// o modelo é por veículo.
class _ContextStrategySection extends ConsumerWidget {
  const _ContextStrategySection({required this.vehicleId, required this.supportedPidKeys});

  final int vehicleId;

  /// Chaves dos PIDs que o veículo informa (RF03), ou `null` enquanto não
  /// se sabe.
  final Set<String>? supportedPidKeys;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(contextStrategyProvider).value;
    final stored = ref.watch(storedContextModelProvider(vehicleId)).value;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('CONTEXTO OPERACIONAL', style: MovvaTypography.titleSection),
        const SizedBox(height: MovvaSpacing.s3),
        for (final strategy in ContextStrategy.values) ...[
          _StrategyOption(
            strategy: strategy,
            selected: strategy == selected,
            onTap: () => ref.read(contextStrategyProvider.notifier).select(strategy),
          ),
          const SizedBox(height: MovvaSpacing.s2),
        ],
        const SizedBox(height: MovvaSpacing.s1),
        Text(
          'A regra fixa continua disponível para comparação. O agrupamento só '
          'entra em operação depois de $sessoesParaTreino sessões encerradas '
          'com ele escolhido — as gravadas na regra não servem de treino — e, '
          'até lá, quem decide é a regra. A troca vale a partir da próxima sessão.',
          style: MovvaTypography.body,
        ),
        if (selected != null && selected.clusterFeatures != null) ...[
          const SizedBox(height: MovvaSpacing.s2),
          Text(_trainingStatus(selected, stored), style: MovvaTypography.micro),
        ],
      ],
    );
  }

  /// Estado do agrupamento escolhido para este veículo.
  ///
  /// A falta de variável vem antes do modelo salvo: sem ela, o rastreador
  /// nunca monta o ponto do agrupamento e toda leitura cai na regra
  /// (`MissingFeatureFallback`), com ou sem modelo — e o treino nem é
  /// tentado (`ContextModelService.afterSession`).
  ///
  /// Sem modelo, o texto diz o que o treino exige, sem contagem: só conta
  /// sessão que rendeu ponto de treino — em geral, a gravada com o
  /// agrupamento escolhido —, e saber quais renderam exigiria percorrer as
  /// leituras do histórico, o que a tela não faz. Também não promete o
  /// treino para uma sessão específica: com sessões suficientes, ele ainda
  /// pode não achar grupos viáveis e ficar para a sessão seguinte.
  String _trainingStatus(ContextStrategy selected, ContextModel? stored) {
    final pids = supportedPidKeys;
    final ausentes = pids == null ? const <String>[] : selected.variaveisAusentes(pids);
    if (ausentes.isNotEmpty) {
      final faltam = [
        for (final key in ausentes)
          if (findPidByKey(key) case final def?)
            'PID ${_pidHex(def)} (${def.label})'
          else
            key,
      ];
      return 'REGRA EM USO · INDISPONÍVEL NESTE VEÍCULO, SEM ${faltam.join(' E ')}'
          .toUpperCase();
    }
    if (stored != null) return 'EM OPERAÇÃO · ${stored.k} GRUPOS';
    return 'REGRA EM USO · O TREINO PRECISA DE $sessoesParaTreino SESSÕES '
        'ENCERRADAS COM O AGRUPAMENTO ESCOLHIDO';
  }
}

class _StrategyOption extends StatelessWidget {
  const _StrategyOption({required this.strategy, required this.selected, required this.onTap});

  final ContextStrategy strategy;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(MovvaSpacing.s3),
          decoration: BoxDecoration(
            color: selected ? MovvaColors.surfaceRaised : MovvaColors.surface,
            borderRadius: BorderRadius.circular(MovvaRadius.button),
            border: Border.all(color: selected ? MovvaColors.accent : MovvaColors.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _strategyTitle(strategy),
                      style: MovvaTypography.label.copyWith(
                        color: selected ? MovvaColors.ink : MovvaColors.ink2,
                      ),
                    ),
                  ),
                  // Variante declarada antes de qualquer resultado
                  // (`clusterFeaturesComEct`): existe para medir o efeito
                  // da variável térmica, não para substituir a principal.
                  if (strategy == ContextStrategy.agrupamentoComEct)
                    Text(
                      'EXPERIMENTAL',
                      style: MovvaTypography.micro.copyWith(color: MovvaColors.attentionInk),
                    ),
                ],
              ),
              const SizedBox(height: MovvaSpacing.s1),
              Text(_strategyDescription(strategy), style: MovvaTypography.micro),
            ],
          ),
        ),
      ),
    );
  }
}
