-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaMenu/Scripts/main.lua. Não editar.
-- MafiaMenu: menu de mods do MafiaFreeRide (F12) e painel genérico de lista para outros módulos
-- (garagem, lojas...), com a mesma aparência.
--
-- Menu F12: setas cima/baixo escolhem; Enter e setas esquerda/direita alternam ou trocam o valor;
-- F12/Esc fecham. Lista o que os módulos registraram com _G.MFR.registerModule (ver
-- MafiaFreeRide/Scripts/main.lua) e aplica cada mudança na hora por MFR.setModuleEnabled /
-- MFR.setModuleOption, que gravam o config.ini.
--
-- Painel: _G.MafiaMenu.OpenPanel(def) / UpdatePanel(def) / ClosePanel() / IsPanelOpen().
--   def = { id, title, subtitle?, footer?, rows = { {label, right?, enabled?, data?}, ... },
--           onSelect = fn(row, index), onClose = fn() }
--   Setas cima/baixo escolhem, esquerda/direita pulam uma página, Enter chama onSelect (linha com
--   enabled == false não chama), Esc/F12 fecham (onClose). Rola quando há mais linhas que
--   CONFIG.MAX_VISIBLE_ROWS. Callbacks em pcall, no game thread. Só um menu ou painel por vez.
--   Exemplo completo em notes/mod-menu.md.
--
-- Desenho: UserWidget + WidgetTree + CanvasPanel montados em código (mesma técnica do indicador do
-- MafiaPolice). Só structs simples (FLinearColor, FVector2D, FMargin, FAnchors); nada de
-- FSlateColor/FSlateFontInfo. Cor por linha via Border:SetContentColorAndOpacity.
--
-- Input: o UE4SS não consome teclas, o jogo também recebe setas/Enter/Esc. Com menu ou painel aberto
-- o controlador ignora input de movimento (AController:SetIgnoreMoveInput, contador da engine,
-- desfeito ao fechar) e o jogo é pausado (UGameplayStatics:SetGamePaused) para o jogador não morrer
-- no meio do menu. A pausa só é assumida se o jogo não estava pausado, e ao fechar/recarregar é
-- devolvida exatamente uma vez. Estados Lua não compartilham _G: a pausa é anunciada em
-- bridge/menu_paused para o keepalive do MafiaDevTools não despausar com a janela fora de foco.
-- Esc continua fechando o menu, e com o jogo pausado por fora tudo fecha sozinho.
--
-- Teste pela ponte: _G.MafiaMenu.Open(), .Close(), .Key("down"|"up"|"left"|"right"|"enter"|"f12"|"esc"),
-- .Rows() (texto das linhas visíveis), .State.

local UEHelpers = require("UEHelpers")

-- Idioma dos textos para o jogador: segue o idioma do jogo (pt* = português, outro = inglês).
-- No bundle usa _G.MFR.text, que grava o par para trocar os textos já montados quando o jogo
-- aplica o idioma dele (isso acontece depois do carregamento dos mods). Sozinho, relê o idioma
-- do motor a cada 10 s. Logs ficam em português.
local T
do
    local cached, checkedAt = nil, -math.huge
    local function engineLang()
        local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
        if not lib or not lib:IsValid() then return nil end
        local ok, v = pcall(function() return lib:GetCurrentLanguage():ToString() end)
        if not ok or type(v) ~= "string" or v == "" then return nil end
        return v:lower():match("^pt") and "pt" or "en"
    end
    --- Escolhe o texto do idioma atual do jogo.
    ---@param pt string texto em português
    ---@param en string texto em inglês
    ---@return string
    T = function(pt, en)
        local mfr = rawget(_G, "MFR")
        if type(mfr) == "table" and type(mfr.text) == "function" then return mfr.text(pt, en) end
        local now = os.clock()
        if cached == nil or now - checkedAt >= 10 then
            checkedAt = now
            cached = engineLang() or cached
        end
        return cached == "pt" and pt or en
    end
end

