# Detecção de anomalia — `normal` × `superaquecimento`

> **Dados simulados.** Nenhuma medição deste documento veio de um veículo real. As sessões foram produzidas pelo simulador `MockVehicle` (§13) e gravadas com `origem = "simulado"`, como o app marca qualquer coleta que não venha de hardware (RF21).

Gerado por `tool/gerar_relatorio_deteccao.dart` a partir dos arquivos de `evidencias/sessoes/`, que por sua vez saem dos mesmos formatadores do botão de exportar viagem (RF20). Nenhum número deste relatório foi digitado à mão.

## 1. O que está sendo comparado

Os dois cenários usam o mesmo ciclo de condução (motor ligado, veículo parado) e a mesma física em todos os parâmetros, com uma única diferença: no perfil `superaquecimento` a temperatura de arrefecimento tende a 128 °C em vez de estabilizar em ~90 °C. Como o simulador deriva a temperatura do óleo do arrefecimento (`engine_oil_temp = coolant − 3`), os parâmetros afetados pela falha são exatamente dois: `coolant_temp` e `engine_oil_temp`. Qualquer outro parâmetro acusado é falso positivo.

Cada perfil roda sobre um veículo próprio, com histórico próprio: oito sessões de aquecimento com o perfil de referência (para levar `n` de cada `(parâmetro, contexto)` bem acima do mínimo de 100 exigido pelo §12.4) e depois três sessões do perfil alvo. A terceira é a exportada. Para `superaquecimento`, a referência é `normal`: a baseline representa o histórico saudável do veículo, e a anomalia é o afastamento dela.

| | `normal` | `superaquecimento` |
|---|---|---|
| sessão exportada | #11 | #11 |
| origem | `simulado` | `simulado` |
| adaptador | MockTransport/normal (simulador §13) | MockTransport/superaquecimento (simulador §13) |
| duração | 900 s | 900 s |
| baselines `(parâmetro, contexto)` | 48 | 48 |
| anomalias registradas | 26 | 1393 |

## 2. Resultado

**A falha foi detectada.** Os parâmetros que disparam no perfil `superaquecimento` e em nenhum dos três perfis sem defeito são `coolant_temp`, `engine_oil_temp` — exatamente os dois que o superaquecimento move, e nenhum a mais.

- `coolant_temp` em `parado_quente`: primeira anomalia aos 320 s (valor 97.0 contra média esperada 80.82, escore-padrão z = 3.08), sustentada até 899 s, 580 ocorrências, maior desvio z = 8.41 (crítico), mais uma anomalia de tendência (§12.5) no fechamento da sessão.
- `engine_oil_temp` em `parado_quente`: primeira anomalia aos 320 s (valor 94.0 contra média esperada 77.82, escore-padrão z = 3.08), sustentada até 899 s, 580 ocorrências, maior desvio z = 8.41 (crítico), mais uma anomalia de tendência (§12.5) no fechamento da sessão.

**O detector de tendência só disparou na falha.** Anomalias do tipo `tendencia` (EWMA contra a baseline, §12.5) por perfil: `normal` 0 · `urbano` 0 · `rodovia` 0 · `superaquecimento` 2. Como o §12.5 exige três sessões consecutivas desviadas, e cada perfil roda exatamente três sessões de avaliação, o gatilho caiu na sessão exportada.

**O que este número mede — e o que não mede.** A detecção acima acontece contra uma baseline **já acumulada por histórico prévio**: quando a sessão de falha começa, o veículo simulado já tem oito sessões de referência gravadas, e o par `(coolant_temp, parado_quente)` chega à avaliação com n = 5940 amostras. É o cenário de regime: o app rodando há semanas no mesmo carro, com o "normal" daquele veículo já aprendido.

