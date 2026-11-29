# Tráfego de veículos (MafiaTraffic)

Mod: `mods/lua/MafiaTraffic/Scripts/main.lua` (+ `enabled.txt`); roda instalado como módulo
`traffic.lua` do MafiaFreeRide (`scripts/build-freeride.ps1`).
Sem teclas próprias desde 20:30: liga/desliga, densidade (3 / 6 / 10 / 14 carros) e "também nas
missões" ficam no **menu F12** do MafiaFreeRide, gravados no `config.ini` (seção `traffic`:
`enabled`, `density`, `missions`). Shift+F9 e Shift+F11 saíram.

## Resumo

No Free Ride (e em missões, com densidade menor e salvaguardas; seção 8), carros com motorista NPC aparecem fora da vista a 90–220 m do jogador, sobre as
estradas de veículo do próprio jogo. Eles andam pela IA de direção nativa do `AH13Vehicle`
(a ~40 km/h, na faixa da direita, nos dois sentidos) e somem a mais de 300 m. Tudo é criado
pelos spawners do jogo, então carro e NPC são atores normais (dirigíveis, roubáveis).

## 1. O jogo já tem tráfego?

**Não há sistema de tráfego/densidade.** Não existe nenhuma classe nativa com "Traffic" nos
743 headers do SDK nem nenhum asset "traffic" na lista de 152 mil. O que existe:

- **Living World** (Blueprint, `/Game/Nero/Blueprints/Developer/WorldUtilities/`): `BP_LivingWorldManager`
  (1 no mundo), `BP_LivingWorldSpline` (12 carregados na área testada) e `BPFL_LivingWorld`. Os nomes
  estão nos assets extraídos com retoc em `extracted/traffic/`. O manager sorteia um tipo por
  probabilidade, acha o spline mais próximo, spawna **um "roamer" por vez** e liga
  `VehicleFollowSpline` + `VehicleDisableInteractions`; despawna por distância. Ao vivo:
  `SpawningDisabled=false`, sem roamer ativo. Não serve como tráfego, mas os splines servem como malha de ruas.
- `BP_LivingWorldSpline_C`: componente `Spline` (USplineComponent) e mapa `Probabilities`
  (`TMap<FString,double>`: chaves `Car`, `Truck`, `Horse`, `Cart`, `Pedestrian`). Ao vivo: 9 dos 12
  têm Car ou Truck > 0, e 3 são só para cavalos. Comprimento de 2,2 a 6,9 km, 91 a 333 pontos.
- **Roadmap nativa** (`AH13RoadmapRoad`, `AH13RoadmapPartBase`): **0 instâncias** carregadas no
  Free Ride, na área inicial (vila/campo, perto de X=-3400 Y=-56000). O mod também a usa, se
  aparecer em outra área (não verificado).
- `BP_Vehicle_Spline_LW` e `BP_Spawner_Vehicle_Driver` (composto carro + motorista): carros de cena.
  Mostram o caminho do jogo: spawner de veículo, spawner de NPC, `EnterSeat`, `FollowSplinePath`.
- No mundo, ao entrar: 3 `H13Vehicle` estacionados (`BP_WineCart_v1_C` x2,
  `BP_DufortCamionette_C`), sem motorista e sem seguir spline.

## 2. Classes, funções e propriedades usadas (todas verificadas ao vivo, salvo indicação)

### Veículo: `AH13Vehicle` (H13Vehicles.hpp, Size 0x1800). Carros: `BP_<Modelo>_C : BP_BaseCar_C : H13Vehicle`

| Membro | Uso / resultado ao vivo |
|---|---|
| `FollowSplinePath(USplineComponent*, EVehicleMovementEndType, bAvoidObstacles, bCanHitObstacles, bReverseDriving, bOppositeDirection)` | segue o spline; `bOppositeDirection=true` anda no sentido contrário (ok) |
| `FollowRoadmap(AH13RoadmapRoad*, bAvoid, bCanHit)` | segue a roadmap (não testado: nenhuma rua carregada) |
| `IsFollowingSpline()` | true enquanto segue |
| `StartEngine(bool InInstantStart)`, `SetAIStyle(0=Casual)` | ok |
| `SetAISpeedLimit(float)` | **cm/s**: 40 deixou o carro quase parado, 1100 deu ~1083–1107 cm/s (39 km/h) |
| `SetPathTargetOffset(float)` / `GetPathTargetOffset()` | **cm à direita do sentido de marcha**: 250 deu +259 cm e 180 deu +181 cm, nos dois sentidos |
| `GetSpeedometerVelocity()` | cm/s |
| `IsPlayerDriving()`, `GetVehicleSeatsComponent()` | ok |
| `AIState` @0x0FE0 (`FH13VehicleAIState`) | não usado |

Sem limite, a IA chegou a 1812 cm/s (65 km/h) numa estrada de terra.

### Bancos: `UH13VehicleSeats` / `UH13VehicleSeat : UH13SeatComponent`
- `GetSeatsCount()` (Dufort30: 4), `GetSeat(i)`. O banco 0 (`seat0`) tem `IsDriverSeat()=true`.
- `SeatedCharacter` @0x02B8: o motorista sentado.
- `EnterSeat(ACharacter*)`: senta o NPC na hora, sem animação (ok).
- `EjectAllCharacters()`: tira todo mundo (usado para simular roubo; o mod libera o carro).
- `GetSeatedPlayerCharacter()`: usado para detectar o jogador em qualquer banco.

### Spawners do jogo: `ANeroActorSpawner` (`ActorSpawner : UNeroSpawnerComponent` @0x02B0)
- Spawners prontos: `/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_<Modelo>.BP_Spawner_Vehicle_<Modelo>_C`
  (componente `NeroVehicleSpawnerComponent`) e `/Game/Nero/Core/Spawners/Characters/Civilian/**/BP_Spawner_Char_Civ_*_C`
  (`NeroNPCSpawnerComponent`). No CDO: `bAutoSpawn=true` e `bAutoDestroy=true`.
- `World:SpawnActor(classe, loc, rot)` do spawner já cria o ator (assíncrono, ~1–2 s).
  `GetSpawnedActorInstance()` devolve o carro/NPC. `HasPendingSpawnRequest()` fica true até completar.
- **Com o jogo pausado, o spawn não completa** (fica pending; `CompleteSpawn()` devolve false).
  Ao despausar, completa. Destruir um spawner pending (`CancelSpawn()` + `K2_DestroyActor`) não deixa órfão.
- **Destruir o spawner destrói junto a instância** (`bAutoDestroy`), a não ser que antes se chame
  `RemoveSpawnedActorInstance(inst)`. Depois disso a instância continua no mundo, sem vínculo.
- O NPC criado: `BP_CivilianMale_C : BP_CivilianBase_C : NeroCivilianCharacter : H13CharacterBase`,
  com controller `BP_CivilianController_C`.
- `BP_Spawner_Vehicle_TrautenbergModelSW` cria `BP_Extreme_RaceCar_C` (carro de debug, não andou):
  excluído da lista.
- `LoadAsset` precisa do caminho completo do objeto (`/Game/...Pacote.Objeto_C`); só o pacote não carrega.

### Modo de jogo
`UH13MissionSubsystem` (pego por `USubsystemBlueprintLibrary:GetWorldSubsystem(world, classe)`) →
`GetProgressionMode().TagName` = **`Progression.Mode.FreeRide`** no Free Ride (verificado). O mod
liga quando o nome contém `freeride`. Em missão, a tag esperada é outra (não verificado: sem
missão disponível), e aí o mod fica desligado. É só leitura; nenhuma função de missão/save é chamada.

### Armadilhas da API Lua (UE4SS) descobertas
- `IsActorBeingDestroyed()` chamado pela Lua devolveu **false** para atores já destruídos. Use o
  campo `bActorIsBeingDestroyed` (true logo após `K2_DestroyActor`). Ator destruído continua `IsValid()`
  até o GC (posição 0,0,0, tick desligado).
- `os.clock()` é tempo de CPU do processo e corre várias vezes mais rápido que o tempo real: use `os.time()`.
- `FindAllOf`/`FindFirstOf` varrem o GUObjectArray e crasharam o jogo (18:46, access violation em
  `IsValidObjectForFindXOf`) quando rodados repetidamente durante spawns assíncronos. O mod não usa
  nenhum dos dois: usa `GameplayStatics:GetAllActorsOfClass(world, classe, outTable)` (cada
  elemento precisa de `:get()`) e `StaticFindObject` por caminho completo.
- `K2_SetActorLocation` tem out-param FHitResult: não montar à mão. `K2_TeleportTo(loc, rot)` funciona.
- Anexar a `actor.Tags` (`tags[#tags+1] = FName(...)`) funciona; foi lido de volta com `ActorHasTag`.

## 3. Como identificar um carro de tráfego e o motorista (integração com roubo de carros)

- **Carro**: `AH13Vehicle` (`BP_<Modelo>_C`, base `BP_BaseCar_C`), dirigível normal, com a tag de ator
  **`MafiaTraffic`**: `vehicle:ActorHasTag(FName("MafiaTraffic"))`.
- **Motorista**: NPC civil normal (`BP_CivilianMale_C`, `NeroCivilianCharacter`, controller
  `BP_CivilianController_C`), com a tag **`MafiaTrafficDriver`**. Fica no banco do motorista:
  `vehicle:GetVehicleSeatsComponent():GetSeat(0)` (`IsDriverSeat()` true), campo `.SeatedCharacter`.
- Enquanto é tráfego, o carro segue spline (`IsFollowingSpline()` true) com motor ligado.
- **Roubo**: quando o motorista sai do banco (de qualquer jeito) ou o jogador entra no carro, o mod
  **libera** o carro no tick seguinte (≤1 s). Ele solta carro e NPC dos spawners, destrói só os
  spawners e nunca mais mexe nem destrói esse carro ou esse NPC. As tags continuam, então
  `MafiaTraffic` marca "veio do tráfego", não "está sob controle do mod". Verificado com
  `EjectAllCharacters()`: o carro e o NPC sobrevivem ao desligar o mod.
- **Órfãos** (revisão, item 9): o carro liberado (roubado e abandonado, motorista morto ou fugido) e o
  motorista dele (se ainda tiver a tag `MafiaTrafficDriver`) são destruídos, cada um, quando estão a mais
  de `OrphanDespawnDistance` (300 m), fora da vista, e o carro não é o do jogador nem o do roubo em curso.
  A entrada some da lista quando os dois se foram. Ao desligar o mod, liberados são só esquecidos.
- **Roubo no mesmo carro** (revisão, item 2): o roubo chama `_G.MafiaTraffic.ReleaseVehicle(vehicle)` no
  início do job, antes de frear. Além disso, em qualquer fase não liberada (e no `destroyCar`), se
  `_G.CARTHEFT_job.vehicle` tem o mesmo endereço do carro, o tráfego o libera em vez de religar a rota
  (`nearestRoute`/`startDriving`) ou destruí-lo ("fim do caminho", "longe", "parado", desligar).
- API em `_G.MafiaTraffic` (no estado Lua compartilhado do MafiaFreeRide): `ReleaseVehicle(v)` (true se o
  carro era do tráfego), `IsTrafficVehicle(a)`, `IsTrafficDriver(a)`, `ClearAll()`, `Tick()`,
  `SetEnabled(bool)`, `SetDensity(3|6|10|14)`, `SetMissions(bool)` (os mesmos que o menu usa), `Config`,
  `State`. Fora do estado compartilhado, use as tags.
- Os spawners que o mod cria têm a tag **`MafiaTrafficSpawner`** (limpeza depois de uma recarga).

## 4. Ciclo do mod (`LoopInGameThreadWithDelay`, 1000 ms)

0. **Troca de mundo** por nome (`GetFullName`) **ou** endereço (`GetAddress`): esvazia `cars`, `roads`,
   caches e o subsistema de missão sem tocar em nenhum objeto guardado.
0. **Conjunto vivo** (revisão, item 3): no começo do tick (e antes de cada chamada de API) o mod tira os
   endereços de `GetAllActorsOfClass` para `H13Vehicle`, `Character`, `NeroActorSpawner` e os splines
   (e a roadmap, se ligada). Carro, motorista e spawners guardados só são tocados se o endereço está no
   conjunto e o nome (`GetFName`, lido só depois) bate com o guardado; senão a referência vira nil sem
   ser tocada. Ruas idem; o componente spline é relido do ator da rua a cada uso. Motivo: `IsValid` num
   ator já liberado pode ler memória solta; `GetAddress` só lê o ponteiro guardado no userdata.
1. Sem jogador, com mundo inválido ou com o jogo pausado: não faz nada. Na pausa, os temporizadores
   dos carros ficam congelados.
2. Liga se o menu está ligado (`enabled`) e o modo é Free Ride, ou missão com `missions` ligado.
   Ao desligar (pelo menu: na hora), remove todos os carros gerenciados e solta as classes fixadas.
   Salvaguardas antes de spawnar (seção 8).
