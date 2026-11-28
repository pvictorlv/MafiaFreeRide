# Marcadores das lojas no mapa nativo (MafiaMapMarkers)

Módulo: `mods/lua/MafiaMapMarkers/Scripts/main.lua` (+ `enabled.txt`). Projetado para rodar
como módulo do MafiaFreeRide (`'map_markers' = 'MafiaMapMarkers'`, a pedir ao coordenador).
Não altera o MafiaEconomy; lê `_G.MafiaEconomy.Shops` em runtime (se não existir, não faz nada).

## Problema

O MafiaEconomy desenha os marcadores só no HUD (screen space). O mapa nativo do jogo
(menu de pausa) usa outro caminho: `UPauseMenuMapTabController.MapIconsCache`, um
`TArray<UMapIconData*>`, mais o `UPauseMenuMapTabDataModel.MapIcons` que existe só com o
mapa aberto.

## O que foi verificado ao vivo (canal y)

Sessão de 26/11 (antes do restart por RAM) e depois do restart, em NeroWorld/Free Ride:

| Fato | Evidência |
|---|---|
| O controller existe com o mapa FECHADO, como subobjeto de `BP_PauseMenuPresenter_C` (dentro de `BP_GameUI_C` no PersistentLevel) | `FindAllOf('PauseMenuMapTabController')` devolve 1 instância; `path()` mostra `...BP_GameUI_C_....BP_PauseMenuPresenter_C_....PauseMenuMapTabController_...` |
| O cache tem 119 `UMapIconData` já com o mapa fechado | `ctrl.MapIconsCache`, `#cache == 119` |
| `UMapIconData` campos confirmados | `IconTitle` (FText, `:ToString()`), `IconDescription`, `AdditionalInfo`, `XPosition`, `YPosition`, `Rotation`, `bIsActive`, `bIsVisible`, `bIsOffscreen`, `bIsMissionOnly`, `bIsIconNew`, `bIsPinned`, `ZIndex`, `IconCategory`, `SubIconType` (FString) |
| `GetIconIDStr()` devolve o ID do ícone | ex.: `SanCeleste`, `The_Fence`, `The_Fence_-_South`, `Porto_Almaro`, `Vineyard`, `Apartment`, `Refueling_06`, `BP_PhotoSpot_Torrisi_C` |
| Categorias | 4 = Location (lojas/fast travel), 5 = Collectible, 6/7/8 = nomes de local, 9 = Challenge, 10 = RacePoints, 11 = Other |
| As posições X/Y do cache ficam **0** até o mapa ser aberto | Na sessão 1 (mapa tinha sido aberto) os ícones tinham X/Y ~1255..7507; após o restart (mapa nunca aberto) todos estão em 0 |
| O data model não existe com o mapa fechado | `FindAllOf('PauseMenuMapTabDataModel')` = 0; `ctrl.BaseDataModel` inválido |
| `BP_MapBoundsVolume_C` (1 no mundo) | ator em (-305698, -305807, -51100), escala (612000, 510000, 102398), BoxExtent base (1,1,1); usado pelo HUD/minimapa (`Msg.UI.NoesisHUD.MiniMap.VolumeEntered`) |
| `BP_FastTravelManager_C` existe no mundo | 46 entradas em `TeleportLocations`; `WorldUnlockLocations`; `IconUnlockCPMap`. **NÃO ler esses TMap**: `ForEach` com callback Lua derrubou o jogo (access violation em `UObjectBase::setup_member_functions`) e `tl:Find("The_Fence")` (string e FName) travou/derrubou de novo. TMap do jogo está proibido neste trabalho |
| Funções BP relevantes (reflexão) | `SendIconMessage(Message: FNeroUIMapIconMessageData)`, `ShowLocationIcon(LocationID: FString)`, `ActivateUnlockedFastTravelIcons(CurrentLoc)`, `IsLocationUnlocked(Location, out Unlocked)` |
| Hooks em UFunctions de BP **não disparam** neste build | `RegisterHook` aceita o caminho e devolve ids, mas `ftm:ShowLocationIcon()` e `fm:SendIconMessage()` não acionam o callback; hooks `/Script` funcionam (testado com `K2_GetActorLocation`) |
| Canais de mensagem do mapa (strings do BP_FastTravelManager) | `Msg.NeroUI.Map.IconActivated`, `Msg.NeroUI.Map.IconDeactivated`, `Msg.NeroUI.Map.FastTravelAction`, `Msg.NeroUI.Map.ChallengeIconActivated` (registrados nativamente; não estão no DefaultGameplayTags.ini) |
| Payload | `FNeroUIMapIconMessageData` (NeroUI.hpp 0x60): IconID FName, IconTitle FText, IconDesription FText, IconType FGameplayTag, OptionalTag FGameplayTag, bIsActive, bIsFastTravel, IconActor TWeakObjectPtr, WorldLocation FVector |
| `GetActorDescs` | `UWorldPartitionBlueprintLibrary:GetActorDescs(TArray<FActorDesc>&)` existe (Engine.hpp 24685), mas ao vivo devolveu **0 descritores** (provável stub em build cozido). Não serve para calibrar |
| Atores de fast travel | 165 `BP_FastTravelDummy_C` (variantes char/horse/vehicle) no mundo; `K2_GetActorLocation` liberado. São a única fonte segura de posições de mundo |
| Rótulos dos dummies | O `.umap` gerado (`NeroWorld/_Generated_/DU0X...umap`, 122 KB no Zen / 74 KB legado) tem os rótulos `FastTravel_sanceleste_char`, `FastTravel_fence_char`, `FastTravel_porto_char`, etc., mas **não** guarda os transforms (não há runs de doubles de mundo no `.uexp`); o runtime batiza os atores com nomes genéricos `..._UAID_...` |

