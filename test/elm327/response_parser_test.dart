import 'package:flutter_test/flutter_test.dart';
import 'package:pulso/core/errors.dart';
import 'package:pulso/data/obd/elm327/response_parser.dart';

void main() {
  group('parseResponse — dado (Modo 01–0A)', () {
    test('linha simples, sem eco, sem cabeçalho (§7.3)', () {
      final frame = parseResponse('410C1AF8\r\r>', isAtCommand: false);
      expect(frame, isA<DataFrame>());
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('remove o eco do comando quando o eco está ligado', () {
      final frame = parseResponse(
        '010C\r410C1AF8\r\r>',
        isAtCommand: false,
        echoedCommand: '010C',
      );
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('ainda aceita cabeçalho seguido de dado sem byte PCI', () {
      final frame = parseResponse(
        '7E8 410C1AF8\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('espaços entre bytes (ATS1) não atrapalham o parsing', () {
      final frame = parseResponse('41 0C 1A F8\r\r>', isAtCommand: false);
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('multi-frame ISO-TP reagrupa o VIN do exemplo do §7.3', () {
      final raw = '014\r0:490201314434\r1:47503030523535\r2:42313233343536\r\r>';
      final frame = parseResponse(raw, isAtCommand: false);
      expect(frame, isA<DataFrame>());
      final bytes = (frame as DataFrame).bytes;
      expect(bytes.length, 20);
      final vin = String.fromCharCodes(bytes.sublist(3));
      expect(vin.length, 17);
    });
  });

  group('parseResponse — cabeçalho CAN real (ATH1, modo de validação RF22)', () {
    // Formato do adaptador real: cabeçalho, byte PCI do ISO-TP e o quadro
    // de 8 bytes com preenchimento (datasheet do ELM327, exemplo
    // `7E8 06 41 00 BE 3F B8 13 00`). Com ATS0 vem tudo colado.
    test('ATS0: cabeçalho colado no PCI, com preenchimento', () {
      final frame = parseResponse(
        '7E804410C1AF8000000\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('ATS1: cabeçalho, PCI e bytes separados por espaço', () {
      final frame = parseResponse(
        '7E8 06 41 00 BE 3F B8 13 00\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x41, 0x00, 0xBE, 0x3F, 0xB8, 0x13]);
    });

    test('quadro sem preenchimento (DLC curto), como numa captura de Volvo', () {
      final frame = parseResponse(
        '7E803410551\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x41, 0x05, 0x51]);
    });

    test('cabeçalho de 29 bits (18DAF110)', () {
      final frame = parseResponse(
        '18DAF11004410C1AF8000000\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('motor e câmbio respondendo ao Modo 01: fica a primeira central', () {
      final frame = parseResponse(
        '7E804410C1AF8000000\r7E904410C1B00000000\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('multi-frame pelos PCIs (10 LL / 21 / 22) reagrupa o VIN', () {
      const raw = '7E8 10 14 49 02 01 31 44 34\r'
          '7E8 21 47 50 30 30 52 35 35\r'
          '7E8 22 42 31 32 33 34 35 36\r\r>';
      final frame = parseResponse(raw, isAtCommand: false, headersEnabled: true);
      final bytes = (frame as DataFrame).bytes;
      expect(bytes.length, 0x14);
      expect(String.fromCharCodes(bytes.sublist(3)), '1D4GP00R55B123456');
    });

    test('multi-frame incompleto vira erro de parsing, não dado truncado', () {
      const raw = '7E8 10 14 49 02 01 31 44 34\r7E8 21 47 50 30 30 52 35 35\r\r>';
      final frame = parseResponse(raw, isAtCommand: false, headersEnabled: true);
      expect(frame, isA<ErrorFrame>());
      expect((frame as ErrorFrame).error, isA<ParseError>());
    });

    test('DTCs de duas centrais viram uma lista só, sem DTC fantasma', () {
      // motor sem DTC (43 00); câmbio com P0133 (43 01 01 33)
      final frame = parseResponse(
        '7E80243000000000000\r7E90443010133000000\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x43, 0x01, 0x33]);
    });

    test('central que recusa (7F) não esconde a que respondeu', () {
      final frame = parseResponse(
        '7E9037F0311000000\r7E80443010420000000\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x43, 0x01, 0x04, 0x20]);
    });

    test('"response pending" (7F xx 78) antes da resposta é descartado', () {
      final frame = parseResponse(
        '7E8037F037800000000\r7E80443010420000000\r\r>',
        isAtCommand: false,
        headersEnabled: true,
      );
      expect((frame as DataFrame).bytes, [0x43, 0x01, 0x04, 0x20]);
    });

    test('NUL que o adaptador insere é descartado', () {
      final frame = parseResponse('41\u00000C1AF8\r\r\u0000>', isAtCommand: false);
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });

    test('NO DATA com ATH1 continua NoDataError', () {
      final frame = parseResponse('NO DATA\r\r>', isAtCommand: false, headersEnabled: true);
      expect((frame as ErrorFrame).error, isA<NoDataError>());
    });
  });

  group('parseResponse — duas centrais sem cabeçalho (ATH0, o modo normal)', () {
    test('Modo 03: motor e câmbio sem DTC não viram C0300', () {
      final frame = parseResponse('4300\r4300\r\r>', isAtCommand: false);
      expect((frame as DataFrame).bytes, [0x43]);
    });

    test('Modo 03: P0420 do motor sem DTC fantasma do câmbio, nas duas ordens', () {
      for (final raw in ['43010420\r4300\r\r>', '4300\r43010420\r\r>']) {
        final frame = parseResponse(raw, isAtCommand: false);
        expect((frame as DataFrame).bytes, [0x43, 0x04, 0x20], reason: raw);
      }
    });

    test('Modo 03: multi-frame do motor mais a resposta curta do câmbio', () {
      // motor com 3 DTCs (P0133, P0420, P0300) em multi-frame; câmbio 43 00
      const raw = '008\r0:43030133042003\r1:00\r4300\r\r>';
      final frame = parseResponse(raw, isAtCommand: false);
      expect((frame as DataFrame).bytes, [0x43, 0x01, 0x33, 0x04, 0x20, 0x03, 0x00]);
    });

    test('Modo 01: mapas de PIDs suportados das duas centrais se somam', () {
      final frame = parseResponse('4100BE1FA813\r410000101001\r\r>', isAtCommand: false);
      expect((frame as DataFrame).bytes, [0x41, 0x00, 0xBE, 0x1F, 0xB8, 0x13]);
    });

    test('Modo 01: rotação de duas centrais fica com a primeira', () {
      final frame = parseResponse('410C1AF8\r410C1B00\r\r>', isAtCommand: false);
      expect((frame as DataFrame).bytes, [0x41, 0x0C, 0x1A, 0xF8]);
    });
  });

  group('parseResponse — texto (comando AT)', () {
    test('resposta de ATZ não é tratada como hexadecimal', () {
      final frame = parseResponse('ELM327 v1.5\r\r>', isAtCommand: true);
      expect(frame, isA<TextFrame>());
      expect((frame as TextFrame).text, 'ELM327 v1.5');
    });

    test('OK', () {
      final frame = parseResponse(
        'ATE0\rOK\r\r>',
        isAtCommand: true,
        echoedCommand: 'ATE0',
      );
      expect((frame as TextFrame).text, 'OK');
    });
  });

  group('parseResponse — erros do §7.4', () {
    for (final token in [
      'NO DATA',
      'UNABLE TO CONNECT',
      'BUS INIT: ERROR',
      'BUS BUSY',
      'CAN ERROR',
      'DATA ERROR',
      'STOPPED',
      'BUFFER FULL',
      'ERROR',
      '?',
    ]) {
      test('"$token" é reconhecido como erro', () {
        final frame = parseResponse('$token\r\r>', isAtCommand: false);
        expect(frame, isA<ErrorFrame>());
        final error = (frame as ErrorFrame).error;
        if (token == 'NO DATA') {
          expect(error, isA<NoDataError>());
        } else {
          expect(error, isA<AdapterError>());
        }
      });
    }

    test('SEARCHING... é transitório, não erro nem dado', () {
      final frame = parseResponse('SEARCHING...\r\r>', isAtCommand: false);
      expect(frame, isA<SearchingFrame>());
    });

    test('lixo/truncado vira ParseError, não exceção', () {
      final frame = parseResponse('41G@1AF\r\r>', isAtCommand: false);
      expect(frame, isA<ErrorFrame>());
      expect((frame as ErrorFrame).error, isA<ParseError>());
    });

    test('multi-frame com menos bytes do que o comprimento declarado vira '
        'ParseError', () {
      final frame = parseResponse('014\r0:490201314434\r\r>', isAtCommand: false);
      expect(frame, isA<ErrorFrame>());
    });
  });

  group('hasCompletePrompt', () {
    test('falso enquanto o prompt não chegou', () {
      expect(hasCompletePrompt('410C1AF8'), isFalse);
    });

    test('verdadeiro quando o prompt está no buffer', () {
      expect(hasCompletePrompt('410C1AF8\r\r>'), isTrue);
    });
  });
}
