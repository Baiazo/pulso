# Resumo da suíte de testes

> Saída completa e sem edição em [`flutter_test.txt`](flutter_test.txt).
> Os testes são de código, não de veículo: onde há hardware envolvido, quem
> responde é o simulador `MockTransport`/`MockVehicle` (§13). **Nenhum teste
> desta suíte tocou um carro real.**

## Total

**331 testes, 331 passando, 0 falhando.**

Contagem obtida com `flutter test --reporter json` (o repórter expandido
reimprime a mesma prova várias vezes; contar linhas da saída de texto dá um
número maior que o real). Arquivos com laço de vetores — `pid_catalog_test`
e `dtc_decoder_test` — declaram menos chamadas a `test(` do que os casos que
de fato executam, e é o número executado que está aqui.

## Por diretório de `test/`

| diretório | testes | o que cobre |
|---|--:|---|
| `test/analysis/` | 104 | Motor de análise — §12 (Welford, Z-score, EWMA, contexto pela regra e por agrupamento, migração de baselines, consumo, resolução de alertas). |
| `test/pids/` | 80 | Catálogo e decodificação de PIDs do Modo 01 — §8, SAE J1979. |
| `test/dtc/` | 15 | Decodificação de códigos de falha — §9, SAE J2012. |
| `test/elm327/` | 31 | Cliente e parser do ELM327 — §7 (handshake, fila serial, quadros, erros). |
| `test/transport/` | 19 | Simulador de adaptador/ECU no nível do protocolo bruto — §13. |
| `test/sampling/` | 9 | Agendador de amostragem por prioridade — §10 — e a ordem de leitura das entradas do contexto. |
| `test/data/` | 4 | Leitura de diagnóstico sobre o transporte (DTCs + freeze frame). |
| `test/db/` | 10 | Esquema Drift e repositórios locais — §11. |
| `test/export/` | 6 | Formatadores de exportação CSV/JSON — RF20. |
| `test/foreground/` | 2 | Serviço em primeiro plano — RNF10. |
| `test/presentation/` | 43 | Telas e controladores (teste de widget) — itens 11 a 18, e a opção de contexto. |
| `test/entities/` | 7 | `OperatingContext` como valor (regra e grupos) e sua serialização. |
| `test/` | 1 | Teste de fumaça da raiz. |
| **total** | **331** | |

## Por arquivo, e quais módulos de `lib/` cada um exercita

### `test/analysis/` — 104 testes

**`analysis_engine_test.dart`** — 5 testes

Testa o pipeline completo do AnalysisEngine sobre SQLite em memoria com repositorios reais: construcao de baseline sem falso positivo, anomalia pontual apos desvio, geracao de consumo_lh/consumo_kml a partir de fuel_rate (§12.7), tendencia sustentada so na 3a sessao consecutiva desviada em finalizeSession (§12.5) e reacao aos perfis do simulador de veiculo (superaquecimento vs normal).

Módulos exercitados: `lib/domain/analysis/analysis_engine.dart`, `lib/data/db/database.dart`, `lib/data/obd/transport/mock/mock_vehicle.dart`, `lib/data/repositories/anomaly_repository.dart`, `lib/data/repositories/baseline_repository.dart`, `lib/data/repositories/reading_repository.dart`, `lib/data/repositories/session_repository.dart`, `lib/data/repositories/trend_watch_repository.dart`, `lib/data/repositories/vehicle_repository.dart`, `lib/domain/entities/enums.dart`

**`anomaly_resolution_test.dart`** — 8 testes

Testa groupAndClassifyAlerts: agrupamento por (pidKey, tipo), marcacao de resolvido apos 3+ sessoes finalizadas sem recorrencia, reabertura do grupo quando ha recorrencia, sessoes em andamento nao contando para confirmacao e ordenacao dos grupos pelo ts mais recente.

Módulos exercitados: `lib/domain/analysis/anomaly_resolution.dart`, `lib/domain/entities/anomaly.dart`, `lib/domain/entities/session.dart`, `lib/domain/entities/enums.dart`

**`context_classifier_test.dart`** — 5 testes

