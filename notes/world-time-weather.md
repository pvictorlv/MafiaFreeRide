# MafiaWorld: tempo e clima dinâmicos

Mod: `mods/lua/MafiaWorld/Scripts/main.lua` (+ `enabled.txt`). Módulo do MafiaFreeRide (o
coordenador adiciona `'world' = 'MafiaWorld'` ao `scripts/build-freeride.ps1`). Menu F12, seção
`world` do `config.ini`: `enabled`, `day_minutes` (24/48/96), `weather`, `rain_more`, `missions`,
`ground_wet`, `vehicle_wet`, `cover`, `thunder`, `fog_mode` (off/leve/normal). Sem teclas.

## Como o jogo faz horário e clima (verificado ao vivo, canal h)

- Não existe relógio contínuo nem sistema de clima global. O céu é um ator só,
  `BP_TOD_C` (`ANeroTimeOfDay`), em `NeroWorld.PersistentLevel`, obtido por
  `SubsystemBlueprintLibrary:GetWorldSubsystem(player, /Script/Nero.NeroTimeOfDaySubsystem):GetTODActor()`.
- Tudo vem de presets `UNeroTimeOfDayPreset` (DataAsset, `Parameters: FNeroTimeOfDayParameters` @0x30,
  0x300 bytes: `ClockTime` FTimecode, `Light` 0x140, `Camera` 0x38, `Atmosphere` 0x100, `Weather` 0x70).
  Só tipos simples e ponteiros de textura (sem arrays).
- `BP_TOD_C` (props): `ParametersCurrent` @0x12E8 (o que está na tela), `PreviousParameters` @0xCA0,
  `NewParameters` @0xFA0, `TimelineTransition` @0x518 (UTimelineComponent, comprimento 1.0),
  `FreeRideTimeOfDayLookup` @0x15F8 (`TMap<TSoftObjectPtr<Preset>, FGameplayTag>`, 7 entradas),
  herdado `CurrentPreset` @0x2C0 e `DefaultPreset` @0x298 (soft ptrs).
- Transição nativa: `BP_TOD_C:TransitionTOD(Target, PreviousPreset, TransitionType)`.
  `TransitionType` é a duração em segundos como texto (as tabelas de missão `DT_TOD_Main_*` usam
  "5", "20", "60", "90"; vazio = instantâneo). Ao vivo: "20" deu `PlayRate` 0.05 e o sol foi de
  alt 35 / az 100 (Day) a alt 9.5 / az 297 (Sunset) em 20 s, lido a cada 5 s; o relógio também
  interpola. A ORIGEM da interpolação é o preset `PreviousPreset`, não `ParametersCurrent`
  (transição Ash->Ash com Ash alterado saltou direto). `CurrentPreset` só muda no fim.
- O jogo lê os parâmetros do objeto preset na hora da transição: alterar `preset.Parameters` em
  memória muda o resultado (verificado: Ash com Night + az 222 -> tela com az 222).
- Transicionar para `DefaultPreset` (TODP__Dev_Default) deu parâmetros zerados e depois o céu
  voltou para Day. Não usar.
- Presets do Free Ride (relógio de sol `BP_Freeride_TOD_Sundial`, tags `NeroUI.TODPreset.*`):

  | preset | ClockTime | sol az/alt/int | notas |
  |---|---|---|---|
  | Sunrise | 06:30 | 70 / 5 / 12 | |
  | Day | 13:00 | 100 / 35 / 8 | padrão do Free Ride (`DT_TOD_FreeRide_fr_010`) |
  | Sunset | 07:00 (sic) | 297 / 9.5 / 10 | |
  | Night | 03:00 | 200 / -2 / 0 | tem textura de relâmpago e foreground de tempestade |
  | Storm | 07:10 | 360 / 28 / 10 | `BackgroundLightnings`=true, névoa 0.045, HDR de tempestade |
  | Fog | 11:00 | 130 / 40 / 10 | névoa 0.3 |
  | Ash | 11:00 | 180 / 40 / 7.5 | LightningsIntensity 5000 (cinzas do vulcão) |

- Chuva: o jogo NÃO tem chuva global. Só existem `NS_Rain` (Niagara, `/Game/Nero/Effects/
  ParticleSystems/Environment/Water/`), `BP_RainVolume` (só um gatilho que aplica `GE_Rain` =
  molhar personagem) e chuva de cinemática. `EffectsChannels` é 0 em todos os presets.
- Raios: `BP_Lightning_Local_C` (`/Game/Nero/Lighting/BP/`) com `LightningStrike()`, spotlight +
  Niagara, `LightIntensity` 10, `Ak Event` vazio (sem som de trovão).