## Como o módulo funciona

1. Acha o `UPauseMenuMapTabController` (uma vez por mundo, `FindAllOf` pontual; o
   `NotifyOnNewObject` ainda não foi usado).
2. Cria/atualiza um `UMapIconData` por loja em `MapIconsCache`, com:
   - `IconTitle` = nome curto da loja; `IconDescription` = descrição;
   - `AdditionalInfo` = `MafiaMapMarkers:<id>` (marcador interno para achar/adotar os nossos);
   - `IconCategory = 4` (Location), `ZIndex = 20`, `bIsActive/bIsVisible` conforme o menu;
   - `XPosition/YPosition` calculados por uma transformação afim `mundo -> mapa`.
3. A transformação:
   - **Fallback** `CONFIG.FALLBACK_AFFINE`, derivado de dois pontos aproximados
     (praça de San Celeste e porto): `mapX = 0.011706*x + 0.000654*y + 4055.72`,
     `mapY = -0.000654*x + 0.011706*y + 5520.14` (~0,85 m por unidade). É uma
     aproximação; pode errar dezenas de metros.
   - **Calibração automática (ICP, sem nomes)**: quando o mapa é aberto, o controller
     preenche X/Y dos ícones do jogo. O módulo pega os ícones de local do cache
     (categorias 4/6/7/8, X/Y ≠ 0), agrupa os 165 atores de fast travel por proximidade
     (`CLUSTER_RADIUS` = 30 m, ~55 locais), projeta os clusters com a transformação
     atual e casa cada ícone com o cluster mais próximo (raio inicial 500 unidades,
     caindo 30% por iteração). Refaz os mínimos quadrados `mapX = A*x + B*y + C`,
     `mapY = D*x + E*y + F` e repete até 8 vezes. Rejeita se o resíduo médio >
     `CONFIG.CALIB_MAX_RESIDUAL` (50), se houver menos de `CALIB_MIN_INLIERS` (6)
     pares com erro individual <= `CALIB_INLIER_ERR` (80) ou se as duas âncoras
     conhecidas errarem mais de `ANCHOR_TOLERANCE` (300). O critério de inliers foi
     apertado depois do teste offline (ver abaixo), que mostrou um casamento errado
     com resíduo baixo.
   - A calibração é pesada: roda uma vez por mundo, apenas quando há posições no cache,
     fora do hook (o hook `OnMapInitialized` apenas marca a flag; o tick de 2 s executa).
     Usa `LoadAsset` do caminho completo do dummy + `GetAllActorsOfClass` (sem
     `FindAllOf` dentro do loop).
