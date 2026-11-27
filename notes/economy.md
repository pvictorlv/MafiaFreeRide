# Economia: desmanche do Pasquali (MafiaEconomy)

Mod: `mods/lua/MafiaEconomy/Scripts/main.lua` (+ `enabled.txt`). Arquivo único, módulo `'economy'` do
MafiaFreeRide (`scripts/build-freeride.ps1`). Menu F12, seção `[economy]`: `enabled`, `missions`
(padrão **desligado**) e `price_mult` (x0,5 / x0,75 / x1 / x1,25 / x1,5 / x2). Tecla: só **E** perto do
ponto = venda direta (sem painel); sem marcadores/dica fixa. O aviso curto na tela é a única UI do mod.

Escopo atual (decisão do usuário/coordenador, 26/11): **só o desmanche (fence)**, **sem UI própria**.
A concessionária e a oficina/posto do mod foram **removidas** porque o jogo já tem esses serviços de
forma melhor. O usuário também pediu para não abrir painel/menu no ponto ("parecer ferramenta nativa"):
**E com carro perto vende direto** (sem lista/confirmacão em tela cheia) e o mod mostra só um **aviso
curto** que some sozinho. Marcador e dica fixa de HUD foram removidos; a UI nativa do ponto será feita
por um agente de UI.

O jogo já cobre:

| Serviço do jogo | Asset | O que cobre |
|---|---|---|
| Loja de carros do Fence | dados de mundo `Maps/DataLayers/World/VehicleShop_Fence` | compra de carro na loja nativa do Pasquali |
| Posto/abastecimento nativo | `/Game/Nero/Blueprints/Developer/BP_RefuellingStation` (+ `DA_Hint_Refuel`, `BP_RefuelMarkerPresenter`, data layer `FreeRide_WorldEvents_Refuelling`) | abastecer o carro |
| Reparo do Pasquale | `/Game/Nero/WorldInteractionsLibrary/MissionWIs/02Palio/BP_WISOPasqualeCarRepair` (+ `AM_Sc_Ch02_PasqualeCarRepair`) | reparo nativo |
| Customização nativa | (outro agente está estendendo) | cor/pintura — **fora do escopo deste mod** |

Verificado ao vivo: 1 instância de `BP_RefuellingStation_C` em (11713, -33072, 13253), perto de San
Celeste, a ~1,6 km do desmanche; os dois WISOs (`BP_WISOPasqualeCarRepair`, `BP_WISOFenceInspectsCar`)
têm **0 instâncias** no Free Ride carregado (são de missão), então não há sobreposição do E no ponto do
desmanche nesta sessão. Ver "Limitações" para o caso de missão.

## API

`_G.MafiaEconomy`: `GetMoney()`, `AddMoney(n)`, `TrySpend(n)`, `PriceOf(modelId)`, `FenceOffer(v)`,
`Interact(id?, force?)` (é o E: venda direta no ponto), `Sell(v, shopId?)`, `Tick()`, `Shops`,
`Catalog`, `Config`, `State`, `Debug` (`AddShopHere`, `ClearTempShops`, `SetLastVehicle`,
`PlayerVehicle`, `Npc`, `MeshInfo`, `AnimTest`, `SpawnNpc`, `DespawnNpc`, `Sale`). Não há mais
`OpenShop`/`Close`/`IsOpen`/`Rows` (o painel foi removido).

Evento no `_G.MFR`: `vehicle_sold {id=nil, record, model, name, origin, price, shop, location, wanted,
suspicious}`. O MafiaPolice usa `suspicious` e `origin` (venda com `origin="bought"` não conta como
crime); o `record` agora é mínimo (model/name/origin/health), sem MafiaGarage.

**Sem `_G.MafiaGarage`**: nenhuma chamada a `RecordOf`/`Describe`/`UpdateRecord`/`Forget`. Origem =
tag `MafiaEconomyBought` (só leitura; carros comprados na loja do jogo não têm a tag e contam como
roubados, o que paga menos, nunca mais) ou `"stolen"`.

## Dinheiro (verificado ao vivo em sessão anterior)

`BPFL_Economy_C` (`/Game/Nero/Core/Game/Economy/`, CDO fixado num ObjectLibrary):

| Função | Assinatura | Ao vivo |
|---|---|---|
| `GetDinari(ctx, out)` | `out.Dinari` | 5703 |
| `RemoveDinari(n, ctx, out)` | subtrai, clamp em 0 | ok |
| `AddDinari(n, ctx, out)` | soma | ok |
| `GetCost(ItemId, ctx, outSuccess, outCost)` | dois out params | custo do `DT_EconomyUnlockData` |

