# Aliados recrutáveis — a gangue (MafiaAllies)

Status: **implementado em 2026-11-27, sem teste ao vivo** (o jogo foi mantido fechado por
instrução; nada de bridge, nada de lançamento). Fonte com **PARSE OK** (`luaparser`, 3.374
linhas) e bundle `allies.lua` também com PARSE OK (3.375 linhas). O build do MafiaFreeRide
passou a gerar **17 módulos**. O teste ao vivo é o próximo passo — roteiro no fim.

## Arquivos

- `mods/lua/MafiaAllies/Scripts/main.lua` — módulo completo (id F12 `allies`).
- `mods/lua/MafiaAllies/enabled.txt` — vazio (permite ligar o mod avulso no UE4SS).
- `scripts/build-freeride.ps1` — `'allies' = 'MafiaAllies'`, logo depois de `'ai'`.
- `mods/lua/MafiaFreeRide/Scripts/main.lua` — `"allies"` no `MODULES`, logo depois de `"ai"`
  e antes de `menu` (o registro no F12 precisa acontecer antes do menu carregar).
- `notes/allies.md` — este arquivo.

Não edite `mods/lua/MafiaFreeRide/Scripts/allies.lua`: é cópia gerada pelo build.

## O que o módulo faz

### Identidade e config

- Módulo `allies`, nome F12 **"Aliados (gangue)"**. Começa **ligado**, só no **Free Ride**
  (`ActiveInMissions = false` por padrão).
- Opções do F12 (seção `allies` do `config.ini`):
  - `enabled` — o próprio liga/desliga do módulo;
  - `missions` — "Em missões" (bool);
  - `stance` — "Postura": `defensiva` (padrão) / `agressiva`;
  - `auto_defend` — "Defender o jogador" (bool);
  - `native_defend` — "Defesa dos NPCs nativos" (bool);
  - `vehicle` — "Entrar no carro do jogador" (bool);
  - `catch_up` — "Alcançar o jogador (teleporte)" (bool);
  - `world_recruit` — "Recrutar NPCs do mundo" (bool);
  - `hud` — "Indicador da gangue (HUD)" (bool, padrão ligado);
  - `force_faction` — "Forçar facção dos aliados nativos" (bool);
  - `logs` — "Logs de depuração" (bool).
- Trocar a postura mostra o aviso `Gangue: defensiva` / `Gangue: agressiva`.
- Os valores iniciais são lidos com `MFR.getSetting("allies", chave, padrão)`; sem
  `_G.MFR` (módulo avulso) um barramento local mínimo com `on`/`emit` é criado (mesmo
  contrato do MafiaPolice, `main.lua:2980-2993`).

### Teclas R, H e X

Três teclas, registradas uma vez por estado Lua e despachadas por
`_G.MAFIAALLIES_DISPATCH` (recarregar o módulo troca a implementação, não duplica o bind).
Ignoram com menu F12 aberto, jogo pausado, input bloqueado/cinemática, jogador morto, módulo
desligado ou modo inativo (missão com "Em missões" desligado).

- **R — recrutar** (só quem está perto; nunca chama nem dispensa):
  1. Membro **criado pelo módulo** ainda não recrutado a <= **4,5 m**: entra na gangue.
     Toast `Nome entrou na gangue (n/3)`.
  2. **NPC do mundo** Torrisi/MafiosiGuard a <= 4,5 m: entra na gangue (filtros abaixo).
     Toast `Nome entrou na gangue (n/3)`.
  3. Sem candidato: toast `Ninguém para recrutar aqui (H chama a gangue)`.
  4. Gangue cheia: toast `Gangue completa (3/3)`.
- **H — chamar a gangue**: um membro por vez, cooldown de 2 s, spawn a 20-40 m do jogador.
  Toast `Gangue a caminho`; gangue cheia mostra `Gangue completa (3/3)`.
- **X — dispensar**: olhando para um aliado recrutado a **<= 6 m** (produto escalar
  câmera→aliado > 0.85), dispensa. Recruta do mundo é **liberado** (facção e velocidade
  originais restauradas); membro criado pelo módulo anda ~8 m e some após 1,5 s. Sem alvo:
  toast `Mire num aliado para dispensar (X)`.

Por que separar: na primeira versão o R era contextual e o seguidor que fica à frente do
jogador entrava fácil na mira — apertar R para recrutar dispensava o aliado; o R seguinte,
sem candidato, chamava substitutos (`Gangue a caminho`) e o próximo dizia `Gangue completa`.
O R agora nunca mexe em quem já está na gangue.

### Gangue, facção e follow

- Membros do módulo nascem dos **spawners não-Civ de MafiosiGuards** (Pistolero peso 2,
  Longgunner peso 1, Shotgunner peso 1), com caminho completo de objeto `_C`:
  `/Game/Nero/Core/Spawners/Characters/MafiosiGuards/BP_Spawner_Char_MafiosiGuard_*_C`.
  Reserva: `/Game/Nero/Core/Spawners/Characters/Torrisi/BP_Spawner_Char_Torrisi_*_C`
  (também não-Civ). **Nenhum caminho `Civilian/` é usado** — no teste ao vivo de 27/11 os
  `Civ_Torrisi` geraram `BP_CivilianMale_C` sem `NeroHealthComponent`/IA de combate (ver a
  rodada de 18:00 no fim). `Status().spawnerSource` mostra `principal` ou `fallback`.
- No momento em que a instância nasce: tags de ator `MafiaAllies` + `MafiaAlliesMember`
  no personagem (e `MafiaAllies`/`MafiaAlliesSpawner` no spawner), spawner solto
  (`RemoveSpawnedActorInstance`) e destruído, facção nativa **0 (Player)** via
  `UNeroAIFunctionLibrary:SetFactionOfAgent`, **time do jogador** no controller via
  `K2_SetGenericTeamID(UH13Factions:GetPlayerTeamID())` (fallback `SetTeam`) e
  `MaxWalkSpeed = 450`.
- **Nome exibido**: sorteado do pool `CONFIG.GangNames` (Bruno, Marco, Nino, Salvatore,
  Vito, Rocco, Turi, Peppe; único entre os membros atuais; esgotou => "Mafioso"). O papel
  ("Mafioso"/"Torrisi"/"Carabiniere") vem da **definição** do NPC
  (`NPCSpawnDefinition:GetFullName()` -> `roleOfDefinition`), nunca do nome da classe-base:
  o spawner não-Civ gera uma `BP_Carabinieri_*` genérica, mas a definição é
  `DA_Spawner_Char_MafiosiGuard_*`. Toasts: `Bruno (Mafioso) entrou na gangue (1/3)`;
  HUD: `GANGUE 3/3 · Bruno, Marco, Nino`; `Status().names` devolve os nomes sorteados.
