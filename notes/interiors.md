# Interiores exploráveis no Free Ride

Estado: **viável sem assets novos**. Verificado ao vivo em 2026-11-27 no Town Hall de San Celeste
(build 24975580). A sonda é `mods/lua/MafiaDevTools/Scripts/interiors_probe.lua`.

## Como o jogo tranca um interior

Um interior fica trancado no Free Ride por duas travas independentes.

**1. Data Layers.** O mundo é um único mapa World Partition (`/Game/Nero/Maps/NeroWorld`), e os
interiores de missão são Data Layers dele. No Free Ride, a camada `*_Locked` fica em `Activated (2)` e
as camadas do interior (`*_BASE_RDL`, `*_Unlocked`, `*_Interior`) ficam em `Unloaded (0)`.

Estados lidos ao vivo no Free Ride:

| Local | Ativas (2) | Descarregadas (0) |
|---|---|---|
| Apartamento (abre com E) | `State_Apartment_BASE_RDL`, `State_Apartment_Unlocked`, `State_Apartment_Zoning` | `State_Apartment_Locked` |
| Town Hall | `State0_SC_TownHall_Interior_Locked`, `State_SC_TownHall_Exterior_Locked` | `State0_SC_TownHall_Interior_BASE_RDL`, `_Interior_Unlocked`, `_Interior_1F_Unlocked`, `State_SC_TownHall_Exterior_BASE_RDL`, `_Exterior_Unlocked` |
| Cathedral | `State_Cathedral_Locked` | `State_Cathedral_BASE_RDL` |
| Brothel | `State_Brothel_Locked` | `State_Brothel_Interior_BASE_RDL` |
| Galante Bar | `State_GalanteBar_Locked`, `State_GalanteBar_Explore` | `State_GalanteBar_BASE_RDL`, `State_GalanteBar_Interior` |

API: `UDataLayerSubsystem` (via `SubsystemBlueprintLibrary:GetWorldSubsystem`).
`GetDataLayerInstanceEffectiveRuntimeState(asset)` lê, e `SetDataLayerInstanceRuntimeState(asset,
state, false)` escreve. O asset vem de `DataLayerInstanceWithAsset.DataLayerAsset`, e há 1677
instâncias no mundo.

**2. Portas.** Cada porta é um `BP_Door_C` (`/Game/Nero/Items/BP_Door`) com flags por instância. As do
Town Hall vêm com `IsUsableForPlayer=false`, `bIsInteractionAvailable=false` e `Locked=false`. As
funções do próprio blueprint, `SetDoorUsableForPlayer(IsUsable: bool)` e `EnableInteraction()` (sem
parâmetros), liberam o E nativo com animação, som e navlink.

## Verificado ao vivo

- A troca de camadas do Town Hall pega e se mantém. O vigia rodou por vários minutos sem precisar
  reaplicar, então o jogo não desfaz a troca enquanto o jogador está por perto.
- Com as camadas trocadas, o interior carrega: decalques, `BP_Light_Wall_Electric_Interior_01_C`,
  `H13AcousticPortal` e 13 portas `BP_Door_TownHall*`. Todas tinham um `BP_InteractableSceneComponent`
  com `unavail=false`, mas o E não aparecia.
- Depois de `SetDoorUsableForPlayer(true)` + `EnableInteraction()`, a porta da frente
  (`BP_Door_TownHallFront_Double_C`, em -11350, -46710, 16410) abriu com E. Teste feito pelo usuário.
- As interações das portas não têm requisito de tag que bloqueie (`PlayerGameplayTagRequirements`
  ignora só `Character.WallPush/CarryingCrate/Climbing/Looting`). O bloqueio era a flag da porta.

- Depois de aberta, a porta fica com `bIsOpen=true` e `bIsInteractionAvailable=false`, porque
  `EnableInteractionAfterClosing=false`: ela continua aberta e perde o E. Isso é o comportamento
  nativo, não uma trava.
- Na área do Town Hall (raio de 60 m em -15500, -47500) há 10 `BP_Door_C`, nenhuma `Locked` ou
  `PermanentlyLocked`. As 9 que não foram tocadas estavam com o E desligado. A décima é a porta da
  frente, que estava aberta.

## Pendente

- O estado do interior por dentro (móveis, luz, buracos) ainda não foi relatado.
- Ainda não se sabe se as portas voltam a `IsUsableForPlayer=false` quando o streaming recarrega o
  prédio. O vigia da sonda reaplica, mas isso não foi observado.
