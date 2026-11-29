# HUD de missão nativo (MissionHUD)

Status: implementado no `MafiaUI` e provado ao vivo em 28/11 (texto/sub na tela, composição
com dado real da gangue/polícia, gate passivo e supressão das HUDs antigas). O teste real
achou dois problemas, corrigidos: (1) a descoberta desistia no boot; (2) as HUDs antigas
duplicavam as linhas. A v0.1.0 saiu antes dos fixes (v0.1.1/pre-release pendente).
Default no fonte: **ligado com sub** (`CONFIG.MissionHUD = true`, `SUBS = true`); F12
desliga. Build com os fixes refeito e `ui.lua`/`allies.lua`/`police.lua` sincronizados.

## Pedido e decisão

- Usar o HUD de missão original para colocar conteúdo do mod (status), com marcadores
  nativos como alvo futuro ("b").
- O usuário escolheu implementar dentro do `MafiaUI`, não num módulo novo.

## O que o jogo tem

- HUD de missão é Noesis/XAML, em peças separadas:
  - `ObjectiveTextWindow` + `BP_ObjectiveTextPresenter` (texto principal/subobjetivos);
  - `ObjectiveMarkerWindow` + `BP_ObjectiveMarkerPresenter` (marcadores);
  - `MissionTimerWindow`, `CompassWindow`, `ReturnToMissionAreaWindow`.
- `DefaultNeroUI.ini:6` liga `ObjectiveText=True`, `ObjectiveMarkers=True`, `MissionTimer=True`.
- **Minimapa não existe** no build: `MiniMap=False` nos params Noesis e UMG, 0 assets
  "minimap"/"radar" nos 152.494 assets e nenhuma classe no SDK. Sobraram só as constantes
  `MiniMapDiameter/Radius` e a mensagem `Msg.UI.NoesisHUD.MiniMap.VolumeEntered` do
  `BP_MapBoundsVolume` — resíduo de feature cortada, não há o que reutilizar.
- Ou seja: o HUD de missão serve para texto/marcadores; um minimapa teria de ser construído
  à parte (ex.: UMG com a textura do mapa nativo, não SceneCapture).

## Provado ao vivo (28/11, canal z)

Presenter vivo: `BP_ObjectiveTextPresenter_C` dentro de `BP_GameUI_C`; VM
`ObjectiveTextViewModel`; `bIsOpened=true`, `ViewType=0`. Em Free Ride:
`MainObjectiveText=""`, `bMainTextVisibility=false`, `ObjectivesVisibility=false`,
`#SubObjectives=0`.

- `StaticFindObject("/Script/NoesisRuntime.Default__NoesisFunctionLibrary")` devolve o CDO;
  `NotifyChanged(vm, FName("MainObjectiveText"))` e `NotifyArrayChanged` não lançam.
- Escrever `MainObjectiveText=FText("TESTE HUD NATIVO")` + `bMainTextVisibility=true` +
  `ObjectivesVisibility=true` e notificar as três propriedades **renderizou na tela**
  (confirmação visual do usuário); o restore devolveu o estado.
- `USubObjectiveData` via `StaticConstructObject(cls, GameInstance, 0)`, campos
  `SubObjectiveID/SubObjectiveText/SubObjectiveType/bSubObjectiveVisibility`, append
  `arr[#arr+1]`, `NotifyArrayChanged(vm, "SubObjectives")` + notify do item **renderizou
  o subobjetivo** (confirmação visual do usuário).
- `FName`: `tostring(id)` devolve `FNameUserdata: ...`, NÃO o nome. Use
  `id:ToString()` (funciona) ou `id == FName("...")`. `GetName()` não existe.
- Um `USubObjectiveData` sem `SubObjectiveID` lê como `None` e o gate o trata como nativo;
  o ID precisa ser gravado no **objeto** antes de anexar.

## Implementação no MafiaUI

- `CONFIG.MissionHUD` (bool) e `CONFIG.MISSION_HUD`:
  `POLL_MS=1000`, `RETRY_MS=10000`, `SUBS=true`, `SHOW_GANG=true`, `SHOW_POLICE=true`,
  `MAX_SUBS=2`, `SUB_PREFIX="MafiaNativeHUD_"`.
- **Descoberta**: `NotifyOnNewObject` do `BP_ObjectiveTextPresenter_C` + até 4 rodadas de
  `FindAllOf` espaçadas (10/20/30/40 s). O presenter nasce depois do mod; se ele morrer, o
  backoff recomeça. Nunca busca periódica no tick.