- `UNeroTimeOfDaySubsystem:IsIndoor(FVector)` funciona (false na rua).
- `H13MissionSubsystem.SetFreeRideTimeOfDay(tag)` grava a escolha do relógio de sol no progresso;
  o mod não chama (regra 5: nada de missão/save). `GetFreeRideTimeOfDay` deu `None`.

## Molhado, cobertura e trovão (fase 3, 26/11 23:00-23:20)

- `FNeroTimeOfDayParameterWeather` (Nero.hpp @0x290, 0x70 bytes) **não tem** campo de umidade ou
  poças: só `BackgroundLightnings`, `ImageLightnings/Foreground/CloudsMask`,
  `ForegroundOpacity/RotationSpeed`, `LightningsIntensity/Speed`, `HighClouds*`, `Wind*`,
  `Sweatiness`, `SnowAmount` e `EffectsChannels`. Não existe `Wetness`, `Puddles`, `RainWetness`
  nem `WetnessIntensity` no struct (confirmado no SDK). O TOD não molha o chão.
- Chão molhado global: `MPC_GlobalParameterCollection`
  (`/Game/Nero/Materials/ParameterCollections/MPC_GlobalParameterCollection`) tem 34 escalares,
  incluindo `WetnessAmount`, `WetnessRoughnessSlope` (0.2), `WetnessRoughnessFlat` (0.1),
  `Sweatiness`, `SnowAmount`, `LandscapeSpecular`, `LandscapeRoughnessMin/Max`.
  `MPC_TOD` (`/Game/Nero/Lighting/BP/Components/`) só tem 3 vetores
  (TemperatureCompensation, TemperatureTintCompensation, VisualEffectsChannels) e 0 escalares;
  não serve para chuva. `UKismetMaterialLibrary:SetScalarParameterValue(world, MPC,
  FName("WetnessAmount"), v)` funciona ao vivo (0 -> 0.75 -> leitura 0.75; durante a chuva 1.0) e
  `GetScalarParameterValue` lê de volta. É a única chave global de molhado do chão encontrada.
- Carros: `AH13Vehicle:SetVehicleWetness(float, bool bAlsoToWheels)` e `GetVehicleWetness()`
  (`H13Vehicles.hpp`). Ao vivo, o mod molhou um `BP_CelesteMark2_C` a 1,4 m e a leitura voltou
  0.9987. `WetnessDryRate` (0x086C no CDO) é a secagem natural; o mod seca explicitamente com 0.
- `NS_Rain` é um `NiagaraSystem` preso ao RootComponent do jogador. As propriedades do sistema
  (`props` ao vivo) não oferecem oclusão/colisão de cena utilizável; não há como pedir ao Niagara
  para não atravessar o teto. A solução é esconder o componente quando o jogador está coberto.
- Wwise: `MS_Thunder_Roll_Outdoor_01` e `MS_Thunder_Roll_Indoor_01` existem em
  `/Game/Nero/WwiseAudio/Events/Mission_Specific/Mission_CH13_Opera/CH13_Opera/`.
  `UAkGameplayStatics:PostEventAtLocation(event, loc, rot, world)` devolve playing ID > 0 ao vivo
  (2698 outdoor, 2903 indoor). Duração 8,3-14,1 s; `MaxAttenuationRadius` = 0 (evento não
  espacializado; a sensação de distância vem do atraso). O `Ak Event` do
  `BP_Lightning_Local_C` continua vazio; o mod não usa esse campo.
- Detecção de teto: `UKismetSystemLibrary:LineTraceSingle(contexto, inicio, fim, 0, false,
  {player}, 0, hitTable, true, ...)` funciona com uma tabela Lua como FHitResult de saída
  (padrão do `LineTraceMod`, canal TraceTypeQuery1 = 0). Testado ao vivo em varreduras pequenas.
  O trace começa 1 m acima do `K2_GetActorLocation` (medido ao vivo: a origem do ator fica ~90 cm
  acima do chão), senão toldos baixos (~2,5 m do chão) ficariam acima do início do trace.

## Neblina: teto jogável (bug relatado em 26/11)

- Causa: o preset `TODP_Freeride_Fog` tem `Atmosphere.HeightFogDensity=0.3` e
  `Atmosphere.SecondFogDensity=0.3` (o Storm usa 0.045 e 0.001), `SecondFogOffset=0` e
  `VolumetricExtinctionScale=1.5`. A composição antiga misturava 100% do preset Fog e ainda somava
  uma névoa noturna; com chuva/tempestade ou à noite a visibilidade ficava zero.
