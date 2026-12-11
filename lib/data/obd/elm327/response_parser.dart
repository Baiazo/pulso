import '../../../core/errors.dart';

/// Resultado da interpretação de uma resposta bruta do ELM327.
sealed class ParsedFrame {
  const ParsedFrame();
}

/// Resposta textual de um comando AT (`OK`, `ELM327 v1.5`, a descrição do
/// protocolo, etc.) — não é hexadecimal, não tenta decodificar como dado.
final class TextFrame extends ParsedFrame {
  const TextFrame(this.text);
  final String text;
}

/// Resposta de dado (Modo 01–0A), já reagrupada se veio em multi-frame
/// ISO-TP (§7.3) e sem cabeçalho CAN, eco ou espaçamento.
final class DataFrame extends ParsedFrame {
  const DataFrame(this.bytes);
  final List<int> bytes;
}

/// `SEARCHING...` (§7.4) — estado transitório enquanto o adaptador ainda
/// está negociando o protocolo. Não é a resposta final.
final class SearchingFrame extends ParsedFrame {
  const SearchingFrame();
}

/// A resposta é um dos erros explícitos do §7.4, ou não pôde ser
/// interpretada.
final class ErrorFrame extends ParsedFrame {
  const ErrorFrame(this.error);
  final ObdError error;
}

const Map<String, ObdError Function()> _errorTokens = {
  'NO DATA': _noData,
  'UNABLE TO CONNECT': _adapter,
  'BUS INIT: ERROR': _adapter,
  'BUS INIT ERROR': _adapter,
  'BUS BUSY': _adapter,
  'CAN ERROR': _adapter,
  'DATA ERROR': _adapter,
  'STOPPED': _adapter,
  'BUFFER FULL': _adapter,
  'ERROR': _adapter,
  '?': _adapter,
};

ObdError _noData() => const NoDataError();
ObdError _adapter() => const AdapterError('');

final RegExp _headerToken = RegExp(r'^[0-9A-Fa-f]{3}\s+');
final RegExp _hexLengthLine = RegExp(r'^[0-9A-Fa-f]{1,3}$');
final RegExp _multiFrameLine = RegExp(r'^(\d+):([0-9A-Fa-f]+)$');
final RegExp _hexOnly = RegExp(r'^[0-9A-Fa-f\s]+$');

/// Endereço de resposta de 29 bits do OBD (`18DAF110`: prioridade 6,
/// formato físico, destino F1 = testador) — o único cabeçalho de 29 bits
/// que uma resposta do Modo 01–0A traz. Qualquer outra linha é de 11 bits
/// (`7E8`, três dígitos: o maior ID de 11 bits é `7FF`).
final RegExp _header29Bit = RegExp(r'^18D[AB][0-9A-Fa-f]{4}');

