# MafiaFood: comida e bebida (build 24975580)

Fonte: `mods/lua/MafiaFood/Scripts/main.lua` (bundle: `MafiaFreeRide/Scripts/food.lua`).
Sondas que embasam as chamadas: `notes/food-probes.md`.

## Fluxo

- A pé, perto de um ponto (`[food] vendor_N`), aparece `MafiaUI.Prompt("Counter"/"Balcão", "E", "food")`.
- E (deferido 200 ms) abre `MafiaUI.CarSelector.Open(spec)`: uma aba, item / preço / efeito, F compra,
  Esc sai. Compra = `MafiaEconomy.TrySpend(preço)`; sem MafiaEconomy recusa ("Till closed"), nunca de graça.
- Consumo imediato + `MafiaUI.Toast` (success para comida que curou, money para o resto).
- Eventos `_G.MFR`: `food.eat {item, healed}`, `food.drunk_level {level}`.

## Chamadas usadas

| Uso | Chamada | Notas |
|-----|---------|-------|
| Vida | `pawn.NeroHealthComponent:GetHealth()/GetMaxHealth()` | jogador: 15 máx no Free Ride |
| Cura | `BPFL_AbilityUtility_C` CDO `:ApplyGenericHealingToActor(pawn, double, pawn)` | classe /Game fixada no RootSet (ObjectLibrary próprio) |
| Cura fallback | `UH13HealthAttributeSet` Health.BaseValue/CurrentValue, teto MaxHealth | só se a nativa não subir a vida |
| Flash de cura | `cm:AddNewCameraModifier(BP_CameraModifier_Heal_C)`, removido após 1,5 s | |
| Bêbado (nível >= 2) | `cm:AddNewCameraModifier(BP_CameraModifier_Drunk_C)` / `cm:RemoveCameraModifier(m)` | põe `MI_PP_Drunk` sozinho |
| Direção bêbada | `AH13Vehicle:SetDrunkDriverMode(true/false)` no carro do jogador (attach parent) | nível >= 2, opção F12 |
| Balanço | `pc:AddYawInput/AddPitchInput` como derivada de seno (sem deriva) | níveis 1..3, só a pé |
| Contexto | missão (H13MissionSubsystem), cinemática (H13CinematicSubsystem), `pc:IsMoveInputIgnored/IsLookInputIgnored`, `MafiaMenu.IsOpen`, modal do MafiaUI | igual ao MafiaEconomy |

## Decisões

- **Alpha do modificador não serve para intensidade**: escrito 0.3, voltou a 1.0 no frame seguinte
  (verificado ao vivo). Por isso: nível 1 = só balanço leve; 2 = pós-processo nativo + balanço;
  3 = pós-processo + balanço forte.
- **Câmera lenta no nível 3: desligada** (`CONFIG.SLOWMO = false`). `TriggerWorldSlowdown` exige um
  `UCurveFloat`; não há curva de desaceleração nos assets (só foco/aim assist). Montar curva à mão viola
  a regra de structs/objetos do AGENT_BRIEF.
- Álcool: pontos 0..10, limiares 1 / 3 / 6, queda 0,4/min (x3 por 120 s depois de comer, e cada comida
  corta 0,5/1/2). Café -2. Tudo no `[food]` do config.ini.
- Limpeza: sóbrio, morte (vida <= 0 zera o álcool), troca de mundo (zera, esquece refs sem tocar),
  desligar no F12, recarga por dofile. `ClearEffects()` remove os efeitos mas mantém o nível:
  o tick seguinte reaplica se ainda estiver bêbado (use `SetAlcohol(0)` para zerar).
- Tecla E: compartilhada. O food cede se MafiaEvents/MafiaJobs reivindicam, se o MCC está saqueando
  (checado de novo após 200 ms), se o roubo de carro acha um carro (`CARTHEFT.findNearestVehicle`),
  dentro de veículo, com menu/modal/cinemática ou entrada bloqueada. Expõe `ClaimsInteract()` para os
  outros mods (eles ainda não consultam; ver pendências).
- Missões: `missions = true` por padrão (comprar não afeta atores); cinemática e entrada bloqueada sempre barram.

## Pontos de venda

Formato: `vendor_N = id|grocery|bar|stall|X,Y[,Z]|Nome[|nomarker]` (Nome vazio = nome bilíngue padrão).
Sem Z: distância só 2D com raio de 6 m (com Z: 3,5 m e |dz| <= 3 m). Até 64 pontos.