local CONFIG = {
    OPEN_KEY = Key.F12,
    KEYS = {
        up = Key.UP_ARROW, down = Key.DOWN_ARROW, left = Key.LEFT_ARROW, right = Key.RIGHT_ARROW,
        enter = Key.RETURN, esc = Key.ESCAPE,
    },
    CLOSE_ON_ESCAPE = true,
    BLOCK_MOVE_WHILE_OPEN = true,      -- SetIgnoreMoveInput enquanto aberto
    CLOSE_WHEN_PAUSED = true,          -- pausa/menu do jogo fecha menu e painel
    PAUSE_WHILE_OPEN = true,           -- pausa o jogo enquanto aberto; devolve ao fechar
    WATCH_MS = 400,                    -- vigia (só age com algo aberto)
    Z_ORDER = 60,
    MAX_VISIBLE_ROWS = 16,             -- acima disso a lista rola

    -- Aparência: tokens reais do jogo (notes/ui-native-impl.md). Com o MafiaUI carregado a
    -- fonte é a nativa (Clarika/Accia); sem ele fica a padrão do TextBlock.
    POSITION = { X = 48, Y = 0 },      -- a partir do meio da borda esquerda
    SCALE = 1.0,                       -- tamanhos nativos (T1=28, T2=25, T3=23, corpo=20)
    LABEL_WIDTH = 430,
    VALUE_WIDTH = 230,
    TITLE = "MODS",
    HINT = T("F12 fecha", "F12 closes"),
    FOOTER = T("Cima/Baixo: escolher    Enter, Esq/Dir: mudar    F12/Esc: fechar",
        "Up/Down: choose    Enter, Left/Right: change    F12/Esc: close"),
    PANEL_FOOTER = T("Cima/Baixo: escolher    Enter: selecionar    Esq/Dir: página    Esc/F12: fechar",
        "Up/Down: choose    Enter: select    Left/Right: page    Esc/F12: close"),
    OPTION_INDENT = "      ",
    ON_TEXT = T("LIGADO", "ON"), OFF_TEXT = T("DESLIGADO", "OFF"),
    YES_TEXT = T("sim", "yes"), NO_TEXT = T("não", "no"),

    -- Paleta nativa (ColorResources.xaml): Brand_Black/White/Grey/Yellow/Red/Green.
    PANEL_BG = { R = 0.149, G = 0.149, B = 0.149, A = 0.85 }, -- #262626 a 85%
    SEL_BG = { R = 0.941, G = 0.847, B = 0.349, A = 0.15 },   -- Brand_Yellow_15
    NO_BG = { R = 0, G = 0, B = 0, A = 0 },
    LINE_COLOR = { R = 0.910, G = 0.910, B = 0.910, A = 0.25 }, -- divisor 1px native
    TITLE_COLOR = { R = 0.941, G = 0.847, B = 0.349, A = 1 },   -- #F0D859
    SEL_TEXT_COLOR = { R = 0.941, G = 0.847, B = 0.349, A = 1 }, -- linha selecionada em amarelo
    SUBTITLE_COLOR = { R = 0.910, G = 0.910, B = 0.910, A = 1 }, -- #E8E8E8
    MODULE_COLOR = { R = 0.910, G = 0.910, B = 0.910, A = 1 },
    OPTION_COLOR = { R = 0.729, G = 0.729, B = 0.729, A = 1 },  -- #BABABA
    DIM_COLOR = { R = 0.329, G = 0.329, B = 0.329, A = 1 },     -- #545454 (desligado/indisponível)
    ON_COLOR = { R = 0.518, G = 0.863, B = 0.396, A = 1 },      -- #84DC65
    OFF_COLOR = { R = 0.969, G = 0.314, B = 0.314, A = 1 },     -- #F75050
    CHOICE_COLOR = { R = 0.941, G = 0.847, B = 0.349, A = 1 },
    INFO_COLOR = { R = 1.000, G = 0.796, B = 0.075, A = 1 },    -- #FFCB13 (saldo/rodapé)
    FOOTER_COLOR = { R = 0.627, G = 0.627, B = 0.627, A = 1 },  -- #A0A0A0
    ERROR_COLOR = { R = 0.969, G = 0.314, B = 0.314, A = 1 },
    SHADOW_COLOR = { R = 0, G = 0, B = 0, A = 0.50 },
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, nil)
    end
end

local TAG = "[MafiaMenu] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

-- MafiaUI é opcional: se estiver carregado no mesmo estado, fornece fonte/cores nativas.
-- Sem ele o menu continua funcionando com a fonte padrão e a paleta nativa abaixo.
local function mafiaUI()
    local m = rawget(_G, "MafiaUI")
    if type(m) == "table" and type(m.StyleText) == "function" then return m end
    return nil
end

-- Integração: o build copia MafiaUI para ui.lua ao lado deste menu. Se ninguém carregou o
-- MafiaUI no mesmo estado Lua, tenta uma vez (pcall); sem ele o menu segue com a fonte padrão.
local function ensureMafiaUI()
    if mafiaUI() then return end
    local src = debug.getinfo(1, "S").source
    local dir = type(src) == "string" and src:match("^@(.*[/\\])") or nil
    if not dir then return end
    local ok, err = pcall(dofile, dir .. "ui.lua")
    if not ok then log("MafiaUI não carregou (opcional): " .. tostring(err)) end
end

local function styleText(tb, kind)
    local m = mafiaUI()
    if m then
        -- true = a cor já vem da Border (SetContentColorAndOpacity); evita tingir duas vezes.
        local ok, applied = pcall(m.StyleText, tb, kind, true)
        if ok and applied then return end
    end
    pcall(function()
        tb:SetShadowOffset({ X = 1, Y = 1 })
        tb:SetShadowColorAndOpacity(CONFIG.SHADOW_COLOR)
    end)
end

local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function try(label, fn, ...)
    local ok, a, b = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return nil end
    return a, b
end

local function addrOf(o)
    if not valid(o) then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

-- Mundo/jogador sem varredura (o MafiaFreeRide já corrige o UEHelpers deste estado).
local function getWorld()
    local w = UEHelpers.GetWorld()
    if valid(w) then return w end
    return nil
end
local function getPC()
    local pc = UEHelpers.GetPlayerController()
    if valid(pc) then return pc end
    return nil
end

local function gamePaused()
    local gs, w = UEHelpers.GetGameplayStatics(), getWorld()
    if not (valid(gs) and w) then return false end
    local ok, paused = pcall(function() return gs:IsGamePaused(w) end)
    return ok and paused == true
end

-- Classes UMG nativas (/Script): vivem o processo inteiro, cache permanente. StaticFindObject só
-- de objetos que com certeza existem, uma vez por caminho.
_G.MAFIAMENU_classes = rawget(_G, "MAFIAMENU_classes") or {}
local CLASSES = _G.MAFIAMENU_classes
local function class(path)
    local c = CLASSES[path]
    if valid(c) then return c end
    if c == false then return nil end
    local ok, found = pcall(StaticFindObject, path)
    if ok and valid(found) then CLASSES[path] = found; return found end
    CLASSES[path] = false
    log("classe não encontrada: " .. path)
    return nil
end

---------------------------------------------------------------------------
-- Estado (preservado numa recarga por dofile; o widget anterior é desmontado abaixo)
--   S.mode = nil | "menu" | "panel"
--   menu:  S.selKey (chave da linha), S.menuTop (rolagem), S.status (erro no rodapé)
--   painel: S.panel = { def = cópia rasa do def, sel, top }
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIAMENU_S")
if type(S) ~= "table" then
    S = { mode = nil, selKey = nil, menuTop = 1, ui = {}, status = nil, panel = nil }
    _G.MAFIAMENU_S = S