/// Interpreta uma resposta bruta do ELM327: remove o prompt `>`, o eco do
/// comando (se o eco estiver ligado), o cabeçalho CAN (se ATH1 ligado), e
/// reagrupa multi-frame ISO-TP quando presente (§7.3). Detecta as strings
/// de erro do §7.4 antes de tentar decodificar como hexadecimal — uma
/// resposta de comando AT nunca é tratada como dado.
ParsedFrame parseResponse(
  String raw, {
  required bool isAtCommand,
  String? echoedCommand,
  bool headersEnabled = false,
}) {
  // O datasheet manda descartar bytes 00 que o adaptador às vezes insere
  // (erratum da UART dos PIC usados em muitos clones).
  final withoutPrompt = raw.replaceAll('\u0000', '').replaceFirst(RegExp(r'>\s*$'), '');
  var lines = withoutPrompt
      .split(RegExp(r'\r\n|\r|\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();

  if (echoedCommand != null &&
      lines.isNotEmpty &&
      lines.first.replaceAll(' ', '').toUpperCase() ==
          echoedCommand.replaceAll(' ', '').toUpperCase()) {
    lines = lines.sublist(1);
  }

  // Linhas informativas que adaptadores reais intercalam antes do dado:
  // `SEARCHING...` enquanto acham o protocolo (§7.4) e `BUS INIT: ...OK`
  // nos protocolos K-Line. Sozinhas, continuam sendo SearchingFrame/erro
  // (tratados abaixo); antes de uma resposta, são ruído.
  if (lines.length > 1) {
    final informative = lines.where(_isInformativeLine).toList();
    if (informative.isNotEmpty && informative.length < lines.length) {
      lines = lines.where((l) => !_isInformativeLine(l)).toList();
    }
  }

  // Com ATH1, cada linha de dado é um quadro CAN inteiro: cabeçalho, byte
  // PCI do ISO-TP e os 8 bytes do quadro (com preenchimento). Com ATS0 o
  // adaptador real cola tudo — `7E804410C1AF8` —, e o reagrupamento
  // multi-frame vem nos próprios PCIs, não no formato `0:`/`1:` que o
  // ELM327 só usa com ATH0. Linhas de texto (`NO DATA`, `OK`, `?`) nunca
  // trazem cabeçalho e seguem pelo caminho comum abaixo.
  if (headersEnabled &&
      !isAtCommand &&
      lines.isNotEmpty &&
      lines.every((l) => _hexOnly.hasMatch(l))) {
    final payload = _reassembleCanFrames(lines);
    if (payload == null || payload.isEmpty) return ErrorFrame(ParseError(raw));
    return DataFrame(payload);
  }

  if (headersEnabled) {
    lines = lines.map((l) => l.replaceFirst(_headerToken, '')).toList();
  }

  if (lines.isEmpty) {
    return const ErrorFrame(ParseError(''));
  }

  final joined = lines.join(' ').trim();
  final asError = _errorTokens[joined.toUpperCase()];
  if (asError != null) {
    return ErrorFrame(
      joined.toUpperCase() == 'NO DATA' ? _noData() : AdapterError(joined),
    );
  }
  if (joined.toUpperCase() == 'SEARCHING...') {
    return const SearchingFrame();
  }

  if (isAtCommand) {
    return TextFrame(joined);
  }

  // Sem cabeçalho, cada linha de dado é a resposta inteira de uma central,
  // ou um grupo multi-frame ISO-TP (`014` seguido de `0:`, `1:`...). Com
  // mais de uma central respondendo à mesma consulta (motor e câmbio, no
  // V40), as respostas são separadas e juntadas pelas mesmas regras do
  // caminho com cabeçalho ([_mergeResponses]): concatená-las daria um
  // quadro que nenhuma decodificação reconhece, ou um DTC que não existe.
  final responses = _splitResponses(lines);
  final payload = responses == null ? null : _mergeResponses(responses);
  if (payload == null || payload.isEmpty) return ErrorFrame(ParseError(raw));
  return DataFrame(payload);
}

/// Separa as linhas de dado (já sem eco, sem prompt e sem texto) em
/// respostas: cada grupo multi-frame vira uma, e cada linha hexadecimal
/// solta, outra. `null` quando alguma linha não se encaixa.
List<List<int>>? _splitResponses(List<String> lines) {
  final responses = <List<int>>[];
  var i = 0;
  while (i < lines.length) {
    final compact = lines[i].replaceAll(' ', '').toUpperCase();
    final next = i + 1 < lines.length ? lines[i + 1].replaceAll(' ', '') : null;
    if (_hexLengthLine.hasMatch(compact) && next != null && _multiFrameLine.hasMatch(next)) {
      final declaredLength = int.parse(compact, radix: 16);
      final bytes = <int>[];
      i++;
      while (i < lines.length) {
        final match = _multiFrameLine.firstMatch(lines[i].replaceAll(' ', ''));
        if (match == null) break;
        bytes.addAll(_hexToBytes(match.group(2)!));
        i++;
      }
      if (bytes.length < declaredLength) return null;
      responses.add(bytes.sublist(0, declaredLength));
      continue;
    }
    if (compact.isEmpty || compact.length.isOdd || !_hexOnly.hasMatch(compact)) return null;
    responses.add(_hexToBytes(compact));
    i++;
  }
  return responses;
}

/// Uma resposta a partir das de cada central (ou de cada linha):
/// - `7F xx 78` (a central pediu mais tempo) nunca é a resposta;
/// - uma recusa (`7F`) não esconde a resposta de outra central;
/// - Modo 01: [_mergeMode01];
/// - Modos 02 e 09: a primeira;
/// - Modos 03, 07 e 0A: uma lista de DTCs só ([_mergeDtcLists]).
List<int>? _mergeResponses(List<List<int>> payloads) {
  final real = [
    for (final p in payloads)
      if (p.isNotEmpty && !(p.length >= 3 && p[0] == 0x7F && p[2] == 0x78)) p,
  ];
  final positive = real.where((p) => p.first != 0x7F).toList();
  final kept = positive.isEmpty ? real : positive;
  if (kept.isEmpty) return null;
  if (kept.length == 1) return kept.single;

  final sid = kept.first.first;
  if (kept.every((p) => p.first == sid)) {
    if (sid == 0x41) return _mergeMode01(kept);
    if (const {0x42, 0x49}.contains(sid)) return kept.first;
    if (const {0x43, 0x47, 0x4A}.contains(sid)) return _mergeDtcLists(kept);
  }
  return [for (final p in kept) ...p];
}

/// `[modo, ...pares]` com os DTCs de todas as respostas. De cada uma sai o
/// byte de modo e, no CAN, o de contagem — que só existe quando o resto
/// tem tamanho ímpar (pares de DTC sempre somam um número par de bytes).
/// Repetir `43 NN` da segunda central no meio da lista viraria um DTC que
/// não existe (`C0300`).
List<int> _mergeDtcLists(List<List<int>> responses) {
  final pairs = <int>[];
  for (final r in responses) {
    var rest = r.sublist(1);
    if (rest.length.isOdd) rest = rest.sublist(1);
    pairs.addAll(rest);
  }
  return [responses.first.first, ...pairs];
}

/// PIDs do Modo 01 que são o mapa de suportados do bloco seguinte (§7.5).
const _bitmapPids = {0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0};

/// Uma resposta do Modo 01 a partir das de várias centrais (`41 ...` cada).
/// Para os mapas de PIDs suportados (`41 00`, `41 20`...), um OU bit a bit
/// dos quatro bytes: o que o veículo responde numa consulta funcional é o
/// que qualquer central responde, e ficar com a primeira daria só os PIDs
/// do câmbio quando ele responde antes do motor. Para os demais PIDs, a
/// primeira resposta.
List<int> _mergeMode01(List<List<int>> responses) {
  final first = responses.first;
  final isBitmap = first.length >= 6 && _bitmapPids.contains(first[1]);
  if (!isBitmap) return first;
  final merged = first.sublist(0, 6);
  for (final r in responses.skip(1)) {
    if (r.length < 6 || r[1] != first[1]) continue;
    for (var i = 2; i < 6; i++) {
      merged[i] |= r[i];
    }
  }
  return merged;
}

bool _isInformativeLine(String line) {
  final upper = line.toUpperCase();
  if (upper == 'SEARCHING...') return true;
  return upper.startsWith('BUS INIT') && !upper.contains('ERROR');
}

/// Reagrupa quadros CAN com cabeçalho (ATH1) pelo byte PCI de cada um:
/// `0L` quadro único com L bytes, `1L LL` primeiro de uma sequência com
/// o comprimento total, `2N` consecutivo, `3x` controle de fluxo
/// (ignorado). Os bytes depois do comprimento declarado são
/// preenchimento e são descartados.
///
/// Quadros de centrais diferentes (motor `7E8` e câmbio `7E9` respondendo
/// à mesma consulta) são reagrupados separadamente. Nos Modos 01, 02 e 09
/// fica uma resposta só — concatenar daria um quadro que nenhuma
/// decodificação reconhece; no Modo 01 os mapas de suportados se somam
/// ([_mergeMode01]). Nos de DTC (03, 07, 0A) as listas são juntadas numa
/// só.
///
/// Uma linha cujo PCI não é válido é tratada como dado sem PCI — o
/// formato `7E8 410C1AF8` de adaptadores que já entregam o quadro
/// desembrulhado. Devolve `null` se a sequência estiver incompleta.
List<int>? _reassembleCanFrames(List<String> lines) {
  final assemblies = <String, _CanAssembly>{};
  for (final line in lines) {
    final compact = line.replaceAll(RegExp(r'\s'), '').toUpperCase();
    final headerLength = _header29Bit.hasMatch(compact) ? 8 : 3;
    if (compact.length <= headerLength || (compact.length - headerLength).isOdd) {
      return null;
    }
    final header = compact.substring(0, headerLength);
    final bytes = _hexToBytes(compact.substring(headerLength));
    final assembly = assemblies.putIfAbsent(header, _CanAssembly.new);
    if (!assembly.add(bytes)) return null;
  }

  final payloads = <List<int>>[];
  for (final assembly in assemblies.values) {
    final payload = assembly.payload;
    if (payload == null) return null;
    payloads.add(payload);
  }
  return _mergeResponses(payloads);
}

class _CanAssembly {
  final List<int> _bytes = [];
  int? _declaredLength;
  bool _complete = false;

  /// Acrescenta um quadro; `false` quando ele não cabe na sequência (um
  /// consecutivo sem primeiro quadro, por exemplo).
  bool add(List<int> frame) {
    final pci = frame.first;
    switch (pci >> 4) {
      case 0x0:
        final length = pci & 0x0F;
        if (length == 0 || frame.length < 1 + length) {
          return _addUnwrapped(frame);
        }
        final data = frame.sublist(1, 1 + length);
        // `7F modo 78`: a central pediu mais tempo e a resposta de verdade
        // vem no quadro seguinte.
        if (data.length >= 3 && data[0] == 0x7F && data[2] == 0x78) return true;
        _reset();
        _bytes.addAll(data);
        _declaredLength = length;
        _complete = true;
        return true;
      case 0x1:
        if (frame.length < 2) return false;
        _reset();
        _declaredLength = ((pci & 0x0F) << 8) | frame[1];
        _bytes.addAll(frame.sublist(2));
        return true;
      case 0x2:
        if (_declaredLength == null || _complete) return false;
        _bytes.addAll(frame.sublist(1));
        return true;
      case 0x3:
        return true; // controle de fluxo: não carrega dado
      default:
        return _addUnwrapped(frame);
    }
  }

  void _reset() {
    _bytes.clear();
    _declaredLength = null;
    _complete = false;
  }

  bool _addUnwrapped(List<int> frame) {
    if (_declaredLength != null) return false;
    _bytes.addAll(frame);
    _complete = true;
    return true;
  }

  List<int>? get payload {
    final declared = _declaredLength;
    if (declared == null) return _complete ? _bytes : null;
    if (_bytes.length < declared) return null;
    return _bytes.sublist(0, declared);
  }
}

List<int> _hexToBytes(String hex) {
  final bytes = <int>[];
  for (var i = 0; i + 1 < hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

/// `true` quando `buffer` já contém uma resposta completa (terminada pelo
/// prompt `>`) — usado pelo client para saber quando parar de acumular
/// pedaços do stream e chamar [parseResponse].
bool hasCompletePrompt(String buffer) => buffer.contains('>');
