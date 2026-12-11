import 'dart:async';

import '../../../core/errors.dart';
import '../../../core/result.dart';
import '../dtc/dtc_decoder.dart';
import '../pids/pid_decoder.dart';
import '../pids/pid_definition.dart';
import '../transport/obd_transport.dart';
import 'elm327_commands.dart';
import 'response_parser.dart';

/// Cliente ELM327 sobre um [ObdTransport]. Único ponto do app que escreve
/// no transporte — a fila serial garante que nunca há dois comandos em
/// voo ao mesmo tempo (§7.2): misturar respostas produz valor errado sem
/// lançar erro, o defeito mais comum de app OBD amador.
class Elm327Client {
  Elm327Client(this._transport);

  final ObdTransport _transport;

  Future<void> _tail = Future.value();

  bool _headersEnabled = false;

  /// Retransmite comando e resposta bruta tal como chegaram no fio, sem
  /// nenhum parsing — a evidência que o modo de validação (RF22) grava em
  /// `raw_frames`. `null` por padrão: sem custo de captura enquanto o modo
  /// de validação está desligado. Setado pelo chamador quando ele liga.
  void Function(String command, String rawResponse)? onRawFrame;

  static const _defaultTimeout = Duration(milliseconds: 1000);

  /// 4000 ms para Modos 03/09, como o §7.2 pede — estendido também a
  /// 07/0A, que têm a mesma forma de resposta (DTCs, potencialmente
  /// multi-frame) e o mesmo motivo de precisar de mais tempo.
  static const _dtcTimeout = Duration(milliseconds: 4000);

  /// Envia um comando bruto e devolve a resposta já interpretada
  /// (§7.3/§7.4). Enfileira internamente — chamadas concorrentes são
  /// atendidas uma de cada vez, na ordem em que chegaram: cada elo da
  /// fila só inicia depois que o anterior recebeu resposta ou expirou.
  Future<Result<ParsedFrame, ObdError>> sendCommand(
    String command, {
    Duration? timeout,
  }) {
    final completer = Completer<Result<ParsedFrame, ObdError>>();
    final previous = _tail;
    _tail = previous.then(
      (_) => _sendOne(command, timeout ?? _timeoutFor(command), completer),
    );
    return completer.future;
  }

  /// Quanto a fila ainda espera pelo prompt `>` depois de um timeout, antes
  /// de liberar o próximo comando. O adaptador continua processando o
  /// comando que expirou: escrever outro antes do prompt interrompe o
  /// ELM327 (`STOPPED`), e a resposta atrasada, se chegar, seria lida como
  /// a do comando seguinte — um valor errado sem erro nenhum (§7.2).
  static const _drainTimeout = Duration(milliseconds: 500);

  /// Reset (`ATZ`) e consultas de PIDs suportados (`0100`/`0120`/...):
  /// adaptadores reais levam bem mais que 1 s no reset, e a primeira
  /// consulta depois da troca de protocolo inicializa o barramento — com a
  /// detecção automática (`ATSP0`), alguns segundos.
  static const _slowTimeout = Duration(milliseconds: 5000);

  Duration _timeoutFor(String command) {
    final upper = command.toUpperCase();
    if (upper == 'ATZ' || RegExp(r'^01[0246]0$').hasMatch(upper)) return _slowTimeout;
    final isDtcOrVin = upper.startsWith('03') ||
        upper.startsWith('07') ||
        upper.startsWith('0A') ||
        upper.startsWith('09');
    return isDtcOrVin ? _dtcTimeout : _defaultTimeout;
  }

