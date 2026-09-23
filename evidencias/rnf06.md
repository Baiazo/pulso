# RNF06 — footprint de uma sessão de 1 h

> **Requisito:** "uma sessão de 1 h a 2 Hz não deve ocupar mais que ~50 MB".
>
> **Medido: 19.53 MB** no cenário literal do requisito, 39.1% da meta — atende, com margem de 2.6× dentro da janela de 1 h que o requisito define.
>
> **Dados simulados.** A sessão é do simulador `MockVehicle` (§13), não de um veículo real. O que está sendo medido, porém, é o esquema do banco e o volume de linhas — e esses não mudam com a origem do dado.

## Como foi medido

Por `tool/medir_rnf06.dart`, com `flutter test tool/medir_rnf06.dart`. Não é estimativa por regra de três: cada cenário abre um arquivo SQLite em disco (`NativeDatabase(File(...))`, não `NativeDatabase.memory()`), roda 1 h de tempo simulado, fecha o banco e mede o arquivo com `File.lengthSync()`.

As linhas passam pelo caminho real e completo:

- as leituras são consultadas via `Elm327Client.readPid` sobre `MockTransport`, com relógio injetado e latência zerada — mesma pilha de codificação, parsing e decodificação de `gerar_sessoes.dart`;
- os únicos ajustes em relação à configuração de produção são `PRAGMA synchronous = OFF` e `PRAGMA journal_mode = MEMORY`, que tiram o `fsync` e o journal em disco do caminho de escrita. Eles mudam o que acontece se faltar energia no meio da coleta, **não** quais páginas vão parar no arquivo — e é só o arquivo que está sendo medido. Sem eles a medição levaria mais de uma hora de relógio para simular uma hora de coleta, porque o motor de análise abre várias transações implícitas por leitura;
- são gravadas por `LocalReadingRepository.record`, com o UUID e o índice composto `(session_id, pid_key, ts)` do §11;
- passam pelo `AnalysisEngine`, então as linhas de `baselines` e `anomalies` que ele cria também entram na conta, assim como as leituras derivadas `consumo_lh`/`consumo_kml` (§12.7).

O perfil é `urbano` — o pior caso de volume entre os quatro, porque o veículo se move e portanto o motor deriva `consumo_kml` além de `consumo_lh`, duas linhas extras por leitura de `fuel_rate` em vez de uma.

## Resultado

| cenário | leituras | quadros brutos | baselines | anomalias | arquivo | após `VACUUM` | bytes/leitura | % da meta |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| A · 2 Hz em todos os PIDs | 179255 | 0 | 73 | 0 | **19.53 MB** | 19.01 MB | 114 | 39.1% |
| B · regime real do app (§10) | 104027 | 0 | 67 | 197 | **11.15 MB** | 10.81 MB | 112 | 22.3% |
| C · regime real + modo de validação | 104027 | 97203 | 67 | 197 | **17.83 MB** | 17.49 MB | 180 | 35.7% |

**A · 2 Hz em todos os PIDs** — Leitura literal do RNF06: todos os PIDs suportados amostrados a 2 Hz durante 1 h.

- 179328 linhas no total, 19.53 MB em disco (nenhum arquivo lateral sobrou depois de fechar o banco).
- Tempo de execução: 363s de relógio para 1 h simulada.

**B · regime real do app (§10)** — O que o `SamplingScheduler` de fato faz: ciclo de 200 ms, PIDs de prioridade alta a cada ciclo, média a cada 5, baixa a cada 30.

- 104291 linhas no total, 11.15 MB em disco (nenhum arquivo lateral sobrou depois de fechar o banco).
- Tempo de execução: 173s de relógio para 1 h simulada.

**C · regime real + modo de validação** — Igual ao B, com o modo de validação (RF22) ligado a sessão inteira: um `raw_frame` gravado por consulta.

- 201494 linhas no total, 17.83 MB em disco (nenhum arquivo lateral sobrou depois de fechar o banco).
- Tempo de execução: 253s de relógio para 1 h simulada.

## Leitura do resultado

**O requisito é atendido.** No cenário literal — todos os PIDs do catálogo a 2 Hz por 1 h, mais as leituras de consumo que o motor deriva (§12.7) — a sessão ocupa 19.53 MB contra a meta de 50 MB, ou 39.1% dela.

**Mas a margem é de 2.6×, não é ilimitada.** O RNF06 fixa a janela em 1 h, e nessa janela sobra espaço. Extrapolando a taxa medida, o teto de 50 MB seria alcançado em ~2.6 h de coleta contínua no regime literal, ~4.5 h no regime real do app e ~2.8 h com o modo de validação ligado. Uma viagem longa de estrada cabe nessas faixas, então a folga existe, mas não é o tipo de folga que dispensa política de retenção — ela só não é problema dentro do recorte que o requisito define.

**O regime real do app é mais leve.** O rodízio por prioridade do §10 grava 104027 linhas em 1 h (11.15 MB), contra 179255 do cenário literal: só os quatro PIDs de prioridade alta são lidos a cada ciclo; os de média entram a cada 5 ciclos e os de baixa a cada 30.

**O modo de validação é o que pesa.** Com ele ligado a sessão inteira, o mesmo regime salta para 17.83 MB — 1.6× o cenário B — por causa das 97203 linhas de `raw_frames`, que guardam o texto bruto do comando e da resposta. Continua abaixo dos 50 MB (35.7% da meta), mas é a única via pela qual o requisito se aproximaria do limite. A decisão de projeto de só gravar `raw_frames` com o modo de validação ligado (`active_session_controller.dart`) é o que segura esse custo.

O custo por leitura fica em torno de 114 bytes. Boa parte disso não é o dado: a tabela `readings` guarda um `uuid` de 36 caracteres por linha (campo de sincronização da Fase 2, §11) e mantém o índice composto `(session_id, pid_key, ts)`. O valor em si são 8 bytes.

## Ressalvas

- **Uma sessão, não o banco inteiro.** O RNF06 fala de uma sessão, e é isso que está medido: cada cenário parte de um arquivo novo. O banco no aparelho acumula sessões, e não há política de retenção nem purga em `lib/` — o crescimento ao longo de meses não está coberto nem pelo requisito nem por esta medição.
- **Sem fragmentação de uso prolongado.** A coluna `após VACUUM` mostra o piso do que o dado ocupa; a diferença para o arquivo medido é a folga que o SQLite mantém. Num banco que já sofreu remoções a diferença seria maior.
- **O número de anomalias afeta o total.** O perfil `urbano` gera 197 anomalias em 1 h no regime real; um veículo com defeito ativo gravaria mais linhas. O peso é pequeno perto de `readings`, mas não é zero.
