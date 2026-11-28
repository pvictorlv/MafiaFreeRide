# Civilian combat (MafiaCivilianCombat)

Mod: `mods/lua/MafiaCivilianCombat/Scripts/main.lua` (+ `enabled.txt`). Arquivo único. Só usa
`require("UEHelpers")` (do UE4SS), sem módulos próprios. Funciona por `dofile` dentro do `MafiaFreeRide`.

- **Ctrl+F11** liga/desliga. Começa ligado.
- Só age com o data layer `/Game/Nero/Maps/DataLayers/Plotline/FreeRide` em `Activated` (2).
  Verificado: vale 2 no Free Ride.
- Loop de 250 ms. Nenhum `FindAllOf`/`FindFirstOf` em loop ou hook. As consultas usam
  `GameplayStatics:GetAllActorsOfClass` (retorna uma tabela de params, cada um lido com `:get()`),
  `SubsystemBlueprintLibrary:GetWorldSubsystem` e `Controller:GetComponentByClass`.
- `UEHelpers.GetPlayer/GetWorld` são chamados pela tabela em cada uso, então valem as versões do `MafiaFreeRide`.

## API pública `_G.MCC_API`
| Função | O que faz |
|---|---|
| `fleeFrom(civCharacter, threatLoc{X,Y,Z}) -> bool` | Pânico com fuga (ver abaixo). `true` só se uma perna pelo navmesh foi aceita. Com `false`, use outro fallback. O tick do mod continua tentando novas pernas para esse civil. |
| `panicAround(loc, radius, exceptPath) -> n` | `fleeFrom` para todos os civis no raio (máx. `FLEE_MAX_CIVS`). |
| `panicCivilian(civilController) -> bool` | Só `ForceToPanic` (estado de pânico do jogo, sem fuga garantida). |
| `killCivilian(civ, fromLoc, isHead, velocity, causeText)` | Morte: pausa a IA, toca montage (se houver `fromLoc` e não houver `velocity`), depois ragdoll. Com `velocity`, aplica essa velocidade ao ragdoll. |
| `suspendCivilianFreeze(seconds)` | Sobe `H13.CivFreeze.IgnoreDist` e restaura sozinho no fim, mesmo sem o loop do mod. |
| `drawWeaponAndAim(pawn, targetActor) -> ok, motivo` | Saca a arma e mira no alvo usando abilities nativas (`GA_EquipAny_Aim`/`GA_UnholsterItem`/`GA_Aim`); fallback visual `AM_hero_1h_alert_unholster`. **Muda a câmera: o chamador precisa da trava `bridge/player.lock`.** Usada pelo roubo de carro com gente dentro. `ok=true` = já armado ou ability aceitou o pedido (o tag `Character.Aiming` pode entrar ~0,7 s depois do unholster); `false` = trocando arma/sem ASC/abilities recusadas/no veículo. |

As pernas de fuga encadeadas dependem do tick do mod (`updateFlee`). Chamado de fora, sem o mod
rodando, `fleeFrom` faz só a 1ª perna.

## 1. Arma fora de combate
**Causa** (verificado ao vivo): as "zonas seguras" são `ANeroZoningVolume` (Nero.hpp, `PlayerBlockedVerbs`
@0x2F8, `CharacterGameplayTags` @0x2D8, `ZoneStructuralTag` @0x2D0).
- Com o jogador perto, 6 volumes: 3 com `DA_VerbGroup_NonCombatZone` e 1 com `DA_VerbGroup_SafeZone` +
  `Ability.Blocked.Combat, Ability.Blocked.Climb` (structural `Nero.Space.CivilianExterior`).
- Ao entrar, o BP chama `BPFL_VerbGroups.Block Player Verb Group`. Isso deixa nos *blocked ability tags* do ASC
  `Ability.Fire, Aim, Unholster, EquipShort, EquipLong, Reload, Melee, WeaponMenu...` e põe a tag solta
  `Ability.Blocked.Combat` (bloqueio de ativação em `GA_UnholsterItem`, `GA_FireWeapon`, `GA_EquipAny_Aim`,
  `GA_ReloadWeapon`).
- Não existe `GE_BlockCombat` ativo no Free Ride. Lista de efeitos lida com
  `GetActiveEffectsWithAllTags` + `GetGameplayEffectFromActiveEffectHandle`.

**Solução:**
- `SetActorEnableCollision(false)` nos volumes que bloqueiam combate (restaurado ao desligar ou sair do
  Free Ride; reescaneado a cada 2 s, porque volumes entram por streaming).
- Se o jogador já estiver bloqueado, chama as funções do próprio jogo
  `BPFL_AbilityUtility.UnblockPlayerCombat` e `UnblockAllPlayerAbilities`
  (`/Game/Nero/Core/Abilities/BPFL_AbilityUtility.Default__BPFL_AbilityUtility_C`, contexto = pawn).
  Isso só acontece quando o bloqueio está presente e o jogador não está trocando de arma.
- Verificado:
  - `UnblockPlayerCombat` tira a tag.
  - `UnblockAllPlayerAbilities` (2 chamadas, porque há contagem) libera Fire/Aim/Unholster.
  - O usuário sacou e atirou no Free Ride.

**Mira travada em civil:** `UNeroPlayerAimComponent` (o BP fica no controller,
`BP_PlayerAimComponent`). Campos `InnocentDistanceCheck` @0x3D4 (60000) e `InnocentClassTypes` @0x3E0
(`[H13Animal, Character]`), `AimTraceChannel` @0x3D8 = 14.
- O mod zera a distância e esvazia o array com `Empty()`.
- Verificado pelo usuário: depois disso mirou e atirou no civil.
- Só a distância é restaurada; o array volta ao recarregar o mapa.

**Arma:** o jogador já tinha a M1911 no Free Ride (`Weapon.Ranged.Short.Pistol.M1911`). A entrega de arma
não foi necessária e foi removida. Se precisar: `BPFL_AbilityUtility.AddItemToInventory(Character, ItemTag, ...)`
ou `BP_NeroInventoryComponent.SpawnItemAndAddToInventory(Class)`; existe `BP_Freeride_SemiAutoPistol`.

## 2. Civil não morria
- `ANeroCivilianCharacter : AH13CharacterBase`, e não `ANeroCharacter`. Não tem `NeroHealthComponent`,
  `H13HitReactionsComponent` nem `H13DeathReactionsComponent`.
- `BP_CivilianBase` só adiciona outfit, significância e percepção. `GE_Civilian` = `Nero.Civilian`.
  As abilities padrão (`DA_CivilianDefaultGrantedAbilities`) não incluem morte.
- O tiro detecta o civil. Hook (pré) em `/Script/Nero.NeroGAFireWeapon:AggregateHits` (native, flags 0x4020401).
  Verificado: `HitActors` traz `BP_CivilianFemale_C_...`, `bFiredByPlayer=true`, `ShotStart`/`ShotEnd`.
- **Morte:**
  - `AH13AIControllerBase:AddBrainPauseTag("MCC_Dead", civ, true)` + `StopMovement`.
  - `PlayAnimMontage` de `/Game/Nero/Anims/Game/Male/Shared/Death/AM_male_1h_alert_death_fatal_{f,b,l,r}_{chest,head}`,
    escolhida pelo lado do tiro e pela cabeça. Atenção: a pasta é `Death`, com maiúscula; carregar com `LoadAsset` pelo caminho completo.
  - Depois de 35% da montage (máx. 1,8 s), `AH13CharacterBase:EnableRagdoll("pelvis","Ragdoll")`, os mesmos nomes de `GA_Death`.
  - Verificado ao vivo:
    - Ragdoll ligado em civil feminino e masculino.
    - A montage tocou em civil masculino (5,07 s, `ABP_H13Character_Civilian` aceita).
    - Log real do mod com o usuário atirando: "civil morto (tiro) ... montage 3.47s".
    - O usuário confirmou: o civil caiu morto e os outros fugiram.
- **Sangue / impacto de carne:**
  - A malha do civil é `NoCollision` (`H13BatchedSkeletalMeshComponent`), então o tiro acertava o capsule e
    saía "como numa parede".
  - O mod liga `QueryOnly` na malha, bloqueio no canal 14 na malha e ignore no canal 14 no capsule.
  - Verificado num tiro simulado: hit em `CharacterMesh0`, bone `spine_04`, `PM_Flesh_01_a1`. O sistema
    nativo de impacto usa o material de carne, e o osso permite headshot por bone (`head`/`neck`).
  - A significância volta a desligar a colisão da malha de civis fora da tela; o mod reaplica a cada 1 s.
  - Não verificado a olho: o FX de sangue em si. Poça ou decal de morte não existe para civis: falta
    `BP_BloodWaterDirtComponent` e a ability de morte com sangramento. Limitação.

## 3. Pânico e fuga
**Por que civis "congelam"** (verificado):
- (a) O freeze de significância dos civis: `UNeroSignificanceCalculatorCivilians`, CVars
  `H13.CivFreeze.Enable=1`, `IgnoreDist=1000`, `TriggerDist=7000`, `RenderTime=3`. Com o padrão,
  `MoveToLocation` era aceito mas o civil ficava parado. Com IgnoreDist alto, ele andou. `Enable 0` não
  descongela quem já está congelado.
- (b) Navmesh só perto do jogador (invokers): destino a 25 m deu caminho -1, a 10 m deu válido. Com o
  destino fora do navmesh, `MoveToLocation` retorna 0 (Failed).
- (c) Civis em WorldInteraction ou já em pânico ficam parados com `ForceToPanic` sozinho. `bShouldRunAway`
  no blackboard não muda nada.

**`fleeFrom`:**
1. `ForceToPanic(true,false)`, para o estado e as animações de pânico do jogo.
2. `H13.CivFreeze.IgnoreDist 12000` enquanto houver fuga (restaurado depois, verificado de volta a 1000).
3. Pernas de fuga de 14/9/5/3 m, em leque de 8 direções (0, ±45, ±90, ±135, 180°) a partir da direção
   ameaça→civil. Com a ameaça a menos de 50 cm, usa a direção para trás do civil.