end
if S.open then S.mode = "menu" end -- estado da versão anterior (só menu)
S.open = nil
S.menuTop = S.menuTop or 1
-- Pausa do menu: em S para a recarga por dofile devolver a pausa exatamente uma vez.
--   pausedByUs = fomos nós que pausamos; pauseFile = bridge/menu_paused gravado.
S.pausedByUs = S.pausedByUs == true
S.pauseFile = S.pauseFile == true

---------------------------------------------------------------------------
-- Pausa do jogo com o menu aberto
--   O keepalive do MafiaDevTools despausa com a janela fora de foco (bridge/unfocused). Estados
--   Lua não compartilham _G, então a pausa é anunciada em bridge/menu_paused: enquanto esse
--   arquivo existir, o keepalive não despausa. Escrita atômica (tmp + rename), sempre em pcall;
--   se o arquivo não puder ser gravado, a pausa vale só em memória e o menu continua funcionando.
---------------------------------------------------------------------------
--   A raiz do workspace vem de MAFIA_MODDING_ROOT; sem ela, o caminho do workspace do autor. Num PC
--   de jogador essa pasta não existe: a gravação falha no pcall e a pausa fica só em memória.
local DEV_ROOT = ((os.getenv("MAFIA_MODDING_ROOT") or "E:/MafiaTOC-Modding"):gsub("\\", "/"))
local PAUSE_FLAG = DEV_ROOT .. "/bridge/menu_paused"
local PAUSE_FLAG_TMP = PAUSE_FLAG .. ".tmp"

local function clearPauseFlag()
    local ok, err = pcall(function()
        os.remove(PAUSE_FLAG_TMP)
        os.remove(PAUSE_FLAG)
    end)
    if not ok then log("não removeu " .. PAUSE_FLAG .. ": " .. tostring(err)) end
end

local function writePauseFlag()
    local ok, err = pcall(function()
        local f = assert(io.open(PAUSE_FLAG_TMP, "w"))
        f:write("1\n")
        local closed, cerr = f:close()
        if not closed then error("close: " .. tostring(cerr)) end
        local renamed, rerr = os.rename(PAUSE_FLAG_TMP, PAUSE_FLAG)
        if not renamed then
            -- No Windows o rename não sobrescreve: tira o antigo e tenta de novo.
            os.remove(PAUSE_FLAG)
            renamed, rerr = os.rename(PAUSE_FLAG_TMP, PAUSE_FLAG)
        end
        if not renamed then error("rename: " .. tostring(rerr)) end
    end)
    if not ok then log("bridge/menu_paused não gravado (" .. tostring(err) .. "); pausa só em memória") end
    return ok
end

local function setGamePaused(value)
    local gs, w = UEHelpers.GetGameplayStatics(), getWorld()
    if not (valid(gs) and w) then return false, "sem GameplayStatics/mundo" end
    local ok, r = pcall(function() return gs:SetGamePaused(w, value) end)
    if not ok then return false, r end
    -- A UFUNCTION devolve bool; false = não mudou o estado (sem PlayerController 0, por exemplo).
    if r == false then return false, "SetGamePaused devolveu false" end
    return true
end

-- Abrir: só pausa se o jogo não estava pausado (cinemática/menu do jogo: preserva o estado).
-- O arquivo é gravado antes da pausa; o keepalive consulta a cada 1 s e pode rodar no meio.
local function pauseAcquire()
    if not CONFIG.PAUSE_WHILE_OPEN or S.pausedByUs then return end
    if gamePaused() then return end
    S.pauseFile = writePauseFlag()
    local ok, err = setGamePaused(true)
    if not ok then
        log("ERRO em SetGamePaused(true): " .. tostring(err))
        if S.pauseFile then clearPauseFlag() end
        S.pauseFile = false
        return
    end
    S.pausedByUs = true
    log("pausa adquirida")
end

-- Fechar/recarregar: só despausa o que nós pausamos, e remove o arquivo por último (para o
-- keepalive nunca ficar travado). Com o mundo trocado IsGamePaused já é falso: só limpa.
local function pauseRelease()
    if not S.pausedByUs then return end
    S.pausedByUs = false
    local hadFile = S.pauseFile
    S.pauseFile = false
    if gamePaused() then
        local ok, err = setGamePaused(false)
        if not ok then log("ERRO em SetGamePaused(false): " .. tostring(err)) end
    end
    if hadFile then clearPauseFlag() end
    log("pausa liberada")
end

local function bus()
    local b = rawget(_G, "MFR")
    if type(b) == "table" and type(b.getModules) == "function" then return b end
    return nil
end