- **Recrutas do mundo** guardam `world = true`, `origFaction` (best-effort via
  `NPCSpawnDefinition.FactionName`, senão Torrisi = 1), `origSpeed` e `origTeam` (lido com
  `H13AIFunctionLibrary:GetTeamID` **antes** de qualquer mudança); ao dispensar, desligar o
  módulo ou trocar de mundo eles recebem facção, velocidade e time de volta. Se o time
  original não puder ser lido, o módulo **não mexe no time** dele (a defesa nativa por
  estímulo continua valendo). A tag `MafiaAlliesMember` é removida. Não tocamos no cadáver:
  recruta do mundo que morre **não** tem facção/velocidade restauradas (desvio aceito — o
  corpo é do nativo; tocar em ator morto é o risco que a regra do brief evita).
- Teto de **3**. Morte é detectada por `NeroHealthComponent:IsAlive()` (e `valid()`), o
  registro sai da gangue, o slot libera, toast `Seu homem caiu` e evento `ally_died`.
- Follow a cada 500 ms (`AController:MoveToLocation(playerLoc, 150, false, true, true,
  false, nil, false)`):
  - <= 250 cm: um `StopMovement()` e fica parado;
  - >= 400 cm e sem ordem no último 1 s: reemite;
  - **nunca** emite ordem em combate (`engagedUntil > now` ou alvo vivo no
    `TargetingComponent` do controller que não seja o jogador);
  - **stuck check**: > 15 m do jogador e sem aproximar 200 cm em 8 s => reemite o MoveTo;
  - **catch-up**: > 80 m por 10 s, `catch_up` ligado, fora do banco => teleporta para um
    ponto de navmesh a ~4 m do alvo (`K2_ProjectPointToNavigation` + `K2_TeleportTo`),
    com log. Se não achar ponto, tenta de novo em 10 s.
- Com o jogador no carro, o destino do follow passa a ser o veículo.
- Troca de mundo: esquece o estado **sem tocar nos atores antigos**; se ligado, no Free
  Ride e `PersistGang = true`, repõe os membros do módulo até a contagem anterior.

### Carro (embarque andando até a porta, desembarque nativo)

- Detecção a cada tick: `player:GetAttachParentActor()`; se for
  `/Script/H13Vehicles.H13Vehicle` e `attach:IsPlayerInVehicle() == true`, é o carro do
  jogador (classe CDO em cache permanente).
- O jogador sentado + velocidade do carro < 150 cm/s:
  - cada aliado a <= 12 m sem banco: o módulo escolhe um banco **vazio e que não seja do
    motorista** com `GetSeatsCount()` (0-indexado) + `GetSeat(i)`, pulando
    `seat.bDriverSeat == true` e `seat.SeatedCharacter` válido. Nunca assume que o
    motorista é o índice 0; `seat:IsDriverSeat()` é o fallback do campo;
  - estado **boarding**: manda `MoveToLocation` para a lateral do carro (posição do carro
    + `GetActorRightVector() * 250`, projetada no navmesh) e **só chama
    `seat:EnterSeat(char)` a <= 300 cm do carro**. Se em 5 s não chegar, senta de onde
    estiver para não perder a carona. `EnterSeat` é instantâneo ("pula" para dentro), por
    isso a caminhada é obrigatória;
  - banco revalidado por índice + `SeatedCharacter` a cada segundo; se o jogo soltar o
    aliado, tenta sentar de novo e, se não der, volta a andar.
- O jogador sai do carro (ou troca de veículo): cada sentado recebe a saída nativa
  `NeroVehicleDismountAsyncAction:DismountCharacterFromVehicle(char, char, true, true)` +
  `Activate()`; depois de ~1 s, se ainda estiver anexado ao veículo,
  `char:K2_DetachFromActor(1, 1, 1)` (KeepWorld). Após 3 s, se `seat.SeatedCharacter`
  ainda for o aliado, `seats:ExitSeatAndTeleportOut(char)`. Então volta a andar.
- **Nunca** usa `EjectAllCharacters` (matou NPC em carro em movimento em teste anterior).
- Sem banco livre, o aliado fica a pé e o catch-up vale. Nunca senta em carro em que o
  jogador não está. Nada de embarque com jogo pausado/menu/cinemática.
- Aliado sentado não desembarca para lutar; se morrer sentado, o registro sai sem tocar
  no carro nem no corpo (o nativo cuida).

### Combate (nativo) e postura

- Núcleo: `UNeroAIFunctionLibrary:SetAgentToFullyAwareForTarget(aliado, inimigo, {},
  false, false)` (CDO em `/Script/NeroAI.Default__NeroAIFunctionLibrary`),
  `SetFactionOfAgent(aliado, 0)` e o **time do jogador** no controller
  (`K2_SetGenericTeamID`, reforçado a cada engajamento). Reforço opcional:
  `TargetingComponent:SetTargetActor`. Quem atira, persegue e mata é a IA de combate do
  jogo; o módulo não implementa tiro.
- **Estímulo forçado-hostil** (o caminho que faz a IA atacar alvo neutro):
  `H13AIAwarenessComponent:ManuallyAddStimulus(inimigo, AISense_Sight,
  AIStimulusForceHostileTag, false)` (`false` = `bCheckAttitude`), por aliado e dentro de
  pcall. Como reforço, uma vez por engajamento:
  `H13AIFunctionLibrary:ReportTeamEvent(world, jogador, inimigo, loc, 5000, 0, 1)`.
  `CONFIG.Logs` registra `aware/stim/team/report` do engajamento; `Status().lastEngage` e
  `Status().stim` expõem o diagnóstico.
- **Ameaça por tiro** (`_G.MFR.on("shots_fired")`): o callback **não toca em UObject**, só
  enfileira local numérico + referência do atirador; o tick resolve o atirador por
  endereço numa varredura fresca de `/Script/Nero.NeroNPCCharacter`. É ameaça quando
  `byPlayer == false`, o atirador está vivo, não é o jogador nem um aliado, a facção dele
  é hostil ao jogador (`H13AIFunctionLibrary:GetTeamAttitude(ctrl, jogador) == 2`) e o
  tiro caiu a <= 40 m do jogador **ou** <= 25 m de um aliado (autodefesa).
- **Dano no jogador** (não existe evento): a vida é amostrada a cada tick com
  `NeroHealthComponent:GetHealth()`; queda >= 0,5 dispara uma varredura única de NPCs a
  <= 30 m (filtro de nome antes de ler posição) e engaja o hostil mais próximo.
- No engajamento, todos os aliados a <= 60 m do jogador recebem ciência do alvo e
  `engagedUntil = now + 10`; quem está sentado ou embarcando não se mexe.
- **Defesa nativa** (`native_defend`): no máximo 1 varredura a cada 2 s; NPCs Torrisi/
  MafiosiGuard a <= 35 m do jogador, vivos, com controller, não hostis, fora da gangue e
  longe de objetivo recebem `SetAgentToFullyAwareForTarget(npc, inimigo, {}, true, true)`.
  Com `force_faction`, a facção deles é forçada para 0 e a original (1) é restaurada
  depois de 20 s sem ameaças, validando endereço + nome numa varredura fresca.
