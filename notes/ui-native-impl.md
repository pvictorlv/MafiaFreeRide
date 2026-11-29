# UI nativa dos mods — MafiaUI (implementação)

Status: **implementado e testado ao vivo no estado real (canal z, coordenador) e no canal b**
(26/11, ~23:30). Nada de save/missão/progressão foi tocado. O módulo é independente e opcional:
sem ele, MafiaMenu/MafiaPolice/MafiaBodyshop continuam funcionando com a paleta nativa e a fonte
padrão do TextBlock.

Arquivos:

- `mods/lua/MafiaUI/Scripts/main.lua` (+ `enabled.txt`) — módulo novo, `_G.MafiaUI`.
- `mods/lua/MafiaMenu/Scripts/main.lua` — estilo nativo + auto-carga do `ui.lua`.
- `mods/lua/MafiaPolice/Scripts/main.lua` — HUD com fonte/paleta nativas (lógica intacta).
- `mods/lua/MafiaBodyshop/Scripts/main.lua` — painel com fonte/paleta nativas (lógica intacta).
- **MafiaEconomy e MafiaCivilianCombat não foram editados** (donos). Ver patches no fim.

## De onde vieram os tokens (nativo de verdade)

A UI do jogo é **Noesis/XAML**, não UMG. Os assets XAML guardam o texto XML dentro do `.uasset`;
extraí com `retoc` do pak (AES do brief) e li as cores/fontes/estilos reais:

| Asset (NoesisXaml) | O que define |
|---|---|
| `Nero/NeroUI/Xaml/ColorResources` | paleta Brand_* completa |
| `Nero/NeroUI/Xaml/FontsResources` | famílias e tamanhos (T0..T4, Body, ButtonPrompt, HUD) |
| `Nero/NeroUI/Xaml/BaseResources` | `Style.Text.Default/CommonText`, `T1_SecondaryTitle`, `H13Button.BorderedWhite` |
| `Nero/NeroUI/Xaml/ConfirmDialogWindow` | layout exato do diálogo de confirmação |
| `Nero/NeroUI/Xaml/LootingTextWindow` / `NotificationPopUpWindow` | toast/aviso nativo |
| `Nero/NeroUI/Xaml/PauseMenuWindow` | seleção/divisores do pause menu |
| `Nero/NeroUI/Xaml/AwarenessIndicatorsWindow` | ícones de alerta (branco/vermelho) |
| `Nero/NeroUI/Xaml/ConstantResources` | safezone 50, ReferenceWidth/Height 1920x1080 |

### Paleta (hex → float)

| Token | Hex | Float (R,G,B,A) |
|---|---|---|
| Brand_Yellow | #F0D859 | 0.941, 0.847, 0.349, 1 |
| Brand_Gold | #FFCB13 | 1.000, 0.796, 0.075, 1 |
| Brand_White | #E8E8E8 | 0.910, 0.910, 0.910, 1 |
| Brand_GreyLight | #BABABA | 0.729, 0.729, 0.729, 1 |
| Brand_GreyMedium | #A0A0A0 | 0.627, 0.627, 0.627, 1 |
| Brand_Grey | #545454 | 0.329, 0.329, 0.329, 1 |
| Brand_Black | #262626 | 0.149, 0.149, 0.149, 1 |
| Brand_Red | #F75050 | 0.969, 0.314, 0.314, 1 |
| Brand_Green | #84DC65 | 0.518, 0.863, 0.396, 1 |
| Brand_Orange | #FD8C5B | 0.992, 0.549, 0.357, 1 |
| Yellow_15 / White_25 | — | 0.15 / 0.25 de alpha |
| Black_75 | #BF262626 | 0.149, 0.149, 0.149, 0.80 |

### Fontes e tamanhos

- Corpo: **Clarika Pro Grotesque** (`/Game/Nero/NeroUI/Fonts/Clarika/Clarika.Clarika`, asset
  classe `Font`). Tamanhos nativos: Body 20, T4 20, T3 23, T2 25, T1 28, ButtonPrompt 20,
  HUD subtítulo 26. LineHeight do body = 26.
- Título: **Grand Cru S / Accia Moderato** (`FontFamily.Special`); usei
  `/Game/Nero/NeroUI/Fonts/Accia/acciamoderato-extrabold.acciamoderato-extrabold`
  (classe `FontFace`), T1 = 28, Light/ExtraBold.
- Fonte das duas carregada via `LoadAsset` com caminho completo do objeto, **uma vez** por estado
  Lua. Se falhar, o TextBlock mantém a Roboto do engine (nada quebra) e não tenta de novo.

### Confirmação nativa (referência visual)

`ConfirmDialogWindow`: scrim `Brand_PureBlack_75`; painel 800px, borda 2px `Brand_Grey`, fundo
`Brand_PureBlack`, conteúdo 640; header 28 `Brand_Yellow` MAIÚSCULO; ornamento/divisor de 1px
branco 25%; corpo 20 centralizado com wrap; dois `H13Button.BorderedWhite` 310x62, borda 2px
`Brand_Grey`, fundo transparente, texto `Brand_GreyLight`, foco branco/amarelo.