| id | tipo | posição | fonte |
|----|------|---------|-------|
| market_sanceleste | grocery | -9674, -46961, 16188 | ator BP_WISOStandTalkingVendorCustomerMix (sonda) |
| market_table | stall | -6390, -42804, 16125 | ator BP_WISOStandBrowseWaresTable (sonda) |
| bar_galante | bar | -46369, 142054 (sem Z) | porta do MafiaInteriors; ponto é a porta, não o balcão |
| bar_ginevra | bar | -57257, 153717 (sem Z), `nomarker` | **posição aproximada, confirmar no jogo** (inverso da afim do mapa); o jogo já tem ícone nativo |

`MafiaFood.Shops()` dá ao MafiaMapMarkers os pontos sem `nomarker` (ids `food_<id>`).

## Verificado ao vivo (canal z, 2026-11-29, NeroWorld)

- `dofile(food.lua)` ok; 4 pontos lidos do ini; saldo 5169 lido.
- `Eat('bread')` com 14/15: +1,0 (teto na máxima) -> 15/15; flash de cura ligado e removido após ~2 s.
- `SetAlcohol(3.5)` -> nível 2: modificador Drunk válido, Alpha 1.0, balanço ativo (dYaw medido -0,045°
  em 2 s: sutil).
- `SetAlcohol(7)` -> nível 3; `Drink('coffee')` -> 5,0, nível 2.
- `ClearEffects()` -> modificador e balanço fora; `SetAlcohol(0)` -> nível 0;
  `FindCameraModifierByClass(Drunk)` = nenhum.
- `map_markers.lua` recarregado; `Dump()` mostra `food_market_sanceleste`, `food_market_table`,
  `food_bar_galante` com títulos/descrições; Ginevra fora (nomarker).

## Não verificado

- Prompt/E/tela do balcão no ponto (jogador estava a ~11 m do mercado; sem trava do jogador).
- Compra real (TrySpend) pela tela; toast.
- Direção bêbada num carro (jogador a pé). Pós-processo na tela (janela atrás do terminal).
- Ponto do Galante (sem Z) e do Ginevra (aproximado).

## Fase 2: barracas automáticas e bolso

### Descoberta de barracas
- As bancas são cenário fixo; os atores são os pontos de animação WISO. A cada 5 s (dentro do tick,
  com tempo) `GetAllActorsOfClass(world, /Script/Nero.NeroBaseAnimSequenceWiActor, out)`. A classe
  é nativa e fica em cache permanente. O filtro é pelo nome da classe (`wiso` + vendor/cookcutveg/
  browsewares/meatseller/market/butcher/fishseller/fruitseller) e só depois a posição é lida, no
  máximo 12 por varredura, dentro de 60 m.
- Classes de mercado que existem nos assets: StandTalkingVendorCustomer{Mix,Male}, VendorCalling,
  MeatSeller_v1, StandCookCutVeg, StandBrowseWares{Table,Stall}, PUPPETStandBrowseWaresTable_NoEntry.
- Pontos a menos de 8 m de qualquer ponto (do ini ou automático) são mesclados. Os novos viram
  `stall` e são gravados em `[food] auto_N = stall_<X/100>_<Y/100>|stall|X,Y,Z|`, até
  `auto_max = 40`; `discover = false` desliga a descoberta. O ícone do mapa vem por `Shops()`.
- Cardápio da barraca: pão, sanduíche, vinho, café.

### Bolso
- No balcão, abas A/D: **Consumir agora** e **Guardar (n/4)**; F compra na aba atual. Com o bolso
  cheio, Guardar é recusado com o toast "Pocket is full" e nada é cobrado.
- Tecla **I**: não tem uso nativo. Lido ao vivo: IMC_Default 32, IMC_OnFoot 71, IMC_Vehicle 37 e
  IMC_Default_UI 129 mapeamentos, sem a tecla I; `IA_Inventory_Tap` fica só na roda do mouse e no LB.
  Registro feito uma vez (`_G.MAFIAFOOD_keyIRegistered`), com despacho por `_G.MAFIAFOOD_DISPATCH.i`.