- **Postura defensiva** (padrão): só os gatilhos acima.
- **Postura agressiva**: a cada 2 s, com gangue não vazia e o jogador **a pé**, varre
  hostis a <= 30 m e engaja o mais próximo; um tiro **do jogador** também engaja hostil a
  <= 30 m do local do tiro. Nunca alvo neutro nem civil (a facção hostil é o filtro).
- Nada de mexer no estado do MafiaPolice, nada de `killCivilian` do MCC, nada de tag de
  gameplay montada à mão.

### Missão, segurança e recarga

- Modo lido de `UH13MissionSubsystem:GetProgressionMode().TagName:ToString()` (mesmo
  caminho do MafiaPedestrians `main.lua:606-626`). Inativo por padrão em missão: ao ficar
  inativo a gangue é dispensada, ordens canceladas e as classes desafixadas.
- Nada de spawn/ordem/recruta/defesa com jogo pausado, menu F12 aberto, input
  bloqueado/cinemática ou jogador morto. Spawn evita 80 m em volta de
  `H13ObjectiveIconActor`.
- Sem `FindAllOf`/`FindFirstOf`; varreduras por `GetAllActorsOfClass`/
  `GetAllActorsWithTag` só fora de laço apertado. CDOs `/Script` em cache permanente;
  classes `/Game` de spawner fixadas no RootSet via `UObjectLibrary`
  (`_G.MAFIAALLIES_PIN`). Toda chamada ao jogo em `pcall`; todo UObject guardado é
  conferido por endereço no conjunto vivo + nome.
- Recarga por `dofile` no mesmo estado Lua: `S` preservado (`STATE_VERSION = 1`), loop
  anterior cancelado por handle + geração (`_G.MAFIAALLIES_loop`/`_G.MAFIAALLIES_loopGen`),
  tecla única pela tabela de despacho. Estado Lua novo: varredura única destrói spawners e
  personagens órfãos do módulo (tag `MafiaAllies`) e devolve a facção dos recrutas do mundo
  que ficaram com a tag.
- Diagnóstico: `_G.MafiaAllies.Status()` devolve enabled/active/mode/gang/names/stance,
  contadores de spawn/recruta/dispensa/morte/engajamento/defesa nativa/teleporte/banco/
  ordens, `lastSpawnReason` e `lastError`. Logs com prefixo `[MafiaAllies]`.
- API de teste: `_G.MafiaAllies` = `State`, `Config`, `Tick`, `Status`, `CallGang`,
  `RecruitNearest`, `DismissAll`, `SetEnabled`, `SetMissions`, `SetStance`, `Shutdown`,
  `onKey` (R, só recruta) e `DismissAimed` (X). `RecruitNearest`/`CallGang` são seguros
  para a ponte (checam enabled/modo/pausa/input e não dependem de ter havido tick).
- Modo de teste: `_G.MAFIAALLIES_TEST_MODE = true` antes do `dofile` desliga loop, menu e
  tecla e manda os logs para `_G.MAFIAALLIES_logbuf`; `Tick()` roda um passo manualmente.
- Eventos emitidos (só nomes, nunca UObjects): `ally_recruited {name}`,
  `ally_dismissed {name}`, `ally_died {name}`, `gang_called {count}`.

## APIs e padrões usados (procedência)

| Item | Uso | Evidência |
|---|---|---|
| `GetTeamAttitude(ctrl, player) == 2` | hostilidade ao jogador | verificado ao vivo em `notes/police.md:18` e `MafiaAI/Scripts/main.lua:363` |
| `SetFactionOfAgent` + `SetAgentToFullyAwareForTarget(..., {}, false, false)` | aliado entra no combate nativo | `MafiaPolice/Scripts/main.lua:1056-1065`; assinatura em `NeroAI.hpp:663,669` |
| `UH13Factions:GetPlayerTeamID` + `K2_SetGenericTeamID`/`SetTeam` | time do jogador no controller (SetFactionOfAgent não muda o team ID) | `H13AICore.hpp:935-941`; `AH13AIControllerBase` em `H13AICore.hpp:124-140` |
| `UH13AIAwarenessComponent:ManuallyAddStimulus` + `AIStimulusForceHostileTag` | estímulo forçado-hostil (ataca alvo neutro) | `H13AIPerceptionAndAwareness.hpp:105-115`; `NeroAI.hpp:695-698`; referência `MafiaPolice/tests/stim.lua` |
| `H13AIFunctionLibrary:ReportTeamEvent` | reforço: o time do jogador recebe o inimigo | `H13AICore.hpp:379-421` |
| `PlayerController:ProjectWorldLocationToScreen` + UMG em código | HUD "ALIADO n"/"GANGUE n/3" | padrão UMG em `MafiaPolice/Scripts/main.lua:2243-2325` |
| Spawner: `cdo`/`LoadAsset`, RootSet, `SpawnActor`, `ActorSpawner`, `SpawnAsynchronous`, `GetSpawnedActorInstance`, `RemoveSpawnedActorInstance` | criar e adotar o Torrisi | `MafiaPedestrians/Scripts/main.lua:403-520, 777-826, 1009-1072` |
| Missão `SubsystemBlueprintLibrary` + `H13MissionSubsystem:GetProgressionMode` | modo Free Ride/missão | `MafiaPedestrians/Scripts/main.lua:606-626` |
| `K2_ProjectPointToNavigation` | spawn, destino do follow e teleporte | `MafiaPedestrians/Scripts/main.lua:631-647` |
| Ponto de spawn + fix de distância linear | anel de 20-40 m fora da vista | `MafiaPedestrians/Scripts/main.lua:692-772` (o bug linear está documentado em `notes/pedestrians.md:211-220`) |
| `GetVehicleSeatsComponent`, `GetSeatsCount`, `GetSeat(i)`, `SeatedCharacter`, `EnterSeat`, `ExitSeatAndTeleportOut` | bancos | `MafiaPolice/Scripts/main.lua:1134-1147, 1603-1675`; `H13Vehicles.hpp:822-884`; `UH13VehicleSeat.bDriverSeat` em `H13Vehicles.hpp:1548-1551` |
| `NeroVehicleDismountAsyncAction:DismountCharacterFromVehicle` + `Activate` | desembarque animado | `MafiaCarTheft/Scripts/main.lua:759-768` |
| `ExitSeatAndTeleportOut` como fallback | soltar quem ficou preso | `MafiaCivilianCombat/Scripts/main.lua:2509-2520` |
| `NeroHealthComponent:GetHealth()` | dano no jogador (não há evento) | `MafiaTraffic/Scripts/main.lua:4211-4212` |
| `_G.MFR` evento `shots_fired {location, shooter, byPlayer}` | gatilho de tiro de NPC | emitido em `MafiaCivilianCombat/Scripts/main.lua:2123-2134` |
| `_G.MafiaUI.Toast(text, s, kind)` | avisos | `MafiaUI/Scripts/main.lua:22, 1387` |
| `MFR.registerModule` / `getSetting` / `setSetting` | F12 + config.ini | `MafiaFreeRide/Scripts/main.lua:202-274`; exemplo `MafiaPedestrians/Scripts/main.lua:1541-1578` |
| `RegisterKeyBind(Key.R, fn)` + `_G.*_DISPATCH` | tecla única e recarga | `MafiaCivilianCombat/Scripts/main.lua:3232-3237`; `MafiaCarTheft/Scripts/main.lua:1696-1702`; `Key.R = 0x52` em `ue4ss/Mods/shared/Types.lua:74` |
| Caminho dos spawners (não-Civ) | asset set | `extracted/filelists/ALL_assets.txt:39586-39590` (MafiosiGuards) e `39753-39757` (Torrisi; reserva) |

