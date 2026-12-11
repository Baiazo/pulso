import 'package:flutter_bluetooth_serial_plus/flutter_bluetooth_serial_plus.dart';

import 'device_scanner.dart';

/// Pedaços de nome dos adaptadores OBD-II Bluetooth comuns: os genéricos
/// (`OBDII`, `OBD2`, `ELM327`) e as marcas que não põem "OBD" no nome
/// (`IOS-Vlink`/`Android-Vlink` do Vgate iCar, `KONNWEI`, `Viecar`...).
const _obdNameHints = [
  'OBD',
  'ELM',
  'VLINK',
  'V-LINK',
  'VGATE',
  'ICAR',
  'KONNWEI',
  'VIECAR',
  'VEEPEAK',
  'CARISTA',
  'LELINK',
  'BAFX',
  'FIXD',
];

/// Varredura real (item 9, RF01) — pareados primeiro (aparecem na hora,
/// sem esperar descoberta), depois descoberta ao vivo pra pegar
/// adaptadores ainda não pareados (mockup "02 · CONEXÃO — BUSCA" mostra os
/// dois tipos juntos, distinguidos só pelo selo "· pareado").
class BluetoothClassicDeviceScanner implements DeviceScanner {
  @override
  Stream<List<DiscoveredDevice>> scan() async* {
    final bonded = await FlutterBluetoothSerial.instance.getBondedDevices();
    var devices = [for (final d in bonded) _toDiscovered(d)];
    yield devices;

    try {
      await for (final result in FlutterBluetoothSerial.instance.startDiscovery()) {
        // Atualiza no lugar: o Android reporta o mesmo aparelho várias
        // vezes, e mandar para o fim fazia a lista pular sob o dedo.
        final found = _toDiscovered(result.device);
        final i = devices.indexWhere((d) => d.id == found.id);
        devices = i >= 0 ? ([...devices]..[i] = found) : [...devices, found];
        yield devices;
      }
    } finally {
      // Sem isso a varredura do rádio continua ligada em segundo plano
      // (gasta bateria) mesmo depois que ninguém mais está ouvindo este
      // stream — acontece, por exemplo, quando o usuário sai da tela de
      // busca antes da descoberta terminar sozinha.
      await FlutterBluetoothSerial.instance.cancelDiscovery();
    }
  }

  @override
  Future<void> stopScan() => FlutterBluetoothSerial.instance.cancelDiscovery();

  DiscoveredDevice _toDiscovered(BluetoothDevice device) {
    final advertised = device.name?.trim() ?? '';
    // Sem nome, a varredura só tem o endereço MAC: não dá para saber o
    // que é, então não parece OBD.
    final name = advertised.isEmpty ? device.address : advertised;
    return DiscoveredDevice(
      id: device.address,
      name: name,
      address: device.address,
      paired: device.isBonded,
      looksLikeObd: advertised.isNotEmpty && _looksLikeObd(advertised),
    );
  }

  bool _looksLikeObd(String name) {
    final upper = name.toUpperCase();
    return _obdNameHints.any(upper.contains);
  }
}
