# Roubo de carros (mod MafiaCarTheft)

Mod: `mods/lua/MafiaCarTheft/Scripts/main.lua` (+ `enabled.txt`, não instalado). Probes pela ponte em
`mods/lua/MafiaCarTheft/tests/`. Testes ao vivo feitos em 26/11 ~18:40–19:35, canal d, Free Ride
(`/Game/Nero/Maps/NeroWorld`), com o usuário jogando ao mesmo tempo.

## Resumo

| Etapa | Estado |
|---|---|
| Detectar Free Ride | **Verificado**: `H13MissionSubsystem:GetProgressionMode().TagName` = `Progression.Mode.FreeRide` |
| Por que carros estacionados não são interativos | **Verificado** num carro: tag de ator `LivingWorld`, interações bloqueadas pelo Living World |
| Destravar o carro | **Verificado**: `BlockAllPlayerInteractions(false)` + `bStartEngineOnEntry = true` |
| Entrada do jogador | **Verificado (~19:30)**: o mod dispara a interação nativa do prompt (`Interactable_Enter.PrimaryInteraction:TriggerAndCompleteInteraction(player)`): senta no banco 0, liga o motor, prompt de saída fica BestTarget e a saída nativa funciona. Pose sentada e câmera: só o usuário pode ver (ver teste manual) |
| ~~Montar o jogador com `MountCharacterOnVehicle`~~ | **ERRADO, removido**: no teste do usuário deixou o jogador caído no chão do carro, sem motor e sem conseguir sair |
| Montar NPC no banco | **Verificado**: `UNeroVehicleMountAsyncAction` (só usado em teste) |
| Tirar personagem do banco (jogador e NPC) | **Verificado**: `UNeroVehicleDismountAsyncAction` |
| Sequência de roubo completa com o código do mod | **Verificado (~19:30, abordagem nova)**: NPC sai, prompt fica disponível, entrada nativa disparada, jogador ao volante com motor ligado |
| NPC foge correndo | **NÃO confiável** (agora delega a `_G.MCC_API.fleeFrom` quando existir; ver abaixo): `ForceToPanic` não dá erro, mas o NPC andou ~6 m e parou; num 2º civil não se mexeu |
| Tecla E e Ctrl+F9 pelo teclado | Não testado (a ponte não manda teclas); a função da tecla foi chamada direto |

## Verificado ao vivo

### Free Ride
- `H13MissionSubsystem:GetProgressionMode()` (subsistema obtido por `GetWorldSubsystem`, ver abaixo) devolve uma tabela Lua (struct convertida);
  `.TagName:ToString()` = `"Progression.Mode.FreeRide"`. O mod usa isto (substring `FreeRide`), só leitura.
- Os marcadores que eu tinha suposto (`BP_CustomMIssionScript_FreeRide_fr_01_C`, `BP_Objective_FreeRide_C`,
  `BP_Checkpoint_FreeRide_C`) **existem** no Free Ride, mas são atores do level (World Partition), então
  podem existir também na história. Descartados em favor da tag. Não testei a tag dentro de uma missão.

### Carros perto do jogador
- O probe pontual `FindAllOf("H13Vehicle")` deu só 2–3 veículos carregados: `BP_DufortCamionette_C`
  (`> BP_BaseCar_C > H13Vehicle`) e `BP_WineCart_v1_C` (`> BP_WineCart_C > H13Vehicle`, carroça).
- A van estacionada, parada e dormindo (`GetSleeping()=true`, motor desligado), tinha a tag de ator `LivingWorld`, e também:
  `IsPlayerEnteringBlocked()=true`, `IsPlayerEnteringAllowed()=false`, `IsMiscPlayerInteractionsBlocked()=true`,
  `InteractAvailable=false`, `EnterDisableOverride=false` (bool), `Interactable_Enter.InteractableState=0` (Invalid),
  `InteractionRange=0`, `IndicatorRange=500`. 7 bancos, banco 0 é o do motorista (`bDriverSeat=true`), `seat0` é o mesmo.
  Bate com `notes/traffic.md`: o Living World liga `VehicleDisableInteractions` nos carros dele.
- `BlockAllPlayerInteractions(false)` fez `IsPlayerEnteringBlocked` e `IsMiscPlayerInteractionsBlocked` irem para false
  e `InteractableState` ir de 0 para 2 (OutOfRange, com o jogador a 45 m). Ou seja: o prompt nativo volta.
  No fim do teste restaurei com `BlockAllPlayerInteractions(true)` (relido: bloqueado de novo).
- **Propriedade inexistente devolve `TrivialObject`** (userdata), não nil. Ex.: `EnterDisableOverride` numa
  carroça. Comparar com `true` é seguro; chamar método nele não. O mod lê bools com `type(v)=="boolean"`.
- Propriedade struct lida de um objeto (ex.: `Interactable_Enter.ItemTag`) vem como `UScriptStruct`
  userdata; o retorno de função struct (`K2_GetActorLocation`, `GetProgressionMode`) vem como tabela.

### Montar e desmontar (BlueprintAsyncAction no CDO)
```lua
local cdo = StaticFindObject("/Script/Nero.Default__NeroVehicleMountAsyncAction")
local a = cdo:MountCharacterOnVehicle(ch, seatId, ch, vehicle, playAnim, emptyTag, true, false)
if valid(a) then a:Activate() end
local cdo2 = StaticFindObject("/Script/Nero.Default__NeroVehicleDismountAsyncAction")
local b = cdo2:DismountCharacterFromVehicle(ch, ch, playAnim, true); if valid(b) then b:Activate() end
```
- O 1º argumento (WorldContext) aceita o próprio personagem. `Activate()` é necessário e não duplica.
- `MovementTag` (FGameplayTag): **não montar à mão**. Uso `vehicle.Interactable_Enter.ItemTag`, que é uma
  FGameplayTag do jogo com `TagName = None`.
- **Não usar no jogador.** Com o jogador, `IsPlayerInVehicle`/`IsPlayerDriving` ficam true, mas o teste do
  usuário mostrou o personagem caído no chão do carro, motor desligado (`bStartEngineOnEntry=false` nos carros
  LivingWorld e MafiaTraffic) e a tecla de sair sem efeito (`IsPlayerLeavingBlocked=false`). Ou seja: não
  reproduz a entrada nativa (câmera, input, pose, saída).