`TrySpend(n)` lê o saldo, recusa se faltar, debita e confere `antes - n`. `addMoney(n)` lê antes/depois e
loga. O saldo do usuário é sempre anotado antes de teste e restaurado depois.

## Tabela de preços (x1)

Catálogo mantido só como preço base por modelo (sem spawner/classe de veículo). A compra é a da loja
nativa do jogo; o custo de desbloqueio no `DT_EconomyUnlockData` serve de referência e os outros foram
encaixados na escala.

| Modelo | Base | Custo no jogo |
|---|---|---|
| Bolt Model 1 | 600 | 0 |
| Dufort 30 | 1000 | 1000 |
| Beneventi 24 HP | 1000 | 1000 |
| Celeste Mark 2 | 1100 | 0 |
| Celeste Mark 2 (B) | 1200 | 0 |
| Dufort Camionette | 1500 | 1500 |
| Eckhart Solitaire | 1500 | 1500 |
| Trautenberg Rennwagen | 2000 | 1500 |
| Delizia Type 65 | 2500 | 2500 |
| Trautenberg Rennwagen (corrida) | 2800 | 2000 |

Fora do catálogo (avaliação do receptador): Garza Tumulto 1300, Shubert Six Taxi 900, Offroad 2200,
Extreme_RaceCar 3000, Racing_car_1 2800, DufortCamionette_Police 1500; desconhecido 800.

| Desmanche | Preço (x1) |
|---|---|
| Roubado | base × 0,30 × (0,25 + 0,75 × saúde) |
| Comprado (tag) | base × 0,45 × (0,25 + 0,75 × saúde) |
| Carcaça | base × 0,05 |
| Procurado nível 1 | oferta × 0,5; nível ≥ 2: recusa |
| Polícia / tag de missão | recusa sempre |
| Um carro por ponto a cada 120 s; jogador a pé, carro vazio, a até 14 m do ponto |

## Onde é o desmanche (posto do Pasquali / Fence)

Ponto único `fence_pasquali`: **(-102381, 81582, 3604)**, yaw -48 — o `PlayerStart`
`ch_070_race.cp050_drop_off_car`, no pátio do **FenceGalante**, ao lado das torres de combustível
`BPP_FenceGalante_FuelTower_01`. Nome usado nos avisos: "Desmanche do Pasquali"; descrição: "o posto
do Pasquali (o Fence do jogo)".

Evidências (ao vivo, canal w, NeroWorld/Free Ride):

- `BPP_FenceGalante_FuelTower_01_C`: 3 instâncias em (-101220, 82060, 3447), (-101252, 82300, 3447) e
  (-102576, 82489, 3516) — as torres do posto.
- `PlayerStart`s no pátio: (-102381, 81582, 3604) yaw -48 e (-102515, 81603, 3611) yaw 33. O usuário os
  identificou como `ch_070_race.cp050_drop_off_car` e `cp110_drop_off_car`.
- A DataTable `DT_Checkpoints_Main_ch_070_race` (extraída do pakchunk0 com `retoc get`) contém as linhas
  `cp050_drop_off_car` e `cp110_drop_off_car`, na mesma missão do `cp040_drive_to_fence`.
- Rota da missão: `cp040_drive_to_fence` (-52449, 150608, 179, Porto Almaro, ao lado do lockup do Enzo)
  é o ponto onde a **objetivo "dirigir até o fence" começa**; o `cp050_drop_off_car` é a **entrega** no
  pátio do posto, ~845 m depois. O `cp110_drop_off_car` fica no mesmo pátio (segunda entrega da missão).
  Por isso o ponto do desmanche é o pátio do FenceGalante e não o lockup do porto.
- A montagem de inspeção do fence (`Ch_07/FenceCarInspection`) e o WISO `07Race/BP_WISOFenceInspectsCar`
  são da mesma missão (entrega/inspeção do carro no fence).
- O `BP_FenceGalante` é o local de mundo aberto (as torres estão carregadas no Free Ride); o portão da
  localização "Fence" principal (`BPP_PLA_Fence_MainGate`) tem 0 instâncias carregadas (é de missão).
- O NPC do fence é Pasquale: spawner `BP_Spawner_Char_Main_Fence`
  (`/Game/Nero/Core/Spawners/Characters/Main/Secondary/`, char data `DA_Spawner_Char_Main_Fence`) e a
  cine de apresentação `AS_Cine_0213_FenceIntro_T07_Pasquale`.