- Correção no `compose()` (antes do `TransitionTOD`, no slot Ash/Fog): a mistura com o preset Fog
  agora usa no máximo `FOG_LIMITS[modo].strength` (normal 0.30, leve 0.15) e o resultado é
  **sempre** limitado no slot: `HeightFogDensity <= 0.06` (leve 0.03),
  `SecondFogDensity <= 0.005` (leve 0.0025), `VolumetricExtinctionScale <= 1.2` (leve 1.1) e a
  névoa noturna <= 0.04 (leve 0.02). Se `W.storm >= 0.05`, a névoa é ignorada por completo
  (nunca soma fog com tempestade; o céu/atmosfera ficam os do Storm).
- Estado `fog`: duração 90-180 s (antes 150-300), chance 0.20 (leve 0.12) e só entre 4h30 e 9h30.
  `fog_mode=off` faz o estado não ser escolhido e zera o peso `fog` (o blend antigo não aplica).
- Menu F12: opção **Neblina** (`desligada`/`leve`/`normal`), persistida em `config.ini` na chave
  `fog_mode` da seção `world`.
- Teste ao vivo lendo o slot Ash direto (o mesmo que o `TransitionTOD` recebe), sem transição:

  | caso (hora) | HeightFogDensity | SecondFogDensity | Extinction | Offset | Aerial |
  |---|---|---|---|---|---|
  | fog puro dia (7h) | 0.0600 | 0.0050 | 1.15 | 2287 | 0.898 |
  | fog+rain dia (13h) | 0.0600 | 0.0050 | 1.15 | 10983 | 0.908 |
  | fog+storm dia (13h) | 0.0450 | 0.0010 | 1.00 | 15000 | 1.000 |
  | fog noite (1h) | 0.0430 | 0.0050 | 1.01 | 0 | 0.040 |
  | fog+storm noite (1h) | 0.0360 | 0.0050 | 1.00 | 1500 | 0.109 |
  | fog OFF dia (7h) | 0.0186 (base) | 0.0050 (base) | 1.00 | 3267 | 0.854 |
  | fog leve dia (7h) | 0.0300 | 0.0025 | 1.08 | 2777 | 0.876 |

  O pior caso (fog puro/chuva) fica em 0.06, pouco acima do Storm nativo (0.045) e 5x abaixo
  do preset Fog (0.3); o secundário cai de 0.3 para 0.005. Com storm, os valores são exatamente
  os do Storm (fog fora).
- Teste na tela: `tests/world_fog_test.lua` aplica cada caso com `TransitionTOD` curto (0.2 s),
  congela os pesos e lê `ParametersCurrent` (o que está renderizado). Os cinco casos deram
  exatamente os valores da tabela acima (H=0.0600/0.0600/0.0450/0.0430/0.0360), provando que o
  clamp chega à tela e a visibilidade não fica zero. O script restaura fade/rainMin/groundWet/
  hora/clima no fim.

## Como o mod funciona

1. A cada `SEGMENT_S` (15 s reais) o mod calcula a hora daqui a ~14 s e monta os parâmetros:
   mistura numérica (143 campos float/int, lista gerada do `Nero.hpp`) entre os presets-chave
   Night(0-4.5) -> Sunrise(6.5) -> Day(9.5-16.5) -> Sunset(19.5) -> Night(21-24), com curva
   própria do sol (az 70->297, alt até 38 às 13h). Texturas e booleanos vêm do preset dominante
   por cópia de struct inteira (memória do jogo, nada montado à mão).
2. Clima por cima: pesos suavizados (60 s) `cloud`, `rain`, `storm`, `fog`. De dia mistura
   Atmosphere/Camera/Weather com Storm e usa o HDR e o `Weather` de Storm acima de 50 %; de noite
   só liga relâmpagos de fundo (textura do próprio Night). Sol escurece até 65 %. Neblina mistura
   com Fog só entre 4h30 e 9h30, no máximo 30% (leve 15%) e com teto de densidade; com tempestade
   a névoa é desligada (ver seção própria).
3. Escreve o resultado no preset `TODP_Freeride_Ash` (slot alvo), copia `ParametersCurrent` para
   `TODP_Freeride_Fog` (slot origem, assim não há salto) e chama
   `TransitionTOD(softAsh, softFog, "14.2")`. Os soft ptrs são as chaves do
   `FreeRideTimeOfDayLookup` (lidos do jogo). Os originais de Ash e Fog ficam em cópias
   transientes no RootSet e voltam quando o mod solta o céu (missão, desligar, Shutdown).
4. Chuva: `NiagaraFunctionLibrary:SpawnSystemAttached(NS_Rain, RootComponent do jogador, ...)`
   com chuva >= 0.35; `SetVisibility(false)` em interiores (`IsIndoor`) e sob teto/toldo: 5 traces
   verticais (centro + 4 pontos a 1,2 m) de 1 m acima do ator (≈1,9 m do chão) até 10 m acima do
   ator; 3+ acertos = coberto.
   Histerese: com 2 acertos mantém o estado anterior (evita piscar). O Niagara não tem oclusão,
   então esconder o sistema é o que impede a chuva de atravessar o teto. Destruída quando a chuva passa.
   Tempestade >= 0.6: um `BP_Lightning_Local_C` (tag `MafiaWorld`) nasce a 60-150 m e 30-60 m
   acima do jogador a cada 8-25 s, `LightningStrike()`, e o anterior é destruído.