### Toast/aviso nativo

`LootingTextWindow`: texto à direita, 22px, branco, **sem painel**, sombra (depth 1, direção 200,
preto 0.5, blur 2), ícone 32px. `NotificationPopUpWindow`: direita 83, topo 230, 23px
`Brand_Orange`, fio/borda direita de 2px `Brand_White`, sombra suave. O MafiaUI usa a linguagem do
loot: texto à direita, 22px, fio de 2px à esquerda, sombra, sem caixa.

### Pause menu / seleção

Fundo `Brand_PureBlack`; item selecionado em `Brand_Yellow`; não selecionado `Brand_GreyLight`;
indisponível `Brand_Grey`; divisores de 1px `Brand_White_25`; margens 93/79; botões 310x62.
O F12 adota: fundo #262626 85%, título 28 amarelo, linha divisória 1px, seleção em amarelo sobre
`Brand_Yellow_15`.

## Módulo MafiaUI (`_G.MafiaUI`)

API:

| Função | Uso |
|---|---|
| `StyleText(tb, kind, skipColor?)` | fonte/tamanho/cor/sombra nativos. kinds: `title` 28 amarelo, `header` 25 branco, `item` 23, `body` 20, `option` 20 cinza claro, `hint` 18 cinza médio, `value` 20 amarelo, `button` 20, `hud` 22, `loot` 22. `skipColor=true` aplica só fonte/tamanho/sombra (usado por MafiaMenu/MafiaPolice/MafiaBodyshop, que já tingem via Border/widget e não devem tingir duas vezes) |
| `StylePanel(widget, kind)` | cor de fundo nativa em Border (`SetBrushColor`) ou Image (`SetColorAndOpacity`). kinds: `panel`, `panelSolid`, `scrim`, `selected`, `button`, `line`, `danger`, `toast`, ou tabela RGBA |
| `Color(kind)` / `Colors` / `PanelColor(kind)` | tokens para o menu/painéis |
| `Prompt(text, key?)` | prompt de interação (tecla + texto MAIÚSCULO) discreto no rodapé; `Prompt(nil)` esconde |
| `Toast(text, seconds?, kind?)` | aviso à direita, 22px, sombra, sem painel; kinds `loot`/`info` (branco), `money` (amarelo), `success` (verde), `warn` (vermelho) |
| `Confirm(title, body, onYes, onNo)` | diálogo compacto no estilo nativo; setas trocam, Enter confirma, Esc = não; bloqueia movimento se ninguém já bloqueou |
| `IsConfirmOpen()`, `CloseConfirm(reason)`, `Key(name)`, `State`, `Config` | teste/API |

Implementação e segurança:

- **Nenhum `FSlateFontInfo`/`FSlateColor`/`FSlateBrush` montado do zero.** O struct atual do
  TextBlock é lido e alterado em campo (`FontObject`, `Size`, `TypefaceFontName`,
  `ColorAndOpacity.SpecifiedColor`). No UE4SS ele vem como **userdata vivo** (campos graváveis);
  o código aceita userdata ou tabela e chama `SetFont`/`SetColorAndOpacity` no fim.
- **Brushes**: o jogo não tem `SlateBrushAsset`; a UI nativa é vetorial (XAML). Não há textura
  nativa de painel para copiar. Usei só `Border:SetBrushColor` / `Image:SetColorAndOpacity`
  (FLinearColor), que é o caminho estável do UMG. Sem brush fabricado.
- Fontes e classes `/Script/UMG.*` têm cache permanente; `LoadAsset` só das duas fontes, uma vez;
  se o GC da engine invalidar a fonte guardada, ela é recarregada na próxima aplicação (asset
  pequeno). `StaticFindObject` só de `/Script` que existem. Sem `FindAllOf`/`GetAllActors`.
- Recarga por `dofile`: desmonta prompt/toast/confirmação do estado anterior, cancela o loop do
  vigia, solta o movimento e mantém as teclas registradas uma vez
  (`_G.MAFIAUI_keysRegistered` / `_G.MAFIAUI_DISPATCH`).
- F12: registra o módulo `ui` ("Interface (estilo do jogo)") com opções `font` (fonte nativa) e
  `toast` (avisos), persistidas na seção `[ui]` do `config.ini`. Só registra se `_G.MFR` existir.
- `Confirm` recusa abrir com o F12 aberto; se o F12/pausa/outro mundo aparecer com o diálogo
  aberto, fecha e chama `onNo`. Não rouba o bloqueio de movimento de outro painel.

### Integração no MafiaFreeRide