## Coordenação incorporada (achados de SDK)

- Banco do motorista descoberto por **`bDriverSeat`/`IsDriverSeat()`**, não por índice;
  `GetSeat(i)` é 0-indexado e o `SeatID` pode não ser o índice da lista.
- **Boarding andando até a porta** (não `EnterSeat` a 10-12 m): `MoveToLocation` para a
  lateral (~250 cm), `EnterSeat` só a <= 300 cm ou após 5 s.
- **Dismount** com checagem de `GetAttachParentActor()` e `K2_DetachFromActor(1,1,1)`
  (KeepWorld) se continuar preso; fallback `ExitSeatAndTeleportOut` em 3 s.
- **Facção restaurada** para recrutas do mundo (0 durante o serviço, 1/Torrisi ao sair) e
  velocidade original devolvida.
- **Stuck check** do follow (> 15 m, 8 s sem aproximar 200 cm => reemite MoveTo).
- **Sem** `EjectAllCharacters`.

## Correções da revisão independente (2026-11-27)

Revisão read-only deu FIX BEFORE LIVE TEST; todos os achados foram aplicados sem recursos
novos:

- **Restauração na desativação**: `restoreNativesInternal(true)` roda no início do `clearAll`
  (antes de esquecer a tabela), então desligar/entrar em missão/Shutdown/DismissAll devolve a
  facção dos NPCs forçados.
- **Conjunto vivo obrigatório**: `dismissRecord` só toca spawner/personagem se `liveOk` e
  `isLive` confirmarem endereço + nome; `setVehicle(false)`, `updateGang` e `updateVehicle`
  também esperam `liveOk`. `actorsWithTag` devolve nil em falha; `refreshLive` não substitui o
  conjunto quando uma das varreduras falha, e o tick não trata "fora do conjunto" como morte
  nesse caso.
- **Facção de membro da gangue**: a restauração exclui endereços da gangue e `recruitWorld`
  apaga a entrada de `nativeDefended` do NPC recrutado.
- **PersistGang**: `forgetWorld` usa `math.max` e ignora quem está `leaving`/`done`;
  `clearAll("inativo")` preserva a contagem (menu/shutdown/api limpam).
- **Ameaça por tiro**: o atirador precisa estar vivo, com classe fora da lista de
  missão/roteiro e sem tag de missão.
- **Input bloqueado**: mesmo gate do MCC (`MafiaCivilianCombat/Scripts/main.lua:643-656`), com
  `IsMoveInputIgnored() and IsLookInputIgnored()` e as tags `Character.InCinematic`/
  `Character.Cinematic` lidas de `GetOwnedGameplayTags`.
- **Dispensa de recruta do mundo**: `StopMovement()` e limpeza do alvo (`ClearTargetActor`,
  fallback `SetTargetActor(nil)`) antes de restaurar facção/velocidade.
- **Restauração pendente**: nova tentativa a cada 5 s, expira em 60 s sem vazar entrada.
- **Velocidade**: `MaxWalkSpeed` só é alterada se a leitura original for confiável.
- **Follow**: alvo no `TargetingComponent` só suspende ordens se for hostil ao jogador e
  estiver a <= 60 m do aliado.
- **Sentados em veículo**: não podem ser recrutados nem receber defesa nativa
  (`seatedInVehicle`).
- **Hostilidade do candidato**: exige atitude lida (`att ~= nil`) e diferente de Hostile.
- **Cooldown da chamada**: `nextCallAt` só zera quando não há chamada pendente.
- **Ejeção**: `ExitSeatAndTeleportOut` só para quem está realmente no banco.
- **Tags**: `removeTag` relê `ActorHasTag` e loga se a tag persistir; `clearAll` também varre
  sobras só com `MemberTag` (remove tag + facção Torrisi).
- **Varredura fresca**: postura agressiva usa `nearestHostileNPC(..., true)`.
- **Bug do carro**: o embarque usava `dist(l, pv)` com o ATOR do carro; agora calcula
  `pvLoc = locOf(pv)` uma vez. Auditoria de todos os `dist(` confirmou argumentos tabela.
- `scripts/build-freeride.ps1` reescrito sem BOM UTF-8.

## Rodada 2026-11-27 18:00 — teste ao vivo e correções

O teste ao vivo (jogo já fechado nesta rodada) mostrou que a premissa dos spawners e da
facção estava errada. Correções aplicadas offline:

- **(a) Spawners.** Os `BP_Spawner_Char_Civ_Torrisi_*` (`Civilian/Torrisi/`) geraram
  `BP_CivilianMale_C` com `BP_CivilianController_C`, **sem `NeroHealthComponent`** — civis,
  não combatentes. `CONFIG.Spawners` passou para os **não-Civ de MafiosiGuards**
  (`Characters/MafiosiGuards/BP_Spawner_Char_MafiosiGuard_{Pistolero(2),Longgunner,Shotgunner}`),
  com reserva nos **não-Civ de Torrisi** (`Characters/Torrisi/BP_Spawner_Char_Torrisi_*`).
  Nenhum caminho `Civilian/` é usado.
- **(b) Time.** `SetFactionOfAgent` **não muda o team ID**: o aliado continuava time 1 e a
  atitude dele para o policial era **Neutra (1)** — a IA nativa não atacava. `UH13Factions`
  tem Player=0, Enemy=1, Civilian=2; o time do jogador é neutro para o policial. O módulo
  agora lê `GetPlayerTeamID()` uma vez e aplica `K2_SetGenericTeamID` (fallback `SetTeam`) no
  controller, **reforçado a cada engajamento**, e adiciona o estímulo que fura a checagem de
  atitude: `ManuallyAddStimulus(inimigo, AISense_Sight, AIStimulusForceHostileTag, false)`
  (componente `H13AIAwarenessComponent`; `false` = `bCheckAttitude`). Como reforço, uma vez
  por engajamento: `ReportTeamEvent(world, jogador, inimigo, loc, 5000, 0, 1)`.
  `Status().lastEngage` guarda `{aware, stim, team, report}` e `Status().stim` conta
  engajamentos com estímulo.