4. Cada destino é validado com `NavigationSystemV1:FindPathToLocationSynchronously`: válido, não parcial e
   comprimento > 50% da perna.
5. Depois, `MoveToLocation(dest,100,false,true,true,false,nil,true)`. Retorno 2 = aceito.
6. O tick encadeia pernas quando `GetMoveStatus()==0`, até 6 pernas ou 25 s.

Verificado:
- Após o tiro do usuário, 6 civis fugiram a 365–500 cm/s, inclusive civis que estavam em WorldInteraction.
- Ameaça a 0,8–1 m de um civil no navmesh (caso do motorista roubado), a 23 m do jogador: andou 8,3 m em
  5 s e encadeou pernas.

Limitações:
- Civil fora do navmesh (ex.: em cima de um degrau ou de um banco de WorldInteraction) não acha caminho.
  A perna reta de fallback é aceita mas ele não sai do lugar (o modo `NavWalking` é forçado), por isso
  `fleeFrom` devolve `false` nesse caso.
- Civil a mais de ~40 m do jogador às vezes não anda, mesmo com IgnoreDist alto.

## 4. Atropelamento
- O toque de carro não passa pelo `H13AIFunctionLibrary:ReportTouchEvent`. Hook de log: só veio toque a pé,
  com o jogador como instigador. `NeroAIFunctionLibrary:SendReactionEvent` não disparou em 150 s.
- O hook fica no mod como caminho extra: instigador `H13Vehicle` acima de 20 km/h mata.
- **Detecção própria** (a cada 250 ms): para cada `H13Vehicle` a até 80 m do jogador e acima de
  `RUNOVER_MIN_KMH` (20), testa o segmento percorrido desde o tick anterior contra cada civil
  (raio 2,2 m, |dz| < 2,5 m). Pega também o trânsito (`RUNOVER_ANY_VEHICLE`).
- A morte usa ragdoll com 60% da velocidade do carro + Z 150 e faz pânico em volta.
- **Teste meu:**
  - Não consegui mover um carro estacionado pela ponte. `StartEngine/SetGear/SetPower/SetBrake(0)` e
    `SetPhysicsLinearVelocity` repetido são amortecidos pela simulação do veículo sem motorista (no máx.
    ~10 km/h por rolagem).
  - Verifiquei o efeito da morte por atropelamento: `killCivilian` com a velocidade de 40 km/h jogou a
    pélvis 6,5 m, `IsRagdollActivated=true`, 1 civil em pânico.
  - **Não verificado:** a detecção com um carro de verdade andando.

## Outros achados
- Disparo simulado: `ASC:TryActivateAbilityByClass(GA_FireWeapon_C, true)` atira de verdade.
  `NeroShootingComponent:SetShotOverrideTargetActor` / `SetShotOverridePosAndDir` não mudaram o alvo nos
  testes; girar o controller com `SetControlRotation` funcionou.
- Civis fora da tela ficam com colisão do capsule 0 (tiro passa direto). Com a malha ligada pelo mod, isso
  deixa de importar.
- Abilities de morte do jogador/NPC: `GA_Death*` usa `pelvis`/`Ragdoll`, `Event.Death`, `Character.Death`.
  Não foram usadas porque o civil não tem os componentes.

## Crashes do jogo envolvendo este trabalho
- 18:30: `RemoveLooseGameplayTags` com `FGameplayTagContainer` montado à mão. Substituído por `UnblockPlayerCombat`.
- 18:46: `FindAllOf` em hook/loop do núcleo temporário. Substituído por `GetAllActorsOfClass`.

## Teste manual
1. Free Ride, sacar a pistola numa praça com civis.
   Esperado: saca e mira sem trava, inclusive apontando para civil.
2. Atirar no peito de um civil.
   Esperado: impacto de carne, montage de morte e ragdoll. Os civis em volta (35 m) gritam ou entram em
   pânico e correm em pernas sucessivas.
3. Tiro na cabeça: mata com montage de cabeça.
4. Atirar para o alto: civis próximos fogem.
5. Dirigir a mais de 20 km/h contra um civil: ragdoll arremessado, e os próximos fogem.
   (Não verificado com carro real.)
6. Ctrl+F11 desliga: zonas e mira voltam ao normal.
   No log: `[MafiaCivilianCombat] inativo`.


## Rodada 2 (integração MafiaFreeRide, canal y)

Teclas: **Ctrl+F11** liga/desliga; **E** olhando para um civil morto (pélvis a até 3,5 m, cone de 30° da
câmera) saqueia. O E é compartilhado com o roubo de carro: cada handler ignora o que não é dele.

### API `_G.MCC_API` (estável)
| Função | Contrato |
|---|---|
| `fleeFrom(civ, threatLoc)` | true = fugiu ou vai fugir (estado passageiro, novas tentativas em 0,4–4 s); false = não vai fugir (morto, de missão, inválido) |
| `isFleeing(civ)` | true se a fuga está andando (perna pelo navmesh aceita) |
| `panicAround(loc, radius, exceptPath)` | fuga para civis a pé no raio (ignora quem está em veículo) |
| `panicCivilian(ctrl)`, `killCivilian(civ, from, isHead, velocity, cause)`, `suspendCivilianFreeze(s)` | como antes |
| `threatenCivilian(civ, fromLoc)` | medo/fuga de um civil (usado pela mira) |
| `lootLookedAtBody()` | saque (usado pela tecla E) |

### Eventos `_G.MFR` (verificados com ouvinte temporário)
- `shots_fired {location}`: todo disparo do jogador (hook `AggregateHits`, `bFiredByPlayer`). Verificado com
  disparo simulado (`ASC:TryActivateAbilityByClass(GA_FireWeapon_C)`).
- `civilian_killed {victim, cause="shot"|"runover", location}`: verificado (cause=runover).
- `civilian_threatened {victim, location}`: verificado; no máximo 1 vez por civil a cada 8 s.
- `victim` é UObject: o ouvinte checa `valid()` e não guarda.

### Medo ao apontar a arma
- Condição: o jogador tem `Character.Aiming` + `Character.WeaponUnholstered`, civil a até 15 m num cone de 7°
  da câmera e com `LineOfSightTo`. **A detecção pela mira não foi exercitada ao vivo** (precisa do jogador
  mirando); a reação foi.
- Reação: 35% fuga; senão `ForceToPanic(false,false)` + ability nativa `GA_PanicInPlace` (encolher de medo).
  Verificado: a ability **falha na hora** e **ativa ~1 s depois** do ForceToPanic (estado
  `H13.AI.Human.Combat.Panic` precisa entrar antes); por isso o mod ativa com 0,9 s (+0,7 s de nova tentativa),
  revalidando o civil. Resultado lido: tag `Character.Panicking`. Não há "mãos para cima" para civis.

### Saque
- Loot nativo dos inimigos: `BP_LootInteractableComponent` habilita a interação no `OnDeath` do
  `H13HealthComponent`; manda `Event.GiveLoot` e `GA_Loot_Base` usa `DT_DinariLootPresets` (linha `FreeRide`)
  e `BPFL_Economy.AddDinari`. Civis não têm `H13HealthComponent` nem `BPI_Lootable`: esse caminho não dispara.
- O mod chama a mesma economia: `BPFL_Economy.AddDinari(Amount, WorldContext, out)`, 3–25 Dinari, uma vez por
  corpo. Verificado: Dinari 5602 → 5622 (+20), segunda tentativa no mesmo corpo = 0.
- Feedback: log `[MafiaCivilianCombat] saque: +N Dinari (total T)`. Popup de HUD não verificado.

### Fuga do motorista recém-saído (bug do roubo, corrigido e verificado)
- Causa: logo após `DismountCharacterFromVehicle` o motorista segue preso ao carro (`GetAttachParentActor`
  válido) e o `MoveToLocation` falha. `fleeBlocker()` detecta isso (e sem controller / controller sem o pawn /
  movimento None) e agenda tentativas.
- Teste: 1 carro do tráfego parado, motorista descido pelo dismount nativo, ameaça a 1 m:
  t=2 s preso ao carro; t=4 s correndo 5,4 m a 473 cm/s; t=6 s a 16 m, 2 pernas pelo navmesh.
- `_G.MCC.fleeDiag[caminho]` guarda o diagnóstico da última tentativa.

### Bug do atropelamento (corrigido)
- Motoristas do tráfego eram "atropelados" pelo próprio carro (estão no segmento percorrido): vários
  "atropelado a 39 km/h" no mesmo ponto. Agora civil preso a veículo nunca é atropelado nem entra em
  `panicAround`.

### Política de missões
- `ACTIVE_IN_MISSIONS = true`; `UNBLOCK_WEAPONS_IN_MISSIONS = false` (zonas sem arma de missão são roteiro).
- `ONLY_AMBIENT_CIVILIANS` (vale sempre): só civis com `NPCSpawnDefinition` (@0x780) da família genérica
  `DA_Spawner_Char_Civ_*` sem marcas de roteiro (`nopanic`, `noreact`, `_ch0`, `_ch1`, `mission`, `story`,
  `cine`). Verificado no Free Ride: os 13 civis vivos eram dessa família (spawners `BP_Spawner_Char_Civ_*` =
  `ANeroNPCSpawner`, ou `BP_WISO*`). Personagens de missão usam definições próprias. Sem definição: não age.
- Não age sem controle do jogador (`IsInputEnabled`, `IsMoveInputIgnored`+`IsLookInputIgnored`) nem fora de
  `NeroWorld`. **Missões não testadas ao vivo.**

### Segurança e recarga
- Nenhum `StaticFindObject`/`FindObject`: tudo por caminho vem de `LoadAsset`, uma vez, em cache; falha espera
  20 s. Assets `/Game` (montages, `GA_PanicInPlace`, `BPFL_*`, data layer FreeRide) ficam fixados num
  `UObjectLibrary` no RootSet (`/Engine/Transient.MafiaCivilian_Pin_<t>`, `_G.MAFIACIVILIAN_PIN`; verificado:
  10 objetos, flag RootSet). Objeto com flag interna Unreachable (0x10000000) nunca é usado.