3. A cada 6 s relê as ruas (`GetAllActorsOfClass`). Os splines são filtrados por Car/Truck e os
   pontos amostrados a cada 15 m são guardados por mapa.
4. Até `MaxSpawnsPerUpdate=1` spawn por tick, enquanto houver menos que o limite de densidade.
   O ponto fica sobre a rua, no anel 90–220 m, fora do cone da câmera (ou a mais de 180 m) e a pelo
   menos 30 m de outro carro do mod e a mais de 120 m de marcador de objetivo. O carro nasce já na
   faixa da direita. Em rua que passa a menos de 60 m do jogador (`PassByDistance`), ele nasce indo
   na direção do ponto mais próximo do jogador, e essas ruas têm 75% de preferência
   (`PassByPreference`). Nas outras, o sentido é sorteado.
5. Fases de cada carro:
   - `spawning`: o spawner cria o carro, depois um spawner de NPC cria o motorista 3 m ao lado.
   - `seating`: `EnterSeat` no banco 0.
   - `driving`: `StartEngine`, `SetAIStyle`, `SetAISpeedLimit(1100)`, `SetPathTargetOffset(180)`, `FollowSplinePath`.
   - Remoção: a mais de 300 m, ou parado por 25 s fora da vista.
   - Fim do spline: procura outra rota a até 30 m, no mesmo sentido; se não houver, some fora da vista.
6. Limpeza do carro: solta as instâncias dos spawners, cancela spawn pendente
   (`if HasPendingSpawnRequest() then CancelSpawn() end`, item 5), destrói os spawners, o motorista e o
   carro (o carro do jogador e o carro do roubo em curso nunca são destruídos).
7. `UseRoadmap = false` (item 6): `FollowRoadmap` nunca foi testado.
8. Recarga no mesmo estado Lua (item 8): o handle do loop fica em `_G.TRAFFIC_loop` e é cancelado antes
   de criar outro; o callback se cancela se `_G.TRAFFIC_loopGen` não é o dele. O estado
   (`State.version == 2`) é herdado, então carros já criados continuam sob controle, e o módulo se
   registra de novo no menu. Estado Lua novo (jogo relançado ou recarga do UE4SS): uma varredura única
   (`sweepPrevious`) destrói os spawners com `MafiaTrafficSpawner` (soltando a instância antes) e readota
   os carros com `MafiaTraffic` (com motorista com tag sentado: "driving"; sem: "released") e os
   motoristas a pé com tag ("released").
9. Modo de teste: `_G.TRAFFIC_TEST_MODE = true` antes do `dofile` (sem teclas nem loop, estado novo,
   logs também em `_G.TRAFFIC_logbuf`; `_G.MafiaTraffic.Tick()` roda um passo). Substitui o sandbox
   `_G.TRAFFIC_h` das sessões anteriores.

## 5. Verificação ao vivo (canal b, 26/11, NeroWorld, Free Ride)

Primeiro peça por peça, com 1 ator. Depois o próprio `main.lua`, carregado num sandbox pela ponte
(sem loop/teclas, `Tick()` chamado ponto a ponto):

- 1 carro (Dufort30): spawn → motorista sentado → anda 189 m em 16 s seguindo o spline (6 cm do
  centro), com o motorista ainda sentado.
- Código final, 1 carro: `spawning → seating → driving` em ~3 s. Acelera até 1100 cm/s e fica.
  O carro na contramão ficou a +181 cm à direita do sentido de marcha. Tags lidas de volta no carro e no motorista.
- 6 carros (~45 s): 6 rodando ao mesmo tempo (Dufort30, EckhartSolitaire, CelesteMark2, BoltModel1,
  DufortCamionette, Beneventi24HP), despawn por distância, reposição e 1 remoção por "parado".
- Desligar: 24 atores rastreados (6 carros, 6 NPCs, 12 spawners), 24 destruídos. Sobraram só os 3
  veículos originais do mundo. O mesmo depois com 3 carros (12/12).
- Liberação: `EjectAllCharacters()` → "carro liberado", um substituto spawnou, e o carro liberado e o
  NPC sobreviveram ao desligar (depois os removi à mão).
- Pausa: com o jogo pausado os spawns ficam pending. O tick agora espera.
- Crash 18:46: `FindAllOf` no tick (versão anterior). Corrigido como descrito acima.
- Antes da correção do pause/`os.clock`, um spawn foi descartado por timeout falso. Já corrigido.

Não verificado ao vivo: o loop real `LoopInGameThreadWithDelay` e as teclas (pela regra, nenhum loop
persistente na ponte). Também não: `FollowRoadmap`, a tag do modo em missão, o fim de spline
com reroute (os splines têm km), a troca de mapa e o jogador entrando no carro (o caminho é o mesmo
da liberação, via `IsPlayerDriving`/`GetSeatedPlayerCharacter`).

### Revisão de código (26/11, ~19:20, canal b): o que foi e o que não foi verificado

O jogo foi fechado pelo usuário no meio desta rodada. **Verificado ao vivo** (só leitura, antes do
fechamento): as classes do conjunto vivo existem e o `GetAllActorsOfClass` devolve atores no NeroWorld
(`H13Vehicle` 1, `Character` 14, `NeroCivilianCharacter` 13, `NeroActorSpawner` 5, splines 12) e
`world:GetAddress()` devolve um número. Nada meu ficou rodando no jogo.
**Sem verificação ao vivo** (só estático: luaparser e checagem de nomes livres sem achados): `ReleaseVehicle`,
a liberação por `_G.CARTHEFT_job`, os órfãos, o `CancelSpawn` antes de destruir spawner pendente, a troca
de mundo por endereço, a herança de estado na recarga e o loop único. A testar na integração.

## 6. Limitações conhecidas

- A malha de ruas é pouca: 12 LivingWorldSplines (estradas entre cidades) e, só no Free Ride, as
  trilhas de cena `BP_Vehicle_Spline_C`. Não existe roadmap na NeroWorld. Ruas internas sem nenhuma
  dessas trilhas não recebem carro; em San Celeste o tráfego passa pela estrada que cruza a praça.
- Um carro que para em plena vista (bloqueado) só é removido quando sai da vista.
- Os splines são estradas de mão dupla estreitas. Com `LaneOffset=180` e dois carros em sentidos
  opostos, eles se cruzam pela IA de obstáculos (`bAvoidObstacles=true`); colisões são possíveis.
- O NPC nasce 3 m ao lado do carro por um instante antes de sentar (fora da vista).
- O primeiro spawn de cada modelo faz `LoadAsset` síncrono da classe do spawner (pequena travada, 1x por modelo).
- O manager do Living World do jogo continua funcionando à parte (um roamer próprio).
- Um carro roubado e estacionado pelo jogador é destruído quando ele se afasta 300 m e o carro sai da
  vista (pedido da revisão). Só vale para carros que vieram do tráfego.
- Endereço reaproveitado por outro ator com o mesmo nome passaria na checagem; nomes UAID tornam isso
  improvável.

## 7. Teste manual (usuário)

1. Entrar no Free Ride. No log do UE4SS: `[MafiaTraffic] carregado`, `registrado no menu F12`,
   depois `ligado (freeride, até 6 carros)`.
2. Ficar na praça de San Celeste (onde o Free Ride começa). Em 10–30 s carros passam pela estrada
   que cruza a praça, a ~40 km/h, nos dois sentidos, cada um com motorista.
3. F12 → Tráfego: mudar a densidade (o log mostra `menu: densidade até N`; ao baixar, os excedentes
   fora da vista somem). Desligar: `menu: tráfego desligado` e os carros somem na hora. Religar.
4. Entrar numa missão: com "Também nas missões" ligado, o log mostra `ligado (mission, até 2 carros)`;
   numa cinemática ou perseguição, `suspenso: ...`; depois, `retomado`. Desligado: `desligado`.
5. Para depurar: `Debug = true` no CONFIG mostra cada spawn, remoção e liberação.

## 8. Rodada das 19:40–20:40 (canal x): crashes, cidade, missões, menu

### Crash das 19:35:27: UClass de spawner liberada (causa no tráfego) e correção
- Achado do agente de crash: o GC percorreu um `ANeroNPCSpawner` de motorista do tráfego cuja UClass
  (provavelmente `BP_Spawner_Char_Civ_Paesant_Generic_Male_C`) já tinha sido liberada. O cache do mod
  guardava ponteiros crus de UClass que nada mantinha vivos. Ao destruir os últimos spawners de uma
  classe, ela era coletada; `valid()` ainda dava true na janela antes da liberação, e o mod criava um
  spawner com a classe condenada.
- **Correção (verificada ao vivo):** toda classe Blueprint usada fica no `TArray Objects` de um
  `/Script/Engine.ObjectLibrary` criado com `StaticConstructObject(cls, Package /Engine/Transient,
  "MafiaTraffic_Pin", 0, 0x40000000 /*RootSet*/)`. O pacote transiente vem de
  `world.OwningGameInstance:GetOuter():GetOuter()`, conferido pelo nome; `StaticFindObject("/Engine/Transient")`
  é recusado pelo UE4SS ("Name wasn't long"). Ao vivo: `HasAnyInternalFlags(RootSet)` true e 13 classes
  no array (6 spawners de carro, 5 de motorista, `BP_LivingWorldSpline_C`, `BP_Vehicle_Spline_C`).
  Cada append é confirmado lendo o último elemento; sem fixar, a classe não é usada.
  Objeto `Unreachable` (0x10000000) nunca é usado nem fixado.
- O objeto de fixação fica em `_G.MAFIATRAFFIC_PIN` (sobrevive a `dofile`). O UE4SS não tem
  RemoveFromRoot: desligar o tráfego esvazia o array; sobra 1 objeto vazio por processo.
- Teste de estresse: 14 carros com `gc.TimeBetweenPurgingPendingKillObjects 5` por ~3,5 min, com
  remoções e reposições. Sem crash. `scan_bad_class.py` deu 0 em quatro leituras; duas leituras soltas
  (773 e 1) sumiram 15 s depois, consistente com a leitura externa pegando o array no meio do purge.
  Valor restaurado para 61,1. Depois do aquecimento, o módulo não chama mais `LoadAsset`
  (`resolveFailAt` vazio); os "Asset loaded" que continuam no log vêm de outro módulo.

### Crashes das 19:56 e 20:27: `StaticFindObject` varre todos os objetos
- Neste UE4SS (até a assinatura da FUObjectHashTables entrar às 20:10), `StaticFindObject` cai na
  varredura lenta (`ObjectSearcherSlowInternal` → `ForEachUObject`), com o mesmo risco do `FindAllOf`.
  Mesmo com o hash, um caminho `/Game` não carregado cai na varredura. O crash das 20:27 foi **um
  script meu de investigação na ponte** que usou `StaticFindObject` em classes BP não carregadas como
  teste de "está carregado?".
- **O módulo não tem nenhum `StaticFindObject`/`FindAllOf`/`FindFirstOf`.** Tudo por caminho
  (classes e CDOs `/Script`, classes BP `/Game`) passa por `resolve()`: `LoadAsset` uma vez, cache
  permanente, espera de 20 s após falha, e fixação das BP.

### Cidade (San Celeste): por que não passava carro, e o que mudou
- **San Celeste é a cidade no alto do morro em volta do início do Free Ride.** O PlayerStart
  `Plotline.Main.ch_070_race.cp060_san_celeste` fica em (-664, -43929, 15702), ~120 m do início
  (-3989, -55530). Achado lendo o `PlayerStartTag` dos 582 PlayerStarts (sempre carregados).
- Varredura estática das 30.696 células geradas (`retoc to-legacy` + nomes): **nenhum `H13RoadmapRoad`**
  na NeroWorld, e os 12 `BP_LivingWorldSpline_C` estão todos numa célula só. Outras trilhas existem:
  `BP_Vehicle_Spline_C` 77 células (31 do filho `_LW_`), `BP_Race_Spline_C` 21,
  `BP_HorsePathInstanceComponent_C` 65 (rotas de carroça, em `BP_Horse_Spline_LW_C`/`BP_Vehicle_Spline_LW_C`),
  `BP_NPC_Spline_LW_C` 77 (calçada), `BP_Horse_Spline_C` 39. A posição de cada célula sai de
  `WorldPartitionRuntimeCellDataSpatialHash.ContentBounds`, objeto com o mesmo nome da célula
  (sempre na memória).
- Ao vivo, na praça: um LivingWorldSpline passa a 16 m, mas os pontos dele no anel de 90–220 m ficam
  no pé do morro. Os 6 carros andavam 22–67 m **abaixo** do jogador e, com sentido sorteado, metade se
  afastava.
- **Mudança:** em rua que passa a menos de 60 m do jogador, o carro nasce indo na direção do ponto
  mais próximo do jogador, e essas ruas têm 75% de preferência. **Verificado ao vivo na praça (~80 s,
  6 leituras):** carros ao nível da rua (−4 m a +3 m), o mais próximo a 22–45 m em todas as leituras.