- **(c) HUD.** Opção F12 **`hud`** (padrão ligada): marcador `ALIADO n` acima da cabeça
  (`ProjectWorldLocationToScreen` em `loc + {0,0,120}`) e linha fixa `GANGUE n/3` com nomes
  curtos no topo esquerdo. UMG em código (UserWidget/WidgetTree/CanvasPanel/TextBlock),
  `MafiaUI.StyleText`/`MafiaUI.Color`, raiz **HitTestInvisible**; esconde com gangue vazia,
  membro atrás da câmera/fora da tela/morto, módulo inativo/pausado/menu; solta o widget
  (`RemoveFromParent`) no desligar/Shutdown/recarga. `Status().hud`/`hudReady`.
- **(d) Recrutas do mundo.** Leem o time original (`H13AIFunctionLibrary:GetTeamID`) antes de
  qualquer mudança e guardam `rec.origTeam`; restauram em dispensar/desligar. Se a leitura
  falhar, **não mexem no time** (a defesa nativa por estímulo continua).
- **(e) Riscos a validar / em aberto.** Efetividade do stimulus com **alvo NPC** (o caminho
  verificado foi contra o jogador), projeção do HUD (`ProjectWorldLocationToScreen` com out
  table e `GetViewportSize`), visual/comportamento do spawner MafiosiGuard, medo/denúncia dos
  aliados (MCC) e **o crash de 18:03** — causa não isolada; tratá-lo como prioridade antes
  de repetir a rodada e guardar `UE4SS.log`/minidump.
- **(f) Nome exibido.** O corpo do spawner não-Civ é uma classe-base genérica
  (`BP_Carabinieri_*`), então o nome nunca vem da classe: o membro recebe um nome sorteado
  do pool `CONFIG.GangNames` (Bruno, Marco, Nino, Salvatore, Vito, Rocco, Turi, Peppe;
  único entre os membros; pool esgotado => "Mafioso") e o papel vem da **definição**
  (`NPCSpawnDefinition:GetFullName()` via `roleOfDefinition`: mafiosiguard => Mafioso,
  torrisi => Torrisi, guarda/carabinieri => Carabiniere). Toasts
  `Bruno (Mafioso) entrou na gangue (1/3)`; HUD `GANGUE 3/3 · Bruno, Marco, Nino`;
  `Status().names` traz os nomes sorteados. Nada de "Carabinieri" para membros do módulo.

## Riscos e incertezas (não verificados ao vivo)

1. **Ciência + estímulo com NPC como alvo**: o caminho verificado ao vivo é contra o
   **jogador** (`notes/police.md:18`). A combinação time do jogador
   (`K2_SetGenericTeamID`) + `ManuallyAddStimulus(..., bCheckAttitude=false)` +
   `ReportTeamEvent` é a aposta para fazer o aliado atacar polícia/bandido; a efetividade
   não foi medida. Testar primeiro com 1 aliado e 1 policial, longe de civis.
2. **Reação nativa dos NPCs Torrisi do mundo** (defesa nativa): pode não haver reação,
   pode haver fogo amigo, e `force_faction` mexe na facção de NPC que não é nosso —
   restaurar em 20 s é o plano B se algo der errado. Testar com `force_faction` desligado
   primeiro.
3. **Embarque em carros reais**: qual banco é do motorista, se `EnterSeat` aceita um NPC a
   pé ao lado do carro e se a animação toca. O fallback em 5 s senta de onde estiver (pode
   "pular" para dentro); se o carro tiver 2 lugares, os aliados 2 e 3 ficam a pé (correto).
4. **Detecção do carro do jogador** por `GetAttachParentActor()` + `IsPlayerInVehicle()`:
   o padrão de `GetAttachParentActor()` + `IsPlayerInVehicle()` vem do MafiaCarTheft/
   MafiaGarage (não do MafiaPolice), mas se o pawn não estiver anexado como esperado o módulo
   desembarca os aliados sem motivo. Observar no primeiro teste de carro.
5. **Modo agressivo gera calor**: a varredura de 30 m a cada 2 s pode engajar a polícia
   errada e o MafiaPolice responder; é o comportamento desejado, mas pode escalar rápido.
   A varredura de todos os `NeroNPCCharacter` a cada 2 s também tem custo (contra a regra
   de não ler dezenas de atores por ciclo); se o jogo engasgar, aumentar
   `AggressiveScanSec` ou desligar a postura agressiva no F12.
6. **Remoção de tag de ator**: `table.remove(actor.Tags, i)` no TArray do UE4SS não foi
   verificado ao vivo. Se a tag `MafiaAlliesMember` ficar no NPC do mundo após a dispensa,
   a varredura de órfãos de um estado Lua novo tenta restaurar a facção 1 — efeito
   colateral pequeno, mas anotado.
7. **Referência guardada do carro**: `vehicleByRec` valida endereço + nome + `alive()`
   antes de tocar. Se o carro for destruído entre o clique e a checagem, ainda existe a
   janela de risco da regra geral (o carro do jogador normalmente persiste).
8. **Nomes de classe reais**: o spawner MafiosiGuard foi verificado ao vivo como combatente
   (NeroHealthComponent + BP_NeroNPCAIController_C), mas o nome exato da classe gerada não
   foi registrado; o filtro de recruta do mundo segue por substring `torrisi`/`mafiosiguard`.
   O fallback Torrisi não-Civ ainda não foi instanciado.
9. **Spawners**: os `Civ_Torrisi` foram descartados (geravam civis sem vida). MafiosiGuard é o
   principal; se um caminho falhar, `Status().lastSpawnReason` mostra `sem classe de
   spawner` e `spawnerSource` diz qual lista foi usada.
10. **Missão**: se o caminho `/Script/H13MissionSystem.H13MissionSubsystem` não existir
    neste build, `modeAllowed()` fica falso e o módulo nunca ativa (mesma dependência do
    MafiaPedestrians). O `Status().mode` mostra o nome lido (ou nil).
11. **Escala de `GetHealth()`**: o limiar de queda é 0,5 unidade, como no brief; se a vida
    do jogador for normalizada (0-1), qualquer dano passa do limiar; se for 0-100, só
    dano relevante. O teste de dano confirma.
12. **Morte sentado**: o registro sai sem tocar no carro/corpo; o nativo é quem resolve. Se
    o carro ficar com um passageiro "fantasma", é o caminho nativo, não um bug do módulo —
    comparar com o comportamento vanilla.
13. **Persistência após troca de mundo**: os membros do módulo são repostos (não os do
    mundo). A contagem anterior de membros do módulo é a única coisa lembrada.
14. **HUD**: projeção tela/câmera e o out param de `ProjectWorldLocationToScreen` não
    verificados; se falhar, os marcadores ficam ocultos mas a linha fixa continua. O widget
    pode ficar no viewport atravessando troca de mapa (recriado ao validar); é solto no
    desligar/Shutdown/recarga.
