import 'package:flutter_test/flutter_test.dart';
import 'package:movva/data/obd/dtc/dtc_decoder.dart';
import 'package:movva/data/obd/elm327/elm327_client.dart';
import 'package:movva/data/obd/elm327/elm327_commands.dart';
import 'package:movva/data/obd/pids/pid_decoder.dart';
import 'package:movva/data/obd/pids/supported_pids.dart';
import 'package:movva/data/obd/transport/mock_transport.dart';

/// O caso do V40 2019 real: motor (7E8) e câmbio (7E9) respondem juntos à
/// consulta funcional de rotação, velocidade, acelerador e PIDs
/// suportados. Era o que fazia o app conectar e o painel ficar sem
/// leitura: as duas respostas eram concatenadas num quadro que nenhuma
/// decodificação reconhecia.
void main() {
  for (final tcmFirst in [false, true]) {
    for (final headers in [false, true]) {
      final label = '${tcmFirst ? 'câmbio' : 'motor'} responde primeiro, '
          '${headers ? 'com' : 'sem'} ATH1';

      group('duas centrais — $label', () {
        Future<Elm327Client> ready() async {
          final transport = MockTransport(
            minLatencyMs: 1,
            maxLatencyMs: 3,
            secondEcuResponds: true,
            secondEcuFirst: tcmFirst,
          );
          await transport.connect();
          final client = Elm327Client(transport);
          expect((await client.handshake()).isOk, isTrue);
          if (headers) await client.setHeadersEnabled(true);
          return client;
        }

        test('PIDs suportados somam as duas centrais', () async {
          final client = await ready();
          final supported = (await discoverSupportedPids(client)).valueOrNull;
          expect(supported, isNotNull);
          // do motor (arrefecimento, MAF...) e do câmbio
          expect(supported, containsAll([0x05, 0x0C, 0x0D, 0x10, 0x11]));
        });

        test('rotação, velocidade, acelerador e arrefecimento decodificam', () async {
          final client = await ready();
          for (final key in ['engine_rpm', 'vehicle_speed', 'throttle_position', 'coolant_temp']) {
            final result = await client.readPid(findPidByKey(key)!);
            expect(result.isOk, isTrue, reason: '$key: ${result.when(ok: (_) => '', err: (e) => '$e')}');
          }
        });

        test('DTCs: só o do motor, sem DTC fantasma do câmbio', () async {
          final transport = MockTransport(
            minLatencyMs: 1,
            maxLatencyMs: 3,
            secondEcuResponds: true,
            secondEcuFirst: tcmFirst,
          );
          await transport.connect();
          final client = Elm327Client(transport);
          await client.handshake();
          if (headers) await client.setHeadersEnabled(true);

          expect((await client.readDtcs(ObdServiceModes.storedDtcs)).valueOrNull, isEmpty);
          transport.injectDtc(decodeDtc(0x04, 0x20)); // P0420
          final codes = (await client.readDtcs(ObdServiceModes.storedDtcs)).valueOrNull;
          expect(codes?.map((c) => c.code), ['P0420']);
        });
      });
    }
  }
}