- Atores nunca por caminho: `GetAllActorsOfClass` + caminho como chave. `alive()` = IsValid + não
  Unreachable + não `IsActorBeingDestroyed`, imediatamente antes de cada chamada (inclusive atrasadas).
- Recarga por dofile: hooks/teclas despacham por `_G.MCC_DISPATCH`, loop cancelado por `_G.MCC.loop`.
  Estado Lua novo: `recoverFromPreviousState` restaura o CVar (verificado no log), conclui ragdoll de quem
  está no meio da montage de morte, e ao ficar inativo religa todas as zonas e a distância da mira (60000).


## Rodada 3 (saque, motorista morto no carro)

### Saque (corrigido e verificado no canal z)
- O E já funcionava (log 20:38/20:39: +18 e +21 Dinari). O usuário não percebeu por falta de aviso, e os
  critérios (cone de 30°, 2,5 m) eram apertados.
- Agora: corpo não saqueado mais próximo com pélvis (`GetSocketLocation('pelvis')`) a até `LOOT_RADIUS`
  = 3,5 m na horizontal, |dz| < `LOOT_MAX_DZ` = 2 m, num cone horizontal de 75° da câmera (colado, < 1,2 m,
  não exige direção). Vale para mortos pelo mod e para qualquer civil em ragdoll.
- Aviso na tela: UserWidget + WidgetTree + CanvasPanel + TextBlock montados em código (padrão do
  MafiaPolice), centro-baixo, "+N Dinari", some em 2,5 s (`TOAST`, `TOAST_SECONDS`).
  Verificado: Dinari 5696 → 5703, widget no viewport, texto "+7 Dinari", visível (3) e depois Collapsed (1);
  segundo saque do mesmo corpo = 0. Print da tela não foi possível (janela do jogo não estava à vista).
- `MCC_API.CONFIG` expõe a CONFIG (menu e testes).

### Motorista morto no carro (corrigido e verificado)
- Antes: ragdoll num civil preso ao assento, e o corpo voava do carro.
- Agora: civil morto preso a veículo (`GetAttachParentActor` válido) não recebe ragdoll nem mudança de
  colisão. A IA é pausada e a malha toca uma pose de morte sentado do jogo como animação única
  (`PlayAnimation(AS_hero_car_nw_death_pass_*, false)`): as AS/AM de veículo são poses de 1 quadro
  (0,033 s); como montage, o ABP do civil não segura a pose.
- Poses escolhidas por medição da cabeça no referencial do carro: `left_v6`, `left_v7`, `right_v5`,
  `right_v6`, as que mais tombam para a frente, sobre o volante. Verificado no motorista de uma Dufort
  Camionette: cabeça 33 cm à frente e 12 cm abaixo da pose de dirigir.
- `VisibilityBasedAnimTickOption = 0` na malha do morto sentado: sem isso, fora da tela a pose não é
  aplicada (visto: cabeça parada até ligar).
- Evento: `civilian_killed {..., vehicle, inVehicle=true}`. Verificado; o MafiaTraffic para o carro
  ("carro parado e abandonado (motorista morto (evento))").
- Saída do corpo: `updateSeatedBodies` (a cada 0,5 s) liga o ragdoll quando o corpo deixa de estar preso.
  **O dismount nativo (`DismountCharacterFromVehicle`) não tira o corpo morto** (fica preso; IA pausada,
  malha em pose única). `H13SeatsComponent:ExitSeatAndTeleportOut` tira (verificado: solto e em ragdoll).
  `MCC_API.isDeadInVehicle(civ)` diz quando usar esse caminho (roubo de carro).
- Recarga: `S.lastWorld` em `_G` (dofile não esquece os mortos, verificado). Estado Lua novo: civil com a
  malha em animação única é reconhecido como morto sentado (ou vira ragdoll, se já saiu do carro).
- Ragdoll parcial (só o tronco simulando, preso ao assento) não foi adotado: a malha do civil não tem
  colisão física com o carro, e ligar colisão traria o risco de explosão contra o veículo.


## Rodada 4 (ameaça a civil dentro de veículo)
- `threatenCivilian` com o civil preso a veículo (`GetAttachParentActor`) não usa medo a pé nem
  `GA_PanicInPlace`. Uma reação por carro a cada `THREAT_VEHICLE_COOLDOWN_S` (15 s).
  - Motorista (descoberto pelos assentos via `_G.CARTHEFT`), com chance `THREAT_VEHICLE_DRIVE_CHANCE` (0,6):
    `_G.MafiaTraffic.FleeVehicle(vehicle, threatLoc)` (aceita só carro do tráfego na fase "driving", com
    motorista vivo). Se a API não existir, o carro não for do tráfego ou ela recusar: ramo seguinte.
  - Sair e correr (passageiro sempre): freia o carro (`StopFollowingSplinePath`, `SetPower 0`, `SetBrake 1`,
    `SetHandbrake 1`), dismount nativo (`UNeroVehicleDismountAsyncAction`), `fleeFrom`. Se ainda estiver preso
    após `DISMOUNT_TIMEOUT_MS` (3,5 s, como o roubo): `ExitSeatAndTeleportOut`, `SetActiveState(true)`,
    movimento Walking e, se ele ficou no mesmo ponto, posiciona ao lado da porta (2,2 m do centro do carro).
  - Evento `civilian_threatened {victim, location, inVehicle=true, vehicle}` (verificado).
- Atropelamento: velocidade do carro passa a ser o mínimo entre a informada e a do deslocamento real entre
  ticks. Visto ao vivo: carro longe/dormindo informava 29 km/h parado e "atropelou" o motorista recém-tirado.
- Causa do bloqueio anterior: o jogo pausava sozinho com a janela fora de foco (resolvido pelo coordenador
  com despausa automática). Verificado ao vivo às 21:13–21:15 (`IsGamePaused` = false), pelo mesmo caminho
  da mira (`MCC_API.threatenCivilian`), em carros do tráfego andando:
  - **acelerar**: BoltModel1 a 7,4 m/s → `FleeVehicle` aceitou, o carro andou 32,6 m em 3 s;
  - **sair e correr**: Dufort30 a 9,3 m/s → freou, dismount nativo concluiu, o motorista correu 25 m em ~7,5 s.
  - Com `DISMOUNT_TIMEOUT_MS` = 3,5 s a saída forçada interrompia o dismount nativo ainda em andamento e o
    civil ficava travado (tick do ator desligado). Agora 7 s. A saída forçada continua como último recurso.
  - Logo ao lado do carro o navmesh costuma não ter caminho (carro recorta o navmesh): as primeiras pernas
    são retas (sem pathfinding) e funcionam.


## Rodada 5 (NPC "travado" em WorldInteraction + animação de saque)

### Sintoma do usuário
"Alguns NPCs ficam lockados: se estiverem interagindo um com o outro, ignoram arma, não tem como atirar
e não morrem."

### Investigação ao vivo (canal u, NeroWorld Free Ride, 22:5x)
Civil em cena sincronizada de fato, `BP_WISOPitchingHay_C` (estado `Exec` = 3), lido por propriedade
(sem `FindAllOf`, sem blackboard, sem trace):
- `BP_CivilianMale_C_2147476309`, definição `DA_Spawner_Char_Civ_Paesant_Farmer_Male` → **passa** no
  filtro `ONLY_AMBIENT_CIVILIANS` (não era o filtro).
- Tags: `WorldInteraction.Character.InWorldInteraction`, `Character.Animation.Script`,
  `Character.AnimationSequence`, `H13.AI.Human.NonCombat.Calm`; controller `BP_CivilianController_C`.
- Montage tocando: `AM_Male_PitchingHay_FidgetV1`; `brainPaused=false`; `IsRagdollActivated=false`;
  `bCanBeDamaged=true`; `IsActorBeingDestroyed=false`.
- **Não estava preso ao ator WISO** (`GetAttachParentActor` = nil). Outros dois civis estavam presos a
  atores **não-veículo** (`BP_EckhartSolitaire_C` e um cavalo `BP_MountableHorse_Base_C`).
- Colisão lida: ator com colisão true; capsule `QueryAndPhysics`, resposta ao canal 14 = **Ignore**
  (o mod deixa assim para o impacto ser na malha); malha `QueryOnly`, resposta ao canal 14 = **Block**.
- `UNeroPlayerAimComponent` não tem filtro por tag WISO nos campos do SDK; a distância/classe inocente
  já é zerada pelo mod.

Causas concretas encontradas no código do mod:
1. **Todo `GetAttachParentActor` era tratado como veículo.** Civil montado a cavalo, dockado num anchor
   de WISO ou preso a qualquer ator caía no ramo "morto sentado no carro": ganhava `inVehicle=true`, pose
   de morte de veículo e **nunca** ragdoll. Foi o que aconteceu com o civil preso a `BP_EckhartSolitaire_C`.
2. **A interação não era encerrada.** O WISO mantém o participante com a tag
   `WorldInteraction.Character.InWorldInteraction`, a montage/estado do jogo e um claim/anchor. O
   `AddBrainPauseTag` só pausa a behavior tree; a animação da interação continua e pode assumir por cima
   da montage/ragdoll de morte. O mesmo bloqueio atrapalha fuga e medo (`fleeBlocker` dizia "preso a ...").
3. **Registro do tiro dependia só da malha.** O fix de carne deixa o capsule ignorando o canal 14 e liga
   a malha. Para civil em WISO a malha skinned/batched não é uma fonte confiável de hit do tiro; o capsule
   é o componente padrão e estava com colisão. Sem um dos dois bloqueando, o tiro passa e o NPC "ignora".

Observação de método: um teste de trace com `LineTraceSingle` e `FHitResult`/structs de cor montados como
tabela Lua foi executado antes do aviso do coordenador; **é proibido pelo AGENT_BRIEF** e não deve ser
repetido (o jogo caiu depois, em `setup_member_functions`). O resultado dele não é usado como prova.
A verificação deve ser por leitura de propriedades + hook `NeroGAFireWeapon:AggregateHits`.

### Correção no mod (`main.lua`)
- `vehicleOfAttachment(civ)`: só conta `H13Vehicle` de verdade (o próprio ator, `Owner` ou attach parent).
  Usado em morte, `panicAround`, atropelamento, `isDeadInVehicle`, `updateSeatedBodies`, recuperação de
  estado e `threatenCivilian`. Montaria/anchors de WISO não são mais "banco de carro".