Testa as fronteiras de classifyContext (§12.2): parado_frio/parado_quente no limiar de ECT 70, velocidade negativa tratada como parada, e os cortes urbano (ate 60 km/h) e rodovia (acima de 60).

Módulos exercitados: `lib/domain/analysis/context_classifier.dart`, `lib/domain/entities/enums.dart`

**`ewma_trend_detector_test.dart`** — 7 testes

Testa o EwmaAccumulator (null antes da primeira amostra, primeira amostra como valor inicial, formula alfa*x + (1-alfa)*anterior e convergencia lenta) e isTrendDeviated com o limiar de 1,5 sigma e o piso de sigma do §12.4.

Módulos exercitados: `lib/domain/analysis/ewma_trend_detector.dart`

**`fuel_estimator_test.dart`** — 9 testes

Testa fuelRateFromMaf com os fatores por combustivel (gasolina E27 0,364; etanol E100 0,530; flex reusando o da gasolina; E0 0,329), fuelEconomyKmL retornando indefinido com velocidade ou taxa zero, e estimateMafFromMap derivando MAF de RPM/MAP/IAT com efeito proporcional da VE (§12.6).

Módulos exercitados: `lib/domain/analysis/fuel_estimator.dart`, `lib/domain/entities/enums.dart`

**`welford_test.dart`** — 4 testes

Testa o WelfordAccumulator contra valores conhecidos: media e variancia amostral, ausencia de variancia definida para n=0 e n=1 (0 em vez de NaN/infinito), retomada do estado persistido via fromState e estabilidade numerica com 100 mil amostras.

Módulos exercitados: `lib/domain/analysis/welford.dart`

**`zscore_detector_test.dart`** — 20 testes

Testa as três guardas do §12.4 no detector de z-score: mínimo de 100 amostras, piso de desvio padrão por PID (com fallback genérico), faixas de severidade (atenção/sério/crítico a partir de |z| 3/4/6), o DebounceTracker 5-de-10 com janela deslizante e chaves independentes, e a montagem de debounceKey. Cobre também a correção do piso contra o passo de quantização: o piso subindo para `resolution` quando o valor declarado é menor, um degrau valendo |z| = 1, a preservação dos pisos explícitos maiores, o caso `coolant_temp` (declarado 0,8 para passo 1,0), os PIDs derivados do §12.7 que não têm passo, e o invariante de que todo PID do catálogo declara `resolution` positiva.

Módulos exercitados: `lib/domain/analysis/zscore_detector.dart`, `lib/domain/entities/enums.dart`

### `test/pids/` — 80 testes

**`monitor_status_decoder_test.dart`** — 4 testes

Verifica a decodificacao do PID 01 01 (Modo 01): estado da MIL, contagem de DTCs ignorando o bit 7, tipo de ignicao (spark/compression) e o mapa de monitores suportados/prontos, incluindo o conjunto especifico de diesel (boost_pressure, nmhc_catalyst).

Módulos exercitados: `lib/data/obd/pids/monitor_status_decoder.dart`

**`pid_catalog_test.dart`** — 72 testes

Verifica a integridade do catalogo de PIDs (sem duplicata de key ou (mode,pid), min<=max), a busca por key e por codigo, um conjunto grande de vetores golden de decodificacao com extremos de faixa, e as guardas de erro OutOfRangeError e ByteCountMismatchError.

Módulos exercitados: `lib/data/obd/pids/pid_catalog.dart`, `lib/data/obd/pids/pid_decoder.dart`, `lib/core/errors.dart`

**`supported_pids_test.dart`** — 4 testes

Verifica a descoberta de PIDs suportados por bitmap contra o MockTransport (conjunto retornado igual ao catalogo + PID 01, e parada da varredura em 0140 quando o bit de continuacao desliga, sem consultar 0160) e o filtro filterSupportedCatalog.

Módulos exercitados: `lib/data/obd/pids/supported_pids.dart`, `lib/data/obd/pids/pid_catalog.dart`, `lib/data/obd/elm327/elm327_client.dart`, `lib/data/obd/transport/obd_transport.dart`, `lib/data/obd/transport/mock_transport.dart`, `lib/core/result.dart`, `lib/core/errors.dart`