15. **Crash de 18:03**: o jogo caiu durante a rodada ao vivo (causa não isolada; não
    reproduzido offline). Antes de repetir: conferir `Binaries\Win64\ue4ss\UE4SS.log` e o
    minidump; suspeitos usuais são acesso a UObject liberado (carro/NPC) e varreduras amplas
    — nada confirmado.

Ordem da próxima rodada (pedido do coordenador 18:00, antes do roteiro detalhado abaixo):
(1) 1 policial vs 1 aliado com o **stimulus**; (2) **HUD** na tela e escondendo nos casos
certos; (3) **medo/denúncia** (arma apontada para um aliado e para um civil comum);
(4) **carro** (embarque andando até a porta e desembarque). O **crash de 18:03** vem antes
de tudo: se repetir, parar e guardar o log/minidump.

## Roteiro de teste ao vivo (quando o jogo puder ser aberto)

Pré-requisito: `.\scripts\build-freeride.ps1` (gera `allies.lua`). Entrar no **Free Ride**.
Canal da ponte a combinar com o coordenador (não usar x/y/w/v/u/a/g/h de outros agentes).

1. **Carga e menu**
   - `_G.MafiaAllies.Status()` → `enabled=true`, `active=true` no Free Ride, `mode` com o
     nome do modo, `classes > 0` após o primeiro tick.
   - F12 → "Aliados (gangue)" e as 10 opções (inclui `hud`); trocar a postura mostra o
     toast; conferir o `config.ini`.
2. **Chamar a gangue**
   - `_G.MafiaAllies.CallGang()` → true; em até ~8 s `Status().gang == 3` e `names` com
     três nomes. Verificar que nasceram a 20-40 m, fora da vista quando possível.
   - Observar o follow: devem andar até 2,5 m e parar; afastar-se 30 m e ver a reemissão.
3. **Teclas R, H e X**
   - R sem candidato: toast `Ninguém para recrutar aqui`; `Status().spawn` não muda.
   - H: `Gangue a caminho`; em até ~8 s `Status().gang == 3` (substitui o item 2 acima).
   - Aproximar de um NPC Torrisi/MafiosiGuard a <= 4,5 m e apertar R com
     `world_recruit` ligado: entra na gangue.
   - Olhar para um aliado a <= 6 m e apertar X: toast de dispensa; membro do módulo caminha
     e some, `Status().gang` cai. Conferir facção/velocidade do recruta do mundo
     (deve voltar a andar como NPC comum; se der, ler `CharacterMovement.MaxWalkSpeed`).
   - R com a gangue cheia: `Gangue completa`, sem spawn nem dispensa.
4. **Combate**
   - Atirar perto de um policial com aliados por perto: os aliados devem virar e atirar
     (ou pelo menos mirar); vida do policial cai. Conferir `Status().engaged > 0`.
   - Deixar um policial atirar no jogador: queda de vida dispara o engajamento mesmo sem
     evento de tiro do MCC.
   - Postura agressiva a pé: aproximar de Carabinieri hostil e ver o engajamento
     automático. Depois voltar para defensiva.
   - `native_defend` com e sem `force_faction`: NPCs Torrisi do mundo devem ajudar; após
     20 s sem ameaças, conferir a facção de volta (se legível).
5. **Carro**
   - Chamar a gangue, entrar num carro parado com 2+ lugares livres: os aliados devem
     **andar até a lateral** e só então sentar (`Status().seatedNow` sobe).
   - Dirigir: sentados ficam sentados; quem não achou banco corre/teleporta.
   - Parar e sair: desembarque animado; se alguém ficar preso, após 3 s o fallback ejeta
     (sem `EjectAllCharacters`). Conferir `GetAttachParentActor()` dos aliados vazio.
   - Trocar de carro: os antigos desembarcam e tentam embarcar no novo.
6. **Morte e missão**
   - Matar um aliado: toast `Seu homem caiu`, slot libera, `Status().gang` cai; o corpo não
     é tocado.
   - Entrar numa missão: `active=false`, `gang=0`, nenhum ator com as tags; voltar ao Free
     Ride e chamar de novo.
7. **Recarga**
   - `dofile('.../MafiaFreeRide/Scripts/allies.lua')` no mesmo estado Lua: gangue atual
     preservada, sem menu/tecla/loop duplicados.
   - Estado Lua novo (relançar o jogo): a primeira varredura destrói spawners/personagens
     órfãos do módulo.
8. **Crash safety**
   - Conferir `Binaries\Win64\ue4ss\UE4SS.log` e `_G.MAFIAALLIES_logbuf`. O módulo nunca
     usa `FindAllOf`/`FindFirstOf`. Se houver crash, suspeitar de acesso a UObject liberado
     (carro ou NPC do mundo) ou `LoadAsset` repetido (log "classe indisponível" a cada 30 s
     é esperado para caminho que não existe).

## Parse e build executados (offline)

```
python -c "from luaparser import ast; ast.parse(open(r'E:\MafiaTOC-Modding\mods\lua\MafiaAllies\Scripts\main.lua', encoding='utf-8').read()); print('PARSE OK')"
powershell -NoProfile -File E:\MafiaTOC-Modding\scripts\build-freeride.ps1
python -c "from luaparser import ast; ast.parse(open(r'E:\MafiaTOC-Modding\mods\lua\MafiaFreeRide\Scripts\allies.lua', encoding='utf-8').read()); print('BUNDLE PARSE OK')"
```

Resultado: `PARSE OK` (3.374 linhas), build copiando **17 módulos** (incluindo
`MafiaAllies -> allies.lua`) e `BUNDLE PARSE OK`. Todos os 18 arquivos da pasta do
MafiaFreeRide (loader + 17 bundles) parseiam. Nenhum lançamento do jogo, nenhuma chamada à
ponte, nenhum build do jogo nesta sessão.

## 2026-11-28 ~00:10 — papel móvel (Bandit) e teleporte com retorno

- **MafiosiGuard/Torrisi são papel de GUARDA estático/tethered** — os mesmos NPCs parados da
  Villa Torrisi. Ao vivo, `MoveToLocation`, `SetPathFollowingDestinationActor` e
  `SetPawnDesiredLocation` não os moveram (`ms=0`, distância fixa ao centímetro);
  `RemoveAgentFromTether`/`StopPatrol` não soltaram o tether (`IsAgentInTether=true`).
  `K2_TeleportTo` devolvia **false** (sem erro de Lua) para o ponto colado no jogador; o catch-up
  antigo ignorava o retorno e contava 27+ "teleportes" que não aconteceram.
- **Bandit é papel móvel**: trocando o spawner ao vivo, os 3 (`BP_Bandit_*`, vida + controller)
  andaram de 10–20 m até ~2 m (`GetMoveStatus=3`, `phase=active`) em ~14 s, com os nomes
  Vito/Nino/Peppe e o HUD `GANGUE 3/3 · ...` — sem "Carabinieri".