- `releaseInteraction(civ)` (só para civil ambiental; missão continua recusada por `isAmbientCivilian`):
  1. `UH13WorldInteractionBlueprintFunctionLibrary:GetWorldInteractionFromParticipant(civ)` (CDO nativo,
     em cache);
  2. `AH13BaseAnimSequenceWiActor:ForceParticipantOutOfSlot(civ, 5)` — `Emergency`;
  3. se ainda preso a um ator que não é veículo, `K2_DetachFromActor(1,1,1)` (KeepWorld);
  4. para a montage atual (`GetCurrentMontage`/`StopAnimMontage`) e `SetActiveState(true)`;
  5. revalida `alive()` depois de cada passo que pode despawnar o ator.
  Chamado em `killCivilian` (antes da montage/ragdoll), em `fleeFrom` e em `threatenCivilian` (ao ser
  alvejado/ameaçado), e em `fleeAttempt` quando o blocker é "preso a interação".
- `enableFleshHits`: civil com a tag de WISO (ou attach não-veículo) passa a ter o **capsule bloqueando**
  o canal 14 (e colisão do capsule religada se estiver 0); fora da interação continua capsule Ignore +
  malha Block (impacto de carne). Também religa `SetActorEnableCollision(true)` se o ator estiver sem
  colisão. Ao sair da interação, o capsule volta a ignorar o canal.
- O filtro `ONLY_AMBIENT_CIVILIANS` **não** precisou mudar: o civil em interação ao vivo tinha definição
  da família `DA_Spawner_Char_Civ_*`. NPCs de missão/roteiro continuam recusados.
- Robustez do filtro: o resultado negativo **sem definição** (`NPCSpawnDefinition` nil, ainda não
  carregada no spawn) não é mais cacheado para sempre; positivo continua cacheado e negativo com
  definição válida também (missão/roteiro). Isso cobre o caso de "alguns NPCs" que foram avaliados
  antes da definição aparecer e ficavam imunes para o resto da sessão. O alvo ao vivo tinha definição
  válida, então essa correção não foi a causa observada, mas remove o falso negativo permanente.

### Animação de saque (pedido do usuário)
- **Por que não o fluxo nativo completo (como nos policiais):** o loot de policial/inimigo depende de
  `H13HealthComponent` + `BP_LootInteractableComponent`/`BPI_Lootable` + `GA_LootBody` e do preset de
  loot (`DT_DinariLootPresets`). `ANeroCivilianCharacter` não tem `H13HealthComponent`,
  `H13HitReactionsComponent`/`H13DeathReactionsComponent` nem implementa `BPI_Lootable`; o componente
  de loot não é habilitado no OnDeath porque esse OnDeath não existe. Um mod Lua também não implementa
  uma BlueprintInterface. Dá para anexar o componente/forçar o alvo, mas é invasivo, mexe na UI de
  interação e no targeting do jogador, e não é idempotente em recarga. Por isso o caminho adotado é o
  **mesmo asset de animação nativo** + a mesma economia (`BPFL_Economy.AddDinari`), que é o que o loot
  nativo usa no fim.
- Agora `playLootAnimation(pawn)`: carrega uma vez (fixado no RootSet) o asset nativo
  `/Game/Nero/Anims/Game/Male/Hero/NW/AS_hero_nw_loot_body` (fallback
  `Am_hero_alert_idle_loot_body2`), confere a **classe** e toca no mesh do jogador:
  - `UAnimMontage` → `PlayAnimMontage` (o ABP volta sozinho);
  - `UAnimSequence` → `mesh:PlayAnimation(seq, false)` e restaura com
    `SetAnimationMode(prev, false)` (a UFunction exige os **2** parâmetros) depois da duração (teto
    `LOOT_ANIM_MAX_SECONDS` = 4 s).
- O Dinari é pago em `LOOT_ANIM_PAY_FRACTION` (60%) da animação; o corpo é marcado `looted` na hora para
  não dar dinheiro duas vezes. Sem animação (asset não carregou), paga na hora como antes.
- Config: `LOOT_ANIMATION`, `LOOT_ANIM_ASSETS`, `LOOT_ANIM_MAX_SECONDS`, `LOOT_ANIM_PAY_FRACTION`.

### Testes (scripts prontos, rodar pela ponte quando houver RAM)
- `tests/inspect_wiso.lua` — somente leitura: civis em WISO perto, def, attach, colisão, ragdoll, estado
  do WISO. Verifica se o capsule passou a resposta 2 no canal 14.
- `tests/kill_wiso_test.lua` — escolhe um civil ambiental em WISO entre 8 e 80 m, chama
  `MCC_API.killCivilian` e imprime `MCC.dead`. Depois ler ragdoll/montage/attach num segundo comando.
- `tests/loot_anim_test.lua` — com o jogador a <= 3,5 m de um corpo, chama `MCC_API.lootLookedAtBody`,
  lê `animMode`/montage/`MCC.lootAnimUntil` e o Dinari (pagamento adiado).
- `tests/shot_wiso_aggregate.lua` + `tests/shot_wiso_read.lua` — tiro simulado num civil em WISO com a
  trava do jogador: aponta o controller (FRotator do Kismet) e ativa `GA_FireWeapon_C`; um wrapper no
  dispatch `_G.MCC_DISPATCH.aggregate` registra `bFiredByPlayer`/`HitActors`, e o read restaura câmera e
  dispatch. Sem montar FHitResult/structs à mão.

### Verificado ao vivo depois da correção (canal u, Free Ride)
- Três civis com a tag `WorldInteraction.Character.InWorldInteraction` lidos **depois** do fix: capsule
  resposta ao canal 14 = **2 (Block)** e malha = 2, com o mod ativo (antes o capsule ficava 0).
- Morte pelo mod num WISO real: `BP_CivilianFemale_C_2147367438`, em `BP_WISOHandsOnWaistFem_C`
  (`WorldInteractionAnimationState=3`, Exec), definição `DA_Spawner_Char_Civ_Paesant_Generic_Female`.
  `MCC_API.killCivilian` → `MCC.dead=true`, `MCC.ambient=true`, `IsRagdollActivated=true`,
  `GetAttachParentActor=nil`, malha em `AM_male_1h_alert_death_fatal_l_chest`;
  `GetWorldInteractionFromParticipant` do corpo = **nil** (a interação foi encerrada). Ou seja:
  liberou a interação e virou ragdoll, não pose sentada.
- O filtro não recusou: `MCC.ambient=true` para a definição genérica de WISO.
- `drawWeaponAndAim` ao vivo (com a trava):
  - arma já na mão: `ret=true, "já armado"`; os tags logo depois incluem `Character.Aiming`.
  - depois de holster nativo (`GA_HolsterItem_C`): `ret=true, "equip+aim"`; tags logo depois incluem
    `Character.WeaponUnholstered` + `Weapon.Ranged.Short.Pistol.M1911` (arma na mão).
  - com o jogador dentro de um veículo: `ret=false, "no veículo"` (checagem nova).
  - `GA_Aim_C` ativado com a arma na mão coloca `Character.Aiming` na hora. **Sem input a mira não se
    sustenta**: o jogo auto-guarda a arma se o jogador fica parado; por isso o retorno true significa
    "pedido aceito/arma na mão", e a mira cobre o momento do assalto. O retry de mira (até 3x, 0,7 s)
    tenta de novo depois do unholster; não foi re-testado ao vivo depois dessa mudança (o teste caiu
    com o jogador no veículo), mas `GA_Aim` sozinho já foi verificado.
- Animação de saque, classes lidas ao vivo: `AS_hero_nw_loot_body` = **UAnimSequence, 1,0 s**;
  fallback `Am_hero_alert_idle_loot_body2` = **UAnimMontage, 8,81 s**. O CDO de `GA_LootBody_C` tem
  `ShouldPlayMontage=false` e `Crouched/Looting/PreLooting`, sem propriedade de montage — compatível com
  a sequência tocada direto (caminho adotado).
- **Saque completo verificado ao vivo** (teste `tests/loot_wiso_nav.lua` + `loot_teleport_read.lua`):
  civil WISO morto pelo mod, jogador teleportado para o ponto de navmesh sob o corpo
  (`K2_ProjectPointToNavigation`, teleporte aceito), `MCC_API.lootLookedAtBody`:
  - retornou 3 Dinari; `MCC.lootAnimUntil` preenchido; `Mesh:GetAnimationMode()` = **1 (SingleNode)**
    logo após, confirmando que `AS_hero_nw_loot_body` tocou no mesh do jogador;
  - Dinari 5123 → **5126** (pago depois de ~60% da animação), `MCC.dead[corpo].looted=true`
    (não paga duas vezes); jogador devolvido à origem e saldo reconciliado para 5123 no fim do teste.
  - O corpo WISO caiu para fora do cenário depois do ragdoll (ver limitações).
- **Bug do restore corrigido**: `USkeletalMeshComponent:SetAnimationMode` exige **2 parâmetros**
  (`InAnimationMode, bForceInitAnimScriptInstance`). O restore do saque chamava com 1 e falhava
  ("UFunction expected 2 parameters, received 1"); agora `SetAnimationMode(prev, false)` e o restore de
  corpo sentado também passou a `SetAnimationMode(0, false)`. Modo do mesh do jogador relido = 0 (ABP).

### O que falta verificar ao vivo
- Um civil em WISO alvejado aparecer em `HitActors` do `AggregateHits`. A 1ª tentativa de tiro simulado
  só provou que `TryActivateAbilityByClass` não ativou a arma (o teste antigo imprimia o sucesso do
  `pcall`, não o retorno; `AggregateHits` não rodou, 0 hits). O teste novo usa `drawWeaponAndAim` antes
  de atirar e tenta de novo após 1,6 s; ele não foi rodado porque os WISO vivos perto do jogador estavam
  sem linha de visão (jogador num nível acima) e o coordenador pediu para não subir o procurado de novo.