### `test/dtc/` — 15 testes

**`dtc_decoder_test.dart`** — 15 testes

Verifica a decodificacao de DTCs de 2 bytes (seis vetores P/C/B/U, generico vs especifico do fabricante, sistema pelos 2 bits altos), o descarte de pares 0000 de preenchimento em decodeDtcFrame e as tres saidas de describeDtc (descricao catalogada, nota de fabricante, nota de generico nao documentado).

Módulos exercitados: `lib/data/obd/dtc/dtc_decoder.dart`, `lib/data/obd/dtc/dtc_catalog.dart`

### `test/elm327/` — 31 testes

**`elm327_client_test.dart`** — 9 testes

Verifica o cliente ELM327 rodando sobre o MockTransport: serializacao da fila (50 requisicoes concorrentes saem uma a uma e em ordem), handshake, NO DATA virando NoDataError em vez de falha fatal, timeout de comando sem resposta (RNF04), leitura/limpeza de DTCs e leitura do VIN, e o modo de validacao (ATH1 via setHeadersEnabled e captura do par comando/resposta bruta por onRawFrame).

Módulos exercitados: `lib/data/obd/elm327/elm327_client.dart`, `lib/data/obd/elm327/elm327_commands.dart`, `lib/data/obd/transport/mock_transport.dart`, `lib/data/obd/transport/mock/mock_vehicle.dart`, `lib/data/obd/transport/obd_transport.dart`, `lib/data/obd/pids/pid_decoder.dart`, `lib/data/obd/dtc/dtc_decoder.dart`, `lib/core/errors.dart`, `lib/core/result.dart`

**`response_parser_test.dart`** — 22 testes

Verifica o parser de respostas do ELM327: limpeza de eco e de cabecalho CAN, tolerancia a espacos entre bytes, reagrupamento multi-frame ISO-TP do VIN, distincao entre resposta textual de comando AT e hexadecimal, reconhecimento dos tokens de erro do §7.4, tratamento de SEARCHING... como transitorio, ParseError para lixo/truncado ou multi-frame incompleto, e a deteccao de prompt completo por hasCompletePrompt.

Módulos exercitados: `lib/data/obd/elm327/response_parser.dart`, `lib/core/errors.dart`

### `test/transport/` — 19 testes

**`mock_transport_test.dart`** — 19 testes

Verifica o simulador de adaptador/veiculo no nivel do protocolo bruto: handshake (ATZ/ATE0/ATL0/ATS0/ATH0/ATDP e ATH1 ligando o cabecalho CAN), bitmaps de PIDs suportados em 0100/0140 incluindo bits de continuacao, presenca e sumico do eco antes/depois do ATE0, consulta de PID Modo 01 (RPM em marcha lenta, NO DATA forcado e PID fora do catalogo), falhas de comunicacao (forceTimeoutOnce e simulateDisconnect fazendo write falhar), DTCs nos Modos 03/04 com o perfil dtcAtivo, e o VIN multi-frame do Modo 09.

Módulos exercitados: `lib/data/obd/transport/mock_transport.dart`, `lib/data/obd/transport/mock/mock_vehicle.dart`, `lib/data/obd/dtc/dtc_decoder.dart`

### `test/sampling/` — 9 testes

**`sampling_scheduler_test.dart`** — 9 testes

Verifica o agendador de amostragem ponta a ponta contra o mock com banco Drift em memoria: o rodizio por prioridade (PIDs de alta gravados todo ciclo, media a cada 5, baixa a cada 30), a coerencia do contexto persistido com a velocidade/ECT conhecidas no instante da leitura, e o calculo de taxa efetiva por PID em effectiveHzByPid.

Módulos exercitados: `lib/data/obd/sampling/sampling_scheduler.dart`, `lib/data/obd/elm327/elm327_client.dart`, `lib/data/obd/pids/supported_pids.dart`, `lib/data/obd/transport/mock_transport.dart`, `lib/data/obd/transport/mock/mock_vehicle.dart`, `lib/data/db/database.dart`, `lib/data/repositories/reading_repository.dart`, `lib/data/repositories/session_repository.dart`, `lib/data/repositories/vehicle_repository.dart`, `lib/domain/entities/enums.dart`

