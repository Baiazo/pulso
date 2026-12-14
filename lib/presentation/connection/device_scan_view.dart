import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/obd/transport/device_scanner.dart';
import '../theme/colors.dart';
import '../theme/spacing.dart';
import '../theme/typography.dart';
import 'connection_controller.dart';

/// Tela "02 · CONEXÃO — BUSCA" do mockup. Lista só o que parece adaptador
/// OBD pelo nome: a varredura do Bluetooth devolve tudo por perto (fones,
/// TVs, aparelhos sem nome que só têm o endereço MAC), e no meio disso o
/// adaptador some. O resto fica atrás de "Mostrar outros", para o caso de
/// um adaptador com nome que a heurística não conhece.
class DeviceScanView extends ConsumerStatefulWidget {
  const DeviceScanView({super.key, required this.devices, this.finished = false});

  final List<DiscoveredDevice> devices;

  /// A descoberta terminou: o indicador para e a lista vazia vira aviso.
  final bool finished;

  @override
  ConsumerState<DeviceScanView> createState() => _DeviceScanViewState();
}

class _DeviceScanViewState extends ConsumerState<DeviceScanView> {
  bool _showOthers = false;

  @override
  Widget build(BuildContext context) {
    final controller = ref.read(connectionControllerProvider.notifier);
    final obd = widget.devices.where((d) => d.looksLikeObd).toList();
    final others = widget.devices.where((d) => !d.looksLikeObd).toList();
    final shown = [...obd, if (_showOthers) ...others];

    // Dois clones com o mesmo nome genérico (`OBDII`) ficariam idênticos:
    // só nesse caso o card ganha o fim do endereço para diferenciar.
    final nameCount = <String, int>{};
    for (final d in shown) {
      nameCount.update(d.name, (n) => n + 1, ifAbsent: () => 1);
    }

    // Tudo numa lista só, que rola: com o celular deitado no suporte do
    // carro, itens fixos em volta de uma lista expandida a deixariam com
    // altura zero.
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(MovvaSpacing.s4),
        children: [
          Row(
            children: [
              IconButton(
                onPressed: controller.reset,
                icon: const Icon(Icons.arrow_back, color: MovvaColors.ink),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              ),
              const SizedBox(width: MovvaSpacing.s2),
              const Text('Conectar', style: MovvaTypography.titleScreen),
            ],
          ),
          const SizedBox(height: MovvaSpacing.s2),
          Row(
            children: [
              if (!widget.finished) ...[
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: MovvaColors.accent),
                ),
                const SizedBox(width: MovvaSpacing.s2),
              ],
              Text(
                widget.finished ? 'Busca terminada' : 'Procurando adaptador',
                style: MovvaTypography.body,
              ),
            ],
          ),
          const SizedBox(height: MovvaSpacing.s6),
          if (shown.isNotEmpty) ...[
            Text('ENCONTRADOS', style: MovvaTypography.titleSection),
            const SizedBox(height: MovvaSpacing.s3),
            for (final device in shown) ...[
              _DeviceTile(
                device: device,
                showAddress: (nameCount[device.name] ?? 0) > 1,
                onTap: () => controller.connectToDevice(device),
              ),
              const SizedBox(height: MovvaSpacing.s2),
            ],
          ] else if (widget.finished)
            Padding(
              padding: const EdgeInsets.only(bottom: MovvaSpacing.s3),
              child: Text(
                'Nenhum adaptador OBD encontrado.',
                style: MovvaTypography.body.copyWith(color: MovvaColors.ink),
              ),
            ),
          if (others.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _showOthers = !_showOthers),
                child: Text(
                  _showOthers
                      ? 'Esconder os outros dispositivos'
                      : 'Mostrar outros ${others.length} dispositivos (não parecem OBD)',
                ),
              ),
            ),
          const SizedBox(height: MovvaSpacing.s3),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(MovvaSpacing.s4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Não aparece nenhum?', style: MovvaTypography.label.copyWith(color: MovvaColors.ink)),
                  const SizedBox(height: MovvaSpacing.s2),
                  Text(
                    'O adaptador só liga quando a ignição está na posição II. '
                    'Confira também se ele está firme na porta, embaixo do volante. '
                    'Se ainda assim não aparecer, pareie o adaptador nas configurações '
                    'de Bluetooth do Android (a senha costuma ser 1234 ou 0000) e '
                    'procure de novo: antes de parear, muitos aparecem sem nome.',
                    style: MovvaTypography.body,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: MovvaSpacing.s3),
          OutlinedButton(
            onPressed: controller.startScan,
            child: const Text('PROCURAR DE NOVO'),
          ),
        ],
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.device, required this.onTap, this.showAddress = false});

  final DiscoveredDevice device;
  final VoidCallback onTap;

  /// Mostra o fim do endereço — só quando outro card tem o mesmo nome.
  final bool showAddress;

  @override
  Widget build(BuildContext context) {
    final address = device.address;
    final suffix = address.length > 5 ? '…${address.substring(address.length - 5)}' : address;
    final status = device.paired ? 'pareado' : 'não pareado';
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(MovvaSpacing.s4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(device.name, style: MovvaTypography.label.copyWith(color: MovvaColors.ink)),
                    const SizedBox(height: MovvaSpacing.s1),
                    // O endereço MAC só aparece para o que não parece OBD,
                    // onde ele é a única pista do que é o aparelho.
                    Text(
                      device.looksLikeObd
                          ? (showAddress ? '$status · $suffix' : status)
                          : device.name == device.address
                              ? 'sem nome · não parece OBD'
                              : '$address · não parece OBD',
                      style: MovvaTypography.micro,
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: MovvaColors.inkMeta),
            ],
          ),
        ),
      ),
    );
  }
}
