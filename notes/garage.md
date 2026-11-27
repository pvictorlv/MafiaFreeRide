# Garagem e carros do jogador (MafiaGarage, Módulo A da economia) — REMOVIDO EM 2026-11-26

> **Decisão do usuário (2026-11-26): módulo removido do build e do carregamento.** A garagem
> persistente ficou redundante: o jogo já tem a garagem do Enzo (lockup do Free Ride) com todos os
> carros, e a compra de carros também saiu (o jogo já vende na loja do Pasquali). O fonte e o
> `garage.json` ficam no repositório como histórico; nada é apagado. `notes/ECONOMY_SPEC.md` fica
> como registro da fase 2; o contrato atual do MafiaEconomy está em `notes/economy.md`.

Mod: `mods/lua/MafiaGarage/Scripts/main.lua` (+ `enabled.txt`). Rodava como módulo `garage` do
MafiaFreeRide (mesmo estado Lua; entrada no `scripts/build-freeride.ps1`). Menu F12: seção `garage`
do `config.ini` (`enabled`, `world_limit` 0/3/5/8/10, `capacity` 6/12/20/40, `own_on_drive`,
`missions`, padrão desligado). Nenhuma tecla nova: **E** perto da garagem abre o painel (painel
genérico `_G.MafiaMenu.OpenPanel`). Contrato com o MafiaEconomy em `notes/ECONOMY_SPEC.md`.

## O que o jogo expõe num veículo (verificado ao vivo, canal y, 26/11 ~21:30)

`AH13Vehicle` (H13Vehicles.hpp), carros `BP_<Modelo>_C : BP_BaseCar_C`.

| Estado | Ler | Escrever | Ao vivo |
|---|---|---|---|
| Cor externa / interna | `GetExteriorColorName()` / `GetInteriorColorName()` (FName) | `SetVehicleExteriorColorByName(FName)` / `SetVehicleInteriorColorByName` | carros do tráfego e LivingWorld leem `None` (cor padrão do modelo); escrita lida de volta |
| Pintura (livery) | `GetLiveryName()` | `SetVehicleLiveryByName(FName)` | **a livery sobrescreve as cores**: aplicar antes das cores |
| Valores válidos | linhas das DataTables `v.VehicleExteriorColorsTable` / `VehicleInteriorColorsTable` / `VehicleLiveryTable` via `DataTableFunctionLibrary:GetDataTableRowNames(dt, out)` | | Bolt: 13 cores externas (`Default Black White Yellow DarkRed Green ...`), 11 internas, liveries `Default`, `Livery_A..K` |
| Placa | `GetVehicleLicencePlateState()` → tabela `LetterId1..4` + `LettersColor` | `SetVehicleLicencePlateState(tabela)` (struct simples) | 1-2-3-4 branco lido de volta |
| Sujeira, lama, ferrugem, queima, umidade | `GetVehicleDirt/Mud/Rust/Burn/Wetness()` | `SetVehicleDirt(f, rodas)`, `SetVehicleMud(f, rodas)`, `SetVehicleRust(f)`, `SetVehicleBurn(f)`, `SetVehicleWetness(f, rodas)` | ok |
| Capota | `GetVehicleRoofState()` (bool) | `SetVehicleRoofState(bool, instant)` | só leitura testada |
| Motor (ratio) | `GetHealthRatio()` | `SetHealthRatio(f, true)` | ok (fumaça < 0,5, fogo em 0: `vehicle-damage.md`) |
| Lataria | `H13Health:GetHealth()/GetMaxHealth()` (máx. 50) | atributo `H13Health.HealthAttributeSet.Health` `BaseValue`/`CurrentValue` | 35/50 lido de volta |
| Combustível | `GetFuelLevel()` (0..1; `H13VehicleFuel.FuelCapacity = 70`) | `SetFuelLevel(f)` | ok. Também `SetRefuelRate`, `AllowPlayerVehicleFuelDrain` (não usados) |
| Reparo | | `Repair(bAlsoClean)`, `Clean()` | não chamados (são para a oficina do B) |
| Estado salvo nativo | `FH13VehicleSavedState` (H13SaveGame.hpp) com `SaveVehicleStateToAsset`/`LoadVehicleStateFromAsset` | | **não usado**: tem TArrays e soft pointers (regra de structs). Os getters/setters cobrem o mesmo |