**Não é um resultado de partida fria.** Nada aqui mede o que acontece nas primeiras viagens de um veículo novo no app, quando a baseline ainda está em construção. Nesse regime o §12.4 impede qualquer avaliação até que o par `(parâmetro, contexto)` acumule 100 amostras, e entre o primeiro dia e o ponto em que σ vira uma estimativa confiável há uma janela em que o detector ou fica calado, ou julga contra um desvio padrão instável. Qual é a duração dessa janela, e como o detector se comporta dentro dela, é uma pergunta que este experimento não responde — e que precisaria de um desenho próprio, variando a quantidade de histórico prévio em vez de mantê-la fixa.

**Houve falso positivo, e ele não é ruído.** `catalyst_temp_b1s1` dispara nos 4 perfis, inclusive nos três sem defeito nenhum. Isso não é uma flutuação estatística: é reprodutível e tem causa identificável (seção 6). Registrar isso é o ponto — um relatório que só mostrasse o acerto no `superaquecimento` estaria escondendo metade do resultado.

## 3. Baselines por parâmetro e contexto

Estado de Welford (§12.3) persistido ao fim das onze sessões de cada cenário: `n` amostras, média `μ` e desvio padrão `σ`. O detector só avalia um par `(parâmetro, contexto)` a partir de `minSamplesForEvaluation = 100` (§12.4, guarda 1); a coluna `σ efet.` aplica o piso por PID da guarda 2, que é o divisor que o Z-score realmente usa. Parâmetros em negrito são os que registraram anomalia em pelo menos um dos dois perfis.