- Dismount do jogador com animação: banco livre e jogador a 1,6 m do carro em ~2 s.
- Civil (`BP_CivilianMale_C`, controlador `BP_CivilianController_C > H13CivilianController`) a 20 m, sem
  animação: sentado no banco 0 em menos de 2 s (teleporte). Escala mínima: 1 NPC do próprio mundo, sem spawn.

### Entrada nativa disparada por código (~19:25)
- O prompt de entrada é `BP_BaseCar_C.Interactable_Enter` (`BP_InteractableSceneComponent_C`), interação
  primária `BP_InteractionBase_C` com `InteractionAbilitiesData.TriggerAbilityEvent = Ability.Vehicle.Enter`,
  `ActivateAbilitiesOnInteractionCompleted = true`, `TriggerAbilityClasses` vazio, `InteractHoldType = 1`
  (StandardHold). Ou seja: o prompt completa a interação, e ela manda o evento `Ability.Vehicle.Enter` ao jogador.
  `UH13Interaction:TriggerAndCompleteInteraction(pawn)` faz o mesmo fim de fluxo sem segurar a tecla.
- Pronto para usar quando `Interactable_Enter.InteractableState` é 3 (InRange) ou 4 (BestTarget) e
  `PrimaryInteraction.CurrentInteractState == 2` (Available).
- **Com NPC no banco do motorista** o jogo deixa `InteractableState = 0` e a interação em `0` (Paused),
  mesmo destravado (o BP checa ocupação). Por isso o prompt não aparece em carro com motorista.
- Teste (van LivingWorld destravada, `bStartEngineOnEntry = true`, motor desligado, jogador a 0,6 m, state 3):
  `TriggerAndCompleteInteraction(player)` → em ~3 s `seat0 = BP_Carusu_C`, `IsPlayerInVehicle = true`,
  `IsPlayerDriving = true`, `IsEngineRunning = true`, `Interactable_Exit.InteractableState = 4` (BestTarget).
- Saída: `Interactable_Exit.PrimaryInteraction:TriggerAndCompleteInteraction(player)` → banco livre, jogador a
  1,5 m do carro, prompt de entrada de volta (state 2→4). Logo a entrada nativa permite sair.
- Não verificado (exige olhar a tela): pose sentada e câmera de carro. É o mesmo caminho do E, então o esperado
  é a pose normal, mas o usuário precisa confirmar.

### Roubo com o código do mod, abordagem nova (`_G.CARTHEFT_TEST_MODE=true`, tick manual 1/s, ~19:30)
Van rebloqueada (estado LivingWorld: bloqueada, motor desligado, `bStartEngineOnEntry=false`), civil no banco
do motorista, jogador a 1,6 m:
```
alvo BP_DufortCamionette_C_... a 161 cm, banco 0, motorista BP_CivilianMale_C_...
tick 1: waitDriverExit   seat0=NPC      enter=0
tick 2: waitEntryReady   seat0=livre    "NPC em pânico" (destrava de novo, bStartEngineOnEntry=true)
tick 4: enter=2→3, interação Available -> TriggerAndCompleteInteraction -> waitMounted
tick 7: seat0=BP_Carusu_C
tick 9: "fim: jogador ao volante"  inVeh=true  engine=true  exit=4 (BestTarget)
```
Com o loop real (250 ms) isso dá ~3–5 s do aperto da tecla até o volante. Depois saí pela interação nativa
de saída e restaurei a van (motor desligado, `bStartEngineOnEntry=false`, `BlockAllPlayerInteractions(true)`, relido).

### Fuga do NPC (não resolvido)
- `AH13CivilianController:ForceToPanic(true, true)` roda sem erro. O NPC que saiu do carro foi de 0,8 m a
  7,7 m em ~3 s e parou (velocidade 0). Uma 2ª chamada e um `MoveToLocation` para 30 m longe do jogador
  (retornou 2 = RequestSuccessful, `GetMoveStatus()=3` Moving) não o fizeram andar na hora. Depois de um
  tempo ele foi visto correndo (485 cm/s) e voltou para perto da van: não dá para atribuir a causa.
- Num 2º civil parado a 4 m, `makeNpcFlee` (panic + MoveToLocation) não o moveu em 4 s.
- Blackboard: chave `bShouldRunAway` (de `UH13BlackboardKeys:GetKeyShouldRunAway()`) ficou `false` logo
  após o `ForceToPanic`. Todos os civis têm `IsActorTickEnabled()=false` e `CharacterMovement` sem tick
  (normal deles, o movimento deve ser tocado por outro sistema), então tick não serve de diagnóstico.
- Conclusão: o motorista sai e o roubo funciona, mas ele não foge de forma confiável. Pode estar encolhido em
  pânico no lugar (não consegui ver a animação). Para resolver: estudar as regras de reação
  (`UH13NPCReactionsRuleMapping`, `/Game/Nero/AI/...`), ou a mensagem que o jogo manda aos civis em tiroteio,
  ou tocar uma montage de `Civilians/Panic/` e mover pelo `MotionWarping`.

### Fuga via MafiaCivilianCombat (~19:45)
- `makeNpcFlee` agora chama primeiro `_G.MCC_API.fleeFrom(npc, posição do jogador)` quando existe
  (o MafiaCivilianCombat resolve o congelamento: freeze de significância `H13.CivFreeze.*` + destino fora do
  navmesh; ver `notes/civilian-combat.md`). Se a API não existir ou der erro, cai no fallback próprio
  (ForceToPanic + MoveToLocation). Sem lógica duplicada quando a API está presente.
- **Cada mod do UE4SS roda em um estado Lua próprio**: `_G.MCC_API` só é visível aqui se os dois mods
  compartilharem o estado (na ponte, sim). Instalados como mods separados, o MafiaCarTheft não enxerga a API
  e usa o fallback. Para integrar de verdade é preciso um canal entre estados (ou juntar os mods).