- **Cathedral (testada em 2026-11-27): sem interior jogável.** A porta verde da frente é cenário
  (`StaticMeshActor` com `SM_Cathedral_02_Door_01_a/_b` e maçanetas), e não há nenhum `BP_Door_C` num
  raio de 80 m. `State_Cathedral_BASE_RDL` ocupa uma célula só, então são só alguns props. As outras
  camadas (`State1/2/3_SC_Cathedral_Day`) são estados da praça para a história. `Loc_SanCeleste_*` do
  editor não existe em runtime. Critério que sai daqui: **sem `BP_Door_C` na fachada, não há interior.**
- **Galante Bar (testado em 2026-11-27): funciona.** `unlock("GalanteBar")` trocou 3 camadas
  (`State_GalanteBar_Locked` passou a 0; `State_GalanteBar_BASE_RDL` e `State_GalanteBar_Interior` a
  2). Quando o bar carregou, o vigia liberou sozinho a `BP_Door_GalanteBar_01_a_C` (-45338, 141726,
  169), e o usuário entrou com E. Bom ponto de chegada: (-45526, 141561, 270), yaw 41, de frente para
  a porta. O PlayerStart `cp140_approach_bar` fica 18 m acima e longe da porta.
- O Brothel não foi testado. A posição dele é desconhecida.
- Portas desligadas de propósito (porta falsa contra parede) podem existir. Liberar por raio não
  distingue esse caso.
- O IsIndoor (`UNeroTimeOfDaySubsystem:IsIndoor`) devolveu false em três pontos dentro do Town Hall
  com o interior carregado. Não serve para saber se o jogador entrou.

## As receitas do próprio jogo (BPDA)

O jogo guarda o estado de cada local em data assets `BPDA_<Local>_<Estado>` (em
`Content/Nero/LocationSystem`). Cada um lista as Data Layers que aquele estado ativa:
`BPDA_SanCeleste_TownHall_Unlocked` lista exatamente as 5 camadas do Town Hall. Os 144 estados
estão em `dumps/interior_location_states_bpda.txt`, extraídos com retoc por um subagente. O mapa
de classes de porta por célula está em `dumps/interior_door_cells.txt`. Para criar um interior
novo, a receita é: descarregar o que o estado de Free Ride liga e ativar o que o `_Unlocked` liga.

Candidatos levantados (estáticos, sem teste no jogo):

| Local | Receita | Portas |
|---|---|---|
| Lodge | `GateClosed` off; `GateOpened`, `Interior_BASE_RDL`, `Lighting_Interior`, `Props_*`, `PreExplosion` on (o `BPDA_Lodge_Freeride_Stealth` sem `StealthChallenge`) | `BP_Door_Lodge_*` |
| Villa Anchillini | `Locked` off; `BASE_RDL`, `Lights` on | `BP_Door_Villa_Main` ×4 |
| Brothel | `Locked` off; `Interior_BASE_RDL` on (o jogo também liga `CH07`, decoração de capítulo) | `BP_Door_Brothel_02_Single`, `BP_Door_BrothelBalcony`. Posição não confirmada |
| Citrus Farm | `Locked` off; `BASE_RDL`, `Main` on | `BP_Door_CitrusFarmInterior`, `BP_Door_citrusFarm` |
| Tonnara | `Blocked` off; `Unlocked_BASE_RDL` on | `BP_Door_Tonnara_a` |
| Tannery | nenhuma (o Free Ride já usa `UnlockedCh08PreChase`) | `BP_Door_Tannery_*` |
| Strike Factory | nenhuma (o Free Ride já usa `Factory_Restored`) | `BP_Door_StrikeFactoryDoor` ×7 |

Descartados: Cathedral (sem interior), HorseFarm e NormanRuins (só luz/túnel, sem estado de interior),
Opera (portas não estão no mapa aberto). Docks: baixa confiança.

## Iluminação (análise estática, sem teste no jogo)

- A luz de um interior não vem das camadas, e sim de `BP_LocationState_Lights_C`
  (`/Game/Nero/LocationSystem/BP_LocationState_Lights`). Há 29 desses atores, no nível persistente.
  Cada um tem um mapa `LightStates` (luz -> acesa/apagada), e `StartState()` aplica esse mapa. No
  Free Ride nenhum gerenciador de missão chama o estado do interior, por isso ele fica escuro.
- Galante Bar: `Galante_CH11` (`..._UAID_FC5CEE443C66386302_1788178901`) acende 10 de 12 luzes, todas
  na camada `State_GalanteBar_Interior`. Já `Galante_CH07` (`..._UAID_00BE43BE94CD0F5602_1607589049`)
  **apaga** as 35, inclusive os postes da rua.