---------------------------------------------------------------------------
-- Modelo do menu F12: uma linha por módulo e uma por opção
---------------------------------------------------------------------------
local function buildRows()
    local rows = {}
    local b = bus()
    if not b then return rows end
    for _, def in ipairs(b.getModules()) do
        rows[#rows + 1] = { kind = "module", def = def, key = def.id }
        for _, opt in ipairs(def.options or {}) do
            if type(opt) == "table" and type(opt.id) == "string" and type(opt.get) == "function"
                and type(opt.set) == "function" then
                rows[#rows + 1] = { kind = "option", def = def, opt = opt, key = def.id .. "/" .. opt.id }
            end
        end
    end
    return rows
end

local function moduleOn(def)
    local ok, v = pcall(def.isEnabled)
    return ok and v == true
end

local function optionValue(opt)
    local ok, v = pcall(opt.get)
    if ok then return v end
    return nil
end

local function choiceIndex(opt, v)
    for i, x in ipairs(opt.values or {}) do if x == v then return i end end
    return 1
end

-- Texto e cores de uma linha do menu
local function present(row)
    if row.kind == "module" then
        local on = moduleOn(row.def)
        return row.def.name, on and CONFIG.ON_TEXT or CONFIG.OFF_TEXT, CONFIG.MODULE_COLOR,
            on and CONFIG.ON_COLOR or CONFIG.OFF_COLOR
    end
    local opt = row.opt
    local base = moduleOn(row.def) and CONFIG.OPTION_COLOR or CONFIG.DIM_COLOR
    local label = CONFIG.OPTION_INDENT .. (opt.name or opt.id)
    local v = optionValue(opt)
    if opt.kind == "choice" then
        local text = (type(opt.labels) == "table" and opt.labels[v]) or tostring(v)
        return label, "<  " .. text .. "  >", base, CONFIG.CHOICE_COLOR
    end
    return label, v == true and CONFIG.YES_TEXT or CONFIG.NO_TEXT, base,
        v == true and CONFIG.ON_COLOR or CONFIG.OFF_COLOR
end

---------------------------------------------------------------------------
-- Vista genérica: { title, hint, subtitle?, info?, infoColor?, help, items, sel, top }
--   item = { label, value, labelColor, valueColor, gap? }
---------------------------------------------------------------------------
local function clampWindow(n, sel, top, visible)
    if n == 0 then return 1, 1 end
    if sel < 1 then sel = 1 elseif sel > n then sel = n end
    if top > sel then top = sel end
    if sel > top + visible - 1 then top = sel - visible + 1 end
    if top > n - visible + 1 then top = n - visible + 1 end
    if top < 1 then top = 1 end
    return sel, top
end

local function menuView()
    local rows = buildRows()
    S.rowsModel = rows
    local sel = 1
    for i, r in ipairs(rows) do if r.key == S.selKey then sel = i end end
    local visible = math.min(#rows, CONFIG.MAX_VISIBLE_ROWS)
    local top
    sel, top = clampWindow(#rows, sel, S.menuTop or 1, visible)
    S.selKey = rows[sel] and rows[sel].key or nil
    S.menuTop = top
    local items = {}
    for i, row in ipairs(rows) do
        local label, value, lc, vc = present(row)
        items[i] = { label = label, value = value, labelColor = lc, valueColor = vc,
            gap = row.kind == "module" and i > 1 }
    end
    return {
        title = CONFIG.TITLE, hint = CONFIG.HINT,
        info = S.status, infoColor = CONFIG.ERROR_COLOR,
        help = #rows == 0 and T("Nenhum módulo registrado.", "No modules registered.") or CONFIG.FOOTER,
        items = items, sel = sel, top = top, visible = visible,
    }
end

local function panelView()
    local p = S.panel
    local d = p.def
    local rows = d.rows
    local visible = math.min(#rows, CONFIG.MAX_VISIBLE_ROWS)
    p.sel, p.top = clampWindow(#rows, p.sel or 1, p.top or 1, visible)
    local items = {}
    for i, r in ipairs(rows) do
        local on = r.enabled ~= false
        items[i] = {
            label = tostring(r.label or ""), value = r.right ~= nil and tostring(r.right) or "",
            labelColor = on and CONFIG.MODULE_COLOR or CONFIG.DIM_COLOR,
            valueColor = on and CONFIG.CHOICE_COLOR or CONFIG.DIM_COLOR,
        }
    end
    local hint = ""
    if #rows > visible then hint = string.format(T("%d-%d de %d", "%d-%d of %d"), p.top, p.top + visible - 1, #rows) end
    local info = S.status or (type(d.footer) == "string" and d.footer ~= "" and d.footer or nil)
    return {
        title = tostring(d.title or d.id or ""), hint = hint,
        subtitle = type(d.subtitle) == "string" and d.subtitle ~= "" and d.subtitle or nil,
        info = info, infoColor = S.status and CONFIG.ERROR_COLOR or CONFIG.INFO_COLOR,
        help = #rows == 0 and T("(vazio)    Esc/F12: fechar", "(empty)    Esc/F12: close") or CONFIG.PANEL_FOOTER,
        items = items, sel = p.sel, top = p.top, visible = visible,
    }
end

---------------------------------------------------------------------------
-- Widget
---------------------------------------------------------------------------
local function destroyUi()
    local ui = S.ui
    if valid(ui.widget) then pcall(function() ui.widget:RemoveFromParent() end) end
    S.ui = {}
end

local function construct(cls, outer, what)
    local o = StaticConstructObject(cls, outer, 0)
    if not valid(o) then error(what .. " não construído") end
    return o
end

-- (styleText fica no topo, com o MafiaUI opcional.)

-- Estrutura: quantas linhas visíveis, onde há espaço extra (só sem rolagem) e se há subtítulo.
local function layoutOf(view)
    local gaps = {}
    local scrolling = #view.items > view.visible
    for slot = 1, view.visible do
        local it = view.items[view.top + slot - 1]
        gaps[slot] = (not scrolling and it and it.gap) and true or false
    end
    local parts = { tostring(view.visible), view.subtitle and "s" or "-" }
    for slot = 1, view.visible do parts[#parts + 1] = gaps[slot] and "g" or "." end
    return { slots = view.visible, gaps = gaps, subtitle = view.subtitle ~= nil, sig = table.concat(parts) }
end

local function buildUi(layout)
    local world = getWorld()
    if not world then error("sem mundo") end
    local gi = UEHelpers.GetGameplayStatics():GetGameInstance(world)
    if not valid(gi) then error("sem GameInstance") end
    local C = {
        uw = class("/Script/UMG.UserWidget"), wt = class("/Script/UMG.WidgetTree"),
        canvas = class("/Script/UMG.CanvasPanel"), border = class("/Script/UMG.Border"),
        vbox = class("/Script/UMG.VerticalBox"), hbox = class("/Script/UMG.HorizontalBox"),
        text = class("/Script/UMG.TextBlock"),
        size = class("/Script/UMG.SizeBox"),
    }
    for k, v in pairs(C) do if not v then error("classe UMG ausente: " .. k) end end

    local w = construct(C.uw, gi, "UserWidget")
    local tree = construct(C.wt, w, "WidgetTree")
    w.WidgetTree = tree
    local canvas = construct(C.canvas, tree, "CanvasPanel")
    tree.RootWidget = canvas

    local panel = construct(C.border, tree, "Border")
    local pslot = canvas:AddChildToCanvas(panel)
    if valid(pslot) then
        pslot:SetAnchors({ Minimum = { X = 0, Y = 0.5 }, Maximum = { X = 0, Y = 0.5 } })
        pslot:SetAlignment({ X = 0, Y = 0.5 })
        pslot:SetAutoSize(true)
        pslot:SetPosition(CONFIG.POSITION)
    end
    panel:SetBrushColor(CONFIG.PANEL_BG)
    panel:SetPadding({ Left = 22, Top = 16, Right = 22, Bottom = 16 })
    panel:SetRenderTransformPivot({ X = 0, Y = 0.5 })
    panel:SetRenderScale({ X = CONFIG.SCALE, Y = CONFIG.SCALE })

    local vbox = construct(C.vbox, tree, "VerticalBox")
    panel:SetContent(vbox)

    -- TextBlock dentro de um Border transparente (a cor vem do Border)
    local function coloredText(width, color, kind)
        local tb = construct(C.text, tree, "TextBlock")
        if width then tb:SetMinDesiredWidth(width) end
        styleText(tb, kind)
        local box = construct(C.border, tree, "Border")
        box:SetBrushColor(CONFIG.NO_BG)
        box:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        box:SetContentColorAndOpacity(color)
        box:SetContent(tb)
        return tb, box
    end

    -- Cabeçalho: título + dica à direita; subtítulo opcional
    local head = construct(C.hbox, tree, "HorizontalBox")
    local title, titleBox = coloredText(CONFIG.LABEL_WIDTH, CONFIG.TITLE_COLOR, "title")
    local hint, hintBox = coloredText(CONFIG.VALUE_WIDTH, CONFIG.FOOTER_COLOR, "hint")
    head:AddChildToHorizontalBox(titleBox)
    head:AddChildToHorizontalBox(hintBox)
    local hs = vbox:AddChildToVerticalBox(head)
    if valid(hs) then hs:SetPadding({ Left = 8, Top = 0, Right = 8, Bottom = layout.subtitle and 2 or 10 }) end
    local subtitle
    if layout.subtitle then
        local subBox
        subtitle, subBox = coloredText(nil, CONFIG.SUBTITLE_COLOR, "body")
        local ss = vbox:AddChildToVerticalBox(subBox)
        if valid(ss) then ss:SetPadding({ Left = 8, Top = 0, Right = 8, Bottom = 10 }) end
    end

    -- Divisor de 1px do cabeçalho (nativo: Brand_White_25).
    do
        local line = construct(C.border, tree, "Border")
        line:SetBrushColor(CONFIG.LINE_COLOR)
        local lineSize = construct(C.size, tree, "SizeBox")
        lineSize:SetHeightOverride(1)
        lineSize:SetContent(line)
        local ls = vbox:AddChildToVerticalBox(lineSize)
        if valid(ls) then ls:SetPadding({ Left = 8, Top = 0, Right = 8, Bottom = 10 }) end
    end

    local uiRows = {}
    for i = 1, layout.slots do
        local rowBox = construct(C.border, tree, "Border")
        rowBox:SetBrushColor(CONFIG.NO_BG)
        rowBox:SetPadding({ Left = 8, Top = 3, Right = 8, Bottom = 3 })
        local h = construct(C.hbox, tree, "HorizontalBox")
        rowBox:SetContent(h)
        local label = construct(C.text, tree, "TextBlock")
        label:SetMinDesiredWidth(CONFIG.LABEL_WIDTH)
        styleText(label, "body")
        local value, valueBox = coloredText(CONFIG.VALUE_WIDTH, CONFIG.MODULE_COLOR, "value")
        h:AddChildToHorizontalBox(label)
        h:AddChildToHorizontalBox(valueBox)
        local rs = vbox:AddChildToVerticalBox(rowBox)
        if valid(rs) and layout.gaps[i] then rs:SetPadding({ Left = 0, Top = 8, Right = 0, Bottom = 0 }) end
        uiRows[i] = { box = rowBox, label = label, valueBox = valueBox, value = value, cache = {} }
    end

    local info, infoBox = coloredText(nil, CONFIG.INFO_COLOR, "value")
    local is = vbox:AddChildToVerticalBox(infoBox)
    if valid(is) then is:SetPadding({ Left = 8, Top = 12, Right = 8, Bottom = 0 }) end
    infoBox:SetVisibility(1) -- Collapsed até ter texto
    local footer, footerBox = coloredText(nil, CONFIG.FOOTER_COLOR, "hint")
    local fs = vbox:AddChildToVerticalBox(footerBox)
    if valid(fs) then fs:SetPadding({ Left = 8, Top = 6, Right = 8, Bottom = 0 }) end

    w:AddToViewport(CONFIG.Z_ORDER)
    w:SetVisibility(1) -- Collapsed até abrir
    S.ui = {
        widget = w, rows = uiRows, sig = layout.sig, worldAddr = addrOf(world), shown = false,
        title = title, hint = hint, subtitle = subtitle, info = info, infoBox = infoBox,
        footer = footer, cache = {},
    }
end

local function same(a, b)
    return a and b and a.R == b.R and a.G == b.G and a.B == b.B and a.A == b.A
end

local function setColor(cache, key, widget, fn, color)
    if same(cache[key], color) then return end
    cache[key] = color
    pcall(function() widget[fn](widget, color) end)
end

local function setText(cache, key, tb, s)
    if cache[key] == s or not valid(tb) then return end
    cache[key] = s
    pcall(function() tb:SetText(FText(s)) end)
end

local function setVisible(cache, key, widget, on)
    if cache[key] == on then return end
    cache[key] = on
    pcall(function() widget:SetVisibility(on and 3 or 1) end)
end

local function uiAlive()
    local ui = S.ui
    if not valid(ui.widget) then return false end
    local w = getWorld()
    return w ~= nil and addrOf(w) == ui.worldAddr
end

-- Desenha a vista atual (menu ou painel); remonta o widget se a estrutura mudou.
local function render()
    if not S.mode then return false end
    local view = S.mode == "panel" and panelView() or menuView()
    local layout = layoutOf(view)
    -- widget inválido ou de outro mundo (o viewport anterior já foi desmontado): só esquece
    if not uiAlive() then S.ui = {} end
    if not S.ui.widget or S.ui.sig ~= layout.sig then
        local wasShown = S.ui.shown
        destroyUi()
        local ok, err = pcall(buildUi, layout)
        if not ok then
            log("menu indisponível: " .. tostring(err))
            destroyUi()
            return false
        end
        -- remontado com algo já na tela (linhas/subtítulo mudaram): mostra o novo
        if wasShown then
            pcall(function() S.ui.widget:SetVisibility(3) end)
            S.ui.shown = true
        end
    end
    local ui = S.ui
    local c = ui.cache
    setText(c, "title", ui.title, view.title)
    setText(c, "hint", ui.hint, view.hint or "")
    if ui.subtitle then setText(c, "subtitle", ui.subtitle, view.subtitle or "") end
    for slot, u in ipairs(ui.rows) do
        local idx = view.top + slot - 1
        local it = view.items[idx]
        if it then
            local selected = idx == view.sel
            setText(u.cache, "label", u.label, it.label)
            setText(u.cache, "value", u.value, it.value)
            setColor(u.cache, "fg", u.box, "SetContentColorAndOpacity",
                selected and CONFIG.SEL_TEXT_COLOR or it.labelColor)
            setColor(u.cache, "vfg", u.valueBox, "SetContentColorAndOpacity",
                selected and CONFIG.SEL_TEXT_COLOR or it.valueColor)
            setColor(u.cache, "bg", u.box, "SetBrushColor", selected and CONFIG.SEL_BG or CONFIG.NO_BG)
        end
    end
    setVisible(c, "info", ui.infoBox, view.info ~= nil)
    if view.info then
        setText(c, "infoText", ui.info, view.info)
        setColor(c, "infoColor", ui.infoBox, "SetContentColorAndOpacity", view.infoColor or CONFIG.INFO_COLOR)
    end
    setText(c, "footer", ui.footer, view.help)
    S.lastView = view
    return true
end

---------------------------------------------------------------------------
-- Abrir / fechar
---------------------------------------------------------------------------
local function blockMove(on)
    if not CONFIG.BLOCK_MOVE_WHILE_OPEN then return end
    if on then
        if S.blockedPc then return end
        local pc = getPC()
        if not pc then return end
        local ok, err = pcall(function() pc:SetIgnoreMoveInput(true) end)
        if ok then S.blockedPc = addrOf(pc) else log("ERRO em SetIgnoreMoveInput: " .. tostring(err)) end
    else
        local addr = S.blockedPc
        S.blockedPc = nil
        if not addr then return end
        local pc = getPC()
        -- outro controlador (troca de mundo): o contador era do antigo, nada a desfazer
        if pc and addrOf(pc) == addr then
            try("SetIgnoreMoveInput", function() pc:SetIgnoreMoveInput(false) end)
        end
    end
end

local function show(on)
    local ui = S.ui
    if not valid(ui.widget) then return end
    if ui.shown == on then return end
    ui.shown = on
    pcall(function() ui.widget:SetVisibility(on and 3 or 1) end) -- HitTestInvisible / Collapsed
end

-- Esconde e solta o movimento. Com o mundo trocado não toca em nada do mundo antigo.
local function hideAll()
    S.mode = nil
    S.status = nil
    if uiAlive() then show(false) else S.ui = {}; S.blockedPc = nil end
    blockMove(false)
end

-- keepPause: transição menu <-> painel mantém a pausa (sem despausar/repausar no meio).
local function closeMenu(reason, keepPause)
    if S.mode ~= "menu" then return end
    hideAll()
    if not keepPause then pauseRelease() end
    log("fechado" .. (reason and (" (" .. reason .. ")") or ""))
end

local function closePanel(reason, keepPause)
    if S.mode ~= "panel" then return false end
    local p = S.panel
    S.panel = nil
    hideAll()
    if not keepPause then pauseRelease() end
    log("painel " .. tostring(p and p.def.id) .. " fechado" .. (reason and (" (" .. reason .. ")") or ""))
    if p and type(p.def.onClose) == "function" then
        local ok, err = pcall(p.def.onClose)
        if not ok then log("ERRO no onClose do painel " .. tostring(p.def.id) .. ": " .. tostring(err)) end
    end
    return true
end

local function closeAny(reason)
    if S.mode == "panel" then closePanel(reason)
    elseif S.mode == "menu" then closeMenu(reason)
    elseif S.pausedByUs then pauseRelease() end -- pausa órfã (estado inconsistente): devolve
end

-- Outro modal aberto: não abre o F12 por cima. rawget na hora do uso, sem dependência dura
-- (o MafiaBodyshop/MafiaUI podem não estar carregados neste estado Lua).
local function bodyshopOpen()
    local b = rawget(_G, "MafiaBodyshop")
    if type(b) ~= "table" or type(b.IsOpen) ~= "function" then return false end
    local ok, v = pcall(b.IsOpen)
    return ok and v == true
end

local function uiConfirmOpen()
    local m = rawget(_G, "MafiaUI")
    if type(m) ~= "table" or type(m.IsConfirmOpen) ~= "function" then return false end
    local ok, v = pcall(m.IsConfirmOpen)
    return ok and v == true
end

local function canOpen()
    if not getPC() then return false, "sem jogador" end
    -- A pausa do próprio menu não impede abrir painel por cima (transição menu -> painel).
    if CONFIG.CLOSE_WHEN_PAUSED and gamePaused() and not S.pausedByUs then
        return false, "jogo pausado"
    end
    if bodyshopOpen() then return false, "bodyshop aberto" end
    if uiConfirmOpen() then return false, "confirmação aberta" end
    return true
end

local function openMenu()
    if S.mode == "menu" then return end
    if S.mode == "panel" then return end -- F12 com painel aberto fecha o painel (onKey)
    if not bus() then log("sem _G.MFR: o menu só funciona dentro do MafiaFreeRide"); return end
    local ok, why = canOpen()
    if not ok then log("menu não abriu: " .. tostring(why)); return end
    S.status = nil
    S.mode = "menu"
    if not render() then S.mode = nil; return end
    show(true)
    blockMove(true)
    pauseAcquire()
    log("aberto")
end

local PANEL_FIELDS = { "id", "title", "subtitle", "footer", "rows", "onSelect", "onClose" }

local function checkRows(rows)
    if type(rows) ~= "table" then error("rows precisa ser uma tabela") end
    for i, r in ipairs(rows) do
        if type(r) ~= "table" then error("rows[" .. i .. "] precisa ser uma tabela") end
    end
end

local function openPanel(def)
    if type(def) ~= "table" then error("OpenPanel: def precisa ser uma tabela") end
    checkRows(def.rows)
    local ok, why = canOpen()
    if not ok then log("painel " .. tostring(def.id) .. " não abriu: " .. why); return false, why end
    if S.mode == "menu" then closeMenu("painel " .. tostring(def.id), true) end
    if S.mode == "panel" then closePanel("substituído por " .. tostring(def.id), true) end
    local copy = {}
    for _, k in ipairs(PANEL_FIELDS) do copy[k] = def[k] end
    S.panel = { def = copy, sel = 1, top = 1 }
    S.status = nil
    S.mode = "panel"
    if not render() then
        S.panel = nil
        S.mode = nil
        pauseRelease() -- a pausa pode ter vindo do menu que acabou de ser fechado
        return false, "widget indisponível"
    end
    show(true)
    blockMove(true)
    pauseAcquire()
    log("painel " .. tostring(copy.id) .. " aberto (" .. #copy.rows .. " linhas)")
    return true
end

-- Atualiza o painel aberto (campos presentes em def; false apaga subtitle/footer). def.id, se
-- dado, precisa bater com o painel aberto. A seleção fica no mesmo índice (limitado às linhas).
local function updatePanel(def)
    if S.mode ~= "panel" or not S.panel then return false end
    if type(def) ~= "table" then error("UpdatePanel: def precisa ser uma tabela") end
    local cur = S.panel.def
    if def.id ~= nil and def.id ~= cur.id then return false end
    if def.rows ~= nil then checkRows(def.rows) end
    for _, k in ipairs(PANEL_FIELDS) do
        if k ~= "id" and def[k] ~= nil then
            if def[k] == false then cur[k] = nil else cur[k] = def[k] end
        end
    end
    render()
    return true
end

---------------------------------------------------------------------------
-- Ações
---------------------------------------------------------------------------
local function change(row, dir)
    local b = bus()
    if not b then return end
    local ok, saved
    if row.kind == "module" then
        ok, saved = b.setModuleEnabled(row.def.id, not moduleOn(row.def))
    else
        local opt = row.opt
        local v = optionValue(opt)
        local nv
        if opt.kind == "choice" then
            local vals = opt.values or {}
            if #vals == 0 then return end
            local i = choiceIndex(opt, v) + (dir < 0 and -1 or 1)
            if i < 1 then i = #vals elseif i > #vals then i = 1 end
            nv = vals[i]
        else
            nv = not (v == true)
        end
        ok, saved = b.setModuleOption(row.def.id, opt.id, nv)
    end
    if not ok then
        -- Detalhe técnico vai para o log; na tela só a mensagem curta de jogo.
        log("ERRO ao aplicar " .. tostring(row.key) .. ": " .. tostring(saved))
        S.status = T("Não foi possível aplicar.", "Couldn't apply.")
    elseif saved == false then
        log("config.ini não gravado para " .. tostring(row.key) .. " (aplicado em memória)")
        S.status = T("Aplicado.", "Applied.")
    else
        S.status = nil
    end
end

local function menuKey(name)
    local rows = S.rowsModel or buildRows()
    if #rows == 0 then return end
    local i = 1
    for k, r in ipairs(rows) do if r.key == S.selKey then i = k end end
    if name == "up" then
        i = i - 1; if i < 1 then i = #rows end
        S.selKey = rows[i].key
    elseif name == "down" then
        i = i + 1; if i > #rows then i = 1 end
        S.selKey = rows[i].key
    elseif name == "enter" or name == "right" then
        change(rows[i], 1)
    elseif name == "left" then
        change(rows[i], -1)
    end
    render()
end

local function panelKey(name)
    local p = S.panel
    local rows = p.def.rows
    local n = #rows
    if n == 0 then return end
    local page = math.max(1, math.min(n, CONFIG.MAX_VISIBLE_ROWS) - 1)
    if name == "up" then
        p.sel = p.sel - 1; if p.sel < 1 then p.sel = n end
    elseif name == "down" then
        p.sel = p.sel + 1; if p.sel > n then p.sel = 1 end
    elseif name == "left" then
        p.sel = math.max(1, p.sel - page)
    elseif name == "right" then
        p.sel = math.min(n, p.sel + page)
    elseif name == "enter" then
        local row = rows[p.sel]
        if row and row.enabled ~= false and type(p.def.onSelect) == "function" then
            S.status = nil
            local ok, err = pcall(p.def.onSelect, row, p.sel)
            if not ok then
                log("ERRO no onSelect do painel " .. tostring(p.def.id) .. ": " .. tostring(err))
                if S.panel == p then S.status = T("Não foi possível completar.", "Couldn't complete.") end
            end
        end
        -- o callback pode ter fechado, trocado ou atualizado o painel
        if S.panel ~= p or S.mode ~= "panel" then return end
    end
    render()
end

local function onKey(name)
    if name == "f12" then
        if S.mode == "panel" then closePanel("F12")
        elseif S.mode == "menu" then closeMenu("F12")
        else openMenu() end
        return
    end
    if not S.mode then return end
    if name == "esc" then
        if CONFIG.CLOSE_ON_ESCAPE then
            closeAny("Esc")
            -- O mesmo Esc chega ao jogo e abriria o pause nativo; o MafiaUI fecha (guarda curto).
            local ui = rawget(_G, "MafiaUI")
            if type(ui) == "table" and type(ui.GuardPauseAfterEsc) == "function" then
                pcall(ui.GuardPauseAfterEsc, "menu")
            end
        end
        return
    end
    if not uiAlive() then closeAny("mundo trocou"); return end
    if S.mode == "panel" then panelKey(name) else menuKey(name) end
end

-- Vigia: fecha com o jogo pausado, sem jogador ou depois de troca de mundo. A pausa do próprio
-- menu não conta como "jogo pausado"; se ela sumir por fora, reaplica (com o arquivo presente o
-- keepalive já não despausa, então não há briga) ou solta a posse quando não há arquivo.
local function watch()
    if not S.mode then return end
    if not uiAlive() then closeAny("mundo trocou"); return end
    if not getPC() then closeAny("sem jogador"); return end
    if S.pausedByUs then
        if not gamePaused() then
            if S.pauseFile then
                local ok, err = setGamePaused(true)
                if ok then
                    log("pausa reaplicada (tinha sido removida por fora)")
                else
                    if S.pauseFile then clearPauseFlag() end
                    S.pausedByUs, S.pauseFile = false, false
                    log("não reaplicou a pausa (" .. tostring(err) .. "); liberando")
                end
            else
                S.pausedByUs = false
                log("pausa perdida por fora; sem bridge/menu_paused, não reaplica")
            end
        end
        return
    end
    if CONFIG.CLOSE_WHEN_PAUSED and gamePaused() then closeAny("jogo pausado") end
end

---------------------------------------------------------------------------
-- Recarga, teclas, loop, API
---------------------------------------------------------------------------
-- Recarga por dofile: fecha o que estiver aberto (painel chama onClose) e desmonta o widget do
-- código anterior (a estrutura pode ter mudado).
do
    if S.mode == "panel" and S.panel then
        try("recarga", closePanel, "recarga do menu")
    elseif S.mode then
        try("recarga", closeMenu, "recarga do menu")
    end
    S.mode, S.panel = nil, nil
    if uiAlive() then destroyUi() else S.ui = {} end
    S.status = nil
end
-- A pausa não sobrevive a um estado Lua recarregado, mas pausedByUs/pauseFile sobrevivem em S.
-- O bloco acima devolve a pausa ao fechar o que estava aberto; isto cobre um estado sem modo
-- (pausa órfã) e remove arquivo deixado por um processo anterior.
if S.pausedByUs then try("recarga-pausa", pauseRelease) else clearPauseFlag() end

_G.MAFIAMENU_DISPATCH = { key = function(name) try("tecla " .. name, onKey, name) end }

if not rawget(_G, "MAFIAMENU_keysRegistered") then
    _G.MAFIAMENU_keysRegistered = true
    local function bind(key, name)
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIAMENU_DISPATCH")
                if type(d) == "table" and type(d.key) == "function" then d.key(name) end
            end)
        end)
    end
    bind(CONFIG.OPEN_KEY, "f12")
    for name, key in pairs(CONFIG.KEYS) do bind(key, name) end
end

if rawget(_G, "MAFIAMENU_loop") then pcall(CancelDelayedAction, _G.MAFIAMENU_loop) end
do
    local gen = {}
    _G.MAFIAMENU_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.WATCH_MS, function()
        if _G.MAFIAMENU_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        try("vigia", watch)
        return false
    end)
    _G.MAFIAMENU_loop = handle
end

local function apiCall(label, fn, ...)
    local ok, a, b = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return false, tostring(a) end
    return a, b
end

_G.MafiaMenu = {
    State = S,
    Config = CONFIG,
    -- true com o menu F12 OU um painel aberto: nos dois casos o movimento do jogador está travado
    -- (IsMoveInputIgnored = true). Módulos que tratam isso como cinemática devem consultar isto.
    IsOpen = function() return S.mode ~= nil end,
    IsMenuOpen = function() return S.mode == "menu" end,
    IsPanelOpen = function() return S.mode == "panel" end,
    Open = function() try("Open", openMenu) end,
    Close = function() try("Close", closeAny, "API") end,
    -- Painel genérico (ver cabeçalho). Retornam true/false (+ motivo).
    OpenPanel = function(def) return apiCall("OpenPanel", openPanel, def) end,
    UpdatePanel = function(def) return apiCall("UpdatePanel", updatePanel, def) end,
    ClosePanel = function() return apiCall("ClosePanel", closePanel, "API") end,
    CurrentPanelId = function() return S.mode == "panel" and S.panel and S.panel.def.id or nil end,
    Key = function(name) try("Key", onKey, name) end,
    -- Chamado pelo MFR.registerModule: com o menu aberto, redesenha (estrutura nova é remontada).
    Refresh = function() if S.mode == "menu" then try("Refresh", render) end end,
    -- Texto das linhas da vista atual (ou do menu, se nada aberto); "> " marca a seleção.
    Rows = function()
        local view
        if S.mode == "panel" and S.panel then view = panelView()
        else
            local saved = S.mode
            S.mode = "menu"
            view = menuView()
            S.mode = saved
        end
        local out = {}
        for i, it in ipairs(view.items) do
            out[i] = (i == view.sel and "> " or "  ") .. it.label .. " = " .. it.value
        end
        return table.concat(out, "\n")
    end,
}

try("ensureMafiaUI", ensureMafiaUI)

log("carregado. F12 abre/fecha o menu de mods; painéis via _G.MafiaMenu.OpenPanel; estilo nativo via _G.MafiaUI quando presente")
