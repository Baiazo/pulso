# Evidências — capítulo de Resultados e Discussões

> ## ⚠ Tudo aqui é simulado
>
> **Nenhum dado deste diretório veio de um veículo real.** O projeto ainda não
> foi testado em carro. Toda leitura, baseline e anomalia foi produzida pelo
> simulador `MockVehicle` / `MockTransport` (§13 do `PROJETO-OBD-II.md`), e
> toda sessão está gravada no banco com `origem = "simulado"` — o mesmo campo
> que o app usa para distinguir coleta simulada de coleta real (RF21). As
> capturas de tela vêm de um emulador Android, com o app em modo demonstração.
>
> Qualquer número citado no TCC a partir daqui precisa vir com essa ressalva.

## O que tem em cada arquivo

| arquivo | o que é |
|---|---|
| [`flutter_test.txt`](flutter_test.txt) | Saída completa e sem edição de `flutter test`. 331 testes, todos passando. |
| [`resumo_testes.md`](resumo_testes.md) | Total, contagem por diretório de `test/`, o que cada arquivo cobre, e cobertura por camada (RNF07). |
| [`deteccao.md`](deteccao.md) | O experimento de detecção: `normal` × `superaquecimento`, baselines, anomalias, o defeito de piso de σ encontrado e corrigido (com antes/depois), e o falso positivo que resta. |
| [`contexto_comparacao.md`](contexto_comparacao.md) | Contexto operacional: regra fixa do §12.2 × agrupamento por veículo (k-means), nas mesmas quatro sessões — baselines, pares abaixo do mínimo, verdadeiro × falso positivo, detecção do superaquecimento, falso positivo do catalisador, e o antes/depois da correção do primeiro ciclo. |
| [`rnf06.md`](rnf06.md) | Medição do footprint de uma sessão de 1 h contra a meta de ~50 MB. |
| [`requisitos.md`](requisitos.md) | Os 34 RF/RNF cruzados com `lib/` e `test/`: onde estão implementados e se há teste. |
| [`sessoes/`](sessoes/) | As quatro sessões simuladas com a regra fixa do §12.2, em CSV (leituras) e JSON (sessão + baselines + anomalias), mais `antes_correcao_piso.json` com o estado anterior à correção do §12.4. |
| [`sessoes/agrupamento/`](sessoes/agrupamento/) | As mesmas quatro sessões com o contexto por agrupamento (variáveis de demanda), mais `<perfil>.modelo.json` com o modelo treinado, a ativação e quanto de cada sessão caiu de volta na regra. |
| [`sessoes/agrupamento_ect/`](sessoes/agrupamento_ect/) | Idem, na variante secundária que inclui a temperatura de arrefecimento no agrupamento. |
| [`sessoes/regra_antes_correcao_primeiro_ciclo/`](sessoes/regra_antes_correcao_primeiro_ciclo/) | A regra fixa antes da correção do primeiro ciclo de amostragem — é onde estão os 7 pares "nunca avaliados" do perfil `rodovia`. |
| [`telas/`](telas/) | Capturas do app rodando no emulador. |
| [`logs/`](logs/) | Evidência bruta: `lcov.info` da cobertura e o log da falha do serviço em primeiro plano. |

## Como reproduzir

Tudo é determinístico: nenhum dos geradores usa `DateTime.now()`, e os UUID
que o app gera aleatoriamente (§2.1) saem, no gerador de sessões, de um
gerador com semente fixa — até essa mudança eles eram a única coisa que fazia
o `.json` exportado mudar entre execuções. O agrupamento por k-means não usa
número aleatório nenhum (inicialização determinística). Rodar de novo produz
byte a byte os mesmos `.csv`, `.json` e `.modelo.json`, com duas ressalvas: os
instantes saem na hora local da máquina, sem fuso, então outro fuso escreve
outros bytes; e `log_geracao.txt` traz tempos de execução medidos.

```bash
flutter test --reporter expanded > evidencias/flutter_test.txt 2>&1
```

```bash
flutter test tool/gerar_sessoes.dart
```

```bash
flutter test tool/gerar_sessoes.dart --dart-define=CONTEXTO=agrupamento
```

```bash
flutter test tool/gerar_sessoes.dart --dart-define=CONTEXTO=agrupamento_ect
```

```bash
dart run tool/comparar_contexto.dart
```

```bash
dart run tool/gerar_relatorio_deteccao.dart
```

```bash
flutter test tool/medir_rnf06.dart
```

Rode um de cada vez: dois `flutter test` simultâneos disputam
`build/native_assets/windows/sqlite3.dll` no Windows e o segundo falha antes
de começar. (Para rodar os três braços em paralelo, use uma cópia do projeto
para cada um — cada cópia tem seu próprio `build/`.) Cada geração das sessões
leva ~12 min; a medição do RNF06, alguns minutos.

