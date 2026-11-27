# Menu de mods (F12) e config.ini

## Como usar

- **F12** abre e fecha o menu, que aparece no meio da borda esquerda.
- **Setas cima/baixo** escolhem a linha, que fica destacada em dourado.
- **Enter**, **seta esquerda** e **seta direita** ligam/desligam o item ou trocam o valor (a seta esquerda volta na lista de valores).
- **Esc** também fecha o menu. O jogo recebe o Esc e abre a pausa. Com o jogo pausado (pausa, mapa, diário), o menu fecha sozinho.
- Cada mudança vale na hora e é gravada em `mods/lua/MafiaFreeRide/config.ini`, que pelo junction é `...\ue4ss\Mods\MafiaFreeRide\config.ini`.
- Com o menu aberto, o personagem a pé não anda (veja "Input" abaixo).

Itens atuais:

| Módulo (seção do ini) | Chaves |
|---|---|
| Tráfego (`traffic`, do agente de tráfego) | `enabled`, `density`, `missions` |
| Combate a civis (`civilian_combat`) | `enabled`, `missions`, `runover`, `threaten`, `loot` |
| Roubo de carros (`car_theft`) | `enabled`, `mode` (`auto`/`always`), `missions` |
| Polícia (`police`) | `enabled`, `missions`, `hud` |

Saíram as teclas Ctrl+F9, Ctrl+F11 e Ctrl+F12. A tecla E (roubo e saque) continua.

## Arquitetura

- `MafiaFreeRide/Scripts/main.lua` carrega o ini **antes** dos módulos e expõe em `_G.MFR`:
  - `getSetting(id, key, default)`: o tipo do retorno segue o do default. Para boolean aceita true/false/1/0/on/off/yes/no; para number usa `tonumber`.
  - `setSetting(id, key, value)`: grava o ini e devolve true/false.
  - `registerModule(def)`: `def = {id, name, isEnabled, setEnabled, options={{id, name, kind="bool"|"choice", values, labels?, get, set}}}`. Registrar o mesmo id de novo substitui e mantém a posição.
  - `setModuleEnabled(id, bool)` e `setModuleOption(id, optId, v)`: o menu usa estas. Elas aplicam no módulo em `pcall`, depois gravam (a chave `enabled` ou o id da opção) e devolvem `ok, gravou`.
  - `getModules()`, `loadConfig()`, `saveConfig()`, `parseIni(text)`, `configPath`.
- Formato do ini: `[secao]` e `chave = valor`, UTF-8 sem BOM, CRLF, seções e chaves em ordem alfabética. Comentários começam com `;` ou `#`. Chaves desconhecidas são preservadas.
- Gravação: escreve `config.ini.tmp` inteiro. Depois renomeia `config.ini` para `.bak`, renomeia `.tmp` para `config.ini` e apaga o `.bak` (no Windows, `os.rename` não sobrescreve). Se o jogo cair no meio, a leitura tenta `config.ini`, depois `.bak`, depois `.tmp`.
- Os módulos leem o estado inicial do ini a cada carga (o ini é a fonte da verdade) e não gravam nada. Quem grava é o MFR.
- Menu: `menu.lua` (fonte em `mods/lua/MafiaMenu/Scripts/main.lua`), carregado por último. A API fica em `_G.MafiaMenu`: `Open`, `Close`, `Key(name)`, `IsOpen`, `Rows`, `Refresh`, `State`, `Config`. As teclas despacham por `_G.MAFIAMENU_DISPATCH`, registradas uma vez por estado Lua.

## Desenho (UMG em código)

Árvore: UserWidget (outer GameInstance) > WidgetTree > CanvasPanel > Border (painel, ancorado à esquerda e no meio, `SetRenderScale` 0.72) > VerticalBox. O VerticalBox tem o título, depois uma linha por item, depois o rodapé. Cada linha é um Border com HorizontalBox, rótulo (TextBlock, `SetMinDesiredWidth` 430) e valor (um Border com TextBlock, 230).