- **Gate**: texto principal não vazio e diferente do nosso = missão; qualquer
  `USubObjectiveData` com ID sem o prefixo = missão. Nesse caso o módulo fica passivo,
  esconde os nossos subs e não escreve; se o texto atual ainda for o nosso, restaura o
  estado salvo. Ao esvaziar, assume de novo.
- **Conteúdo**: gangue principal (`GANGUE n/max · nomes`); se não houver gangue, polícia
  principal (`PROCURADO I/II/III · rótulo`). A outra fonte vira subobjetivo quando `SUBS`.
  Rótulos: dispatched/pending=DENÚNCIA, seen=VISTO, search=INVESTIGANDO (nível 1)/BUSCANDO,
  escape=FUGA.
- **Escrita**: campos do VM + `NotifyChanged`/`NotifyArrayChanged` no CDO do
  `UNoesisFunctionLibrary`; `FName("...")` sempre (regra do crash 18:03).
- **Subs**: IDs `MafiaNativeHUD_1..N`, readoção por ID, sem remover nem esvaziar entradas
  nativas; texto/visibilidade reafirmados quando o jogo esconde ou troca.
- **F12** (seção `ui`): "HUD de missão nativo", "HUD de missão: gangue",
  "HUD de missão: polícia"; config `[ui] mission_hud`, `mission_hud_gang`,
  `mission_hud_police`, `mission_hud_subs`.
- **API**: `_G.MafiaUI.MissionHUD.SetEnabled(v)`, `.Refresh()`, `.Status()`.
- **Recarga**: cancela o loop, restaura texto/visibilidade, preserva refs de subs para
  readoção; `mh.gen` invalida o callback antigo.

## Bugs encontrados no teste ao vivo e corrigidos

- `mhEnsureSub` criava o `USubObjectiveData` mas não gravava `SubObjectiveID` no objeto;
  o sub voltava como `None`, o gate o contava como nativo e travava em modo passivo.
  Corrigido: grava e confere o ID antes de anexar.
- `ipairs`/`#mh.subs` com buraco (slot 2 sem slot 1, caso "polícia principal + gangue sub"):
  trocado por `pairs` e plano de subs sequencial.
- Early-return do `mhApply` não reafirmava subs quando o texto principal não mudava;
  agora chama `mhApplySubs` também no caminho igual.
- Visibilidade real do sub podia ser escondida pelo jogo sem o módulo notar; agora lê
  `bSubObjectiveVisibility` e reafirma.
- Modo passivo deixava o nosso texto na tela se o jogo só acrescentasse um sub; agora
  restaura o estado salvo quando o texto atual ainda é o nosso.
- **Descoberta desistia cedo no boot**: as 2 tentativas aconteciam antes de o HUD existir;
  `presenter/vm` ficavam nil e o módulo não escrevia nunca. Corrigido com
  `NotifyOnNewObject` + 4 tentativas; verificado ao vivo com a gangue real
  (`GANG 3/3 · Bruno, Turi, Salvatore`; "GANG" era o override do teste i18n do peer).
- **HUDs antigas duplicavam as linhas**: `MafiaAllies` mostrava `GANGUE n/3` e `MafiaPolice`
  o bloco do procurado junto do MissionHUD. Corrigido com `_G.MAFIAUI_MH_SHOWS`
  (`gang`/`police`): a linha `h.title` da gangue e a HUD do procurado escondem enquanto o
  MissionHUD mostra a mesma informação; os rótulos "ALIADO n" continuam.

## Teste ao vivo do módulo

- Estado real na sessão: polícia 0/`none` e gangue 0/3 → módulo sem linha (correto).
- Simulação por patch temporário de `_G.MafiaPolice.Status`/`_G.MafiaAllies.Status`
  (só tabelas Lua, sem tocar no mundo), 30 s, com restore condicional:
  polícia 3/`seen` + gangue 2/3 (Bruno, Marco), `SUBS=true` →
  `status main=[GANGUE 2/3 · Bruno, Marco] police=3 gang=2 subs=2`;
  VM `main=[GANGUE 2/3 · Bruno, Marco] mainVis=true objVis=true`; subs:
  `MafiaNativeHUD_STALE` (órfão do bug, escondido) e `MafiaNativeHUD_1`
  (`PROCURADO III · VISTO`, visível). Confirmação visual do usuário ("sim vi").