Vizinhança (ao vivo): o NPC nasceu em (-102131, 81582, ~3650) = ponto + 2,5 m em X, e ficou parado
(assentou no chão). Um teleporte de teste do jogador para +3,5 m/+3,5 m caiu para Z 2683 (fora do piso
do pátio), então **o piso sólido é a área do PlayerStart e o ponto do NPC (+2,5 m em X)**; não use
offsets arbitrários para o jogador. O teleporte de confirmação do jogador no próprio PlayerStart ainda
não foi concluído (o jogador estava dentro de um carro e a recuperação consumiu a janela da trava).
As torres ficam a 9,3 a 13,4 m do ponto.

## NPC do Pasquale e inspeção

- Spawn: `BP_Spawner_Char_Main_Fence_C` (tenta primeiro). **Verificado ao vivo**: ele nasce
  `BP_WingmanMale_C`, com `SKEL_Male_Dummy` e o outfit `OP_Ma_Fence_001` (o char data
  `DA_Spawner_Char_Main_Fence` aponta `Characters/CharData/Wingman/BP_WingmanMale` + `OP_Ma_Fence_001`
  + voz `DA_the_fence_Lexicon_VoiceSpecifier`) — é o Pasquale de verdade, não um civil genérico.
  Se não produzir instância no Free Ride em 5 s, cai para `BP_Spawner_Char_Civ_Worker_Factory_Male_C`
  e depois `BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C` (civil masculino comum). O spawner é criado
  0,5 m acima do ponto (offsets de 2,5 m tentados em ordem); a engine assenta no chão.
- O NPC é marcado com `MafiaEconomyFenceNpc`; o spawner com `MafiaEconomyFenceSpawner`. Na recarga, a
  primeira varredura `GetAllActorsWithTag` destrói os dois (sem duplicar) e recria quando o jogador está
  a até 260 m; acima de 400 m, ou fora do Free Ride/missão/cinemática, é destruído.
- Parado: `AH13AIControllerBase:AddBrainPauseTag` + `StopMovement` + `ClearPawnDesiredLocation`; se a
  IA ainda andar, o tick devolve o NPC ao posto por teleporte (tolerância 2 m).
- Idle: montagem `AM_Civ_Male_Calm_Idle` (`/Game/Nero/Anims/Civilians/Calm/`), tocada via
  `UAnimInstance:Montage_Play`; **verificado ao vivo** no `BP_WingmanMale_C` (`MeshInfo`:
  `ai=true`, `montage=AM_Civ_Male_Calm_Idle`, `mode=0`). Se o AnimInstance ainda não existir no
  nascimento, o tick tenta de novo por alguns segundos e depois aceita o idle natural do AnimBP.
- Venda: E com carro perto **vende direto** (sem painel). O carro é travado
  (`BlockAllPlayerInteractions(true)` + tag `MafiaEconomyInspecting`), o NPC é levado ao lado do carro
  (1,7 m, olhando para ele) e toca a inspeção **primeiro por SEQUENCE na malha**
  (`AS_Sc_Ch07_FenceCarInspection_Entry` via `Mesh:PlayAnimation`, que não depende do slot do AnimBP e
  é o mesmo caminho que o combate a civis usa), depois segura um `_Fidget1/2/3` em loop
  (`NPC_INSPECT_HOLD_S`) e **paga e destrói o carro** no fim. Se a sequence não tocar, tenta a sequence
  de reparo do Pasquale (`AS_Sc_Ch02_PasqualeCarRepair`) e, por último, as montagens
  `AM_Sc_Ch07_FenceCarInspection_*` / `AM_Sc_Ch02_PasqualeCarRepair` no AnimInstance. Sem nada, paga
  após `INSPECT_MIN_S` (3,5 s); teto de 14 s. Depois o NPC volta ao posto e o idle recomeça; a pausa do
  jogo não consome a inspeção.
- Recarga/erro no meio da venda: o carro é destravado; o carro com a tag `MafiaEconomyInspecting` de
  uma carga anterior é destravado na primeira varredura.
- Aviso curto: um Border+TextBlock do mod, só na interação/venda (some em 3–4 s). Não há painel,
  marcador nem dica fixa; a UI nativa do ponto fica para o agente de UI.

## Arquitetura e segurança