- `drawWeaponAndAim`: o retry de mira novo (3 tentativas depois do unholster) não foi re-testado após a
  mudança; o `GA_Aim` isolado com a arma na mão já foi verificado (`Character.Aiming` entra, mas não se
  sustenta sem input; o jogo auto-guarda a arma).
- Limitação: NPCs "puppet" de WISO que não são `NeroCivilianCharacter` (BP_WISOPuppet*, cenas de missão/
  desafio) continuam fora do escopo e protegidos; a correção vale para civis ambientais
  `ANeroCivilianCharacter`.
- Limitação observada: corpo de civil em WISO pode cair para fora do cenário depois do ragdoll (a
  plataforma/prop do WISO parece não ter colisão para o ragdoll; visto em dois WISOs, o corpo desceu
  ~50 m e continuou). A morte/ragdoll é confirmada; se o usuário quiser o corpo parado no chão, o
  próximo passo é testar `SetCollisionEnabled(QueryAndPhysics)` no mesh antes/depois do `EnableRagdoll`
  (não aplicado nesta rodada para não arriscar física não verificada).

### Estado no fim da rodada 5 (26/11, ~23:40)
- Dinari reconciliado com `SetDinari(5123)` (estava 5126 pelos +3 do teste de saque; lido de volta 5123).
- Mesh do jogador relido em `AnimationMode=0` (ABP); o restore com 2 parâmetros foi corrigido.
- `_G.MCC_LAST_TEST`, `_G.MCC_LOOT_TP`, `_G.MCC_GOTO`, `_G.MCC_SHOT`, `_G.MCC_DRAW_TEST`: limpos.
  `MCC_DISPATCH.aggregate` intacto; trava `player.lock` liberada; nenhum ator de teste criado.
- O jogador foi devolvido às origens dos testes de teleporte; o procurado foi zerado pelo coordenador.
- Sobras aceitáveis: entradas em `MCC.dead`/corpos ambientais mortos pelos testes (longe/fora do
  cenário); nenhum veículo/policial/testemunha alterado pelo mod.

## Correção da "esteira" na fuga + AnimationMode (27/11/2026 — estático, não testado ao vivo)

### Causa confirmada no código anterior
- `pickFleeDest` aceitava o **primeiro** path válido (a varredura começava em 14 m), usava filtro
  `nil` e não limitava o desvio; quando nenhum candidato passava, devolvia um destino reto de
  500 cm (`FLEE_FALLBACK_DIST`) sem navmesh.
- `fleeLeg` chamava `MoveToLocation` com `bAllowPartialPath=true`, tratava
  `RequestSuccessful (r==2)` como sucesso mesmo em path parcial/direto e zerava `fails`.
- `updateFlee` só reagia a `Idle (0)` e `-1`; um `Moving (3)` travado contra a cerca nunca era
  detectado. Ao remover a entrada (tempo, pernas, falhas) ninguém chamava `StopMovement`: o
  pedido ficava órfão e o civil continuava andando.

### O que mudou
- CONFIG novos junto dos `FLEE_*`: `FLEE_MAX_DETOUR=1.8`, `FLEE_OFFMESH_MAX_CM=250`,
  `FLEE_STUCK_SPEED=40`, `FLEE_STUCK_SECONDS=1.2`, `FLEE_MAX_STUCK_LEGS=2`,
  `FLEE_BAD_ANGLE_DEG=35`, `FLEE_BAD_MEMORY_S=15`, `FLEE_DIRECT_FALLBACK=false`.
- `pickFleeDest(civ, ctrl, tx, ty, entry)`:
  - projeta a posição do civil com `NavigationSystemV1:K2_ProjectPointToNavigation` (mesmo padrão
    verificado em `tests/goto_wiso_nav.lua`); projeção falhou ou desviou mais de
    `FLEE_OFFMESH_MAX_CM` → `nil` (não anda);
  - lê `ctrl.DefaultNavigationFilterClass` (o mesmo filtro do pathfollowing) e passa em
    `FindPathToLocationSynchronously`; se não der para ler, preserva `nil` (pcall);
  - projeta cada destino, rejeita `IsPartial()`, caminho maior que reta×`FLEE_MAX_DETOUR` ou
    menor que metade da reta; ângulos descartados entram em `entry.bad` (cone
    `FLEE_BAD_ANGLE_DEG`, validade `FLEE_BAD_MEMORY_S`);
  - **uma** consulta síncrona de path por chamada (tick/retry) — as demais direções só passam por
    projeção; sem fallback reto quando `FLEE_DIRECT_FALLBACK=false`.
- `fleeLeg`: `MoveToLocation(dest, 100, false, usePath, false, false, nil, false)` —
  `bAllowPartialPath=false`; guarda `entry.dest/progLoc/progT/sample/legDX/legDY`; `fails` só
  zera numa perna pelo navmesh aceita (movimento direto não zera).
- `updateFlee`: trata `Moving (3)`; mede o deslocamento real entre amostras; abaixo de
  `FLEE_STUCK_SPEED` por `FLEE_STUCK_SECONDS` → `StopMovement`, memoriza a direção, tenta outra
  perna; após `FLEE_MAX_STUCK_LEGS` ou sem destino → `ForceToPanic(false,false)` +
  `cowerCivilian` (GA_PanicInPlace; 2ª tentativa em 900 ms, como no medo) e remove a entrada.
  O watchdog é ignorado quando `IsGamePaused` (janela sem foco).
- `StopMovement` em toda remoção: tempo, pernas, falhas, morte, substituição da entrada,
  desligamento/recarga (`deactivate`) e troca de mundo.
- Contrato de `MCC_API.fleeFrom` mantido: devolve `true` quando o mod assumiu o pânico (mesmo que
  o civil vá encolher), para o CarTheft não cair em fuga própria.
- `GetAnimationMode()` é **void** no SDK (`Engine.hpp:22722`); a leitura passou a ser
  `mesh.AnimationMode` (pcall + `type=="number"`). O restore do saque usa
  `SetAnimationMode(prev, false)` com fallback 0; a detecção de pose única (corpo sentado de um
  estado anterior) também lê a propriedade.

### Verificar ao vivo (por item)
1. Tiro/morte perto de uma cerca: o civil deve escolher um destino com path válido e não ficar
   andando reto contra a cerca; `_G.MCC.fleeDiag[caminho]` mostra a perna e as falhas.
2. Cercar um civil: após ~1,2 s parado em `Moving`, o log deve mostrar a troca de direção
   (`entry.bad`) e, na 2ª perna travada, o encolher (GA_PanicInPlace) em vez de correr no lugar.
3. Fuga normal: `MCC_API.fleeFrom` devolve `true`, `MCC.isFleeing` fica `true` quando a perna é
   aceita; ao terminar (tempo/pernas), `GetMoveStatus` deve voltar a `Idle` (sem pedido órfão).
4. CarTheft: motorista retirado do carro deve fugir pelo navmesh (via `fleeFrom`), sem a fuga
   reta de 3000 cm.
5. Saque de corpo: após a animação, `Mesh.AnimationMode` do jogador deve voltar a 0 (ABP); idem
   para o corpo sentado restaurado por um estado anterior.
6. Pausa (janela sem foco): a fuga não deve declarar travamento enquanto `IsGamePaused` for true.


## Rodada 6 (27/11/2026 — estático, NÃO testado ao vivo): fuga persistente + WISO fumante

Contexto: teste do usuário na cerca em frente ao Pasquali (o civil só se agachava em vez de dar a
volta) e no NPC fumando em WorldInteraction em frente ao grupo (não tomava dano nem medo). O
código abaixo está aplicado só em `mods/lua/MafiaCivilianCombat/Scripts/main.lua`; o bundle
`MafiaFreeRide/Scripts/civilian_combat.lua` NÃO foi regerado (build/carregar fica para o
coordenador). Parse check por `luaparser`: OK.

### A. Fuga: não desistir no primeiro path recusado
- CONFIG: `FLEE_LEG_DISTANCES` passou a `{300, 500, 900, 1400}` (curta→longa), `FLEE_MAX_DETOUR`
  = 2.5 (contorna cerca; path parcial continua rejeitado), `FLEE_PATH_QUERIES` = 3 (novo),
  `FLEE_MAX_STUCK_LEGS` = 3. `FLEE_MAX_FAILS` ficou como diagnóstico: não encerra mais a fuga.
- `pickFleeDest`:
  - varre uma lista fixa de 4 distâncias × 8 ângulos em ordem curta→longa;
  - faz até 3 consultas síncronas de path por chamada; um path recusado não retorna nil, só é
    memorizado e a varredura continua;
  - cursor `entry.scan` guarda o próximo candidato, então o tick/retry seguinte continua de onde
    parou (não repete a varredura inteira); se uma direção memorizada expira
    (`FLEE_BAD_MEMORY_S`), o cursor volta ao início para revisitá-la;
  - a memória de direção ruim agora é por direção **e faixa de distância** (`maxD`): uma perna
    curta recusada não bloqueia a perna longa na mesma direção. O watchdog de travamento grava a
    direção com `maxD=nil` (todas as distâncias);
  - retorno: `dest, usePath` (aceita), `nil, false` (ainda há candidatos), `nil, true`
    (varredura esgotada).
- `fleeLeg` propaga `exhausted`. `updateFlee` só chama `giveUpFlee` (encolher) quando a varredura
  esgotou ou quando `e.stuck >= FLEE_MAX_STUCK_LEGS`; sem destino mas com candidatos, o próximo
  tick continua. Removida a parada silenciosa por `FLEE_MAX_FAILS`. Watchdog de progresso,
  `StopMovement` em toda remoção, `bAllowPartialPath=false`, projeção `K2_ProjectPointToNavigation`
  e rejeição de path parcial foram preservados.
- Efeito esperado na cerca: as pernas curtas com desvio até 2,5x encontram o caminho ao longo da
  cerca/portão antes de a varredura esgotar; o encolher fica como último recurso.