- Restore automático: funções originais só são devolvidas se ainda forem as falsas;
  `SUBS` volta ao valor anterior e `SetEnabled(false)` restaura o VM.
- **Dado real (processo novo, 28/11)**: `MafiaAllies.CallGang()` → gang 3/3
  (Bruno, Turi, Salvatore); o módulo escreveu `GANG 3/3 · ...` e a polícia nível 1–3 como
  sub (`subs=1`). Gate: `MainObjectiveText="OBJETIVO NATIVO (teste)"` → `passive=true`,
  texto nativo preservado, `written=nil`; restore vazio → `passive=false` e a linha real
  volta. Limpeza: `DismissAll`/`SetLevel(0)`/`ClearAll`; gang 0/polícia 0 e a linha some.
- **Duplicata (28/11)**: com gang 3/3 e polícia 3/`search`, o MissionHUD mostrou
  `GANG 3/3 · Nino, Vito, Bruno` + `PROCURADO III`; as HUDs antigas ficaram escondidas
  (título da gangue `vis=1`; HUD do procurado `shown=false`, `vis=1`). Os rótulos
  "ALIADO n" continuaram. Usuário confirmou.
- O jogo da simulação foi fechado pelo crash do probe de tráfego no canal x (não do
  MissionHUD; ver `production/qa/evidence/crash-2026-11-28-1106/`). O teste real foi feito
  num processo novo, com o bundle da main.

## Supressão das HUDs antigas (28/11)

- O `MissionHUD` publica `_G.MAFIAUI_MH_SHOWS = { gang = bool, police = bool }` quando
  escreve a linha; nil em passivo/sem dado/desligado.
- `MafiaAllies`: quando `shows.gang`, esconde só `h.title` (linha GANGUE); os rótulos
  "ALIADO n" (`h.markers`) continuam. O F12 `hud` do módulo continua valendo.
- `MafiaPolice`: quando `shows.police`, esconde a HUD antiga do procurado; ela volta quando
  o MissionHUD está passivo/desligado.
- O F12 das HUDs antigas continua; para vê-las com o MissionHUD no comando, desligue o
  MissionHUD ou o `SHOW_GANG`/`SHOW_POLICE` correspondente.

## Pendências e limitações

- Teste de descoberta no **boot** com os fixes (reinício) pendente; o hot-load validou
  composição, gate e supressão.
- Sub-gate nativo (um sub sem prefixo) não testado ao vivo; o main-gate foi.
- v0.1.0 público saiu sem os fixes; precisa v0.1.1 ou marcar pre-release.
- `SUBS` default true; F12 desliga.
- Build com os fixes refeito (pwsh); `ui.lua`/`allies.lua`/`police.lua` sincronizados byte a
  byte e `luaparser` OK. Tradução pt/en aplicada com o helper `T` (17 strings).
- O `MissionHUD` NÃO é o caminho `CONFIG.NativeUI` (Noesis cru, crash de 27/11); não criar
  `UNoesisInstance` aqui.

## Arquivos

- `mods/lua/MafiaUI/Scripts/main.lua` — bloco MissionHUD, config/F12/API, teardown.
- `mods/lua/MafiaAllies/Scripts/main.lua` — esconde a linha GANGUE quando o MissionHUD a mostra.
- `mods/lua/MafiaPolice/Scripts/main.lua` — esconde a HUD antiga do procurado no mesmo caso.
- `production/qa/live/native_hud_probe.lua` — sonda (Find/Read/Lib/Write/SubTest/Restore/
  ModuleOn/ModuleOff/ModuleStatus).
- `notes/native-hud.md` — esta nota.

## Objetivo de outros mods (contrato Fatia A, 2026-11-28)

`_G.MafiaUI.SetObjective(ownerId, title, subtitle)` / `_G.MafiaUI.ClearObjective(ownerId)`
(`mods/lua/MafiaUI/Scripts/main.lua`, `setObjective`/`clearObjective`; `ObjectiveOwner()` para
diagnóstico). Só gravam strings em `S.objective`; o laço do HUD (`mhTick`, `POLL_MS`) aplica.
Assim é seguro chamar de callback do barramento: `mhStart`/`mhRefresh` **não** são chamados ali
porque fazem `mhTick` síncrono (FindAllOf e escrita no view model).

