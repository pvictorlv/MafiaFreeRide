# Sondas para o MafiaJobs (2026-11-28, 18:31–18:48)

Sessão ao vivo pedida em `notes/jobs.md` (decisão 4). Jogo aberto pela Steam (`-applaunch 1941540`),
auto-freeride no NeroWorld em 71 s, build 24975580. Ponte no canal **f** (estado MafiaDevTools,
biblioteca própria em `_G.JP`) e **y** só para ler/desligar APIs de mods. Nenhum fonte em `mods/lua/`
foi editado. **Nenhum crash.** O jogador morreu 3 vezes (polícia nativa e bandido), sem queda do jogo.
MafiaPolice desligado em tempo de execução durante os testes (`_G.MafiaPolice.SetEnabled(false)`, não
grava o ini) e religado antes do fim. **Jogo fechado** no fim por `KismetSystemLibrary:QuitGame`;
`bridge/player.lock` removido.

| # | Sonda | Resultado |
|---|---|---|
| 1 | Quem matou (tiro) | **PROVADO** |
| 1 | Quem matou (corpo a corpo) | **FALHOU** (o soco por ability não causou dano) |
| 1 | Civil morre com soco? | **Não** (estático + leitura ao vivo) |
| 2 | Capangas hostis | **PROVADO** (ataca sem provocação; segura posto com pausa) |
| 3 | Mãos para cima | **PROVADO** sem mira; **FALHOU** sob mira (pânico do MCC instalado sobrescreve) |
| 4 | Mira do jogador num NPC específico | **PROVADO** |
| 5 | NPC motorista | **PROVADO** |
| 6 | Táxi | **PROVADO** |
| 7 | Coordenadas | táxi e taverna **PROVADOS**; barbeiro **candidato** (loja genérica) |

## 1. Quem matou

**Hooks que funcionam** (UFunctions ligadas aos delegates `OnDeathByHit`/`OnDeath` do
`UH13HealthComponent`; o delegate em si não é hookável):

```lua
RegisterHook('/Script/H13DamageReactions.H13DeathReactionsComponent:OnCharacterDeathByHit', fn)
-- params: self, HealthComponent, Instigator, Source, HitResult, GameplayEffectTags
RegisterHook('/Script/H13DamageReactions.H13DeathReactionsComponent:OnCharacterDeath', fn)
-- params: self, HealthComponent, Instigator, GameplayEffectTags
RegisterHook('/Script/Nero.NeroEnemyTelemetryComponent:OnCharacterDeathByHit', fn) -- só inimigos
```
Morto = `HealthComponent:get():GetOwner()`. Tags: `tags:get().GameplayTags:ForEach(... e:get().TagName:ToString())`.
`NeroDeadBodyCleanUpSubsystem:OnCharacterDied` **não disparou** (não passa por ProcessEvent).
O `DeathReactions` dispara também na morte do **jogador** (filtrar o dono).

**Evidência (UE4SS.log), Bandit morto a tiro pelo jogador:**
```
18:38:41.4025 [JobsProbe] DeathReactions DeathByHit: morto=BP_Bandit_Pistolero_C_2147418799 instigador=NeroPlayerState_2147430139 fonte=BP_Carusu_C_2147429608 tags=[DamageType.Bullet,Hitreact.Fullbody.Light]
18:38:41.4080 [JobsProbe] EnemyTelemetry DeathByHit: (igual)
```
**Atenção:** no tiro do jogador o `Instigator` é o **`NeroPlayerState`**, não o pawn; o pawn vem em
`Source`. Teste: `Source == jogador` ou `Instigator == PlayerController.PlayerState`. Quando um NPC
mata, instigador = fonte = o NPC (`BP_Carabinieri_Pistolero_C_...`, `BP_Bandit_Pistolero_C_...`).
Vida do Bandit Pistolero: 5,0 (`NeroHealthComponent:GetHealth()`); dois acertos de M1911 (5 → 3 → 0).