### `test/data/` — 4 testes

**`dtc_reader_test.dart`** — 4 testes

Verifica a leitura de diagnostico sobre o MockTransport: readAllDtcs consultando os tres modos e separando ativos/pendentes/permanentes (com DTC injetado e com nenhum guardado) e readFreezeFrameSnapshot extraindo rotacao/velocidade/temperatura do motor/carga do freeze frame do Modo 02, devolvendo snapshot vazio quando nao ha DTC em vez de falhar.

Módulos exercitados: `lib/data/obd/dtc/dtc_reader.dart`, `lib/data/obd/dtc/dtc_decoder.dart`, `lib/data/obd/elm327/elm327_client.dart`, `lib/data/obd/transport/mock_transport.dart`

### `test/db/` — 10 testes

**`repositories_test.dart`** — 10 testes

Verifica, contra um banco Drift em memoria, a existencia do indice composto idx_readings_session_pid_ts e o CRUD de cada repositorio local: veiculo e PIDs suportados, inicio/fim/watch de sessao, leituras filtradas por pid_key, DTC com freeze frame, upsert de baseline (Welford, variancia m2/(n-1)), anomalias em ordem decrescente e quadros brutos do modo de validacao.

Módulos exercitados: `lib/data/db/database.dart`, `lib/data/repositories/vehicle_repository.dart`, `lib/data/repositories/session_repository.dart`, `lib/data/repositories/reading_repository.dart`, `lib/data/repositories/dtc_repository.dart`, `lib/data/repositories/baseline_repository.dart`, `lib/data/repositories/anomaly_repository.dart`, `lib/data/repositories/raw_frame_repository.dart`, `lib/domain/entities/enums.dart`

### `test/export/` — 6 testes

**`session_export_formatter_test.dart`** — 6 testes

Testa buildReadingsCsv (cabecalho exato ts,pid_key,valor,unidade,contexto, linhas com unidade resolvida para PID de catalogo e derivado, e fallback de unidade vazia para pid desconhecido) e buildSessionExportJson (apenas as chaves sessao/baselines/anomalias, serializacao via toJson das entidades e listas vazias quando nao ha dados) — RF20.

Módulos exercitados: `lib/domain/export/session_export_formatter.dart`, `lib/domain/entities/reading.dart`, `lib/domain/entities/session.dart`, `lib/domain/entities/baseline.dart`, `lib/domain/entities/anomaly.dart`, `lib/domain/entities/enums.dart`

### `test/foreground/` — 2 testes

**`foreground_service_test.dart`** — 2 testes

Verifica que start/stopCollectionForegroundService sao best-effort: completam sem lancar nem travar quando nao ha canal de plataforma disponivel (cenario de teste/desktop), regressao do bug em que startFor travava esperando essa chamada.

Módulos exercitados: `lib/presentation/foreground/foreground_service.dart`

### `test/presentation/` — 43 testes

**`alerts_test.dart`** — 2 testes

Verifica a tela de alertas: estado vazio sem veiculo e a separacao entre alerta aberto (card com selo de severidade, titulo do catalogo e o trio observado/esperado/desvio) e alerta resolvido apos 3+ viagens sem repetir, com as contagens do cabecalho.

Módulos exercitados: `lib/presentation/alerts/alerts_screen.dart`, `lib/presentation/providers/app_providers.dart`, `lib/data/db/database.dart`, `lib/domain/entities/enums.dart`

**`connection_flow_test.dart`** — 6 testes

Verifica o fluxo de conexao ponta a ponta: tela de abertura com os dois caminhos, modo demonstracao conectando via mock ate o painel ao vivo (handshake + descoberta de PIDs + RPM), listagem de dispositivos do MockDeviceScanner, botao de voltar da busca, queda limpa para a tela de erro quando nao ha permissao de Bluetooth, e a tela de erro com titulo, passos numerados e botao de nova tentativa.

Módulos exercitados: `lib/presentation/connection/connection_flow_screen.dart`, `lib/presentation/connection/connection_controller.dart`, `lib/presentation/connection/connection_state.dart`, `lib/presentation/providers/active_session_controller.dart`, `lib/presentation/providers/app_providers.dart`, `lib/data/obd/transport/device_scanner.dart`, `lib/data/db/database.dart`