| parâmetro | contexto | n (`normal`) | μ | σ | σ efet. | n (`superaquecimento`) | μ | σ | σ efet. |
|---|---|--:|--:|--:|--:|--:|--:|--:|--:|
| `absolute_load` | `parado_frio` | 3960 | 23.41 | 0.50 | 0.50 | 3345 | 23.41 | 0.50 | 0.50 |
| `absolute_load` | `parado_quente` | 5940 | 23.41 | 0.50 | 0.50 | 6555 | 23.41 | 0.50 | 0.50 |
| `ambient_air_temp` | `parado_frio` | 3960 | 22.00 | 0.00 | 1.00 | 3345 | 22.00 | 0.00 | 1.00 |
| `ambient_air_temp` | `parado_quente` | 5940 | 22.00 | 0.00 | 1.00 | 6555 | 22.00 | 0.00 | 1.00 |
| `barometric_pressure` | `parado_frio` | 3960 | 90.00 | 0.00 | 1.00 | 3345 | 90.00 | 0.00 | 1.00 |
| `barometric_pressure` | `parado_quente` | 5940 | 90.00 | 0.00 | 1.00 | 6555 | 90.00 | 0.00 | 1.00 |
| **`catalyst_temp_b1s1`** | `parado_frio` | 3960 | 321.78 | 101.83 | 101.83 | 3345 | 308.90 | 105.60 | 105.60 |
| **`catalyst_temp_b1s1`** | `parado_quente` | 5700 | 419.00 | 1.39 | 1.39 | 5700 | 419.00 | 1.39 | 1.39 |
| `commanded_equiv_ratio` | `parado_frio` | 3960 | 1.00 | 0.01 | 0.05 | 3345 | 1.00 | 0.01 | 0.05 |
| `commanded_equiv_ratio` | `parado_quente` | 5940 | 1.00 | 0.01 | 0.05 | 6555 | 1.00 | 0.01 | 0.05 |
| `consumo_lh` | `parado_frio` | 3960 | 3.31 | 0.06 | 0.06 | 3345 | 3.31 | 0.06 | 0.06 |
| `consumo_lh` | `parado_quente` | 5940 | 3.31 | 0.06 | 0.06 | 6555 | 3.31 | 0.06 | 0.06 |
| `control_module_voltage` | `parado_frio` | 3960 | 14.20 | 0.04 | 0.15 | 3345 | 14.20 | 0.04 | 0.15 |
| `control_module_voltage` | `parado_quente` | 5940 | 14.20 | 0.04 | 0.15 | 6555 | 14.20 | 0.04 | 0.15 |
| **`coolant_temp`** | `parado_frio` | 3960 | 50.33 | 13.59 | 13.59 | 3345 | 50.00 | 13.63 | 13.63 |
| **`coolant_temp`** | `parado_quente` | 5940 | 80.48 | 4.81 | 4.81 | 4787 | 80.82 | 5.25 | 5.25 |
| `distance_with_mil` | `parado_frio` | 3960 | 0.00 | 0.00 | 1.00 | 3345 | 0.00 | 0.00 | 1.00 |
| `distance_with_mil` | `parado_quente` | 5940 | 0.00 | 0.00 | 1.00 | 6555 | 0.00 | 0.00 | 1.00 |
| `engine_load` | `parado_frio` | 3960 | 19.43 | 0.52 | 1.50 | 3345 | 19.42 | 0.52 | 1.50 |
| `engine_load` | `parado_quente` | 5940 | 19.42 | 0.52 | 1.50 | 6555 | 19.43 | 0.52 | 1.50 |
| **`engine_oil_temp`** | `parado_frio` | 3960 | 47.39 | 13.47 | 13.47 | 3345 | 47.07 | 13.51 | 13.51 |
| **`engine_oil_temp`** | `parado_quente` | 5940 | 77.48 | 4.81 | 4.81 | 4787 | 77.82 | 5.25 | 5.25 |
| `engine_rpm` | `parado_frio` | 3960 | 780.13 | 10.60 | 25.00 | 3345 | 780.19 | 10.60 | 25.00 |
| `engine_rpm` | `parado_quente` | 5940 | 780.04 | 10.63 | 25.00 | 6555 | 780.02 | 10.62 | 25.00 |
| `fuel_level` | `parado_frio` | 3960 | 71.82 | 0.14 | 0.39 | 3345 | 71.83 | 0.15 | 0.39 |
| `fuel_level` | `parado_quente` | 5940 | 71.50 | 0.18 | 0.39 | 6555 | 71.53 | 0.19 | 0.39 |
| `fuel_pressure` | `parado_frio` | 3960 | 339.00 | 0.00 | 3.00 | 3345 | 339.00 | 0.00 | 3.00 |
| `fuel_pressure` | `parado_quente` | 5940 | 339.00 | 0.00 | 3.00 | 6555 | 339.00 | 0.00 | 3.00 |
| `fuel_rate` | `parado_frio` | 3960 | 3.31 | 0.06 | 0.06 | 3345 | 3.31 | 0.06 | 0.06 |
| `fuel_rate` | `parado_quente` | 5940 | 3.31 | 0.06 | 0.06 | 6555 | 3.31 | 0.06 | 0.06 |
| `intake_air_temp` | `parado_frio` | 3960 | 30.42 | 1.47 | 1.47 | 3345 | 30.50 | 1.43 | 1.43 |
| `intake_air_temp` | `parado_quente` | 5940 | 30.03 | 1.47 | 1.47 | 6555 | 30.03 | 1.48 | 1.48 |
| `intake_map` | `parado_frio` | 3960 | 35.86 | 0.35 | 1.00 | 3345 | 35.86 | 0.35 | 1.00 |
| `intake_map` | `parado_quente` | 5940 | 35.85 | 0.36 | 1.00 | 6555 | 35.85 | 0.36 | 1.00 |
| `long_fuel_trim_1` | `parado_frio` | 3960 | 0.00 | 0.67 | 0.78 | 3345 | 0.01 | 0.67 | 0.78 |
| `long_fuel_trim_1` | `parado_quente` | 5940 | 0.03 | 0.68 | 0.78 | 6555 | 0.03 | 0.68 | 0.78 |
| `maf_rate` | `parado_frio` | 3960 | 2.53 | 0.04 | 0.50 | 3345 | 2.53 | 0.04 | 0.50 |
| `maf_rate` | `parado_quente` | 5940 | 2.53 | 0.04 | 0.50 | 6555 | 2.53 | 0.04 | 0.50 |
| `run_time_since_start` | `parado_frio` | 3960 | 179.50 | 103.94 | 103.94 | 3345 | 165.25 | 104.10 | 104.10 |
| `run_time_since_start` | `parado_quente` | 5940 | 629.50 | 155.90 | 155.90 | 6548 | 595.02 | 184.35 | 184.35 |
| `short_fuel_trim_1` | `parado_frio` | 3960 | 0.00 | 1.14 | 1.14 | 3345 | 0.03 | 1.14 | 1.14 |
| `short_fuel_trim_1` | `parado_quente` | 5940 | 0.11 | 1.13 | 1.13 | 6555 | 0.08 | 1.13 | 1.13 |
| `throttle_position` | `parado_frio` | 3960 | 9.24 | 0.58 | 1.00 | 3345 | 9.24 | 0.59 | 1.00 |
| `throttle_position` | `parado_quente` | 5940 | 9.24 | 0.59 | 1.00 | 6555 | 9.24 | 0.59 | 1.00 |
| `timing_advance` | `parado_frio` | 3960 | 10.00 | 0.00 | 0.50 | 3345 | 10.00 | 0.00 | 0.50 |
| `timing_advance` | `parado_quente` | 5940 | 10.00 | 0.00 | 0.50 | 6555 | 10.00 | 0.00 | 0.50 |
| `vehicle_speed` | `parado_frio` | 3960 | 0.00 | 0.00 | 1.00 | 3345 | 0.00 | 0.00 | 1.00 |
| `vehicle_speed` | `parado_quente` | 5940 | 0.00 | 0.00 | 1.00 | 6555 | 0.00 | 0.00 | 1.00 |