Nenhum desses scripts vive em `lib/`, e nada em `lib/` os importa.

O código do aplicativo foi alterado, primeiro, para corrigir um defeito que a
evidência encontrou. O piso de desvio padrão do
§12.4 estava especificado abaixo do passo de quantização de 15 dos 23 PIDs —
ver a seção 7 de [`deteccao.md`](deteccao.md). A correção tocou
`lib/data/obd/pids/pid_definition.dart`, `lib/data/obd/pids/pid_catalog.dart` e
`lib/domain/analysis/zscore_detector.dart`, mais seis testes novos em
`test/analysis/zscore_detector_test.dart`. Os números deste diretório são todos
posteriores a ela; o estado anterior está preservado em
[`sessoes/antes_correcao_piso.json`](sessoes/antes_correcao_piso.json).

Depois, mais duas vezes, ambas documentadas em
[`contexto_comparacao.md`](contexto_comparacao.md):

- **Correção do primeiro ciclo** (`SamplingScheduler`, commit 11399af). No
  primeiro ciclo de cada sessão, os PIDs lidos antes de `vehicle_speed` eram
  classificados com os valores iniciais do agendador (0 km/h, 90 °C). Era isso
  — e não o veículo andar só em rodovia — que criava os 7 pares com n = 11 no
  perfil `rodovia`. O estado anterior está em
  [`sessoes/regra_antes_correcao_primeiro_ciclo/`](sessoes/regra_antes_correcao_primeiro_ciclo/).
- **Contexto por agrupamento, atrás de uma opção.** O k-means por veículo
  (`lib/domain/analysis/context_clustering.dart`) entra em operação depois de
  3 sessões com dados, migra o histórico para os grupos, e a regra do §12.2
  continua disponível e é o padrão. As sessões de `sessoes/` continuam sendo a
  regra; as do agrupamento ficam em subdiretórios próprios.

## O caminho que as sessões exercitam

Cada leitura percorre a mesma pilha que percorreria com um adaptador de
verdade no conector do carro:

```
MockVehicle (física)
  → MockTransport      valor → bytes do PID (SAE J1979)
  → "fio"              resposta hexadecimal, com eco e prompt
  → Elm327Client       fila serial, timeout (§7.2)
  → response_parser    limpa eco/cabeçalho, agrupa frames
  → pid_decoder        bytes → unidade de engenharia
  → ContextTracker     §12.2 (regra) ou agrupamento, conforme CONTEXTO
  → AnalysisEngine     Welford, Z-score, debounce, EWMA
  → session_export_formatter (RF20)
```

Isso importa por dois motivos. É a camada com mais risco de divergir num
veículo real, e uma evidência que a pulasse não diria nada sobre ela. E o
valor volta **quantizado** pela resolução do PID — foi exatamente isso que
revelou o defeito do `fuel_level` descrito abaixo, invisível quando o valor
contínuo do modelo era injetado direto no pipeline.

O tempo é sintético: o `MockTransport` recebe um relógio injetado, que o
script adianta de 1 s por amostra. A latência simulada do adaptador é zerada,
o que também elimina o único uso de `Random` do transporte.

## As quatro sessões

Cada perfil roda sobre um veículo próprio, com histórico próprio. São onze
sessões de 900 amostras a 1 Hz por perfil (~15 min de tempo simulado cada):

- **8 sessões de aquecimento**, com o perfil de referência, só para construir
  a baseline. São oito por causa do contexto mais escasso do conjunto: no
  perfil `urbano` o veículo só fica parado com o motor frio em ~4% da sessão,
  então `parado_frio` acumula ~36 amostras por sessão. Oito sessões levam esse
  pior caso a ~290 — acima do mínimo de 100 que o §12.4 exige antes de avaliar
  qualquer coisa. Os contextos dominantes passam de 4.000.
- **3 sessões de avaliação**, com o perfil alvo. A terceira é a exportada. São
  três porque o detector de tendência (§12.5) só registra anomalia depois de
  três sessões consecutivas desviadas.

Para `superaquecimento`, a referência é `normal`: a baseline representa o
histórico saudável do veículo, e a anomalia é o afastamento dela — que é como
o app funciona em campo. **Consequência importante para a leitura do
resultado:** o que está medido é detecção *com histórico prévio acumulado*, e
não em partida fria, com a baseline ainda em construção. A seção 2 de
[`deteccao.md`](deteccao.md) delimita isso.