Não persistido: amassados e partes quebradas (`DamageZonesState`, `PartsState`, textura de impacto),
rodas customizadas (`SetVehicleWheelVisuals` pede TSoftObjectPtr: proibido passar de Lua), carga,
variante (`SwitchVariantByIndex` existe, mas não há getter do índice atual).

## Lockup do Free Ride

`BPFL_FreerideJob.IsFreerideLockupUnlocked(world, out)` → `bIsUnlocked = false` neste save. O
`BP_FreerideExt_LockupManager_DLC_C` fica em Porto Almaro (-49717, 150186, 69). O lockup é do DLC
(FreeRideExt). O mod só o usa como garagem quando `IsFreerideLockupUnlocked` dá true (checado a cada
30 s). **Não verificado**: lockup destravado e os pontos `pos`/`spawn` dentro dele (`CONFIG.LOCKUP`).

## Garagem padrão (San Celeste)

- `pos` = o ponto de início do Free Ride, na praça (-3989, -55530, 15910). E a até 12 m abre o painel.
- `spawn` = a estrada que passa 22 m abaixo da praça, num ponto amostrado do LivingWorldSpline
  (-5871, -54571, 15424, sentido -125°). Ponto ocupado: desloca 7 ou 14 m ao longo da rua.
- Um ponto anterior, 4 m ao norte da praça, recriou um carro que pegou fogo e explodiu em 10 s
  (provavelmente nasceu dentro de algo). Na estrada, o carro assentou (Z 15475) e ficou parado sem
  dano por 5 s.
- Para guardar, o carro precisa estar a até 35 m de `pos` (a estrada conta). Pontos ajustáveis em
  `CONFIG.GARAGES`.

## Arquitetura

- **Registros** (`record`): `id`, `model` (caminho da classe do veículo), `spawner`, `name`, `origin`
  (`stolen`/`bought`), `appearance{exterior, interior, livery, plate{l1..l4,color}, dirt, mud, rust,
  burn, wetness, roofCollapsed}`, `health` (lataria 0..1), `engineHealth` (ratio), `fuel` (0..1),
  `ownedAt`, `storedAt`, `impounded` (veio pelo limite), `wrecked`.
- **Arquivo**: `MafiaFreeRide/economy/garage.json` (fallback `MafiaFreeRide/economy_garage.json` se
  a pasta não existir), JSON com `schema = 1`, `nextId`, `garage = [record]`,
  `world = [{rec, loc, rot, lastUsed, wrecked?}]`. Gravação atômica igual ao config.ini (`.tmp`,
  `.bak`, rename). Ilegível: renomeado para `.corrupt-<data>` e a garagem recomeça. Os saves do jogo
  não são tocados.
- **Spawn**: spawner do jogo (`BP_Spawner_Vehicle_<Modelo>_C`, LoadAsset uma vez + fixação no
  RootSet como o tráfego). A instância é solta (`RemoveSpawnedActorInstance`) e o spawner destruído.
  Modelo sem spawner (ex.: `BP_ShubertSixTaxi_C`): `World:SpawnActor` da classe (verificado: assentou
  e ficou dirigível). Depois: livery, cores, placa, sujeira etc., combustível, motor, lataria,
  `BlockAllPlayerInteractions(false)`, `bStartEngineOnEntry = true` e as tags (só se o registro tem
  id). Por fim emite `vehicle_state_applied` (o MafiaVehicleDamage rebaseia a saúde).
- **Carros na rua**: virtuais longe, recriados a menos de 150 m do jogador, recolhidos ao registro
  (Describe + destruir) a mais de 250 m (o chão longe descarrega e o carro cairia). Posição
  atualizada a cada 10 s. Queda de mais de 30 m: destruído e recriado na última posição boa. O carro
  em que o jogador está nunca é recolhido. Limite (`world_limit`, padrão 5): o excedente mais antigo
  (por último uso) vai para a garagem como "rebocado", só com o jogador a mais de 60 m dele. Com a
  garagem cheia, um excedente **roubado** deixa de ser do jogador: as tags viram
  `MafiaGarageReleased`, o carro (se vivo) fica no mundo como carro comum, com log e evento
  `vehicle_lost {reason="released"}`. Um **comprado** nunca é solto: vai para a garagem mesmo acima
  da capacidade. Assim `own_on_drive` não enche a rua nem a garagem sem fim.