  /// Um elo da fila: escreve `command`, completa `result` com a resposta
  /// (ou o timeout) e só termina quando o adaptador voltou ao prompt — ou
  /// quando [_drainTimeout] passou sem ele, adaptador mudo ou caído.
  /// Quem chama recebe o timeout na hora; é a fila que espera.
  Future<void> _sendOne(
    String command,
    Duration timeout,
    Completer<Result<ParsedFrame, ObdError>> result,
  ) {
    final buffer = StringBuffer();
    final idle = Completer<void>();
    late final StreamSubscription<String> sub;
    Timer? timer;
    Timer? drainTimer;

    void release() {
      if (idle.isCompleted) return;
      timer?.cancel();
      drainTimer?.cancel();
      unawaited(sub.cancel());
      idle.complete();
    }

    void finish(Result<ParsedFrame, ObdError> value) {
      if (!result.isCompleted) result.complete(value);
      release();
    }

    sub = _transport.incoming.listen((chunk) {
      buffer.write(chunk);
      if (hasCompletePrompt(buffer.toString())) {
        // Texto literal do fio, antes de qualquer parsing — é isso que
        // onRawFrame repassa (RF22): a evidência não pode ser o resultado
        // já interpretado, só o que o adaptador de fato respondeu.
        final rawResponse = buffer.toString();
        onRawFrame?.call(command, rawResponse);

        // Resposta que chegou depois do timeout: só libera a fila. Quem
        // chamou já recebeu o TimeoutError e talvez já tenha seguido.
        if (result.isCompleted) {
          release();
          return;
        }

        // Modo 04 (apagar DTCs) é o único modo de serviço cuja resposta é
        // texto puro ("OK"), não um frame de dado — tratado como comando
        // AT só para fins de parsing, aqui.
        final upper = command.toUpperCase();
        final isAt = upper.startsWith('AT') || upper == '04';
        final parsed = parseResponse(
          rawResponse,
          isAtCommand: isAt,
          // Sempre: há clone que ignora o ATE0 e continua ecoando. Uma
          // linha de dado nunca é igual ao comando, então remover o eco
          // quando ele não existe não tira nada.
          echoedCommand: command,
          headersEnabled: _headersEnabled,
        );
        finish(Ok(parsed));
      }
    });

    timer = Timer(timeout, () {
      if (!result.isCompleted) result.complete(Err(TimeoutError(command)));
      drainTimer = Timer(_drainTimeout, release);
    });

    unawaited(
      _transport.write(command).then(
            (writeResult) => writeResult.when(ok: (_) {}, err: (e) => finish(Err(e))),
          ),
    );

    return idle.future;
  }

  void _applyHandshakeState(String step) {
    switch (step) {
      case AtCommands.headersOn:
        _headersEnabled = true;
      case AtCommands.headersOff:
        _headersEnabled = false;
    }
  }

  /// Liga/desliga cabeçalho CAN (`ATH1`/`ATH0`) fora do handshake — o modo
  /// de validação (RF22) usa isto pra anotar toda resposta com o ID CAN de
  /// origem, sem precisar reconectar. Reaplica `_applyHandshakeState` com o
  /// mesmo comando enviado, então `_headersEnabled` continua correto pro
  /// parsing das respostas seguintes.
  Future<Result<void, ObdError>> setHeadersEnabled(bool enabled) async {
    final command = enabled ? AtCommands.headersOn : AtCommands.headersOff;
    final result = await sendCommand(command);
    if (result case Err(:final error)) return Err(error);
    if (result case Ok(value: ErrorFrame(:final error))) return Err(error);
    _applyHandshakeState(command);
    return const Ok(null);
  }