5. Molhado: `UKismetMaterialLibrary:SetScalarParameterValue(world, MPC_GlobalParameterCollection,
   FName("WetnessAmount"), chuva)` a cada 1 s (só escreve quando muda > 0.01); o valor original
   (0) é lido antes e restaurado quando o mod solta o céu. Carros num raio de 80 m (até 60 por
   varredura, a cada 8 s) recebem `H13Vehicle:SetVehicleWetness(peso, true)`; com chuva < 0.35
   o mod seca os carros que molhou (`SetVehicleWetness(0, true)`) e esquece os destruídos.
6. Trovão: cada raio local agenda `MS_Thunder_Roll_Outdoor_01` (ou `Indoor_01` se o jogador está
   em interior) via `AkGameplayStatics:PostEventAtLocation`, com atraso = distância 3D/343 m/s
   limitado a 0,15-0,6 s. Usa `ExecuteInGameThreadWithDelay` (one-shot) e guarda os handles para
   cancelar ao soltar o céu. **Não usar `LoopInGameThreadWithDelay` para one-shot**: ele é um timer
   repetitivo e postava o trovão a cada 0,29 s (bug observado e corrigido em 26/11).
7. Clima: estados clear/cloudy/rain/storm/fog com duração aleatória (clear 5-15 min, cloudy 3-7,
   rain 2.5-6, storm 2-5, fog 2.5-5). Chuva/tempestade 1.4x mais prováveis das 13h às 19h,
   0.8x de madrugada; "chuva mais frequente" dobra.
8. Relógio: tempo de jogo (`GetTimeSeconds`, para na pausa). Se o céu muda por fora (relógio de
   sol do Free Ride), o mod adota a hora do preset escolhido (Day=13h, Sunset=19h30...; Storm vira
   clima tempestade) e segue. Transição alheia em andamento: espera.
9. Missões: fora de `Progression.Mode.FreeRide` ou com `IsActiveJobActivity`, o mod solta tudo e
   não age (opção "Em missões", padrão desligada).

## Verificado ao vivo (canal h, estado MafiaDevTools, 26/11 20:50-21:05)

- `TransitionTOD` Day->Sunset em 20 s e Day->Night em 6 s, lidos de volta.
- Mod completo rodando (loop de 1 s), dia de 48 min:
  `20:59:52 hora 13:09, céu 13:08 sol alt 37.5 az 183` ->
  `21:00:13 13:19 alt 36.9 az 186` -> `21:00:33 13:29 alt 36.3 az 189` ->
  `21:00:54 13:40 alt 35.7 az 192` -> `21:01:14 13:49 alt 35.2 az 195` (preset na tela: Ash = slot do mod).
- `SetWeather("rain")` às 14:02: pesos 0.34 -> 0.60 -> 0.75 em ~45 s, `chuvaFX true` (NS_Rain criado),
  sol 8.00 -> 5.69, névoa 0.0115 -> 0.0263.
- Composição sem tocar na tela (só no slot): 08:00 claro alt 15.5; 13:00 tempestade int 2.8, névoa
  0.045, relâmpagos true, HDR de tempestade; 23:00 tempestade relâmpagos true com HDR noturno;
  restauração do slot Ash conferida (LightningsIntensity 5000 de volta).
- Raio local: spawn + `LightningStrike()` (timeline tocando).
- Jogo despausado (`IsGamePaused` false; entre 21:02:50 e 21:12 o jogo ficou pausado pela perda de
  foco e o relógio do mod parou junto, como esperado).
- Chuva -> tempestade (`SetWeather("storm")` às 14:38): tempestade 0.27 -> 0.52 -> 0.77 -> 1.00 em ~60 s;
  a partir de 0.77 `relâmpagos true` no `ParametersCurrent` da tela e raio local vivo (`raio true`);
  sol 3.58, névoa 0.040, `chuvaFX true`.
- Volta ao claro + entardecer (`SetWeather("clear")`, `SetHour(19.0)`): 19:07 alt 11.6 -> 19:29 alt 9.4
  -> 19:37 alt 8.4 az 298, pesos 0.76 -> 0.00, chuva Niagara destruída, relâmpagos false.