- Fonte extra (só Free Ride): trilhas `BP_Vehicle_Spline_C` (e `_LW_`) com 150 m ou mais, ignoradas
  se `Started == true`. Spline pelo `GetComponentByClass(SplineComponent)`; só no sentido da trilha.
  Na praça não havia nenhuma carregada (não verificado andando nelas).
- O jogador foi teleportado pela ponte (`K2_TeleportTo` para PlayerStarts, autorizado) para dois
  outros aglomerados, e voltou ao checkpoint no relançamento.

### Política de missões
- `EnableInMissions` (menu "Também nas missões", padrão ligado) e `MissionDensityLevels = {1,2,4,6}`
  (mesmo nível do menu). Qualquer tag de progressão diferente de FreeRide conta como missão.
- Suspenso (sem spawn, e os carros fora da vista saem), em qualquer modo:
  - `IsMoveInputIgnored()`, ou `IsInputEnabled() == false` (`ANeroBasePlayerController`);
  - algum `AH13CinematicTrigger` com `CinematicState` 3/4/5 (Entering/Playing/Exiting);
  - `UH13CinematicSubsystem.PrimaryLevelSequenceActor.SequencePlayer:IsPlaying()`.
  - Só em missão: algum `H13Vehicle` sem a tag do tráfego seguindo spline a menos de 250 m (sequência
    roteirizada).
  - Ao vivo no Free Ride: `IsMoveInputIgnored` false, `IsInputEnabled` true e o subsistema achado,
    sem sequência. `pc.bCinematicMode` volta como TrivialObject pelo UE4SS, por isso não é usado.
- Nenhum carro nasce a menos de 120 m de um `AH13ObjectiveIconActor`.
- Não verificado em missão de verdade (não havia missão ativa nas sessões).

### Menu F12 / config.ini
- Lê `enabled`, `density` (3/6/10/14) e `missions` com `_G.MFR.getSetting('traffic', ...)` ao carregar e
  se registra com `_G.MFR.registerModule{ id='traffic', name='Tráfego', isEnabled, setEnabled, options =
  { density (choice 3/6/10/14), missions (bool) } }`. Ambos são resolvidos na hora; sem `registerModule`
  (infra ainda não pronta às 20:37), tenta de novo a cada tick sem falhar. Cada mudança chama
  `MFR.setSetting` se existir.
- **Verificado ao vivo** pelas mesmas funções do menu (`_G.MafiaTraffic.SetDensity/SetEnabled`):
  - densidade 6 → 3: de 6 carros gerenciados ficaram 3 no tick seguinte;
  - desligar: os carros saíram na hora (12 de 12 atores destruídos) e as classes foram soltas;
  - religar: reposição normal.
- **Não verificado:** o registro no menu real e a leitura do ini, porque `MFR.registerModule`/`getSetting`
  ainda não existiam.

## 9. Rodada das 20:40–21:00 (canal x): motorista morto, obstáculos, spawn com o jogador em movimento

### Motorista morto: o carro seguia dirigindo
- Causa: a IA de direção do `AH13Vehicle` não depende do motorista, e liberar o carro não parava a IA.
- Agora, com o motorista morto ou fora do banco, `stopAndAbandon` chama `StopFollowingSplinePath()` e
  `SetPower(0)`, sem freio de mão; o carro perde velocidade sozinho e para. O carro é liberado como
  abandonado (carro comum, roubável pelo E) e o motor continua ligado. Jogador entrando no carro:
  só libera, sem parar nada.
- Detecção:
  - (a) `_G.MFR.on('civilian_killed', 'MafiaTraffic', fn)`: compara o `victim` com os motoristas por
    endereço e age na hora (depois de `prepare()`);
  - (b) no tick: referência perdida, ator inválido ou sendo destruído, sem `Controller`, ou em
    `_G.MCC.dead[caminho]` (caminho = `GetFullName` sem o prefixo da classe, como no combate a civis).
- **Verificado ao vivo:** `MCC_API.killCivilian(motorista)` num carro a 1114 cm/s. Log
  `carro parado e abandonado (motorista morto (evento))`; o carro rodou ~14 m e parou (v=1,
  `IsFollowingSpline` false), fase `released`, corpo no banco.
- Corpo e carro só somem pela regra de órfão: longe (300 m) e fora da vista.

### Obstáculos: "entrei na frente e o carro continuava tentando ir"
- Loop próprio de 250 ms (`ObstacleIntervalMs`), só para carros em `driving`. Corredor à frente pela
  direção da velocidade: largura ±2 m (±3 m para veículo parado ou no mesmo sentido; ±1,2 m para
  veículo na contramão) e alcance `max(12 m, v * 2,2 s)`. Conta jogador, Characters (NPCs, menos os
  presos a veículo por attach) e veículos, pelas posições dos atores do `GetAllActorsOfClass` do
  passo. **Sem trace:** nenhum `FHitResult`/struct de saída.
- Freio: `SetAISpeedLimit(sqrt(2 * 700 * distância livre))`. Abaixo de 1 m/s, limite 1 (para de vez;
  verificado: de 922 cm/s a 0 em ~3 s com a IA seguindo a rota; restaurar o limite retoma sozinho
  até 1108). Em alta velocidade sem distância, a frenagem não basta e o carro bate; o atropelamento
  fica com o combate a civis.
- Parado por obstáculo: buzina (`ActivateHorn`/`DeactivateHorn`) depois de 1,5 s, a cada 5 s.
  Depois de 6 s, desvio lateral (`SetPathTargetOffset(LaneOffset ± 320)`, alterna o lado, até 3
  vezes) a 300 cm/s. Livre de novo: limite, faixa e buzina voltam ao normal.
- **Verificado ao vivo** (jogador teleportado a pé para a faixa 55 m à frente de um DufortCamionette a
  810 cm/s): freou de forma gradual (limite 682 → 811 → 986 → 689 → 1), parou a 6,3 m do jogador
  (~3,8 m do para-choque, sem empurrar), buzinou em 1,5 s e tentou o desvio em 6 s. O desvio
  ficava travado porque o teste de "colado" usava a folga inteira; corrigido (só para se o
  para-choque estiver a menos de 1,5 m).
- Problemas achados ao vivo e corrigidos:
  - motoristas de outros carros (presos por attach) entravam como pedestres e formavam fila;
  - carros na contramão em curva se viam e travavam (agora veículo oposto só conta se centrado);
  - a IA nativa (`bAvoidObstacles`) também trava sozinha: carro parado sem nada no corredor recebe
    o mesmo desvio;
  - o pass-by mandava todos para o mesmo ponto: a preferência só vale com menos de 3 carros a <90 m
    do jogador;
  - engarrafado: parado mais de 20 s fora da vista, ou mais de 45 s mesmo na vista (exceto quando o
    obstáculo é o próprio jogador), sai.
- Resultado na praça de San Celeste com 14 carros: melhorou (de 1–5 andando para 6–9), mas ainda há
  filas curtas na rua estreita da praça. Parte delas é o próprio jogador parado no meio da rua.
- Atropelamento do jogador: não procurei dano ou knockdown do jogador pelo jogo (não registrado).

