# Contexto operacional — regra fixa × agrupamento

> **Dados simulados.** Nenhuma medição deste documento veio de um veículo real. As sessões foram produzidas pelo simulador `MockVehicle` (§13) e gravadas com origem `"simulado"`, como o app marca qualquer coleta que não venha de hardware (RF21).

Gerado por `tool/comparar_contexto.dart` a partir dos arquivos de `evidencias/sessoes/`, exportados por `tool/gerar_sessoes.dart` com os mesmos formatadores do botão de exportar viagem (RF20). Nenhum número nem conclusão deste relatório foi digitado à mão: rodar de novo sobre outros dados muda o texto junto.

## 1. O que está sendo comparado

O contexto operacional decide em qual baseline `(parâmetro, contexto)` cada leitura entra (§12.2). A regra fixa usa quatro compartimentos (velocidade e temperatura de arrefecimento); o agrupamento aprende os compartimentos de cada veículo por k-means depois de 3 sessões encerradas, migra o histórico para eles e deixa a regra como recurso quando um ponto é novidade para o modelo ou falta uma variável. Todo o resto — simulador, sessões, ordem de leitura, detector — é o mesmo nos braços.

| braço | classificador | arquivos | situação |
|---|---|---|---|
| regra (antes da correção do 1º ciclo) | regra fixa do §12.2, gerada antes do commit que classifica o contexto só depois de ler velocidade e arrefecimento — preservada para o antes/depois | `evidencias/sessoes/regra_antes_correcao_primeiro_ciclo/` | 4 de 4 perfis |
| regra | regra fixa do §12.2, gerador atual (`CONTEXTO=regra`, o padrão) | `evidencias/sessoes/` | 4 de 4 perfis |
| agrupamento | k-means por veículo sobre as variáveis de demanda (`clusterFeaturesDemanda`), `CONTEXTO=agrupamento` | `evidencias/sessoes/agrupamento/` | 4 de 4 perfis |
| agrupamento + ECT | variante secundária, declarada antes dos resultados: as mesmas variáveis mais a temperatura de arrefecimento (`clusterFeaturesComEct`), `CONTEXTO=agrupamento_ect` | `evidencias/sessoes/agrupamento_ect/` | 4 de 4 perfis |

Perfis: `normal`, `urbano`, `rodovia`, `superaquecimento`. Cada perfil roda num veículo próprio, com as sessões de aquecimento da referência e depois as de avaliação do perfil; a última é a exportada. O perfil `superaquecimento` usa `normal` como referência: a baseline é o histórico saudável do veículo.

**Verdadeiro e falso positivo.** A falha de `superaquecimento` move exatamente `coolant_temp` e `engine_oil_temp` (o simulador deriva o óleo do arrefecimento). Nesse perfil, só anomalia desses dois é verdadeiro positivo (VP); qualquer outro parâmetro acusado é falso positivo (FP). Nos perfis sem defeito, toda anomalia é FP. Pontual (Z-score, §12.4) e tendência (EWMA, §12.5) são contados à parte.

**Instantes** são segundos desde `iniciada_em` da sessão exportada. O app grava os instantes sem fuso; aqui eles são lidos como UTC, para a diferença não depender do fuso da máquina que roda o script.

## 2. Hipóteses registradas antes de rodar

Escritas antes de existir qualquer resultado do agrupamento, e mantidas aqui como texto fixo para que o resultado seja lido contra elas — não o contrário. A variante `agrupamento_ect` também foi declarada antes, como secundária: mede o efeito de pôr a temperatura de arrefecimento no agrupamento, não substitui o conjunto principal.

1. **Sessões de 900 s ficam inteiras no aquecimento.** Nenhuma sessão dura o bastante para o tempo desde a partida chegar ao teto da variável; toda leitura carrega a fase de aquecimento como coordenada.
2. **No perfil `normal`, velocidade, rotação e carga são constantes**, e o agrupamento deve fatiar o tempo desde a partida: os grupos serão fases do aquecimento, não regimes de condução.
3. **A fatia fria deve ter σ grande para o catalisador.** O grupo do começo da sessão junta o catalisador a 22 °C e subindo; o desvio padrão dessa baseline fica grande, e o detector fica cego a um catalisador frio de verdade.
4. **A detecção do superaquecimento pode mudar de instante**, porque o σ do arrefecimento na fatia em que a falha cai muda em relação ao σ de `parado_quente` da regra.

## 3. Resultado

Conclusões derivadas das tabelas das seções seguintes.

### 3.1 Detecção do superaquecimento

- **O agrupamento PIOROU a detecção da falha.** Contra a regra: `coolant_temp` — 1ª anomalia pontual aos 450 s contra 320 s (130 s mais tarde), sem 1ª pontual atenção (a regra teve aos 320 s), sem 1ª pontual sério (a regra teve aos 361 s); `engine_oil_temp` — 1ª anomalia pontual aos 450 s contra 320 s (130 s mais tarde), sem 1ª pontual atenção (a regra teve aos 320 s), sem 1ª pontual sério (a regra teve aos 361 s). Houve critério com número melhor (`coolant_temp` — 1ª pontual crítico aos 450 s contra 500 s (50 s mais cedo), maior |z| pontual 12.78 contra 8.41; `engine_oil_temp` — 1ª pontual crítico aos 450 s contra 500 s (50 s mais cedo), maior |z| pontual 12.78 contra 8.41); fica registrado por completude e não muda o veredito: bastou um critério pior.
- **A variante com arrefecimento (`agrupamento_ect`) PIOROU a detecção da falha.** Contra a regra: `coolant_temp` — 1ª anomalia pontual aos 328 s contra 320 s (8 s mais tarde), 1ª pontual atenção aos 328 s contra 320 s (8 s mais tarde); `engine_oil_temp` — 1ª anomalia pontual aos 328 s contra 320 s (8 s mais tarde), 1ª pontual atenção aos 328 s contra 320 s (8 s mais tarde). Houve critério com número melhor (`coolant_temp` — 1ª pontual sério aos 346 s contra 361 s (15 s mais cedo), 1ª pontual crítico aos 441 s contra 500 s (59 s mais cedo), maior |z| pontual 9.43 contra 8.41; `engine_oil_temp` — 1ª pontual sério aos 346 s contra 361 s (15 s mais cedo), 1ª pontual crítico aos 441 s contra 500 s (59 s mais cedo), maior |z| pontual 9.43 contra 8.41); fica registrado por completude e não muda o veredito: bastou um critério pior.