**Como o tiro foi dado sem teclado:** `PlayerController:SetControlRotation(FindLookAtRotation(cam, alvo+Z30))`,
`ASC:TryActivateAbilityByClass(GA_EquipAny_Aim)` (ou `GA_Aim` se já sacada) e
`TryActivateAbilityByClass(/Game/Nero/Abilities/Weapons/GA_FireWeapon.GA_FireWeapon_C)`; acertos lidos
no hook `NeroGAFireWeapon:AggregateHits` (`HitActors`, `bFiredByPlayer`). Perto da praça inicial os
tiros batiam em `BPP_PLA_CarusuAp_House_01_*` (a saída da arma fica atrás de parede mesmo com
`LineOfSightTo` da câmera = true); na estrada 22 m abaixo deu certo.

**Corpo a corpo: FALHOU.** `GA_Melee_Fists` (`/Game/Nero/Abilities/Melee/GA_Melee_Fists.GA_Melee_Fists_C`)
ativou (`true`) 14 vezes com o Bandit a 1,1 m na frente, depois de `GA_HolsterItem`, e a vida ficou
em 5,0; nenhum hook de morte. Provável: o combo precisa de alvo do targeting (camada
`Nero.TargetingLayers.CQC`) ou de input real. Não verificado com o jogador socando de verdade:
**o teste fica para o usuário** (socar um Bandit até morrer e ler a linha `DeathByHit` — as tags de
dano de soco são desconhecidas; esperado `DamageType.Melee*`).

**Civil com soco: não morre.** `ANeroCivilianCharacter` não tem `NeroHealthComponent`,
`H13HealthComponent` nem `H13DeathReactionsComponent` (lido ao vivo em `BP_CivilianMale_C_2147389657`:
`sem NeroHealthComponent`, `DeathReactions nil`, `H13Health nil`). A morte de civil é do
MafiaCivilianCombat (tiro via `AggregateHits`, atropelamento); ele não trata soco. Para "devedor
apanha", o mod precisa detectar o soco por conta própria (risco R6 continua).

## 2. Capangas hostis

- `BP_Spawner_Char_Bandit_Pistolero_C` gera `BP_Bandit_Pistolero_C` armado (revólver), controller
  `BP_NeroNPCAIController_C`, `GetTeamAttitude(ctrl, jogador) = 2` já de fábrica.
- **Ataca sem provocação**: o primeiro Bandit (sem pausa) ganhou `AI.Awareness.ForceHostile`,
  `H13.AI.Human.Combat.Hostile` e atirou ~3 s depois de nascer, antes de qualquer tiro do jogador
  (`18:35:01 [MafiaCivilianCombat] tiro de NPC (BP_Bandit_Pistolero_C_2147465917)`; primeiro tiro do
  jogador 18:35:14). O MafiaAI não registrou nada; a hostilidade é nativa.
- **Segura posto**: `controller:AddBrainPauseTag(FName('JobsProbe_Hold'), pawn, true)` + `StopMovement()`
  aplicado na adoção (500 ms após o spawn): ficou `H13.AI.Human.NonCombat.Calm`, sem `Combat.Hostile`,
  10–20 s a 12–15 m do jogador. **Mas** ao ser agredido (tiro/soco) o pausado reage e atira: o
  bandit4 pausado matou o jogador (`18:39:51 DeathByHit: morto=BP_Carusu... instigador=BP_Bandit_Pistolero_C_2147399217`).
- **Ativar sob comando** (MafiosiGuard, que nasce como `BP_Carabinieri_Pistolero_C`):
  ```lua
  c:RemoveBrainPauseTag(FName('JobsProbe_Hold'))
  NeroAIFunctionLibrary:SetFactionOfAgent(pawn, 5)
  NeroAIFunctionLibrary:SetAgentToFullyAwareForTarget(pawn, jogador, {}, false, false)
  ```
  Ativado 18:40:53.9 → primeiro tiro 18:40:54.9 (`tiro de NPC (BP_Carabinieri_Pistolero_C_2147383588)`);
  tags depois: `AI.Awareness.ForceHostile, AI.Awareness.DecayBlocked, H13.AI.Human.Combat.Hostile,
  Character.WeaponUnholstered, Character.Sprinting`. `ManuallyAddStimulus` não foi necessário (não testado).