- **Dono**: `car_stolen` do MafiaCarTheft → `Own(v, "stolen")`. Com `own_on_drive` (padrão sim),
  qualquer carro elegível que o jogador dirige por 3 s de jogo vira dele (cobre o E nativo em carro
  destravado). Elegível: sem tag de missão (mesma lista do roubo) e sem ser carcaça. `Own` chama
  `MafiaTraffic.ReleaseVehicle`.
- **Readoção**: num estado Lua ou mundo novo, uma varredura acha os carros com `MafiaGarageVehicle`
  e lê o id da tag `MafiaGarageId_<id>`. Id já guardado na garagem ou repetido: o carro da rua é
  destruído. Id desconhecido: vira registro. Spawners com `MafiaGarageSpawner` são soltos e destruídos.
- **Segurança**: nenhum `FindAllOf`/`FindFirstOf`. `StaticFindObject` só de `/Script` (cache
  permanente). Atores guardados como endereço + nome e revalidados no `GetAllActorsOfClass` do passo.
  Nada roda com o jogo pausado. Desligado em missão e em job (opção `missions`).
- **Recarga**: estado em `_G.MAFIAGARAGE_S`, loop em `_G.MAFIAGARAGE_loop` (cancelado na recarga),
  tecla E registrada uma vez (`_G.MAFIAGARAGE_DISPATCH`), ouvintes do barramento com dono
  `MafiaGarage`. Modo de teste: `_G.MAFIAGARAGE_TEST_MODE = true` (sem loop, tecla nem menu;
  `_G.MafiaGarage.Tick()`). Grava só se `_G.MAFIAGARAGE_SAVE_PATH` estiver definido.

API completa no cabeçalho do `main.lua` e em `ECONOMY_SPEC.md`.

## Verificado ao vivo (canal y, 21:30–21:45, modo de teste, arquivo de teste no scratchpad)

| Teste | Resultado |
|---|---|
| Describe de carros do tráfego/LivingWorld | leitura completa; cores `None` |
| Spawn com estado (Bolt: Livery_B, Green/Beige, placa 1-2-3-4 branca, dirt 0,8, rust 0,5, mud 0,2, fuel 0,5, motor 0,6, lataria 0,7) | 1ª vez as cores saíram NavyBlue/LightBlue (a livery sobrescreve): ordem corrigida. Depois, **Describe → destruir → Spawn → Describe** deu todos os campos iguais |
| Own → Store → List → Retrieve | `v1 bought` guardado, lista com 1, retirado na garagem, arquivo gravado com o registro |
| Painel | `Interact()` (o mesmo código do E) abriu `garage` com "Retirar: Dufort 30 = motor 100% tanque 35% (rebocado)". `MafiaMenu.Key('enter')` retirou o carro e fechou o painel. Linha "Guardar" aparece para o carro perto |
| Limite | com limite 0, o carro foi para a garagem (`limite de 0 carros na rua ... foi para a garagem`) |
| Virtualizar / recriar | raio reduzido no teste: o carro foi recolhido (destruído, registro mantido) e recriado no mesmo ponto ao voltar o raio |
| Readoção | estado apagado + dofile com o carro vivo: readotado, 1 carro com a tag, sem duplicar |
| Persistência | `dados lidos de ...: 0 na garagem, 1 na rua` ao recarregar; JSON legível |
| Arquivo corrompido | movido para `.corrupt-20261126-214220`, garagem vazia |
| `car_stolen` | `MFR.emit('car_stolen', {vehicle})` num táxi recém-criado: virou `v3 stolen "Shubert Six (táxi)"` |
| Carro dirigido vira seu | com a trava, jogador posto num Bolt sem dono pela interação nativa; depois de ~3 s de jogo `IsOwned = true`. `Store` recusou (longe da garagem). Saída nativa, jogador devolvido à origem a pé, trava apagada |
| Carcaça | o carro do incidente abaixo: `vehicle_exploded` marcou a carcaça; ao sumir, `perdido: explodiu` e saiu do registro |

**Incidente 21:38**: um carro recriado com motor 0,6, no ponto antigo a 4 m do jogador, pegou fogo
("collision" no MafiaVehicleDamage) e explodiu. O jogador ficou intacto (15/15). Causas: o VD contou
a queda 1,0 → 0,6 como batida, e o ponto de spawn ruim. Correções: spawn na estrada e o evento
`vehicle_state_applied` (o VD agora rebaseia, confirmado pelo coordenador). Testes seguintes foram na
estrada, a 22 m.

