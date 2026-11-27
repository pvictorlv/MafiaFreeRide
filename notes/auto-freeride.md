# Auto Free Ride (entrar no Free Ride sozinho ao abrir o jogo)

Módulo: `mods/lua/MafiaDevTools/Scripts/autofreeride.lua`, carregado pelo MafiaDevTools com
`pcall(require, "autofreeride")` logo depois de `require("bridge")` (junction: o jogo lê direto
de `mods/lua/MafiaDevTools`).

- **Liga:** existe `E:\MafiaTOC-Modding\bridge\autofreeride.on` (lido uma vez, no carregamento).
- **Desliga:** apague o arquivo. O módulo carrega e só registra `desligado`.
- **Log:** console UE4SS com prefixo `[AutoFreeRide]` e cópia em `E:\MafiaTOC-Modding\bridge\autofreeride.log`.
- Roda uma vez por processo. Para quando chega ao mundo, quando estoura o tempo limite (420 s) ou por `_G.AUTOFR.stop()`.
- Manual pela ponte (canal a..h): `_G.AUTOFR.start(true) -- --menu-ok`.

## Fluxo do jogo (verificado ao vivo em 26/11, 20:10 a 20:13)

| Etapa | Mapa / game mode | UI | O que o módulo faz |
|---|---|---|---|
| 1 | `/Game/Nero/Maps/Frontend/IntroScreen`, `BP_IntroScreenGameMode_C` | `BP_MenusUI_C.BP_SplashScreenPresenter_C.SplashScreenViewModel` ("aperte qualquer tecla"). Sem botão (`SkipButton` = nil) | Depois de 3 s visível, chama `SplashScreenViewModel:OnFadeOutEnded()`, a mesma UFunction que o Noesis chama no fim da animação de saída depois da tecla. |
| 2 | `/Game/Nero/Maps/Frontend/FrontEnd`, `BP_FrontEndGameMode_C` | `BP_MainMenuPresenter_C.MainMenuViewModel`, `MainMenuItems` (8 itens) | Depois de 2 s, chama `OnButtonClicked()` no `UMainMenuLevelSelectModel` com `DataKey == "FreeRide"` (texto "FREE RIDE"). |
| 3 | `/Game/Nero/Maps/NeroWorld`, `BP_NeroGameMode_C` | tela de carregamento | Espera `GetPlayerPawn(world,0)` válido **e** `LoadingScreenManager:GetLoadingScreenDisplayStatus() == false`, e então para. |

Itens do menu principal (DataKey / texto / visível / habilitado):
`"" CONTINUE`, `"" NEW GAME`, `ChapterReplay`, `StoryDLC MAN OF HONOR (false/false)`,
`Carcyclopedia`, `BonusContent`, `FreeRide FREE RIDE (true/true)`, `"" OPTIONS`.

Hooks de log ao clicar (ProcessEvent):
```
20:12:14 SplashScreenViewModel:OnFadeOutEnded
20:12:15 H13MissionPersistentSubsystem:SetProgressionMode      (o próprio jogo, ao entrar no FrontEnd)
20:12:50 MainMenuLevelSelectModel:OnButtonClicked             (item FreeRide)
20:12:50 H13MissionPersistentSubsystem:SetProgressionMode      (o jogo, por dentro do clique)
20:12:50 H13MissionPersistentSubsystem:SetOverrideCheckpointID (o jogo, por dentro do clique)
```
Não houve diálogo de confirmação, `LoadSaveGame`/`ReloadSaveGame`/`OpenLevel` não passaram por
ProcessEvent (se rodam, é em C++ direto), e não houve espera de "aperte para continuar" no fim do
carregamento (`LoadingScreenWaitForContinueInput` não foi chamado). Uns 10 s depois do clique o
pawn `BP_Carusu_C` já existia com a tela de carregamento visível; no teste seguinte ela já tinha sumido.
`GetProgressionMode()` = `Progression.Mode.FreeRide`.

O módulo **não** chama nenhuma função de save/progressão: só a UFunction de UI que o clique dispara.
Tudo o que mexe em progressão é o próprio jogo dentro de `OnButtonClicked`.

## Verificação do caminho automático (boot com flag ligado, 20:16)