Critérios, por parâmetro da falha: se foi detectado; instante da primeira anomalia e da primeira de cada severidade; maior |z| pontual (com duas casas, a precisão da tabela); e se houve anomalia de tendência. Qualquer um pior basta para "piorou".

### 3.2 Falso positivo

- **agrupamento — `catalyst_temp_b1s1`:** `normal` diminuiu (26 → 19); `urbano` diminuiu (62 → 23); `rodovia` diminuiu (72 → 23); `superaquecimento` diminuiu (231 → 19). No total dos 4 perfis comparados, o falso positivo do catalisador **diminuiu** (391 → 84 ocorrências).
- **agrupamento — falso positivo de qualquer parâmetro:** **diminuiu** (391 → 84, somando `normal`, `urbano`, `rodovia`, `superaquecimento`). Nenhum parâmetro passou a ser acusado que a regra não acusava.
- **agrupamento + ECT — `catalyst_temp_b1s1`:** `normal` aumentou (26 → 29); `urbano` diminuiu (62 → 31); `rodovia` diminuiu (72 → 29); `superaquecimento` diminuiu (231 → 185). No total dos 4 perfis comparados, o falso positivo do catalisador **diminuiu** (391 → 274 ocorrências).
- **agrupamento + ECT — falso positivo de qualquer parâmetro:** **diminuiu** (391 → 275, somando `normal`, `urbano`, `rodovia`, `superaquecimento`). Parâmetros acusados pelo agrupamento + ECT e não pela regra no mesmo perfil: `run_time_since_start` — falso positivo **novo**, criado pelo agrupamento.

O veredito do catalisador compara o número de ocorrências (anomalias registradas do PID na sessão exportada) com o da regra no mesmo perfil. Janela e maior |z| estão na seção 7.

### 3.3 Pares `(parâmetro, contexto)` abaixo do mínimo

- **Regra antes × depois da correção do 1º ciclo:** `rodovia`: 7 antes, 0 depois (7 sumiram, 0 surgiram). A explicação está na seção 8.
- **agrupamento:** `normal` 0 contra 0 na regra; `urbano` 0 contra 0 na regra; `rodovia` 0 contra 0 na regra; `superaquecimento` 0 contra 0 na regra.
- **agrupamento + ECT:** `normal` 0 contra 0 na regra; `urbano` 0 contra 0 na regra; `rodovia` 0 contra 0 na regra; `superaquecimento` 0 contra 0 na regra.

### 3.4 As hipóteses contra os dados

- **H1 (aquecimento).** Duração das sessões exportadas: 900 s. Maior `run_time_since_start` lido nos CSV: 899.0 s. Teto declarado da variável: 1200.0 s; teto efetivo gravado no modelo (o menor entre o declarado e o maior valor do treino): 899.0 s. **Confirmada:** nenhuma leitura chega ao teto declarado; a sessão inteira está dentro da fase que o tempo desde a partida distingue.
- **H2 (perfil `normal` fatiado pelo tempo).** Na sessão exportada do perfil `normal`: `vehicle_speed` 0.0–0.0, `engine_rpm` 765.0–795.0, `engine_load` 18.4–20.0.
  - agrupamento: k = 2; afastamento máximo entre centróides por variável, em unidades normalizadas (as que o k-means enxerga): `vehicle_speed` 0.00 (0.0 na unidade do PID), `engine_rpm` 0.00 (0.1 na unidade do PID), `engine_load` 0.00 (0.0 na unidade do PID), `run_time_since_start` 1.50 (450.0 na unidade do PID). Variável que mais separa os grupos: `run_time_since_start`. **Confirmada.**
  - agrupamento + ECT: k = 2; afastamento máximo entre centróides por variável, em unidades normalizadas (as que o k-means enxerga): `vehicle_speed` 0.00 (0.0 na unidade do PID), `engine_rpm` 0.00 (0.1 na unidade do PID), `engine_load` 0.00 (0.0 na unidade do PID), `run_time_since_start` 1.50 (450.0 na unidade do PID), `coolant_temp` 1.53 (30.6 na unidade do PID). Variável que mais separa os grupos: `coolant_temp`. **Refutada nesta variante:** o corte principal não é o tempo desde a partida.
- **H3 (σ do catalisador na fatia fria).**
  - agrupamento: `g1_0` (674.5 s) μ = 419.5, σ = 0.60, n = 4843; `g1_1` (224.5 s) μ = 347.7, σ = 88.11, n = 4832. Na regra, `parado_frio`: μ = 321.8, σ = 101.83. **Confirmada:** a fatia fria (`g1_1`) tem o maior σ do catalisador; ali uma leitura só vira anomalia a mais de 3σ = 264.3 °C da média do grupo.
  - agrupamento + ECT: `g1_0` (172.5 s) μ = 318.1, σ = 102.21, n = 3806; `g1_1` (622.5 s) μ = 418.9, σ = 1.58, n = 5831. Na regra, `parado_frio`: μ = 321.8, σ = 101.83. **Confirmada:** a fatia fria (`g1_0`) tem o maior σ do catalisador; ali uma leitura só vira anomalia a mais de 3σ = 306.6 °C da média do grupo.
- **H4 (instante da detecção).**
  - agrupamento: `coolant_temp`: regra 320 s em `parado_quente` com σ = 5.25; agrupamento 450 s em `g1_0` com σ = 3.36 · `engine_oil_temp`: regra 320 s em `parado_quente` com σ = 5.25; agrupamento 450 s em `g1_0` com σ = 3.36. **Confirmada: o instante mudou.** Se para melhor ou pior, é o veredito da seção 3.1.
  - agrupamento + ECT: `coolant_temp`: regra 320 s em `parado_quente` com σ = 5.25; agrupamento + ECT 328 s em `g1_1` com σ = 5.57 · `engine_oil_temp`: regra 320 s em `parado_quente` com σ = 5.25; agrupamento + ECT 328 s em `g1_1` com σ = 5.57. **Confirmada: o instante mudou.** Se para melhor ou pior, é o veredito da seção 3.1.