## 4. Anomalias no perfil `superaquecimento`

O detector registra uma anomalia por leitura que excede o limiar, então uma condição sustentada produz muitas linhas do mesmo par `(parâmetro, contexto)`. A tabela agrupa por esse par; os instantes são em segundos desde o início da sessão.

| parâmetro | contexto | tipo | ocorrências | janela | valor na 1ª | z na 1ª | maior \|z\| | severidades |
|---|---|---|--:|--:|--:|--:|--:|---|
| `catalyst_temp_b1s1` | `parado_quente` | pontual | 231 | 159–389 s | 352.0 | -47.72 | 47.72 | atenção 21, sério 32, crítico 178 |
| `coolant_temp` | `parado_quente` | pontual | 580 | 320–899 s | 97.0 | 3.08 | 8.41 | crítico 400, sério 139, atenção 41 |
| `engine_oil_temp` | `parado_quente` | pontual | 580 | 320–899 s | 94.0 | 3.08 | 8.41 | crítico 400, sério 139, atenção 41 |
| `coolant_temp` | `parado_quente` | tendência | 1 | 899–899 s | 124.5 | 8.31 | 8.31 | atenção 1 |
| `engine_oil_temp` | `parado_quente` | tendência | 1 | 899–899 s | 121.5 | 8.31 | 8.31 | atenção 1 |

### Escalada da severidade

Primeira ocorrência de cada severidade, por parâmetro. Os limiares do §12.4 são `3 ≤ |z| < 4` atenção, `4 ≤ |z| < 6` sério, `|z| ≥ 6` crítico. As colunas `μ esperada` e `σ` são as que estavam valendo no instante do alerta e ficam gravadas na própria anomalia — sem isso não dá para auditar depois por que o alerta disparou.

