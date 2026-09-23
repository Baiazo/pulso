# Capturas de tela

> **Emulador, não aparelho.** Android 16 (API 36), AVD `medium_phone`,
> 1080×2400 @ 420 dpi, app em **modo demonstração** — ou seja, `MockTransport`
> com `MockProfile.normal` (§13). Nada aqui é um carro.

APK usado: `flutter build apk --debug`, instalado com `adb install -r`.
Animações desligadas (`window_animation_scale = 0`) para a captura ficar
estável.

## O que foi capturado

| arquivo | tela | estado |
|---|---|---|
| `01_conexao_abertura.png` | Abertura (01 do mockup) | completo |
| `02_conexao_handshake.png` | Handshake ELM327 | completo — log com `ATZ`, `ATE0`, `ATL0`, `ATS0`, `ATH0`, `ATSP6`, `0100 → 41009E7F8003`, `ATDP → ISO 15765-4 (CAN 11/500)` |
| `03_painel_ao_vivo.png` | Painel ao vivo (RF15) | completo — 794 rpm com `MÉD PARADOFRIO 780` sobreposta, gauges de velocidade e temperatura, tiles secundários |
| `04_detalhe_parametro.png` | Detalhe de parâmetro (RF16) | completo — `Rotação do motor`, contexto `PARADO`, média 780,0 rpm ±10,6 sobre 2.743 amostras, série dos últimos 30 min com a faixa normal sombreada |
| `05_alertas_estado_vazio.png` | Alertas (RF14/RF23) | **vazio** |
| `06_falhas_dtc_estado_vazio.png` | Lista de DTCs (RF06) | **vazio** |
| `07_viagens_estado_vazio.png` | Viagens (RF17) | **vazio** |
| `08_veiculo_perfil.png` | Veículo — PIDs expostos e maturidade do perfil | completo |
| `09_modo_validacao_desligado.png` | Modo de validação, desligado (RF22) | completo |
| `10_modo_validacao_quadros_brutos.png` | Modo de validação, ligado (RF22) | completo — 68 quadros com cabeçalho CAN `7E8`, ex.: `010C → 7E8 410C0C27 → 777.8 rpm` |

## Por que três estão vazias, e o que falta para não estarem

Nenhuma das três está vazia por erro de captura. Cada uma tem uma causa
específica, e nenhuma é contornável pela interface como o app está hoje.

**`05_alertas_estado_vazio.png` — Alertas.**
O modo demonstração é fixo em `MockProfile.normal`: `connectDemoMode()` tem
`profile` com valor padrão e `opening_view.dart` chama sem argumento. Sem
defeito injetado, não há anomalia para listar. O detector *funciona* — as 1.402
anomalias de [`../deteccao.md`](../deteccao.md) provam isso — só não há como
chegar a um perfil com falha pela interface.

**`06_falhas_dtc_estado_vazio.png` — Lista de DTCs.**
Mesma causa: os perfis que nascem com DTC são `dtcAtivo` (P0420) e
`falhaSensorO2` (P0135), e nenhum é alcançável pela tela. A leitura em si está
correta — a tela mostra "Lidos da central agora · 0 códigos guardados", ou seja
consultou os Modos 03/07/0A e a central respondeu vazio.

**`07_viagens_estado_vazio.png` — Viagens.**
Esta não é limitação do simulador, é um defeito: `TripsListScreen` só lista
sessões concluídas, quem conclui uma sessão é `ActiveSessionController.stop()`,
e **nada na interface chama `stop()`** (`grep -rn "activeSessionProvider.notifier"
lib/` devolve só `startFor` e `setValidationMode`). A sessão nunca encerra, a
lista nunca sai do vazio, e por consequência **a tela de detalhe da viagem não
foi capturada** — o único outro caminho até ela é `dtc_detail_screen.dart:111`,
que exige um DTC, que também não é alcançável.

## O que você precisa capturar no aparelho

Três telas ficaram sem versão preenchida. Duas dependem só de rodar com um
adaptador real; a terceira depende de corrigir o `stop()` antes.

**1. Alertas, com alerta aberto.**
Precisa de um veículo real com baseline já construída e depois alguma leitura
fora do padrão. Quanto tempo: o §12.4 exige 100 amostras por
`(parâmetro, contexto)`, e o agendador roda com ciclo de 200 ms — PID de
prioridade alta a cada ciclo, média a cada 5 ciclos (1 s), baixa a cada 30
(6 s). No papel são ~20 s para um PID alta e ~100 s para um média como a
temperatura de arrefecimento; na prática um ELM327 real sustenta 5–15
consultas/s no total (§10), então conte alguns minutos de motor ligado *em cada
contexto* — e lembre que trocar de contexto (parar, andar na cidade, pegar
estrada) recomeça a contagem daquele contexto do zero. Estado do app: conectado ao adaptador, aba
**Alertas**, com pelo menos um card na seção de abertos. Se o carro estiver
saudável, o caminho mais fácil de provocar um alerta legítimo é dirigir num
regime que a baseline não viu (subida longa, ar-condicionado no máximo parado).

**2. Lista de DTCs, com código presente.**
Precisa de um veículo com a luz de injeção acesa, ou de um DTC pendente. Estado
do app: conectado, aba **Falhas**, com pelo menos um código na lista. Vale
capturar também o **detalhe do DTC** (toque no código) — mostra o freeze frame,
que é RF07 e não tem captura nenhuma ainda. Se o carro não tiver falha, não force
nada: um scanner comercial em cima do mesmo veículo com falha, lado a lado, é
melhor evidência ainda (é para isso que serve o modo de validação).

**3. Viagens e detalhe da viagem.**
Não adianta tentar no aparelho como está: enquanto ninguém chamar `stop()`,
nenhuma sessão encerra em nenhum dispositivo. É correção de código, não de
captura. Depois de corrigido, o estado é: conectado, rodar uma viagem curta,
encerrar a sessão, aba **Viagens** (lista com distância e consumo médio) e
tocar numa viagem (detalhe com os gráficos e os botões de exportar CSV/JSON,
que são RF20).

**Extra, se der.** O **modo direção** (ícone de velocímetro no canto superior
direito do painel) não foi capturado porque exige toque duplo para sair e é
mais fácil de fotografar com o carro parado. É o item 18 do §17.

## Uma observação de interface

No painel ao vivo, o rótulo da baseline sai como `MÉD PARADOFRIO 780` — o nome
do enum (`paradoFrio`) em maiúsculas, sem o espaço. As telas de alerta e de
detalhe de parâmetro já resolvem isso e escrevem só `PARADO`.