| perfil | leituras na sessão exportada | contextos | anomalias |
|---|--:|---|--:|
| `normal` | 21.600 | `parado_frio` 360 · `parado_quente` 540 | 26 |
| `urbano` | 22.407 | `urbano` 807 · `parado_frio` 36 · `parado_quente` 57 | 62 |
| `rodovia` | 22.500 | `rodovia` 900 | 72 |
| `superaquecimento` | 21.600 | `parado_frio` 155 · `parado_quente` 745 | 1.393 |

O CSV e o JSON de cada uma saem dos mesmos formatadores que o botão de
exportar viagem do app usa (`lib/domain/export/session_export_formatter.dart`,
RF20), sem nenhum campo a mais — inclusive o JSON tem exatamente as três
chaves de topo que o app produz (`sessao`, `baselines`, `anomalias`).

## O resumo do que as evidências mostram

**A detecção funciona no que se propõe.** O superaquecimento é pego em
`coolant_temp` e `engine_oil_temp` — exatamente os dois parâmetros que a falha
move — com escore-padrão chegando a 8,41 (crítico), e o detector de tendência
dispara nesses dois e em nenhum outro perfil.

**Um defeito de especificação foi encontrado e corrigido.** O piso de σ do
§12.4 estava declarado **abaixo do passo de quantização em 15 dos 23 PIDs**,
incluindo `coolant_temp`, que é um dos sete pisos escritos à mão. Consequência
medida: `fuel_level` produzia falso positivo crítico e permanente (|z| = 7,84,
356 ocorrências numa sessão), porque sua baseline chegava a σ = 0 depois da
quantização e a guarda de contaminação do §12.5 então a congelava. O pior caso
nem era esse — `fuel_pressure` estava 60× fora, latente.

O piso passou a ser `max(piso declarado, resolution)`, com `resolution`
declarado em `PidDefinition` ao lado da fórmula de decodificação de que deriva.
Depois da correção o falso positivo sumiu dos quatro perfis, a baseline
descongelou (n de 1.980 para 5.940, σ de 0 para 0,18) e **a detecção do
superaquecimento ficou idêntica**: as mesmas 580 ocorrências, o mesmo |z|
máximo de 8,41, as mesmas duas anomalias de tendência. Antes/depois completo na
seção 7 de [`deteccao.md`](deteccao.md).

**Resta um falso positivo, de outra natureza.** `catalyst_temp_b1s1` continua
disparando nos quatro perfis, na fase de aquecimento do catalisador e sempre
*abaixo* da média. Não é problema de piso: o contexto operacional (§12.2) é
classificado só por velocidade e temperatura de arrefecimento, e não sabe que o
catalisador ainda está frio, então as leituras de partida caem no mesmo balde
estatístico das de regime. Na regra, esse não foi corrigido. O agrupamento com
tempo desde a partida o reduz (391 → 84 ocorrências somando os quatro perfis),
mas atrasa a primeira detecção do superaquecimento de 320 s para 450 s — os
números estão em [`contexto_comparacao.md`](contexto_comparacao.md).

**RNF06 é atendido: 19,53 MB medidos contra a meta de 50 MB** no cenário
literal do requisito (todos os PIDs a 2 Hz por 1 h), 11,15 MB no regime que o
app de fato usa. A margem é de ~2,6×, não é ilimitada — extrapolando a taxa, o
teto chegaria em ~2,6 h de coleta contínua no regime literal e ~4,5 h no real.
Método, os três cenários e as ressalvas em [`rnf06.md`](rnf06.md).

**Três defeitos apareceram ao rodar o app**, registrados em vez de corrigidos
(o escopo era gerar evidência, não mexer no aplicativo):

1. **RF06** — `decodeDtc` reduz os bits 5–4 do byte A a um booleano, então os
   dígitos 2 e 3 do código somem: `2196` decodifica como `P1196` em vez de
   `P2196`, e `2100` e `3100` colidem ambos em `P1100`. As faixas genéricas
   P2xxx/P3xxx ficam inalcançáveis.
2. **RF17** — nada na interface chama `ActiveSessionController.stop()`, então
   nenhuma sessão é encerrada, a lista de viagens fica sempre vazia e a tela de
   detalhe da viagem é inalcançável pela navegação.
3. **RNF10** — o serviço em primeiro plano não sobe no modo demonstração: a
   partir da API 34, o tipo `connectedDevice` exige uma permissão de Bluetooth
   concedida em runtime, e o caminho simulado nunca pede nenhuma. O serviço
   entra em laço de reinício a cada 5 s. Reprodução completa em
   [`logs/rnf10_foreground_service.md`](logs/rnf10_foreground_service.md).

Os três estão detalhados em [`requisitos.md`](requisitos.md).