Log real, do processo recém-aberto até o Free Ride: **93 s** desde o carregamento do módulo,
jogador `BP_Carusu_C` válido, modo `Progression.Mode.FreeRide`, sem tela de carregamento.
```
20:16:31 iniciado            20:16:43 tela de boot: BootFlowThirdPartiesViewModel
20:16:46 apertou BootFlowThirdPartiesViewModel.SkipButton
20:16:47..48 telas de boot: Documents, AccountLinking, SplashScreen
20:16:49..17:31 SkipButton da ThirdParties apertado mais 15 vezes   (defeito, corrigido abaixo)
20:17:34 pulou SplashScreenViewModel (OnFadeOutEnded)   20:17:36 mundo: FrontEnd
20:17:42 clicou no item Free Ride                       20:17:53 mundo: NeroWorld
20:18:04 parado: no mundo com jogador BP_Carusu_C_2147480519, modo Progression.Mode.FreeRide
```
Defeito encontrado: as viewmodels de boot nascem todas juntas e **continuam vivas depois que a
tela fecha**, por isso o loop apertava a ThirdParties sem parar, e o splash só foi pulado
quando a ThirdParties estourou o limite de ações. Correção: só age na viewmodel cujo presenter (`vm:GetOuter()`,
`UBasePresenter.bIsOpened` @0xE1) está aberto, conta o tempo a partir da abertura, dá
prioridade ao splash e aperta no máximo 2 vezes por tela. `GetOuter()` + `bIsOpened` foram lidos ao vivo
(`CompassViewModel` → `BP_CompassPresenter_C`, `bIsOpened = true`). O splash já tinha
`bIsOpened = true` no teste manual.

## Segurança (regras do AGENT_BRIEF)

- Viewmodels são capturadas por `NotifyOnNewObject` (`/Script/NeroUI.BootFlowViewModel`,
  `MainMenuViewModel`, `ConfirmDialogViewModel`). O callback só guarda a referência, e cada uso
  passa por `valid()`. Os callbacks se desregistram (retornam true) depois que o módulo termina.
- `FindAllOf` dessas três classes só **uma vez** no `start()` (para quando o módulo carrega
  depois de a UI existir). Nunca no loop.
- `GameEngine`, `Default__GameplayStatics`, `H13MissionPersistentSubsystem` e `LoadingScreenManager`:
  uma busca só e cache (objetos `/Script` ou subsistemas do GameInstance, vivem o processo inteiro).
- Mundo e jogador: `GameEngine.GameViewport.World` + `GameplayStatics:GetPlayerPawn(world, 0)`, como no MafiaFreeRide.
- Loop: `LoopInGameThreadWithDelay(1000)`, cancelado com `CancelDelayedAction` ao parar. Cooldown de 3 s
  entre ações, no máximo 3 tentativas de pular o splash e 4 cliques no menu.
- Seguro para recarga (`dofile`): estado em `_G.AUTOFR`, e o loop e os callbacks despacham por `_G.AUTOFR.tick/onNew`.
- Diálogos de confirmação só são registrados no log, nunca aceitos (`CONFIG.AUTO_ACCEPT_DIALOGS = {}`).
  Se um aparecer (ex.: `EnableDLCOnContinueDialog`, `SpoilerAlertDialog`), o log mostra o cabeçalho
  para decidir se ele entra na lista.

## Limitações e suposições

- Telas de boot vistas neste perfil: ThirdParties, Documents, AccountLinking e Splash. Em perfil novo
  (fotossensibilidade, idioma), as telas com botão (`AcceptButton`/`ContinueButton`/`SkipButton`)
  recebem `OnButtonAction()`, **o que não foi verificado** (não se sabe se o SkipButton da ThirdParties
  fez efeito ou se a tela fechou sozinha). Telas de configuração (idioma,
  `BootFlowGameSetup`) não têm tratamento: o módulo espera até o tempo limite.
- O item Free Ride precisa estar habilitado (`GetIsFreeRideAvailable()` = true neste save).
- Se o DataKey mudar num patch, o plano B é o texto "free ride" (só funciona em inglês).
- O `OnFadeOutEnded()` pula a tecla, mas não pula a busca de entitlements: o splash foi pulado
  com ~90 s de tela e o menu veio normal. Pulado cedo demais (3 s), não se sabe se o estado de
  DLC/entitlements fica igual. Se der problema, aumente `CONFIG.BOOT_SETTLE_S`.

## Teste manual

1. Garanta que `E:\MafiaTOC-Modding\bridge\autofreeride.on` existe.
2. Abra o jogo e não toque em nada.
3. Em ~1 min o jogo deve estar no Free Ride. Confira `bridge\autofreeride.log`: `tela de boot: SplashScreenViewModel`,
   `pulou ...`, `mundo: FrontEnd`, `clicou no item Free Ride`, `mundo: NeroWorld`, `parado: no mundo com jogador ...`.
4. Para voltar ao comportamento normal, apague o `.on`.
