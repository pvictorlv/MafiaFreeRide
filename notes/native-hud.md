# HUD de missão nativo (MissionHUD)

Status: implementado dentro do `MafiaUI` e exercitado ao vivo em 28/11 (texto principal e
subobjetivo renderizados na tela; composição do módulo provada com dados simulados).
Default no fonte: **ligado com sub** (`CONFIG.MissionHUD = true`, `SUBS = true`); F12
desliga. Build rodado pela sessão de tradução: `ui.lua` regenerado e sincronizado com o
fonte (hash idêntico), com 17 strings pt/en via `T(pt,en)`.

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
- **Descoberta**: `BP_ObjectiveTextPresenter_C` / `ObjectiveTextPresenter`, no máximo 2
  rodadas de `FindAllOf` por VM (inicial + 1 retry); nunca busca periódica no tick. Se o
  presenter morre, uma única nova descoberta.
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
- O jogo foi fechado ao fim da sessão; a simulação não persistiu (processo encerrado), então
  não há função `Status` falsa viva. A próxima abertura usa o bundle antigo até o build.

## Pendências e limitações

- Visual com dado real (polícia/gangue de verdade) ainda não observado; a composição foi
  provada com a simulação e a leitura real de `Status()` funciona.
- Gate passivo com uma missão real não testado.
- `SUBS` default true; F12 desliga.
- Build rodado pela sessão de tradução (pwsh); `ui.lua` sincronizado byte a byte com o fonte
  e o `luaparser` aceitou os dois. Tradução pt/en aplicada com o helper `T` (17 strings).
- O `MissionHUD` NÃO é o caminho `CONFIG.NativeUI` (Noesis cru, crash de 27/11); não criar
  `UNoesisInstance` aqui.

## Arquivos

- `mods/lua/MafiaUI/Scripts/main.lua` — bloco MissionHUD, config/F12/API, teardown.
- `production/qa/live/native_hud_probe.lua` — sonda (Find/Read/Lib/Write/SubTest/Restore/
  ModuleOn/ModuleOff/ModuleStatus).
- `notes/native-hud.md` — esta nota.