1. No `scripts/build-freeride.ps1`, adicionar `'ui' = 'MafiaUI'` ao mapa `$modules` (o build copia
   para `MafiaFreeRide/Scripts/ui.lua`). Não é preciso mudar a ordem do `main.lua`: MafiaPolice,
   MafiaBodyshop e MafiaMenu chamam `ensureMafiaUI()` na carga e fazem `dofile` do `ui.lua` irmão
   uma única vez, com `pcall`, se `_G.MafiaUI` ainda não existir. Sem o arquivo, o log registra
   "opcional" e o mod segue.
2. **Não** instalar MafiaUI como mod separado do UE4SS: cada mod tem um estado Lua isolado e o
   MafiaMenu/MafiaPolice (dentro do MafiaFreeRide) não veriam o `_G.MafiaUI`. O `enabled.txt` é
   para a convenção do workspace; a carga tem de ser no mesmo estado (via build/`dofile`).
3. O menu F12 ganha a linha "Interface (estilo do jogo)" já no primeiro carregamento.

## Verificado ao vivo

Canal b (MafiaDevTools, 23:31) com o código final:

| Teste | Resultado |
|---|---|
| `dofile` do MafiaUI | API presente, `Config.Enabled=true` |
| `StyleText(tb,"title")` | `true`; fonte lida de volta = `FontFace …/acciamoderato-extrabold`, Size 28; cor 0.941/0.847/0.349/1 |
| `StyleText(tb,"hint")` | `true`; fonte = `Font …/Clarika.Clarika`, Size 18 |
| `StyleText(tb,"body",true)` | `true`; fonte Clarika 20; cor do TextBlock continua branca (skipColor; a Border é que tinge) |
| `StylePanel(border,"panel")` | `true`; BrushColor 0.149/0.149/0.149/0.80 |
| `Toast("+120 Dinari",2,"money")` | widget válido, fonte Clarika 22 |
| `Prompt("Falar com Pasquale")` | `true` |
| `Confirm("Vender carro?",...,onYes,onNo)` | abriu; `Key("right")` + `Key("enter")` chamou `onNo` e fechou |
| Recarga | o teste do canal b limpou widgets/loop; sem crash |

Canal z (coordenador, código anterior à correção de userdata): `dofile` ok, API ok,
`Toast`/`Prompt` ok, `Confirm` abriu e `Esc` fechou. **Observação**: naquela execução a fonte
ainda não era aplicada porque o struct vinha como userdata e o código exigia tabela; corrigido e
revalidado no canal b (acima). Nada de LoadAsset em lote; só as duas fontes pequenas.

**Não verificado**: aparência na tela (o agente não tem captura confiável), estilo do F12,
HUD da polícia e painel do bodyshop em uso real, e o diálogo nativo por presenter. Testar
manualmente (seção final).

## Presenter nativo de confirmação / prompts (pesquisa)

O que existe (SDK, sem tocar em save/missão):

- `ABaseUI : AHUD` (`NeroUI.hpp`): `PresenterMap` (`TMap<FName, UBasePresenter*>`),
  `DialogSystem` (`UDialogSystemComponent*`), `PresenterClasses`, e as funções
  `ShowUI(FName Route, bool bByOverride)`, `HideUI`, `AddUIToView`, `RemoveUIFromView`,
  `GetDialogSystem()`.
- `UConfirmDialogPresenter : UBasePresenter` com `Data` = `FH13ConfirmDialogPayload`
  (`Header`, `Content`, `PrimaryActionText`, `SecondaryActionText`, `bIsLoadingDialog`,
  `Priority`, `InjectedId` (FGuid), `DialogName`, `bBroadcastResultMsg`).
- Resposta: `FH13ConfirmDialogResponsePayload` (`DialogName`, `OptionSelected` =
  `EH13ConfirmDialogOption.None/PrimaryAction/SecondaryAction`) via
  `UH13GameplayMessageSubsystem` (`K2_BroadcastMessage`/`BroadcastGameplayMessage`).
- `UDialogSystemComponent.MessageMap` (`TMap<FGuid, FH13ConfirmDialogPayload>`).
- Interação: `UInteractionPromptsPresenter` + `FH13CreateInteractionPromptMessageData`, que exige
  `UH13Interaction*` e `ActorComponent*` reais; não dá para fabricar sem uma interação do jogo.
- `BP_ConfirmDialogPresenter_C` (CDO tem `Route`/`XAMLFile`) e `BP_ObjectiveMarkerPresenter_C`.

Caminho teórico para o confirm nativo **sem missão/save** (não habilitado): carregar a classe
`/Game/Nero/NeroUI/Presenters/SharedUI/BP_ConfirmDialogPresenter.BP_ConfirmDialogPresenter_C`,
ler o `Route` do CDO, achar o ator de `ABaseUI`, pegar o presenter em `PresenterMap:Find(route)`,
preencher `Data` e chamar `ShowUI(route,false)`, ouvindo a mensagem de resposta. **Não foi
verificado**: não sei o nome do canal/tag da mensagem, se `ShowUI` repopula `Data` a partir de
mensagem, nem se o presenter aceita `Data` injetado sem o `DialogSystem`. Por isso o MafiaUI usa
o diálogo UMG compacto; o caminho nativo fica documentado para um teste isolado futuro. Sem
`FGameplayTag`/struct montado à mão e sem tocar em `UDialogSystemComponent.MessageMap` (TMap).