- A tela usa o CarSelector com as abas **Usar** e **Descartar**. I com o bolso aberto fecha a tela.
  Não abre com o menu F12 aberto, com outra tela modal, em cinemática, com a entrada bloqueada, morto,
  ou montado/entrando. **No carro abre só parado** (< 1,5 m/s; senão avisa "Stop the car first"),
  porque a tela bloqueia a entrada: comer e beber no carro parado é permitido.
- Comida com vida cheia e sóbrio não é consumida ("You are not hungry"), nem do bolso nem na compra.
- Persistência: `[food] pocket = id,id` (gravado a cada mudança).
- API: `Inventory()`, `AddItem(id)` (sem cobrar), `UseItem(slot)`, `DropItem(slot)`, `OpenPocket()`,
  `Buy(vendor, item, "keep")`, `Discover()`, `LastScan()`.

### Verificado ao vivo (fase 2, canal z)
- A tecla I não aparece nos IMC (leitura acima).
- `Discover()`: 78 atores WISO, 3 casaram (TalkingVendorCustomerMix -9674,-46961; BrowseWaresTable
  -6390,-42804; CookCutVeg -8200,-44149,16104). Os dois primeiros foram mesclados aos pontos do ini;
  o terceiro virou `auto_1` no ini. Numa segunda varredura nada foi adicionado.
- Recarga: 5 pontos, `auto_1` lido de volta. Bug corrigido aqui: o `-` no id era recusado pelo parser.
- `AddItem` x4 ok, o 5º devolveu "cheio". `UseItem(2)` (vinho): nível 1, álcool 2.
  `DropItem(1)`: o ini mostrou `pocket = coffee,sandwich`; depois da recarga, `Inventory()` = coffee,sandwich.
- `Buy(stall, 'bread', 'keep')`: saldo 5169 -> 5166, pão no bolso (deixado lá; foi pago).
- `Dump()` do mapa: `food_stall_-82_-442` com o título "Food stall".

### Não verificado (fase 2)
- A tela do balcão com as abas e a tela do bolso pela tecla I, na tela do jogo (a ponte não manda teclas).
- O limite de velocidade no carro.

## Teste manual

1. F12 -> "Food and drink" ligado. Vá à barraca do mercado da praça de San Celeste (ícone no mapa).
2. A pé, junto do vendedor: "E COUNTER". E -> lista; setas, F compra; confira saldo e toast.
3. Num bar, beba 2 grappas: tela borrada (Drunk). Entre num carro: direção bêbada. Coma: passa mais rápido.
4. Pela ponte: `_G.MafiaFood.Status()`, `.SetAlcohol(7)`, `.SetAlcohol(0)`.

## Viagem rápida até as barracas (2026-11-29)

O ícone de cada ponto cujo tipo está em `[food] fast_travel_kinds` (padrão `stall`; lista
separada por vírgula, ex.: `stall,bar`; vazio = nenhum) vira destino de viagem rápida no mapa
nativo. A detecção no mapa é do MafiaMapMarkers (`notes/map-markers.md`, "Viagem rápida");
este módulo faz as checagens e o teleporte. Pontos sem Z ficam de fora (sem chão de referência).

- `Shops()` marca `fastTravel = true` nessas entradas; a descrição do ícone ganha
  "· Viagem rápida disponível".
- `FastTravelCheck(id, inMenu)` recusa com motivo: módulo desligado, tipo fora da lista,
  procurado (`MafiaPolice.Status().level > 0`), tag nativa `Character.FastTravelDisabled`
  no pawn (lida de `UH13CharacterGlobalSettings.BlockFastTravelTag`; é a mesma
  `TagToDisableFastTravel` do `BP_PauseMenuPresenter`, conferido ao vivo), em veículo ou preso a
  um ator (o carro **não** vai junto; toast "Saia do veículo"), cinemática, fora do Free Ride ou
  com trabalho ativo (`H13MissionSubsystem`), entrada bloqueada (só fora do menu).
- `FastTravel(id)`: fade nativo para preto (`PlayerCameraManager:StartCameraFade`, 0,35 s), ponto
  a `FT_DIST_CM` (3 m) do balcão, testando 8 direções a partir da que vem do jogador: linha livre
  a 1 m de altura desde 0,8 m do centro e chão por trace até `FT_MAX_DZ_CM` (2,5 m) do Z do ponto.
  Sem chão carregado (célula longe), põe no Z do ponto + meia cápsula e, com a tela preta, refaz o
  trace a cada 300 ms (até 15 vezes), assentando quando o chão aparece e recolocando se o
  jogador cair. Rosto virado para o balcão (`SetControlRotation`). Toast com o nome do ponto.