4. Hook pós em `/Script/NeroUI.PauseMenuMapTabDataModel:OnMapInitialized` (nativo) para
   detectar a abertura do mapa, calibrar e tentar injetar também em `dataModel.MapIcons`.
5. Menu F12, seção `[map_markers]`: `enabled` e `markers` ("Mostrar no mapa nativo").
   Desligar não remove os ícones (TArray não tem Remove no Lua): marca os nossos como
   `bIsActive=false/bIsVisible=false`.
6. Recarga por `dofile`: cancela o loop antigo por geração, desregistra o hook antigo e
   adota os ícones já presentes (pelo `AdditionalInfo`), sem duplicar.

API `_G.MafiaMapMarkers`: `State`, `Config`, `Status()`, `Refresh()`, `Calibrate()`,
`Test()`, `Dump()`.

## Verificado ao vivo (sessão final, canal y, NeroWorld/Free Ride)

- `dofile` do módulo sem erro de sintaxe; registra no menu F12 (`[map_markers]`) e cria o loop.
- Controller achado: na recarga com o mundo já carregado, `FindAllOf('PauseMenuMapTabController')`
  devolve 1. O `NotifyOnNewObject` sozinho não pegou o controller que já existia; por isso o
  módulo faz uma busca no load e, se falhar, até 5 tentativas espaçadas no tick (limitadas).
- **Injeção no cache confirmada**: o cache passou de 119 para 123 ícones. Os quatro
  (`Concessionária Celeste`, `Oficina e posto`, `Desmanche do vale`, `Receptador do porto`)
  estão no `MapIconsCache` com `AdditionalInfo = MafiaMapMarkers:<id>`, `IconCategory=4`,
  `bIsActive/bIsVisible=true` e X/Y do fallback (ex.: porto em 3540,2/7317,5, quase o
  `PORTO ALMARO` da sessão 1). O append funciona via `arr[n+1] = obj` (o `Add` não é
  documentado; a atribuição por índice foi aceita).
- `LoadAsset` do caminho completo `.../BP_FastTravelDummy.BP_FastTravelDummy_C` +
  `GetAllActorsOfClass` devolveu **165 atores**, agrupados em **54 clusters** (3 variantes
  char/horse/vehicle por local; dois locais ficaram com 6). Os elementos do array de saída
  vêm como `RemoteUnrealParam` e precisam de `:get()` antes de `valid()`.
- Teste do ICP com as posições de mapa da sessão 1 (não há como abrir o mapa pela ponte):
  - só os 5 ícones de categoria 4: afim com resíduo 6,7, mas um par errado
    (`FenceSouth` casado a 296 unidades) e âncoras errando 121/177;
  - conjunto maior (27 ícones de nome + categoria 4): resíduo 59,6, 11 inliers < 80,
    âncoras errando ~185, mas a escala em X (0,0137) difere muito da do ajuste de 5 pontos
    (0,0093). Conclusão: o casamento por proximidade ainda não é confiável com o fallback
    como ponto de partida; por isso o módulo **mantém o fallback** e só aceita a calibração
    automática com 6+ inliers e âncoras dentro de 300.
- Sem o mapa aberto, `XPosition/YPosition` de todos os ícones do cache ficam em 0; a
  calibração automática (e a posição exata) depende de o usuário abrir o mapa uma vez.