## O que é nativo de verdade vs aproximação

**Nativo de verdade (lido dos assets e verificado por propriedade):** cores hex, fontes
Clarika/Accia carregadas do jogo, tamanhos 18/20/22/23/25/28, proporções do confirm (borda 2px,
conteúdo 640, título 28 amarelo, corpo 20, divisor 1px), toast à direita com sombra e fio, seleção
amarela sobre yellow15, divisores 1px, paleta de estados (branco/amarelo/vermelho/verde).

**Aproximação:** UMG em vez de Noesis (sem os ornamentos vetoriais e o typeface Grand Cru como
primeira escolha); o "keycap" do prompt é uma borda com a letra E, não o ícone nativo; sem texturas
/brushes nativos (não existem SlateBrushAsset); o HUD da polícia usa I/II/III no lugar de ícones
vetoriais; o diálogo é um UMG compacto, não o `ConfirmDialogWindow`; animações de opacidade nativas
não foram replicadas.

## Patches para os donos (não editei estes arquivos)

### MafiaCivilianCombat — toast de saque (4 linhas no topo de `M.toast`)

```lua
function M.toast(msg)
    if not CONFIG.TOAST then return end
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Toast) == "function" then
        if pcall(ui.Toast, msg, CONFIG.TOAST_SECONDS, "money") then return end
    end
    -- ... widget antigo como fallback ...
```

Isso troca o retângulo de debug pelo toast nativo (direita, 22px, sombra). O widget antigo fica só
como fallback se o MafiaUI não estiver carregado.

### MafiaEconomy — desmanche

O arquivo atual **já está no caminho certo**: não tem painel/marcador/dica fixa; o E vende direto
(`interactAt` → `startSale`) e `showToast` já delega para `MafiaUI.Toast(text, s, "money")` com
fallback. Não é preciso patch. Se a versão integrada for antiga e ainda tiver `OpenPanel`/marcador:

- Trocar `showToast` pelo bloco acima.
- Remover a chamada de `OpenPanel` do `interactAt` e chamar `startSale(shop, v)` direto (venda
  direta, como o arquivo atual).
- Se quiser confirmação (opcional, adiciona atrito):

```lua
local ui = rawget(_G, "MafiaUI")
if type(ui) == "table" and type(ui.Confirm) == "function" then
    return ui.Confirm("Vender carro?", "Desmanchar por " .. fmtMoney(offer) .. "?",
        function() startSale(shop, v) end,
        function() showToast("Venda cancelada.", 2, "warn") end)
end
return startSale(shop, v)
```

- Não desenhar marcador/dica próprios: o mapa já usa ícones nativos (MafiaMapMarkers) e o prompt
  de interação deve ser `MafiaUI.Prompt("Vender carro")` só enquanto o carro estiver no raio.

## Teste manual

1. Integrar (`'ui' = 'MafiaUI'` no build) e entrar no Free Ride. Log esperado:
   `[MafiaUI] carregado…` e, no primeiro texto estilizado,
   `[MafiaUI] fonte nativa carregada: Font …Clarika…` e `FontFace …Accia…`.
2. **F12**: painel escuro com título amarelo 28, divisor de 1px, linhas 20px, seleção em amarelo
   (texto e fundo yellow15), rodapé cinza. Setas/Enter/Esc como antes. Em `config.ini`, seção
   `[ui]`: `enabled`, `font`, `toast`.
3. **Polícia**: cometer um crime testemunhado. O HUD no canto superior direito deve mostrar
   `PROCURADO I/II/III` + status em Clarika 22, branco (não visto), amarelo (buscando/escapando)
   ou vermelho (visto). `HudUseStars=true` volta às estrelas antigas.
4. **Bodyshop**: G perto de um carro. Título/valores em Clarika; aba ativa amarela sobre
   yellow15; linha selecionada em amarelo; divisores finos.
5. **Toast**: vender um carro no desmanche ou saquear um civil; o aviso deve aparecer à direita,
   sem caixa, com fio colorido e sombra.
6. **Confirm**: pela ponte, `_G.MafiaUI.Confirm("Vender carro?","Desmanchar por 850 D?",fn,fn)`;
   setas trocam SIM/NÃO, Enter confirma, Esc cancela; o movimento volta ao fechar.
7. Se a fonte nativa não aparecer, conferir o log do UE4SS: "fonte nativa indisponível" indica
   LoadAsset falhou (mantém Roboto); "fonte nativa carregada" com a fonte ainda estranha indica
   problema de typeface (reportar o nome lido em `tb.Font.FontObject`).

## Como reextrair os XAML (se precisar)