### B. WISO fumante: dano e medo
- **Fallback de dano** (`shotWisoFallback`, só quando `#civs == 0`): se o tiro agrega sem civil em
  `ab.HitActors`, procura o civil **ambiental**, vivo, a pé (`vehicleOfAttachment == nil`), com a tag
  `WorldInteraction.Character.InWorldInteraction`, a até `SHOT_WISO_FALLBACK_CM` = 200 cm de
  `ab.ShotEnd`; o mais próximo conta como atingido via `onCivilianShot` (não headshot: o hit real
  foi no WISO). Cooldown por civil `SHOT_WISO_FALLBACK_COOLDOWN_S` = 0.5 s; log
  `tiro: fallback WISO ...` e `_G.MCC.fleeDiag[caminho]`.
- **Pânico dirigido** (`panicWisoNearShot`, roda em TODO tiro, inclusive com `#civs > 0`): civis
  ambientais em WISO a até `SHOT_WISO_PANIC_CM` = 300 cm de `ab.ShotEnd` entram em `fleeFrom`
  (ameaça = `ShotStart`, ou seja, correm para longe do jogador). `hitSet` evita repetir quem já
  levou o tiro; morto/em fuga/em veículo ficam de fora. Motivo: o `panicAround` geral (35 m) tem
  teto `FLEE_MAX_CIVS` = 12 e, numa multidão, pode não chegar ao fumante; e quando outro civil é
  atingido o fallback de dano não roda.
- **Release/controle do WISO** (`repairCivilianControl`, chamado por `releaseInteraction` e por
  `fleeAttempt` quando o blocker é "movimento None"/"controller sem o pawn"): revalida
  `Controller.Pawn`, religa `SetActiveState(true)`, `SetMovementMode(Walking)` se estiver None e
  para a montage atual. Repossessão (`Possess`) existe atrás de `REPAIR_WISO_POSSESS = false` (só
  ligar depois de ver ao vivo que o release deixa o controller sem pawn; não rouba pawn de
  missão).
- **Diagnóstico para o próximo teste**:
  - `_G.MCC.fleeDiag[caminho]`: "recusado: definição não-ambiental", "recusado: morto",
    "bloqueado: preso a interação ...", "bloqueado: sem controller", "bloqueado: controller sem o
    pawn", "sem rota: varredura esgotada", "sem saída: encolheu (...)", "tiro: fallback WISO ...",
    "tiro: pânico dirigido ...".
  - `_G.MCC.wiso[caminho]`: snapshot por civil em WISO com `capR14`, `meshR14`, `capEnabled`,
    `meshEnabled`, `attach`, `ctrl`, `ctrlPawn`, `moveMode`, `ragdoll` (atualizado ~1 s).
  - `_G.MCC.wisoFallback[caminho]`: os.clock do último fallback de dano.

### Roteiro de teste ao vivo (próximo passo)
1. **Cerca do Pasquali**: atirar perto do civil atrás da cerca. Esperado: ele escolhe uma perna
   curta pelo navmesh e corre ao longo da cerca/portão; no log, `perna ok=true navmesh=true` e
   `_G.MCC.fleeDiag` com `pick=...`. Só deve encolher depois de `varredura esgotada` ou 3 pernas
   travadas.
2. **Cercar de verdade** (sem saída): esperado ~3 pernas travadas/varredura esgotada e então
   `sem saída: encolheu (...)` + `GA_PanicInPlace`.
3. **Fumante WISO**: atirar no peito dele. Se o tiro não vier em `HitActors`, o log deve mostrar
   `tiro: fallback WISO ...` e ele deve morrer (montage/ragdoll) e liberar o WISO. Se vier, a
   morte normal já cobre.
4. **Fumante com outro civil atingido**: atirar em outro civil do grupo. Esperado: o fumante
   entra em fuga (`tiro: pânico dirigido em N civil(is)...`); se estiver preso, `fleeDiag` diz
   "preso a interação" ou o motivo do controller.
5. **Fuga normal**: `MCC_API.fleeFrom` continua devolvendo true; `MCC.isFleeing` true com perna
   aceita; ao terminar, `GetMoveStatus` Idle (sem pedido órfão).
6. **Missão**: nenhuma mudança deve afetar civil não-ambiental; o fallback e o pânico dirigido
   filtram por `isAmbientCivilian`.
7. **Pausa**: com `IsGamePaused=true`, o watchdog de travamento não conta.

### Incertezas / limites
- Os raios de 200 cm (dano) e 300 cm (pânico) são estimativas; o fumante pode estar mais longe do
  ponto de impacto se o tiro parar no ator do WISO. Ajustar pela CONFIG após o teste.
- O fallback de dano pode atingir um civil em WISO que esteja a até 2 m do impacto de um tiro
  dirigido a outra coisa; é o compromisso pedido (estreito, mas não mira perfeita).
- Não foi possível verificar ao vivo se o release do WISO devolve controller/pawn; por isso
  `REPAIR_WISO_POSSESS` começa desligado e o diagnóstico `_G.MCC.wiso` foi adicionado.
- O bundle do MafiaFreeRide está desatualizado em relação a este arquivo.


## Rodada 7 (27/11/2026 — estático, NÃO testado ao vivo): tiro por raio, pós-release WISO e varredura de NPCs

Contexto/forense (coordenador): a fumante `BP_CivilianFemale_C_2147473006` já tinha sido
**liberada do WISO às 09:35:17 pelo medo da mira** e estava fugindo. O fallback antigo exigia
`inWorldInteraction`, então não podia mais pegá-la; ele escolheu o WISO mais próximo do `ShotEnd`
(masculino `...2147472395`, a 122 cm) e matou o NPC errado. O crash seguinte é do widget Noesis
(já desligado por portão), **não do MCC**. Mudança de política: **proximidade do `ShotEnd` não mata
ninguém**; só mata quem é participante do WISO/âncora efetivamente atingido ou quem está sobre o
raio da mira com distância perpendicular pequena. Ambíguo/bystander = no máximo `fleeFrom`/pânico.

### A. Varredura completa de NPCs e spawn definitions

Método: `extracted/filelists/ALL_assets.txt` (152.494 linhas), `dumps/sdk/CXXHeaderDump/*.hpp`
(`Nero.hpp`, `H13CapsuleChar.hpp`, `H13WorldInteractions.hpp`) e o código do mod. Contagens por
token único de asset (não por ocorrência de arquivo).

| Família de spawn definition | Qtde | Classe / uso | Status | Evidência |
|---|---:|---|---|---|
| `DA_Spawner_Char_Civ_*` em `SpawnerDefinitions/Civilian/` fora das pastas de facção | 64 | `ANeroCivilianCharacter` (BP_CivilianBase/Male/Female) | **COBERTO** (dano + medo + fuga) | lista abaixo; verificado ao vivo em rodadas 2–5 |
| `DA_Spawner_Char_Civ_*` em `Civilian/{Guarda,MafiosiGuards,Spadaro,Torrisi,Galante}/` | 22 | combatentes de facção; definição "Civ" mas com vida nativa (`ANeroNPCCharacter`/`ANeroCharacter`) | **PROTEGIDO** (fora do escopo civil) | pastas no filelist; `ANeroNPCCharacter : ANeroCharacter` em `Nero.hpp:2224` |
| `DA_Spawner_Char_Civ_Cantastoria` (`Main/Secondary/`) | 1 | personagem de história com prefixo Civ | **PROTEGIDO (propósito)** | pasta `SpawnerDefinitions/Main/Secondary` |
| `DA_Spawner_Char_Civ_Male_Peasant_06_NOPANIC_Townsman` | 1 | civil com marca `nopanic` | **PROTEGIDO (propósito)** | nome; flag nativa `bForceDisableReactions` (`Nero.hpp:0x60`) |
| `DA_Spawner_ch03_FirstCollectionGuy_Civ_Peasant_NoReact` | 1 | missão, sem reação | **PROTEGIDO (propósito)** | prefixo `ch03_`/`NoReact` |
| `DA_Spawner_NOPANIC_Char_Civ_Worker_Quarry_Male` | 1 | civil `NOPANIC` | **PROTEGIDO (propósito)** | prefixo `NOPANIC_` |
| `DA_Spawner_Ch3_Char_Civ_Worker_Quarry_WatcherA/B` | 2 | capítulo 3 | **PROTEGIDO (propósito)** | prefixo `Ch3_` |
| `DA_Spawner_Char_Main_*` | 197 | `ANeroNPCCharacter` (história/secundária) | **PROTEGIDO** (classe + política) | `Nero.hpp:2224`; pasta `SpawnerDefinitions/Main/` |
| `DA_Spawner_Char_Puppet_*` | 103 | `AH13PuppetCharacterBase` (BP_AdvancedPuppet/BP_H13_Puppet) | **PROTEGIDO** (sem `EnableRagdoll`; cenas de missão/desafio) | `H13CapsuleChar.hpp:275`; `EnableRagdoll` só em `AH13CharacterBase:191` |
| `DA_Spawner_Char_Crowd_*` | 6 | `AH13CrowdCharacterBase` (multidão/puppet) | **PROTEGIDO** | `H13CapsuleChar.hpp:237` |
| `DA_Spawner_Char_{Bandit,Guarda,Bodyguard,MafiosiGuard,Guard,Galante,Distributor,Escape,Vineyard,Torrisi,Spadaro,TreasureHunt,Tino,Sharpshooter,Parade*}` | 12+11+9+5+4+4+4+3+6+20+14+2+1+1+2 | `ANeroCharacter`/`ANeroNPCCharacter` (inimigos/missão) | **PROTEGIDO/IGNORADO** (não é civil) | `Nero.hpp:1938`; o mod nunca itera essas classes |
| `DA_Spawner_Vehicle_*` (29), `Horse_*` (25), `Gun_*` (12), `Throwable_*` (5), `Ammo_*` (5), `Melee_*`, `LockedBox_*`, `Bandage_*`, `Ch3_*` | 83 | veículos, cavalos, itens | **IGNORADO** (não é NPC; cavalo não tem dano de civil) | filelist |
| `BP_WISO*` (cenas de interação; 452 nomes únicos) | — | `AH13BaseAnimSequenceWiActor` + participantes | participantes `NeroCivilianCharacter` com definição civil = **COBERTO**; `BP_WISOPuppet*` = **PROTEGIDO** | `H13WorldInteractions.hpp:104`; verificado nas rodadas 5–6 |
| `BP_CrowdCharacter`, `BP_AdvancedPuppet*`, `BP_H13_Puppet`, `BP_DeadNPCCharacter` | — | puppet/crowd | **PROTEGIDO** | `H13CapsuleChar.hpp:237/275`; `BP_DeadNPCCharacter` não é NPC vivo |
| `BP_Carabinieri*`, `BP_Torrisi_*`, `BP_Spadaro_*`, `BP_Bandit_*` | — | `ANeroCharacter` com `H13HealthComponent`/`NeroHealthComponent` | **IGNORADO** (vida nativa; fora do escopo do mod) | `Nero.hpp:1938` |