- Noite: 20:40 alt 0.6 int 2.28 -> 20:49 alt -0.6 int 1.26 -> 20:59 alt -1.7 int 0.24 (preset Night).
- Amanhecer (`SetHour(5.9)`): 06:03 alt 3.4 az 68 -> 06:12 alt 4.0 -> 06:22 alt 4.6, int 9.2 -> 11.3.
- Morte/respawn do jogador (2x, causadas por testes de outros agentes) recarregam o preset Day.
  A 1ª versão adotava isso como "relógio de sol" e voltava para 13:00; corrigido: pawn novo não conta
  como mudança externa (o relógio do mod segue). `SetHour` também não é mais sobrescrito.
- `Shutdown()` no fim: slots restaurados (Ash LightningsIntensity 5000, Fog névoa 0.3), loop cancelado,
  chuva e raio destruídos. O mod NÃO ficou rodando no canal h.

### Fase 3: chão/carros molhados, toldos e trovão (canal v, 26/11 23:00-23:25)

- Fonte recarregada por `dofile` no Free Ride (janela do jogo sem foco, `IsGamePaused` false);
  loop, hora, preset Ash e transições continuaram funcionando.
- `SetWeather("rain")`: pesos subiram 0 -> 1.0; `chuvaFX true` e `vis true` em área aberta.
  `WetnessAmount` do MPC acompanhou a chuva (0.23 -> 1.0) e foi lido de volta pelo
  `KismetMaterialLibrary` de forma independente. `chão` do Status = 1.00.
- Carros: a varredura automática molhou 5 carros; `GetVehicleWetness()` de um
  `BP_CelesteMark2_C` a 1,4 m devolveu 0.9987. Um carro que continuou na lista a 718 m lia 0.0
  (fora do raio de 80 m o mod não reaplica; ele só é tocado de novo na secagem geral).
- Trovão: `PostEventAtLocation` devolveu playing ID 2698 (outdoor) e 2903 (indoor); o atraso
  agendado para 100 m foi 0.29 s. **Bug pego ao vivo:** `LoopInGameThreadWithDelay` é timer
  repetitivo (docs: "continues until cancelled"), então o callback postava o trovão a cada 0,29 s
  (último id 4781 em t=111.76). Corrigido para `ExecuteInGameThreadWithDelay` (one-shot) com
  handles em `_G.MafiaWorld_thunderHandles` e cancelamento em `release`/troca de mundo.
  O loop antigo da versão com bug ficou órfão, mas a geração `MafiaWorld_thunderGen` foi trocada
  e ele não posta mais. Re-testado depois do fix: `scheduleThunder` a 100 m -> delay 0.2915;
  `lastThunder` id=98 (ok/outdoor), e duas leituras com 2 s de intervalo deram o mesmo id e o
  mesmo t (7.05) — não repetiu.
- Cobertura: `LineTraceSingle` com tabela Lua de FHitResult funcionou em testes pequenos; o mod
  faz 5 traces verticais por segundo enquanto chove. Tentativa com a trava do jogador: teleporte
  para a área de casas conhecida de uma sessão anterior (-102965,80852); o chão/collision carregou
  (`groundZ=3545`), mas uma grade 7x7 de traces (±7,5 m) deu **0/49** tetos nessa sessão (a
  geometria detalhada não estava lá/streamada como antes). O jogador foi restaurado exatamente à
  origem (-1987,-56897,15501), a trava removida e o clima deixado em clear. Uma grade 5x5 local
  também deu 0/25: campo aberto. **Teste final sob toldo real segue pendente.** O início do trace
  foi ajustado depois para 1 m acima do ator (medido ~90 cm acima do chão), mas essa última edição
  não foi recarregada no jogo (ficou para a integração).
- Encerramento dos testes: `SetWeather("clear")` disparado. Confirmado depois: pesos 0.00,
  `chuvaFX false`, `chão 0.00`, `carros 0` — o mod secou tudo sozinho.

## Suposições / não verificado

- Aparência na tela: a janela do jogo não estava visível, então não há print. Tudo foi verificado
  por leitura de estado (`ParametersCurrent`, `CurrentPreset`, componente ativo).
- `NS_Rain` preso ao jogador: não sei o tamanho da área que ele cobre nem a densidade.
- Intensidade dos relâmpagos de fundo à noite (`NIGHT_LIGHTNING_INT` = 2) foi chutada.
- Custo: com o sol andando sempre, o BP_TOD reaplica parâmetros a cada quadro durante a transição
  (como nas transições de missão) e mexe na luz direcional (cache de VSM). Não medi FPS.
- Postes/luzes locais à noite seguem os booleanos dos presets (não verifiquei se acendem).
- Se a escolha do relógio de sol for Ash ou Fog com o mod ligado, o jogo usa o conteúdo atual do
  slot (a última mistura do mod), não o original.