- **O MafiaWorld chamava `StartState()` em todos os 29 a cada 60 s à noite**, inclusive nos estados
  que apagam (`Galante_CH07`, `Vineyard_InteriorOff`, `Ext_Mainoff`, `Escape`). Provavelmente isso
  contribuía para o escuro, porque CH07 e CH11 brigam pelas mesmas luzes. **Corrigido em
  2026-11-27:** o MafiaWorld agora cuida só das luzes de fora (`CITY_LOCATION_STATES = false`) e não
  realça classes com `Interior` ou `Desk` no nome (`CITY_LIGHT_SKIP`). Os estados de luz de interior
  ficam com o MafiaInteriors. Ainda não foi testado no jogo.
- Town Hall: as luzes de dentro só existem nas camadas `FreeRide_Stealth_Townhall` (desafio, com
  guardas, viatura e cofres) e `Main_ch_060_townhall` (missão). As camadas do `_Unlocked` não têm
  nenhuma luz.
- O mapa luz -> estado está em `dumps/location_light_states.json`.

## NPCs (análise estática)

- Não existe volume de multidão ou zoneamento para apontar para um interior. A vida do Free Ride
  vem de spawners colocados mais WISOs.
- Opções: (A) ativar uma camada de decoração de capítulo (`State_GalanteBar_Intermezzo_Dressing`),
  com risco de trazer NPCs e gatilhos da história; (C) spawn de civil já verificado
  (`MafiaPedestrians/Scripts/main.lua:781-806`) mais `ANeroBaseAnimSequenceWiActor:RequestProvideToWorldInteraction`
  (`Nero.hpp:1924`), que nenhum mod nosso usou ainda.
- Spawners que servem: `BP_Spawner_Char_Civ_Waiter_Male`, `..._Worker_Clerk_Male`. WISOs:
  `BP_WISOSitChairDrink*`, `LeanDrinkL/R_v1`, `StandDrinkingDuo`, `CardsPlaying`,
  `PetitionerWaiting*`.

## Armadilhas

- **O centro das células não é a posição do prédio.** `WorldPartitionRuntimeCell.DataLayers` +
  `RuntimeCellData.ContentBounds` deram (-28289, -93659, 38164) para o Town Hall, a 500 m e 220 m acima
  do prédio real, porque as células são grandes. A posição certa vem dos PlayerStarts das missões
  (`PlayerStartTag`, por exemplo `Plotline.Main.ch_060_townhall.*`), que estão sempre carregados.
- Interior mais longe que o raio de streaming não tem nenhum ator carregado. Para inspecionar portas,
  vá até lá primeiro.
- Existem desafios de Free Ride nos próprios interiores (`Challenges.FreeRide.Stealth.Townhall`,
  `.Villa`), e cada um tem seu PlayerStart de lançamento. Bons pontos de chegada.

## Caminho B (interiores novos)

Não foi tentado. Paks IoStore em `~mods` carregam e a chave AES circula, mas ninguém publicou geometria
nova para este jogo. O risco é a engine modificada da Hangar 13, os shaders e os materiais. Só vale
depois que o Caminho A estiver esgotado.

## Rodada de 2026-11-27 à tarde (MafiaInteriors ao vivo)

Os 9 interiores acharam todas as camadas das receitas. Portas (classe filtrada, dentro da área):

| Interior | Portas com E | Trancadas pelo jogo | Teste |
|---|---|---|---|
| Town Hall | todas as do prédio | 0 | usuário entrou |
| Galante Bar | 1 | 0 | usuário entrou |
| Lodge | 21 de 33 | 12 (portas de cena) | usuário: a principal abre, tem móveis |
| Villa Anchillini | 4 | 0 | ponte |
| Brothel | 3 (centro real 3549, -38595) | 0 | ponte |
| Citrus Farm | 2 | 0 | ponte |
| Tonnara | 5 (já vinham usáveis) | 0 | ponte |
| Tannery | 8 | 0 | ponte |
| Strike Factory | 13 | 0 | ponte |

Os centros das áreas no mod foram trocados pelo centro medido das portas.