**64 definições COBERTAS** (todas `DA_Spawner_Char_Civ_*` em `Civilian/`, sem pasta de facção):
Clergy_Monk; Female_01..05; Gambler_Male; Generic_CartDriver_Male; Generic_Theatergoer_Drunk_Male;
Generic_Theatergoer_Male; Male_Miner_01..13; Male_Peasant_03..07; Opera_Guest_Female/Male;
Paesant_Farmer_Female/Male; Paesant_Fisherman_Male; Paesant_Generic_Female/Male; Peasant;
Peasant_02; Peasant_Generic_Male_042_Mourning; Peasant_Generic_Male_043_Mourning;
Petitioner_Male; Prostitute_WorkingGirls; Rural_Female/Male; Townsfolk_Festival_Female/Male;
Townsfolk_Merchant_Male; Townsfolk_Regular_Female/Male; Townsfolk_Rich_Male; Waiter_Lodge_01/02;
Waiter_Male; Worker_Actor_Extra_v1/v2; Worker_Actor_Female/Main/Male; Worker_Clerk_Male;
Worker_Factory_Male; Worker_Miner_Dressed/HalfDressed/Naked_Male; Worker_Quarry_Male;
Worker_Quarry_StrikeSidekick.

**24 definições PROTEGIDAS dentro do prefixo Civ**: `Cantastoria`; `Galante_Pistolero`;
`Guarda_{Brute,Longgunner,Pistolero,Sharpshooter,Shotgunner}`;
`MafiosiGuard_{Brute,Longgunner,Pistolero,Sharpshooter}`;
`Mafiosi_MineGuard_{Brute1,Pistolero1,Shotgunner1}`;
`Spadaro_{Brute,Longgunner,Pistolero}`;
`Torrisi_{Brute,Longgunner,Pistolero,Pistolero_NoHat,Sharpshooter,Shotgunner}`;
`Male_Peasant_06_NOPANIC_Townsman`.

Observações da varredura:
- O filtro antigo aceitava as 22 definições de facção e `Cantastoria` por olhar só o prefixo do
  nome. Agora `isAmbientCivilian` exige o caminho do pacote em `/SpawnerDefinitions/Civilian/`,
  recusa as pastas de facção/Main e lê `bForceDisableReactions` (SDK) além das marcas de nome.
- Civis "puppet"/crowd (não `NeroCivilianCharacter`) continuam protegidos: `EnableRagdoll`/
  `IsRagdollActivated` só existem em `AH13CharacterBase`, não em `AH13PuppetCharacterBase`.
- Sem `NPCSpawnDefinition` (level-placed ou definição ainda não carregada): não age e não cacheia
  o negativo; `_G.MCC.ambientWhy[caminho]` guarda o motivo.
- Montados: montaria não é veículo (`vehicleOfAttachment` = nil), então entram no raio/dano e
  na fuga (o release solta do cavalo).
- Motorista/passageiro preso a `H13Vehicle`: dano direto quando o ator aparece em `HitActors`;
  o fallback por raio não mata dentro do carro (`vehicleOfAttachment` != nil) de propósito —
  evita matar o motorista por um tiro no veículo. A reação deles é `threatenInVehicle`/morte
  sentada.

### B. Fallback de tiro por raio/cápsula (substitui o de 200 cm do ShotEnd)

`onAggregateHits` monta o raio com `ab.ShotStart`, `ab.ShotEnd` e direção (`makeShotRay`) e coleta
atores de `ab.HitActors` **e** `ab.CompositeHitResults` (ator + `Location`/`ImpactPoint`). Nada de
trace manual nem `FHitResult` montado à mão. Ordem do fallback (`shotRayFallback`):

1. **Participante do WISO/âncora atingido**: para cada civil ambiental, `GetWorldInteractionFromParticipant`
   (API já verificada) é comparado com os atores WISO que o tiro realmente acertou (o próprio,
   `Owner` ou attach parent). O participante mais próximo do impacto (`SHOT_WISO_PARTICIPANT_CM` =
   300 cm) e do raio ganha o hit **somente se estiver sobre o raio** (`perp <=
   SHOT_RAY_RADIUS_CM`); se houver mais de um participante, o primeiro precisa estar
   `SHOT_AMBIGUITY_MARGIN_CM` (40 cm) à frente do segundo. Participante fora do raio não morre.
2. **Raio de mira**: civis ambientais vivos, a pé, cujo centro está a até `SHOT_RAY_RADIUS_CM`
   (80 cm) do raio e com `t` entre 0 e `ShotEnd + SHOT_RAY_PAST_CM` (60 cm; civil **ainda em
   WISO** ganha `SHOT_RAY_WISO_PAST_CM` = 300 cm). Escolhe o **primeiro ao longo do raio** (menor
   `t`), mas só mata se a perpendicular for `<= SHOT_RAY_DECISIVE_CM` (45 cm) e o segundo candidato
   não estiver empatado (`SHOT_AMBIGUITY_T_CM` = 80 cm / `SHOT_AMBIGUITY_PERP_CM` = 25 cm).
3. **Nada**: não mata. O `panicNearShot` ainda faz fugir quem está a até 300 cm do `ShotEnd` ou
   sobre o raio, e o `panicAround` normal (35 m) roda quando não houve fallback.

Consequências para o caso do fumante: liberada do WISO pelo medo da mira, ela deixa de ser
participante, mas continua sendo civil ambiental — se estiver **sobre o raio**, o passo 2 a atinge
mesmo em fuga; se estiver atrás da parede/âncora ou ambígua com outro NPC, **não morre** (no máximo
foge). O masculino a 122 cm do `ShotEnd` não é mais morto só por estar perto.

Cooldown por civil (`S.wisoFallback`, `SHOT_WISO_FALLBACK_COOLDOWN_S` = 0,5 s), log
`tiro: fallback raio/participante ...` e diagnóstico em `_G.MCC.fleeDiag[caminho]`; ambíguo loga
`tiro: fallback ... ambíguo ...; não matou`. `SHOT_WISO_FALLBACK_CM` ficou como legado **sem uso
para dano** (proximidade do ShotEnd não mata).

### CONFIG novo/alterado (leitura/ajuste por `_G.MCC_API.CONFIG`)

| Chave | Padrão | Efeito |
|---|---:|---|
| `SHOT_RAY_RADIUS_CM` | 80 | distância perpendicular máxima do centro do civil ao raio do tiro |
| `SHOT_RAY_DECISIVE_CM` | 45 | perp considerada mira realmente em cima do civil |
| `SHOT_RAY_PAST_CM` | 60 | tolerância além do `ShotEnd` para o alvo direto (capsule) |
| `SHOT_RAY_WISO_PAST_CM` | 300 | tolerância além do `ShotEnd` para civil AINDA em WISO |
| `SHOT_WISO_PARTICIPANT_CM` | 300 | participante do WISO atingido a até isso do impacto |
| `SHOT_AMBIGUITY_MARGIN_CM` | 40 | 2º candidato a menos disso do 1º = ambíguo, não mata |
| `SHOT_AMBIGUITY_T_CM` | 80 | 2º alvo mais perto que isso ao longo de `t` = ambíguo |
| `SHOT_AMBIGUITY_PERP_CM` | 25 | 2º alvo com perp a menos disso do 1º = ambíguo |
| `SHOT_WISO_FALLBACK_CM` | 200 | **legado, sem uso para dano** (proximidade do ShotEnd não mata) |
| `SHOT_WISO_FALLBACK_COOLDOWN_S` | 0,5 | cooldown por civil do fallback (raio/WISO) |
| `SHOT_WISO_PANIC_CM` | 300 | pânico dirigido em volta do `ShotEnd` |
| `KILL_AFTER_RELEASE_DELAY_MS` | 50 | adia kill/ragdoll 1 tick após o release do WISO |
| `FLEE_AFTER_RELEASE_DELAY_MS` | 50 | adia a 1ª perna de fuga 1 tick após o release |

### C. Segurança pós-release WISO

- Novo `refetchCiv(civ, path, addr)`: só toca no UObject antigo se `alive()`; senão re-busca por
  `GetAllActorsOfClass` + caminho e confere o **endereço** (`GetAddress`). `alive()` = `IsValid` +
  `HasAnyInternalFlags(Unreachable)==false` + `IsActorBeingDestroyed()==false`.
- `M.killCivilian`: se havia WISO/anchor, `releaseInteraction` → marca `S.dead[p]` (o mesmo alvo não
  conta duas vezes) → `ExecuteInGameThreadWithDelay(KILL_AFTER_RELEASE_DELAY_MS=50)` → `refetchCiv`
  por caminho+endereço → `killCivilianCore` (mesh/montage/ragdoll) só no ator revalidado. Nenhuma
  UFunction no participante recém-liberado neste tick.
- `M.fleeFrom`: release → `refetchCiv` → 1ª perna adiada 1 tick (`FLEE_AFTER_RELEASE_DELAY_MS=50`)
  com re-busca por caminho dentro do timer (nunca captura o UObject no `ExecuteInGameThreadWithDelay`).
- `fleeAttempt` (blocker "preso a interação"), `threatenCivilian`, `updateSeatedBodies` e
  `recoverFromPreviousState` também re-buscam por caminho+endereço depois do release.
- Loops que podem perder atores por causa das próprias ações (`panicAround`, `panicNearShot`,
  `checkRunover`, `checkThreats`, `loot`, `enableFleshHits`, `recover`) agora conferem `alive(ator)`
  **antes** de `objPath`/propriedade, elemento a elemento. Sem `FindAllOf` em loop/hook: só
  `GameplayStatics:GetAllActorsOfClass` + `pcall` por elemento/callback.