- A cor de cada linha vem de `Border:SetContentColorAndOpacity`, e o destaque, de `Border:SetBrushColor`. Os structs são todos simples (FLinearColor, FMargin, FVector2D, FAnchors). Nada de FSlateColor ou FSlateFontInfo montado à mão.
- O texto tem sombra (`SetShadowOffset`/`SetShadowColorAndOpacity`). A fonte é a padrão do TextBlock e o tamanho vem de `CONFIG.SCALE`.
- O widget fica no viewport e só muda entre Collapsed e HitTestInvisible. Ele é remontado quando a lista de linhas muda ou o mundo troca. Na troca de mundo a referência é só descartada, sem tocar no widget.
- Classes `/Script/UMG.*`: `StaticFindObject` uma vez cada, com cache permanente.

## Input

O UE4SS não consome teclas, então o jogo também recebe setas, Enter e Esc. Com o menu aberto, o menu chama `PlayerController:SetIgnoreMoveInput(true)` (contador da engine). Ao fechar, chama `false`, mas só se o controlador for o mesmo. Na troca de mundo, nada é desfeito, porque o contador era do controlador antigo.

- Efeitos colaterais verificados ao vivo:
  - O **MafiaTraffic** entende `IsMoveInputIgnored` como "input bloqueado" e fica suspenso enquanto o menu está aberto (log `suspenso: input bloqueado` e depois `retomado`). Para evitar isso, ele pode consultar `_G.MafiaMenu.IsOpen()`.
  - O **MafiaCarTheft** recusa o E com o menu aberto, o que é aceitável.
  - O **MafiaCivilianCombat** só se suspende se movimento **e** câmera estiverem ignorados, então não é afetado.
- Não verificado: se a engine chamar `ResetIgnoreInputFlags` (cutscene) com o menu aberto, o `false` do fechamento é limitado a 0 pela engine, sem efeito. No carro, não é garantido que `IgnoreMoveInput` bloqueie as setas.
- Não descobri se o jogo usa setas ou Enter na jogabilidade. A leitura em massa dos InputMappingContext derrubou o jogo (abaixo) e não foi repetida.

## Verificado ao vivo (canal y, 26/11 20:40 a 20:50)

- Infra do ini carregada no estado real (bloco do main.lua executado pela ponte). `parseIni` lida com BOM, CRLF, espaços e acento.
- `dofile` de `civilian_combat.lua`, `car_theft.lua`, `police.lua` e `menu.lua` no estado real. Os quatro módulos aparecem no menu (o tráfego se registrou pela API sem ajuste).
- `Key('f12')` abre: widget válido, no viewport, `IsMoveInputIgnored` = true.
- Cada item foi alternado duas vezes, ida e volta, por `Key('enter'|'left'|'right')` depois de navegar com `Key('down')`. Os 11 itens de combate, roubo e polícia mudaram e voltaram (Rows antes, durante e depois). O liga/desliga do tráfego não foi alternado, para não atrapalhar o agente dele. No log:
  - civis: `inativo (desligado)` e depois `ativo: freeride`;
  - polícia: `removidos 2 policiais e 1 viaturas (desligado)` e nível 0. O teste zerou um procurado real do usuário;
  - roubo: `modo: auto/always`.
- Esc fecha, e o movimento é liberado (`blockedPc` nil).
- O usuário usou o menu de verdade às 20:41:19-36: mudou a densidade do tráfego com as setas e o modo do roubo, e fechou com F12. Logo, F12 e as setas reais funcionam e o widget estava na tela. Não consegui uma captura do menu: quando capturei, o jogo estava no mapa ou pausado, e o menu fecha na pausa.
- ini: gravado a cada mudança, sem `.tmp`/`.bak` sobrando. Teste de releitura: `setSetting(threaten=false)`, depois `config={}` e `loadConfig()`, depois `getSetting` devolveu false. Em seguida, `dofile civilian_combat.lua` mostrou a linha "Medo da arma apontada = não". Restaurado pelo menu para true.