- **Molhado visual:** o MPC foi lido de volta (0 -> 1.0) mas não houve captura de tela; não confirmei
  a mudança de brilho/reflexo no chão. Os nomes (`WetnessAmount`, `WetnessRoughness*`) e a coleção
  global indicam que os materiais leem o valor.
- **Trovão:** playing ID > 0 prova que o Wwise aceitou o evento, mas o som não foi ouvido (janela
  fora de foco). `MaxAttenuationRadius` = 0 indica evento 2D, sem direção. O fix one-shot
  (`ExecuteInGameThreadWithDelay`) foi re-testado: id=98 estável em duas leituras, sem repetição.
- **Cobertura:** a lógica dos 5 traces está implementada e o `LineTraceSingle` foi verificado, mas
  o teste sob toldo/varanda real ficou pendente: o jogador estava em campo aberto (`IsIndoor` sem
  construções num raio de 1 km) e a tentativa de teleporte à área de casas de uma sessão anterior
  achou chão mas 0/49 tetos. A versão final do início do trace (1 m acima do ator) também ainda
  não foi exercitada ao vivo — só checada de sintaxe.
- Investigação: uma varredura de 441 traces num único comando da ponte coincidiu com um crash
  (access violation) durante a fase de busca de toldo; o jogo foi reaberto. Evitar varreduras
  grandes num comando só. O mod faz apenas 5 traces por segundo enquanto chove.

## Limitações conhecidas

- **Sem oclusão real de chuva:** o Niagara não tem oclusão de cena. Quando 3+ dos 5 traces acham
  teto, o mod esconde o sistema inteiro. Trade-off: enquanto o jogador está coberto, a chuva também
  some da vista da rua aberta (e volta ao sair). Com 2 acertos (borda do toldo) mantém o estado
  anterior por histerese.
- **Poças/reflexo dedicado:** não existe parâmetro de poça; `WetnessAmount` é o único molhado
  global encontrado. Não há poças dinâmicas.
- **Trovão 2D:** os eventos de trovão têm `MaxAttenuationRadius` 0; o áudio não vem do local do
  raio. A distância é representada só pelo atraso (0,15-0,6 s).
- **Carros:** só `AH13Vehicle` num raio de 80 m, até 60 por varredura a cada 8 s; carros que saem
  do raio ficam na lista até a chuva passar (cap de 120) e secam com 0. Veículos de missão não são
  tocados (o mod pausa em missão; o `release` só seca o que ele mesmo molhou).
- Recarregar o UE4SS inteiro (não `dofile`) com os slots alterados perde as cópias: os presets Ash/Fog
  ficam com a mistura até o jogo reiniciar.
- Existe um timer órfão da versão antiga do trovão (loop repetitivo já neutralizado pela geração);
  ele acorda a cada ~0,3 s sem postar nada até o próximo reinício do jogo. A versão corrigida usa
  one-shot e não cria mais loops.

## Teste manual

1. Free Ride, F12: "Tempo e clima" ligado, "Duração do dia" 24 min para ver mais rápido.
2. Fique parado olhando sombras: elas giram devagar; em ~5 min de dia de 24 min passa 1h de jogo.
3. Pela ponte (canal x/y/z depois de integrado): `print(_G.MafiaWorld.Status())`,
   `_G.MafiaWorld.SetHour(18.5)` (pôr do sol em seguida), `_G.MafiaWorld.SetWeather("storm")`
   (fade de ~1 min, chuva e raios), `_G.MafiaWorld.SetWeather("clear")`.
4. Chuva/molhado: `SetWeather("rain")` e espere o peso passar de 0.35 (~25 s). O Status mostra
   `chão` subindo até 1.00 e `carros` > 0; o chão deve ficar mais escuro/brilhante e os carros
   próximos molhados. `SetWeather("clear")` e espere: chão volta a 0 e carros secam.
5. Toldos: fique sob uma varanda/arcada (teto a < 10 m). O Status deve mostrar `toldo true(3+)`
   e `vis false`; ao sair, `toldo false` e `vis true`. Opção F12 "Chuva sob toldos" desliga.
6. Trovão: `SetWeather("storm")`; quando `tempestade` >= 0.60 caem raios locais e o Status mostra
   `trovão ok/out 0.xxs#id` (ou `/in` se estiver em interior) ~0,15-0,6 s depois do clarão.
   Opção F12 "Trovão" desliga.
7. Menu F12: "Chão molhado", "Carros molhados", "Chuva sob toldos" e "Trovão" (persistidos no
   `config.ini`, seção `world`, chaves `ground_wet`, `vehicle_wet`, `cover`, `thunder`).
8. Entre numa missão: o log diz "pausado: missão/job ativo" e o céu é o da missão; o molhado/chão
   são restaurados ao entrar.

## 2026-11-27 — cache dos soft ptrs dos slots Ash/Fog