| parâmetro | contexto | tipo | severidade | instante | valor observado | μ esperada | σ | escore-padrão (z) |
|---|---|---|---|--:|--:|--:|--:|--:|
| `catalyst_temp_b1s1` | `parado_quente` | pontual | atenção | 369 s | 413.4 | 418.99 | 1.40 | -3.98 |
| `catalyst_temp_b1s1` | `parado_quente` | pontual | sério | 337 s | 410.6 | 418.99 | 1.40 | -5.98 |
| `catalyst_temp_b1s1` | `parado_quente` | pontual | crítico | 159 s | 352.0 | 418.99 | 1.40 | -47.72 |
| `coolant_temp` | `parado_quente` | pontual | atenção | 320 s | 97.0 | 80.82 | 5.25 | 3.08 |
| `coolant_temp` | `parado_quente` | pontual | sério | 361 s | 102.0 | 80.82 | 5.25 | 4.03 |
| `coolant_temp` | `parado_quente` | pontual | crítico | 500 s | 113.0 | 80.82 | 5.25 | 6.12 |
| `engine_oil_temp` | `parado_quente` | pontual | atenção | 320 s | 94.0 | 77.82 | 5.25 | 3.08 |
| `engine_oil_temp` | `parado_quente` | pontual | sério | 361 s | 99.0 | 77.82 | 5.25 | 4.03 |
| `engine_oil_temp` | `parado_quente` | pontual | crítico | 500 s | 110.0 | 77.82 | 5.25 | 6.12 |
| `coolant_temp` | `parado_quente` | tendência | atenção | 899 s | 124.5 | 80.82 | 5.25 | 8.31 |
| `engine_oil_temp` | `parado_quente` | tendência | atenção | 899 s | 121.5 | 77.82 | 5.25 | 8.31 |

## 5. Anomalias no perfil `normal`

O perfil de controle não ficou silencioso. As 26 anomalias abaixo são todas de `catalyst_temp_b1s1` — nenhuma em `coolant_temp` nem em `engine_oil_temp`, que são os parâmetros da falha.

O detector registra uma anomalia por leitura que excede o limiar, então uma condição sustentada produz muitas linhas do mesmo par `(parâmetro, contexto)`. A tabela agrupa por esse par; os instantes são em segundos desde o início da sessão.

| parâmetro | contexto | tipo | ocorrências | janela | valor na 1ª | z na 1ª | maior \|z\| | severidades |
|---|---|---|--:|--:|--:|--:|--:|---|
| `catalyst_temp_b1s1` | `parado_quente` | pontual | 26 | 364–389 s | 413.0 | -4.27 | 4.27 | atenção 21, sério 5 |

### Escalada da severidade

Primeira ocorrência de cada severidade, por parâmetro. Os limiares do §12.4 são `3 ≤ |z| < 4` atenção, `4 ≤ |z| < 6` sério, `|z| ≥ 6` crítico. As colunas `μ esperada` e `σ` são as que estavam valendo no instante do alerta e ficam gravadas na própria anomalia — sem isso não dá para auditar depois por que o alerta disparou.

| parâmetro | contexto | tipo | severidade | instante | valor observado | μ esperada | σ | escore-padrão (z) |
|---|---|---|---|--:|--:|--:|--:|--:|
| `catalyst_temp_b1s1` | `parado_quente` | pontual | atenção | 369 s | 413.4 | 418.99 | 1.40 | -3.98 |
| `catalyst_temp_b1s1` | `parado_quente` | pontual | sério | 364 s | 413.0 | 418.99 | 1.40 | -4.27 |

## 6. O falso positivo, nos quatro perfis

O mesmo par `(parâmetro, contexto)` dispara em todos os cenários, com e sem defeito. A tabela mostra a janela em que as anomalias acontecem, em segundos desde o início da sessão:

| perfil | parâmetro | contexto | ocorrências | janela | maior \|z\| | sentido do desvio |
|---|---|---|--:|--:|--:|---|
| `normal` | `catalyst_temp_b1s1` | `parado_quente` | 26 | 364–389 s | 4.27 | abaixo da média |
| `urbano` | `catalyst_temp_b1s1` | `urbano` | 62 | 4–73 s | 7.08 | abaixo da média |
| `rodovia` | `catalyst_temp_b1s1` | `rodovia` | 72 | 4–75 s | 7.23 | abaixo da média |
| `superaquecimento` | `catalyst_temp_b1s1` | `parado_quente` | 231 | 159–389 s | 47.72 | abaixo da média |

### Causas