## Crash causado por este trabalho (20:31)

Comando de investigação no canal y: `FindAllOf("InputMappingContext")` e, em cada mapping, `e.Action:GetFName()` sem `valid()`. Num mapping com Action nulo, o UE4SS leu o endereço 0x18 (`UObjectBase::setup_member_functions` lambda), e o `pcall` não protegeu. Lição: `valid()` também em campos UObject de structs.

## Limitações / suposições

- A fonte e o tamanho não foram conferidos por captura. Ajuste `CONFIG.SCALE`, `LABEL_WIDTH` e `VALUE_WIDTH` em `MafiaMenu/Scripts/main.lua` se precisar.
- Desligar o roubo não cancela um roubo em andamento, que termina e restaura o carro sozinho.
- As opções "missões" e "indicador" da polícia valem a partir do próximo tick (até `UpdateIntervalMs`).
- Teclas antigas (Ctrl+F9/F11/F12) registradas por um estado Lua anterior viram no-op depois do `dofile` e somem no próximo reinício do jogo.

## Teste manual

1. No Free Ride, aperte F12: o painel "MODS" aparece à esquerda.
2. Use as setas cima/baixo e confira o destaque. Use Enter ou esquerda/direita num item e confira o valor e o efeito. Por exemplo, Polícia DESLIGADO remove os policiais na hora.
3. Feche (F12), saia do jogo, abra `config.ini` e confira os valores. Reabra o jogo e confira que o menu mostra o mesmo estado.

## Painel genérico (garagem, lojas): `_G.MafiaMenu.OpenPanel`

A UI é a mesma do menu F12. Só um menu ou painel fica aberto por vez: abrir um painel fecha o menu ou o painel anterior (que recebe `onClose`). Com o painel aberto:

- setas cima/baixo escolhem a linha (com volta do fim para o início);
- esquerda/direita pulam uma página;
- **Enter** chama `onSelect`;
- **Esc** ou **F12** fecham (F12 com painel aberto só fecha, não abre o menu).

A lista rola quando há mais de `CONFIG.MAX_VISIBLE_ROWS` linhas (16), e o canto superior direito mostra "5-20 de 30". O movimento fica travado como no menu. A pausa do jogo, a troca de mundo ou a recarga do menu fecham o painel e chamam `onClose`.

API (resolva na hora com `rawget(_G, "MafiaMenu")`):

| Função | Retorno |
|---|---|
| `OpenPanel(def)` | `true` ou `false, motivo` ("jogo pausado", "sem jogador", erro de def) |
| `UpdatePanel(def)` | `true`, ou `false` se nenhum painel está aberto ou se `def.id` não bate |
| `ClosePanel()` | `true` se fechou (chama `onClose`) |
| `IsPanelOpen()`, `IsMenuOpen()`, `IsOpen()` | `IsOpen` vale para menu **ou** painel, os dois travam o movimento |
| `CurrentPanelId()` | id do painel aberto ou nil |

`def`:

- `id`: string. `title`: string. `subtitle`: opcional, uma linha abaixo do título. `footer`: opcional, uma linha de destaque acima da ajuda, por exemplo o saldo.
- `rows = { {label, right?, enabled?, data?}, ... }`. `right` é o texto da coluna da direita, por exemplo o preço. Com `enabled == false`, a linha fica cinza, pode ser navegada, mas o Enter não chama `onSelect`. `data` é livre e volta no callback.
- `onSelect(row, index)` e `onClose()` rodam em `pcall`, no game thread. Um erro no `onSelect` aparece no rodapé em vermelho e vai para o log. O `onSelect` pode chamar `UpdatePanel`, `ClosePanel` ou `OpenPanel`.
- `UpdatePanel` aplica só os campos presentes. `false` apaga `subtitle`/`footer`. Trocar `rows` mantém a seleção no mesmo índice, limitado ao novo total.
- O menu guarda uma cópia rasa do def, mas `rows` é a mesma tabela. Para mudar as linhas, passe uma tabela nova em `UpdatePanel`.