- O antigo `panicWisoNearShot` só olhava WISO perto do `ShotEnd`; o novo `panicNearShot` cobre também
  o raio e civis ambientais em geral (nunca mata), ignorando morto/já em fuga/já atingido.

### D. Roteiro de teste ao vivo (próximo passo; nada disto foi rodado nesta rodada)

1. **Fumante em pé (sem ter sido liberado antes)**: aproximar, mirar e atirar no peito.
   Esperado: `HitActors` com o civil e morte normal; se não vier, log
   `tiro: fallback participante do WISO ...` ou `tiro: fallback raio ...`, seguido de morte e
   ragdoll. Ler `_G.MCC.fleeDiag[caminho]`.
2. **Grupo WISO com o fumante**: atirar num civil do grupo. Esperado: o atingido morre; os demais
   entram em fuga; o log do pânico dirigido cita N civil(is). O fumante não pode ser morto só por
   estar a 1–3 m do impacto.
3. **Parede/âncora perto do fumante**: atirar na parede/ator da cena. Esperado: nenhum civil morre
   se a mira não estiver sobre ele; no máximo pânico/fuga. Se o raio passar no corpo dele, morre.
4. **Ambiguidade**: dois civis alinhados/colados na linha. Esperado: log
   `tiro: fallback ... ambíguo ...; não matou` e os dois (ou um) em fuga — nenhum kill.
5. **Medo da mira**: apontar a arma para um civil em WISO. Esperado: ele sai do WISO (tag some),
   foge; depois, atirar nele de frente deve acertar pelo raio mesmo não sendo mais WISO.
6. **Segurança pós-release**: matar um civil em WISO real (hands-on-waist, pitching hay). Esperado:
   `WISO liberado` e, no tick seguinte, `civil morto (...)` + ragdoll, sem crash. Ler
   `_G.MCC.wiso[caminho]` (colisão/controle) e `_G.MCC.dead` (entrada imediata; corpo sai do WISO).
7. **Regressão**: tiro normal em civil fora de WISO, atropelamento, saque (E), recarga por
   `dofile` (o estado antigo restaura CVar/ragdoll) e Ctrl+F11/menu F12.
8. **Diagnóstico**:
   - `_G.MCC.fleeDiag[caminho]`: `tiro: fallback ...`, `tiro: pânico dirigido (...)`,
     `tiro: fallback raio ambíguo ...; não matou`, `WISO liberado, controle: ...`.
   - `_G.MCC.wiso[caminho]`: `capR14`, `meshR14`, `capEnabled`, `meshEnabled`, `attach`, `ctrl`,
     `ctrlPawn`, `moveMode`, `ragdoll`.
   - `_G.MCC.ambientWhy[caminho]`: por que o NPC passou/não passou no filtro.
   - `_G.MCC.wisoFallback[caminho]`: `os.clock` do último fallback de dano.

### Incertezas / limites desta rodada
- Tudo acima é **estático** (luaparser 4.2.0 OK, 2.751 linhas). Nada foi testado ao vivo; o bundle
  `MafiaFreeRide/Scripts/civilian_combat.lua` NÃO foi regerado.
- Os números 80/45/60/300/40/80/25 cm são estimativas para o primeiro teste; ajustar pela CONFIG.
- Puppets/crowd de WISO e NPCs de missão/story/cine continuam protegidos por classe/política.
- O crash observado não é do MCC (Noesis); a segurança pós-release foi endurecida de qualquer forma.

## Arma na mão sem mirar (2026-11-27, tarde)

O usuário parou na frente de **2 civis em WISO** (um `BP_CivilianMale_C` encostado em
`BP_WISOLeanWall_C`, `moveStatus=0`, `velocity=0`) e relatou "sem ação". Tags do jogador na hora:
`Character.WeaponUnholstered` presente, **`Character.Aiming` ausente** — a arma estava sacada,
mas o jogo só marca a mira quando o botão de mira está ativo. O `checkThreats` exigia
`playerIsAiming`, então o civil ficava plantado.

- `checkThreats` agora tem **dois gatilhos**: mira (`THREAT_RANGE` 15 m, cone 7°) e **arma
  sacada** (`WEAPON_OUT_THREAT`, `WEAPON_OUT_RANGE` 7 m, `WEAPON_OUT_CONE_DEG` 22°). O cooldown
  por civil (`THREAT_COOLDOWN_S` 8 s) e a chance de fuga (35%) continuam valendo. O
  `threatenCivilian` já soltava o WISO e fazia cower/fuga; faltava o gatilho.
- **LOS perto não é usado**: civil dentro de `WEAPON_OUT_RANGE` (7 m) conta como visível
  (está no cone de 22° de quem está olhando). Só o ramo de mira a distância usa o
  `LineOfSightTo` do controller. Motivo: o `LineOfSightTo` falhava para civil sentado/
  encostado em WISO (o prop/cadeira tapava o centro da cápsula) e o NPC ficava plantado.
  Uma variante com `LineTraceSingle` foi tentada e **revertida** — ver crashes.
- **O NPC precisa VER o jogador**: `npcSeesPlayer` exige que a frente do civil
  (`GetActorForwardVector`) aponte para o jogador dentro de `THREAT_NPC_FOV_DEG` (75° de
  meio-ângulo, 150° total). De costas ou de lado, a arma não gera medo. O **pânico de TIRO**
  (`panicAround` no `shots_fired`) continua sem filtro de direção: todos os que ouvem o
  disparo reagem, mesmo de costas.
- Menu F12: "Medo com a arma na mão" (`weapon_out`), padrão ligado; lido do config.ini.
- No `MafiaAmbient`, o mesmo cenário para **puppets**: `tryThreatReaction` aceita
  `Character.WeaponUnholstered` sozinho, com `WeaponOutRange` 7 m e cone de 25°; o alvo é
  promovido a fuga e o grupo entra na fila. Antes só reagia com `Character.Aiming`.
- Verificação: `luaparser` OK nos dois; bundle regenerado. Ao vivo, o gatilho de arma na mão
  do ambient promoveu **7 puppets** no início do Free Ride (17:13). O `threatenCivilian`
  manual num civil sentado em WISO retornou **"fuga"**. O gatilho automático do MCC com a
  regra "perto sem LOS" ficou pendente de confirmação (o jogo caiu durante os probes).

### Crashes de 17:08/17:15 (probes da ponte)

Dois `EXCEPTION_ACCESS_VIOLATION` (0x70 e 0x10) nos minidumps
`%LOCALAPPDATA%\MafiaTheOldCountry\Saved\Crashes\`. As pilhas símbolizadas passam por
`call_ufunction_from_lua`/`push_nameproperty` e por `UObjectBase::setup_member_functions`,
dentro de Lua de **probe** (`pcall`/`xpcall`/`process_delayed_actions`): o padrão proibido pelo
AGENT_BRIEF de varrer atores e chamar UFUNCTIONs em objetos condenados (`IsValid` true, mas
Unreachable). Os módulos checam `alive`; os probes usavam só `valid`. Nenhum crash ocorreu nos
loops normais do mod. A variante `threatLos`/`LineTraceSingle` no MCC foi revertida por
precaução (o brief registra crash em `setup_member_functions` nesse caminho). Evitar varreduras
amplas na ponte sem `alive`/API do módulo.

## Rodada 2026-11-27 18:00 — aliados do MafiaAllies ignorados

A pedido do usuário, atores com tag de ATOR `MafiaAlliesMember` ou `MafiaAllies` (recrutáveis
e membros da gangue do MafiaAllies) não são mais tratados como civis:

- helper `isAlliesActor(a)` em `mods/lua/MafiaCivilianCombat/Scripts/main.lua` (logo antes de
  `isAmbientCivilian`, perto da linha 690): `ActorHasTag(FName("MafiaAlliesMember"))` ou
  `ActorHasTag(FName("MafiaAllies"))` em pcall; são tags de ator, não gameplay tags;
- barrado no topo de `isAmbientCivilian`, `threatenCivilian` e `fleeFrom`, e em `panicAround`
  (pawn com tag é pulado). Resultado: aliados não tomam medo da arma, não fogem e não emitem
  `civilian_threatened`;
- civis normais: nenhuma mudança. Sem teste ao vivo nesta rodada (o jogo ficou fechado).

## Hardening 2026-11-27 18:30 — getter de posição em `fleeLeg`

- `fleeLeg` (~1079) lia `civ:K2_GetActorLocation()` diretamente. Agora a leitura está num pcall com
  `alive(civ)` imediatamente antes; se o ator morreu entre o destino e a leitura, a perna é pulada
  (`return false, "gone"`, conta falha) sem chamar UFunction no ator. O `civsByPath` continua
  re-resolvendo o civil por caminho a cada passo. O `alive` do módulo já tinha Unreachable +
  `IsActorBeingDestroyed`. Contexto: crash 18:30 (`luaH_getshortstr` -> struct de retorno).
- Parse OK; bundle `civilian_combat.lua` rebuildado. Nada testado ao vivo.

## Tag `MFR_Scripted` (contrato Fatia A, 2026-11-28)

Ator com a tag de ator `MFR_Scripted` (`isScriptedActor`, exposto em `MCC_API.isScriptedActor`):

- `isAmbientCivilian` devolve true (antes da checagem de definição): tiro, morte, ragdoll e o
  evento `civilian_killed` seguem como para qualquer civil. Aliados continuam fora.
- `fleeFrom` recusa (`fleeDiag`: "recusado: MFR_Scripted"); isso cobre `panicAround`, o pânico do
  tiro (`panicNearShot`) e a fuga sorteada da ameaça.
- `panicCivilian(controller)` recusa se o pawn for roteirizado.
- `threatenCivilian`: depois do cooldown, emite `civilian_threatened {victim, location, inVehicle,
  vehicle, scripted=true}` e retorna `"roteirizado"`, sem ForceToPanic, encolher, fuga, saída
  forçada do carro nem reação dos parceiros de WISO.