- Cuidado: MafiaAI trata qualquer classe com "Bandit"/"Carabinieri" sem tag de aliado como agente
  (`MafiaAI main.lua ~486`); nesta sessão não interferiu, mas capangas do MafiaJobs devem ter tag própria.
- Tiros na cidade chamam a polícia **nativa** (Carabinieri do jogo mataram o jogador 2 vezes com o
  MafiaPolice desligado).

## 3. Mãos para cima (civil)

- `GA_Surrender` no ASC do civil: `TryActivateAbilityByClass` = **false** (não concedida).
- **Funciona**: `AddBrainPauseTag(FName(...), civ, true)` + `StopMovement()`, depois
  `civ.Mesh:GetAnimInstance():Montage_Play(AM_Sc_Ch_DLC02_GamblersThreatened_StandHandsUp_01_Scared, 1.0, 0, 0.0, true)`
  → 8,47 s, `GetCurrentActiveMontage()` confirma; depois `..._StandHandsUp_01_Idle` (5,0 s, não faz
  loop: relançar quando `GetCurrentActiveMontage()` volta nil). `ABP_H13Character_Civilian_C` aceita,
  em civil masculino e feminino. Caminho completo:
  `/Game/Nero/Anims/Script/Chapter/Montages/DLC02/GamblersThreatened/AM_Sc_Ch_DLC02_GamblersThreatened_StandHandsUp_01_Scared.AM_...Scared`.
- **Sob mira, o MCC instalado sobrescreve**: `18:43:17 [MafiaCivilianCombat] civil ameaçado (medo): BP_CivilianMale_C_2147373314`
  e a montage virou `AM_Civ_Male_Panic_01_Idle`; relançar o Idle durou < 4 s (o `GA_PanicInPlace`
  retoma). A tag de ator `MFR_Scripted` foi posta, mas o bundle instalado **não tem** o contrato
  (`grep MFR_Scripted` = 0 no `civilian_combat.lua` do jogo; só existe no fonte em edição). Retestar
  depois do build.
- Civil de multidão é reciclado: um civil guardado ficou com `Mesh = None` e 105 m longe segundos
  depois. Não guardar civil ambiente; para o devedor, usar NPC do próprio spawner do mod.

## 4. Mira do jogador num NPC específico

O gatilho do MCC (`checkThreats`) funcionou com mira real (`GA_Aim`): `Character.Aiming` +
`Character.WeaponUnholstered` presentes, e o MCC escolheu **o civil certo** pelo cone da câmera (7°,
15 m, civil precisa estar olhando o jogador, `THREAT_NPC_FOV_DEG` 75°): log acima. Na primeira
tentativa o civil estava de costas e nada aconteceu (esperado pela regra de FOV). O evento
`civilian_threatened {victim, ...}` no barramento carrega o NPC: é por ele que o MafiaJobs sabe QUEM
foi ameaçado (não chamar métodos no `victim` dentro do callback).

## 5. NPC motorista

```lua
seat = car:GetVehicleSeatsComponent():GetSeat(0); seat:EnterSeat(npc)      -- instantâneo
holder = World:SpawnActor(/Script/Engine.Actor); sp = holder:AddComponentByClass(SplineComponent, false, MakeTransform(0,0,1), false)
sp:SetSplinePoints(pontos, 1, true)
car:StartEngine(true); car:SetAIStyle(0); car:SetAISpeedLimit(1500); car:SetBrake(0); car:SetHandbrake(0)
car:FollowSplinePath(sp, 1, true, true, false, false)
```
Civil `BP_Spawner_Char_Civ_Townsfolk_Regular_Male` num `BP_Dufort30` (spawner do jogo):
`SeatedCharacter(0)=BP_CivilianMale_C_2147360255`; +2 s 1 m, +6 s 17 m, **+12 s 60 m a 1144 cm/s**,
motorista no banco o tempo todo. Pontos em linha reta pela estrada (o MafiaTraffic estava com 0 ruas
depois da recarga do mundo). Fuga = mesma chamada com pontos afastando-se do jogador.