## 4. Baselines criadas e pares abaixo do mínimo

Baselines `(parâmetro, contexto)` do veículo ao fim das sessões, como exportadas. Nos braços de agrupamento, as baselines da regra ficam intactas depois da ativação (o recurso por novidade ou falta de dado depende delas), então o total é regra + grupo. Um par abaixo de `minSamplesForEvaluation = 100` (conferido contra `lib/domain/analysis/zscore_detector.dart`) nunca é avaliado (§12.4, guarda 1): é um compartimento em que o detector está cego.

| perfil | medida | regra (antes da correção do 1º ciclo) | regra | agrupamento | agrupamento + ECT |
|---|---|--:|--:|--:|--:|
| `normal` | baselines | 48 | 48 | 96 | 96 |
|  | em contexto da regra | 48 | 48 | 48 | 48 |
|  | em grupo do agrupamento | 0 | 0 | 48 | 48 |
|  | abaixo de 100 | 0 | 0 | 0 | 0 |
| `urbano` | baselines | 73 | 73 | 123 | 123 |
|  | em contexto da regra | 73 | 73 | 73 | 73 |
|  | em grupo do agrupamento | 0 | 0 | 50 | 50 |
|  | abaixo de 100 | 0 | 0 | 0 | 0 |
| `rodovia` | baselines | 32 | 25 | 75 | 75 |
|  | em contexto da regra | 32 | 25 | 25 | 25 |
|  | em grupo do agrupamento | 0 | 0 | 50 | 50 |
|  | abaixo de 100 | 7 | 0 | 0 | 0 |
| `superaquecimento` | baselines | 48 | 48 | 96 | 96 |
|  | em contexto da regra | 48 | 48 | 48 | 48 |
|  | em grupo do agrupamento | 0 | 0 | 48 | 48 |
|  | abaixo de 100 | 0 | 0 | 0 | 0 |

Quais são os pares abaixo do mínimo:

- `rodovia` · regra (antes da correção do 1º ciclo): `coolant_temp@parado_frio` (n = 11), `engine_load@parado_quente` (n = 11), `engine_rpm@parado_frio` (n = 11), `fuel_pressure@parado_frio` (n = 11), `intake_map@parado_frio` (n = 11), `long_fuel_trim_1@parado_frio` (n = 11), `short_fuel_trim_1@parado_frio` (n = 11)

## 5. Anomalias: verdadeiro × falso positivo

Anomalias registradas na sessão exportada. VP só existe no perfil `superaquecimento` e só para `coolant_temp` e `engine_oil_temp`.

| perfil | medida | regra (antes da correção do 1º ciclo) | regra | agrupamento | agrupamento + ECT |
|---|---|--:|--:|--:|--:|
| `normal` | total | 26 | 26 | 19 | 29 |
|  | VP pontual | 0 | 0 | 0 | 0 |
|  | VP tendência | 0 | 0 | 0 | 0 |
|  | FP pontual | 26 | 26 | 19 | 29 |
|  | FP tendência | 0 | 0 | 0 | 0 |
|  | parâmetros com FP | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` |
| `urbano` | total | 62 | 62 | 23 | 31 |
|  | VP pontual | 0 | 0 | 0 | 0 |
|  | VP tendência | 0 | 0 | 0 | 0 |
|  | FP pontual | 62 | 62 | 23 | 31 |
|  | FP tendência | 0 | 0 | 0 | 0 |
|  | parâmetros com FP | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` |
| `rodovia` | total | 72 | 72 | 23 | 29 |
|  | VP pontual | 0 | 0 | 0 | 0 |
|  | VP tendência | 0 | 0 | 0 | 0 |
|  | FP pontual | 72 | 72 | 23 | 29 |
|  | FP tendência | 0 | 0 | 0 | 0 |
|  | parâmetros com FP | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` |
| `superaquecimento` | total | 1393 | 1393 | 923 | 1328 |
|  | VP pontual | 1160 | 1160 | 900 | 1136 |
|  | VP tendência | 2 | 2 | 4 | 6 |
|  | FP pontual | 231 | 231 | 19 | 184 |
|  | FP tendência | 0 | 0 | 0 | 2 |
|  | parâmetros com FP | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1` | `catalyst_temp_b1s1`, `run_time_since_start` |

Por parâmetro, contexto e tipo, cada braço:

| perfil | braço | parâmetro | contexto | tipo | VP/FP | ocorrências | janela | maior \|z\| |
|---|---|---|---|---|---|--:|--:|--:|
| `normal` | regra (antes da correção do 1º ciclo) | `catalyst_temp_b1s1` | `parado_quente` | pontual | FP | 26 | 364–389 s | 4.27 |
| `normal` | regra | `catalyst_temp_b1s1` | `parado_quente` | pontual | FP | 26 | 364–389 s | 4.27 |
| `normal` | agrupamento | `catalyst_temp_b1s1` | `g1_0` | pontual | FP | 8 | 454–461 s | 3.50 |
| `normal` | agrupamento | `catalyst_temp_b1s1` | `g1_1` | pontual | FP | 11 | 4–14 s | 3.48 |
| `normal` | agrupamento + ECT | `catalyst_temp_b1s1` | `g1_1` | pontual | FP | 29 | 350–378 s | 4.36 |
| `urbano` | regra (antes da correção do 1º ciclo) | `catalyst_temp_b1s1` | `urbano` | pontual | FP | 62 | 4–73 s | 7.08 |
| `urbano` | regra | `catalyst_temp_b1s1` | `urbano` | pontual | FP | 62 | 4–73 s | 7.08 |
| `urbano` | agrupamento | `catalyst_temp_b1s1` | `g1_0` | pontual | FP | 11 | 455–465 s | 3.34 |
| `urbano` | agrupamento | `catalyst_temp_b1s1` | `g1_1` | pontual | FP | 12 | 4–15 s | 3.50 |
| `urbano` | agrupamento + ECT | `catalyst_temp_b1s1` | `g1_0` | pontual | FP | 31 | 336–366 s | 4.49 |
| `rodovia` | regra (antes da correção do 1º ciclo) | `catalyst_temp_b1s1` | `rodovia` | pontual | FP | 72 | 4–75 s | 7.23 |
| `rodovia` | regra | `catalyst_temp_b1s1` | `rodovia` | pontual | FP | 72 | 4–75 s | 7.23 |
| `rodovia` | agrupamento | `catalyst_temp_b1s1` | `g1_0` | pontual | FP | 12 | 4–15 s | 3.50 |
| `rodovia` | agrupamento | `catalyst_temp_b1s1` | `g1_1` | pontual | FP | 11 | 455–465 s | 3.34 |
| `rodovia` | agrupamento + ECT | `catalyst_temp_b1s1` | `g1_1` | pontual | FP | 29 | 350–378 s | 4.36 |
| `superaquecimento` | regra (antes da correção do 1º ciclo) | `catalyst_temp_b1s1` | `parado_quente` | pontual | FP | 231 | 159–389 s | 47.72 |
| `superaquecimento` | regra (antes da correção do 1º ciclo) | `coolant_temp` | `parado_quente` | pontual | VP | 580 | 320–899 s | 8.41 |
| `superaquecimento` | regra (antes da correção do 1º ciclo) | `coolant_temp` | `parado_quente` | tendência | VP | 1 | 899–899 s | 8.31 |
| `superaquecimento` | regra (antes da correção do 1º ciclo) | `engine_oil_temp` | `parado_quente` | pontual | VP | 580 | 320–899 s | 8.41 |
| `superaquecimento` | regra (antes da correção do 1º ciclo) | `engine_oil_temp` | `parado_quente` | tendência | VP | 1 | 899–899 s | 8.31 |
| `superaquecimento` | regra | `catalyst_temp_b1s1` | `parado_quente` | pontual | FP | 231 | 159–389 s | 47.72 |
| `superaquecimento` | regra | `coolant_temp` | `parado_quente` | pontual | VP | 580 | 320–899 s | 8.41 |
| `superaquecimento` | regra | `coolant_temp` | `parado_quente` | tendência | VP | 1 | 899–899 s | 8.31 |
| `superaquecimento` | regra | `engine_oil_temp` | `parado_quente` | pontual | VP | 580 | 320–899 s | 8.41 |
| `superaquecimento` | regra | `engine_oil_temp` | `parado_quente` | tendência | VP | 1 | 899–899 s | 8.31 |
| `superaquecimento` | agrupamento | `catalyst_temp_b1s1` | `g1_0` | pontual | FP | 8 | 454–461 s | 3.50 |
| `superaquecimento` | agrupamento | `catalyst_temp_b1s1` | `g1_1` | pontual | FP | 11 | 4–14 s | 3.48 |
| `superaquecimento` | agrupamento | `coolant_temp` | `g1_0` | pontual | VP | 450 | 450–899 s | 12.78 |
| `superaquecimento` | agrupamento | `coolant_temp` | `g1_0` | tendência | VP | 1 | 899–899 s | 12.62 |
| `superaquecimento` | agrupamento | `coolant_temp` | `g1_1` | tendência | VP | 1 | 449–449 s | 2.25 |
| `superaquecimento` | agrupamento | `engine_oil_temp` | `g1_0` | pontual | VP | 450 | 450–899 s | 12.78 |
| `superaquecimento` | agrupamento | `engine_oil_temp` | `g1_0` | tendência | VP | 1 | 899–899 s | 12.62 |
| `superaquecimento` | agrupamento | `engine_oil_temp` | `g1_1` | tendência | VP | 1 | 449–449 s | 2.25 |
| `superaquecimento` | agrupamento + ECT | `catalyst_temp_b1s1` | `parado_quente` | pontual | FP | 61 | 201–384 s | 27.71 |
| `superaquecimento` | agrupamento + ECT | `catalyst_temp_b1s1` | `g1_1` | pontual | FP | 123 | 221–350 s | 20.20 |
| `superaquecimento` | agrupamento + ECT | `catalyst_temp_b1s1` | `g1_1` | tendência | FP | 1 | 350–350 s | 6.08 |
| `superaquecimento` | agrupamento + ECT | `coolant_temp` | `parado_quente` | pontual | VP | 552 | 346–899 s | 9.43 |
| `superaquecimento` | agrupamento + ECT | `coolant_temp` | `parado_quente` | tendência | VP | 1 | 899–899 s | 9.32 |
| `superaquecimento` | agrupamento + ECT | `coolant_temp` | `g1_0` | tendência | VP | 1 | 196–196 s | 1.72 |
| `superaquecimento` | agrupamento + ECT | `coolant_temp` | `g1_1` | pontual | VP | 16 | 328–350 s | 3.44 |
| `superaquecimento` | agrupamento + ECT | `coolant_temp` | `g1_1` | tendência | VP | 1 | 350–350 s | 2.98 |
| `superaquecimento` | agrupamento + ECT | `engine_oil_temp` | `parado_quente` | pontual | VP | 552 | 346–899 s | 9.43 |
| `superaquecimento` | agrupamento + ECT | `engine_oil_temp` | `parado_quente` | tendência | VP | 1 | 899–899 s | 9.32 |
| `superaquecimento` | agrupamento + ECT | `engine_oil_temp` | `g1_0` | tendência | VP | 1 | 196–196 s | 1.73 |
| `superaquecimento` | agrupamento + ECT | `engine_oil_temp` | `g1_1` | pontual | VP | 16 | 328–350 s | 3.44 |
| `superaquecimento` | agrupamento + ECT | `engine_oil_temp` | `g1_1` | tendência | VP | 1 | 350–350 s | 2.98 |
| `superaquecimento` | agrupamento + ECT | `run_time_since_start` | `parado_quente` | tendência | FP | 1 | 899–899 s | 1.57 |