### Spawn com o jogador dirigindo rápido ("spawnou um carro parado na minha frente")
- Velocidade do jogador: a do veículo em que ele está preso (`GetAttachParentActor`) ou a do pawn.
- Anel de spawn: mínimo `max(90 m, v * 7 s)`, máximo `max(220 m, mínimo + 130 m)`. Movendo (≥3 m/s),
  nada a menos de 60° da direção de marcha. Nunca no cone da câmera (a exceção "na vista, além de
  180 m" saiu).
- O carro fica escondido (`SetActorHiddenInGame(true)`) do spawn até a rota começar e aparece no
  `driving` (colisão ligada: sem ela a física atravessa o chão). Recém-solto parado 3 s (até 15 s
  depois de arrancar) e fora da vista: removido.
- **Verificado ao vivo** com velocidade simulada (`_G.MafiaTraffic.TestSpawnPoint(vel)`, que roda o
  `findSpawnPoint` real sem criar nada), 25 amostras por caso:

  | Caso | Distância mínima | Lead exigido | À frente (<60°) | Na direção da câmera |
  |---|---|---|---|---|
  | parado | 198 m | 90 m | 0 | 0 |
  | 15 m/s na direção da câmera | 200 m | 105 m | 0 | 0 |
  | 30 m/s na direção da câmera | 211 m | 210 m | 0 | 0 |
  | 30 m/s no sentido oposto | 213 m | 210 m | 0 | 0 |

  Não deu para dirigir pela ponte; o carro escondido até arrancar não foi visto na tela.

### Menu aberto
- `rawget(_G, 'MafiaMenu').IsOpen()` true: "input bloqueado" e "input desligado" não suspendem o tráfego.
- O registro no menu real foi confirmado no log (`registrado no menu F12`, 20:50:09).

## 10. Rodada das 21:00 (canal x): frenagem física, atropelamento do jogador, rede de segurança, fuga

### Frenagem física
- Planejamento a 6 m/s² (`ObstacleDecel = 600`). O limite comandado só cai `ObstacleMaxDecel × 0,25 s`
  por passo (150 cm/s) abaixo da velocidade atual. Obstáculo dentro da distância de parada: o carro
  freia mas atinge. O desvio só acontece com o carro parado (nada de esquivar em alta velocidade).

### Atropelamento do jogador
- Qualquer veículo que não seja o do jogador (do tráfego ou não), acima de 15 km/h, com o jogador a
  pé. Detecção no loop de 250 ms, por posição e velocidade: a frente do carro passou pela posição do
  jogador no trecho percorrido no passo, com 150 ms de antecipação; lateral < 1,3 m; |dz| < 2 m;
  espera de 2 s entre atropelamentos.
- **Dano, pelo sistema de vida do jogo:**
  - Atributo `Health` do `UH13HealthAttributeSet` (`NeroHealthComponent.HealthAttributeSet`, structs
    `Health`/`MaxHealth`/`DamageResistance` @0x30/0x50/0x40, campos `BaseValue`/`CurrentValue`).
    Nunca abaixo de 1 (`RunOverCanKill = false`).
  - Em seguida, `UNeroHealthRegenerationComponent:OnOwnerHealthChanged(hc, antes, depois, carro)`.
    **Verificado ao vivo:** 15 → 14 lido por `GetHealth()`; 7,5 s depois a regeneração do jogo
    voltou a 15.
  - O que não serviu: `GameplayStatics:ApplyDamage` é aceito (devolve o valor) mas não muda a vida
    (o H13 não liga AnyDamage ao GAS). `GE_Damage`/`GE_Damage_Blunt` usam `NeroDamageExecution`, que
    depende de contexto de efeito (handle de struct); não chamados.
  - Dano = `0,8 × vida máxima × k² + 0,5`, com `k = (km/h − 15) / 55`: batida leve quase não dói.
- **Queda:** `LaunchCharacter` (velocidade do carro × 0,6 + 3 m/s para cima) e a montage
  `AM_shared_1h_alert_hit_heavy_f_chest_01`. O carro do tráfego que atingiu recebe limite 1 (para,
  não esmaga o capsule).
- Evento `player_hit_by_vehicle {vehicle, speedKmh, damage, isTraffic, location}`.
- **Verificado ao vivo** (21:13–21:19, `FleeVehicle` num carro do tráfego indo contra o jogador):
  - 52 km/h → dano 5,8 e 54 km/h → dano 6,6 (vida 15 → 9,2 → 2,5), log
    `jogador atropelado por BP_BoltModel1_C_... a 52 km/h`;
  - a regeneração do jogo foi avisada, mas só recupera o segmento atual de vida
    (`RegenerateToSegmentSize`): parou em 3. Restaurei a vida do teste escrevendo o atributo.
- **Problema achado ao vivo:** o empurrão para frente jogava o jogador no teto/capô (dz 1,7–2,4 m) e o
  carro o levava junto. No 2º teste (21:18), o jogador já estava com 1,5 de vida antes do teste (não
  conferi), foi levado no teto e **morreu** (algum dano nativo levou de 1 a 0; o meu código não desce
  de 1). Correções (build, ainda não retestadas ao vivo):
  - checagem de "jogador no teto de carro andando" antes de qualquer espera, com empurrão lateral;
  - empurrão do atropelamento só lateral (350 + v·0,5, até 14 m/s) e 2,2 m/s para cima;
  - sem dano quando a vida está em até 20% da máxima;
  - o mesmo carro não atropela de novo por 6 s.
- Regra de teste: vida ≥ 10/15 antes, trava `bridge\player.lock` pegada, jogador devolvido à origem.

### Rede de segurança do jogador (sempre ligada, mesmo com o tráfego desligado)
- Bug relatado: atropelado pela física nativa, o jogador foi parar embaixo do terreno com
  `MovementMode` 0 (None).
- A pé (sem attach), fora de cinemática, com `CharacterMovement.MovementMode` 1 ou 2: grava a última
  posição segura a cada 1 s (não grava nos 3 s depois de um atropelamento).
- Restaura (`K2_TeleportTo` para a posição segura + 50 cm e `SetMovementMode(1, 0)`) quando:
  - fica em None por mais de 2 s; ou
  - cai por mais de 4 s estando mais de 20 m abaixo da posição segura.
- Evento `player_rescued`. Sem trace.
- **Verificado ao vivo:** `K2_TeleportTo` 6 m para baixo foi recusado pela engine (encroachment), mas o
  estado travado (`SetMovementMode(0)`) foi detectado e o jogador voltou em ~2 s:
  `rede de segurança (MovementMode None): jogador de volta a -3378 -56096 15910`, modo 1 de novo.

### Fuga: `_G.MafiaTraffic.FleeVehicle(vehicle, threatLocation)` (chamado pelo combate a civis)
- Carro do tráfego andando, com motorista vivo: 25 s a 2200 cm/s (o dobro), estilo Racing, motor a
  pleno; segue a rota mesmo com a ameaça à frente.
- O jogador não conta como obstáculo; NPCs e outros carros continuam contando. A frenagem física
  continua valendo. Depois volta ao normal (as regras de distância removem se estiver longe).
- Devolve true se aceitou. **Verificado ao vivo:** devolveu true; o carro acelerou de 1117 para
  ~1850 cm/s e não freou pelo jogador.
- Problema achado: com `bAvoidObstacles` a IA nativa contornava o jogador a 1,9 m ("desvio milagroso").
  Na fuga, a rota é refeita com `bAvoidObstacles=false` e `bCanHitObstacles=true` (verificado: o carro
  atingiu o jogador a 52 km/h). Ao fim da fuga, `startDriving` volta ao normal.

### Carro abandonado que sumia durante o roubo
- `detachAndDestroySpawner` agora:
  - solta toda instância listada pelo próprio spawner (`SpawnedActorInstances`), além da referência
    guardada (que podia estar nil);
  - lê o array de novo;
  - se sobrar instância ligada, **não destrói o spawner** (destruí-lo levaria o carro junto pelo
    `bAutoDestroy`).
- Carro liberado: 60 s de carência antes de qualquer remoção (`ReleasedGraceSec`). Depois disso só some
  longe (300 m), fora da vista, sem o jogador nele e sem roubo em andamento (`_G.CARTHEFT_job.vehicle`).

### Atualização 21:25: atropelamento letal, teto, contato lento
- Decisão do coordenador: atropelamento pode matar, como no GTA. Dano = vida máxima ×
  ((km/h − 15) / 50)². Abaixo de 65 km/h nunca mata (fica com 1). A partir de 65 km/h, se o dano
  alcança a vida, morte real pelo GAS: `ASC:BP_ApplyGameplayEffectToSelf(GE_Kill_Generic_C, 1, {})`.
  `GE_Kill_Generic` é um modificador direto de `H13HealthAttributeSet.Health`, sem execução. A imunidade
  "vida ≤ 20%" saiu.
- Caminho do GE verificado ao vivo **com outro GE no jogador**: `BP_ApplyGameplayEffectToSelf(ge, 1.0, {})`,
  sem crash, efeito aplicado (contexto vazio: a engine cria o seu). O GE de morte não foi testado ao
  vivo (regra: o jogador não morre em teste). Atenção: `GE_InstantRemoveNearDeath` **não** é inofensivo
  (levou a vida de 15 a 3); restaurei pelo atributo.
- Contato lento (carro abaixo de 15 km/h encostando no jogador): empurrão lateral suave de 5 m/s, sem
  dano. Motivo, visto ao vivo: o carro empurrava o capsule e a física o jogava no capô/teto. O
  `CanCharacterStepUpOn` da malha do carro já é `ECB_No`, não é subida por degrau.
- Teto: a checagem de "jogador em cima de carro andando" roda antes das esperas.
- **Verificado ao vivo** (21:23, fuga limitada a 1300 cm/s para o teste): atropelamento lento
  (vida 15 → 14,1); o jogador subiu no carro e foi empurrado para fora três vezes
  (`jogador em cima de um carro andando: empurrado para o lado`), acabando a 10 m, vivo, em Walking.
- Em seguida, o contato lento foi colocado no build e testado (21:24): o carro em fuga parou atrás de
  outro carro do tráfego que estava na frente (correto: carros continuam sendo evitados) e não houve
  contato.
- Testes sempre com `bridge\player.lock`, vida ≥ 10/15 antes, e o jogador devolvido à origem.

## 11. Rodada das 22:49 (canal x): trecho estreito de San Celeste, passagem alternada e fontes novas

### Medição antes (ao vivo, 26/11 ~22:49, Free Ride, densidade 14, jogador perto do início)
- 9 ruas carregadas, **todas `kind=spline`** (LivingWorldSpline); 0 `BP_Vehicle_Spline_C`/`_LW_`
  e 0 `BP_Horse_Spline_C`/`_LW_` no mundo carregado naquele ponto.
- 14 carros gerenciados; no snapshot, **9 parados** (8 com velocidade 0 e 1 com 1 cm/s) e 5
  andando (693–1089 cm/s), **todos no mesmo LivingWorldSpline** (o que passa a 14 m da praça).
  Os parados estavam há 24–34 s sem andar, em fila de Y≈-47136 a -50708 (dentro do corredor
  novo). A nota da seção 9 já tinha medido 1–5 andando de 14 na praça; nesta rodada a fila
  estava pior.

### O que mudou no mod (`mods/lua/MafiaTraffic/Scripts/main.lua`)
1. **`CONFIG.NarrowZones`**: corredor `SanCeleste_praca` com 6 pontos do centro da rua tirados
   dos samples ao vivo do spline (`d≈495000..513000`), raio 900 cm, Z interpolado com tolerância
   2500 cm, `maxInside=2`, `speed=650` cm/s. Comprimento 119,7 m. Cobre as 10 posições de carro
   parado medidas (46 a 243 cm do eixo).
2. **Spawn**: `findSpawnPoint` rejeita amostras do spline dentro do corredor + 
   `NarrowSpawnBuffer` (1200 cm): nada nasce no trecho nem ~12 m antes/depois; nasce antes ou
   depois e atravessa. O pass-by é desligado quando o jogador está dentro do trecho (evita todos
   nascerem convergindo para a mesma boca).
3. **Passagem alternada** (`narrowPrepare`/`narrowApply`, no loop de 250 ms):
   - um sentido por vez; prioridade para quem espera há mais tempo (`narrowWaitSince`, empate
     estável);
   - no máximo 2 carros do sentido ativo dentro; os outros esperam na boca com limite 1 (a
     espera suprime buzina e desvio);
   - dentro do trecho o limite cai para 650 cm/s (`cruiseOf` respeita a espera e a velocidade
     local; a reação a obstáculos não sobe o limite acima do da zona);
   - libera o sentido quando não há ninguém dele dentro nem se aproximando por 2,5 s;
   - carro esperando há 25 s fora da vista é removido; parado dentro do trecho há 12 s fora da
     vista é removido (antes o primeiro timeout era 20 s fora / 45 s na vista).
4. **Fontes de rua**: `ExtraSplineSources` ganhou `BP_Vehicle_Spline_LW_C` e as rotas de carroça
   `BP_Horse_Spline_C`/`BP_Horse_Spline_LW_C` (mínimo 80 m), com **prova de rota**: a primeira
   rota nova que recebe carro precisa andar 10 m em 8 s; senão é descartada na sessão
   (`S.badRoutes`). `BP_HorsePathInstanceComponent_C` é componente (não aparece no
   `GetAllActorsOfClass`), então não foi usado como ator. A contagem por fonte é logada sempre
   que a malha carregada muda (`ruas: roadmap=... livingworld=... cena/carroça=...`).
5. **API de diagnóstico** (somente leitura): `NarrowAt({X,Y,Z})`, `NarrowZones()`,
   `NarrowLock(nome)`, `RoadsInfo()`. Teste em `tests/narrow_zones.lua`.

### Verificação ao vivo (depois, com o código novo carregado por `dofile`)
- `tests/narrow_zones.lua`: **17 PASS, 0 FAIL** — as 10 posições do engarrafamento dentro do
  trecho; PlayerStart da praça, início do Free Ride, norte e sul fora; corredor de 119,66 m.
- Na praça (jogador teleportado para o PlayerStart -664 -43929 15702, densidade 14):
  - ruas: **9 LivingWorld + 0 cena/carroça** carregadas (a expansão não adiciona rota naquele
    ponto; os splines de cenário/carroça não estavam carregados ali);
  - 12 carros gerenciados (1 ainda em spawn/liberação): 10 andando (641–1096 cm/s), 1 parado,
    **2 dentro do corredor a 641 e 651 cm/s** (limite local funcionando), lock no sentido -1 com
    os 2 carros dentro, e **1 carro do sentido oposto esperando fora** (`hold=true`, a 160 m do
    jogador, fora da vista). Nenhuma fila de dois carros parados de frente na vista.
- O jogo já tinha caído/fechado por RAM antes desta rodada e o coordenador pediu para aliviar:
  a densidade foi baixada para 3 e os carros de teste removidos (`ClearAll`), jogador devolvido
  à origem e a rede de segurança religada. A janela contínua de 2–3 min não foi completada.
- O teleporte para a praça foi revertido uma vez pela **própria rede de segurança do tráfego**
  (`rede de segurança (caindo sem chão): jogador de volta a ...`), porque o `safeLoc` era do
  ponto anterior. Nos testes seguintes a rede foi desligada e religada no fim.

### Limitações / suposições
- As coordenadas do corredor são medidas dos samples do spline (o dado não tem largura de rua);
  o raio de 900 cm é uma suposição conservadora. Se a rua real for mais larga, reduzir; se mais
  estreita, aumentar.
- A passagem alternada foi confirmada por snapshots de estado (lock, velocidades, `hold`), não
  por 2–3 min contínuos.
- As rotas de carroça não foram vistas carregadas em San Celeste. A prova de rota descarta as
  que travarem, mas não valida estética/largura (um carro pode seguir uma trilha de carroça por
  calçada); medir com `RoadsInfo()` em outras células antes de confiar.
- Ruas internas sem nenhuma spline continuam sem tráfego: não foram inventadas rotas (evitar
  atravessar prédios). Se aparecerem `BP_Vehicle_Spline_LW_C`/`BP_Horse_Spline_*` carregados em
  outras células, o mod já os usa.
- `NarrowWaitMaxSec`/`NarrowJamHiddenSec` só removem fora da vista; na vista, o timeout geral de
  45 s continua como último recurso.
- Estado deixado no jogo ao fim da rodada: densidade **3** (a anterior era 14), 3 carros
  gerenciados, sem trava `player.lock`, jogador na origem, rede de segurança ligada.

Arquivos alterados nesta rodada: `mods/lua/MafiaTraffic/Scripts/main.lua`,
`mods/lua/MafiaTraffic/tests/narrow_zones.lua`, `notes/traffic.md`.

## 12. Rodada das 23:12–23:20 (canal x): classes de spline, navmesh e a rua sem rota

### Contexto, RAM e o que foi possível testar
- Objetivo: achar ou criar rota para as ruas internas de San Celeste sem spline de IA, sem
  atravessar prédios, e provar com 1 carro.
- O jogo fechou por RAM às ~23:12:30, **antes de o primeiro comando desta rodada ser lido** (a
  ponte deu timeout e não havia `MafiaTheOldCountry.exe`). O último comando registrado no
  `bridge/exec.log` é do canal y às 23:12:30 (`FindAllOf('BP_FastTravelManager_C')`, com
  `--menu-ok`); não é meu. O jogo foi reaberto às 23:15:51 (log do UE4SS) e, por ordem do
  coordenador (RAM em ~1,7 GB livres, jogo em ~14 GB), esta rodada ficou só com leituras leves:
  nenhum spawn, nenhum carro de teste, nenhuma varredura grande, densidade 3.
- Estado deixado no jogo: densidade 3, nenhum carro criado por mim, jogador devolvido por
  `K2_TeleportTo` (ver limitações), trava `bridge/player.lock` apagada.
- **Não houve mudança de código nesta rodada** (a integração ficou com o coordenador, por ordem
  dele). Nada de build.

### Inventário estático: todos os BPs com spline/rota (ALL_assets.txt)
Rotas de rua/pista de verdade:
- `/Game/Nero/Blueprints/Developer/WorldUtilities/BP_LivingWorldSpline` (usada pelo mod; 12 atores
  carregados no mundo inteiro).
- `/Game/Nero/Blueprints/Developer/WorldUtilities/BP_NPC_Spline_LW` (calçada; a varredura de
  células da seção 8 achou `BP_NPC_Spline_LW_C` em 77 células).
- `/Game/Nero/Core/Vehicles/BP_Vehicle_Spline` (77 células; 31 do filho `_LW`) e
  `BP_Vehicle_Spline_LW`.
- `/Game/Nero/Core/Vehicles/BP_Race_Spline` (21 células) e `BP_Mounted_Spline`.
- `/Game/Nero/Horses/Core/BP_Horse_Spline` (39 células), `BP_Horse_Spline_LW`,
  `BP_Horse_Spline_Race`; `/Game/Nero/Horses/ShaftHorse/BP_ShaftHorsePath`.
  `BP_HorsePathInstanceComponent` é componente (não aparece no `GetAllActorsOfClass`).
- `/Game/Nero/Maps/DataLayers/World/World_Persistent_DrivingSplines`: asset de data layer com
  nome sugestivo ("splines de direção"); **não extraído/verificado**. Pode ser o lugar onde o
  jogo guarda as rotas de carro que não estão nos 12 LivingWorldSplines; investigar antes de
  concluir que faltam assets.

Splines que **não** são rota de rua de carro: `BP_TraversalMarker_*` (marcadores de escada,
porta, vault, drop), `BP_BreadcrumbingSpline` (missão), `BP_TrainSpline`/
`BP_NarrowGaugeTrainSpline` (trem), `BP_PartitionedBoundarySplineActor`,
`BP_SplineStreamingSourceActor` (infra), `BP_CombatVectorSpline` (IA), `BP_AudioEmitterSpline`,
`BP_RiverSpline`.

### Ao vivo na praça de San Celeste (Free Ride, ~23:16–23:19)
- Teleporte pela ponte (trava) para o PlayerStart `Plotline.Main.ch_070_race.cp060_san_celeste`
  (-664, -43929, 15702); pousou em move=1 a (-664, -43929, 15688).
- `GetAllActorsOfClass` num raio de 600 m (da origem do ator):
  - `BP_LivingWorldSpline_C`: **12 carregados no total, 4 com origem a ≤600 m** (333, 344, 567 e
    599 m). As duas ruas que passam na praça são LivingWorld: a
    `...1327808636` (5689 m; samples em (559,-44175,15448), 12 m da praça, no corredor estreito
    da seção 11) e outra que passa a 24 m em (809,-45830,15487). Todas com Car/Truck > 0 pela
    medição da rodada anterior.
  - `BP_NPC_Spline_LW_C`: **0**. `BP_Race_Spline_C`: **0**. `BP_Vehicle_Spline_LW_C`: **0**.
- As demais classes (`BP_Vehicle_Spline_C`, `BP_Horse_Spline_C/_LW/_Race`, `BP_Mounted_Spline_C`,
  `BP_ShaftHorsePath_C`) não foram consultadas ao vivo nesta rodada por causa da RAM; nas
  medições das rodadas anteriores também não apareceram em San Celeste.
- Conclusão da etapa 3 do pedido: **na praça não há spline de calçada, corrida ou carroça
  carregada**; não existe rota alternativa para testar ali. As ruas internas sem tráfego não têm
  nenhuma spline de veículo.

### Navmesh: a rua interna sem spline (API verificada ao vivo, só leitura)
- CDO: `/Script/NavigationSystem.Default__NavigationSystemV1` (via `LoadAsset`).
- `nav:FindPathToLocationSynchronously(world, start, end, nil, nil)` funciona e devolve
  `UNavigationPath`; `path:IsValid()`/`path:IsPartial()` funcionam; `path:GetPathLength()`
  devolve em cm. **`path.PathPoints` é um TArray userdata**: `arr:GetArrayNum()` dá o número de
  pontos e `arr[i].X/Y/Z` lê o FVector direto (`#arr` não funciona; `arr[i]:get()` também não).
- Resultados (todos `valid=true`, `partial=false`):

  | Rota | Pontos | Comprimento | Slope máx | Maior dz |
  |---|---|---|---|---|
  | praça → `ch_060_townhall.cp045` (-9845,-48328,16303) | 17 | 113 m | 0,32 | 165 cm |
  | praça → `ch_050_villa.cp220` (1229,-40101,15138) | 6 | 43 m | 0,15 | 325 cm |
  | praça → `ch_055_intermezzo_a.cp100` (-3974,-45092,15899) | 5 | 35 m | 0,10 | 65 cm |
  | `cp100` → townhall `cp045` | 16 | 77 m | 0,32 | 107 cm |
  | praça → `ch_050_villa.cp230` (3048,-39284,15270) | 8 | 62 m | 0,15 | 325 cm |

- Traçado praça → townhall `cp045` (X, Y, Z em cm, 17 pontos):
  `(-664,-43929,15603) (-2400,-45000,15752) (-6000,-45000,15917) (-6204,-44976,15982)
  (-6600,-45000,16022) (-6672,-44964,16027) (-6936,-44976,16037) (-7344,-45000,16060)
  (-7800,-45600,16087) (-7836,-45660,16087) (-8304,-45972,16117) (-8400,-46200,16122)
  (-8568,-46896,16137) (-8664,-47100,16142) (-9240,-47676,16172) (-9552,-48060,16197)
  (-9845,-48328,16216)`.
  O trecho reto em Y≈-45000 (pontos 2–8) é a rua que sai da praça para oeste.
- **Prova de que essa rua não tinha rota**: filtrando os samples estáticos de todas as
  LivingWorld carregadas (`MafiaEconomy/tests/roads.out.txt`, 20 m de passo) na faixa
  X −8000..0, Y −47000..−43000, há **0 samples**. Nenhuma LivingWorld/veículo passa nessa rua;
  as duas da praça são as que cruzam a praça (a 12 m e 24 m).
- O slope máximo de 0,32 está num único trecho curto de 2 m: (-6000,-45000,15917) →
  (-6204,-44976,15982), 65 cm de subida em 2,04 m. Pode ser rampa curta ou 2–3 degraus; é o
  ponto a validar com carro antes de confiar na rota. O resto fica em torno de 0,10 ou menos.

### Rota candidata (para a integração do coordenador)
- Nome sugerido: `SanCeleste_townhall_oeste`; sentido único (rua estreita, direção do path);
  velocidade 600–650 cm/s; comprimento 113 m (abaixo dos 200–500 m pedidos; dá para estender
  depois). Pontos: os 17 acima.
- Integração sugerida no `main.lua` (não feita nesta rodada): nova fonte `kind="custom"` em
  `refreshRoads`/`routeValid`/`findSpawnPoint`, com um ator vazio + `USplineComponent` no padrão
  já usado pelo MafiaPolice (`world:SpawnActor(/Script/Engine.Actor)`,
  `AddComponentByClass(/Script/Engine.SplineComponent)`,
  `KismetMathLibrary:MakeTransform(...)`, `sp:SetSplinePoints(pts, 1, true)`), dono guardado no
  estado do mod (não em `_G`), componente relido do ator a cada uso, velocidade por rota,
  prova de rota (`RouteProbationSec`/`RouteProbationMove`) e spawn fora do
  `NarrowZones.SanCeleste_praca` + buffer. Sentido único por padrão; dois sentidos só se a rua
  for larga.

### Plano detalhado de `kind="custom"` (para a próxima janela de RAM)
Nada aqui foi executado nesta rodada (a RAM chegou a ~790 MB livres e o coordenador pediu para
parar). É o roteiro de implementação, com os pontos exatos do `main.lua` e os critérios de
aceite.

1. **CONFIG** (depois de `ExtraSplineSources`):
   ```lua
   UseCustomRoutes = true,
   CustomRoutes = {},                  -- vazio; a rota medida entra por AddCustomRoute ou aqui
   CustomRouteTag = "MafiaTrafficRoute",
   CustomRouteMinPoints = 2,
   CustomRouteMaxPoints = 64,
   CustomRouteMinLength = 8000,        -- cm; a prova da praça tem 113 m
   CustomRouteMaxLength = 50000,       -- cm (200–500 m de produção)
   CustomRouteMaxSlope = 0.33,         -- |dz| / distância horizontal entre pontos
   CustomRouteMaxZJump = 200,          -- cm entre pontos consecutivos
   CustomRouteMaxTotalRise = 1000,     -- cm de subida/descida acumulada
   CustomRouteLengthTolerance = 0.10,  -- spline vs polilinha
   ```
2. **Validação estática** (`validateRoutePoints(pts)`, sem UObject): pontos numéricos, sem
   duplicados (horizontal ≥ 100 cm), comprimento em [min, max], slope por segmento ≤ 0,33,
   `|dz|` ≤ 200 cm e subida/descida total ≤ 1000 cm. Devolve comprimento planar e motivo da
   rejeição; log `[MafiaTraffic] rota custom <id> rejeitada: <motivo>` e segue o jogo.
3. **Holder** (`ensureCustomHolder(def)`): `resolve("/Script/Engine.Actor")`,
   `"/Script/Engine.SplineComponent"` e `"/Script/Engine.Default__KismetMathLibrary"` (são
   `/Script`, cache permanente do `resolve`; nunca `StaticFindObject`). `world:SpawnActor(actor,
   {0,0,0}, rot0)`, tag `MafiaTrafficRoute`, `AddComponentByClass(splineCls, false,
   kml:MakeTransform(...), false)`, `SetSplinePoints(points, 1, true)`. Conferir de volta:
   `GetSplineLength() > 0` e dentro de ±10% do comprimento planar; extremos da spline a ±50 cm
   do primeiro/último ponto. Guardar em `S.routeHolders[id] = { holder, holderName, spline,
   worldAddr, length }` — no **estado do mod** (herdado na recarga, `S.version` continua 2), nada
   em `_G`. Mundo trocado (`worldAddr` diferente): descartar a referência **sem tocar** no ator
   e recriar no próximo refresh.
4. **snapshot()**: acrescentar `addrOf(rec.holder)` em `S.live.roads` para todos os holders, sem
   `GetAllActorsOfClass`; o holder recém-criado no refresh entra na hora no conjunto vivo.
5. **refreshRoads()**: para cada def válida, `ensureCustomHolder` e anexar
   `{ kind="custom", customId=def.id, road=holder, roadName="custom:"..def.id, spline=comp,
   speed=def.speed, probation=def.probation and not S.routeTested[roadName] }`. O log de malha
   vira `roadmap=... livingworld=... cena/carroça=... custom=N`.
6. **routeValid(r)**: branch `custom`: `rec = S.routeHolders[r.customId]`; conferir
   `isLive(rec.holder, "roads", rec.holderName)`; reler o componente do ator
   (`GetComponentByClass(CONFIG.SplineComponentClass)`) e gravar `r.spline`; false se o holder
   sumiu, é de outro mundo ou o componente não existe.
7. **Velocidade por rota**: `routeSpeed(r) = r.speed` (600–650 na rota nova) ou
   `CONFIG.AISpeedLimit`; `startDriving` usa `routeSpeed`; `cruiseOf` usa `routeSpeed(car.route)`
   e continua respeitando fuga e limite de trecho estreito; `releaseCar` restaura o global.
8. **Spawn/reroute**: não mudar a lógica. `kind ~= "spline"` já força sentido único, e
   `nearestRoute` já exclui rota em prova não aprovada. O `findSpawnPoint` continua aplicando
   `narrowZoneAt(p, NarrowSpawnBuffer)`, cone de câmera, `farFromOtherCars` e objetivo — a rota
   nova não despeja carro no corredor da praça por construção.
9. **Menu F12**: opção bool `custom` ("Rotas internas", padrão true) lida com `MFR.getSetting`;
   desligar remove a fonte de `refreshRoads` e impede novos spawns; carro que já está numa rota
   custom termina o caminho (não destruir holder com carro seguindo).
10. **API de diagnóstico/teste** em `_G.MafiaTraffic`:
    ```lua
    CustomRoutesInfo()            -- id, comprimento, speed, probation, ok/motivo
    AddCustomRoute(def)           -- valida e guarda em S.runtimeRoutes (herdado na recarga)
    RemoveCustomRoute(id)
    NavPathPoints(a, b)           -- só leitura: PathPoints/GetPathLength/IsPartial do navmesh
    RouteCheck(id)                -- validação da polilinha, sem criar ator
    TestSpawnOnRoute(id)          -- 1 carro escondido na rota, fora do corredor e da vista
    ```
    `TestSpawnOnRoute` reusa `spawnSpawner`/`track` e as fases `spawning → seating → driving`
    existentes. Escolhe o sample da rota mais próximo de `SpawnMinDistance` do jogador que
    respeite `narrowZoneAt(p, NarrowSpawnBuffer)`, fora da vista, `farFromOtherCars` e longe de
    objetivo; se a rota for curta (113 m), aceita no mínimo 50 m do jogador **só no teste**,
    registrando a exceção no log. Devolve id/fase ou false + motivo.
11. **Procedimento ao vivo da próxima janela** (densidade 3, trava, 1 carro):
    1. conferir `paused=false`, jogador válido, densidade 3; `ClearAll()` se a densidade tiver
       carros sobrando;
    2. `dofile` do `main.lua` (fonte) no canal x; conferir log `carregado` e
       `ruas: ... custom=1`;
    3. `AddCustomRoute{ id="SanCeleste_townhall_oeste", speed=650, probation=true,
       points=<17 pontos da seção acima> }`;
    4. `CustomRoutesInfo()` e `RouteCheck(id)`: comprimento ~113 m, slope máx 0,32;
    5. `TestSpawnOnRoute(id)`: ler fase/velocidade/posição a cada 5 s por ~30 s. **Aceite**:
       fase `driving`, ≥20 m andados a partir do spawn, motorista sentado, sem cair mais de 3 m
       do Z da rota; no fim `ClearAll()`, jogador de volta, trava apagada, densidade 3;
    6. se travar no trecho de 0,32 (X≈-6100, Y≈-45000): marcar `S.badRoutes`, testar o sentido
       inverso (townhall→praça) e, se necessário, cortar o trecho e usar só a rua reta de
       Y≈-45000 como rota de 45–60 m; registrar o resultado na seção 12.
12. **Segurança de recarga/crash**: tudo em `try`/`pcall`; nenhum `FindAllOf`/
    `StaticFindObject`; `resolve` só de `/Script` (permanente); o holder é do mod e não depende
    de varredura para ser achado; `checkWorld` limpa `S.routeHolders` sem tocar nos atores do
    mundo antigo; `unpinAll` não mexe nos holders; estado herdado inicializa os campos novos.
13. **Riscos conhecidos**: navmesh de pedestre pode ter escada/calçada; o carro pode ficar preso
    no slope de 0,32 ou na largura da rua; nesse caso a rota é descartada por `badRoutes`/prova,
    sem derrubar o jogo. A rota de 113 m é curta; depois de aprovada, medir a extensão para
    200–500 m (novos destinos ou encadeamento de paths).

### Limitações e pendências
- **Sem teste de carro**: a ordem de RAM veio antes; nenhum veículo foi criado nesta rodada.
  A rota de 113 m e o trecho de slope 0,32 continuam não verificados.
- Navmesh é de **pedestre**: pode incluir calçada, rampa e escada; o path é suavizado e pode
  cortar esquina. A validação por slope (0,32) e o teste de 1 carro são obrigatórios antes de
  habilitar.
- Medir se a rua de Y≈-45000 é larga o bastante para um carro e se há obstáculos (carroças,
  bancas); não há trace nenhum nesta análise.
- A devolução do jogador: `K2_TeleportTo` para a origem guardada devolveu true, mas a leitura
  seguinte mostrou (-1987,-56897,15547), ~24 m da origem (-3872,-55512,15911). Não houve log de
  rede de segurança; no mesmo horário outro agente testava roubo de carro (log
  23:17:27–23:18:45, `carro solto do MafiaTraffic`), então a posição pode ter sido alterada por
  esse teste. Fica registrado para conferência.
- Enquanto o jogador ficou parado na praça, carros do próprio tráfego o atropelaram duas vezes
  a 17 e 16 km/h (dano 0,5 cada; vida ~14,47/15, regenera sozinha). Nenhum carro de teste meu.
- A varredura das demais classes de spline na praça e a validação estética da rota ficam para a
  próxima rodada, quando houver RAM.

Arquivos alterados nesta rodada: somente `notes/traffic.md` (sem código; integração com o
coordenador).

## 13. Rodada das 23:29–23:39 (canal x): `kind="custom"` implementado e REPROVADO

O plano acima foi implementado no `main.lua` (CONFIG, validação, holder `USplineComponent`,
snapshot, refresh, velocidade por rota, prova, menu "Rotas internas", API `AddCustomRoute`/
`RemoveCustomRoute`/`CustomRoutesInfo`/`RouteCheck`/`TestRoute`). Duas rotas foram medidas a partir
do navmesh (113 m e 84 m) e testadas com 1 carro.

**Resultado conclusivo: o navmesh é de PEDESTRE e não serve como leito de carro.**
- O carro de teste andou só **2–5 m e parou** (reproduzível em -8058,-45765), sem frenagem do mod
  (o corredor de obstáculos não via nada); uma partida no meio da rota caiu ~8 m.
- Sem erro de Lua/crash; o problema é a geometria (calçada/rampa/escada, largura, atrito da IA).
- As rotas de teste foram removidas (`RemoveCustomRoute`), os carros de teste limpos (`ClearAll`),
  a densidade voltou a 14 e `CustomRoutesInfo()` = 0. O código de rota custom fica no módulo
  (desligado por falta de defs em `CONFIG.CustomRoutes`), para quando houver uma rota de carro
  de verdade.
- Próximo caminho possível: extrair splines de rua reais do jogo (data layer
  `World_Persistent_DrivingSplines`, não extraída) ou gravar a rota manualmente sobre o leito da
  rua com traces/altura; **não** usar `NavigationSystemV1` (pedestre).

## 14. Rodada de 27/11 (estática): recuperação de batida (ré)

Pedido do usuário: "a IA de motoristas ainda é muito burra; elas não dão ré quando batem."
Implementado em `mods/lua/MafiaTraffic/Scripts/main.lua`. **Nada foi testado ao vivo nesta
rodada** (jogo fechado por ordem do coordenador; sem ponte e sem build). Verificação só
estática: `luaparser 4.2.0` (sintaxe OK, 3.266 linhas), 152 chaves do `CONFIG` (0 referências
sem definição, 0 duplicadas) e revisão dos pontos de integração.

### Comportamento
- **Onde roda**: loop de obstáculos de 250 ms (`reactToObstacle` → `updateReverse`), por carro
  em `driving`, depois de `prepare()`/`snapshot()`. O tick de 1 s (`updateCar`) continua sendo
  o ciclo principal (fases, remoção, fim de rota); a ré é uma fase curta com os campos
  `reversing`/`reversePhase` no carro.
- **Detecção de preso/batida**: velocidade real de `GetVelocity` (a mesma de `obstacleAhead`)
  **e** deslocamento de posição entre amostras. Conta como preso quando, por `StuckSec`:
  `spd < StuckSpeed`, `stepMove < StuckMoveEps` por amostra e deslocamento total <
  `StuckMoveTotal` (creep lento de fila não conta). Não conta:
  - espera do trecho estreito (`narrowHold`) nem dentro do corredor (`NarrowAt`; por padrão a
    ré é desligada ali, `StuckReverseInNarrow=false`);
  - fila com folga: obstáculo à frente a mais de `StuckContactDist` do centro. Só o carro da
    frente (nada no corredor, ex.: parede) ou quem está encostado no obstáculo tenta a ré; o
    carro de trás de uma fila não recua;
  - fuga (`FleeVehicle`), suspensão (cinemática/input bloqueado/veículo roteirizado de missão,
    via `S.suspended`), jogador dirigindo, roubo em andamento, carro da garagem;
  - menos de `StuckMinDriveSec` desde a primeira amostra em `driving` (não pega spawn/arranque).
- **Recuperação**: `beginReverse` engata a ré pela **IA nativa do jogo**:
  `AH13Vehicle:FollowSplinePath(spline, MovementEndType, true, false, true, opposite)`. O
  quinto parâmetro é `bReverseDriving`; ele existe no `FH13VehicleAIState` do SDK
  (`H13Vehicles.hpp`, offset 0x0078) e o input handler do carro tem os ajustes de ré
  (`SteeringAssistReverse*`, `MinSplineLookaheadDistanceReversing`). Limite durante a ré:
  `StuckReverseSpeed` (350 cm/s ≈ 12,6 km/h). A faixa fica deslocada em
  `StuckReverseSideOffset` para um lado, alternando a cada tentativa (o corredor de obstáculos
  só informa que há algo à frente, não de que lado).
- **Sem ré em cima de ninguém** (`rearClearance`): a traseira é conferida pela lista de
  obstáculos do próprio passo (posições e velocidades já lidas; nenhum trace, nenhum
  `FindAllOf`). Exige `StuckReverseClear` cm livres atrás do para-choque para começar; aborta
  com `StuckReverseAbort`; veículo atrás aproximando acima de `StuckReverseClosingSpeed`
  bloqueia/aborta. O jogador a pé é um Character e conta; o jogador em outro carro conta pelo
  veículo. A ré também é abortada se o jogador entrar neste carro, se o roubo assumir, se o
  carro virar da garagem, se a rota ficar inválida ou se o tráfego for suspenso/desligado.
- **Fim**: mede o recuo. Volta à marcha normal com limite 1 por `StuckSettleSec` (freia; a IA
  troca a marcha), depois restaura o limite da rota e segue. Recuo menor que
  `StuckReverseMinMove` conta como tentativa falha.
- **Limites**: `StuckCooldownSec` entre tentativas e `StuckMaxTries` tentativas. Ao desistir, o
  carro fica com a política atual de remoção (`JamHiddenSec` parado fora da vista,
  `JamAnySec` parado na vista; com o jogador na frente ele não é removido). `StuckResetMove` de
  marcha à frente zera as tentativas; não há contador infinito.
- **Trecho estreito**: carro em ré é ignorado por `narrowPrepare`/`narrowApply` (o sentido dele
  muda com a velocidade da ré e ele não deve segurar/liberar o trecho durante a manobra).
- **Liberação no meio da ré**: `releaseCar` para a IA (`StopFollowingSplinePath` + `SetPower(0)`)
  se o carro estava em ré, para o carro liberado (jogador/roubo/motorista morto) não continuar
  recuando sozinho pela rota.

### CONFIG (`_G.MafiaTraffic.Config`; menu F12 → Tráfego → "Ré quando preso", ini `recovery`)
| Chave | Padrão | Uso |
|---|---|---|
| `StuckEnabled` | `true` | liga/desliga a recuperação (menu F12; ini `recovery`) |
| `StuckSpeed` | `25` cm/s | abaixo disto conta como parado |
| `StuckMoveEps` | `8` cm | deslocamento máximo por amostra de 250 ms |
| `StuckMoveTotal` | `120` cm | deslocamento máximo na janela inteira (creep não conta) |
| `StuckSec` | `5` s | tempo parado para engatar a ré |
| `StuckMinDriveSec` | `3` s | tempo mínimo em `driving` (não pega o spawn) |
| `StuckContactDist` | `560` cm | distância centro-a-centro: acima disto é fila com folga |
| `StuckReverseSec` | `1.6` s | duração da ré |
| `StuckReverseSpeed` | `350` cm/s | limite durante a ré |
| `StuckReverseMinMove` | `100` cm | recuo mínimo para considerar que saiu |
| `StuckReverseClear` | `500` cm | folga atrás do para-choque para começar |
| `StuckReverseAbort` | `250` cm | folga atrás para abortar a ré |
| `StuckReverseCarGap` | `250` cm | centro do carro → para-choque traseiro |
| `StuckReverseSideOffset` | `200` cm | deslocamento lateral durante a ré (alterna) |
| `StuckReverseClosingSpeed` | `120` cm/s | veículo atrás aproximando mais rápido que isto bloqueia |
| `StuckSettleSec` | `0.4` s | freando (limite 1) antes de retomar |
| `StuckCooldownSec` | `4` s | intervalo entre tentativas |
| `StuckMaxTries` | `3` | tentativas antes de desistir |
| `StuckResetMove` | `1500` cm | marcha à frente que zera as tentativas |
| `StuckReverseInNarrow` | `false` | permite ré dentro do trecho estreito (não recomendado) |

### Logs (prefixo do mod: `[MafiaTraffic] `)
- `ré: <carro> preso há 5.0 s, engatando (tentativa 1/3, traseira 12.0 m, lado direito)`
- `ré: <carro> recuou 2.1 m e retomou a rota`
- `ré: <carro> sem sair (recuou 0.2 m)`
- `ré: <carro>: abortada (traseira 2.3 m, vizinho aproximando)`
- `ré: <carro>: cancelada (suspenso)` / `cancelada (recuperação desligada)` /
  `cancelada (rota inválida)`
- `ré: <carro> desistiu após 3 tentativas; a remoção segue a política de engarrafamento`

### Diagnóstico e API
- `_G.MafiaTraffic.StuckInfo()` (somente leitura; chama `prepare()` antes): lista por carro em
  `driving` com `vehicle`, `reversing`, `reversePhase`, `tries`, `lastResult`, `moved`,
  `stuckFor`, `gaveUp`, `narrowHold`, `inNarrow`, `blockedBy` e `speed` (cm/s).
- `_G.MafiaTraffic.Config` expõe as chaves acima; `State.cars` tem os campos
  `stuckSince`, `stuckAtLoc`, `reverseTries`, `reversePhase`, `reverseUntil`,
  `lastReverseResult`, etc. O menu F12 liga/desliga e grava `recovery` no `config.ini`.

### Teste ao vivo (próxima janela, ainda não executado)
1. Entrar no Free Ride e conferir no log `[MafiaTraffic] carregado` e
   `registrado no menu F12`; F12 → Tráfego: "Ré quando preso" ligado (padrão).
2. Densidade 3. Com um carro do tráfego andando, parar o carro do jogador na frente dele (ou,
   com a trava `bridge\player.lock`, teleportar o jogador a pé para a faixa ~20 m à frente).
   O carro deve frear, buzinar e, após `StuckSec` (5 s) parado e encostado, logar
   `ré: ... engatando` e recuar 1–2 s; depois `recuou ... e retomou a rota`.
3. Repetir com um carro do tráfego parado atrás de outro (fila): o de trás **não** deve dar ré
   (folga > `StuckContactDist`); o da frente, se estiver encostado numa parede, deve tentar.
4. Ficar atrás do carro (jogador a pé ou em outro veículo) durante a ré: deve abortar com
   `abortada (traseira ...)` e não encostar. O mesmo com um carro do tráfego chegando rápido
   por trás.
5. Repetir dentro do trecho estreito de San Celeste: sem ré (`NarrowAt`); a passagem alternada
   continua, e parado fora da vista por `NarrowJamHiddenSec`/`JamHiddenSec` sai pela política
   atual.
6. Durante a ré: entrar no carro (o jogador) → `releaseCar` para a IA; pedir `FleeVehicle` no
   mesmo carro → a fuga assume; desligar "Ré quando preso" no F12 → cancela no próximo passo;
   abrir uma cinemática/missão → `cancelada (suspenso)`.
7. `_G.MafiaTraffic.StuckInfo()` antes/depois: `tries`, `reversing`, `lastResult`, `speed` e
   `stuckFor` devem contar a história; `gaveUp=true` após 3 falhas.
8. Conferir que o carro removido após desistir é o mesmo que a política atual removeria (fora
   da vista por 20 s, ou 45 s na vista) e que nenhum carro com o jogador na frente é removido.

### Riscos e o que não foi verificado
- **Semântica de `bReverseDriving=true`**: o parâmetro e o estado existem no SDK, mas não foram
  vistos ao vivo. É suposição que ele faça o carro recuar de verdade pela rota (e não uma
  manobra/curva). Se o carro não se mover, o log mostra `sem sair` por até 3 tentativas e a
  política atual remove; a recuperação pode ser desligada no F12 sem tocar no resto do mod.
- **Throttle manual não usado**: `SetPower(0)` é verificado no mod (o carro perde velocidade),
  mas `SetPower` negativo, `SetGear`, `SetSteering` e `SetForwardVelocity` não foram
  exercitados. Preferi a IA nativa; `FH13VehicleAIState.bUseReverseUnblocking` e
  `AH13Vehicle:IsDriveStuck()` existem no SDK mas também não foram usados/testados.
- **`SetPathTargetOffset` na ré**: pode ser interpretado do lado oposto ao da marcha; por isso o
  lado alterna e o valor é moderado.
- **Traseira fora da lista de obstáculos** (parede atrás, terreno): a ré não move, gasta a
  tentativa e a remoção segue a política atual.
- **Recarga no meio da ré**: com estado herdado (`S.version` 2) a fase continua; num estado Lua
  novo (readoção por tags) o carro pode ficar em modo ré até o fim da spline. É raro (janela de
  ~2 s) e os timeouts removem fora da vista; registrar se aparecer.
- **Ajuste fino ao vivo**: `StuckSec=5` e `StuckReverseClear=500` são conservadores; se a praça
  tiver carros encostados que não recuam por causa de um vizinho a 4 m, medir com `StuckInfo()`
  e reduzir `StuckReverseClear`/`StuckReverseAbort` com cuidado.
Arquivos alterados nesta rodada: `mods/lua/MafiaTraffic/Scripts/main.lua` (CONFIG, recuperação,
menu, `StuckInfo`) e `notes/traffic.md` (esta seção).

## 2026-11-27 — teste ao vivo da ré

- O código foi integrado e rodou ao vivo: `BP_Beneventi24HP... recuou 3.4 m e retomou a
  rota` (10:00:54); `BP_DufortCamionette` recuou 0.1 m; `BP_Dufort30`/`BP_Eckhart`
  terminaram `sem sair (0.0 m)`.
- Conclusão: o `FollowSplinePath(..., bReverseDriving=true, ...)` nativo funciona **em
  parte**; carros com traseira 5–7 m ainda não saem (o flag não move o carro naquele caso).
- O teste direto `SetGear(-1)`/`SetPower` não devolveu leitura conclusiva (callback do carro
  liberado). Foi implementado como opção F12 **"Ré direta (experimental)"**
  (`StuckDirectReverse`, default false; ini `direct_reverse`): em `beginReverse` solta a
  spline, `SetBrake/SetHandbrake/SetSteering(0)`, `SetGear(-1)`, `SetPower(StuckDirectPower)`;
  no fim `SetPower(0)`, `SetGear(1)`, `SetBrake(1)` e `startDriving`. **Não testado ao vivo**;
  ligar no F12 e medir com `StuckInfo()`/deslocamento/sinal.
- Ajuste fino: `StuckReverseSec/Speed/Clear` com `StuckInfo()`.
- O F12 "Ré quando preso" permite desligar; a remoção segue a política atual.
- O jogo foi fechado após o teste; nada commitado.

## 15. Rework de IA de tráfego (2026-11-27) — implementado, teste ao vivo pendente

Pedido do usuário: "o pathfinder dos carros ainda está muito ruim... revisão completa dos carros
pra eles serem inteligentes de verdade, desviando de obstáculos, dando ré quando necessário,
buzinando etc. hoje tá tendo engarrafamento atoa, eles se batem e explodem atoa."

### Diagnóstico (auditoria estática + sonda ao vivo)

- A spline do LivingWorld é `USplineComponent` pura (`IsA(H13VehicleSplinePath)=false`), sem
  `RightClearance`/`LeftClearance`; não é navmesh de pedestre, mas é geometria compartilhada com
  carroça/pedestre. `BP_Horse_Spline*` era aceito como rua sem filtro de largura.
- O mod sorteava `opposite` em **toda** spline (`BothDirections`), criando confronto frontal. Sonda
  ao vivo: 6 carros na mesma spline `...1327808636`, 3 em contramão, velocidades 703/1/447/108/18.
- A frenagem assumia obstáculo parado e 600 cm/s²; o carro real freia ~300. Fila que anda freava
  até parar; carro via e ainda batia.
- A ré disparava com o centro do obstáculo a <=560 cm, mas o carro para a 650 cm; e exigia 500 cm
  livres atrás. Em fila, nunca qualificava. O tick de 1 s cancelava a ré direta e o freio ficava
  preso.
- O lock do trecho estreito não tinha verde máximo/stall; um carro parado dentro travava o outro
  sentido. O desvio podia ir para a esquerda (contramão) sem checar espaço. A remoção apagava
  carro na vista aos 45 s e contava 40 cm/s como parado.
- Carro de tráfego era elegível a fogo por queda de saúde nativa em batida de IA, e a explosão em
  cadeia (5,5 m) acendia vizinhos: o engarrafamento virava carros em chamas.

### Mudanças no `MafiaTraffic` (fonte; bundle gerado)

1. **Rotas**: `AllowCartRoutes=false` por padrão (F12 "Rotas de carroça"); largura lida de
   `UH13VehicleSplinePath.RightClearance/LeftClearance` quando existir; largura desconhecida =
   **mão única no sentido natural**; `twoWay` só com largura >= `TwoWayMinWidth=700` e
   `AllowTwoWay` (F12 "Mão dupla em rua larga"). `laneOffset` = 0 em oneWay e centro da faixa da
   direita quando twoWay. Pass-by oneWay nasce atrás do jogador (nunca inverte). `RoadsInfo` mostra
   `width/twoWay/oneWay/laneOffset`.
2. **Car-following** (`desiredSpeedForGap`): velocidade relativa e posição predita; folga de
   repouso 400 cm + `spd*ObstacleFollowTime` (0,8 s) para líder em movimento; hardCap
   `sqrt(2*ObstacleDecelReal*gap)` com `ObstacleDecelReal=300`; fila que anda não para; freio
   comandado limitado por `ObstacleMaxDecel`.
3. **Classificação** (`classifyObstacle`/`obstacleAhead`): mesma direção/contramão/estático por
   heading (`fx/fy` do veículo) e `vLead`, não por velocidade; obstáculo predito em 0,35 s
   (pedestre 0,5 s); contramão só conta se centrada; `obstacleList` filtra morto/ragdoll
   (`IgnoreDead`) e o jogador nunca é filtrado.
4. **Ré** (`reverseTrigger`/`beginReverse`/`updateReverse`): dispara por gap entre para-choques
   <=200 cm ou obstáculo nil (parede); folga traseira 300/200 cm; **ré direta principal**
   (`SetGear(-1)`, potência 0,55 após engate, esterço para o lado oposto ao obstáculo,
   confirmação por deslocamento/velocidade, kick e aborto); fallback nativo com
   `AIState.bUseReverseUnblocking=true`; settle solta freio/marcha antes de `startDriving`; após
   a ré mantém offset lateral por 4 s; reroute de 1 s não age durante ré/settle.
5. **Trecho estreito**: verde máximo 20 s e stall 6 s/300 cm por sentido com `frontS` correto
   (+1 maior, -1 menor); carro já dentro sempre anda (inclusive do sentido oposto); entrada exige
   vaga, frente não parada e saída livre (`NarrowExitProbe=800`); na vista o lock é liberado e o
   carro vira abandonado em vez de `Destroy`.
6. **Buzina/desvio**: buzina 1,2 s para jogador/pedestre e 2,0 s para veículo; `blockedSince` só
   com impedimento real (fila sameDirection em movimento não conta); desvio só com espaço lateral
   comprovado (`sideClear`, sonda 700 cm/250 cm), nunca à esquerda em oneWay, reset de tentativas
   por 10 s/obstáculo novo.
7. **Remoção**: deslocamento acumulado 100 cm (carro a 40 cm/s não é "parado"); `Destroy` só fora
   da vista; na vista, nova tentativa de ré/reroute aos 45 s e `releaseCar` após mais 45 s.
8. **Handoff**: `releaseCar` para a IA e aplica freio/freio de mão/marcha 1 em qualquer motivo
   exceto "jogador entrou".
9. **Menu/config**: `two_way`, `cart_routes`, "Ré inteligente" (id `direct_reverse`), além de
   densidade/missões/rotas internas.
10. **Diagnóstico**: `_test` com `desiredSpeedForGap`, `classifyObstacle`, `reverseTrigger`,
    `routeDirection`, `narrowPick`; `S.loadedAt` separa carros novos dos herdados; `StuckInfo`
    mantém os campos antigos.

### Mudanças no `MafiaVehicleDamage`

- `CONFIG.TrafficCollisionFire=false` (F12 "Fogo por batida de trânsito", ini `traffic_fire`).
  Batida entre carros de IA não inicia fogo/explosão do tráfego; o dano e a fumaça continuam e a
  ratio é mantida logo acima de `FireAt` para não acender o fogo nativo (`SetHealthRatio(0)`).
- Cadeia: carro de tráfego só é incendiado se `byPlayer=true` ou a origem for explosão nativa
  (granada/molotov); cadeia nascida de batida de IA só aplica dano. Tiro do jogador, `M.Ignite` e
  `M.Damage(force=true)` mantêm o comportamento antigo.

### Verificação

- `luaparser 4.2.0`: `MafiaTraffic/main.lua` (~4.7k linhas) e `MafiaVehicleDamage/main.lua` OK.
- `MafiaTraffic/tests/drive_logic.lua`: **32 PASS, 0 FAIL** no modo de teste da ponte (canal f;
  `_G.TRAFFIC_TEST_MODE=true`, `dofile` do fonte, sem loop). Inclui regressões da fórmula antiga
  (fila em movimento) e do critério antigo de ré (centro 560).
- **Teste ao vivo (2026-11-27 ~13:40, jogo aberto, hot-reload dos dois módulos)**: suíte
  `production/qa/live/traffic_rework_2026-11-27.lua` **12 PASS, 0 FAIL**; 9 ruas todas oneWay
  (LivingWorld sem clearance), 6 carros, 0 em contramão em oneWay, 0 ré presa, 32/32 testes puros.
  Spawns novos: `routeOpp=false`, `oneWay=true`. Snapshot: 6 carros andando (633–1093 cm/s),
  nenhum parado. Dano de colisão de IA (`M.Damage 0.95, "collision", sem force`): estágio
  continuou `ok` e a ratio ficou em 0,07 (sem fogo), restaurada para 1,0 com `Rebaseline`.
  Nenhum `ERRO em obstáculo` no log. Evidência: `production/qa/evidence/traffic-after-2026-11-27.md`.
- **Ainda não testado ao vivo**: sinal de `DirectSteerSign` em manobra completa, `SetGear(-1)`/
  potência em jogo, escrita do `bUseReverseUnblocking` no fallback, leitura de clearance em spline
  H13 real, desvio com espaço, verde máximo/stall do trecho, handoff do roubo. A ré direta foi
  acionada (`engatando direta`) mas o jogo suspendeu por input em seguida.
- Script de teste ao vivo: `production/qa/live/traffic_rework_2026-11-27.lua` (somente leitura).
- Evidência "antes": `production/qa/evidence/traffic-before-2026-11-27.md`.
- Bundle `MafiaFreeRide/Scripts/traffic.lua` e `vehicle_damage.lua` **não** editados à mão; build
  central rodado e sincronizado (14/14 módulos parseiam). Nada commitado.
- Pesquisa pendente: `World_Persistent_DrivingSplines` (data layer) e se alguma spline de
  veículo/carroça usa `UH13VehicleSplinePath` com clearance populada; a sonda ao vivo das
  LivingWorld já respondeu que elas não têm.


## 16. Faróis do tráfego (2026-11-27)

Pedido: "os carros devem ligar os farois a noite também."

- **Regra** (`CONFIG.HeadlightsEnabled`, padrão `true`): farol aceso quando a hora do
  `MafiaWorld` (`_G.MafiaWorld.State.hour`) está em `>= 18.5` ou `< 6.5`, ou quando o clima é
  `rain`/`storm`/`fog` com `HeadlightsInBadWeather=true`. Sem `MafiaWorld` carregado ou sem
  hora válida, não mexe nas luzes.
- **API nativa**: `AH13Vehicle:SetLightState(EVehicleLightType, EVehicleLightState)` com
  LowBeam=2 e Running=4; `ForceOn=1` para ligar e `Automatic=0` para devolver. Constantes vêm de
  `H13SaveGame_enums.hpp`, conferidas no dump.
- **Onde aplica**: em `startDriving` e a cada `updateCar` (reassert a cada
  `HeadlightReassertSec=30 s`, porque o jogo pode voltar ao automático). Em `releaseCar` volta os
  dois tipos para `Automatic` antes de entregar ao jogo.
- **Menu/config**: F12 "Faróis à noite" (id `headlights`, seção `traffic`, chave `headlights`).
- **Teste**: `tests/drive_logic.lua` ganhou 9 casos de `headlightsWanted` (23/19/5/7/12 h, chuva,
  tempestade, neblina, hora ausente) — **41 PASS, 0 FAIL**.
- **Ao vivo (27/11, canal u, hot-reload)**: `headlightsEnabled=true`, hora 15.29, clima `rain`;
  carro `BP_Beneventi24HP_C_2146594835` com `headlightsOn=true`. Como o clima estava chuvoso, o
  farol acendeu de dia — é a regra de mau tempo, de propósito. À noite o gatilho é a hora.
- **Ao vivo com o bundle carregado (restart)**: hora 23.07, `clear`, **6 de 7 carros** com
  `headlightsOn=true`; o sétimo não estava em fase `driving` e recebe o farol quando começa a
  andar. A restauração para `Automatic` em `releaseCar` evita farol preso ao entregar o carro.
- Bundle `MafiaFreeRide/Scripts/traffic.lua` rebuildado (não editado à mão) e parse OK.

## 17. Hardening do loop de obstáculos/ré (2026-11-27, crash 18:30)

O crash `luaH_getshortstr` -> `convert_struct_to_lua_table` (dump
`production/qa/evidence/crash-2026-11-27-1830/`) pode ter vindo da leitura de posição/velocidade
(FVector) por UFunction no game thread; este módulo era o segundo suspeito.

- `alive(a)`: agora exige `IsValid`, ausência de `HasAnyInternalFlags(0x10000000)` (Unreachable) e
  `bActorIsBeingDestroyed ~= true` (pcall). `RF_INTERNAL_UNREACHABLE` é declarado uma vez, antes de
  `alive`, e reaproveitado por `condemned()`.
- `obstacleList`: primeiro passo dentro do pcall é `if not alive(a) then return nil end`;
  posição/velocidade/forward só são lidas depois. Cada leitura de struct é precedida do tripwire
  `obstacleList chars|veh`.
- `updateReverse`: se `isLive(car.vehicle, "veh", car.vehicleName)` falhar, nenhuma chamada é feita
  no veículo: usa `car.lastLoc`, abandona a ré com log e devolve `true` (a reação normal também não
  toca no ator; `verifyCar`/`*Lost` resolvem a perda no tick seguinte).
- `endReverse`: idem; a posição final vem de `car.lastLoc` quando o veículo não está no conjunto
  vivo; setters de freio/marcha só rodam com o veículo vivo. **O fim da ré agora é sempre logado**
  (`fim`, rota inválida, abortada...), uma vez por ré (`car.reverseEndLogged`, limpo em
  `beginReverse`).
- `beginReverse`/`updateReverse`/`endReverse` têm tripwire (`CONFIG.Debug`, padrão `false`) com
  módulo + nome/endereço do carro imediatamente antes do `K2_GetActorLocation`.
- Parse OK; bundle `traffic.lua` rebuildado. Nada testado ao vivo nesta rodada.

## 18. Trilhas de cavalo (2026-11-28)

- **Sintoma:** rua sem carro, só cavalo, perto de (-8800, -78000). O jogador estava a 1–6 m de
  `BP_LivingWorldSpline_C_UAID_54BF648385B2C0E501_1893539470` (2,4 km).
- **Causa (medida ao vivo):** 3 dos 12 LivingWorldSplines têm `Car=0 Truck=0 Cart=0 Horse=1`
  (`..._1893539470`, `..._1735953479`, `..._2143995747`). O filtro `SplineVehicleKeys` (Car/Truck)
  as recusava; o tráfego nativo só põe cavalo nelas. "Rotas de carroça" não se aplica (outra classe,
  `BP_Horse_Spline*`, 0 carregadas ali).
- **Mudança:** `splineKind` classifica o spline (car/horse/none, cache `S.splineKinds`);
  `CONFIG.AllowHorseTrails` (F12 "Trilhas de cavalo", ini `horse_trails`) aceita as trilhas só de
  cavalo no Free Ride, em prova (`RouteProbation*`); reprovada na sessão não volta (`S.badRoutes`).
  Padrão ligado por pedido do usuário (28/11), junto com `AllowCartRoutes`.
- **Verificado ao vivo:** liberada à mão, 7 de 14 carros entraram na trilha em 1 min, a 22–39 km/h,
  no nível do chão; usuário: "funcionou bem". Com o código novo: `livingworld=12`, `rota nova
  aprovada: ..._1893539470` (11:25:02). As outras duas trilhas não foram observadas andando.

## API e táxis do contrato Fatia A (2026-11-28)

- `_G.MafiaTraffic.GetRoadSamples()` (`main.lua`, `getRoadSamples`): **cópia** dos pontos de
  `S.samples` como array de `{X,Y,Z}` em cm, só números. `{}` antes do primeiro spawn e logo após
  uma troca de mundo (o cache é por mapa e só cobre ruas já avaliadas pelo spawn). Não toca UObject:
  seguro em callback do barramento.
- Táxis raros: `[traffic] taxi_chance` (padrão `0.03`, cortado em 0..1; `0` desliga e nem carrega a
  classe). `CONFIG.TaxiClass = /Game/Nero/Vehicles/ShubertSix/BP_ShubertSixTaxi.BP_ShubertSixTaxi_C`.
  - A classe é carregada uma vez por ligamento do tráfego (`preloadTaxi`, na transição para ligado)
    por `resolve` (LoadAsset + fixação no `MafiaTraffic_Pin`); falha desliga táxis até religar.
    O spawn só lê `S.resolved` (sem LoadAsset no tick). `unpinAll` esquece a classe com as outras.
  - `trySpawnOne` sorteia (`rollTaxi`); táxi = `World:SpawnActor` da classe (receita de
    `notes/garage.md:66-70`), tags `MafiaTraffic` + `MafiaTrafficTaxi`, escondido até a rota, e
    `bStartEngineOnEntry = true`. Entra no ciclo normal em `spawning` já com `vehicle` (sem
    `vehSpawner`): motorista pelo spawner de NPC + `EnterSeat`, igual aos outros carros. Se o
    SpawnActor falhar, nasce um carro comum no mesmo ponto.
  - **Não verificado ao vivo:** se a IA do táxi criado por SpawnActor aceita `FollowSplinePath` como
    os carros de spawner. Falha cai nos timeouts existentes (`motorista não sentou`, `parado`).
    Para desligar sem código: `taxi_chance=0`.

## 19. "Seguir a vida": fim do abandono em cascata (2026-11-28, ao vivo)

Pedido do usuário: "deu um puta engarrafamento à toa e tá todo mundo parado sem fazer nada; era pra
eles tentarem seguir a vida."

### Diagnóstico ao vivo (21:51, praça de San Celeste, 14 carros)
- 5 de 13 carros em `driving` andando; **8 carros com a tag do tráfego fora de `driving`, todos com o
  motorista do tráfego vivo e sentado**, sem spline, freio de mão puxado, vários a 7–11 m do jogador.
- Causa 1: na vista, engarrafado por `JamAnySec + JamVisibleGiveUpSec` (ou ré esgotada, ou preso na boca
  do trecho estreito), o carro ia para `releaseCar` e virava "abandonado". Abandonado só some a
  `OrphanDespawnDistance` (300 m) **e** fora da vista; com o jogador por perto, vira barreira fixa. Os de
  trás travavam, eram abandonados também: cascata.
- Causa 2 (bug de relógio): `narrowWaitSince` é gravado por `narrowPrepare` em `S.obsClock` (segundos
  desde a carga), mas `updateCar` comparava com `os.time()`. A espera parecia ter ~1,7e9 s: todo carro
  na boca da praça, na vista, liberava o lock a cada segundo (72 linhas de log) e era abandonado na hora.
- Causa 3: em mão única sem largura conhecida (todas as LivingWorld), o desvio só ia para a direita, que
  na rua estreita é parede; nada contornava um carro parado.
- Causa 4: civil do MafiaPedestrians parado no eixo da rua, **congelado pelo LOD de IA nativo** (tag
  `H13.Perf.Frozen`, ~70 m do jogador): `MoveToLocation` aceito, MoveStatus 3, não anda. O carro atrás
  ficou minutos parado (o desvio não passava: a IA nativa freia para o pedestre mesmo com offset).

### Mudanças (`mods/lua/MafiaTraffic/Scripts/main.lua`)
- `moveOn(car, vl, t, why)`: substitui os três `releaseCar` de engarrafamento na vista. Zera ré/desvio/
  espera, alterna entre rota alternativa próxima e retomar a própria rota do ponto atual, dá
  `GoAroundSec` (12 s) de licença para contornar pela esquerda. Intervalo mínimo `MoveOnMinGapSec` (10 s).
  Log `seguir a vida: <carro> (<motivo>, <como>, vez N)`.
- Readoção: `updateReleased` devolve ao tráfego o carro liberado por engarrafamento (ou de motivo
  desconhecido, versões anteriores) depois de `ReadoptAfterSec` (5 s), se o motorista do tráfego estiver
  vivo e sentado e o carro não for do jogador/protegido/em roubo. `releaseCar` agora grava
  `car.releaseReason` e sempre loga `carro liberado: <carro> (<motivo>)`.
- Relógio do trecho estreito corrigido (`waited` em `S.obsClock`); log do lock limitado a 1 a cada 10 s e
  só quando havia sentido ativo.
- Desvio pela esquerda em mão única quando o obstáculo está parado e não vem na contramão (carro parado,
  pedestre, jogador), ou durante a licença do `moveOn`.
- `stepAside`: depois da buzina (`PedStepAsideAfterSec` 2,5 s, repete a cada 4 s), civil (classe com
  "Civilian") parado na pista anda 3,5 m para o lado (`MoveToLocation` no controlador). Se tiver a tag
  `H13.Perf.Frozen` e estiver a mais de 40 m do jogador, teleporte curto (`K2_TeleportTo`, devolve bool).
- `JamAnySec` 45 → 20, `JamVisibleGiveUpSec` 45 → 15.

### Verificação ao vivo (hot-reload por `dofile` do bundle no canal x)
- Na carga: 15 carros abandonados readotados (`retomado após abandono`); 30 s depois, 10/14 andando e 0
  abandonados com motorista (antes 5/13 + 8 abandonados). Depois do `stepAside`, o carro preso atrás do
  civil congelado andou ~80 m; 12/14 andando. Parados restantes: espera legítima da passagem alternada
  (lock com 2 carros andando dentro). Nenhum `ERRO` do módulo.
- `tests/drive_logic.lua` em estado isolado (canal f, `TRAFFIC_TEST_MODE`): **41 PASS, 0 FAIL**.
- Bundle rebuildado. Nada commitado.

### Pendências
- O MafiaPedestrians posiciona civis parados no eixo da rua; o tráfego agora os afasta, mas a origem é do
  outro mod.
- Um `DufortCamionette` ainda repetiu `seguir a vida` 3 vezes em ~1 min num ponto (−7283, −57499); não
  investigado.