**`diagnostics_test.dart`** — 1 testes

Verifica o fluxo de diagnostico com um P0133 injetado no MockTransport: leitura e exibicao do DTC ativo na lista, freeze frame no detalhe, e apagamento pela tela de confirmacao ate a lista voltar ao estado vazio.

Módulos exercitados: `lib/presentation/diagnostics/dtc_list_screen.dart`, `lib/presentation/diagnostics/dtc_detail_screen.dart`, `lib/presentation/diagnostics/clear_dtcs_confirmation_screen.dart`, `lib/presentation/providers/app_providers.dart`, `lib/data/obd/dtc/dtc_decoder.dart`, `lib/data/obd/elm327/elm327_client.dart`, `lib/data/obd/transport/mock_transport.dart`, `lib/data/db/database.dart`, `lib/domain/entities/enums.dart`

**`driving_mode_test.dart`** — 2 testes

Verifica o modo direcao: exibicao dos quatro numeros grandes (velocidade, rotacao, temperatura do motor e consumo) lidos das readings da sessao ativa, a saida so por toque duplo (tela travada), e o aviso previo mostrado uma unica vez, persistido em SharedPreferences.

Módulos exercitados: `lib/presentation/driving/driving_mode_screen.dart`, `lib/presentation/driving/driving_mode_disclaimer.dart`, `lib/presentation/providers/active_session_controller.dart`, `lib/presentation/providers/app_providers.dart`, `lib/data/obd/sampling/sampling_scheduler.dart`, `lib/data/obd/elm327/elm327_client.dart`, `lib/data/obd/transport/mock_transport.dart`, `lib/data/repositories/reading_repository.dart`, `lib/data/repositories/session_repository.dart`, `lib/data/repositories/vehicle_repository.dart`, `lib/data/db/database.dart`, `lib/domain/entities/enums.dart`

**`trips_test.dart`** — 2 testes

Verifica a tela de viagens: estado vazio sem sessao, listagem apenas das sessoes finalizadas (ignorando a em andamento) com distancia e consumo medio, e a navegacao para o detalhe da viagem com os graficos de velocidade e rotacao.

Módulos exercitados: `lib/presentation/trips/trips_list_screen.dart`, `lib/presentation/trips/trip_detail_screen.dart`, `lib/presentation/providers/app_providers.dart`, `lib/data/db/database.dart`, `lib/domain/entities/enums.dart`

**`validation_mode_test.dart`** — 1 testes

Verifica o modo de validacao: estado inicial desligado com lista vazia, o switch ligando a captura (via setValidationMode/ATH1 no client) e o aparecimento do comando 010C na lista de quadros brutos apos uma leitura de PID disparada manualmente.

Módulos exercitados: `lib/presentation/validation/validation_mode_screen.dart`, `lib/presentation/connection/connection_controller.dart`, `lib/presentation/connection/connection_state.dart`, `lib/presentation/providers/active_session_controller.dart`, `lib/presentation/providers/app_providers.dart`, `lib/data/obd/elm327/elm327_client.dart`, `lib/data/obd/pids/pid_decoder.dart`, `lib/data/obd/sampling/sampling_scheduler.dart`, `lib/data/obd/transport/mock_transport.dart`, `lib/data/repositories/reading_repository.dart`, `lib/data/repositories/session_repository.dart`, `lib/data/repositories/vehicle_repository.dart`, `lib/data/db/database.dart`, `lib/domain/entities/enums.dart`

**`vehicle_screen_test.dart`** — 2 testes

—

Módulos exercitados: `—`

### `test/` — 1 testes

**`widget_test.dart`** — 1 testes

Teste de fumaca: verifica que PulsoApp sobe dentro de um ProviderScope sem erro e renderiza a tela de abertura com os textos PULSO e CONECTAR UM ADAPTADOR.

Módulos exercitados: `lib/app.dart`


## Cobertura por camada (RNF07)