  /// Sequência de handshake do §7.1. Faz fallback para detecção automática
  /// de protocolo (`ATSP0`) se a primeira consulta real (`0100`) falhar
  /// com o protocolo fixo (CAN 11 bits / 500 kbps). Devolve a descrição
  /// do protocolo negociado (resposta do `ATDP`).
  ///
  /// `onStep`, se informado, é chamado depois de cada comando — é o que
  /// alimenta a tela de handshake (item 11) com o progresso real, sem
  /// duplicar esta sequência na camada de apresentação.
  Future<Result<String, ObdError>> handshake({
    void Function(String command, ParsedFrame response)? onStep,
  }) async {
    const steps = [
      AtCommands.reset,
      AtCommands.echoOff,
      AtCommands.linefeedsOff,
      AtCommands.spacesOff,
      AtCommands.headersOff,
    ];

    for (final step in steps) {
      final result = await sendCommand(step);
      if (result case Err(:final error)) return Err(error);
      if (result case Ok(:final value)) onStep?.call(step, value);
      _applyHandshakeState(step);
    }

    final protocolCommand = AtCommands.setProtocol(AtCommands.protocolCan11Bit500k);
    final protocolResult = await sendCommand(protocolCommand);
    if (protocolResult case Err(:final error)) return Err(error);
    if (protocolResult case Ok(:final value)) onStep?.call(protocolCommand, value);

    var probe = await sendCommand('0100');
    if (probe case Ok(:final value) when value is DataFrame) {
      onStep?.call('0100', value);
    } else {
      final autoCommand = AtCommands.setProtocol(AtCommands.protocolAuto);
      final fallback = await sendCommand(autoCommand);
      if (fallback case Err(:final error)) return Err(error);
      if (fallback case Ok(:final value)) onStep?.call(autoCommand, value);

      probe = await sendCommand('0100');
      if (probe case Err(:final error)) return Err(error);
      if (probe case Ok(value: ErrorFrame(:final error))) return Err(error);
      if (probe case Ok(:final value)) onStep?.call('0100', value);
    }

    final describeResult = await sendCommand(AtCommands.describeProtocol);
    if (describeResult case Ok(:final value)) onStep?.call(AtCommands.describeProtocol, value);

    final adaptiveResult = await sendCommand(AtCommands.adaptiveTimingOn);
    if (adaptiveResult case Ok(:final value)) onStep?.call(AtCommands.adaptiveTimingOn, value);

    final protocolDescription = switch (describeResult) {
      Ok(value: TextFrame(:final text)) => text,
      _ => 'Protocolo desconhecido',
    };
    return Ok(protocolDescription);
  }

  String _formatCommand(int mode, int pid) =>
      '${mode.toRadixString(16).padLeft(2, '0')}'
              '${pid.toRadixString(16).padLeft(2, '0')}'
          .toUpperCase();

  /// Consulta um PID do Modo 01 e devolve o valor já decodificado e
  /// validado contra a faixa física (§8).
  Future<Result<double, ObdError>> readPid(PidDefinition def) async {
    final cmd = _formatCommand(def.mode, def.pid);
    final result = await sendCommand(cmd);
    return switch (result) {
      Err(:final error) => Err(error),
      Ok(value: SearchingFrame()) =>
        const Err(AdapterError('SEARCHING...')),
      Ok(value: ErrorFrame(:final error)) => Err(error),
      Ok(value: TextFrame()) => Err(ParseError(cmd)),
      Ok(value: DataFrame(:final bytes)) => _decodePidResponse(def, bytes),
    };
  }

  Result<double, ObdError> _decodePidResponse(
    PidDefinition def,
    List<int> bytes,
  ) {
    final expectedHeader = 0x40 + def.mode;
    if (bytes.length < 2 || bytes[0] != expectedHeader || bytes[1] != def.pid) {
      return Err(ParseError(bytes.toString()));
    }
    // Há ECU que completa o quadro com bytes a mais (preenchimento); o
    // valor são só os `byteCount` primeiros depois de modo e PID.
    final data = bytes.sublist(2);
    return decodePidValue(
      def,
      data.length > def.byteCount ? data.sublist(0, def.byteCount) : data,
    );
  }