Com o AES do brief, `tools/retoc/retoc.exe -a <AES> get <pakchunk0-Windows.utoc> <chunk-id>
<saida>.uasset`, achando o chunk-id em `retoc list pakchunk0-Windows.utoc --path --size`; o XML é
texto plano a partir de `<UserControl`/`<ResourceDictionary` dentro do `.uasset`. Os assets são
pequenos (ColorResources 15 KB, ConfirmDialogWindow 7 KB, PauseMenuWindow 60 KB).

## 2026-11-27 — uma chave de fonte e fontes fixadas no RootSet

- **Chave única**: `CONFIG.USE_NATIVE_FONT` foi eliminada. A só chave é `CONFIG.UseNativeFont`,
  lida de `config.ini` (`[ui] font`, default true) no load e gravada pelo F12
  (`MafiaUI` opção "Fonte nativa do jogo"). Nada mais de duas chaves divergindo.
- **Fontes /Game fixadas**: `fontObject` agora segue o padrão já verificado em
  MafiaEconomy/MafiaCivilianCombat/MafiaTraffic/MafiaWorld/MafiaPolice — asset carregado por
  `LoadAsset` é fixado num `UObjectLibrary` no RootSet (`StaticConstructObject` com
  `RF_INTERNAL_ROOTSET` + `lib.Objects`), com `HasAnyInternalFlags(0x10000000)` para recusar
  objeto condenado. O cache é revalidado com `usable()` antes de cada uso; se o GC invalidou,
  recarrega. Se a fixação falhar, a fonte nativa **não** é usada (cai na fonte padrão do
  TextBlock) em vez de arriscar crash do GC. Falha de carga tenta de novo no máximo a cada 20 s.
  Não foi inventada nenhuma API nova: são as mesmas chamadas dos outros módulos.
- **Toast**: auditado `ExecuteWithDelay(ms, fn)` na ordem certa (Docs/lua-api/
  global-functions/executewithdelay.md, parâmetro 1 = ms, 2 = função). O código já estava
  correto; o comentário no local registra a verificação. Nenhuma outra chamada com ordem
  invertida existe nos módulos Lua do workspace.
- **API pública inalterada**: `Toast`, `Prompt`, `Confirm`, `StyleText`, `StylePanel`,
  `Color`, `Key` etc. continuam com as mesmas assinaturas (Bodyshop/Police não mudam).

Verificar ao vivo:

1. Log ao primeiro texto estilizado: `fonte nativa carregada e fixada: Font ...Clarika...` e
   `FontFace ...Accia...`. Se aparecer "não fixada", a fonte padrão é usada e o motivo está no log.
2. F12: alternar "Fonte nativa do jogo"; o valor deve persistir no `config.ini` (`[ui] font`) e
   valer após reiniciar o jogo (uma chave só).
3. Forçar um GC (jogar alguns minutos, trocar de área) e abrir o menu: o texto deve continuar
   legível, sem crash e sem "fonte nativa indisponível" repetido.
4. Toast: `_G.MafiaUI.Toast("+120 Dinari", 2, "money")` deve sumir depois de ~2 s (ordem do
   `ExecuteWithDelay`), sem ficar preso na tela.

## 2026-11-27 — UI nativa do jogo no HUD/prompt/saque (spike Noesis)

### Premissa corrigida: `TrespassHUDWindow` é banner, não medidor

O XAML extraído (`tmp_ui_extract/xaml/TrespassHUDWindow.xaml`) mostra um banner no topo direito
(Grid de 40 px, margem `0,64,64,0`), com `AlertText` em rich text e visual states `None` e
`Hostile`. O storyboard `StateStoryboard-Hostile` mostra texto/ícone e **faz fade-out em 4,5 s**
(segura até 4 s, opacidade 0 em 4,5 s). `Trespassing` (enum 1) não tem storyboard. Conclusão:

- o HUD persistente de procurado continua sendo o UMG do MafiaPolice (Clarika, cores/safezone);
- o banner nativo é usado para EVENTOS (`MafiaUI.NativeAlert`), não como medidor.

### Rota nativa implementada em MafiaUI

`mods/lua/MafiaUI/Scripts/main.lua` ganhou o helper local `NativeUI` (mesmo estado Lua, sem mod
separado). Ordem usada, provada ao vivo no canal a (27/11):

1. `LoadAsset` do caminho completo do XAML; valida a classe `NoesisXaml`; `pinObject` no
   `UObjectLibrary` do RootSet (o mesmo `MAFIAUI_PIN` das fontes). O XAML fica em
   `S.nativeXaml` e é reaproveitado entre usos/recargas.
2. `StaticConstructObject("/Script/NoesisRuntime.NoesisInstance", GameInstance)`.
3. `BaseXaml = xaml`, lido de volta; `EnableKeyboard=false`, `EnableMouse=false`,
   `SetUserFocusToViewport=false` (não roubar input).
4. `InitInstance()`; view model `StaticConstructObject("/Script/NeroUI.<VM>", GameInstance)`;
   pin da VM; `SetDataContext(vm)`; então `AddToViewport(z)`; `SetVisibility(3)`
   (HitTestInvisible); confere `IsInViewport()` e lê `WidgetComponent`.