- `ownerId` string não vazia e `title` não vazio, senão `false`. O último dono que escreveu ganha.
- `ClearObjective` só limpa se o dono for o atual (`true`), senão `false`.
- `mhBuildPlan(gang, police, objective)`: o título vira `MainObjectiveText`; o subtítulo é o sub do
  slot 1 (mesmo com SUBS desligado); polícia e gangue seguem como subs se couber em `MAX_SUBS`.
- Missão nativa usando o HUD: modo passivo como antes; o objetivo não aparece até o HUD ficar livre.
- Com o HUD de missão desligado no F12, nada aparece (sem fallback).

## Destino nativo (marcador 3D + GPS) — provado ao vivo (2026-11-29, canal x)

API: `_G.MafiaUI.SetDestination(ownerId, {X,Y,Z}, label?)`, `ClearDestination(ownerId)`,
`DestinationOwner()` (`mods/lua/MafiaUI/Scripts/main.lua`, seção "Destino nativo"). Último dono
ganha; Clear só do dono atual. Idempotente (recria só se o ponto andar > 3 m). `label` é só
diagnóstico: o marcador nativo não tem rótulo e o texto do objetivo continua do `SetObjective`.

### Caminho (o mesmo dos desafios do Free Ride)

1. `world:SpawnActor(/Script/Engine.TargetPoint, loc, rot0)` — o alvo do marcador.
2. `LoadAsset("/Game/Nero/Plotline/FreeRide/fr_010/BPFL_FreerideChallengeUtility.BPFL_FreerideChallengeUtility_C")`
   (classe fixada no RootSet) → `GetCDO()` →
   `StartFreerideVIPObjective("MafiaUI_Destination", FText(""), targetPoint, world)`.
   O `BP_ObjectiveMarkerPresenter_C` (em `BP_GameUI_C`) cria um `ObjectiveMarkerData` em
   `ObjectiveMarkerViewModel.Elements` (`ObjectiveType=5`, `DistanceText` "135m" atualizado pelo
   jogo, seta na borda quando fora da tela).
3. GPS: `ANeroGPSManager` (`BP_GPSManager_C`, achado por `GetAllActorsOfClass`, nunca guardado)
   `SetDestination(FVector)` → `EndNodeName = BP_Sign_Post202/73` (rota pelas placas da estrada).
4. Remover: `K2_DestroyActor` no TargetPoint tira o elemento (0 elementos ~1 s depois) e
   `RemoveDestination()` zera o `EndNodeName`. **`CompleteFreerideObjective` não tira o marcador**
   e deixa o texto nativo com visibilidade falsa, o que trava o MissionHUD em modo passivo: não usar.

### Por que texto vazio

Com texto (`FText("Escolte até o destino")`) o jogo escreveu o objetivo com o ícone nativo, mas o
MissionHUD viu um texto que não escreveu e entrou em modo passivo (sumiu o subtítulo de distância).
Com `FText("")` o MissionHUD segue ativo e o objetivo/sub do `SetObjective` aparecem normais.

### Verificado ao vivo

- Marcador 3D com distância: capturas `production/qa/evidence/events-2026-11-29/`
  `17-native-destination-marker.png` (texto nativo, sondagem), `18-native-destination-empty-label.png`,
  `19-setdestination-api.png` (API direta, 100 m), `20-events-destination-wired.png` (via
  MafiaEvents, 120 m). Limpeza: 0 elementos, GPS `None`, `DestinationOwner()=nil`.
- Recarga por `dofile` do `ui.lua`: limpa o destino da carga anterior (mesmo mundo).
- Sem crash em nenhuma etapa (spawn, VIP, destroy, GPS).

### Não verificado / ressalvas

- **Bússola**: `CompassViewModel.CompassVisibility` ficou `false`; o objetivo VIP não liga a
  bússola. Nada aparece nela.
- **Mapa**: o ícone de mapa continua sendo o provider `Shops()` do MafiaMapMarkers; o destino não
  vira o pino de mapa do jogador (`PauseMenuMapTabController.PinnedTargetPoint` não é tocado).
- **Placas do GPS**: rota calculada (`EndNodeName`), mas o destaque visual das placas não foi
  observado na tela.
- `RemoveDestination` também apaga uma rota do GPS que o jogador tivesse marcado no mapa.
- Troca de mundo/morte: o destino é esquecido sem tocar (`worldAddr`); a detecção é por endereço
  do UWorld, o mesmo padrão dos outros widgets do MafiaUI.
- O marcador não some sozinho em missão nativa; o MafiaEvents já aborta eventos em missão.