Exemplo (garagem):

```lua
local function openGarage()
    local menu = rawget(_G, "MafiaMenu")
    if not (menu and menu.OpenPanel) then return end
    local rows = {}
    for i, car in ipairs(GARAGE_CARS) do
        rows[i] = { label = car.name, right = car.price .. " D", enabled = car.price <= money(), data = car }
    end
    local ok, why = menu.OpenPanel({
        id = "garage",
        title = "GARAGEM",
        subtitle = "Escolha um carro para buscar",
        footer = "Saldo: " .. money() .. " Dinari",
        rows = rows,
        onSelect = function(row, index)
            -- row.data é o carro; revalide qualquer UObject aqui (valid()) antes de usar
            if buy(row.data) then
                menu.UpdatePanel({ footer = "Saldo: " .. money() .. " Dinari" })
                -- ou menu.ClosePanel() para fechar depois da escolha
            end
        end,
        onClose = function() log("garagem fechada") end,
    })
    if not ok then log("garagem não abriu: " .. tostring(why)) end
end
```

Verificado ao vivo (canal u, 21:30). Usei um painel de 30 linhas, com uma a cada sete desabilitada, rodapé de saldo e subtítulo. A captura mostrou o layout certo: título dourado, "5-20 de 30", linhas desabilitadas em cinza, seleção destacada, saldo e ajuda. Resultados:

- 19 vezes "down" levaram a seleção à linha 20, com a lista rolada para 5-20;
- Enter chamou `onSelect(row 20, data.n=20)`, que atualizou o saldo pelo `UpdatePanel`;
- Enter numa linha desabilitada não chamou nada;
- as páginas esquerda/direita funcionaram;
- `UpdatePanel` com outro id foi recusado; com 5 linhas, o painel foi remontado e continuou visível, com a seleção limitada a 5;
- F12 fechou e chamou `onClose`, e `IsMoveInputIgnored` voltou a false;
- abrir um painel fechou o menu;
- Esc fechou;
- um erro no `onSelect` apareceu no rodapé com o painel aberto;
- `ClosePanel` duplo deu false; def sem `rows` foi recusado com mensagem.

## 2026-11-27 — F12 não abre sobre a bodyshop; rodapé sem texto técnico

- `canOpen` agora consulta, com `rawget` e `pcall` (sem dependência dura):
  `_G.MafiaBodyshop.IsOpen()` e `_G.MafiaUI.IsConfirmOpen()`. Com qualquer um aberto, o F12
  (menu e painéis) não abre; o motivo vai para o log ("bodyshop aberto" / "confirmação aberta").
  `MafiaPolice` não tem estado modal (`IsOpen`); o HUD dele não bloqueia o menu.
- Textos visíveis do rodapé trocados por mensagens curtas de jogo, com o detalhe no log:
  - `Falhou: ...` -> `Não foi possível aplicar.`
  - `Aplicado, mas config.ini não foi gravado (ver log)` -> `Aplicado.`
  - `Erro: ...` do `onSelect` de painel -> `Não foi possível completar.`
- Layout, navegação e desenho não mudaram.

Verificar ao vivo:

1. Com o F12 aberto, abrir a bodyshop (G perto de um carro) deve fechar o menu (pausa/estado)
   e, depois, o F12 não deve abrir por cima da bodyshop até fechá-la.
2. Abrir o F12 com um `MafiaUI.Confirm` aberto (pela ponte) deve ser recusado; o log mostra o motivo.
3. Forçar uma falha de `setEnabled`/`set` (por exemplo, desligar a fonte nativa com um valor
   inválido injetado) e conferir que o rodapé mostra só "Não foi possível aplicar." e o erro
   completo está no log do UE4SS.