5. Um widget por tipo (`wanted`/`prompt`/`loot`), mantido entre usos; troca de mundo recria.
   Qualquer falha em pcall/valid desliga o tipo por 20 s e a fachada devolve false.
   Recarga por `dofile` faz `RemoveFromParent` nos widgets para não deixar órfãos no viewport.

Classes e caminhos:

- `/Game/Nero/NeroUI/Xaml/TrespassHUDWindow.TrespassHUDWindow` +
  `/Script/NeroUI.TrespassHUDViewModel`
- `/Game/Nero/NeroUI/Xaml/InteractionPromptsWindow.InteractionPromptsWindow` +
  `/Script/NeroUI.InteractionPromptsViewModel` +
  `/Script/NeroUI.InteractionPromptsScreenStackedButton`
- `/Game/Nero/NeroUI/Xaml/LootingTextWindow.LootingTextWindow` +
  `/Script/NeroUI.LootingTextViewModel` + `/Script/NeroUI.LootingTextData`

### Fachadas (com fallback)

| API | O que faz | Fallback |
|---|---|---|
| `NativeAlert(level, status, text)` | banner transitório: `AlertText=text`; o primeiro alerta seta `CurrentTrespassState=Hostile(2)` **antes** do `AddToViewport`; alertas seguintes fazem `None(0)` e `Hostile(2)` 50 ms depois para re-disparar o storyboard. Nível 0/none não cria widget. | `false`: o MafiaPolice mantém o HUD UMG persistente. |
| `NativePrompt(action, key, context)` | `InteractionPromptsWindow`: um `UInteractionPromptsScreenStackedButton` em `ScreenSpacePanel` (append `arr[#arr+1]`, lido de volta). `Action`/`Context` são nomes de input action/context; `ActionKey` escolhe o ícone; `bIsKeyboard=true`; `bIsScreenSpacePanelVisible=true`. Sem label de texto (o XAML nativo é tecla+ícone). `NativePrompt(nil)` esconde. | `false`: o chamador usa `Prompt` (UMG). |
| `NativeLoot(text, lootType?)` | `LootingTextWindow`: cria `ULootingTextData` com `LootItem_Text=FText(text)`, `LootType=9` (Dinari), `ParentViewModel=vm`; append em `LootItems`; `LootingTextInAnim=true` após 100 ms e `LootingTextOutAnim=true` após 3 s (por item). Em `LOOT_SECONDS+1 s` chama `data:AfterLootItemOutAnimCompleted()` para o presenter remover o item; se a chamada falhar, apaga o texto e zera o ícone (`LootType=0`). | `Toast(text, 3, "loot")` dentro da própria API. |
| `NativeRelease(kind?)` | remove um/todos os widgets do viewport; o XAML fixado permanece. | — |
| `NativeUI.Ensure/SetVM/Show/Hide/Release` | helper de diagnóstico no mesmo estado Lua (um widget por tipo; `Show/Hide` mexem na visibilidade do widget inteiro). As fachadas acima são o caminho normal. | — |

`CONFIG.NativeUI = true` por padrão; F12 → "Interface (estilo do jogo)" → "UI nativa do jogo
(experimental)", persistido em `[ui] native` do `config.ini`. Desligar remove os widgets na hora;
o UMG segue igual.

### Verificado ao vivo vs pendente

Verificado no canal a (jogo aberto, sem crash): classes `/Script` existem; os três XAMLs carregam
com `LoadAsset`; `StaticConstructObject` das view models; append `arr[#arr+1]=obj` cresce
`ScreenSpacePanel` e `LootItems`; `UNoesisInstance` na ordem acima (BaseXaml → InitInstance → VM
→ SetDataContext → AddToViewport) fica com `IsInViewport=true`; remoção com `RemoveFromParent`.

Pendente de validação visual/uso:

- render real das três janelas e bindings Noesis (texto/ícone, keycap, animações de entrada/saída);
- re-disparo do storyboard None→Hostile com 50 ms (o banner deve reaparecer a cada evento);
- `LootingTextData`: se `AfterLootItemOutAnimCompleted` remove o item de `LootItems` sozinho;
- `InteractionPromptsWindow`: `bIsBorderVisible` não aparece no dump da VM (fica no
  `UInteractionPromptsData`); o painel pode aparecer sem a pílula escura. O keycap/ícone não
  depende disso;
- input: `EnableKeyboard/Mouse=false` + `SetVisibility(3)` devem impedir roubo de foco, mas isso
  precisa ser sentido no jogo;
- F12 desligar/ligar com widget vivo; recarga por `dofile`; troca de mundo.

### Roteiro de teste ao vivo (TrespassHUD primeiro)

Pré: jogo aberto, MafiaUI carregado no mesmo estado (`_G.MafiaUI`), `Config.NativeUI=true`.
Conferir no log `[MafiaUI] native wanted pronto: TrespassHUDWindow ...`.