- `slotSofts(a)` lia o `FreeRideTimeOfDayLookup` (`ForEach` no TMap do `BP_TOD_C`) a cada
  `applySegment` (~15 s). Agora os dois `TSoftObjectPtr` (chaves Ash/Fog) ficam em
  `S.slotSoftTarget`/`S.slotSoftSource`, com o endereço do ator do céu em `S.slotSoftAddr`:
  o `ForEach` roda **uma vez por ator de céu/mundo**, não a cada segmento.
- Invalidação: `invalidateSlotSofts()` é chamada na troca de mundo (bloco de `cache.world` no
  tick); se o ator do céu mudar de endereço, a leitura acontece de novo automaticamente.
- Comportamento e fallback mantidos: se um dos dois não for achado, não cacheia e tenta no
  próximo segmento; o log "slots Ash/Fog não encontrados no BP_TOD" continua.
- Nada de `FindAllOf`, nada de iterar TMap em loop; `applySegment` e a API `Internals` não mudaram.
- **Suposição a validar ao vivo**: guardar o `TSoftObjectPtr` devolvido por `key:get()` fora do
  callback do `ForEach` assume que o UE4SS entrega uma cópia (e não uma view do iterador). Se a
  transição parar de funcionar depois de alguns segmentos, a correção é voltar a ler o TMap por
  segmento (comportamento antigo) ou cachear só o caminho do preset e resolver o soft ptr de
  outra forma verificada. O teste ao vivo decide.

Verificar ao vivo:

1. `_G.MafiaWorld.Status()` e `_G.MafiaWorld.SetHour(18.5)`: a transição continua acontecendo
   (sol/cores mudam) e não há linha de erro do `FreeRideTimeOfDayLookup` no log.
2. Trocar de mundo (entrar/sair de missão, reiniciar o Free Ride): a primeira transição do mundo
   novo deve voltar a funcionar (cache invalidado) sem erro e sem leitura repetida.
3. Recarregar por `dofile`: o módulo mantém o cache atual (S persiste) ou relê uma vez; nenhum
   `ForEach` a cada 15 s aparece no log (só haveria log em caso de erro).


## 2026-11-27 — luzes da cidade à noite

Pedido: "podia ligar as luzes das casas também, fica tudo apagado. rua etc"

- **O que foi descoberto ao vivo**: os atores `BP_Light_*` (poste de rua, parede, teto, mesa,
  óleo, vela) e `BP_StandingLamp_*`/`BP_StreetLamp*` têm componentes
  `PointLightKeyComponent`/`SpotLightKeyComponent`/`Core` com `Intensity`, `GlowIntensity`,
  `EmissiveMultiplier`, `LampMultiplier`. `LightOn`/`ActivateLight` **não** mudam a intensidade
  desses componentes. `BP_LocationState_Lights_C` tem `LightStates` e `StartState`/`StopState`
  (sem argumentos), e `BP_TOD_C.LocalLightsState`/`FNeroTimeOfDayParameterLight.LocalLights` não
  são o controle (todos os presets vêm com `LocalLights/LocalLightsActive=false`).
- **Regra** (`CONFIG.CITY_LIGHTS_*`): liga quando a hora é `>= 18.5` ou `< 6.5`, ou em
  `rain`/`storm`/`fog`; desliga e restaura de dia/limpo.
- **O que aplica** (só em atores carregados; quando há luz para acender, varre todos os atores
  e filtra por nome de classe `BP_Light_`/`BP_StandingLamp_`/`BP_StreetLamp`):
  - `Intensity × 4` com piso 0.8; `GlowIntensity × 2` com piso 1; `EmissiveMultiplier × 1.8`;
    `LampMultiplier × 1.5`; `bAffectsWorld=true` e `SetVisibility(true,true)`.
  - Guarda o valor original de cada componente e restaura exatamente no dia/`release`.
  - **Só luzes de fora (2026-11-27).** Classes com `Interior` ou `Desk` no nome
    (`CONFIG.CITY_LIGHT_SKIP`) ficam de fora do realce. Os `BP_LocationState_Lights_C` não recebem
    mais `StartState()`/`StopState()` (`CONFIG.CITY_LOCATION_STATES = false`). Antes eles recebiam
    `StartState()` a cada 60 s, inclusive os estados que apagam tudo (`Galante_CH07` apaga as 35
    luzes do bar e da rua), e isso brigava com os que acendem. As luzes de interior agora são do
    MafiaInteriors (`notes/interiors.md`). Ainda não foi testado no jogo.
  - Varredura a cada 15 s (células novas da cidade ao dirigir) e reassert a cada 10 s. A
    varredura só roda quando `cityLightsWanted` é verdadeiro: `GetAllActorsOfClass(Actor)` custa
    ~63 ms medidos no mundo com 5.968 atores, e de dia/limpo não há por que pagar isso. À noite
    o custo continua; o caminho de otimização medido é consultar `BP_Light_C` (devolve as
    subclasses, ~1 ms), ainda não usado porque exige resolver o objeto da classe.
