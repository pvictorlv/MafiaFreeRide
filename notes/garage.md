# Garagem do jogador (MafiaGarage) — REVIVIDA EM 2026-11-28 com outro propósito

> **Histórico.** Em 2026-11-26 o usuário removeu a garagem persistente (carros do jogador
> persistentes na rua, limite, "carro dirigido vira seu"): era redundante com a garagem nativa do
> Enzo. Em 2026-11-28 o pedido foi outro: **uma segunda tecla nas garagens do mapa para guardar e
> retirar carros**, de preferência como ação nativa ("o jogo mostra 2 teclas para ações
> diferentes"), e a aba CARROS SALVOS do bodyshop virando a própria garagem (uma fonte só). O
> módulo voltou ao build com esse comportamento; o de antes não volta.

Mod: `mods/lua/MafiaGarage/Scripts/main.lua` (módulo `garage` do MafiaFreeRide; entrada em
`scripts/build-freeride.ps1` e na lista `MODULES` do loader, logo depois do `bodyshop`).
Teste puro: `mods/lua/MafiaGarage/tests/garage_logic.lua`.

## Comportamento

- **Dirigindo** perto de uma garagem (carro a até `storeRadius` do ponto, ou a 15 m do ponto de
  saída) aparece `G — GUARDAR CARRO`. G: o carro precisa estar quase parado (2 m/s), não ser
  carcaça nem de missão, e o jogador ser o motorista. O jogador desce pela saída nativa
  (`NeroVehicleDismountAsyncAction:DismountCharacterFromVehicle`, opção F12 "Descer do carro ao
  guardar"; sem ela, aviso "saia do carro"). Com o jogador a pé e o carro vazio, o carro é lido e
  destruído e entra na lista. 20 s sem descer, outro carro ou G de novo: cancela.
- **A pé** na garagem: G (ou a tecla secundária nativa no Enzo) abre a lista (painel do
  MafiaMenu): `Guardar: <último carro>` se ele está parado na garagem e vazio, e `Retirar: <carro>`
  para cada registro (motor e tanque). Retirar cria o carro na rua da garagem (spawner do jogo,
  ~1-2 s), aplica tudo, destrava e liga o motor ao entrar.
- **Garagem do Enzo**: o E nativo continua abrindo a tela de garagem do jogo. A ação SECUNDÁRIA do
  `BP_Garage_C.Interaction` é ligada pelo mod (texto "Guardar / retirar carro"; a tecla é a
  `IA_Interact_Secondary` do jogo) e tratada no gancho
  `/Script/H13InteractionSystem.H13InteractableComponent:OnInteractionInputStarted` com tipo 1,
  filtrado pelo endereço do componente que ligamos. Com ela ativa, o aviso G a pé não aparece lá.
  Dirigindo, vale o aviso G (a interação nativa é a pé).
- Registros ficam até serem apagados. `status = "stored"` (na garagem) ou `"out"` (na rua, ligado
  ao ator pelas tags). Um `out` com o carro vivo não sai de novo ("já está na rua"); um `out` cujo
  carro sumiu (jogo reiniciado, destruído, vendido) aparece como "(perdido)" e pode ser retirado
  de novo com o último estado gravado.

## Tecla (decisão e arbitragem)

- `CONFIG.KEY = "G"` (config.ini `[garage] key = G`; registrada uma vez por estado Lua: trocar
  exige reiniciar o jogo). Teclas dos mods hoje: E (roubo/saque/oficina/desmanche), F12,
  setas/Enter/Esc, H/R/X (aliados), H/J/K/L (jobs), B (polícia), Ctrl+F5..F8 (DevTools). G era só
  a oficina móvel do bodyshop (`CONFIG.MOBILE`, ligada enquanto não há oficinas fixas).
- **Arbitragem**: a garagem só age no G quando o aviso dela está na tela (ou com o painel dela
  aberto / guardar em andamento). O `onKey("g")` do bodyshop pergunta
  `MafiaGarage.OwnsKey("G")` antes de abrir a oficina móvel; true = não abre. Fora das garagens o
  G continua sendo a oficina móvel. Com o bodyshop, o menu F12 ou outro painel aberto, o aviso da
  garagem some e o G não é dela.

## Garagens (`CONFIG.GARAGES`)

| id | pos (jogador / centro) | spawn (saída) | estado |
|---|---|---|---|
| `enzo` | (263, -55558, 15573): ponto da interação nativa | (-5871, -54571, 15424, yaw -125): rua verificada em 26/11, ~60 m | pos e secundária **verificadas** 28/11; spawn **a recalibrar** mais perto |
| `torrisi` | (92766, -96072, 16221): o prédio `BPP_PLA_SideBuildings_Garage_01_C` | nenhum | **não verificado** (nunca teleportar: cai do chão antes do streaming) |
| `pasquali_gas` | (-102381, 81582, 3604): o ponto `fence_pasquali` | nenhum | **não verificado** como garagem |
| `pasquali_store` | desconhecido (ícone `The_Fence`) | nenhum | `enabled = false` até calibrar |

- Sem `spawn`, a retirada usa o ponto onde o último carro foi **guardado** naquela garagem
  (`spots[garagem]` no arquivo, gravado a cada Store: um lugar onde um carro estava de pé). Sem
  nenhum, recusa com "sem ponto de saída nesta garagem". Ocupado: desloca 7/14 m ao longo do yaw.
- Raios: `promptRadius` (a pé, cm), `storeRadius` (carro), `SPAWN_ACCEPT_RADIUS` 15 m em volta do
  spawn, `PANEL_CLOSE_RADIUS` 30 m.
- **Calibração**: `MafiaGarage.MarkHere("torrisi")` imprime `pos = {...}` (jogador) e
  `spawn = {...}` (carro atual/último a até 30 m, com yaw) prontos para colar; só imprime.
- **Mapa**: `MafiaGarage.Shops()` entra no `shopList()` do MafiaMapMarkers; só garagens
  `enabled` + `verified` (+ `marker ~= false`): hoje só a do Enzo.

## Registro e arquivo

- Arquivo: `MafiaFreeRide/economy/garage_cars.json` (fallback ao lado do `config.ini`; o
  `economy/garage.json` schema 1 do módulo antigo não é lido nem apagado). JSON
  `{ schema = 2, nextId, cars = [record], spots = {garagem = {X,Y,Z,Yaw}}, migrated }`. Gravação
  atômica (`.tmp`, `.bak`, rename); ilegível vira `.corrupt-<data>` e o próximo candidato
  (`.bak`, `.tmp`) é lido.
- `record = { id = "g<n>", model (chave, ex. Dufort30), modelClass (caminho da classe), spawner,
  label? (nome dado no bodyshop antigo), look, condition = {engine, body, fuel}, status, garage,
  origin ("garage"|"bodyshop"), legacyId?, savedAt, storedAt }`.
- `look` = os campos do registro do bodyshop: `exterior, interior, livery, plate{l1..l4,color},
  roof, dirt, mud, rust, burn, wetness, engineStage, rim, tire, kit, hiddenParts, accessories,
  perf`. Ausente = não mexe. Lido por `MafiaBodyshop.CaptureLook(v)` e aplicado por
  `MafiaBodyshop.ApplyLook(v, look, true)`; sem o bodyshop, o básico (cores, livery, placa,
  sujeira, capota) pelos getters/setters da tabela abaixo. Depois do visual: combustível, motor,
  lataria, destravar, `bStartEngineOnEntry`, tags e `vehicle_state_applied` (o MafiaVehicleDamage
  rebaseia; senão a diferença vira "batida", incidente 21:38 de 26/11).
- **Importação do bodyshop**: no primeiro passo com o bodyshop carregado,
  `MafiaBodyshop.LegacySaved()` (registros normalizados do `bodyshop_saved.json`) vira registros
  `origin = "bodyshop"`, guardados, com o nome antigo como `label`. `migrated.bodyshop = {at,
  count}` marca: nunca repete. O `bodyshop_saved.json` não é alterado (cópia de segurança) e o
  bodyshop não grava mais nele. No disco do usuário o arquivo tinha 0 carros em 28/11.

## Aba GARAGEM do bodyshop (antes CARROS SALVOS)

Lista os registros da garagem pela API: `Registrar este carro na garagem` / `Atualizar na
garagem: X` (o carro fica na rua, status `out`), `Aplicar visual: X` (registros do mesmo modelo;
grátis, como antes), `Retirar: X` (guardados; nasce no spawn da vaga ou 8 m à frente do jogador)
e `Apagar: X` (com confirmação). Garagem desligada: aviso "A garagem está desligada (F12:
Garagem)" e nenhuma ação.

## O que foi largado do módulo antigo (e por quê)

- Carros persistentes na rua (virtualizar/recriar a 150/250 m, queda do mundo, posição a cada
  10 s): o pedido é guardar/retirar; manter carros vivos pelo mapa era a parte redundante.
- `world_limit` e reboque do excedente; `own_on_drive` ("carro dirigido vira seu"); `Own` no
  `car_stolen`; soltar carro roubado com a garagem cheia: existiam para a persistência na rua.
  Agora um carro só vira registro quando o jogador guarda ou registra.
- Lockup do DLC como garagem: não verificado e fora da lista do usuário.
- Readoção por varredura de tags ao carregar: desnecessária, as tags no ator bastam (Store e
  RecordIdOf leem a tag). Ficou só a limpeza de spawners `MafiaGarageSpawner` órfãos.
- Mantido: leitura/aplicação de estado, tickets do spawner, JSON e gravação, recarga segura, modo
  de teste (`_G.MAFIAGARAGE_TEST_MODE`, grava só com `_G.MAFIAGARAGE_SAVE_PATH`), painel, `ErrText`.

## API (`_G.MafiaGarage`)

`Store(v, {anywhere?, garage?})`, `Register(v)`, `Retrieve(id, {location?, garage?, callback?})`,
`Delete(id)`, `List()`, `Get(id)`, `RecordIdOf(v)`, `DisplayName(rec)`, `ErrText(err)`,
`IsEnabled()`, `SetEnabled(b)`, `OwnsKey(name)`, `NearestGarage(pos?)`, `OpenPanel(garageId?)`,
`PanelRows(garageId)`, `PanelSelect(row)`, `Key()`, `Tick()`, `Save()`, `Shops()`, `MarkHere(id?)`,
`Native()` (diagnóstico da secundária), `_test` (lógica pura). Eventos: `vehicle_stored`,
`vehicle_retrieved`, `vehicle_lost {reason="deleted"}`, `vehicle_state_applied`.

F12 (`[garage]`): `enabled`, `capacity` 12/20/40/80 (padrão 40), `auto_exit`, `native_secondary`,
`missions` (padrão desligado: fora do Free Ride/job a garagem não age).

## Segurança

- O único `FindFirstOf("BP_Garage_C")` roda a cada 2 s **só** a menos de 150 m da garagem do Enzo
  e só enquanto o ator não está em cache (achado, para). O cache (ator, componente, secundária) é
  revalidado com `valid()` + endereço + nome antes de cada uso; longe (>150 m) ou troca de mundo,
  é esquecido sem tocar nele. O achado precisa estar a até 50 m do anchor.
- O gancho registra uma vez por estado Lua (`_G.MAFIAGARAGE_hookRegistered`) e só compara o tipo e
  o endereço do componente; a ação roda em `ExecuteInGameThread` pelo despacho atual
  (`_G.MAFIAGARAGE_DISPATCH`), então `dofile` troca o código sem duplicar.
- Veículos nunca ficam guardados entre passos (endereço + nome; `GetAllActorsOfClass` só em ação
  pontual ou com spawn/guardar em andamento). Nenhum `ExecuteWithDelay`/`LoopAsync` (o thread
  assíncrono corrompeu o heap Lua, minidump de 28/11 18:22): só `LoopInGameThreadWithDelay`.
- Desligar no F12 desliga a secundária nativa (`SetInteractionEnable(false, 1)`,
  `SetCurrentState(0)`), esconde o aviso, fecha o painel e cancela o guardar.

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
| Combustível | `GetFuelLevel()` (0..1; `H13VehicleFuel.FuelCapacity = 70`) | `SetFuelLevel(f)` | ok |
| Estado salvo nativo | `FH13VehicleSavedState` (H13SaveGame.hpp) | | **não usado**: TArrays e soft pointers (regra de structs). Os getters/setters cobrem o mesmo |

Peças do bodyshop (aro, pneu, kit, peças escondidas, acessórios, desempenho) não têm leitura de
volta no carro: o bodyshop guarda o estado pago por carro na sessão (`S.modsByCar`) e o
`CaptureLook` lê de lá; o `ApplyLook` num carro novo reinstala e atualiza esse estado.

## Verificado

- Ao vivo em 28/11 (sonda `production/qa/live/garage_secondary_probe.lua`): ligar a secundária do
  `BP_Garage_C` (as chamadas do `nativeApply`); o aperto dispara `OnInteractionInputStarted` com
  tipo 1 e a tela nativa NÃO abre. Getters/setters do carro e spawn pelo spawner: módulo de 26/11.
- Fora do jogo (lupa, Lua 5.4, stubs): `garage_logic.lua` 74 ok / 0 falha (com a regra "importa
  uma vez" e o limite de velocidade removidos, 2 falhas: o teste pega); `bodyshop_logic.lua` 180
  ok. Parse (luaparser) e compilação (lupa) dos fontes e bundles.

## Pendente ao vivo (não exercitado)

Todo o módulo novo: o despacho real da secundária pelo módulo; guardar dirigindo (a saída nativa
do JOGADOR por `DismountCharacterFromVehicle` só foi usada em NPCs); retirar com o visual completo
do bodyshop num carro recém-criado; a aba GARAGEM; a importação; a arbitragem do G com a oficina
móvel; o marcador no mapa (pode duplicar o ícone nativo da garagem do Enzo); os pontos das três
outras garagens.

## Limitações

- Não persistido: amassados/partes quebradas, rodas por `SetVehicleWheelVisuals`, variante.
- Um carro `out` desmanchado no Pasquali ou destruído continua no registro como "(perdido)" e pode
  ser retirado de novo (o `vehicle_sold` do MafiaEconomy não traz o ator nem o id).
- O ponto de saída do Enzo fica na estrada do tráfego: um carro parado ali faz o tráfego desviar.
- O bundle `map_markers.lua` não foi regenerado nesta entrega: o fonte do MafiaMapMarkers tem
  mudanças de outra sessão (marcadores de jobs) em andamento; o próximo build leva as duas.

## 2026-11-28 — Tela da garagem no estilo nativo (MafiaUI.CarSelector)

- G (ou toque no E na porta do Enzo) abre `openGarageUI` → CarSelector; sem MafiaUI ou com F12
  "Tela da garagem" desligado, cai no painel antigo. Abas: CARROS GUARDADOS (F retira) e GUARDAR
  (último carro parado na garagem e vazio; F guarda). Ficha: modelo, motor (estágio), placa,
  pintura, situação; barras de saúde do motor, lataria e tanque (dados do registro; potência/
  peso nativos não são legíveis sem a tela do jogo).
- **Prévia**: o carro focado nasce pelo mesmo `spawnRecord` no ponto de saída da garagem
  (`freeSpawnPoint`), com tag `MafiaGaragePreview`, sem tags da garagem e com interação bloqueada;
  debounce 350 ms; destruído ao trocar foco/fechar; varredura por tag ao abrir, fechar e carregar.
  O palco nativo (`StagePos`, 25 m abaixo) não tem piso fora da tela do jogo (visto ao vivo).
  Garagem sem ponto de saída: variante sem carro (fundo preto e nome grande).
- **Toque x segurar no E (Enzo)**: ao vivo, o E dispara `OnInteractionInputStarted` com tipo **0**
  (primária), nunca 1. Gancho v2 (`MAFIAGARAGE_hookV2Registered`) despacha 0 e 1; o tipo 0 só marca
  o aperto e `OnInteractionInputEnded` decide: até 0,45 s abre a nossa tela; mais que isso, só a
  nativa. Sem evento de soltar, espera 2 s e só abre se o view target ainda for o pawn.
- **Aviso por cima da tela nativa**: a pé, `tickPrompt` esconde o aviso quando o view target não é
  o pawn (a tela nativa usa um CineCameraActor).
- Painel antigo: espaço antes da coluna direita (`bonus #2engine 100%`).
- Testes: `garage_logic.lua` 90 ok / 0 (16 novos: toque, placa, ficha).

## 2026-11-29 — Pontos medidos ao vivo e ajustes

- Garagens ligadas (`CONFIG.GARAGES`, medidas com o jogador em frente à porta; pos = spawn):
  Enzo (aviso G + secundária nativa invisível; saída em -166,-56002), Villa Torrisi (38101,41031),
  loja do Pasquale (1692,-104148), Porto Almaro (-26681,129892), L'Antica Riva (150612,108676),
  Fontanella (-78852,-144817), Collezolfo (-186504,-40708). Posto do Pasquale: desligado, sem medição.
- No Enzo a secundária nativa funciona mas não aparece: o aviso da garagem nativa só desenha a ação
  principal (troca de classe, SwapInteraction e UI_InteractionSwapped não mudaram isso). O aviso G
  do mod aparece também lá.
- `freeSpawnPoint` trata o jogador como obstáculo: com pos = spawn, o carro (e a prévia) nascia em
  cima do jogador e o empurrava para dentro da garagem. Agora sai no próximo deslocamento (7 m).
- Testado pelo usuário em jogo (guardar, retirar, pontos novos).