São **dois mecanismos distintos**, não um só, e a janela em que cada parâmetro dispara já os separa: um é preso à partida do motor, o outro começa no instante em que o parâmetro anda o primeiro passo de quantização, onde quer que isso caia na sessão. O que os dois têm em comum é o sentido — todos os desvios apontam para *abaixo* da média — e a causa de fundo: um parâmetro cujo comportamento normal o modelo estatístico não representa.

#### `catalyst_temp_b1s1`

Janela por perfil: `normal` 364–389 s · `urbano` 4–73 s · `rodovia` 4–75 s · `superaquecimento` 159–389 s. Concentrado na primeira metade da sessão.

É aquecimento, não defeito. O catalisador sobe de forma assintótica da temperatura ambiente até ~420 °C com constante de tempo de 90 s. O contexto operacional (§12.2) é classificado só por velocidade e temperatura de arrefecimento: ele não sabe que o catalisador ainda está frio. As primeiras leituras de cada partida caem no mesmo balde estatístico das leituras de regime, cuja média é ~420 °C com desvio pequeno, e ficam a vários σ de distância.

A guarda de debounce do §12.4 (5 amostras excedentes numa janela de 10) não filtra isso, porque o desvio é sustentado por dezenas de segundos — não é o pico isolado que a guarda foi feita para descartar.

O desvio extremo no perfil `superaquecimento` é o mesmo mecanismo, agravado: como o arrefecimento sobe mais rápido, o contexto vira `parado_quente` mais cedo, num ponto em que o catalisador está ainda mais frio do que estaria num aquecimento normal. O parâmetro não é afetado pela falha; o *instante da transição de contexto* é.

Saídas possíveis: levar o tempo desde a partida para dentro da classificação de contexto, segmentar a baseline por fase de aquecimento, ou suprimir a avaliação enquanto um parâmetro de variação monotônica não estabilizar.

Nada disso foi corrigido — é resultado de medição, não de ajuste.

## 7. Quantização do PID contra o piso de σ — defeito encontrado e corrigido

As leituras deste experimento passam pela codificação em bytes do PID e voltam pelo decodificador do app (§8) — é o mesmo caminho de um adaptador real. O valor que chega à baseline é portanto **quantizado**: a temperatura de arrefecimento anda de 1 em 1 °C, o nível de combustível de 0,39% em 0,39%. Foi essa mudança no gerador de evidências que expôs um defeito na especificação do §12.4 — não no detector.

### O defeito

O §12.4 previu o problema de σ pequeno demais e criou um piso por PID, mas declarou sete pisos à mão e deixou os outros dezesseis no genérico de 0.05. Esse valor é **menor que o passo de quantização de boa parte dos PIDs**: um parâmetro que fica muito tempo no mesmo degrau acumula baseline com σ perto de zero, e a menor mudança observável — um único degrau — vira um evento de vários σ sem que nada tenha acontecido no veículo.

Varrendo os 23 PIDs do catálogo, **15 tinham o piso especificado abaixo do próprio passo de quantização** — `fuel_level`, o que disparou nas sessões, não era o pior nem estava sozinho:

| parâmetro | piso declarado | passo `q` | `q` / piso | \|z\| de um degrau, antes | origem do piso |
|---|--:|--:|--:|--:|---|
| `fuel_pressure` | 0.05 | 3.00 | 60.0× | **60.00** | genérico |
| `intake_map` | 0.05 | 1.00 | 20.0× | **20.00** | genérico |
| `intake_air_temp` | 0.05 | 1.00 | 20.0× | **20.00** | genérico |
| `run_time_since_start` | 0.05 | 1.00 | 20.0× | **20.00** | genérico |
| `distance_with_mil` | 0.05 | 1.00 | 20.0× | **20.00** | genérico |
| `barometric_pressure` | 0.05 | 1.00 | 20.0× | **20.00** | genérico |
| `ambient_air_temp` | 0.05 | 1.00 | 20.0× | **20.00** | genérico |
| `engine_oil_temp` | 0.05 | 1.00 | 20.0× | **20.00** | genérico |
| `short_fuel_trim_1` | 0.05 | 0.78 | 15.6× | **15.63** | genérico |
| `long_fuel_trim_1` | 0.05 | 0.78 | 15.6× | **15.63** | genérico |
| `timing_advance` | 0.05 | 0.50 | 10.0× | **10.00** | genérico |
| `fuel_level` | 0.05 | 0.39 | 7.8× | **7.84** | genérico |
| `absolute_load` | 0.05 | 0.39 | 7.8× | **7.84** | genérico |
| `catalyst_temp_b1s1` | 0.05 | 0.10 | 2.0× | **2.00** | genérico |
| `coolant_temp` | 0.80 | 1.00 | 1.3× | **1.25** | explícito no §12.4 |