1. `_G.MafiaUI.NativeAlert(2, "search", "PROCURADO II - BUSCANDO")` → banner no topo direito
   (texto/ícone), some sozinho em ~4,5 s.
2. Repetir o comando nas mesmas condições → deve re-disparar (None→Hostile em 50 ms).
3. `_G.MafiaUI.NativeAlert(0, "none", "")` → não cria widget nem mostra nada.
4. Falha forçada: F12 desliga "UI nativa do jogo"; repetir 1 → retorna false, nada aparece.
   Religar e repetir.
5. Prompt: `_G.MafiaUI.NativePrompt("IA_Interact_Default", "E", "IMC_Default")` → keycap no
   rodapé; `NativePrompt("IA_Interact_Default", "Loot", "IMC_Default")` → ícone de loot;
   `_G.MafiaUI.NativePrompt(nil)` esconde.
6. Loot: `_G.MafiaUI.NativeLoot("+120 Dinari", 9)` → linha à direita entra e sai em ~3 s;
   repetir duas vezes com 1 s de intervalo → duas linhas independentes.
7. Fallback do loot: F12 desliga a UI nativa e repetir → `Toast` UMG à direita.
8. Polícia: crime testemunhado (`_G.MafiaPolice.ReportCrime(...)`); o HUD UMG continua
   persistente e o banner nativo aparece nas transições (denúncia, a caminho, buscando, visto,
   escapando). Sem MafiaUI, o HUD UMG fica idêntico ao anterior.
9. Recarga: `dofile` do `ui.lua`/`police.lua` → sem widget duplicado no viewport.

Atenção: `MafiaFreeRide/Scripts/ui.lua` é gerado pelo build. Sem rebuild, o jogo em execução
continua com a versão antiga; o roteiro vale depois de `scripts/build-freeride.ps1` ou de um
`dofile` do `MafiaUI/Scripts/main.lua` no mesmo estado Lua.

### Patch para o MafiaCivilianCombat (arquivo do outro agente — NÃO editado)

O `M.toast` do MCC já delega para `MafiaUI.Toast` com fallback para o widget antigo. Para o saque
usar a linha nativa, trocar a chamada em `giveLoot` (por volta da linha 2120 do arquivo atual):

```lua
        local msg, ui = string.format("+%d Dinari", amount), rawget(_G, "MafiaUI")
        local ok, shown = false, false
        if type(ui) == "table" and type(ui.NativeLoot) == "function" then
            ok, shown = pcall(ui.NativeLoot, msg, 9)
        end
        if not (ok and shown == true) then
            local ok2, shown2 = false, false
            if type(ui) == "table" and type(ui.Toast) == "function" then
                ok2, shown2 = pcall(ui.Toast, msg, CONFIG.TOAST_SECONDS, "loot")
            end
            if not (ok2 and shown2 == true) then M.toast(msg) end -- widget antigo
        end
```

`NativeLoot` já tenta o `Toast` internamente; a chamada explícita acima mantém o fallback mesmo se
o MafiaUI estiver carregado numa versão sem `NativeLoot`.

Prompt de saque: o MCC não tem detecção contínua de corpo alvo (o E é pontual em
`M.lootLookedAtBody`), então não há hoje um ponto natural para o prompt. Se o dono adicionar uma
varredura por tick (corpo válido no cone/raio), o patch é:

```lua
local function lootPrompt(show)
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.NativePrompt) == "function" then
        if pcall(ui.NativePrompt, show and "IA_Interact_Default" or nil, "Loot", "IMC_Default") then return end
    end
    if type(ui) == "table" and type(ui.Prompt) == "function" then
        pcall(ui.Prompt, show and "SAQUEAR" or nil, "E")
    end
end
```

O painel nativo não tem label: mostra a tecla E + o ícone de loot. O texto "SAQUEAR" só existe no
fallback UMG.

## 2026-11-27 — prova ao vivo da rota Noesis e correção do Toast

- `TrespassHUDWindow` + `UTrespassHUDViewModel`: `SetDataContext` + `AddToViewport` =>
  `IsInViewport=true`, sem crash.
- `InteractionPromptsWindow` + `UInteractionPromptsViewModel`/botão: append `arr[#arr+1]`,
  prompt E no viewport, sem crash.
- `LootingTextWindow` + `ULootingTextViewModel`/`ULootingTextData`: append, "+12 Dinari" no
  viewport, sem crash.
- Helper final no estado real do MafiaFreeRide (canal z): `NativeAlert`, `NativePrompt` e
  `NativeLoot` retornaram `true`; widgets criados; jogo estável.
- **Bug real do Toast:** `ExecuteWithDelay` exige `integer`; `seconds*1000` vinha float e
  causava `No overload found` (log 09:29). Corrigido com `math.floor` no `Toast` e nos dois
  delays do `NativeLoot`. Build/parse OK; reteste ao vivo pendente (o jogo fechou antes).
- O `TrespassHUD` é transitório (fade ~4,5 s): a polícia usa o banner para **eventos** e
  mantém o HUD UMG persistente.