- Um loop de 250 ms (`LoopInGameThreadWithDelay`, handle em `_G.MAFIAECO_loop`), recarga por `dofile`
  cancela o loop anterior (`_G.MAFIAECO_loopGen`), remove o aviso/HUD e limpa o NPC por tag.
- Nada de `FindAllOf`/`FindFirstOf` em loop. `StaticFindObject` só de `/Script` (cache permanente).
  `/Game` por `LoadAsset` uma vez e fixado no RootSet (`_G.MAFIAECO_PIN`, ObjectLibrary).
- `GetAllActorsWithTag` só na limpeza por carga; `GetAllActorsOfClass(H13Vehicle)` só na limpeza por
  carga (destravar carros presos). `GetAllActorsOfClass` de spawner de NPC é pontual (Debug).
- Contexto: só age no Free Ride (`H13MissionSubsystem:GetProgressionMode`/`IsActiveJobActivity`, leitura)
  e fora de cinemática; `missions` permite a loja em missão, mas o **NPC nunca é criado em missão**.

## Verificado ao vivo (canal w, 26/11, NeroWorld/Free Ride)

| Teste | Resultado |
|---|---|
| Estado do jogo | mundo `NeroWorld`, jogador válido, `IsGamePaused=false` após despausar; `_G.MafiaGarage` **ausente** (build sem a garagem) |
| Torres do FenceGalante | 3 instâncias de `BPP_FenceGalante_FuelTower_01_C` nas coordenadas acima |
| PlayerStarts do pátio | (-102381,81582,3604) yaw -48 e (-102515,81603,3611) yaw 33 |
| DataTable de checkpoints | linhas `cp050_drop_off_car` e `cp110_drop_off_car` confirmadas no chunk extraído |
| Posto nativo | `BP_RefuellingStation_C` a (11713,-33072,13253); WISOs do Pasquale e do Fence com 0 instâncias no Free Ride |
| Portão do Fence principal | `BPP_PLA_Fence_MainGate_C` com 0 instâncias carregadas |
| Módulo novo | carregou por `dofile`: `Shops=1` (`fence_pasquali`), `Catalog=10`, `PriceOf("Dufort30")=1000`, módulo `economy` registrado, **sem `_G.MafiaGarage`** |
| NPC do Pasquale | `BP_Spawner_Char_Main_Fence_C` produz `BP_WingmanMale_C` (Pasquale, `OP_Ma_Fence_001`), `mesh=true`, `ai=true`, `skel=SKEL_Male_Dummy`; idle `AM_Civ_Male_Calm_Idle` tocando (`mode=0`) |
| Venda no ponto | teste do coordenador no `fence_pasquali` (versão anterior): oferta, pagamento e carro destruído (+56 D); a inspeção não tocou por bug de acesso ao mesh (`GetMesh`, corrigido para `.Mesh`) |
| Inspeção pós-correção | **sequence tocou**: `AS_Sc_Ch07_FenceCarInspection_Entry` via `Mesh:PlayAnimation` no NPC `BP_WingmanMale_C` (`ok=true`, **len=10,8 s**, `prevMode=0` (ABP) -> `mode=1` (SingleNode); `MeshInfo` depois: `mode=1`, `montage=nil`). Sem crash. A montagem (`AM_...`) não é mais o caminho principal; o idle `AM_Civ_Male_Calm_Idle` também foi lido tocando (`mode=0`, montage set) |

## Não verificado / suposições

- O ponto exato do pátio e o Z do chão: vêm do `PlayerStart` do checkpoint (engine); o teleporte de
  confirmação ainda não foi feito nesta rodada (trava do jogador com outro agente / RAM).
- A animação de inspeção depois da correção do mesh: **não testada** ainda. O idle já toca; a sequence
  do Fence é o caminho principal. Se ela não tocar, o fallback de reparo e o tempo mínimo garantem a
  venda; documentar o resultado.
- Um teste anterior de `Montage_Play` com a `AM_Sc_Ch07_FenceCarInspection_Entry` (via `Debug.AnimTest`)
  coincidiu com um fechamento do jogo (RAM/crash) e não foi repetido; por isso a inspeção usa primeiro a
  sequence na malha e só depois as montagens.
- A posição relativa ao WISO nativo: hoje 0 instâncias no Free Ride; em missão o mod fica desligado por
  padrão. Se o usuário ligar "Em missões", o E pode vender junto com a interação nativa no mesmo
  instante — mitigação futura: detectar a interação nativa ativa e não vender.