- `FastTravelDestination(id)`: só leitura, devolve o ponto, o yaw e "chão"/"sem chão".

Verificado ao vivo (canal z): config lida (`stall`), 10 barracas habilitadas, descrição com o
sufixo no cache do mapa, recusa "Leave the vehicle to fast travel" com o jogador no carro,
trace de chão perto do jogador devolve `hit.Location` em tabela. **Não verificado**: o teleporte
em si (o jogador estava num carro durante toda a sessão; teleportar o pawn preso ao carro foi
evitado de propósito).

### Barraca "no meio do nada" (2026-11-29)

Classes de cada `auto_N` (log `barraca nova`), posição no mapa pela afim de fallback e ícone nativo
mais próximo (unidades do mapa, ~0,85 m cada):

| auto | classe WISO | ícone nativo mais próximo | veredito |
|---|---|---|---|
| 1 (-8200,-44149) | StandCookCutVeg | SAN CELESTE, 142 | praça do mercado, ok |
| 2 (-9068,-40990) | VendorCalling | SAN CELESTE, 181 | ok |
| **3 (2203,-104318,12523)** | StandBrowseWaresStall | Pasquale's Store, 246 | **removida** |
| 4..9 (0..6600, -32700..-38300) | MeatSeller, BrowseWaresTable x3, VendorCalling, CookCutVeg | Bordello, 151..216 | 6 pontos de mercado em ~40x55 m: um mercado; mantidas |

O `auto_3` é um ponto WISO isolado no campo, ~1 km ao sul do resto, 35 m abaixo da praça, sem
outros pontos de mercado perto. Foi gravado às 13:00:18 com o jogador **de carro** (a varredura
aceitava qualquer WISO de mercado num raio de 60 m, sem olhar como o jogador chegaria lá). Saiu do
`[food]` (`auto_3` apagado; a próxima descoberta usa `auto_10`). Os traces de chão não serviram para
confirmar: a 250 m ou mais do jogador nenhum trace bateu (célula não carregada).

Outra causa do "no meio do nada", que vale para todas: o jogo recalculava X/Y dos nossos ícones
para ~4092/5460 (a origem do mundo projetada), empilhando tudo num ponto sem nada. Corrigido no
MafiaMapMarkers (ver `notes/map-markers.md`).

Descoberta endurecida (`DISC.reachable`):
- não varre com o jogador em veículo;
- raio `DISCOVER_RANGE_M` de 60 para **25 m**;
- `DISCOVER_MAX_DZ_M = 3`: o ponto tem de estar a até 3 m dos pés do jogador;
- `DISCOVER_GROUND_M = 1.5`: trace de 1 m acima do ponto até 1,5 m abaixo precisa achar chão.
  O ponto recusado vai para o log uma vez (`barraca recusada (...)`).
Não verificado ao vivo (o jogo caiu antes do reload; ver map-markers.md).

## 2026-11-29 — qualquer banca de mercado vira balcão (trace)

Problema relatado: no mercado, só um ou outro vendedor abria o balcão. Causa: a descoberta casa
pelo nome da classe WISO, e a maioria dos vendedores usa animações genéricas
(`BP_WISOHandsOnWaistFem_C`, `BP_WISOStandArmsCrossed_v1_C`...). Lido ao vivo (canal z): um
`LineTraceSingle` na altura da cintura (centro da cápsula -40 cm) à frente do jogador acerta
`InstancedStaticMesh179` (`SM_TableSquare_01_Cloth_01_a`) cujo dono é `BPP_Market_Day_Props_C`,
o ator empacotado com as bancas do mercado.

`lookStall`: quando nenhum ponto do ini está no raio, até 2 traces curtos (2 m, alturas -40/-70 cm)
com resultado em cache por 0,4 s; se o dono do componente atingido tem "market" no nome da classe,
o jogador está de frente para uma banca e o E abre o cardápio `stall`. Id por grade de 4 m.
Configuração: `LOOK_STALLS`, `LOOK_REACH_M`, `LOOK_HEIGHTS`, `LOOK_CACHE_S`.
Verificado: o trace e o dono da banca (acima); recarga sem erro. Não verificado: o prompt na tela
de frente para uma banca (o jogador já tinha saído do mercado).