Dois pontos que a tabela deixa ver. `fuel_pressure` estava 60× fora, muito pior que `fuel_level`, e só não disparou porque a física do simulador o mantém quase constante — era uma bomba armada. E `coolant_temp` é um dos sete pisos **explícitos** do §12.4: foi declarado 0,8 para um PID cujo passo é 1,0, ou seja, o erro não estava só no genérico.

#### O caso de σ = 0

No perfil `normal`, `fuel_level` em `parado_quente` acumulou 1980 amostras com **σ exatamente zero**: depois da quantização o parâmetro assumiu um único valor (71.76) durante toda a construção da baseline. Quando desceu um degrau, o Z-score dividiu 0,39 pelo piso de 0.05 e produziu |z| = 7,84 — crítico, na primeira mudança de valor que o parâmetro sofreu.

E o alerta não se resolvia sozinho, porque a guarda de contaminação do §12.5 agia contra ele: leituras com |z| acima do limiar não alimentam a baseline. Como toda leitura no novo patamar era anômala por esse critério, a baseline **congelava no valor antigo** e o parâmetro disparava indefinidamente. A guarda está certa para um defeito real — é ela que impede o "normal" de absorver a falha —, mas travava um parâmetro que só tinha andado um LSB.

#### O passo declarado bate com o dado?

`resolution` foi escrito a partir da fórmula do §8, então vale conferir contra o que o dado exportado de fato faz. Para cada PID, o menor passo observado no CSV tem de ser um múltiplo inteiro do passo declarado — o parâmetro pode pular degraus, nunca andar menos que um. **17 de 17 PIDs que variaram na sessão conferem.** Nenhuma divergência.

### A correção

O piso de σ de cada PID passou a ser `max(piso declarado no §12.4, q)`, onde `q` é o passo de quantização daquele PID. O `q` não é constante escrita à mão: virou o campo `resolution` de `PidDefinition`, declarado ao lado da função de decodificação de que deriva — para `fuel_level`, que decodifica `A·100/255`, o passo é 100/255. Todas as 23 fórmulas do §8 são afins, então o passo é constante ao longo da faixa e um único número basta por PID.

O piso é `q`, e não o desvio do ruído de quantização `q/√12 ≈ 0,289q`. Com `q/√12` um degrau inteiro ainda valeria |z| = √12 ≈ 3,46, acima do limiar de atenção — o alerta continuaria disparando. Com piso `q`, o mesmo degrau vale |z| = 1. O preço é perder sensibilidade a desvios menores que um degrau, que por definição não são observáveis naquele PID.

Os sete pisos explícitos continuam valendo onde já eram maiores que `q` (`engine_rpm` mantém 25 contra passo 0,25; `engine_load` mantém 1,5 contra 0,392). O piso só sobe. A guarda de contaminação do §12.5 não foi tocada.

O campo `resolution` tem um segundo consumidor previsto: a comparação com scanner comercial da seção 3.7 do TCC define consistência como divergência dentro da resolução declarada do PID, que é exatamente este número.

### Antes e depois

Mesmo gerador, mesmas onze sessões por perfil, mesma semente de tempo — a única diferença é o piso de σ. O estado anterior está preservado em `evidencias/sessoes/antes_correcao_piso.json`.