- Teste ao vivo pela ponte (os dois no mesmo estado): `fleeFrom` foi chamado (log "fuga via MCC_API.fleeFrom
  ... -> false"), ou seja, a 1ª perna de fuga não saiu; o civil (a 1 m do jogador) ficou parado por 7 s.
  Não investiguei mais: é o domínio do MafiaCivilianCombat.

## Decisões do mod (pela evidência acima)

- Ativação: modo `auto` só age com `Progression.Mode.FreeRide`. Ctrl+F9 alterna Auto → Sempre → Desligado.
- Tecla E (configurável, `CONFIG.STEAL_KEY`) perto (< 4,5 m) do carro mais próximo:
  - **o mod nunca monta o jogador**; a entrada é sempre a interação nativa do prompt;
  - sem motorista e com o prompt nativo ativo (`InteractableState` 3 ou 4, sem bloqueio): só põe
    `bStartEngineOnEntry = true` e deixa o E do jogo agir;
  - sem motorista e bloqueado: destrava (`BlockAllPlayerInteractions(false)`, `bStartEngineOnEntry = true`),
    espera o prompt ficar disponível (até ~4 s) e dispara a interação nativa (`CONFIG.AUTO_TRIGGER_NATIVE_ENTRY`;
    com `false` só libera e o jogador aperta E de novo);
  - com motorista: só abaixo de 350 cm/s; freia (`StopFollowingSplinePath`, `SetBrake`, `SetHandbrake`),
    dismount do NPC com animação (fallback `ExitSeatAndTeleportOut` após ~3,5 s), panic + MoveToLocation,
    destrava de novo, espera o prompt e dispara a entrada nativa; confirma com `IsPlayerInVehicle()` (~6 s).
- Teclas despachadas por `_G.CARTHEFT.onStealKey()` / `_G.CARTHEFT.cycleMode()` (mudança do coordenador):
  recarregar com `dofile` troca a implementação sem registrar teclas de novo.
- Todo UObject passa por `isValid()` antes de uso; nenhum struct complexo montado à mão (só FVector).
- **Nenhum `FindAllOf`/`FindFirstOf` no mod** (crash de 18:46 dentro do `FindAllOf` em callback Lua).
  Substituições, verificadas ao vivo às ~19:10 (só leitura, mod carregado em modo de teste):
  - Subsistema de missão: `StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary"):GetWorldSubsystem(player,
    StaticFindObject("/Script/H13MissionSystem.H13MissionSubsystem"))`, cacheado e revalidado com `isValid()`
    (pego de novo só quando inválido, ex.: troca de mapa). Devolveu `H13MissionSubsystem_...` e o modo
    `Progression.Mode.FreeRide`, também na 2ª chamada (cache).
  - Carros: `UEHelpers.GetGameplayStatics():GetAllActorsOfClass(world, StaticFindObject("/Script/H13Vehicles.H13Vehicle"), out)`.
    O `out` (tabela Lua vazia) volta preenchido com `RemoteUnrealParam`; o ator sai com `out[i]:get()`.
    Deu 2 atores (`BP_DufortCamionette_C`, `BP_WineCart_v1_C`), e `findNearestVehicle` do mod achou a carroça a 26 m.
    Não usei `SphereOverlapActors`: pede um `TArray<EObjectTypeQuery>` montado à mão e só há poucos veículos
    carregados (2–3; até ~14 com o MafiaTraffic), então filtrar por distância em Lua é barato.
  - Só roda no aperto da tecla (e a checagem de modo tem cache de 3 s); nada por frame.
  - A sequência de roubo foi verificada antes desta troca (com `FindAllOf`); a troca só mudou a busca do carro
    e do subsistema, que foram revalidadas isoladamente. `probe_vehicles.lua`/`steal_test.lua` ainda usam
    `FindAllOf`, mas são comandos pontuais de investigação.
- Independe do MafiaTraffic: funciona em qualquer `AH13Vehicle` com NPC no banco `bDriverSeat`.
  Os carros do tráfego são reconhecíveis pela tag `MafiaTraffic` e os motoristas por `MafiaTrafficDriver` (não usado).

## Correções da revisão de código (26/11, ~19:20, canal b)

- **Item 2, tráfego no mesmo carro**: no início do job, antes de `stopVehicle`, o roubo chama
  `_G.MafiaTraffic.ReleaseVehicle(vehicle)`, resolvida na hora com `rawget(_G, "MafiaTraffic")` (no
  MafiaFreeRide o tráfego carrega depois do roubo). Do outro lado, o tráfego libera qualquer carro cujo
  endereço seja o de `_G.CARTHEFT_job.vehicle`.
- **Item 3, objetos entre ticks**: o job guarda `worldAddr`, `playerAddr`, `vehicleName` e `npcName`. A cada
  tick (`revalidateJob`) o mundo e o jogador são comparados por endereço, o carro precisa estar no conjunto
  de endereços de `GetAllActorsOfClass(H13Vehicle)` com o mesmo nome, e o NPC no de `Character` (senão vira
  nil). Banco e componente de bancos são relidos do carro. Se algo falhar, o job termina sem tocar em nada.
  O subsistema de missão é guardado junto do endereço do mundo; se o mundo mudou, o cache é descartado sem
  ser tocado e pedido de novo ao `GetWorldSubsystem`.
- **Item 7**: `fleeFrom` que devolve `false` cai na fuga própria (`if not ok or res == false then return nil end`).
- **Item 8, recarga**: ao carregar, o loop do job anterior é cancelado (`CancelDelayedAction(job.loop)`)
  antes de `_G.CARTHEFT_job = nil`; `startJob` cancela o de um job anterior; o callback do loop se cancela
  se `_G.CARTHEFT_job ~= job`. Pela doc do UE4SS (`Docs/lua-api/global-functions/delayedactions.md`),
  `LoopInGameThreadWithDelay` devolve um handle inteiro e só para com `CancelDelayedAction(handle)`.
- **Item 10, E sem sequestro**: `findNearestVehicle(player, true)` só aceita carros com a câmera mirando:
  cosseno no plano horizontal entre a direção da câmera (`PlayerCameraManager:GetCameraRotation().Yaw`) e o
  vetor câmera->carro ≥ `CONFIG.LOOK_AT_MIN_COS` (0,7, ~45°). Se o jogador já está num carro ao alcance,
  não faz nada (o E é a saída do jogo).
- **Item 11, freios**: quando o jogador assume (`IsPlayerInVehicle`), `SetBrake(0)` e `SetHandbrake(0)`. Com
  `AUTO_TRIGGER_NATIVE_ENTRY = false`, solta os freios ao liberar o carro.
- **Item 4, teclas**: roubo Ctrl+F9 (modo) e E; tráfego Shift+F9 e Shift+F11; combate a civis Ctrl+F11.
  Nenhuma combinação contém outra. Sem mudança de código: já estavam assim.

**Verificado ao vivo**: só leitura antes de o usuário fechar o jogo: as classes `H13Vehicle` e
`Character` devolvem atores por `GetAllActorsOfClass`, e `world:GetAddress()` devolve um número.
**Sem verificação ao vivo** (o jogo foi fechado antes): o roubo de um carro de tráfego do começo ao fim
com o código novo, o `ReleaseVehicle`, a checagem de mira, a revalidação do job, o cancelamento do loop
na recarga e, no item 11, que o carro anda depois de um input. Para o item 11 não achei como dar
acelerador sem mandar tecla: o `AH13Vehicle` tem `SetBrake`, `SetHandbrake`, `SetSteering`, `SetClutch` e
`SetPower`, mas nenhum `SetThrottle`. O teste fica para a integração, com o usuário acelerando.
Sintaxe conferida com luaparser, e nenhum nome livre fora da API do UE4SS.

## Rodada 26/11 ~19:40: política de missões, evento car_stolen, recarga

Teste do usuário antes desta rodada: roubo de carro estacionado funcionou ("jogador ao volante de BP_BoltModel1_C").

### Política de missões (CONFIG)
- `MISSIONS_ENABLED = true` (interruptor). Modo `auto` agora age no Free Ride e, com o interruptor, em missão.
- **Contexto de missão** = fora do Free Ride (`GetProgressionMode` sem `FreeRide`) **ou** job/atividade de Free
  Ride ativo (`UH13MissionSubsystem:IsActiveJobActivity()`, só leitura).
- **Carros permitidos** (`vehicleIneligibleReason`):
  - qualquer tag de ator contendo `mission, quest, objective, story, cine, scripted, job, activity, chase, plot,
    checkpoint, nocarjack, player` (`CONFIG.MISSION_TAG_SUBSTRINGS`) => nunca;
  - em missão: só com tag `LivingWorld` ou `MafiaTraffic` (`CONFIG.WORLD_VEHICLE_TAGS`);
  - Free Ride sem job: também carros **sem nenhuma tag** (`FREE_RIDE_ALLOW_UNTAGGED`; o BoltModel1 que o usuário
    roubou não tinha tag); carro com outras tags desconhecidas => não age;
  - ~~carro com `H13Objective.AttachmentData` válido~~: **descartado ao vivo (19:55)**: é `BPDA_ObjectiveAttachment_Vehicles`
    em todo carro (LivingWorld, MafiaTraffic, sem tag), é só a configuração do marcador, não indica missão.
- **Nunca agir** (`unsafeContextReason`): `PlayerController.bCinematicMode`, `IsMoveInputIgnored()`,
  `IsLookInputIgnored()`, cinemática tocando (`UH13CinematicSubsystem.PrimaryLevelSequenceActor.SequencePlayer:IsPlaying()`,
  subsistema por `GetGameInstanceSubsystem`), `UH13MissionSubsystem:GetIsTeleporting()`.
- A checagem roda antes de tocar no carro (inclusive antes do `bStartEngineOnEntry` do caso "o jogo cuida").
- Como distinguir carro de missão, pelo que existe: o SDK não tem função "ator é de missão"
  (`UH13MissionSubsystem` só tem estados de conteúdo por tag). Os sinais usáveis são as tags de ator (o Living
  World marca os dele com `LivingWorld`, o tráfego com `MafiaTraffic`), o marcador de objetivo e o contexto.
  Por isso em missão é lista branca: carro de spawner de missão não tem a tag `LivingWorld`, então fica de fora.
  **Verificado ao vivo (19:54–19:55, canal z, estado real)**: no Free Ride `inMissionContext()=false`,
  `isJobActive()=false`, `unsafeContextReason()=nil`; carros vistos: van `LivingWorld`, 6 carros `MafiaTraffic`
  com motorista, um `BP_Dufort30_C` sem tag, carroça `HasReins` (recusada: tag desconhecida). Todos os carros
  `LivingWorld`/`MafiaTraffic` passam no filtro nos dois contextos.
  **Não verificado**: quais tags os carros de missão e de job usam de fato (não houve missão nesta sessão);
  a lista branca em missão é a proteção.

### Evento `car_stolen`
- Quando o jogador assume o carro pelo mod (com ou sem motorista), `finishWithPlayerDriving` emite
  `_G.MFR.emit("car_stolen", {vehicle, driver|nil, location})` (barramento resolvido com `rawget` na hora).
  `driver` é o NPC tirado do banco, se ainda válido. Os ouvintes devem revalidar os UObjects.

### Recarga no meio do roubo
- Antes de destravar, o estado original do carro (`IsPlayerEnteringBlocked`, `bStartEngineOnEntry`) vai para o job
  e para `%TEMP%\MafiaCarTheft_pending.txt` (fora de `Scripts/`, para não disparar a recarga automática).
- Fim sem o jogador ao volante (motorista não saiu, prompt não ficou disponível, entrada falhou, timeout): o carro
  é restaurado (`BlockAllPlayerInteractions(true)` se estava bloqueado, `bStartEngineOnEntry` original). Fim com
  o jogador ao volante: fica destravado (o carro é dele). Fim com objetos inválidos: não toca em nada.
- No carregamento, se o arquivo existe (o estado Lua anterior morreu no meio de um roubo), um loop de 2 s espera o
  jogador e pelo menos 8 s, acha o carro pelo nome em `GetAllActorsOfClass`, restaura se o jogador não estiver
  nele e apaga o arquivo; desiste em ~2 min. O handle fica em `_G.CARTHEFT_restoreLoop` e é cancelado na recarga.
- **Não verificado ao vivo.** Limitação: o arquivo guarda um carro só (um job por vez).

### Teste do roubo do tráfego
- Script pronto: `tests/traffic_steal_test.lua` (canal z, estado real): `find`, `bring` (leva o carro de tráfego
  com motorista mais próximo para 4,5 m à frente da câmera), `steal` (ouvinte temporário de `car_stolen` + `onStealKey`
  com o loop real), `status`, `cleanup`.
- 19:45–19:49 a ponte não respondeu (o jogo travou às 19:37 na recarga automática, que o coordenador desligou).
- 19:55 (relançado): o 1º `bring` sem `ReleaseVehicle` teleportou um carro do tráfego e o MafiaTraffic o removeu
  (carro em 0,0,0, `IsTrafficVehicle=false`). O `bring` agora chama `releaseFromTraffic` antes. O 2º `bring` manteve
  carro e motorista (`BP_Dufort30_C_2147469610`, motorista `BP_CivilianMale_C`, motor ligado), mas ficou a 13 m.
- **19:56:05 crash** (não sei de qual mod): `EXCEPTION_ACCESS_VIOLATION` em `UObject::GetOutermost` dentro de
  `StaticFindObject` → `FindObject` → `ObjectSearcherSlowInternal` → `ForEachUObject`, chamado de um loop/timer
  Lua (`process_delayed_actions`). Ou seja, **`StaticFindObject` também pode varrer todos os objetos** (como o
  `FindAllOf`) e ler um objeto meio destruído; havia um carro sendo destruído pelo tráfego logo antes.
  Correção no mod: `findStatic` faz cache permanente por caminho (`_G.CARTHEFT_staticCache`; classes e CDOs
  `/Script` vivem o processo inteiro), e todo `StaticFindObject` do mod passa por ele. O código repetido (tecla,
  tick do job) não chama mais `StaticFindObject` depois da 1ª vez. O script de teste usa `CT.getAllVehicles()`.
- **20:02, roubo do tráfego de ponta a ponta: VERIFICADO** (estado real, canal z, loop real de 250 ms, sem modo
  de teste). Carro `BP_Dufort30_C_2147474901` (tag `MafiaTraffic`, motorista `BP_CivilianMale_C_2147474770`) levado
  por `bring` para 3,5 m à frente da câmera (o 1º `K2_TeleportTo` falhou por colisão; `Z + 150` funcionou), parado,
  `isLookingAt=true`. `onStealKey()`:
  ```
  20:02:23.57 alvo BP_Dufort30_C_... a 352 cm, banco 0, motorista BP_CivilianMale_C_...
  20:02:23.57 carro solto do MafiaTraffic
  20:02:26.76 MCC_API.fleeFrom devolveu false; usando fuga própria   -> NPC em pânico
  20:02:27.37 fim: jogador ao volante de BP_Dufort30_C_...
  ```
  ~3,8 s da chamada ao volante. Depois: `IsPlayerInVehicle=true`, `IsPlayerDriving=true`, motor ligado, banco 0 =
  `BP_Carusu_C`, freio de mão 0, arquivo de pendência apagado. **Evento recebido** pelo ouvinte de teste:
  `car_stolen vehicle=BP_Dufort30_C_2147474901 driver=BP_CivilianMale_C_2147474770 loc=-3798,-55779`.
- Pendências vistas no teste: o motorista **não fugiu** (a 1 m, parado): `MCC_API.fleeFrom` devolveu `false` e o
  fallback (ForceToPanic + MoveToLocation) também não o moveu. É o domínio do MafiaCivilianCombat. E
  `MafiaTraffic.IsTrafficVehicle(carro)` continua `true` depois do roubo (a tag fica); o `ReleaseVehicle` foi aceito
  (log "carro solto do MafiaTraffic"). Semântica do tráfego, fora do meu escopo.
- Limpeza: saí do carro pela saída nativa (jogador a pé), ouvinte de teste removido (0 ouvintes de `car_stolen`),
  `_G.CT_*` apagadas. O carro roubado ficou estacionado no mundo, solto do tráfego.
- Não verificado ao vivo: restauração do carro ao abortar e após recarga (exige posicionar o jogador perto de um
  carro bloqueado e provocar a falha), e as salvaguardas de cinemática/input/missão em uma missão real.

## Rodada 26/11 ~21:00: motorista morto

Contexto: o MafiaCivilianCombat deixa o motorista morto sentado (pose de morte, IA pausada) e expõe
`MCC_API.isDeadInVehicle(civ)`. O dismount nativo não tira o corpo; `ExitSeatAndTeleportOut` tira e o combate liga o
ragdoll. O coordenador pôs no `onStealKey`: se `isDeadInVehicle(npc)`, `forceExitCharacter` direto.

Mudanças:
- `job.deadDriver`: com motorista morto não há fuga nem pânico (antes o mod chamava `fleeFrom`/`ForceToPanic` no corpo).
- "Nudge": no meio da espera pelo prompt, uma vez, `CheckSeatOccupancy()`, `UpdateInteractions()` e
  `EnableEnterInteraction()` do BP_BaseCar_C (pcall; somem em carros sem essas funções).
- Plano B: se o prompt não fica disponível e o motorista já foi tirado, o job termina como `released`: carro destravado,
  `bStartEngineOnEntry=true`, para o E nativo quando o jogador chegar à porta do motorista. O mod nunca monta o
  jogador à força (nada de pose errada ou jogador preso). Sem motorista tirado, restaura como antes.

Verificado ao vivo (canal z, ~20:59–21:02):
- `killCivilian` no motorista de um carro do tráfego (BP_EckhartSolitaire): `isDeadInVehicle=true`, corpo no banco.
- `ExitSeatAndTeleportOut` no corpo: banco livre; `Interactable_Enter` **continua válido**: estado 2 (longe) e depois
  4 (BestTarget, jogador a 1 m da porta do motorista), `PrimaryInteraction` válido e Available (2). Carro vivo depois de
  30 s. Logo, o "estado 0 + PrimaryInteraction TrivialObject" do teste do coordenador é o que se lê de um carro sendo
  destruído: os problemas 2 e 3 são o mesmo (o carro morreu). Suspeita: no `civilian_killed` o MafiaTraffic chama
  `stopAndAbandon` → `releaseCar` → `detachAndDestroySpawner(car.vehSpawner, car.vehicle)`; se o
  `RemoveSpawnedActorInstance` falha, destruir o spawner leva o carro. Não reproduzido; repassado.
- Corpo fora: `GetAttachParentActor` inválido, `isDeadInVehicle=false`. `IsSimulatingPhysics` leu false (ragdoll é
  do MafiaCivilianCombat; não confirmei visualmente).
- Num roubo de motorista vivo (BP_CelesteMark2, o mod mirou esse carro, mais perto da câmera): `fleeFrom -> true`
  (o combate corrigiu a fuga), prompt indisponível até o nudge, depois Available, entrada disparada, mas o job terminou
  em "jogador não entrou a tempo": o usuário estava andando (jogador a 28 m do carro). Carro restaurado.
- Tentativas anteriores (antes da trava e do canal exclusivo) não fecharam. Motivos: (1) parte dos testes rodou
  com o jogo pausado (o jogo pausava sem foco; o coordenador corrigiu com o `keepalive`); teleportar carro com corpo
  preso nesse estado deixou o corpo preso ao carro a 9 m dele, com o banco vazio (soltei com `K2_DetachFromActor`);
  (2) o jogador foi movido para outro lugar durante o teste (não por mim) e o carro de teste caiu do mapa
  (Z −100 000; destruído na limpeza); (3) o canal z estava sendo usado por outro agente ao mesmo tempo.
  Um `onStealKey` recusou corretamente um carro a 11 m/s ("carro rápido demais").
- Lição para testes: confira `GameplayStatics:IsGamePaused(world)` antes; não teleporte carro com corpo preso.

### Verificado ao vivo: roubo com motorista morto de ponta a ponta (21:17, canal y, trava do jogador)
Roteiro do coordenador, `IsGamePaused=false` conferido antes de cada passo:
1. Carro do tráfego `BP_CelesteMark2_C_2147339446` (motorista `BP_CivilianMale_C_2147339368`) a 24 m:
   `MafiaTraffic.ReleaseVehicle` → true, `stopVehicle` (velocidade 0).
2. Jogador teleportado para 60 cm fora do `InteractionVolumeEnterDriver` (porta do motorista), câmera girada para o
   carro: dist 1,9 m, `isLookingAt=true`.
3. `MCC_API.killCivilian` no motorista: `isDeadInVehicle=true`, corpo no banco.
4. `onStealKey()` (loop real):
   ```
   21:17:51.147 alvo BP_CelesteMark2_C_... a 241 cm, banco 0, motorista BP_CivilianMale_C_...
   21:17:51.149 carro solto do MafiaTraffic
   21:17:51.149 motorista morto: tirando o corpo com ExitSeatAndTeleportOut
   21:17:52.424 fim: jogador ao volante de BP_CelesteMark2_C_...
   ```
   ~1,3 s. Sem fuga nem pânico do corpo (nenhuma linha de `fleeFrom`/"pânico"). Depois: banco 0 = `BP_Carusu_C`,
   `IsPlayerInVehicle=true`, motor ligado, evento `car_stolen vehicle=BP_CelesteMark2_C_... driver=BP_CivilianMale_C_...`.
   Corpo fora do carro, solto (`GetAttachParentActor` inválido), **ragdoll ligado** (`IsSimulatingPhysics(pelvis)=true`,
   colisão 3), a 1,9 m do jogador.
5. Limpeza: saída nativa (jogador a pé), ouvinte de teste removido, trava apagada.
- Primeira tentativa (21:15) invalidada por outro agente: o teste de dano de veículos explodiu um carro ao lado, o
  carro de teste pegou fogo e explodiu, motorista e jogador morreram (log do MafiaVehicleDamage/MafiaPolice). Não foi
  o roubo.

## Limpeza feita
- Van restaurada ao estado LivingWorld (bloqueada, motor desligado, `bStartEngineOnEntry=false`), banco 0 livre,
  jogador a pé. O NPC de teste é um civil do próprio mundo (não spawnado), ficou a pé. `_G.CT_*`, `_G.CARTHEFT_job`,
  `_G.CARTHEFT_TEST_MODE` apagadas; `_G.CARTHEFT_mode = 'off'` mantido como o coordenador deixou. `_G.CARTHEFT`
  agora aponta para a implementação nova (carregada por `dofile`); nenhum loop ou hook meu ficou ativo.

## Suposições (não verificadas)
- Que todos os carros "não interativos" do Free Ride são do Living World e destravam igual. Só vi um.
- Que a tag de progressão não contém `FreeRide` durante missões da história.
- Comportamento com carro em movimento rápido e com passageiros. Carros de missão: só a lista branca de tags (sem missão real testada).
- Que a tecla E dispara o RegisterKeyBind sem atrapalhar a interação nativa (o UE4SS não consome a tecla).

## Lições de crash (para todos)
- 17:19: `cls(p)` com o jogador inválido ainda carregando (meu comando). Corrigido no bridge.
- 18:30: não foi deste canal (tag container montado à mão em outro canal). Meu mod passava
  `{TagName=FName("None")}` como FGameplayTag; troquei pela FGameplayTag lida do jogo.

## Teste manual do usuário
1. Free Ride, a pé. Opcional: Ctrl+F9 e veja `[MafiaCarTheft] modo: ...` no console do UE4SS.
2. Carro estacionado sem prompt (ex.: van do Living World): encoste na porta do motorista e aperte E.
   Esperado: em até ~1 s o jogador entra com a animação normal, **sentado** ao volante, câmera de carro, motor
   ligado, dá para dirigir. Depois aperte a tecla de sair: deve sair normalmente.
3. Carro com motorista parado (tráfego do MafiaTraffic, parado ou devagar): encoste e aperte E. Esperado:
   o motorista sai com animação e o jogador entra pela entrada normal em 3–5 s, sentado, motor ligado, e
   consegue sair. Ver se o motorista foge ou fica parado.
   Se o personagem ficar caído/sem sair, aperte Ctrl+F9 até "off" e avise: indica que a interação disparada
   por código difere do E (nesse caso, `CONFIG.AUTO_TRIGGER_NATIVE_ENTRY = false` faz o mod só liberar o carro
   e o jogador aperta E de novo).
4. Carro com prompt nativo: E funciona como sempre, sem entrar duas vezes.
5. Numa missão: E perto de carros não deve fazer nada além do normal.
6. De costas para um carro (câmera para o outro lado), a menos de 4,5 m: E não deve fazer nada.
7. Roubar um carro do tráfego (MafiaFreeRide): ao assumir, acelerar. O carro deve andar (freios soltos), e
   o tráfego não deve religar a rota nem destruir o carro durante o roubo.

## Assalto pelo E, com arma apontada automaticamente (implementado 2026-11-26 ~23:15, NÃO verificado ao vivo)

Pedido do usuário: como não existe animação de puxar o motorista, apertar **E** num carro com gente
deve iniciar o assalto: o jogador saca a arma e aponta para o motorista, e ele sai do carro com a
animação nativa (tipo uma animação de roubo de carro). Não é para o jogador ter de mirar antes.

- No E com motorista (`tryStartTheft`, `aimMode=false`), o mod chama
  `_G.MCC_API.drawWeaponAndAim(player, motorista)` (quando o combate a civis está carregado) para
  sacar/armar; em seguida freia o carro, tira o motorista com o dismount nativo (animação de saída)
  e o põe em pânico/fuga via `MCC_API.fleeFrom`. Depois o carro fica livre/entra pela entrada
  nativa, como antes. `CONFIG.DRAW_WEAPON_ON_THEFT` (padrão ligado) controla isso.
- O modo "apontar a arma sozinho tira o motorista" continua existindo, mas **desligado por padrão**
  (`CONFIG.AIM_STEAL` + opção no F12), para mirar num motorista para atirar não virar roubo.
- Quando ligado, ele usa 15 m, cone de ~32°, cooldown 5 s, e espera o carro frear antes da saída
  nativa (`waitStop`), para a animação completar.

- `CONFIG.AIM_STEAL` (padrão ligado; opção "Arma apontada tira o motorista" no F12),
  `AIM_MAX_DISTANCE_CM = 1500` (15 m), `AIM_LOOK_MIN_COS = 0.85` (~32°), `AIM_COOLDOWN_S = 5`
  por carro, loop de 500 ms (só varre veículos quando o pawn está com arma apontada).
- Detecção: tags `Character.Aiming` + `Character.WeaponUnholstered` no pawn (mesma leitura do
  MafiaCivilianCombat), câmera mirando o carro e banco do motorista com NPC sentado.
- Ação: o mesmo job do E (`tryStartTheft(player, vehicle, d, aimMode=true)`): solta do tráfego,
  freia, dismount nativo (animação de saída) e pânico/fuga via `MCC_API.fleeFrom`. Com `aimMode`,
  quando o banco esvazia o job termina como `released` e **não** dispara a entrada nativa: o carro
  fica livre e o jogador entra com E quando quiser (ou continua apontando/atirando).
- O E continua igual (4,5 m, câmera mirando); a arma apontada é o novo caminho para carro com gente.
- Não usa animação externa: a saída é a nativa do jogo (`UNeroVehicleDismountAsyncAction`); o
  fallback `ExitSeatAndTeleportOut` só depois de 3,5 s, como antes.
- **Verificado ao vivo em 26/11 23:24 (canal z, jogador teleportado com a trava para 4,42 m de um
  `BP_DufortCamionette_C` do tráfego):** o E (`CARTHEFT.onStealKey`) soltou o carro do tráfego,
  parou, o motorista saiu pelo dismount nativo **sem o log de fallback forçado**, fugiu via
  `MCC_API.fleeFrom` (true) e o jogador entrou pela entrada nativa, terminando ao volante. Ou seja,
  o fluxo de assalto pelo E funciona; falta só a tecla física. Jogador devolvido ao início do Free
  Ride (-3989,-55530,15910) e trava apagada.
- Limitação: a tecla E física não foi apertada (a ponte não manda teclas); o teste chamou a mesma
  função do keybind. Em pausa, cinemática, menu aberto ou missão barrada pelas salvaguardas, não age.

## Para algo mais cinematográfico
Não existe animação de puxar o motorista (`animations.md`). Seria preciso: começo de
`AM_hero_nw_calm_car_enter` no jogador (abrir a porta), `AM_hero_nw_alert_car_exit_driver` no NPC,
um trecho de `AM_*_cqc_Synced_GrabAttack` sincronizado por motion warping (`MotionWarpingComponent` em
`ANeroCivilianCharacter`), e fuga com montages de `Civilians/Panic/`. Exige controlar montages e timing ao vivo.

## Assalto com beat da arma, deadline relativa, exitSettle e liberar/E (27/11/2026 — estático, não testado ao vivo)

### Máquina de estados do job (um por vez)
```
E num carro com motorista vivo + DRAW_WEAPON_ON_THEFT:
  waitAim (novo)
    (a) drawWeaponAndAim recusou, OU
    (b) >= AIM_MIN_BEAT_TICKS (1) e pawn com Character.WeaponUnholstered + Character.Aiming, OU
    (c) >= AIM_READY_TIMEOUT_TICKS (6 = 1,5 s), OU
    (d) o banco do motorista esvaziou
      -> stopVehicle + dismount nativo (fallback ExitSeatAndTeleportOut)
  waitDriverExit (deadline = job.exitDeadline, relativa ao dismount: 14 ticks; 24 no aimMode)
    -> banco vazio: makeNpcFlee + unlockVehicle -> exitSettle
  exitSettle (novo: 2 ticks = 500 ms; estende até +6 ticks enquanto o NPC estiver a <150 cm
              da porta/assento do motorista)
    -> aimMode: released (sem auto-entrada)
    -> aimAssault (motorista veio do E): released com "Carro livre — E para entrar" (MafiaUI)
    -> carro sem motorista (auto-entrada permitida): waitEntryReady
  waitEntryReady
    -> prompt pronto + AUTO_TRIGGER_NATIVE_ENTRY + dentro da zona da porta: triggerNativeEntry
    -> fora da zona/sem auto-entrada: released (carro destravado; E nativo na porta)
  waitMounted -> stolen
```
- Carro sem motorista e com prompt nativo disponível continua sem job (`gameHandlesEntry`): o jogo
  cuida da entrada.
- `isDeadInVehicle` é verificado **antes** de sacar a arma: motorista morto não tem beat nem fuga;
  o corpo sai por `ExitSeatAndTeleportOut` e o job segue para `exitSettle`.

### CONFIG novo
- `AUTO_ENTER_AFTER_ASSAULT=false` — após assalto (motorista vivo tirado pelo E) não dispara a
  entrada nativa; o carro é liberado e o jogador aperta E na porta.
- `AUTO_TRIGGER_REQUIRE_DOOR_ZONE=true` — auto-entrada de carro sem motorista só se
  `PlayerInInteractZone` (BP_BaseCar_C) for true; sem a propriedade, distância até
  `InteractionVolumeEnterDriver` <= `AUTO_TRIGGER_MAX_DOOR_DISTANCE_CM` (120).
- `AIM_MIN_BEAT_TICKS=1`, `AIM_READY_TIMEOUT_TICKS=6`, `DRIVER_EXIT_SETTLE_TICKS=2`.
- `FLEE_MOVE_AWAY_CM` removido.

### Outros ajustes
- **Deadline absoluta corrigida**: `job.exitDeadline = job.ticks + timeout` no momento do
  dismount (14 ticks normal, 24 no aimMode). Antes o timeout era comparado com `job.ticks` desde o
  início e o `waitStop` (até 6 s) já o estourava antes de o motorista sair.
- **Sem entrada automática após assalto**: `job.aimAssault = not aimMode` quando há motorista;
  `waitEntryReady` também recusa auto-entrada nesse caso (se `AUTO_ENTER_AFTER_ASSAULT=true`, volta
  ao fluxo antigo com a checagem da zona da porta).
- **Fuga sem MoveTo reto**: `makeNpcFlee` usa `MCC_API.fleeFrom` quando existe; se devolver false,
  apenas `ForceToPanic` nativo. O `MoveToLocation` de 3000 cm com `bAllowPartialPath=true` foi
  removido (mesma "esteira" do MafiaCivilianCombat).
- **AIM_STEAL**: lido de `config.ini` (`aim_steal`) no carregamento; o loop de 500 ms agora fica
  **sempre ativo** e `aimTick` checa a flag, então ligar no F12 funciona na hora. O menu persiste
  via `MFR.setModuleOption`.
- **Feedback nativo**: `rawget(_G,"MafiaUI")` → `Toast` nas recusas comuns (carro rápido,
  protegido, input bloqueado, prompt indisponível), com cooldown por tipo (5–8 s) e log mantido.
  Nada de API inventada: só `MafiaUI.Toast(text, seconds, kind)`.
- O jogador nunca tem input bloqueado: o beat não mexe em input e o timeout de 1,5 s garante que
  uma ability que não ativou não trava o roubo.

### Verificar ao vivo (por item)
1. **Assalto pelo E** num carro com motorista: ao apertar E, a arma deve sair e apontar; o carro só
   para e o motorista só sai depois do beat (ou 1,5 s). O jogador continua andando/mirando durante
   o beat (input livre).
2. Ao fim do assalto: o job deve terminar como `released` com "Carro livre — E para entrar" no
   toast; **nenhuma** entrada automática; andar até a porta e apertar E deve entrar normalmente
   (entrada nativa). Testar também com o motorista morto (sem beat, sem fuga, carro liberado).
3. **Carro sem motorista bloqueado**: E na porta → entrada automática só se `PlayerInInteractZone`
   estiver true; de longe, o carro deve ser liberado com aviso e o E na porta entra.
4. **Deadline**: roubar um carro em movimento pelo modo arma apontada (se ligado no F12): o
   `waitStop` pode levar vários segundos; a saída forçada deve acontecer 3,5 s depois do dismount,
   não 3,5 s depois do início.
5. **exitSettle**: observar ~0,5 s entre o banco esvaziar e a liberação; se o NPC estiver parado na
   porta, esperar até +1,5 s (teto 2 s).
6. **Fuga**: com MCC carregado, o motorista foge pelo navmesh (log "fuga via MCC_API.fleeFrom");
   sem MCC, apenas pânico nativo, sem corrida reta de 30 m.
7. **F12 "Arma apontada tira o motorista"**: ligar/desligar deve valer na hora (sem recarregar) e
   persistir no config.ini; mirar num motorista com a opção ligada inicia o job `aimMode`.
8. **MafiaUI ausente**: o roubo continua e as recusas só aparecem no log (pcall).

## Carro estacionado travado (bug 2026-11-28)

Relato: carro de cenário parado (DufortCamionette, sem motorista) não deixava entrar; o log só
mostrava `carro sem motorista: o jogo cuida da entrada/saída (nenhum job)`. Carros LivingWorld
estacionados nascem com `IsPlayerEnteringBlocked()`/`IsMiscPlayerInteractionsBlocked()` = true,
então o E nativo não faz nada. A oficina (G) não era a causa: ela abre em qualquer carro a 6 m.

Correção (não verificada ao vivo): no ramo de carro vazio, se um dos dois bloqueios estiver
ligado e `CONFIG.UNLOCK_PARKED_CARS`, aplica as mesmas salvaguardas do roubo
(`unsafeContextReason`, `vehicleIneligibleReason` com contexto de missão) e chama
`unlockVehicle` (verificado ao vivo em carro LivingWorld: entBlocked -> false). O jogador aperta
E de novo para a entrada nativa. Log: `carro estacionado destrancado: <nome> (...)`.