**Luz.** No Galante, com o CH11, as 10 luzes ficam `Active`, mas fracas: teto com Intensity 0.2 (Core
0), mesa 0.1, e as arandelas de parede são spots de 0.8-1.3. O mod chama `SetIntensity` (×3, piso
3.0 na Key e 1.0 na Core) e `SetAttenuationRadius` (×1.5) nas luzes `BP_Light_*` da área, menos
`Streetlamp`/`Exterior`. Teto e mesa ficam com o valor. **As arandelas `BP_Light_Wall_Electric_Single`
voltam ao valor original em menos de 1 s**: algum sistema fora do blueprint reescreve a intensidade
delas a cada quadro (o ator está com tick desligado e o componente é um `SpotLightComponent` comum).
O alcance delas fica. A intensidade no ator (`BP_Light_C.Intensity`) + `SetParametersLights()` também
não resolve: o mesmo sistema volta ao valor fixo. Classe base: `/Game/Nero/Lighting/BP/BP_Light.BP_Light_C`.

**Gente.** Um WISO "em pé conversando" criado pelo mod traz os próprios civis (`BP_CivilianFemale_C`
etc.) e os leva junto quando é destruído. No Galante, 3 WISOs deram 7 civis. Pontos: XY das luzes de
teto (reserva: parede/mesa) e chão = Z da porta mais alta pelo menos 1 m abaixo da luz. Até 3 grupos
por interior, a 3,5 m um do outro; saem quando o jogador passa de 450 m e voltam ao se aproximar. Os
WISOs levam a tag `MafiaInteriors`, e a carga do módulo destrói os de uma carga anterior.
Classes usadas (todas `/Game/Nero/WorldInteractionsLibrary/SharedWIs/...`): StandTalkingDuoFem,
StandTalkingTrioMix_v1, StandSideTalking_MaleFem_V1, StandingPipeSmoking, StandSideTalkingDuo_V3,
StandTalkSoloFem. Resultado do passeio: Galante 3 grupos, Lodge 3, Villa 1+, Brothel 1, Strike
Factory 2, Town Hall 1+ (completa quando mais luzes carregam). **Citrus Farm, Tonnara e Tannery não
têm nenhuma `BP_Light_*` na área, então ficam sem gente**: falta outra fonte de pontos.

Pendente: o usuário ver a luz e a gente do Galante e dos outros; WISOs de bar (sentado bebendo,
encostado no balcão) precisam de móvel e não foram tentados; as arandelas.

**Interiores sem luz (mesmo dia, 17h).** Citrus Farm, Tonnara e Tannery não têm `BP_Light_*`, mas têm
`H13SpatialAudioVolume` (`/Script/H13Audio`, volume de áudio de sala): 2, 7 e 14 na área. O centro
deles vira ponto de gente (chão = porta mais alta 0,5 m abaixo do centro). Resultado: Citrus Farm 5
civis, Tonnara 7, Tannery 5 em 2 de 3 grupos. O terceiro do Tannery ficou vazio: o chão escolhido foi
o da porta do porão (Z 4930) e o jogo não pôs ninguém no WISO. Ordem de preferência dos pontos: luz
de teto, volume de sala, outras luzes.

## Hardening contra o crash de 18:30 (2026-11-27)

O crash `luaH_getshortstr` -> `convert_struct_to_lua_table` (dump em
`production/qa/evidence/crash-2026-11-27-1830/`) é da família do 15:41: leitura de posição
(struct) por UFunction no game thread. Mitigações neste módulo:

- `alive(a)` novo (IsValid + `HasAnyInternalFlags(0x10000000)` + `bActorIsBeingDestroyed` em
  pcall), usado imediatamente antes de cada `K2_GetActorLocation`; `valid()` continua para
  componentes de luz (que não têm o campo de ator).
- **Cache de posição**: `S.posCache[nomeCompleto] = { addr, X, Y, Z }` (novo `actorLoc`). Portas,
  luzes e volumes de sala são estáticos: a posição é lida **uma vez por mundo**, não a cada
  varredura de 15 s. Entrada invalidada quando `GetAddress()` muda (ator recriado pelo streaming);
  o cache é zerado na troca de mundo e a recarga do módulo cria um estado novo.
- **Varredura fatiada**: `boostLights` e `scanRooms` processam no máximo `SCAN_CHUNK = 50` atores
  por chamada, com cursor em `S.lightCursor`/`S.roomCursor`; o resto vai nos ticks seguintes.
  `openDoors`/`inArea` passam pelo mesmo cache; `classMatches` recusa ator morto antes de `GetClass`.
- **Tripwire** (`CONFIG.DEBUG`, padrão `false`): loga `tripwire actorLoc <nome>: <classe> <ator> @
  <endereço>` imediatamente antes do getter; ligar só para investigar um dump.
- `playerLocation` e `loadedDoors` usam `alive` em vez de `valid`.

Parse OK; bundle `interiors.lua` rebuildado. Nada testado ao vivo nesta rodada.