| perfil | anomalias antes | anomalias depois | parâmetros acusados antes | parâmetros acusados depois |
|---|--:|--:|---|---|
| `normal` | 382 | 26 | `fuel_level`, `catalyst_temp_b1s1` | `catalyst_temp_b1s1` |
| `urbano` | 382 | 62 | `fuel_level`, `catalyst_temp_b1s1` | `catalyst_temp_b1s1` |
| `rodovia` | 478 | 72 | `fuel_level`, `catalyst_temp_b1s1` | `catalyst_temp_b1s1` |
| `superaquecimento` | 1749 | 1393 | `coolant_temp`, `engine_oil_temp`, `fuel_level`, `catalyst_temp_b1s1` | `coolant_temp`, `engine_oil_temp`, `catalyst_temp_b1s1` |

#### A detecção do superaquecimento sobreviveu?

| parâmetro | contexto | ocorrências antes | depois | maior \|z\| antes | depois |
|---|---|--:|--:|--:|--:|
| `coolant_temp` | `parado_quente` | 580 | 580 | 8.41 | 8.41 |
| `engine_oil_temp` | `parado_quente` | 580 | 580 | 8.41 | 8.41 |

Anomalias de tendência (§12.5) no perfil de falha: 2 antes, 2 depois. **Inalterado — a correção não mexeu no que já funcionava.**

#### A baseline de `fuel_level` voltou a evoluir?

No perfil `normal`, `fuel_level` em `parado_quente`: **antes** n = 1980 com σ = 0 (congelada pela guarda do §12.5, que barrava toda leitura do patamar novo); **depois** n = 5940 com σ = 0.18. A baseline voltou a incorporar as leituras novas: com |z| = 1 por degrau, elas deixam de ser anômalas e voltam a alimentar Welford. Não foi preciso mexer no §12.5.

## 8. Limites deste resultado

- **É simulação.** `MockVehicle` é um modelo analítico: as temperaturas sobem por exponenciais suaves, sem ruído de sensor, sem histerese de termostato e sem a variação de carga de um motor real. O detector foi exercitado contra o comportamento que o modelo produz, não contra um veículo.
- **A baseline vem do perfil de referência.** As oito sessões de aquecimento usam `normal`, e só depois o cenário de falha é avaliado contra elas. É como o app funciona em campo (a baseline é o histórico do veículo e persiste entre sessões), mas o número não mede detecção sem histórico prévio.
- **Um cenário de falha, um veículo por cenário.** Não há taxa de falso positivo estatística nem sensibilidade medida sobre uma população: há um caso positivo e três negativos, todos sintéticos. Os falsos positivos da seção 6 são reprodutíveis justamente porque o simulador é determinístico — em campo, a mesma causa produziria uma taxa, não um valor exato.
- **A correção do piso custa sensibilidade abaixo de um degrau.** Com o piso em `q`, nenhum desvio menor que um passo de quantização pode ser classificado como anomalia naquele PID. É a troca deliberada da seção 7, e ela não perde informação real: um desvio menor que o passo não é observável pelo PID, com ou sem detector. Mas significa que a sensibilidade de cada parâmetro está agora limitada pela resolução com que a ECU o expõe — `fuel_pressure`, com passo de 3 kPa, é intrinsecamente grosseiro.
- **O σ = 0 era o pior caso, não o caso típico.** O simulador não tem ruído de sensor: num veículo real o nível de combustível oscila com o balanço do tanque, e a baseline dificilmente chegaria a σ exatamente zero. A quantização, essa sim, é real — um adaptador de verdade devolve os mesmos bytes, com a mesma resolução —, então o defeito existia em campo; o que o simulador fez foi expô-lo na forma mais extrema possível, que é justamente o que se quer de um cenário de teste.
- **A anomalia de tendência tem gatilho ajustado ao experimento.** São três sessões de avaliação porque o §12.5 exige três sessões consecutivas desviadas. Com duas, o desvio existiria e não viraria registro.