- **Menu**: F12 "Luzes da cidade à noite" (id `city_lights`, seção `world`).
- **Teste**: `tests/world_lights_test.lua` (somente leitura) **11 PASS, 0 FAIL** pela ponte —
  horários, chuva/tempestade/neblina, hora ausente, desligado e `CityLightsInfo`.
- **Ao vivo (canal u, antes do restart)**: hora 2.13 tempestade, `on=true lights=2 locations=29`;
  poste `BP_Light_Wall_Electric_Streetlamp_C` 0.35 -> 1.40 e `BP_Light_Template_C` 0.05 -> 0.80.
  De dia (hora 12, limpo) `on=false` e componentes restaurados para 0.35/0.05. Hora do jogo
  restaurada para 15.228993 com `rain`.
- **Ao vivo com o bundle carregado (restart, canal u)**: hora 23.03 limpa, 75 luzes aplicadas e
  29 locais, 70 de 75 com componente > 0. Exemplos: 0.50 -> 2.00, 0.75 -> 3.00, 0.35 -> 1.40,
  0.20 -> 0.80. De volta a 13.18/`clear`: `on=false` e componentes restaurados a
  0.50/0.75/0.35/0.20. No mesmo restart, 6 de 7 carros com `headlightsOn=true` às 23.07.
- **Limitação**: só células carregadas perto do jogador — por isso a primeira medição viu 2
  luzes e 29 atores de estado de luz; no restart, com as células carregadas, a varredura achou
  75 luzes. Ao entrar na cidade a varredura de 15 s pega o resto. Se o jogo recarregar a célula
  e recriar o ator, ele é re-escaneado e reaplicado.

## 2026-11-28 — "nuvem marrom" na câmera depois de teleporte pelo mapa

- Relato: tela inteira coberta por névoa marrom/cinza que gira com a câmera, às vezes escondendo
  o jogador; aparece depois de um **teleporte pelo mapa** e some sozinha em ~1 min. Duas
  ocorrências por volta das 17h do jogo, céu nublado (cloud 1.00), chuva saindo.
- Descartado ao vivo: fumaça de explosão (nenhuma no log na 2ª vez), névoa do mod (HeightFog
  0.020, Second 0.0025, dentro do teto "leve"), câmera dentro do terreno (traces limpos),
  pós-processo/LocalFogVolume de mod, e 9 Niagaras suspeitos soltos na câmera (poeira de roda/
  carro, terra, escapamento, fumaça de explosão/motor, NS_Cine_Dust_hanging): nenhum parecido.
- Lido ao vivo: os presets originais trazem a camada `Weather.ImageForeground` (textura desenhada
  na frente da câmera): Storm 0.20 `HDR_240216_03_M_Storm_FG`, Night 0.05 `HDR_Storm_Foreground`,
  Sunset 0.10 (sem textura); Day/Fog/Ash 0. O compose() já zerava isso **no slot**, mas uma
  transição do próprio jogo (o teleporte) usa os presets originais e o tick só espera
  (`TimelineTransition:IsPlaying()`), então a camada fica na tela até o mod retomar.
- **Hipótese (não provada ao vivo):** é essa camada. A prova é a linha de log nova abaixo
  mostrando `Foreground` > 0 logo depois de um teleporte.
- Correção: `neutralizeForeground()` (chamado no compose) põe `ForegroundOpacity = 0` em
  Night/Sunrise/Day/Sunset/Storm enquanto o mod segura o céu; `restoreForeground()` (no
  `restoreSlots`, ou seja, missão/desligar/Shutdown) devolve os originais, guardados uma vez por
  processo em `_G.MafiaWorld_fgOrig`. A textura não é anulada (soltar a referência deixaria o GC
  coletá-la e restaurar um ponteiro morto crasha).
- Log novo: `transição do jogo em andamento: preset X, Foreground op (img); aguardando`, uma vez
  por transição externa.

Verificar ao vivo:

1. Teleporte pelo mapa (de preferência ~17h, nublado/chuva). Não deve aparecer a névoa marrom.
2. No `UE4SS.log`, a linha "transição do jogo em andamento" após o teleporte: `Foreground 0.00`.
   Se aparecer `Foreground` > 0 com uma textura, a transição usou um preset fora dos cinco
   (anotar o nome do preset na linha e acrescentá-lo a `FOREGROUND_PRESETS`).
3. Entrar numa missão: o log diz "pausado: missão/job ativo" e o céu da missão continua normal
   (opacidades originais devolvidas).