- **Fonte**: `CONFIG.Spawners` agora usa os Bandits (Pistolero peso 2, Longgunner, Shotgunner,
  `role="Mafioso"`); `FallbackSpawners` ficam os MafiosiGuards (combatentes, mas estáticos) se um
  Bandit não carregar. `teleportBeside` checa o retorno de `K2_TeleportTo` e cai em
  `K2_SetActorLocation` (`ret=true` verificado ao vivo) como fallback; o catch-up só conta
  teleporte real.
- Ainda a validar ao vivo: combate dos Bandits (stimulus/team), embarque no carro, medo/denúncia e
  o crash de 18:30 com **Interiores OFF** (confirmação), depois religar Interiores blindado.

## Bug 2026-11-28: carro de 2 lugares pegou fogo, aliado em pé

Relato: carro de 2 lugares roubado com a gangue cheia; o carro pegou fogo "do nada" e um
aliado ficou em pé. O `UE4SS.log` de 2026-11-27 23:57–00:01 mostra o catch-up de "reunião"
teleportando os 3 aliados a cada ~11 s durante 4 min com o jogador dirigindo: o alvo era o
centro do carro **em movimento**, a 4 m, em ângulo aleatório. O carro batia/atropelava os
aliados repetidamente (dano nativo de colisão até `FireAt`); dois morreram em seguida.
Num carro de 4 lugares todos sentam e o catch-up não roda, por isso só apareceu com 2 lugares.

Correções (não verificadas ao vivo ainda):
- catch-up com o jogador no carro só roda com o carro parado há `VehicleStillSec` (2 s);
  o ponto é SEMPRE atrás do carro (`GetActorForwardVector`), a `VehicleBehindDistances`
  (15/20/12/25 m, atrás da câmera) com desvio lateral de até 3 m, e precisa continuar a
  >= `VehicleClearRadius` (4,5 m) atrás do centro depois do snap; sem ponto válido, não
  teleporta (nunca na frente). O aliado vem correndo pelo follow. Pedido do usuário depois do
  1º ajuste, que ainda deixava aliado cair na frente do carro;
- follow a pé com o jogador no carro vai para um ponto ao lado, a `VehicleFollowOffset`
  (5,5 m) do centro, em vez de andar até o centro do carro (encostava/subia na lataria);
- "joining" mede a chegada a partir do carro (raio somado), senão ficava em reunião eterna;
- banco revalidado: se o banco não "pegou", tenta de novo uma vez e só com o carro parado;
  na segunda falha desanexa (KeepWorld) e fica a pé por `SeatFailBackoffSec`. Antes o
  `EnterSeat` repetia a cada 1 s para sempre, inclusive andando;
- MafiaVehicleDamage: tiro de membro da gangue (tag `MafiaAlliesMember`) no carro em que o
  jogador está não soma dano.

## Carro de escolta (2026-11-28) — implementado, NÃO testado ao vivo

Pedido: carro com menos bancos que a gangue (ex.: 2 lugares, 3 aliados) → quem sobra vai num
segundo carro dirigido por um deles, que segue o carro do jogador. Opção F12 `escort_car`
("Carro de escolta", padrão ligado; também exige "Entrar no carro do jogador"). Código:
`updateEscort` e vizinhos em `mods/lua/MafiaAllies/Scripts/main.lua` (seção "Carro de escolta").

### Comportamento
- **Pedido**: jogador num carro e, por `EscortRequestDelaySec` (4 s), mais aliados a pé (fora de
  combate) do que bancos de passageiro livres no carro dele. Os mais longe do carro vão para a escolta.
- **Spawn**: `BP_Spawner_Vehicle_Dufort30` (4 bancos), fixado no RootSet como os spawners de
  personagem. Ponto **só atrás** do carro do jogador (projeção no eixo dele <= -25 m, até 70 m),
  nesta ordem: rastro do próprio carro do jogador (um ponto a cada 8 m), ruas do MafiaTraffic
  (`State.samples`, só leitura), reta atrás no navmesh. Nenhum outro carro a 7 m (uma
  `GetAllActorsOfClass` por tentativa, nunca por tick). Fora da vista primeiro; na vista só a >= 50 m.
  Virada para o sentido do rastro/jogador. Tag `MafiaAlliesEscort` (só ela no carro).
- **Embarque**: o primeiro pega o banco do motorista, os outros bancos de passageiro (até a
  contagem do carro). Jogador parado e aliado a <= 15 m da escolta → anda até a lateral (fase
  `boarding` reaproveitada) e senta. Escolta fora da vista e (jogador andando ou aliado fora da
  vista) → teleporta para a lateral e `EnterSeat` direto. Ninguém entra com a escolta a > 2 m/s.
  Banco conferido 1 s depois (`SeatedCharacter`), uma nova tentativa, depois fica a pé 10 s.
- **Seguir**: holder com `USplineComponent` (igual ao MafiaPolice). A cada 1,5 s:
  escolta → rastro do jogador (cortado a 15 m dele) → ponto 15 m atrás no eixo do carro dele;
  `FollowSplinePath(Stop, avoid=true, canHit=false)`, estilo Racing, limite = velocidade do
  jogador + 3 m/s (até 30 m) ou + 9 m/s (mais longe), teto 28 m/s. A <= 15 m, ou ao lado/à frente
  do jogador, freia e espera abrir 20 m. O caminho termina atrás: ela não ultrapassa.
- **Longe** (> 150 m por 10 s) com a escolta fora da vista: `K2_TeleportTo` para um ponto atrás
  do jogador exigido fora da vista. **Presa** (8 s sem andar 3 m querendo andar): reposiciona se
  estiver fora da vista, senão ré nativa curta (spline para trás com `bReverseDriving=true`), 2 vezes.
- **Jogador sai** (ou o carro dele some): a escolta vai até 10 m atrás de onde o carro dele ficou
  (freia na hora se o jogador a pé estiver a < 8 m; 20 s no máximo), freio de mão, e os aliados
  descem pela saída nativa (`DismountCharacterFromVehicle`, o mesmo `startDismount`), só com ela
  < 2 m/s. Fica estacionada. Jogador entra em outro carro com ela a <= 60 m: reusa. Senão some só
  vazia, fora da vista e a > 80 m.
- **Motorista morto/perdido ou carro destruído** (`GetHealthRatio <= 0,15`, tag
  `MafiaVehicleDamageWreck` ou estágio `burning/wreck` em `_G.MafiaVehicleDamage.State.cars`, leitura):
  freia, os passageiros descem (com o carro devagar ou depois de 3 s), o carro vai para
  `S.escortRetired` (some só vazio, fora da vista e longe).
- **Jogador entra na escolta**: holder destruído, tag removida, aliados viram passageiros comuns.
- **Ciclo de vida**: troca de mundo esquece tudo sem tocar; `clearAll` (menu, missão, dispensa
  geral) tira os aliados, freia, destrói o holder e só destrói o carro vazio e fora da vista (senão
  aposentado; a lista roda mesmo com o módulo inativo). Estado Lua novo: carro órfão com a tag é
  freado e aposentado (nunca destruído na hora). Desligar a opção: para onde está e todos descem.