## 6. Detecção do superaquecimento

Perfil `superaquecimento`, sessão exportada. Marcos de severidade só com anomalias pontuais (limiares do §12.4: `3 ≤ |z| < 4` atenção, `4 ≤ |z| < 6` sério, `|z| ≥ 6` crítico); a de tendência sai no fechamento da sessão (§12.5) e tem linha própria: ela é gravada com o instante da última leitura daquele contexto na sessão, não com o instante em que foi emitida, então não conta como "primeira detecção". `μ`/`σ` na 1ª são os valores gravados na própria anomalia — a baseline que estava valendo quando ela disparou.

| parâmetro | medida | regra (antes da correção do 1º ciclo) | regra | agrupamento | agrupamento + ECT |
|---|---|--:|--:|--:|--:|
| `coolant_temp` | detectado | sim | sim | sim | sim |
|  | 1ª anomalia pontual (alerta na sessão) | 320 s | 320 s | 450 s | 328 s |
|  | 1ª pontual atenção | 320 s | 320 s | — | 328 s |
|  | 1ª pontual sério | 361 s | 361 s | — | 346 s |
|  | 1ª pontual crítico | 500 s | 500 s | 450 s | 441 s |
|  | contexto da 1ª | `parado_quente` | `parado_quente` | `g1_0` | `g1_1` |
|  | μ / σ na 1ª | 80.82 / 5.25 | 80.82 / 5.25 | 82.12 / 3.36 | 80.81 / 5.57 |
|  | ocorrências pontuais | 580 | 580 | 450 | 568 |
|  | maior \|z\| pontual | 8.41 | 8.41 | 12.78 | 9.43 |
|  | contexto do maior \|z\| | `parado_quente` | `parado_quente` | `g1_0` | `parado_quente` |
|  | instante do maior \|z\| | 887 s | 887 s | 887 s | 887 s |
|  | tendência (emitida no fechamento) | sim, z = 8.31 em `parado_quente` (ts gravado 899 s) | sim, z = 8.31 em `parado_quente` (ts gravado 899 s) | sim, z = 2.25 em `g1_1` (ts gravado 449 s) | sim, z = 1.72 em `g1_0` (ts gravado 196 s) |
| `engine_oil_temp` | detectado | sim | sim | sim | sim |
|  | 1ª anomalia pontual (alerta na sessão) | 320 s | 320 s | 450 s | 328 s |
|  | 1ª pontual atenção | 320 s | 320 s | — | 328 s |
|  | 1ª pontual sério | 361 s | 361 s | — | 346 s |
|  | 1ª pontual crítico | 500 s | 500 s | 450 s | 441 s |
|  | contexto da 1ª | `parado_quente` | `parado_quente` | `g1_0` | `g1_1` |
|  | μ / σ na 1ª | 77.82 / 5.25 | 77.82 / 5.25 | 79.12 / 3.36 | 77.81 / 5.57 |
|  | ocorrências pontuais | 580 | 580 | 450 | 568 |
|  | maior \|z\| pontual | 8.41 | 8.41 | 12.78 | 9.43 |
|  | contexto do maior \|z\| | `parado_quente` | `parado_quente` | `g1_0` | `parado_quente` |
|  | instante do maior \|z\| | 887 s | 887 s | 887 s | 887 s |
|  | tendência (emitida no fechamento) | sim, z = 8.31 em `parado_quente` (ts gravado 899 s) | sim, z = 8.31 em `parado_quente` (ts gravado 899 s) | sim, z = 2.25 em `g1_1` (ts gravado 449 s) | sim, z = 1.73 em `g1_0` (ts gravado 196 s) |

Baseline de `coolant_temp` por contexto ao fim das sessões — o σ que divide o desvio no Z-score:

| braço | contexto | n | μ | σ |
|---|---|--:|--:|--:|
| regra (antes da correção do 1º ciclo) | `parado_frio` | 3345 | 50.00 | 13.63 |
| regra (antes da correção do 1º ciclo) | `parado_quente` | 4787 | 80.82 | 5.25 |
| regra | `parado_frio` | 3345 | 50.00 | 13.63 |
| regra | `parado_quente` | 4787 | 80.82 | 5.25 |
| agrupamento | `parado_frio` | 1080 | 50.33 | 13.60 |
| agrupamento | `parado_quente` | 1620 | 80.48 | 4.81 |
| agrupamento | `g1_0` | 3600 | 82.12 | 3.36 |
| agrupamento | `g1_1` | 4950 | 60.94 | 20.80 |
| agrupamento + ECT | `parado_frio` | 1080 | 50.33 | 13.60 |
| agrupamento + ECT | `parado_quente` | 1692 | 80.48 | 4.72 |
| agrupamento + ECT | `g1_0` | 3359 | 50.27 | 13.96 |
| agrupamento + ECT | `g1_1` | 4725 | 80.81 | 5.57 |

## 7. Falso positivo do `catalyst_temp_b1s1`

Catalisador ainda frio julgado contra uma baseline de motor quente (`evidencias/deteccao.md`, §6). É FP em todos os perfis: nenhum tem defeito no catalisador. Veredito de cada braço de agrupamento contra a regra atual no mesmo perfil, pelo número de ocorrências.