**Estado real (21:46, depois do build, `dofile` de `MafiaFreeRide/Scripts/garage.lua` fora do modo
de teste)**: loop ativo (varredura feita, `economy/garage.json` lido/gravado), menu F12 com
"Garagem e carros do jogador = LIGADO" e as 4 opções, `_G.MAFIAGARAGE_DISPATCH.interact()` (o que a
tecla E chama) abriu o painel `garage` ("Garagem vazia") e `ClosePanel` fechou. Limite com garagem
cheia (capacidade 0 e limite 0 só no teste, com 2 registros injetados longe): o roubado foi solto
(`deixou de ser seu`), o comprado foi para a garagem. Configuração e arquivo restaurados (vazios).

**Não verificado ao vivo**: o aperto físico da tecla E (a ponte não manda teclas); a capota (só leitura); o lockup; a troca de mapa; o painel com muitos carros
(rolagem é do menu); o carro caindo do mundo; recriar com o jogo pausado (fica pendente; o tick não
roda na pausa).

Limpeza: carros de teste destruídos, ouvintes de teste removidos, globais `GT_*` e de teste apagadas,
arquivo de teste removido, trava apagada.

## Venda (integração com o MafiaEconomy, 21:50)

`_G.MafiaGarage.Forget(vehicle|id, reason?)` tira o registro da rua e da garagem, cancela a recriação
pendente desse id, troca as tags do ator (se houver) por `MafiaGarageReleased` (não é readotado),
grava e emite `vehicle_lost {id, record, reason}` (padrão `"sold"`). Idempotente: a 2ª chamada
devolve `nil, "não registrado"` sem evento. O módulo também ouve `vehicle_sold {id, record, ...}` do
MafiaEconomy (o desmanche chama `Forget(v)` antes de destruir e emite o evento depois; um dos dois
basta).

Verificado ao vivo (estado real, depois do build, carro de teste meu na estrada): `Own` → `v1`;
`MFR.emit('vehicle_sold', {id='v1', ...})` → `vehicle_lost v1 sold`, rua 0 e garagem 0, ator sem a
tag, `garage.json` vazio; 2ª chamada recusada; depois de vários ticks e de uma nova varredura de
readoção, nenhum carro recriado nem readotado. Carro de teste destruído. Não havia carros reais do
usuário no registro.

## Pedidos atendidos em outros mods (coordenador)

- MafiaTraffic, MafiaPolice e MafiaVehicleDamage não removem carros com `MafiaGarageVehicle`
  (inclusive órfãos e o limite de carcaças).
- MafiaVehicleDamage: `Rebaseline(v)` e escuta de `vehicle_state_applied`/`vehicle_repaired`.
- MafiaMenu: painel genérico `OpenPanel`.

## Limitações

- Amassados, partes quebradas, rodas customizadas e variantes não são salvos (ver tabela).
- Um carro que some do mundo por outro motivo (não explosão) fica no registro na última posição e é
  recriado quando o jogador chegar perto.
- `own_on_drive` também pega o carro que o jogador só pegou emprestado. Desligue no menu se não quiser.
- O ponto de spawn da garagem fica na estrada do tráfego: um carro parado ali faz o tráfego desviar.

## Teste manual (usuário)

1. Free Ride. No log: `[MafiaGarage] carregado`, `registrado no menu F12`. F12 mostra
   "Garagem e carros do jogador" com limite, vagas, "Carro dirigido vira seu" e missões.
2. Roube ou dirija um carro por 3 s: log `... agora é do jogador (stolen)`.
3. Dirija até a praça do início do Free Ride (a estrada logo abaixo também conta), saia do carro, vá
   para a praça e aperte **E** (a pé, até 12 m do ponto inicial). O painel mostra "Guardar: <carro>".
   Enter guarda: o carro some e o log diz `guardado`.
4. E de novo: "Retirar: <carro>" com motor e tanque. Enter: o carro aparece na estrada abaixo da praça,
   com a mesma cor, placa e sujeira, destravado e com o motor ligando ao entrar.
5. Deixe um carro seu na rua, ande mais de 250 m e volte: ele continua lá (foi recolhido e recriado).
   Saia do jogo, volte ao Free Ride e vá até o carro: ele está no mesmo lugar.
6. Com 6 carros seus na rua (limite 5), o mais antigo vai para a garagem como "(rebocado)".
7. Arquivo: `...\ue4ss\Mods\MafiaFreeRide\economy\garage.json`.