- Carro comprado na loja do jogo não tem a tag `MafiaEconomyBought` (paga como roubado, menos); sem
  MafiaGarage não há como saber a origem.

## Teste manual (usuário)

1. F12: "Economia (desmanche)" ligado, preços x1. Anote o saldo.
2. Vá ao posto do Pasquali (o Fence do jogo), no pátio das torres de combustível. O NPC Pasquale deve
   estar parado no pátio, com idle.
3. Roube/leve um carro até o pátio, pare, **saia do carro** e aperte **E** perto do ponto.
4. A venda começa direto (sem painel): aviso curto com o nome e o preço; o NPC vai até o carro e
   inspeciona; no fim o carro some e o saldo sobe (aviso "+X D").
5. Com procurado nível 1 a oferta cai pela metade; com 2+ recusa (aviso curto com o motivo).
6. Se estiver no carro, o E avisa "Saia do carro para vender."; sem carro, "Traga um carro até aqui.".

## Estado da sessão / retomar (26/11, fim da rodada)

- **Falta testar ao vivo** a venda completa (carro -> venda -> pagamento) com a inspeção nova nesta
  janela: a sequence já foi verificada isoladamente no NPC (10,8 s, `mode=1`); a venda/pagamento já
  tinham sido verificados na versão anterior. O teste completo está em `tests/fence_sale.lua`
  (espera o NPC e amostra `MeshInfo`/fases).
- **Coordenada do jogador**: outra trava foi apagada/retomada por outro agente durante o teste; o
  jogador chegou a ficar dentro de um carro no subsolo (fora do meu controle) e terminou **a pé em San
  Celeste (-2355, -55364, 15800)**, com a trava de outro agente (`combate-civis`). Não restaurei
  (-1987, -56897, 15501) porque a engine recusou antes e o jogador foi movido por outro agente.
- **Dinheiro**: reconciliado. Antes: **5219**; alvo 5123; `TrySpend(96)` -> **5123** (log
  `-96 Dinari (5219 -> 5123)`). A conta: 5219 - 96 = 5123 (inclui o +56 da venda de teste e +40 de
  outra origem; o gasto de 100 do bodyshop não apareceu neste saldo observado). Saldo final: **5123**.
- **Limpeza**: NPC de teste removido (`Debug.DespawnNpc`), range de spawn restaurado para 260,
  sem carro de teste (os testes abortaram antes de spawnar), sem toast/venda pendente. O NPC do
  Pasquale é recriado quando o jogador chega ao ponto.

## AnimationMode pela propriedade (27/11/2026 — estático, não testado ao vivo)

`USkeletalMeshComponent:GetAnimationMode()` é **void** no SDK (`Engine.hpp:22722`): chamá-lo como
função nunca devolve o modo. O valor está na propriedade `AnimationMode` (TEnumAsByte numérica).

- Helpers novos perto de `npcMesh`:
  - `animMode(mesh)` — lê `mesh.AnimationMode` em pcall e só aceita `type(v)=="number"`;
  - `setAnimMode(mesh, mode)` — chama `SetAnimationMode(mode, false)` (2 parâmetros;
    `bForceInitAnimScriptInstance=false`), com fallback **0 (ABP)** quando o modo é nil.
- `restoreAnimMode` (fim da inspeção do Fence) agora restaura **sempre** que o mesh existe, mesmo
  com `meshPrevMode` nil — antes o `if s.meshPrevMode ~= nil` pulava o restore e a malha ficava
  presa na pose da sequência. Fallback 0 em vez de nil.
- `playInspection` grava `s.meshPrevMode = animMode(mesh)`.
- `Debug.MeshInfo` e `Debug.AnimTest` usam `animMode(m)`; `AnimTest` continua lendo o modo depois
  do `PlayAnimation` para mostrar a transição (0 → 1).
- Não há mais nenhuma chamada a `GetAnimationMode` no módulo.

### Verificar ao vivo
1. Pedir inspeção no Fence: `Debug.MeshInfo` deve mostrar `mode=1` durante a sequência e
   `mode=0` depois de `restoreAnimMode` (a malha volta ao idle do ABP).
2. Simular o caso de falha: se a propriedade não for legível na hora do restore, a malha deve
   voltar para 0 (ABP) e não ficar congelada na última pose.
3. `Debug.AnimTest("seq")` deve imprimir `prevMode=0` e `mode=1` (ou o valor real lido da
   propriedade) sem erro de "UFunction expected 2 parameters".