| perfil | medida | regra (antes da correção do 1º ciclo) | regra | agrupamento | agrupamento + ECT |
|---|---|--:|--:|--:|--:|
| `normal` | ocorrências | 26 | 26 | 19 | 29 |
|  | janela | 364–389 s | 364–389 s | 4–461 s | 350–378 s |
|  | maior \|z\| | 4.27 | 4.27 | 3.50 | 4.36 |
|  | contextos | `parado_quente` | `parado_quente` | `g1_0`, `g1_1` | `g1_1` |
| | veredito × regra | — | — | diminuiu | aumentou |
| `urbano` | ocorrências | 62 | 62 | 23 | 31 |
|  | janela | 4–73 s | 4–73 s | 4–465 s | 336–366 s |
|  | maior \|z\| | 7.08 | 7.08 | 3.50 | 4.49 |
|  | contextos | `urbano` | `urbano` | `g1_0`, `g1_1` | `g1_0` |
| | veredito × regra | — | — | diminuiu | diminuiu |
| `rodovia` | ocorrências | 72 | 72 | 23 | 29 |
|  | janela | 4–75 s | 4–75 s | 4–465 s | 350–378 s |
|  | maior \|z\| | 7.23 | 7.23 | 3.50 | 4.36 |
|  | contextos | `rodovia` | `rodovia` | `g1_0`, `g1_1` | `g1_1` |
| | veredito × regra | — | — | diminuiu | diminuiu |
| `superaquecimento` | ocorrências | 231 | 231 | 19 | 185 (1 de tendência) |
|  | janela | 159–389 s | 159–389 s | 4–461 s | 201–384 s |
|  | maior \|z\| | 47.72 | 47.72 | 3.50 | 27.71 |
|  | contextos | `parado_quente` | `parado_quente` | `g1_0`, `g1_1` | `parado_quente`, `g1_1` |
| | veredito × regra | — | — | diminuiu | diminuiu |
| **total** | ocorrências | 391 | 391 | 84 | 274 |
| | veredito × regra | — | — | diminuiu (391 → 84) | diminuiu (391 → 274) |

## 8. Regra antes × depois da correção do primeiro ciclo

Antes do commit 11399af, o primeiro ciclo de cada sessão classificava os PIDs lidos antes de `vehicle_speed` com os valores iniciais do agendador, porque velocidade e arrefecimento ainda não tinham sido lidos. Depois dele, o ciclo lê primeiro as entradas do contexto e só grava alguma leitura quando conhece todas. Mesmo simulador, mesmas sessões — só essa ordem mudou.

| perfil | baselines antes | depois | abaixo do mínimo antes | depois | sumiram | surgiram | contextos antes | contextos depois |
|---|--:|--:|--:|--:|---|---|---|---|
| `normal` | 48 | 48 | 0 | 0 | nenhum | nenhum | `parado_frio`, `parado_quente` | `parado_frio`, `parado_quente` |
| `urbano` | 73 | 73 | 0 | 0 | nenhum | nenhum | `parado_frio`, `parado_quente`, `urbano` | `parado_frio`, `parado_quente`, `urbano` |
| `rodovia` | 32 | 25 | 7 | 0 | `coolant_temp@parado_frio`, `engine_load@parado_quente`, `engine_rpm@parado_frio`, `fuel_pressure@parado_frio`, `intake_map@parado_frio`, `long_fuel_trim_1@parado_frio`, `short_fuel_trim_1@parado_frio` | nenhum | `parado_frio`, `parado_quente`, `rodovia` | `rodovia` |
| `superaquecimento` | 48 | 48 | 0 | 0 | nenhum | nenhum | `parado_frio`, `parado_quente` | `parado_frio`, `parado_quente` |