## Limitações e suposições

- **Anexar a TArray**: o Lua do UE4SS documenta índice, `#` e `Empty`, mas não `Add`.
  O módulo tenta `arr:Add(obj)` e, se não existir, `arr[#arr+1] = obj`, conferindo o
  tamanho. **Ainda não verificado ao vivo neste build.**
- **Posições no primeiro mapa aberto**: até a calibração, usa o fallback aproximado.
  Depois da primeira abertura, os ícones ficam exatos nas próximas.
- Se `dataModel.MapIcons` não aceitar anexo, os ícones aparecem na próxima abertura
  (o cache é persistente), não na atual.
- Se o `Label` dos `FActorDesc` vier vazio/None no build cozido, a calibração não roda;
  nesse caso o fallback fica valendo até alguém ajustar `CONFIG.FALLBACK_AFFINE` (ou a
  calibração por atores ser refeita).
- O mapa pode reordenar/limpar o cache ao trocar de mundo; o módulo reinjeta por mundo.
- Não usa missão, save, progressão nem fast travel; só dados de UI e leitura de
  descritores do World Partition.
- `SubIconType` fica vazio (como em Enzo's Apartment/Pasquale's Store), então o ícone é
  o genérico de "Location". Não foi possível confirmar a textura.

## Teste manual (usuário)

1. Confirme o MafiaEconomy carregado (F12: "Economia (lojas)").
2. Abra o mapa do jogo (M) uma vez. Feche.
3. Abra de novo: os quatro marcadores ("Concessionária Celeste", "Oficina e posto",
   "Desmanche do vale", "Receptador do porto") devem aparecer nas posições das lojas.
   Se na primeira abertura estiverem deslocados, é o fallback; a calibração roda nessa
   abertura e a segunda já deve estar certa.
4. Para conferir por log/console: `_G.MafiaMapMarkers.Status()` (pares, resíduo, afim) e
   `_G.MafiaMapMarkers.Dump()`.

## Histórico

- 2026-11-27: `shopList()` passou a somar as lojas do `MafiaEconomy` com as **oficinas
  cadastradas no `MafiaBodyshop`** (`_G.MafiaBodyshop.Shops()`, formato id/name/desc/loc/rot).
  A lista é lida a cada tick, então o bodyshop pode carregar depois deste módulo. Com as duas
  fontes vazias o comportamento é o antigo (nenhum ícone). Ainda não testado ao vivo: depende
  de `CONFIG.SHOPS` estar preenchido na sonda das oficinas.
- 26/11, sessão com o jogo aberto: descoberto o controller/cache/data model; leitura de
  campos e do `GetIconIDStr`; mapa de bounds; assinaturas por reflexão; crash ao ler TMap
  com `ForEach` (evitar). O jogo foi fechado pelo usuário por RAM e reaberto; o módulo
  foi escrito a partir disso. Teste ao vivo final fica pendente.

## 2026-11-27 — release nativo: Pasquali, config no load e busca pontual

Mudanças nesta data (nenhuma tecla nova, nenhum save/missão):

- **Descrição do Desmanche**: `fence_pasquali` (id real do MafiaEconomy) ganhou título e
  descrição explícitos em `SHOP_TITLES`/`SHOP_DESCRIPTIONS`: "Desmanche do Pasquali" e
  "Venda carros roubados; o Fence inspeciona e paga.". As entradas antigas continuam.
- **Falha de ícone visível**: `setIcon` passou a capturar o erro do `pcall` e logar
  `ERRO ao aplicar o ícone de <id>: ...`, uma vez por loja/erro (o tick de 2 s não repete a linha).
