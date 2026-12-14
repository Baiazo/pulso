import 'package:flutter_test/flutter_test.dart';
import 'package:movva/domain/analysis/zscore_detector.dart' show debounceKey;
import 'package:movva/domain/entities/enums.dart';

/// `OperatingContext` deixou de ser enum para acomodar os grupos do
/// agrupamento (`g<versão>_<índice>`). O que não pode mudar com isso: a
/// string gravada no banco/JSON dos quatro contextos da regra (§2.1,
/// regra 4) e o `.name` que compõe a chave do debounce.
void main() {
  group('OperatingContext — serialização', () {
    test('fromJsonValue ida e volta para os quatro contextos da regra', () {
      const esperado = {
        'parado_frio': OperatingContext.paradoFrio,
        'parado_quente': OperatingContext.paradoQuente,
        'urbano': OperatingContext.urbano,
        'rodovia': OperatingContext.rodovia,
      };
      for (final MapEntry(key: json, value: ctx) in esperado.entries) {
        expect(ctx.jsonValue, json);
        expect(OperatingContextJson.fromJsonValue(json), ctx);
        expect(OperatingContextJson.fromJsonValue(ctx.jsonValue), ctx);
        expect(ctx.isGrupo, isFalse);
        expect(ctx.versaoGrupo, isNull);
        expect(ctx.indiceGrupo, isNull);
      }
      expect(OperatingContext.regra, esperado.values.toList(),
          reason: 'ordem do antigo enum');
    });

    test("fromJsonValue ida e volta para um grupo ('g1_3')", () {
      final g = OperatingContextJson.fromJsonValue('g1_3');
      expect(g.jsonValue, 'g1_3');
      expect(g.isGrupo, isTrue);
      expect(g.versaoGrupo, 1);
      expect(g.indiceGrupo, 3);
      expect(g, OperatingContext.grupo(versao: 1, indice: 3));
      expect(OperatingContextJson.fromJsonValue(g.jsonValue), g);

      // Mais de um dígito nos dois campos.
      final g2 = OperatingContextJson.fromJsonValue('g12_10');
      expect(g2.versaoGrupo, 12);
      expect(g2.indiceGrupo, 10);
    });

    test('strings inválidas lançam ArgumentError', () {
      for (final invalida in [
        'g0_1', // versão começa em 1
        'g1_', // índice ausente
        'g_1', // versão ausente
        'g1_01', // zero à esquerda: duas strings para o mesmo grupo
        'g01_1',
        'rodovia2',
        'Rodovia',
        'paradoFrio', // é o `.name`, não o valor persistido
        ' urbano',
        '',
      ]) {
        expect(
          () => OperatingContextJson.fromJsonValue(invalida),
          throwsArgumentError,
          reason: "'$invalida' não é contexto",
        );
      }
    });

    test('factory grupo rejeita versão < 1 e índice negativo', () {
      expect(() => OperatingContext.grupo(versao: 0, indice: 0), throwsArgumentError);
      expect(() => OperatingContext.grupo(versao: 1, indice: -1), throwsArgumentError);
    });
  });

  group('OperatingContext — identidade por valor', () {
    test('igualdade e hashCode vêm do jsonValue, não da instância', () {
      final a = OperatingContext.grupo(versao: 2, indice: 1);
      final b = OperatingContextJson.fromJsonValue('g2_1');
      expect(identical(a, b), isFalse);
      expect(a == b, isTrue);
      expect(a.hashCode, b.hashCode);
      expect(a == OperatingContext.grupo(versao: 2, indice: 0), isFalse);
      expect(a == OperatingContext.grupo(versao: 1, indice: 1), isFalse);

      // Chave de mapa/conjunto: é assim que baselines e contagens por
      // contexto são agrupadas em memória.
      final porContexto = <OperatingContext, int>{a: 1};
      porContexto.update(b, (n) => n + 1);
      expect(porContexto, hasLength(1));
      expect(porContexto[OperatingContextJson.fromJsonValue('g2_1')], 2);
      expect({a, b, OperatingContext.urbano, OperatingContextJson.fromJsonValue('urbano')},
          hasLength(2));
    });
  });

  group('OperatingContext — name compatível com o antigo enum', () {
    test('os quatro da regra mantêm o .name do enum (a chave do debounce '
        'depende disso)', () {
      expect(OperatingContext.paradoFrio.name, 'paradoFrio');
      expect(OperatingContext.paradoQuente.name, 'paradoQuente');
      expect(OperatingContext.urbano.name, 'urbano');
      expect(OperatingContext.rodovia.name, 'rodovia');

      expect(debounceKey('coolant_temp', OperatingContext.paradoFrio),
          'coolant_temp|paradoFrio');
      expect(debounceKey('engine_rpm', OperatingContext.grupo(versao: 1, indice: 0)),
          'engine_rpm|g1_0');
    });

    test('grupos distintos têm chaves de debounce distintas', () {
      final chaves = {
        for (var i = 0; i < 6; i++)
          debounceKey('engine_rpm', OperatingContext.grupo(versao: 1, indice: i)),
        for (final c in OperatingContext.regra) debounceKey('engine_rpm', c),
      };
      expect(chaves, hasLength(10));
    });
  });
}