**`rodovia`: 7 pares sumiram da lista abaixo do mínimo.** Todos tinham n = 11, o mesmo que o número de sessões do veículo até a exportada (#11): uma leitura por sessão. Depois da correção, `parado_frio`, `parado_quente` não recebem leitura nenhuma no perfil: as 25 baselines estão em `rodovia`. Eram artefato da inicialização do agendador — o primeiro ciclo de cada partida classificado antes de conhecer velocidade e arrefecimento —, e não consequência de o veículo andar só em `rodovia`: um veículo que nunca sai desse regime não tem par nenhum nos outros contextos, nem abaixo nem acima do mínimo.

**Ciclos partidos entre contextos na sessão exportada**, antes → depois (instantes em que leituras do mesmo ciclo caíram em contextos diferentes, lidos do CSV): `normal` 2 → 0; `urbano` 29 → 0; `rodovia` 1 → 0; `superaquecimento` 2 → 0. É a mesma causa vista por outro ângulo: antes da correção, cada leitura era classificada com o que já tinha sido lido até ela no ciclo — os valores iniciais, no primeiro ciclo; os do ciclo anterior, quando o veículo cruzava um limiar do §12.2 entre uma leitura e outra.

**A detecção do superaquecimento com a correção:** igual — mesmos instantes, mesmo maior |z| e mesma tendência. Anomalias em `superaquecimento`: VP 1162 → 1162, FP 231 → 231.

## 9. Modelo de agrupamento por perfil

Lido de `<perfil>.modelo.json`. O modelo é treinado uma vez, sobre um ponto por ciclo de amostragem das primeiras sessões encerradas (ciclos com anomalia pontual numa variável do agrupamento ficam de fora), e congelado. Centróides e raios em unidades normalizadas (valor / escala); os centróides físicos desfazem a escala. As leituras "de volta na regra" são as que o modelo recusou — por serem novidade (longe de todo centróide) ou por faltar uma variável — e foram classificadas pela regra do §12.2.

### agrupamento

#### `normal`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.624. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899).
- Migração: 64800 leituras do histórico reprocessadas, 48 baselines de grupo criadas.
- Sessão exportada (#11): 20700 leituras em grupo (100.0%), de volta na regra por novidade 0 (0.0%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `normal`): em grupo 165600 (100.0%), novidade 0 (0.0%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.624 | 50.0% | sim | **sim** |
| 3 | 0.586 | 33.3% | sim |  |
| 4 | 0.565 | 24.7% | sim |  |
| 5 | 0.551 | 19.9% | sim |  |
| 6 | 0.540 | 16.3% | sim |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` |
|---|--:|--:|--:|--:|--:|--:|
| `g1_0` | 50.0% | 0.749 | 0.0 | 780.0 | 19.4 | 674.5 |
| `g1_1` | 50.0% | 0.749 | 0.0 | 780.1 | 19.4 | 224.5 |

#### `urbano`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.374. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899).
- Migração: 67221 leituras do histórico reprocessadas, 50 baselines de grupo criadas.
- Sessão exportada (#11): 20700 leituras em grupo (100.0%), de volta na regra por novidade 0 (0.0%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `urbano`): em grupo 165600 (100.0%), novidade 0 (0.0%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.374 | 49.9% | sim | **sim** |
| 3 | 0.250 | 26.7% | sim |  |
| 4 | 0.288 | 21.6% | sim |  |
| 5 | 0.281 | 12.8% | sim |  |
| 6 | 0.301 | 10.1% | sim |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` |
|---|--:|--:|--:|--:|--:|--:|
| `g1_0` | 49.9% | 1.465 | 27.2 | 1486.1 | 41.8 | 675.0 |
| `g1_1` | 50.1% | 1.446 | 27.4 | 1488.8 | 41.8 | 225.0 |

#### `rodovia`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.454. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899).
- Migração: 67500 leituras do histórico reprocessadas, 50 baselines de grupo criadas.
- Sessão exportada (#11): 20700 leituras em grupo (100.0%), de volta na regra por novidade 0 (0.0%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `rodovia`): em grupo 165600 (100.0%), novidade 0 (0.0%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.454 | 49.9% | sim | **sim** |
| 3 | 0.337 | 33.2% | sim |  |
| 4 | 0.312 | 15.0% | sim |  |
| 5 | 0.315 | 15.3% | sim |  |
| 6 | 0.304 | 13.0% | sim |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` |
|---|--:|--:|--:|--:|--:|--:|
| `g1_0` | 50.1% | 1.147 | 100.6 | 2832.1 | 44.3 | 225.0 |
| `g1_1` | 49.9% | 1.167 | 100.7 | 2833.0 | 44.4 | 675.0 |

#### `superaquecimento`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.624. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899).
- Migração: 64800 leituras do histórico reprocessadas, 48 baselines de grupo criadas.
- Sessão exportada (#11): 20700 leituras em grupo (100.0%), de volta na regra por novidade 0 (0.0%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `normal`, `superaquecimento`): em grupo 165600 (100.0%), novidade 0 (0.0%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.624 | 50.0% | sim | **sim** |
| 3 | 0.586 | 33.3% | sim |  |
| 4 | 0.565 | 24.7% | sim |  |
| 5 | 0.551 | 19.9% | sim |  |
| 6 | 0.540 | 16.3% | sim |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` |
|---|--:|--:|--:|--:|--:|--:|
| `g1_0` | 50.0% | 0.749 | 0.0 | 780.0 | 19.4 | 674.5 |
| `g1_1` | 50.0% | 0.749 | 0.0 | 780.1 | 19.4 | 224.5 |

### agrupamento + ECT

#### `normal`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.616. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899), `coolant_temp` (escala 20).
- Migração: 64800 leituras do histórico reprocessadas, 48 baselines de grupo criadas.
- Sessão exportada (#11): 20700 leituras em grupo (100.0%), de volta na regra por novidade 0 (0.0%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `normal`): em grupo 165600 (100.0%), novidade 0 (0.0%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.616 | 38.4% | sim | **sim** |
| 3 | 0.579 | 23.7% | sim |  |
| 4 | 0.564 | 15.8% | sim |  |
| 5 | 0.552 | 12.8% | sim |  |
| 6 | — | 9.3% | não |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` | `coolant_temp` |
|---|--:|--:|--:|--:|--:|--:|--:|
| `g1_0` | 38.4% | 1.494 | 0.0 | 780.0 | 19.4 | 172.5 | 49.6 |
| `g1_1` | 61.6% | 1.078 | 0.0 | 780.1 | 19.4 | 622.5 | 80.2 |

#### `urbano`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.447. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899), `coolant_temp` (escala 20).
- Migração: 67221 leituras do histórico reprocessadas, 50 baselines de grupo criadas.
- Sessão exportada (#11): 20700 leituras em grupo (100.0%), de volta na regra por novidade 0 (0.0%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `urbano`): em grupo 165600 (100.0%), novidade 0 (0.0%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.447 | 36.9% | sim | **sim** |
| 3 | 0.332 | 21.7% | sim |  |
| 4 | 0.304 | 15.9% | sim |  |
| 5 | 0.297 | 11.6% | sim |  |
| 6 | — | 7.3% | não |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` | `coolant_temp` |
|---|--:|--:|--:|--:|--:|--:|--:|
| `g1_0` | 63.1% | 1.677 | 26.3 | 1466.7 | 41.5 | 615.5 | 79.9 |
| `g1_1` | 36.9% | 1.630 | 29.0 | 1522.9 | 42.4 | 165.5 | 48.8 |

#### `rodovia`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.507. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899), `coolant_temp` (escala 20).
- Migração: 67500 leituras do histórico reprocessadas, 50 baselines de grupo criadas.
- Sessão exportada (#11): 20700 leituras em grupo (100.0%), de volta na regra por novidade 0 (0.0%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `rodovia`): em grupo 165600 (100.0%), novidade 0 (0.0%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.507 | 38.4% | sim | **sim** |
| 3 | 0.404 | 23.7% | sim |  |
| 4 | 0.347 | 14.2% | sim |  |
| 5 | 0.289 | 10.7% | sim |  |
| 6 | 0.318 | 11.3% | sim |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` | `coolant_temp` |
|---|--:|--:|--:|--:|--:|--:|--:|
| `g1_0` | 38.4% | 1.704 | 100.2 | 2825.1 | 44.3 | 172.5 | 49.6 |
| `g1_1` | 61.6% | 1.288 | 100.9 | 2837.2 | 44.4 | 622.5 | 80.2 |

#### `superaquecimento`

- Ativado após a sessão #3, treinado com 3 sessões e 2700 pontos (0 ciclos excluídos por anomalia numa variável do agrupamento).
- **k = 2**, silhueta 0.616. Variáveis: `vehicle_speed` (escala 50), `engine_rpm` (escala 1000), `engine_load` (escala 25), `run_time_since_start` (escala 300, teto 899), `coolant_temp` (escala 20).
- Migração: 64800 leituras do histórico reprocessadas, 48 baselines de grupo criadas.
- Sessão exportada (#11): 7360 leituras em grupo (35.6%), de volta na regra por novidade 13340 (64.4%) e por falta de dado 0 (0.0%).
- Todas as sessões depois da ativação (#4–#11, perfis `normal`, `superaquecimento`): em grupo 125580 (75.8%), novidade 40020 (24.2%), falta de dado 0 (0.0%).

| k | silhueta | menor participação | viável | escolhido |
|--:|--:|--:|---|---|
| 2 | 0.616 | 38.4% | sim | **sim** |
| 3 | 0.579 | 23.7% | sim |  |
| 4 | 0.564 | 15.8% | sim |  |
| 5 | 0.552 | 12.8% | sim |  |
| 6 | — | 9.3% | não |  |

| grupo | participação | raio | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` | `coolant_temp` |
|---|--:|--:|--:|--:|--:|--:|--:|
| `g1_0` | 38.4% | 1.494 | 0.0 | 780.0 | 19.4 | 172.5 | 49.6 |
| `g1_1` | 61.6% | 1.078 | 0.0 | 780.1 | 19.4 | 622.5 | 80.2 |

## 10. Em que contexto caiu cada instante da sessão exportada

Instantes de amostragem (1 por segundo) por contexto, lidos do CSV da sessão exportada. Nos braços de agrupamento, instante em contexto da regra é instante que o modelo recusou.

| perfil | regra (antes da correção do 1º ciclo) | regra | agrupamento | agrupamento + ECT |
|---|--:|--:|--:|--:|
| `normal` | `parado_frio` 360 · `parado_quente` 540 (2 instantes com o ciclo partido entre contextos) | `parado_frio` 360 · `parado_quente` 540 | `g1_0` 450 · `g1_1` 450 | `g1_0` 346 · `g1_1` 554 |
| `urbano` | `parado_frio` 36 · `parado_quente` 57 · `urbano` 807 (29 instantes com o ciclo partido entre contextos) | `parado_frio` 36 · `parado_quente` 57 · `urbano` 807 | `g1_0` 449 · `g1_1` 451 | `g1_0` 568 · `g1_1` 332 |
| `rodovia` | `rodovia` 900 (1 instante com o ciclo partido entre dois contextos) | `rodovia` 900 | `g1_0` 451 · `g1_1` 449 | `g1_0` 346 · `g1_1` 554 |
| `superaquecimento` | `parado_frio` 155 · `parado_quente` 745 (2 instantes com o ciclo partido entre contextos) | `parado_frio` 155 · `parado_quente` 745 | `g1_0` 450 · `g1_1` 450 | `parado_quente` 580 · `g1_0` 197 · `g1_1` 123 |

Faixa (mínimo–máximo) das variáveis de contexto na sessão exportada, por perfil — o espaço em que a regra corta e o agrupamento aprende:

| perfil | fonte | `vehicle_speed` | `engine_rpm` | `engine_load` | `run_time_since_start` | `coolant_temp` |
|---|---|--:|--:|--:|--:|--:|
| `normal` | regra | 0.0–0.0 | 765.0–795.0 | 18.4–20.0 | 0.0–899.0 | 22.0–87.0 |
| `urbano` | regra | 0.0–58.0 | 765.0–2108.8 | 18.4–56.1 | 0.0–899.0 | 22.0–87.0 |
| `rodovia` | regra | 85.0–115.0 | 2475.0–3134.8 | 23.9–56.1 | 0.0–899.0 | 22.0–87.0 |
| `superaquecimento` | regra | 0.0–0.0 | 765.0–795.0 | 18.4–20.0 | 0.0–899.0 | 22.0–125.0 |

## 11. Limites deste resultado

- **É simulação.** `MockVehicle` é um modelo analítico, sem ruído de sensor e sem a variação de carga de um motor real (faixas na seção 10). E é determinístico: cada sessão parte do motor frio (t = 0) com relógio sintético, então as sessões de um mesmo perfil repetem o mesmo ciclo. O modelo de agrupamento é treinado sobre sessões iguais às que depois classifica — o melhor caso possível para um classificador aprendido. Num veículo real cada viagem é diferente, e a fração de leituras recusadas por novidade seria outra.
- **Um veículo por perfil.** Cada perfil é um único veículo, com um único histórico. Não há taxa de falso positivo nem sensibilidade medidas sobre uma população: há um caso com falha e três sem, todos sintéticos e determinísticos. Uma diferença entre braços aqui é um fato sobre estes quatro veículos, não uma estimativa.
- **Escalas e limiares do agrupamento são escolhas de projeto.** As escalas de normalização (velocidade, rotação, carga, tempo desde a partida e, na variante, arrefecimento), o teto do tempo desde a partida, a faixa de k, a participação mínima por grupo e o portão de novidade estão declarados em `lib/domain/analysis/context_clustering.dart`, com a justificativa de cada um. Outros valores dariam outros grupos, e este relatório não varre essa sensibilidade: o resultado vale para estas escolhas.
- **O modelo é congelado.** Treinado uma vez, sobre as primeiras sessões encerradas; tudo o que vem depois é classificado contra ele. Um regime que só aparece depois do treino cai na regra por novidade.
- **A baseline vem de histórico prévio.** Como em `evidencias/deteccao.md`, a detecção é medida contra uma baseline já acumulada, não na partida fria de um veículo novo no app.
- **As sessões de treino são réplicas.** Cada sessão recomeça em t = 0 e o simulador é função pura de t: os pontos de treino das sessões usadas (seção 9) são os de uma sessão só, repetidos. k, silhueta e participação descrevem uma sessão, não a variação entre viagens.
- **O gerador lê todo PID a cada amostra (1 Hz).** O app faz rodízio por prioridade (§10), lê o tempo desde a partida uma vez por sessão e o extrapola pelo relógio. Nada disso muda os valores deste experimento, mas a velocidade com que cada `(parâmetro, grupo)` chega a n = 100 no app depende da prioridade do PID, como já acontece na regra.
- **Viagens mais longas que as de treino.** O teto efetivo do tempo desde a partida é o maior valor do treino (seção 3.4, H1): numa viagem mais longa, o que vem depois conta como o último instante visto, e cai no grupo aquecido em vez de virar novidade. Este experimento não tem sessão mais longa que as de treino, então esse caminho não foi medido aqui — só testado em `test/analysis/`.