- Aliados na escolta estão em `seated/boarding/dismounting`: fora do catch-up, do follow e do
  combate (como no carro do jogador). Referências revalidadas por endereço + conjunto vivo
  (a varredura por tag agora inclui `MafiaAlliesEscort`) + nome.

### Verificado (estaticamente)
- Funções no SDK (`H13Vehicles.hpp`): `FollowSplinePath`, `StopFollowingSplinePath`,
  `IsFollowingSpline`, `StartEngine`, `SetAIStyle`, `SetAISpeedLimit`, `SetBrake`, `SetHandbrake`,
  `GetHealthRatio`, `IsPlayerInVehicle`, `EnterSeat`, `IsDriverSeat`; `Engine.hpp`:
  `WasRecentlyRendered`, `AddComponentByClass`, `SetSplinePoints`. Todas usadas ao vivo por
  MafiaPolice/MafiaTraffic/MafiaVehicleDamage, menos `WasRecentlyRendered` (só pcall no MVD).
- Conflitos entre mods: MafiaCarTheft recusa carro com tag fora de `LivingWorld/MafiaTraffic`
  (a escolta não é roubável pelo mod); MafiaTraffic/MafiaPolice só adotam/destroem carros com as
  tags deles; MafiaVehicleDamage trata a escolta como carro comum (dano/fogo normais).
- **Conflito conhecido (não editado)**: `scriptedVehicleNear` do MafiaTraffic considera "sequência
  de missão" qualquer veículo sem a tag dele seguindo spline a < 250 m, **só em modo missão**. Com
  "Em missões" ligado nos aliados, a escolta suspenderia o tráfego ali. Correção de uma linha do
  lado dele: `if v:ActorHasTag(FName("MafiaAlliesEscort")) then return false end`.

### Não verificado (riscos)
- **Maior risco**: `EnterSeat` de um NPC teleportado na hora para a lateral (mesmo tick) e o
  motorista NPC dirigindo por `FollowSplinePath` um carro que nasceu vazio (a viatura do MafiaPolice
  faz isso, mas com o spawn da equipe ao lado). Se o carro não andar com o aliado no banco do
  motorista, nada mais funciona — conferir no log "escolta: seguindo" e no movimento.
- `K2_TeleportTo` num `H13Vehicle` com passageiros (reposição): não testado; recusa é logada.
- Ré com `bReverseDriving` num spline curto para trás: semântica não medida.
- Altura do spawn (ponto do rastro = centro do carro do jogador + 30 cm).
- Estilo Racing com `canHit=false` perto do jogador: pode ser brusco; trocar `EscortAIStyle` para 0.
- Estacionar a 10 m atrás quando o jogador já está a pé atrás do carro: a parada por 8 m de
  folga evita atropelar, mas pode parar longe.

## Bug 2026-11-28: aliados só olhando a polícia (facção desconhecida)

Verificado ao vivo pela ponte (canal x), sem mexer no jogo além dos próprios aliados:
- `Status()`: 165 engajamentos, `aware=3 stim=3 team=true report=true`. A detecção e as
  chamadas funcionavam; a IA nativa é que não atacava.
- Aliados (`BP_Bandit_*`, def `Bandits`) com time 0 (o do jogador), mas
  `H13AIFunctionLibrary:GetTeamAttitude(aliado, jogador) = 1` (neutro).
- `ANeroAINPCController.FactionName = "Player"` depois de `SetFactionOfAgent(ch, 0)`. A tabela
  do `NeroFactionSubsystem` usa a chave **"PlayerFaction"**; `GetAttitudeTowards("Player", *)`
  = 1 com todo mundo (Carabinieri inclusive). Facção desconhecida = neutra = só olha.
- `SetFactionOfAgent(ch, 1)` grava `"TorrisiClan"`, cuja linha é igual à de PlayerFaction
  (jogador 0, Carabinieri 2, Bandits 2, Spadaro 2, Galente 1, Labor 1). Ao vivo: aliado ->
  jogador passou de 1 para 0.

Correção: `CONFIG.GangFaction = 1` em `setupMember`, `engageEnemy` e na defesa nativa forçada.
Remendo ao vivo na sessão aberta: `MafiaAllies.Config.PlayerFaction = 1` + facção 1 nos 3
aliados. **Não verificado ainda**: que eles atiram na polícia num tiroteio real; e se a
polícia passa a atacar a gangue sem o jogador estar procurado (Carabinieri -> Torrisi = 2,
igual a Carabinieri -> PlayerFaction).

Matriz `GetAttitudeTowards` lida ao vivo (0 amigo, 1 neutro, 2 hostil), linha -> coluna
(Player, Torrisi, Spadaro, Galente, Carabinieri, Bandits, Labor):
PlayerFaction 0 0 2 1 2 2 1 | TorrisiClan 0 0 2 1 2 2 1 | SpadaroClan 2 2 0 2 1 1 1 |
GalenteFamily 0 1 2 0 1 2 2 | Carabinieri 2 2 1 2 0 2 2 | Bandits 2 2 1 2 2 0 2 | Labor 1 1 1 1 1 1 0.

## Bug 2026-11-28 (2): gangue parada no tiroteio com a polícia

- **MafiaAI pegava os aliados** (filtro por classe `Bandit`, sem excluir a gangue): o aliado
  segue e vê o jogador, contava como "contato", e a reaquisição chamava
  `SetAgentToFullyAwareForTarget(aliado, JOGADOR)` — o alvo de combate virava o jogador amigo
  (aliado só encarava) e a busca o mandava para a LKP do jogador. Correção no MafiaAI:
  `isGangMember` (tags `MafiaAlliesMember`/`MafiaAllies`) fora da varredura.
- **Postura defensiva não reagia ao confronto iniciado pelo jogador** (tiro do jogador só conta
  na agressiva; NPC só conta se atirar a <= 40 m do jogador ou se a vida cair). Novo
  `policeAssistScan`: com `MafiaPolice.GetLevel() >= PoliceAssistLevel` (2), a cada 2 s, a pé,
  engaja o policial vivo mais próximo a até 40 m (`PoliceClassWords`), em qualquer postura.
- `nearestHostileNPC` agora ignora NPC morto (`charAlive`).
- Estado ao vivo antes do crash: 3 aliados vivos, Torrisi, atitude 0, seguindo a 2-10 m, sem
  tags de outros mods; nenhum fugia.

**Crash 2026-11-28 01:04 causado pela sonda de diagnóstico, não pelos mods:** um ouvinte
`shots_fired` instalado pela ponte chamou `sh.Controller`/`GetTeamAttitude` dentro do callback
(que roda no hook AggregateHits). `pcall` não pega access violation. Regra: sonda pela ponte
nunca toca UObject dentro de callback de hook/barramento; só copia números e lê no tick.