## 6. Táxi

`World:SpawnActor(LoadAsset('/Game/Nero/Vehicles/ShubertSix/BP_ShubertSixTaxi.BP_ShubertSixTaxi_C'), loc, rot)`
assenta e fica parado (+5 s: pitch 2,1, roll 1,3, vel 0). Jogador posto no banco com
`GetSeat(0):EnterSeat(jogador)`: `GetAttachParentActor()` = `BP_ShubertSixTaxi_C_...`,
`GetClass():GetFName()` = **`BP_ShubertSixTaxi_C`**, `IsPlayerInVehicle()` = true, tags
`Character.Vehicle.Driving, Character.Mounted.Vehicle`, motor ligado. Dirigir com teclado não foi
testado aqui (a garagem já verificou "dirigível", `notes/garage.md`). Saída:
`Default__NeroVehicleDismountAsyncAction:DismountCharacterFromVehicle(p, p, true, true):Activate()`.

## 7. Coordenadas (cm, posição do jogador em pé = centro da cápsula)

| Uso | X | Y | Z | Yaw | Nota |
|---|---|---|---|---|---|
| Ponto de táxi (jogador) | -7592 | -57028 | 15579 | -125 | estrada da garagem de San Celeste (LivingWorldSpline), 30 m adiante do `spawn` da garagem; o NPC motorista passou por aqui |
| Ponto de táxi (carro parado) | -7843 | -57825 | 15567 | -125 | táxi assentado de verdade, 2,5 m para a direita da faixa |
| Taverna (Cobrança, oste) | -45526 | 141561 | 256 | 41 | Galante Bar, Porto Almaro, de frente para a porta `BP_Door_GalanteBar_01_a_C` (-45338, 141726, 169); o MafiaInteriors abre o interior e põe gente lá |
| Barbeiro (Assassinatos) — candidato | -3227 | -52437 | 15589 | 0 | sob a placa de loja `BP_SignShop_Hanging_01_g` (-3054, -52537, 15735), 31 m da praça de San Celeste |

Não existe barbearia nos assets (nenhum `Barber`/`Barbiere`/`Haircut`). O mapa lista um
**"Bar Caffè Ginevra"** (`IconCategory` 7), mas sem posição: X/Y do `MapIconsCache` só são preenchidos
quando o mapa é aberto, e o MafiaMapMarkers estava sem calibração. Alternativa para o barbeiro: o
usuário abre o mapa, depois `_G.MafiaMapMarkers.Calibrate()` e ler o ícone.

## Crashes e regras

- Nenhum crash. Três mortes do jogador; depois de cada uma as referências (`JP.b1/b3/b4`) foram
  zeradas antes de qualquer novo uso (memória `ponte-nao-tocar-uobject-guardado`).
- Sem `FindAllOf`/`StaticFindObject`/`LoadAsset` em tick ou hook; `FindFirstOf('PauseMenuMapTabController')`
  e `GetAllActorsOfClass` só em comandos pontuais. Nenhuma string crua em `FName`; nenhum struct
  complexo montado à mão.
- Atores de teste destruídos (guard1, motorista, carro, spline, táxis). Os Bandits 1/3/4 ficaram para
  a recarga do mundo (o jogador morreu antes da limpeza).
- Fora das sondas, no log: `18:42:21 [MafiaGarage] apagado: Dufort 30 #1 (g1)` e
  `[MafiaEconomy] +680 Dinari`; nenhum comando desta sessão chamou garagem ou economia; a causa
  não foi investigada. Vale olhar.

Scripts da sessão (temporários): pasta `probes\` no scratchpad da sessão (`00_lib.lua`,
`03_handsup.lua`, `05_driver.lua`).