Gerada com `flutter test --coverage`; o `lcov.info` bruto está em
[`logs/lcov.info`](logs/lcov.info). O RNF07 pede **≥ 80% nas camadas de
decodificação e análise** — é o que as quatro primeiras linhas medem, e as
quatro passam.

| camada | linhas cobertas | % |
|---|--:|--:|
| Decodificação — PIDs (lib/data/obd/pids/) | 81/83 | **97.6%** ✓ |
| Decodificação — DTCs (lib/data/obd/dtc/) | 45/52 | **86.5%** ✓ |
| Decodificação — ELM327 (lib/data/obd/elm327/) | 173/189 | **91.5%** ✓ |
| Análise (lib/domain/analysis/) | 171/172 | **99.4%** ✓ |
| Exportação (lib/domain/export/) | 15/15 | **100.0%** |
| Entidades (lib/domain/entities/) | 93/283 | **32.9%** |
| Simulador/transporte (lib/data/obd/transport/, sampling/) | 345/428 | **80.6%** |
| Repositórios + banco (lib/data/repositories/, lib/data/db/) | 1272/4087 | **31.1%** |
| Interface (lib/presentation/) | 1369/1716 | **79.8%** |
| Outros (`lib/core/`, `app.dart`, `main.dart`) | 21/28 | 75.0% |
| **total do projeto** | **3585/7053** | **50.8%** |

O total de 50,8% não contradiz o RNF07: ele é puxado para baixo por
`lib/data/db/database.g.dart`, código gerado pelo `drift_dev` que responde
sozinho pela maior parte das linhas não cobertas de `Repositórios + banco`,
e por `lib/domain/entities/`, que é quase inteiramente `toJson`/`fromJson` —
exercitados só nas entidades que a exportação (RF20) serializa. O requisito
é escrito por camada, e por camada ele é atendido.

## Testes do contexto operacional por agrupamento

Acrescentados com a opção de contexto por agrupamento
([`contexto_comparacao.md`](contexto_comparacao.md)). Cada um foi conferido
por mutação: o código testado foi quebrado de propósito, o teste tinha de
falhar, e o código foi restaurado — em mais de 60 mutações, nenhuma passou
despercebida no fim (uma passou na primeira versão dos testes, e o teste foi
reforçado).

| arquivo | testes | o que cobre |
|---|--:|---|
| `test/analysis/context_clustering_test.dart` | 17 | k-means determinístico (sem número aleatório), silhueta, escolha de k com participação mínima de 10 %, ordem canônica dos grupos, portão de novidade, ida e volta pelo JSON, teto efetivo do tempo desde a partida (viagem mais longa que as de treino continua no grupo aquecido). |
| `test/analysis/context_clustering_empate_test.dart` | 1 | Ponto de treino equidistante de dois centróides: raio e participação seguem a mesma atribuição da classificação. |
| `test/analysis/context_tracker_test.dart` | 11 | Rastreador de contexto: igual à regra sem modelo, contadores de grupo/novidade/falta de dado, extrapolação do tempo desde a partida em segundos inteiros (a resolução do banco), estratégias e variáveis ausentes. |
| `test/analysis/context_model_service_test.dart` | 17 | Divisão das leituras em ciclos (inclusive com NO DATA), equivalência exata entre a migração e o processamento online com o modelo desde o início, partida a frio, treino após 3 sessões com dados, congelamento, versões distintas por variante, migração interrompida refeita do zero, sessão nunca encerrada, veículo sem o PID 1F. |
| `test/entities/operating_context_test.dart` | 7 | `OperatingContext` como valor: os quatro da regra com as mesmas strings e o mesmo `.name` do antigo enum, grupos `g<versão>_<índice>`, strings inválidas rejeitadas. |
| `test/sampling/sampling_scheduler_test.dart` | +6 | Primeiro ciclo sem leitura em `parado_*` numa sessão de rodovia (a correção do primeiro ciclo), tempo desde a partida lido uma vez e repetido só se falhar, ida e volta agendador → banco → migração com o contexto de cada leitura. |
| `test/presentation/context_*_test.dart` | 27 | Preferência da estratégia, rastreador entregue ao agendador, treino no fim da sessão sem travar o encerramento, telas com os grupos, rótulos dos grupos, estado do treino na tela do veículo. |