  /// Lê o freeze frame (Modo 02, §10: sob demanda) de um PID — o valor no
  /// instante em que a central capturou o quadro, não o valor atual.
  /// `frameNumber` é sempre 0 nesta app: a ECU básica J1979 (a do simulador
  /// e a maioria dos veículos de passeio) guarda um único freeze frame,
  /// associado ao DTC prioritário.
  Future<Result<double, ObdError>> readFreezeFrame(
    PidDefinition def, {
    int frameNumber = 0,
  }) async {
    final cmd = '02'
        '${def.pid.toRadixString(16).padLeft(2, '0').toUpperCase()}'
        '${frameNumber.toRadixString(16).padLeft(2, '0').toUpperCase()}';
    final result = await sendCommand(cmd);
    return switch (result) {
      Err(:final error) => Err(error),
      Ok(value: SearchingFrame()) =>
        const Err(AdapterError('SEARCHING...')),
      Ok(value: ErrorFrame(:final error)) => Err(error),
      Ok(value: TextFrame()) => Err(ParseError(cmd)),
      Ok(value: DataFrame(:final bytes)) => _decodeFreezeFrameResponse(def, bytes, cmd),
    };
  }

  Result<double, ObdError> _decodeFreezeFrameResponse(
    PidDefinition def,
    List<int> bytes,
    String cmd,
  ) {
    // Resposta do Modo 02: `42 PID FRAME# <dado...>` — um byte a mais que
    // o Modo 01 (o número do frame, sempre 0 aqui).
    if (bytes.length < 3 || bytes[0] != 0x42 || bytes[1] != def.pid) {
      return Err(ParseError(cmd));
    }
    return decodePidValue(def, bytes.sublist(3));
  }

  /// Lê os DTCs de um modo de serviço (03 armazenados, 07 pendentes, 0A
  /// permanentes — §9). Descarta o byte de contagem quando a resposta vem
  /// em CAN (comprimento ímpar depois do byte de modo — pares de DTC são
  /// sempre em número par de bytes; um byte a mais só pode ser a
  /// contagem).
  Future<Result<List<DtcCode>, ObdError>> readDtcs(int serviceMode) async {
    final cmd = serviceMode.toRadixString(16).padLeft(2, '0').toUpperCase();
    final result = await sendCommand(cmd);
    return switch (result) {
      Err(:final error) => Err(error),
      Ok(value: SearchingFrame()) =>
        const Err(AdapterError('SEARCHING...')),
      Ok(value: ErrorFrame(:final error)) => Err(error),
      Ok(value: TextFrame()) => Err(ParseError(cmd)),
      Ok(value: DataFrame(:final bytes)) =>
        _decodeDtcResponse(serviceMode, bytes),
    };
  }

  Result<List<DtcCode>, ObdError> _decodeDtcResponse(
    int serviceMode,
    List<int> bytes,
  ) {
    final expectedHeader = 0x40 + serviceMode;
    if (bytes.isEmpty || bytes[0] != expectedHeader) {
      return Err(ParseError(bytes.toString()));
    }
    var rest = bytes.sublist(1);
    if (rest.length.isOdd) {
      rest = rest.sublist(1); // byte de contagem CAN (§9)
    }
    return Ok(decodeDtcFrame(rest));
  }

  /// Lê o VIN (Modo 09, PID 02) — resposta sempre multi-frame (§7.3).
  Future<Result<String, ObdError>> readVin() async {
    final result = await sendCommand('0902');
    return switch (result) {
      Err(:final error) => Err(error),
      Ok(value: ErrorFrame(:final error)) => Err(error),
      Ok(value: DataFrame(:final bytes)) when bytes.length > 3 =>
        Ok(String.fromCharCodes(bytes.sublist(3))),
      _ => const Err(ParseError('0902')),
    };
  }

  /// Apaga os DTCs (Modo 04). A confirmação dupla e o aviso sobre reset
  /// dos monitores de emissão (§16) são responsabilidade da camada de UI
  /// — este método só envia o comando.
  Future<Result<void, ObdError>> clearDtcs() async {
    final result = await sendCommand('04');
    return switch (result) {
      Err(:final error) => Err(error),
      Ok(value: ErrorFrame(:final error)) => Err(error),
      _ => const Ok(null),
    };
  }
}
