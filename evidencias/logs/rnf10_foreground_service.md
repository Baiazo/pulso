# RNF10 — o serviço em primeiro plano não sobe

> **Qual é a falha:** o serviço em primeiro plano que deveria manter a coleta
> viva com a tela apagada nunca chega a existir. O Android recusa cada
> tentativa de iniciá-lo com `SecurityException`, e o sistema fica
> reiniciando o serviço a cada 5 s indefinidamente. Nenhuma notificação
> aparece, e nada disso chega ao usuário, ao log do app ou à suíte de testes.
>
> **Não foi corrigido.** Este documento só registra o comportamento.

## Uma correção ao que eu havia dito antes

Eu escrevi que concedi a permissão de notificação no emulador e que "foi
assim que a falha apareceu". A frase sugere uma relação causal que não
existe, e vale desfazer:

- Conceder `POST_NOTIFICATIONS` **não causou** a falha e **não a revelou**
  diretamente. A permissão que falta é outra, e o serviço já falhava antes.
- O que a concessão fez foi **eliminar a explicação inocente**. Sem ela, a
  ausência de notificação na barra teria uma causa banal ("o usuário
  negou"). Com ela concedida, a notificação continuou não aparecendo — e foi
  aí que fui olhar o `logcat` e encontrei a `SecurityException`.

A reprodução abaixo é nova e limpa, com o buffer de log zerado antes, e
mostra `POST_NOTIFICATIONS` já concedida enquanto a falha acontece.

## Reprodução

Emulador Android 16 (API 36), AVD `medium_phone`, app em modo demonstração.

```bash
adb logcat -c
adb shell am force-stop br.edu.ifsc.pulso
adb shell am start -n br.edu.ifsc.pulso/.MainActivity
# tocar em "VER EM MODO DEMONSTRAÇÃO"
adb logcat -d | grep ForegroundService
```

### Estado das permissões durante a falha

```
android.permission.POST_NOTIFICATIONS: granted=true
android.permission.BLUETOOTH_CONNECT:  granted=false
android.permission.BLUETOOTH_SCAN:     granted=false
```

A de notificação está concedida. As de Bluetooth não — e são elas que
importam aqui.

### Linha do tempo

```
17:41:15.643  ActivityTaskManager: Displayed br.edu.ifsc.pulso     (app abre)
              ... toque em "VER EM MODO DEMONSTRAÇÃO" ...
17:41:28.770  ForegroundService: java.lang.SecurityException       (1ª tentativa)
17:41:28.796  ForegroundService: The service will be restarted after 5 seconds
17:41:33.846  ForegroundService: java.lang.SecurityException       (2ª tentativa)
17:41:33.856  ForegroundService: The service will be restarted after 5 seconds
              ... repete a cada 5 s, indefinidamente ...
```

Em 22 s de observação: **10 tentativas de iniciar o serviço, 10 recusas,
7 reinícios agendados**. Nenhuma notificação do Pulso na barra
(`adb shell cmd notification list` não retorna nada do pacote), e
`dumpsys activity services br.edu.ifsc.pulso` não lista nenhum
`ServiceRecord` — ou seja, o serviço não está no ar em momento nenhum.

### A exceção, na íntegra

```
E ForegroundService: Starting FGS with type connectedDevice
    callerApp=ProcessRecord{br.edu.ifsc.pulso} targetSDK=36
    requires permissions:
      all of the permissions allOf=true
        [android.permission.FOREGROUND_SERVICE_CONNECTED_DEVICE]
      any of the permissions allOf=false
        [android.permission.BLUETOOTH_ADVERTISE,
         android.permission.BLUETOOTH_CONNECT,
         android.permission.BLUETOOTH_SCAN,
         android.permission.CHANGE_NETWORK_STATE,
         android.permission.CHANGE_WIFI_STATE,
         android.permission.CHANGE_WIFI_MULTICAST_STATE,
         android.permission.NFC, android.permission.TRANSMIT_IR,
         android.permission.UWB_RANGING, android.permission.RANGING,
         USB Device, USB Accessory]
E ForegroundService: java.lang.SecurityException: ...
    at com.pravera.flutter_foreground_task.service.ForegroundService
       .startForegroundService(ForegroundService.kt:283)
    at com.pravera.flutter_foreground_task.service.ForegroundService
       .onStartCommand(ForegroundService.kt:175)
E ForegroundService: The service will be restarted after 5 seconds
    because it wasn't properly stopped.
```

## Por que acontece

O manifesto declara o serviço com
`android:foregroundServiceType="connectedDevice"`
(`android/app/src/main/AndroidManifest.xml:48`). A partir da API 34, esse
tipo exige que o app tenha, **concedida em runtime no momento em que o
serviço sobe**, ao menos uma das permissões da lista `any of` acima — na
prática, `BLUETOOTH_CONNECT` ou `BLUETOOTH_SCAN`. Ter as permissões
declaradas no manifesto não basta.

Quem as pede é `ensureBluetoothPermissions()`, e o único chamador é
`ConnectionController.startScan` — o caminho de hardware real
(`lib/presentation/connection/connection_controller.dart:47`). O modo
demonstração entra por `connectDemoMode()`, que vai direto para `_connect`
sem passar por `startScan`, e portanto sem pedir permissão nenhuma. Quando
`ActiveSessionController.startFor` chama
`startCollectionForegroundService()`, as permissões ainda estão negadas.

Ou seja: **a falha é específica do caminho simulado** — justamente o
caminho que o RF21 promete ser completo ("operar integralmente em modo
simulado, sem hardware"). Pelo caminho real, `startScan` pede as permissões
antes de conectar, e o serviço provavelmente subiria. Não pude verificar
isso: não tenho adaptador ELM327 aqui.

## Por que nada disso aparece

Duas camadas de silêncio, e vale separá-las porque só a primeira é sobre
permissão.

**1. O resultado do `startService` é descartado.**
`startCollectionForegroundService()`
(`lib/presentation/foreground/foreground_service.dart:12`) envolve tudo num
`try { ... } catch (_) {}` de corpo vazio, e não olha o valor devolvido por
`FlutterForegroundTask.startService(...)`. O comentário justifica o
best-effort para o caso de não existir canal de plataforma (teste de widget,
desktop) — o que é razoável —, mas o mesmo `catch` engole também a falha
real num Android de verdade. Além disso, a exceção nem chega ao Dart: ela é
lançada dentro do `onStartCommand` do serviço, no lado Kotlin, depois que a
chamada Dart já retornou.

**2. O teste não tem como pegar.**
`test/foreground/foreground_service_test.dart` tem dois testes, e ambos
afirmam apenas que o `Future` completa:

```dart
test('startCollectionForegroundService não lança sem canal de plataforma',
    () async {
  await expectLater(startCollectionForegroundService(), completes);
});
```

Isso é o certo para o que ele se propõe — é regressão de um bug antigo em
que `startFor` travava esperando essa chamada. Mas ele roda num ambiente
**sem canal de plataforma**, onde a função cai no `catch` logo na primeira
linha. Ele passa de forma idêntica com o serviço funcionando e com o serviço
recusado pelo sistema: nunca chega a exercitar o Android. É por isso que a
suíte fica verde (239/239) com o RNF10 quebrado no aparelho.

## O que isso não quebra

Enquanto o app está em primeiro plano, a coleta continua normal: o
`SamplingScheduler` é um `Timer.periodic` no isolate principal e não depende
do serviço. Na reprodução acima o painel seguiu atualizando durante as 10
recusas — [`rnf10_painel_durante_a_falha.png`](rnf10_painel_durante_a_falha.png)
é a captura do mesmo instante, com 794 rpm e o arrefecimento já em 27 °C
subindo. O que o RNF10 pede — sobreviver com a tela apagada — é que não está
coberto, e é justamente o que não dá para observar por captura de tela.