- MCC: `giveLoot` agora tenta `NativeLoot(msg, 9)` e cai em `M.toast`/Toast/widget antigo.

### Hotfix 27/11 — UI nativa desligada por padrão

- Crash real `EXCEPTION_ACCESS_VIOLATION reading 0xffffffffffffffff`: minidump com
  `ExceptionAddress 0x142bfebc8` = `MafiaTheOldCountry.exe+0x2bfebc8`, pilha passando por
  `USER32` (message pump/input). O `TrespassHUD` nativo foi criado às 09:35:20 com
  `WidgetComponent=false`; o usuário atirou depois. O RIP está no EXE, não no `Noesis.dll`.
- Causa provável: widget Noesis no viewport entrando no caminho de input com view/
  `WidgetComponent` inválido.
- Hotfix: `CONFIG.NativeUI=false` (MafiaUI) e `CONFIG.NativeAlert=false` (MafiaPolice) por
  padrão; o F12 religa. O fallback UMG nativo-estilizado continua e o MCC cai em `M.toast`.
- Fix definitivo pendente: usar `UPrimeView` e exigir `WidgetComponent` válido antes do
  `AddToViewport`, ou manter o Noesis desligado. Reteste ao vivo obrigatório antes de religar.


## 2026-11-28 — CarSelector (tela cheia no estilo da garagem nativa)

`_G.MafiaUI.CarSelector`: `Open(spec)`, `Update(patch)`, `Close(reason)`, `IsOpen()`,
`Key(name)` (`up/down/a/d/left/right/f/enter/c/v/esc`), `SetSubject({X,Y,Z,Yaw}|nil)`,
`Selected()`, `Status()`. Formato do `spec` no doc de `csOpen` (abas com itens `{id, title,
subtitle, badge, enabled, primaryLabel, detail = {brand, rows, bars}}`, `actions`, `balance`,
`background = "veil"|"solid"`, `pause`, `hidePlayer`, `hideHud`, callbacks `onFocus/onAction/
onTab/onClose`). Medidas em `CONFIG.CAR_SELECTOR`, tiradas de `ui-ref-native-garage-cars-list.png`.

- Layout em CanvasPanel com posições de referência 1920x1080; coluna direita ancorada à direita.
  Item focado amarelo com sublinhado de 2px (VerticalBox auto-size = largura do texto); última
  linha em 35% de opacidade quando há mais itens; barra de rolagem fina. Teclas como no rodapé
  nativo (caixa branca + letra `pureBlack`). Losango = Border 45° (`SetRenderTransformAngle`).
- Laterais escurecidas por 19 faixas sobrepostas de `pureBlack` com alfa derivado (sem corte duro);
  véu `pureBlack15` no centro. Cores novas na paleta: `pureBlack15` (as faixas usam `pureBlack`
  com outro alfa via `csAlpha`).
- Entrada: `SetIgnoreMove/LookInput`, `pawn:DisableInput(pc)`; restaura só o que fez. HUD nativo:
  `AHUD.bShowHUD = false` (some vida/arma e o prompt "E" nativo; verificado ao vivo) e os prompts
  do MafiaUI são suprimidos enquanto aberto. Esc fecha (na visão livre volta) e arma o guarda do
  pause. Teclas novas registradas com flag própria (`MAFIAUI_keys2Registered`); fora do seletor o
  despacho ignora A/D/F/C/V/setas.
- Câmera: CameraActor nosso, 3 ângulos (C), view target restaurado e câmera destruída depois do
  blend; reafirma o view target por ~6 s se o jogo trocar.
- Verificado ao vivo (canal y, 28/11 22:03–22:11): abrir, foco, C, V, Esc sem pause, HUD/câmera/
  entrada restaurados. Capturas `production/qa/evidence/garage-native-*.png`.
- Não verificado: navegação com muitos itens (só 1 registro no save) e a rolagem.


## 2026-11-28 (noite) — CarSelector: extensões para o bodyshop (compatíveis com a garagem)

- Item: `swatch {R,G,B,A}` (quadrado com contorno antes do texto), `equipped` (losango vazado à
  esquerda, amarelo no foco), `price` + `priceColor` (losango + valor à direita; `badge` vence).
- Aba: `countFormat = "position"` ("sel/n"), `selected` (foco inicial por aba). Spec: `tabWindow`
  (padrão `TAB_WINDOW` 5 de `MAX_TABS` 6 widgets, ‹ › quando há mais), `listRight`, `titleMax`,
  `titleMaxBadge`, `messageColor`. Barras: `after` (antes/depois: ganho amarelo, perda vermelha,
  marcador no depois) e `steps` (segmentos reais, mesma largura total).
- Mensagem do rodapé agora no tamanho `hint`. `Confirm(title, body, onYes, onNo, opts)`:
  `opts.defaultNo` abre com NÃO em foco.
- A garagem não mudou de spec; captura `bodyshop-native-garage-regression.png` igual à de 28/11.