- **`Dump()`** mostra também `IconDescription:ToString()` e o `AdditionalInfo` de cada ícone nosso.
- **config.ini é lido no load**: `enabled` e `markers` da seção `[map_markers]` são lidos com
  `_G.MFR.getSetting` (default true) ao carregar o módulo; antes só existiam os defaults e o
  restart não aplicava o que o F12 tinha gravado. `CONFIG.MARKERS` é sincronizado.
- **Recarga**: `S.iconSig` é zerada a cada carga, forçando reaplicar todos os ícones no tick
  seguinte (os ícones já injetados continuam sendo adotados por `AdditionalInfo`, sem duplicar).
- **Sem `FindAllOf` no tick**: `NotifyOnNewObject` é o caminho principal. No load roda UMA busca
  pontual; se falhar, UMA tentativa atrasada única (`FIND_RETRY_MS` = 10 s, protegida pela
  geração da recarga) e para. O tick não procura o controller.
- **Nada de ícone nativo alterado**: `hideIcons` só toca em ícones com `AdditionalInfo`
  `MafiaMapMarkers...`; `The_Fence_-_South` e os demais continuam intactos.

Verificar ao vivo (Free Ride):

1. Log do carregamento: uma linha de busca do controller (ou a tentativa atrasada) e, se o F12
   já tiver gravado `enabled = false`, o módulo deve entrar desligado ("desligado" no Status).
2. F12: alternar `[map_markers]` e reiniciar o jogo; o estado deve voltar igual (lido do ini).
3. `_G.MafiaMapMarkers.Dump()` deve listar o ícone `fence_pasquali` com o título/descrição novos
   e o `AdditionalInfo` `MafiaMapMarkers:fence_pasquali`.
4. Abrir o mapa (M): conferir quatro marcadores (Concessionária, Oficina, Desmanche do Pasquali,
   Receptador). Com o jogador em cima do ícone nativo `The_Fence_-_South`, os dois ícones devem
   coexistir; o teste ao vivo decide se o nativo ofusca o nosso.
5. Recarregar por `dofile`: nenhum ícone duplicado no `Dump()` (adoção por AdditionalInfo) e
   nenhuma busca repetida no log.

### Verificação ao vivo (2026-11-27)

- Controller encontrado no load e `MapIconsCache` nativo com 121 ícones.
- O ícone `MafiaMapMarkers:fence_pasquali` está no cache com
  `IconTitle = "Desmanche do Pasquali"` e
  `IconDescription = "Venda carros roubados; o Fence inspeciona e paga."`, ativo/visível em
  (2910,6 / 6542,1) — a descrição que o usuário via faltando agora existe no dado do mapa.
- **Correção de world change**: `worldChanged` limpava `S.ctrl`, mas o controller da UI
  sobrevive à troca de mundo e o `NotifyOnNewObject` só avisa de objetos NOVOS; sem uma busca
  pontual o módulo ficava "aguardando o mapa" para sempre. Agora há UMA busca por troca de
  mundo (nunca no tick). Verificado: após `dofile`, `S.ctrl` válido e cache 121.
- Pendente: painel visual do mapa e seleção do ícone no jogo (a captura de tela pegou o
  terminal na frente e não serve como evidência visual). Testar manualmente com o mapa aberto.


## Marcadores fixos de trabalho (contrato Fatia A, 2026-11-28)

Seção `[jobs_markers]` do config.ini, lida uma vez no load por `MFR.getSetting`: chaves
`taxi_stand`, `contact_deliveries`, `contact_collections`, `contact_contracts`, valor `X,Y,Z` em cm.
Vazio ou ausente = sem marcador; valor malformado vai para o log. `parseJobMarker` valida. Cada
um entra em `shopList()` como `{id="job_<chave>", loc}` e usa a mesma injeção estática das lojas
(`ensureIcons`/`setIcon`). Nome em `SHOP_TITLES.job_*`, descrição em `JOB_DESCRIPTIONS.job_*`,
bilíngues por `T`. Mudar o ini exige reiniciar o jogo, como as outras opções do módulo.
