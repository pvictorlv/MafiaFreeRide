-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaUI/Scripts/main.lua. Não editar.
-- MafiaUI: fonte, cores, painéis, prompt, toast e confirmação no estilo do jogo.
--
-- Substitui o "visual de debug" dos mods pelos tokens reais da UI nativa (Noesis/XAML),
-- extraídos dos assets do jogo (notes/ui-native-impl.md):
--   Brand_Yellow #F0D859   Brand_Gold #FFCB13   Brand_White #E8E8E8   Brand_GreyLight #BABABA
--   Brand_GreyMedium #A0A0A0   Brand_Grey #545454   Brand_Black #262626   Brand_Red #F75050
--   Brand_Green #84DC65   Brand_Orange #FD8C5B
--   fontes: Clarika Pro Grotesque (corpo, 20/23/25) e Accia Moderato ExtBd / Grand Cru (título, 28)
--   confirmação nativa: painel 800px, borda 2px Brand_Grey, fundo preto, título 28 amarelo,
--   corpo 20 centralizado, botões H13 310x62 com borda 2px.
--
-- API (_G.MafiaUI):
--   StyleText(textBlock, kind?)   -> aplica fonte/tamanho/cor/sombra nativos. kinds:
--       "title" 28 amarelo, "header" 25 branco, "item" 23 branco, "body" 20 branco,
--       "option" 20 cinza claro, "hint" 18 cinza médio, "value" 20 amarelo,
--       "button" 20 cinza claro, "hud" 22 branco, "loot" 22 branco.
--   StylePanel(borderOuImage, kind?) -> cor de fundo nativa. kinds: "panel", "panelSolid",
--       "scrim", "selected", "button", "line", "danger", "toast" (transparente) ou uma tabela
--       {R,G,B,A}. Não monta FSlateBrush: só usa SetBrushColor/SetColorAndOpacity.
--   Prompt(text, key?, owner?)    -> prompt de interação nativo (tecla + texto MAIÚSCULO),
--                                    discreto, sem caixa; Prompt(nil, nil, owner) esconde a linha
--                                    do dono. Donos diferentes empilham (até 3 linhas).
--   Toast(text, seconds?, kind?)  -> aviso à direita, 22px, sombra, sem painel. kinds:
--                                    "loot"/"info" (branco), "money" (amarelo), "success" (verde),
--                                    "warn" (vermelho).
--   Confirm(title, body, onYes, onNo) -> diálogo compacto no estilo do nativo (título amarelo,
--                                    divisor fino, SIM/NÃO com borda; setas + Enter, Esc = não).
--                                    Retorna true se abriu. Substitui o painel grande do desmanche.
--   NativeAlert(level, status, text) -> banner nativo TRANSITÓRIO (TrespassHUDWindow) para eventos
--                                    de procurado (fade em ~4,5 s). false = mantenha o HUD UMG
--                                    persistente do chamador; o banner é alerta, não medidor.
--   NativePrompt(action, key, context) -> keycap nativo (InteractionPromptsWindow). O painel nativo
--                                    não tem label de texto (tecla + ícone); NativePrompt(nil)
--                                    esconde. false = o chamador usa Prompt (UMG).
--   NativeLoot(text, lootType?)   -> linha de saque nativa (LootingTextWindow), saída animada
--                                    após ~3 s; falha cai no Toast.
--   NativeRelease(kind?)          -> remove do viewport o(s) widget(s) nativos.
--   MissionHUD.SetEnabled(v) / Refresh() / Status()
--                                 -> status dos mods (gangue/policia) no HUD de missão NATIVO,
--                                    pelo presenter vivo UObjectiveTextPresenter (BaseViewModel);
--                                    NÃO usa o caminho UNoesisInstance de CONFIG.NativeUI.
--                                    Ligado por CONFIG.MissionHUD (F12), ligado por padrão com subs; F12 desliga.
--   UI nativa é experimental (CONFIG.NativeUI, F12): XAML -> UNoesisInstance, um widget por tipo,
--   fixado no RootSet; qualquer falha retorna false e o chamador segue com o UMG.
--   CarSelector.Open(spec) / Update(patch) / Close(reason) / IsOpen() / Key(name) / SetSubject(loc)
--                                 -> tela cheia no estilo da garagem nativa (lista, abas A/D, ficha,
--                                    barras, rodapé de teclas, câmera própria; notes/ui-native-impl.md)
--   Color(kind), Colors, Config, State, Key(name), IsConfirmOpen(), CloseConfirm(reason)
--
-- Regras seguidas: nenhum FSlateFontInfo/FSlateColor/FSlateBrush montado à mão. A fonte é
-- aplicada copiando o struct atual do TextBlock e trocando só FontObject/Size; a cor idem,
-- copiando ColorAndOpacity. Se o struct do engine não for legível, o texto continua com a fonte
-- padrão (nada quebra). Nada de LoadAsset em loop: cada fonte é carregada uma vez e fixada
-- num UObjectLibrary no RootSet (asset /Game não pode ficar solto no cache); se falhar, tenta de
-- novo no máximo a cada 20 s. Tudo validado com valid()/usable(); sem FindAllOf/GetAllActors.
--
-- Recarga: desmonta widgets do estado anterior, cancela o loop da confirmação e libera o
-- movimento; as teclas são registradas uma vez por estado Lua (_G.MAFIAUI_keysRegistered).
-- O menu F12 ganha um item opcional "Interface (estilo do jogo)" com "Fonte do jogo" e
-- "Avisos na tela" (config.ini, seção ui). Só registra se _G.MFR existir.
--
-- Teste pela ponte: _G.MafiaUI.Key("left"/"right"/"enter"/"esc"), .Toast("+120 Dinari", 3),
-- .Prompt("Falar com Pasquale"), .Confirm("Vender carro?", "...", fn, fn), .StyleText(tb,"title").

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
    Z_PROMPT = 70,
    Z_TOAST = 69,
    Z_CONFIRM = 80,

    -- Fontes nativas do jogo (assets UFont/FontFace). Carregadas uma vez, sob demanda.
    -- Chave ÚNICA de fonte: lida do config.ini ([ui] font) no load e gravada pelo F12.
    -- false = fonte padrão do TextBlock.
    UseNativeFont = true,
    FONT_PATHS = {
        body = "/Game/Nero/NeroUI/Fonts/Clarika/Clarika.Clarika",
        -- Grand Cru S = fonte de título do jogo (notes/ui-native-impl.md); fonte composta como a
        -- Clarika. Se for só uma face, fontObject cai para a Clarika (título nunca fica vazio).
        title = "/Game/Nero/NeroUI/Fonts/GrandCru/GrandCru.GrandCru",
    },

    -- Tamanhos nativos (FontsResources.xaml): T1=28, T2=25, T3=23, Body=20, ButtonPrompt=20.
    TEXT = {
        title = { size = 28, font = "title", face = true, color = "yellow" },
        header = { size = 25, font = "body", color = "white" },
        item = { size = 23, font = "body", color = "white" },
        body = { size = 20, font = "body", color = "white" },
        option = { size = 20, font = "body", color = "greyLight" },
        hint = { size = 18, font = "body", color = "greyMedium" },
        value = { size = 20, font = "body", color = "yellow" },
        button = { size = 20, font = "body", color = "greyLight" },
        hud = { size = 22, font = "body", color = "white" },
        loot = { size = 22, font = "body", color = "white" },
        -- CarSelector (tela da garagem nativa, medida em ui-ref-native-garage-cars-list.png)
        screenTitle = { size = 25, font = "body", color = "yellow" },
        keycap = { size = 18, font = "body", color = "pureBlack" },
        brand = { size = 34, font = "title", face = true, color = "white" },
        display = { size = 44, font = "title", face = true, color = "white" },
    },
    DEFAULT_KIND = "body",

    -- Paleta nativa (ColorResources.xaml).
    COLORS = {
        white = { R = 0.910, G = 0.910, B = 0.910, A = 1.0 },       -- #E8E8E8 Brand_White
        yellow = { R = 0.941, G = 0.847, B = 0.349, A = 1.0 },      -- #F0D859 Brand_Yellow
        gold = { R = 1.000, G = 0.796, B = 0.075, A = 1.0 },        -- #FFCB13 Brand_Gold
        greyLight = { R = 0.729, G = 0.729, B = 0.729, A = 1.0 },   -- #BABABA
        greyMedium = { R = 0.627, G = 0.627, B = 0.627, A = 1.0 },  -- #A0A0A0
        grey = { R = 0.329, G = 0.329, B = 0.329, A = 1.0 },        -- #545454
        black = { R = 0.149, G = 0.149, B = 0.149, A = 1.0 },       -- #262626
        black75 = { R = 0.149, G = 0.149, B = 0.149, A = 0.80 },
        black92 = { R = 0.149, G = 0.149, B = 0.149, A = 0.92 },
        pureBlack = { R = 0, G = 0, B = 0, A = 1.0 },
        pureBlack15 = { R = 0, G = 0, B = 0, A = 0.15 },          -- véu do CarSelector sobre o mundo
        scrim = { R = 0, G = 0, B = 0, A = 0.65 },
        white25 = { R = 0.910, G = 0.910, B = 0.910, A = 0.25 },
        white35 = { R = 0.910, G = 0.910, B = 0.910, A = 0.35 },
        yellow15 = { R = 0.941, G = 0.847, B = 0.349, A = 0.15 },
        red = { R = 0.969, G = 0.314, B = 0.314, A = 1.0 },         -- #F75050
        red10 = { R = 0.969, G = 0.314, B = 0.314, A = 0.10 },
        green = { R = 0.518, G = 0.863, B = 0.396, A = 1.0 },       -- #84DC65
        orange = { R = 0.992, G = 0.549, B = 0.357, A = 1.0 },      -- #FD8C5B
        shadow = { R = 0, G = 0, B = 0, A = 0.50 },                 -- loot: 0.5
        transparent = { R = 0, G = 0, B = 0, A = 0 },
    },
    PANEL_KINDS = {
        panel = "black75",
        panelSolid = "black92",
        scrim = "scrim",
        selected = "yellow15",
        button = "transparent",
        line = "white25",
        danger = "red10",
        toast = "transparent",
    },

    -- UI nativa do jogo (Noesis/XAML), experimental. Qualquer falha volta ao UMG atual.
    -- O TrespassHUDWindow é um banner de alerta (fade ~4,5 s), NÃO um medidor persistente.
    -- DESLIGADA por padrão (hotfix 27/11): crash EXCEPTION_ACCESS_VIOLATION no message pump
    -- (RIP MafiaTheOldCountry+0x2bfebc8 lendo 0xffffffffffffffff) com widget Noesis no
    -- viewport. O F12 religa para teste depois que a view for corrigida (UPrimeView/
    -- WidgetComponent); até lá o UMG nativo-estilizado é o caminho.
    NativeUI = false,
    NATIVE = {
        RETRY_SEC = 20,          -- falha de criação: nova tentativa só depois disso
        LOOT_SECONDS = 3,        -- saída da linha de loot
        LOOT_DEFAULT_TYPE = 9,   -- ELootType.Dinari
        PROMPT_WIDTH = 120,
        Z = { wanted = 68, loot = 69, prompt = 70 },
    },

    -- HUD de missão NATIVO: escreve no presenter vivo que o jogo já montou
    -- (UObjectiveTextPresenter.BaseViewModel), NÃO pelo caminho UNoesisInstance.
    -- Comprovado ao vivo em 28/11 (texto renderizado e restaurado; usuário confirmou).
    -- Ligado por padrão com subs; F12 desliga.
    MissionHUD = true,
    MISSION_HUD = {
        POLL_MS = 1000,          -- releitura do estado dos mods
        RETRY_MS = 10000,        -- base do backoff de descoberta (10/20/30/40 s)
        SUBS = true,             -- subobjetivos no HUD (F12 desliga)
        SHOW_GANG = true,
        SHOW_POLICE = true,
        MAX_SUBS = 2,
        SUB_PREFIX = "MafiaNativeHUD_",
    },

    PROMPT = {
        KEY = "E",
        POSITION = { X = 0, Y = 0 },
        ANCHOR = { X = 0.5, Y = 0.88 },
    },
    TOAST = {
        POSITION = { X = -60, Y = 200 },   -- canto superior direito (nativo: right 83, top 230)
        MAX_WIDTH = 520,
        DEFAULT_SECONDS = 3,
    },
    -- CarSelector: posições em px de referência 1920x1080 (o UMG escala pelo DPI do viewport).
    -- Colunas da direita ancoradas à direita (x medido da esquerda numa tela de 1920).
    CAR_SELECTOR = {
        Z = 75,
        WATCH_MS = 200,
        VISIBLE = 11,            -- linhas visíveis; a última fica em degradê se houver mais
        ROW_STEP = 44,
        -- MAX_TABS = widgets de aba; TAB_WINDOW = quantas aparecem de uma vez (janela que
        -- acompanha a aba atual, com ‹ › quando há mais; spec.tabWindow troca).
        MAX_TABS = 6, TAB_WINDOW = 5, MAX_ROWS = 6, MAX_BARS = 4, MAX_ACTIONS = 6, SEGMENTS = 5,
        SWATCH = 20, MARK = 15,  -- amostra de cor do item; losango de "equipado" (aba ESTILOS nativa)
        X_LEFT = 93, X_RIGHT = 1826, LIST_RIGHT = 515, ITEM_X = 134,
        Y_TITLE = 97, TITLE_LINE_LEFT = 225, TITLE_LINE_RIGHT = 210,
        Y_TABS = 208, TAB_PAD = 26,
        Y_LIST_HEAD = 320, Y_LIST_LINE = 343, Y_ITEMS_TOP = 369,
        SCROLL_X = 556, SCROLL_TOP = 365, SCROLL_H = 547, SCROLL_MIN = 40,
        STATS_X = 1422, STATS_W = 404, BRAND_X = 1624, Y_BRAND = 218, Y_STATS = 304,
        STAT_ROW_H = 37, SEG_W = 76, SEG_GAP = 6, SEG_H = 9, MARKER = 8,
        Y_FOOTER_LINE = 988, Y_FOOTER = 1024, KEYCAP = 30, ACTION_GAP = 40,
        FADE_OPACITY = 0.35,
        VEIL = "pureBlack15", COLUMN = "pureBlack",
        -- Escurecimento das laterais: faixas sobrepostas de pureBlack com alfa crescente para a
        -- borda (aproxima o degradê nativo; sem textura de gradiente no jogo).
        SHADE_W = 760, SHADE_STEPS = 19, SHADE_EDGE_A = 0.82,
        SEG_EMPTY_A = 0.55,
        TITLE_MAX = 30, TITLE_MAX_BADGE = 22, -- caracteres do item antes de "..." (com selo à direita)
        -- Ângulos da câmera (C alterna): yaw relativo à frente do carro, distância e altura em cm.
        CAMERAS = {
            -- medidos ao vivo (28/11) com um Eckhart Solitaire: 640 cm enchia a tela
            { yaw = 35, dist = 1000, height = 220, fov = 50 },
            { yaw = -40, dist = 620, height = 110, fov = 55 },
            { yaw = 100, dist = 1100, height = 380, fov = 45 },
        },
        LOOK_Z = 60,
        CAMERA_BLEND_S = 0.35,
        VIEW_MISS_MAX = 30,      -- reafirma o view target por ~6 s; depois desiste da câmera
        BACK_TEXT = T("VOLTAR", "BACK"),
    },
    CONFIRM = {
        WIDTH = 640,                        -- nativo: painel de 800, conteúdo 640
        BLOCK_MOVE = true,
        WATCH_MS = 500,
        YES_TEXT = T("SIM", "YES"),
        NO_TEXT = T("NÃO", "NO"),
        UPPER_TITLE = true,
    },
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, nil)
    end
end

local TAG = "[MafiaUI] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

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

-- Mundo/jogador sem varredura (mesmo caminho do MafiaPolice: GameEngine.GameViewport.World).
local function safeWorld()
    local engine = UEHelpers.GetEngine()
    if not valid(engine) then return nil end
    local vp = engine.GameViewport
    if not valid(vp) then return nil end
    local w = vp.World
    if valid(w) then return w end
    return nil
end

local function getPC()
    local w = safeWorld()
    if not w then return nil end
    local ok, pc = pcall(function() return UEHelpers.GetGameplayStatics():GetPlayerController(w, 0) end)
    if ok and valid(pc) then return pc end
    return nil
end

local function gamePaused()
    local w = safeWorld()
    if not w then return false end
    local gs = UEHelpers.GetGameplayStatics()
    if not valid(gs) then return false end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function menuOpen()
    local m = rawget(_G, "MafiaMenu")
    if type(m) ~= "table" or type(m.IsOpen) ~= "function" then return false end
    local ok, v = pcall(m.IsOpen)
    return ok and v == true
end

local function bodyshopOpen()
    local b = rawget(_G, "MafiaBodyshop")
    if type(b) ~= "table" or type(b.IsOpen) ~= "function" then return false end
    local ok, v = pcall(b.IsOpen)
    return ok and v == true
end

-- Outro painel aberto: o confirm não abre por cima nem disputa as setas/Enter.
local function uiModalOpen()
    return menuOpen() or bodyshopOpen()
end

---------------------------------------------------------------------------
-- Estado e limpeza de recarga
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIAUI_S")
if type(S) ~= "table" then
    S = {}
    _G.MAFIAUI_S = S
end
S.classes = S.classes or {}
S.fonts = S.fonts or {}
S.fontPinned = S.fontPinned or {} -- nome -> true: asset já está no UObjectLibrary do RootSet
S.toast = S.toast or {}
S.confirm = nil
S.native = S.native or {}      -- widgets Noesis por tipo (wanted/prompt/loot)
S.nativeXaml = S.nativeXaml or {} -- XAML carregado e fixado, reaproveitado entre recargas
S.mh = S.mh or {}              -- HUD de missão nativo (presenter vivo)

-- Restaura o texto/visibilidade originais do HUD de missão. Roda no teardown da recarga,
-- antes de soltar a VM (sem notify: a VM antiga pode nem existir mais). Só usa valid(),
-- FText e pcall; usable() ainda não existe neste ponto do arquivo.
local function mhRestoreState(mh)
    if type(mh) ~= "table" then return end
    local vm = mh.vm
    if valid(vm) and type(mh.saved) == "table" then
        pcall(function() vm.MainObjectiveText = FText(tostring(mh.saved.text or "")) end)
        pcall(function() vm.bMainTextVisibility = mh.saved.mainVis == true end)
        pcall(function() vm.ObjectivesVisibility = mh.saved.objVis == true end)
    end
    if type(mh.subs) == "table" then
        for _, rec in pairs(mh.subs) do
            if type(rec) == "table" and valid(rec.obj) then
                pcall(function() rec.obj.bSubObjectiveVisibility = false end)
            end
        end
    end
    if type(mh.extra) == "table" then
        for _, rec in pairs(mh.extra) do
            if type(rec) == "table" and valid(rec.obj) then
                pcall(function() rec.obj.bSubObjectiveVisibility = false end)
            end
        end
    end
end

-- Recarga por dofile: desmonta o que o código anterior deixou e solta o movimento.
do
    for _, key in ipairs({ "prompt", "toast" }) do
        local x = S[key]
        if type(x) == "table" and valid(x.widget) then
            pcall(function() x.widget:RemoveFromParent() end)
        end
        S[key] = {}
    end
    local c = S.confirm
    if type(c) == "table" then
        if c.loop then pcall(CancelDelayedAction, c.loop) end
        if valid(c.widget) then pcall(function() c.widget:RemoveFromParent() end) end
        if c.ownMove and c.pcAddr then
            local pc = getPC()
            if pc and addrOf(pc) == c.pcAddr then
                pcall(function() pc:SetIgnoreMoveInput(false) end)
            end
        end
    end
    S.confirm = nil
    S.toast.token = nil
    -- UI nativa: o widget Noesis não é filho do Lua; sem RemoveFromParent ele ficaria no
    -- viewport depois da recarga. O XAML fixado em S.nativeXaml é reaproveitado.
    for kind, ent in pairs(S.native) do
        if type(ent) == "table" and valid(ent.widget) then
            pcall(function() ent.widget:RemoveFromParent() end)
        end
        S.native[kind] = nil
    end
    -- HUD de missão: restaura o texto original antes de soltar a VM e cancela o loop
    -- (a geração antiga para de rodar). subs/appended/nextSub ficam para readoção no
    -- próximo presenter; o cache do CDO do NoesisFunctionLibrary também é preservado.
    local mh = S.mh
    if type(mh) == "table" then
        if mh.loop then pcall(CancelDelayedAction, mh.loop) end
        mhRestoreState(mh)
        _G.MAFIAUI_MH_SHOWS = nil
        mh.presenter = nil
        mh.vm = nil
        mh.written = nil
        mh.key = nil
        mh.saved = nil
        mh.passive = false
        mh.loop = nil
        mh.gen = nil
        mh.findTries = 0
        mh.nextFindAt = 0
        mh.nativeSubs = nil
        mh.lastError = nil
        mh.passiveLogged = nil
        mh.lostLogged = nil
        mh.writeLogged = nil
        mh.tickLogged = nil
    end
end

---------------------------------------------------------------------------
-- Classes /Script (vivem o processo inteiro; cache permanente)
---------------------------------------------------------------------------
local function class(path)
    local c = S.classes[path]
    if valid(c) then return c end
    if c == false then return nil end
    local ok, found = pcall(StaticFindObject, path)
    if ok and valid(found) then S.classes[path] = found; return found end
    S.classes[path] = false
    log("classe não encontrada: " .. path)
    return nil
end

---------------------------------------------------------------------------
-- Fixação de assets /Game (fontes). Mesmo padrão verificado em MafiaEconomy,
-- MafiaCivilianCombat, MafiaTraffic, MafiaWorld e MafiaPolice: UObjectLibrary no RootSet.
-- Regra do brief (crash 19:35): asset /Game guardado sem fixar pode ser descarregado pelo GC;
-- valid() pode dar true para objeto condenado (flag Unreachable). Nunca montar RootSet "novo":
-- só as chamadas abaixo, as mesmas dos outros módulos.
---------------------------------------------------------------------------
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end
local function usable(o) return valid(o) and not condemned(o) end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAUI_PIN")
    if usable(lib) then return lib end
    local libCls = class("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = safeWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local pk = valid(eng) and eng:GetOuter() or nil
        if valid(pk) and pk:GetFullName() == "Package /Engine/Transient" then pkg = pk end
    end)
    if not (usable(libCls) and valid(pkg)) then return nil end
    local name = string.format("MafiaUI_Pin_%d", os.time())
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName(name), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação das fontes"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação das fontes fora do RootSet"); return nil end
    _G.MAFIAUI_PIN = created
    return created
end

local function pinObject(o)
    local lib = pinLibrary()
    if not lib then return false end
    local ok, done = pcall(function()
        local arr = lib.Objects
        local a = o:GetAddress()
        for i = 1, #arr do
            local e = arr[i]
            if e ~= nil and e:GetAddress() == a then return true end
        end
        arr[#arr + 1] = o
        local arr2 = lib.Objects
        local last = arr2[#arr2]
        return last ~= nil and last:GetAddress() == a
    end)
    return ok and done == true
end

local function umg()
    local C = {
        uw = class("/Script/UMG.UserWidget"),
        wt = class("/Script/UMG.WidgetTree"),
        canvas = class("/Script/UMG.CanvasPanel"),
        border = class("/Script/UMG.Border"),
        vbox = class("/Script/UMG.VerticalBox"),
        hbox = class("/Script/UMG.HorizontalBox"),
        text = class("/Script/UMG.TextBlock"),
        size = class("/Script/UMG.SizeBox"),
    }
    for k, v in pairs(C) do if not valid(v) then return nil end end
    return C
end

local function construct(cls, outer, what)
    local o = StaticConstructObject(cls, outer, 0)
    if not valid(o) then error(what .. " não construído") end
    return o
end

-- UserWidget novo no viewport (outer GameInstance). Retorna w, tree, canvas, worldAddr.
local function newRoot(C, z)
    local world = safeWorld()
    if not world then error("sem mundo") end
    local gi = UEHelpers.GetGameplayStatics():GetGameInstance(world)
    if not valid(gi) then error("sem GameInstance") end
    local w = construct(C.uw, gi, "UserWidget")
    local tree = construct(C.wt, w, "WidgetTree")
    w.WidgetTree = tree
    local canvas = construct(C.canvas, tree, "CanvasPanel")
    tree.RootWidget = canvas
    w:AddToViewport(z)
    w:SetVisibility(1) -- Collapsed até mostrar
    return w, tree, canvas, addrOf(world)
end

local function destroyWidget(x)
    if type(x) == "table" and valid(x.widget) then
        pcall(function() x.widget:RemoveFromParent() end)
    end
end

---------------------------------------------------------------------------
-- UI nativa do jogo (Noesis/XAML) — experimental, fallback total para o UMG.
--
-- Rota: LoadAsset do XAML completo -> pinObject (UObjectLibrary no RootSet)
--   -> UNoesisInstance via StaticConstructObject (outer GameInstance)
--   -> BaseXaml -> InitInstance -> view model -> SetDataContext -> AddToViewport.
-- O jogo usa presenters internos (ABaseUI/PresenterMap, TMap): nada disso é tocado.
-- Ordem do widget/VM provada ao vivo; AlertText/Hostile do primeiro alerta entram antes
-- do AddToViewport (beforeAdd), como no spike.
-- Um widget por tipo, mantido entre usos. Falha em qualquer passo: pcall/valid(), o tipo fica
-- fora do ar por RETRY_SEC e a fachada devolve false (o chamador mantém o UMG).
--
-- Validado ao vivo (canal a, 27/11): classes /Script, LoadAsset dos três XAMLs, append
-- arr[#arr+1]=obj em ScreenSpacePanel/LootItems e a instanciação completa com a ordem
-- UNoesisInstance -> BaseXaml -> InitInstance -> VM -> SetDataContext -> AddToViewport
-- (IsInViewport=true, sem crash). Falta validar o render/bindings reais de cada janela.
---------------------------------------------------------------------------
local NATIVE_SPECS = {
    wanted = {
        name = "TrespassHUDWindow",
        xaml = "/Game/Nero/NeroUI/Xaml/TrespassHUDWindow.TrespassHUDWindow",
        vm = "/Script/NeroUI.TrespassHUDViewModel",
    },
    prompt = {
        name = "InteractionPromptsWindow",
        xaml = "/Game/Nero/NeroUI/Xaml/InteractionPromptsWindow.InteractionPromptsWindow",
        vm = "/Script/NeroUI.InteractionPromptsViewModel",
        button = "/Script/NeroUI.InteractionPromptsScreenStackedButton",
    },
    loot = {
        name = "LootingTextWindow",
        xaml = "/Game/Nero/NeroUI/Xaml/LootingTextWindow.LootingTextWindow",
        vm = "/Script/NeroUI.LootingTextViewModel",
        data = "/Script/NeroUI.LootingTextData",
    },
}
local NOESIS_INSTANCE_CLASS = "/Script/NoesisRuntime.NoesisInstance"

local function nativeGameInstance()
    local w = safeWorld()
    if not w then return nil end
    local ok, gi = pcall(function() return UEHelpers.GetGameplayStatics():GetGameInstance(w) end)
    if ok and valid(gi) then return gi end
    return nil
end

local function nativeDrop(kind)
    local ent = S.native and S.native[kind]
    if type(ent) == "table" and valid(ent.widget) then
        pcall(function() ent.widget:RemoveFromParent() end)
    end
    if S.native then S.native[kind] = nil end
end

local function nativeDropAll()
    if type(S.native) ~= "table" then S.native = {}; return end
    for kind in pairs(S.native) do nativeDrop(kind) end
end

-- Cria (uma vez) o UNoesisInstance do tipo. Retorna a entrada ou nil; nunca lança.
-- beforeAdd(ent, vm) é opcional e roda depois do SetDataContext, antes do AddToViewport
-- (é a ordem provada ao vivo; permite preencher o primeiro alerta já na entrada do widget).
local function nativeEnsure(kind, beforeAdd)
    if not CONFIG.Enabled or not CONFIG.NativeUI then return nil end
    local spec = NATIVE_SPECS[kind]
    if not spec then return nil end
    S.native = S.native or {}
    S.nativeXaml = S.nativeXaml or {}
    local world = safeWorld()
    local waddr = addrOf(world)
    local ent = S.native[kind]
    if type(ent) == "table" and valid(ent.widget) then
        if waddr == nil or ent.worldAddr == nil or ent.worldAddr == waddr then return ent end
        nativeDrop(kind)
        log("native " .. kind .. ": mundo trocou; widget recriado")
        ent = nil
    end
    if type(ent) == "table" and ent.failedAt and os.clock() - ent.failedAt < CONFIG.NATIVE.RETRY_SEC then
        return nil
    end
    if not world then return nil end
    local built = { worldAddr = waddr }
    local ok, err = pcall(function()
        local xaml = S.nativeXaml[kind]
        if not usable(xaml) then
            xaml = LoadAsset(spec.xaml)
            if not usable(xaml) then error("LoadAsset falhou: " .. spec.xaml) end
            local cname = nil
            pcall(function() cname = xaml:GetClass():GetFName():ToString() end)
            if cname ~= "NoesisXaml" then
                error("asset não é NoesisXaml (" .. tostring(cname) .. ")")
            end
            S.nativeXaml[kind] = xaml
        end
        if not pinObject(xaml) then error("XAML sem fixação no RootSet") end
        local cls = class(NOESIS_INSTANCE_CLASS)
        if not valid(cls) then error("classe NoesisInstance ausente") end
        local gi = nativeGameInstance()
        if not valid(gi) then error("sem GameInstance") end
        local w = StaticConstructObject(cls, gi, 0)
        if not valid(w) then error("NoesisInstance não construído") end
        built.widget = w
        -- Não roubar teclado/mouse/foco do jogo (o HUD é só leitura).
        pcall(function() w.EnableKeyboard = false end)
        pcall(function() w.EnableMouse = false end)
        pcall(function() w.SetUserFocusToViewport = false end)
        pcall(function() w.BaseXaml = xaml end)
        local baseOk = false
        pcall(function() baseOk = usable(w.BaseXaml) end)
        if not baseOk then error("BaseXaml não aplicado") end
        -- InitInstance monta o WidgetComponent/view a partir do BaseXaml. Se a versão não
        -- precisar disso (AddToViewport já reconstrói), a falha só fica registrada.
        local okInit, initErr = pcall(function() w:InitInstance() end)
        if not okInit then log("native " .. kind .. ": InitInstance falhou: " .. tostring(initErr)) end
        -- Crash 27/11 (RIP MafiaTheOldCountry+0x2bfebc8, message pump/input): um
        -- UNoesisInstance cru com WidgetComponent nulo foi adicionado ao viewport e o
        -- dispatch de input o tocou. Exigir o componente ANTES de SetDataContext/
        -- AddToViewport; se faltar, o pcall externo derruba o tipo e o chamador cai no UMG.
        local wc = nil
        pcall(function() wc = w.WidgetComponent end)
        if not usable(wc) then
            error("WidgetComponent ausente/inválido; recusando NoesisInstance cru")
        end
        -- Ordem provada ao vivo (27/11): BaseXaml -> InitInstance -> VM -> SetDataContext
        -- -> AddToViewport. A view model entra antes do widget no viewport.
        local vmCls = class(spec.vm)
        if not valid(vmCls) then error("classe da view model ausente: " .. spec.vm) end
        local vm = StaticConstructObject(vmCls, gi, 0)
        if not valid(vm) then error("view model não construída") end
        if not pinObject(vm) then error("view model sem fixação no RootSet") end
        local okCtx, ctxErr = pcall(function() w:SetDataContext(vm) end)
        if not okCtx then error("SetDataContext falhou: " .. tostring(ctxErr)) end
        built.vm, built.boundWidget = vm, addrOf(w)
        if type(beforeAdd) == "function" then
            local okPre, preErr = pcall(beforeAdd, built, vm)
            if not okPre then log("native " .. kind .. ": inicialização falhou: " .. tostring(preErr)) end
        end
        local okAdd, addErr = pcall(function() w:AddToViewport(CONFIG.NATIVE.Z[kind] or 68) end)
        if not okAdd then error("AddToViewport falhou: " .. tostring(addErr)) end
        pcall(function() w:SetVisibility(3) end) -- HitTestInvisible
        local inVp = false
        pcall(function() inVp = w:IsInViewport() end)
        if not inVp then error("widget não entrou no viewport") end
        local comp = nil
        pcall(function() comp = w.WidgetComponent end)
        built.xaml, built.failedAt = xaml, nil
        built.widgetComp = comp
        log("native " .. kind .. " pronto: " .. spec.name ..
            " (WidgetComponent=" .. tostring(usable(comp)) .. ")")
    end)
    if not ok then
        if valid(built.widget) then pcall(function() built.widget:RemoveFromParent() end) end
        S.native[kind] = { failedAt = os.clock() }
        log("native " .. kind .. " indisponível: " .. tostring(err))
        return nil
    end
    S.native[kind] = built
    return built
end

-- View model do tipo + SetDataContext. Pinada no RootSet como o XAML; se a VM antiga sumir,
-- uma nova é criada e o botão do prompt é pendurado de novo nela.
local function nativeVM(kind)
    local ent = nativeEnsure(kind)
    if type(ent) ~= "table" then return nil end
    local spec = NATIVE_SPECS[kind]
    if not spec or type(ent.widget) ~= "userdata" then return nil end
    if usable(ent.vm) and ent.boundWidget == addrOf(ent.widget) then return ent.vm end
    if ent.vmFailedAt and os.clock() - ent.vmFailedAt < CONFIG.NATIVE.RETRY_SEC then return nil end
    local ok, err = pcall(function()
        local cls = class(spec.vm)
        if not valid(cls) then error("classe da view model ausente: " .. spec.vm) end
        local gi = nativeGameInstance()
        if not valid(gi) then error("sem GameInstance") end
        local vm = StaticConstructObject(cls, gi, 0)
        if not valid(vm) then error("view model não construída") end
        if not pinObject(vm) then error("view model sem fixação no RootSet") end
        local okSet, setErr = pcall(function() ent.widget:SetDataContext(vm) end)
        if not okSet then error("SetDataContext falhou: " .. tostring(setErr)) end
        ent.vm, ent.boundWidget, ent.vmFailedAt = vm, addrOf(ent.widget), nil
        -- VM nova: o que estava pendurado na antiga não vale mais.
        ent.button, ent.buttonVm, ent.buttonAdded = nil, nil, nil
    end)
    if not ok then
        ent.vmFailedAt = os.clock()
        log("native " .. kind .. ": view model indisponível: " .. tostring(err))
        return nil
    end
    return ent.vm
end

-- TArray do wrapper Lua não tem Add: escreve no fim e lê o tamanho de volta.
-- Se não crescer, o objeto não entrou na lista -> fallback (nada de outro método).
local function arrayAppend(owner, prop, item)
    local ok, arr = pcall(function() return owner[prop] end)
    if not ok or arr == nil then return false end
    local n = #arr
    if not pcall(function() arr[n + 1] = item end) then return false end
    local ok2, arr2 = pcall(function() return owner[prop] end)
    return ok2 and arr2 ~= nil and #arr2 == n + 1
end

local function setProp(owner, name, value)
    return pcall(function() owner[name] = value end)
end

-- Banner de EVENTO do procurado. O TrespassHUDWindow só tem os visual states None/Hostile:
-- Hostile mostra texto/ícone e faz fade-out em 4,5 s. Trespassing (enum 1) não anima nada,
-- então todo alerta visível usa Hostile (2); nível 0/none não cria widget.
local function NativeAlert(level, status, text)
    if not CONFIG.Enabled or not CONFIG.NativeUI then return false end
    if (tonumber(level) or 0) <= 0 then return false end
    local msg = tostring(text or "")
    if msg == "" then msg = T("PROCURADO", "WANTED") end
    -- Primeiro alerta: preenche AlertText/Hostile antes do AddToViewport (ordem provada).
    local shownBeforeAdd = false
    local ent = nativeEnsure("wanted", function(e, vm)
        if not setProp(vm, "AlertText", msg) then return end
        local ok2 = pcall(function() vm:SetCurrentTrespassState(2) end) -- TrespassState.Hostile
        if not ok2 then ok2 = setProp(vm, "CurrentTrespassState", 2) end
        if ok2 then
            e.alertShown = true
            shownBeforeAdd = true
        end
    end)
    if not ent then return false end
    if shownBeforeAdd then return true end
    local vm = nativeVM("wanted")
    if not vm then return false end
    if not setProp(vm, "AlertText", msg) then
        log("native wanted: AlertText não aceito")
        return false
    end
    if ent.alertShown ~= true then
        ent.alertShown = true
        local ok2 = pcall(function() vm:SetCurrentTrespassState(2) end) -- TrespassState.Hostile
        if not ok2 then ok2 = setProp(vm, "CurrentTrespassState", 2) end
        if not ok2 then
            ent.alertShown = false
            log("native wanted: estado Hostile não aceito")
            return false
        end
        return true
    end
    -- Já em Hostile: None agora e Hostile no frame seguinte re-dispara o storyboard.
    pcall(function() vm:SetCurrentTrespassState(0) end) -- TrespassState.None
    local token = {}
    ent.alertToken = token
    -- Timer do game thread: ExecuteWithDelay roda o callback na thread async do mod e corrompia
    -- o heap Lua compartilhado (crash 2026-11-28 18:22, ver notes/crash-2026-11-28-1822.md).
    ExecuteInGameThreadWithDelay(50, function()
        local cur = S.native and S.native.wanted
        if cur == ent and ent.alertToken == token and usable(ent.vm) then
            local ok2 = pcall(function() ent.vm:SetCurrentTrespassState(2) end)
            if not ok2 then pcall(function() ent.vm.CurrentTrespassState = 2 end) end
        end
    end)
    return true
end

-- Keycap/ícone nativo (sem label de texto: o XAML é só tecla + ícone de ação).
-- action = input action do jogo; key = ActionKey que escolhe o ícone; context = mapping context.
local function NativePrompt(action, key, context)
    if not CONFIG.Enabled or not CONFIG.NativeUI then return false end
    local ent = S.native and S.native.prompt
    if action == nil or action == "" then
        if type(ent) == "table" and usable(ent.vm) then
            pcall(function() ent.vm.bIsScreenSpacePanelVisible = false end)
            return true
        end
        return false
    end
    ent = nativeEnsure("prompt")
    if not ent then return false end
    local vm = nativeVM("prompt")
    if not vm then return false end
    local spec = NATIVE_SPECS.prompt
    local ok, err = pcall(function()
        local vmAddr = addrOf(vm)
        if not (usable(ent.button) and ent.buttonVm == vmAddr) then
            ent.button, ent.buttonAdded = nil, nil
        end
        local btn = ent.button
        if not usable(btn) then
            local bcls = class(spec.button)
            if not valid(bcls) then error("classe do botão ausente: " .. tostring(spec.button)) end
            local gi = nativeGameInstance()
            if not valid(gi) then error("sem GameInstance") end
            btn = StaticConstructObject(bcls, gi, 0)
            if not valid(btn) then error("botão do prompt não construído") end
            ent.button = btn
        end
        -- Action/Context são nomes de input action/context do jogo; ActionKey escolhe o
        -- ícone no estilo (Loot, OpenDoor, Carry...). O painel nativo NÃO tem label de texto.
        if not setProp(btn, "Action", tostring(action)) then error("Action não aceito") end
        if not setProp(btn, "Context", tostring(context or "IMC_Default")) then error("Context não aceito") end
        if not setProp(btn, "ActionKey", tostring(key or "E")) then error("ActionKey não aceito") end
        if not setProp(btn, "ElementWidth", tonumber(CONFIG.NATIVE.PROMPT_WIDTH) or 120) then
            error("ElementWidth não aceito")
        end
        setProp(btn, "Enabled", true)
        setProp(btn, "IsPressAndHold", false)
        setProp(btn, "PressAndHoldProgress", 0)
        setProp(btn, "IsLeft", false)
        setProp(btn, "IsPromptOnly", true)
        setProp(btn, "IsWeapon", false)
        setProp(btn, "IsKnife", false)
        setProp(btn, "IsAmmoVisible", false)
        setProp(btn, "Is2D", false)
        setProp(btn, "IsScreenSpace", true)
        setProp(btn, "bIsBlocked", false)
        setProp(btn, "InRange", true)
        if not ent.buttonAdded then
            if not arrayAppend(vm, "ScreenSpacePanel", btn) then
                error("ScreenSpacePanel não aceitou o botão")
            end
            ent.buttonAdded, ent.buttonVm = true, vmAddr
        end
        if not setProp(vm, "bIsKeyboard", true) then error("bIsKeyboard não aceito") end
        if not setProp(vm, "bIsScreenSpacePanelVisible", true) then
            error("bIsScreenSpacePanelVisible não aceito")
        end
        setProp(vm, "bIsBorderVisible", true) -- se existir nesta versão; se não, ignora
    end)
    if not ok then
        log("native prompt: " .. tostring(err))
        return false
    end
    return true
end

-- Linha de saque nativa. O DataTemplate liga a entrada no PropertyChanged de LootingTextInAnim;
-- o item pode carregar depois deste tick, então o flag entra um frame depois. A saída é
-- agendada por item (~LOOT_SECONDS), sem cancelar a de um loot anterior.
local function NativeLoot(text, lootType)
    if not CONFIG.Enabled or not CONFIG.NativeUI then return false end
    if type(text) ~= "string" or text == "" then return false end
    local ent = nativeEnsure("loot")
    if not ent then return false end
    local vm = nativeVM("loot")
    if not vm then return false end
    local spec = NATIVE_SPECS.loot
    local data
    local ok, err = pcall(function()
        local dcls = class(spec.data)
        if not valid(dcls) then error("classe de dado ausente: " .. tostring(spec.data)) end
        local gi = nativeGameInstance()
        if not valid(gi) then error("sem GameInstance") end
        data = StaticConstructObject(dcls, gi, 0)
        if not valid(data) then error("dado do loot não construído") end
        if not setProp(data, "ParentViewModel", vm) then error("ParentViewModel não aceito") end
        if not setProp(data, "LootItem_Text", FText(tostring(text))) then
            error("LootItem_Text não aceito")
        end
        if not setProp(data, "LootType", tonumber(lootType) or CONFIG.NATIVE.LOOT_DEFAULT_TYPE) then
            error("LootType não aceito")
        end
        setProp(data, "LootingTextInAnim", false)
        setProp(data, "LootingTextOutAnim", false)
        if not arrayAppend(vm, "LootItems", data) then
            error("LootItems não aceitou o item")
        end
        ent.data = data
    end)
    if not ok then
        log("native loot: " .. tostring(err))
        return false
    end
    -- Timers do game thread (nunca ExecuteWithDelay: thread async, ver NativeAlert).
    ExecuteInGameThreadWithDelay(100, function()
        if usable(data) then pcall(function() data.LootingTextInAnim = true end) end
    end)
    ExecuteInGameThreadWithDelay(math.floor((tonumber(CONFIG.NATIVE.LOOT_SECONDS) or 3) * 1000), function()
        if usable(data) then pcall(function() data.LootingTextOutAnim = true end) end
    end)
    -- Rede de segurança: no fim do fade o presenter nativo chama a UFUNCTION do próprio dado
    -- (AfterLootItemOutAnimCompleted) para removê-lo de LootItems. Se já rodou, é no-op; se esta
    -- versão não remover, o item é apagado/ocultado para não ficar lixo visível na lista.
    ExecuteInGameThreadWithDelay(math.floor(((tonumber(CONFIG.NATIVE.LOOT_SECONDS) or 3) + 1) * 1000), function()
        if not usable(data) then return end
        local okDone = pcall(function() data:AfterLootItemOutAnimCompleted() end)
        if not okDone then
            pcall(function() data.LootItem_Text = FText("") end)
            pcall(function() data.LootType = 0 end) -- ELootType.None: sem ícone
            pcall(function() data.LootingTextOutAnim = true end)
        end
    end)
    return true
end

---------------------------------------------------------------------------
-- HUD de missão nativo (MissionHUD)
--
-- O jogo já monta o HUD de missão com um presenter vivo:
--   BP_ObjectiveTextPresenter_C (GameUI) -> UBasePresenter.BaseViewModel
--   -> UObjectiveTextViewModel (MainObjectiveText, bMainTextVisibility,
--      ObjectivesVisibility, SubObjectives).
-- Escrevemos nesse VM e avisamos o Noesis com UNoesisFunctionLibrary:
-- NotifyChanged/NotifyArrayChanged. NÃO é o caminho UNoesisInstance de CONFIG.NativeUI
-- (que crashou em 27/11); nada aqui cria widget Noesis.
--
-- Comprovado ao vivo em 28/11 (canal do coordenador): o texto escrito apareceu na tela
-- e foi restaurado; o CDO /Script/NoesisRuntime.Default__NoesisFunctionLibrary existe e
-- NotifyChanged/NotifyArrayChanged não lançam; USubObjectiveData constrói e entra no
-- TArray.SubObjectives. Regras: pcall/valid()/usable() em tudo, FName("...") sempre para
-- parâmetro FName, SubObjectiveID lido só por :ToString() (tostring devolve o userdata).
--
-- Descoberta: NotifyOnNewObject + no máximo 4 rodadas de FindAllOf (10/20/30/40 s),
-- nunca busca periódica no tick. Se o presenter morrer, o backoff recomeça.
-- Gate: texto principal não vazio que não seja o nosso = missão; qualquer subobjetivo
-- NATIVO (ID sem o prefixo) = missão. Nesse caso ficamos passivos e escondemos os nossos
-- subs, sem escrever. Entradas com o prefixo são sempre nossas (inclusive sobras de
-- sondas antigas) e são adotadas/escondidas quando não usadas.
---------------------------------------------------------------------------
local MH_CANDIDATES = { "BP_ObjectiveTextPresenter_C", "ObjectiveTextPresenter" }
local MH_ROMAN = { "I", "II", "III" }

local function mhNowMs()
    return os.clock() * 1000
end

-- FText -> string. Nunca use tostring() em FText/FName: devolve o userdata.
local function mhText(ft)
    if ft == nil then return nil end
    local ok, s = pcall(function() return ft:ToString() end)
    if ok and type(s) == "string" then return s end
    return nil
end

local function mhName(obj)
    if not valid(obj) then return nil end
    local ok, n = pcall(function() return obj:GetFullName() end)
    if ok and type(n) == "string" then return n end
    return nil
end

-- CDO do NoesisFunctionLibrary: objeto /Script (vive o processo). Resolvido uma vez e
-- cacheado; FindFirstOf só como fallback dessa única vez. Falha fica marcada em false.
local function mhLib()
    local mh = S.mh
    if type(mh) ~= "table" then return nil end
    if usable(mh.lib) then return mh.lib end
    if mh.lib == false then return nil end
    local lib = nil
    local ok, cdo = pcall(StaticFindObject, "/Script/NoesisRuntime.Default__NoesisFunctionLibrary")
    if ok and usable(cdo) then lib = cdo end
    if not usable(lib) then
        local ok2, first = pcall(FindFirstOf, "NoesisFunctionLibrary")
        if ok2 and usable(first) then lib = first end
    end
    if not usable(lib) then
        mh.lib = false
        if not mh.libLogged then
            mh.libLogged = true
            log("MissionHUD: NoesisFunctionLibrary ausente; HUD sem notify")
        end
        return nil
    end
    mh.lib = lib
    return lib
end

-- NotifyChanged/NotifyArrayChanged com FName de verdade (crash 18:03: string crua em
-- parâmetro FName derrubou o jogo). Nunca lança; loga uma vez se falhar.
local function mhNotify(owner, prop, array)
    if not usable(owner) then return false end
    local lib = mhLib()
    if not lib then return false end
    local ok = pcall(function()
        local name = FName(prop)
        if array then
            lib:NotifyArrayChanged(owner, name)
        else
            lib:NotifyChanged(owner, name)
        end
    end)
    if not ok then
        local mh = S.mh
        if type(mh) == "table" and not mh.notifyLogged then
            mh.notifyLogged = true
            log("MissionHUD: NotifyChanged/NotifyArrayChanged falhou")
        end
    end
    return ok
end

-- Uma rodada de busca: para no primeiro presenter com BaseViewModel legível.
local function mhFindOnce()
    for _, cname in ipairs(MH_CANDIDATES) do
        local ok, objs = pcall(FindAllOf, cname)
        if ok and type(objs) == "table" then
            for i = 1, #objs do
                local p = objs[i]
                if usable(p) then
                    local okVm, vm = pcall(function() return p.BaseViewModel end)
                    if okVm and usable(vm) then
                        local okRead = pcall(function() return vm.MainObjectiveText end)
                        if okRead then return p, vm end
                    end
                end
            end
        end
    end
    return nil
end

-- Adota um presenter ja existente (busca ou NotifyOnNewObject) e zera o backoff.
local function mhAdopt(p, vm)
    if not usable(p) then return false end
    if not usable(vm) then
        local ok, v = pcall(function() return p.BaseViewModel end)
        if ok and usable(v) then vm = v end
    end
    if not usable(vm) then return false end
    local mh = S.mh
    if type(mh) ~= "table" then return false end
    mh.presenter, mh.vm = p, vm
    mh.findTries, mh.nextFindAt = 0, 0
    mh.lostLogged = nil
    mh.saved, mh.written, mh.key = nil, nil, nil
    mh.passive, mh.passiveLogged = false, nil
    log("MissionHUD: presenter vivo: " .. tostring(mhName(p)))
    return true
end

local function mhDiscover(mh)
    local base = tonumber(CONFIG.MISSION_HUD.RETRY_MS) or 10000
    local tries = tonumber(mh.findTries) or 0
    -- 4 rodadas espaçadas (10/20/30/40 s): o presenter pode nascer depois do mod.
    if tries >= 4 then return false end
    local now = mhNowMs()
    if now < (tonumber(mh.nextFindAt) or 0) then return false end
    if not safeWorld() then return false end
    local p, vm = mhFindOnce()
    mh.findTries = tries + 1
    local retry = base * mh.findTries
    mh.nextFindAt = now + retry
    if p and vm then return mhAdopt(p, vm) end
    if mh.findTries == 1 then
        log("MissionHUD: presenter ausente; nova tentativa em " .. tostring(retry) .. " ms")
    end
    return false
end

local function mhEnsure(mh)
    if usable(mh.presenter) and usable(mh.vm) then return true end
    local had = (mh.presenter ~= nil) or (mh.vm ~= nil)
    mh.presenter, mh.vm = nil, nil
    if had then
        -- A VM foi embora: não há o que restaurar; uma única nova descoberta.
        mh.saved = nil
        mh.written = nil
        mh.key = nil
        mh.passive = false
        mh.passiveLogged = nil
        mh.findTries = 0
        mh.nextFindAt = 0
        if not mh.lostLogged then
            mh.lostLogged = true
            log("MissionHUD: presenter perdeu a validade; uma nova descoberta")
        end
    end
    return mhDiscover(mh)
end

-- O presenter pode ser criado depois do mod (carregamento do mundo). A notificacao
-- adota o objeto novo; a busca limitada cobre o caso de ele ja existir.
local function mhRegisterNotify()
    if _G.MAFIAUI_MH_NOTIFY then return end
    if type(NotifyOnNewObject) ~= "function" then return end
    -- Desativado (28/11): o UE4SS exige o caminho completo da classe e o nome curto do BP sempre
    -- falhou na carga, então este gancho nunca rodou; o presenter é achado pela descoberta com
    -- backoff (mhDiscover, 10/20/30/40 s), comprovada ao vivo. Ligar com o caminho nativo
    -- ("/Script/NeroUI.ObjectiveTextPresenter") seria comportamento novo num callback de
    -- construção (thread e estado do objeto não verificados): fica de fora até um teste próprio.
    _G.MAFIAUI_MH_NOTIFY = true
end

-- FName do SubObjectiveID -> string. Só :ToString(); tostring() devolve o userdata.
local function mhSubIdOf(obj)
    if not usable(obj) then return nil end
    local ok, id = pcall(function() return obj.SubObjectiveID end)
    if not ok or id == nil then return nil end
    local ok2, s = pcall(function() return id:ToString() end)
    if ok2 and type(s) == "string" and s ~= "" and s ~= "None" then return s end
    return nil
end

-- Escaneia vm.SubObjectives e separa o que é nosso (prefixo) do que é missão nativa.
-- Um ID ilegível conta como nativo (conservador). Nunca remove nem esvazia o array.
local function mhAdoptSubs(mh)
    local vm = mh.vm
    if not usable(vm) then return end
    mh.subs = type(mh.subs) == "table" and mh.subs or {}
    mh.nextSub = tonumber(mh.nextSub) or 1
    local oldExtra = type(mh.extra) == "table" and mh.extra or {}
    local ok, arr = pcall(function() return vm.SubObjectives end)
    if not ok or arr == nil then return end
    local prefix = CONFIG.MISSION_HUD.SUB_PREFIX
    local byId, ours, native = {}, 0, 0
    for i = 1, #arr do
        local obj = arr[i]
        local id = usable(obj) and mhSubIdOf(obj) or nil
        if id and id:sub(1, #prefix) == prefix then
            byId[id] = obj
            ours = ours + 1
        else
            native = native + 1
        end
    end
    for _, rec in pairs(mh.subs) do
        if type(rec) == "table" and rec.id then
            local obj = byId[rec.id]
            if usable(obj) then
                rec.obj, rec.appended = obj, true
            else
                if not usable(rec.obj) then rec.obj = nil end
                rec.appended = false
            end
        end
    end
    -- Órfãos nossos (sobras de sonda/versão anterior): adota e esconde quando não usados.
    local extra = {}
    for id, obj in pairs(byId) do
        local used = false
        for _, rec in pairs(mh.subs) do
            if type(rec) == "table" and rec.id == id then used = true; break end
        end
        if not used then
            local prev = oldExtra[id]
            extra[id] = { obj = obj, visible = type(prev) == "table" and prev.visible or nil }
        end
    end
    mh.extra = extra
    mh.appended = ours
    mh.nativeSubs = native
end

local function mhHideSub(rec)
    if type(rec) ~= "table" then return end
    if rec.visible == false then return end
    rec.visible = false
    if usable(rec.obj) then
        pcall(function() rec.obj.bSubObjectiveVisibility = false end)
        mhNotify(rec.obj, "bSubObjectiveVisibility")
    end
end

local function mhHideExtras(mh)
    if type(mh.extra) ~= "table" then return end
    for _, rec in pairs(mh.extra) do mhHideSub(rec) end
end

local function mhHideSubs(mh)
    if type(mh.subs) == "table" then
        for _, rec in pairs(mh.subs) do mhHideSub(rec) end
    end
    mhHideExtras(mh)
end

-- Garante o USubObjectiveData do slot (id = prefixo..slot) e o anexa UMA vez ao array.
-- Se o objeto saiu do array (o jogo pode limpar), anexa de novo; nunca remove nativos.
local function mhEnsureSub(mh, slot)
    mh.subs = type(mh.subs) == "table" and mh.subs or {}
    local prefix = CONFIG.MISSION_HUD.SUB_PREFIX
    local rec = mh.subs[slot]
    if type(rec) ~= "table" then
        rec = { id = prefix .. tostring(slot), visible = false }
        mh.subs[slot] = rec
        mh.nextSub = math.max(tonumber(mh.nextSub) or 1, slot + 1)
    end
    if not usable(rec.obj) then
        rec.obj, rec.appended = nil, false
        local cls = class("/Script/NeroUI.SubObjectiveData")
        if not valid(cls) then return nil end
        local world = safeWorld()
        if not world then return nil end
        local gi = nil
        local okGi, g = pcall(function()
            return UEHelpers.GetGameplayStatics():GetGameInstance(world)
        end)
        if okGi and usable(g) then gi = g end
        if not usable(gi) then return nil end
        local ok, obj = pcall(StaticConstructObject, cls, gi, 0)
        if not ok or not usable(obj) then
            if not mh.subLogged then
                mh.subLogged = true
                log("MissionHUD: USubObjectiveData não construído; sem subs")
            end
            return nil
        end
        rec.obj = obj
    end
    -- O gate e a readocao dependem do SubObjectiveID do OBJETO (o rec.id e so a
    -- chave Lua). Um sub sem ID parece nativo e travava o HUD em modo passivo.
    if mhSubIdOf(rec.obj) ~= rec.id then
        pcall(function() rec.obj.SubObjectiveID = FName(rec.id) end)
    end
    if mhSubIdOf(rec.obj) ~= rec.id then
        if not mh.subIdLogged then
            mh.subIdLogged = true
            log("MissionHUD: SubObjectiveID não fixou; sem subs")
        end
        return nil
    end
    if not rec.appended then
        if not usable(mh.vm) then return nil end
        if not arrayAppend(mh.vm, "SubObjectives", rec.obj) then
            if not mh.appendLogged then
                mh.appendLogged = true
                log("MissionHUD: SubObjectives não aceitou o sub; sem subs")
            end
            return nil
        end
        rec.appended = true
        mh.appended = (tonumber(mh.appended) or 0) + 1
        mhNotify(mh.vm, "SubObjectives", true)
    end
    return rec
end

local function mhCurrentText(vm)
    if not usable(vm) then return nil end
    local ok, ft = pcall(function() return vm.MainObjectiveText end)
    if not ok then return nil end
    return mhText(ft)
end

-- Livre = texto principal vazio (ou o nosso) e nenhum subobjetivo nativo.
local function mhMissionFree(mh)
    local cur = mhCurrentText(mh.vm)
    if cur == nil then return false end
    if cur ~= "" and cur ~= mh.written then return false end
    if (tonumber(mh.nativeSubs) or 0) > 0 then return false end
    return true
end

local function mhCaptureSaved(mh)
    if type(mh.saved) == "table" then return end
    local vm = mh.vm
    local cur = mhCurrentText(vm)
    if cur == nil then return end
    local okMain, mv = pcall(function() return vm.bMainTextVisibility end)
    local okObj, ov = pcall(function() return vm.ObjectivesVisibility end)
    mh.saved = {
        text = cur,
        mainVis = okMain and mv == true,
        objVis = okObj and ov == true,
    }
end

local function mhStatusOf(modName)
    local m = rawget(_G, modName)
    if type(m) ~= "table" or type(m.Status) ~= "function" then return nil end
    local ok, st = pcall(m.Status)
    if ok and type(st) == "table" then return st end
    return nil
end

local function mhGangInfo()
    local st = mhStatusOf("MafiaAllies")
    if not st then return nil end
    local n = tonumber(st.gang) or 0
    if n <= 0 then return nil end
    local max = tonumber(st.max) or n
    local names = {}
    if type(st.names) == "table" then
        for i = 1, #st.names do
            local s = st.names[i]
            if type(s) == "string" and s ~= "" then names[#names + 1] = s end
        end
    end
    return { count = n, max = max, names = names }
end

local function mhPoliceInfo()
    local st = mhStatusOf("MafiaPolice")
    if not st then return nil end
    local level = tonumber(st.level) or 0
    if level <= 0 then return nil end
    local status = string.lower(tostring(st.status or ""))
    local label
    if status == "dispatched" or status == "pending" then
        label = T("DENÚNCIA", "REPORTED")
    elseif status == "seen" then
        label = T("VISTO", "SPOTTED")
    elseif status == "search" then
        label = (level == 1) and T("INVESTIGANDO", "INVESTIGATING") or T("BUSCANDO", "SEARCHING")
    elseif status == "escape" then
        label = T("FUGA", "ESCAPE")
    else
        label = string.upper(tostring(st.status or ""))
        if label == "" then label = T("PROCURADO", "WANTED") end
    end
    local roman = MH_ROMAN[level] or tostring(level)
    return { level = level, label = label, roman = roman,
             text = T("PROCURADO ", "WANTED ") .. roman .. " · " .. label }
end

local function mhGangText(g)
    local s = string.format(T("GANGUE %d/%d", "GANG %d/%d"), g.count, g.max)
    if #g.names > 0 then s = s .. " · " .. table.concat(g.names, ", ") end
    return s
end

-- Principal: gangue (SHOW_GANG) e depois polícia (SHOW_POLICE); a outra vira sub se SUBS.
-- Slots fixos: 1 = polícia, 2 = gangue (id prefixo..slot).
-- Objetivo de outro mod (SetObjective, contrato Fatia A): ganha o texto principal; o subtítulo
-- é o slot 1 (sempre, mesmo com SUBS desligado) e polícia/gangue seguem como subs se couber.
local function mhBuildPlan(gang, police, objective)
    local showGang = (CONFIG.MISSION_HUD.SHOW_GANG == true) and gang ~= nil
    local showPolice = (CONFIG.MISSION_HUD.SHOW_POLICE == true) and police ~= nil
    if type(objective) == "table" and type(objective.title) == "string" and objective.title ~= "" then
        local max = tonumber(CONFIG.MISSION_HUD.MAX_SUBS) or 2
        if max < 1 then max = 1 end
        local subs = {}
        if type(objective.subtitle) == "string" and objective.subtitle ~= "" then
            subs[#subs + 1] = { kind = "objective", text = objective.subtitle }
        end
        if CONFIG.MISSION_HUD.SUBS == true then
            if showPolice then subs[#subs + 1] = { kind = "police", text = police.text } end
            if showGang then subs[#subs + 1] = { kind = "gang", text = mhGangText(gang) } end
        end
        while #subs > max do table.remove(subs) end
        return { main = objective.title, mainKind = "objective", subs = subs }
    end
    local main, mainKind
    if showGang then
        main, mainKind = mhGangText(gang), "gang"
    elseif showPolice then
        main, mainKind = police.text, "police"
    end
    if main == nil then return nil end
    local subs = {}
    if CONFIG.MISSION_HUD.SUBS == true then
        local max = tonumber(CONFIG.MISSION_HUD.MAX_SUBS) or 2
        -- Lista sequencial (sem buraco): o slot 2 só existe depois do 1.
        if mainKind ~= "police" and showPolice then
            subs[#subs + 1] = { kind = "police", text = police.text }
        end
        if mainKind ~= "gang" and showGang then
            subs[#subs + 1] = { kind = "gang", text = mhGangText(gang) }
        end
        while #subs > max do table.remove(subs) end
    end
    return { main = main, mainKind = mainKind, subs = subs }
end

local function mhWriteMain(mh, text)
    local vm = mh.vm
    local ok = pcall(function()
        vm.MainObjectiveText = FText(text)
        vm.bMainTextVisibility = true
        vm.ObjectivesVisibility = true
    end)
    if not ok then
        mh.lastError = "falha ao escrever MainObjectiveText"
        if not mh.writeLogged then
            mh.writeLogged = true
            log("MissionHUD: " .. mh.lastError)
        end
        return false
    end
    mh.lastError = nil
    mh.written = text
    mhNotify(vm, "MainObjectiveText")
    mhNotify(vm, "bMainTextVisibility")
    mhNotify(vm, "ObjectivesVisibility")
    return true
end

local function mhApplySubs(mh, subs)
    local max = tonumber(CONFIG.MISSION_HUD.MAX_SUBS) or 2
    if max < 1 then max = 1 end
    for slot = 1, max do
        local spec = subs[slot]
        if type(spec) == "table" then
            local rec = mhEnsureSub(mh, slot)
            if rec and usable(rec.obj) then
                local typeVal = (spec.kind == "police") and 10 or 0
                -- Le o texto/visibilidade reais: o jogo pode ter escondido ou trocado
                -- o nosso sub; reafirmar so quando preciso evita FText por tick.
                local curText = nil
                pcall(function() curText = rec.obj.SubObjectiveText:ToString() end)
                local textChanged = curText ~= spec.text
                local wasVisible = false
                pcall(function() wasVisible = rec.obj.bSubObjectiveVisibility == true end)
                pcall(function()
                    rec.obj.SubObjectiveType = typeVal
                    if textChanged then rec.obj.SubObjectiveText = FText(spec.text) end
                    rec.obj.bSubObjectiveVisibility = true
                end)
                rec.text, rec.kind = spec.text, spec.kind
                rec.visible = true
                if not wasVisible then
                    mhNotify(rec.obj, "bSubObjectiveVisibility")
                end
                if textChanged then
                    mhNotify(rec.obj, "SubObjectiveText")
                end
            end
        else
            local rec = type(mh.subs) == "table" and mh.subs[slot] or nil
            mhHideSub(rec)
        end
    end
    mhHideExtras(mh)
end

local function mhEnterPassive(mh)
    if mh.passive == true then return end
    _G.MAFIAUI_MH_SHOWS = nil
    -- Se o texto atual ainda é o nosso (o jogo só acrescentou um subobjetivo, por
    -- exemplo), devolve o estado salvo; se o jogo já escreveu por cima, não toca.
    local ours = false
    if usable(mh.vm) and mh.written ~= nil and mhCurrentText(mh.vm) == mh.written then
        ours = true
    end
    mh.passive = true
    if ours and type(mh.saved) == "table" then
        mhRestoreState(mh)
        if usable(mh.vm) then
            mhNotify(mh.vm, "MainObjectiveText")
            mhNotify(mh.vm, "bMainTextVisibility")
            mhNotify(mh.vm, "ObjectivesVisibility")
        end
    end
    mh.saved = nil
    mh.written = nil
    mh.key = nil
    mhHideSubs(mh)
    if not mh.passiveLogged then
        mh.passiveLogged = true
        log("MissionHUD: HUD em uso pelo jogo (missão); modo passivo")
    end
end

local function mhApply(mh, force)
    if not mhEnsure(mh) then return false end
    mhAdoptSubs(mh)

    if not mhMissionFree(mh) then
        mhEnterPassive(mh)
        return false
    end
    if mh.passive == true then
        mh.passive = false
        mh.passiveLogged = nil
        mh.key = nil
    end

    local gang = mhGangInfo()
    local police = mhPoliceInfo()
    local plan = mhBuildPlan(gang, police, S.objective)

    if plan == nil then
        -- Sem dado dos mods: restaura o estado salvo e não escreve mais até mudar.
        _G.MAFIAUI_MH_SHOWS = nil
        if not force and mh.key == false then
            mhHideSubs(mh)
            return true
        end
        mh.key = false
        if type(mh.saved) == "table" then
            mhRestoreState(mh)
            if usable(mh.vm) then
                mhNotify(mh.vm, "MainObjectiveText")
                mhNotify(mh.vm, "bMainTextVisibility")
                mhNotify(mh.vm, "ObjectivesVisibility")
            end
        end
        mh.written = nil
        mhHideSubs(mh)
        return true
    end

    mhCaptureSaved(mh)
    local parts = {}
    for slot = 1, #plan.subs do
        local s = plan.subs[slot]
        if type(s) == "table" then
            parts[#parts + 1] = tostring(slot) .. ":" .. tostring(s.kind) .. "=" .. tostring(s.text)
        end
    end
    local key = plan.main .. "\n" .. table.concat(parts, "\n")
    -- Reafirma se o jogo apagou/escondeu o nosso texto mesmo com o conteúdo igual.
    local shown = mhCurrentText(mh.vm) == plan.main
    if shown then
        local okM, mv = pcall(function() return mh.vm.bMainTextVisibility end)
        local okO, ov = pcall(function() return mh.vm.ObjectivesVisibility end)
        shown = okM and mv == true and okO and ov == true
    end
    if not force and mh.key == key and shown then
        -- Texto principal igual, mas o jogo pode ter escondido/limpo os subs:
        -- reafirma os subs mesmo quando o principal nao muda.
        mhApplySubs(mh, plan.subs)
        return true
    end
    if not mhWriteMain(mh, plan.main) then return false end
    mh.key = key
    mhApplySubs(mh, plan.subs)
    -- As HUDs antigas (MafiaAllies/MafiaPolice) escondem só a parte que o HUD nativo
    -- esta mostrando; nil = nenhuma supressao (missao/passivo/sem dado).
    local shows = { gang = false, police = false }
    if plan.mainKind == "gang" then shows.gang = true
    elseif plan.mainKind == "police" then shows.police = true end
    for _, spec in ipairs(plan.subs) do
        if spec.kind == "gang" then shows.gang = true
        elseif spec.kind == "police" then shows.police = true end
    end
    _G.MAFIAUI_MH_SHOWS = shows
    return true
end

local function mhTick(mh, force)
    if not CONFIG.Enabled or not CONFIG.MissionHUD then return false end
    if not safeWorld() then return false end
    local ok, err = pcall(mhApply, mh, force)
    if not ok then
        mh.lastError = tostring(err)
        if not mh.tickLogged then
            mh.tickLogged = true
            log("MissionHUD: ERRO no ciclo: " .. tostring(err))
        end
        return false
    end
    return true
end

local function mhStart()
    local mh = S.mh
    if type(mh) ~= "table" then return false end
    if mh.loop then return true end
    if not CONFIG.Enabled or not CONFIG.MissionHUD then return false end
    -- Primeira leitura no contexto da chamada (load/F12/API), não no callback do loop:
    -- a descoberta limitada usa FindAllOf uma vez por tentativa.
    mhTick(mh, true)
    local gen = {}
    mh.gen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.MISSION_HUD.POLL_MS, function()
        if S.mh ~= mh or mh.gen ~= gen or not CONFIG.Enabled or not CONFIG.MissionHUD then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        mhTick(mh, false)
        return false
    end)
    mh.loop = handle
    return true
end

local function mhStopLoop(mh)
    if type(mh) ~= "table" then return end
    mh.gen = nil
    if mh.loop then pcall(CancelDelayedAction, mh.loop) end
    mh.loop = nil
end

local function mhRestoreNow(mh)
    _G.MAFIAUI_MH_SHOWS = nil
    if usable(mh.vm) then
        mhRestoreState(mh)
        mhNotify(mh.vm, "MainObjectiveText")
        mhNotify(mh.vm, "bMainTextVisibility")
        mhNotify(mh.vm, "ObjectivesVisibility")
    end
    mhHideSubs(mh)
    mh.written = nil
    mh.key = nil
    mh.saved = nil
    mh.passive = false
    mh.passiveLogged = nil
end

local function mhStop()
    local mh = S.mh
    if type(mh) ~= "table" then return false end
    mhStopLoop(mh)
    mhRestoreNow(mh)
    return true
end

local function mhRefresh()
    local mh = S.mh
    if type(mh) ~= "table" then return false end
    if not CONFIG.Enabled or not CONFIG.MissionHUD then return false end
    if not mh.loop then mhStart() end
    return mhTick(mh, true)
end

local function mhStatus()
    local mh = type(S.mh) == "table" and S.mh or {}
    local gang = mhGangInfo()
    local police = mhPoliceInfo()
    local main = nil
    if usable(mh.vm) then main = mhCurrentText(mh.vm) end
    return {
        enabled = (CONFIG.Enabled == true and CONFIG.MissionHUD == true),
        presenter = mhName(mh.presenter),
        vm = mhName(mh.vm),
        passive = mh.passive == true,
        main = main,
        written = mh.written,
        subs = tonumber(mh.appended) or 0,
        gang = gang and gang.count or nil,
        police = police and police.level or nil,
        error = mh.lastError,
    }
end

---------------------------------------------------------------------------
-- Fonte nativa: copia o FSlateFontInfo atual do TextBlock e troca FontObject/Size.
-- Nunca monta o struct do zero; se o struct não vier como tabela, mantém a fonte padrão.
---------------------------------------------------------------------------
-- Falha de carga: nova tentativa só depois de 20 s (padrão dos outros módulos), nunca em loop.
local FONT_FAIL_RETRY_SEC = 20
local FONT_FAIL_AT = {}
-- Fonte que não serve como FontObject -> fonte usada no lugar (ver fontObject).
local FONT_ALIAS = {}

-- Revalida o cache antes de usar: se o GC condenou o asset (flag Unreachable), recarrega.
-- Só devolve a fonte se ela estiver fixada no RootSet; sem fixação, prefere a fonte padrão
-- do TextBlock a arriscar um crash do GC.
local function fontObject(kind)
    if not CONFIG.UseNativeFont then return nil end
    local name = CONFIG.TEXT[kind] and CONFIG.TEXT[kind].font or "body"
    name = FONT_ALIAS[name] or name
    local cached = S.fonts[name]
    if cached ~= nil then
        if usable(cached) and (S.fontPinned[name] or pinObject(cached)) then
            S.fontPinned[name] = true
            return cached
        end
        S.fonts[name] = nil -- inválida/condenada/sem fixação: recarrega abaixo
    end
    if FONT_FAIL_AT[name] and os.clock() - FONT_FAIL_AT[name] < FONT_FAIL_RETRY_SEC then return nil end
    local path = CONFIG.FONT_PATHS[name]
    if not path then FONT_FAIL_AT[name] = os.clock(); return nil end
    local ok, obj = pcall(LoadAsset, path)
    if ok and usable(obj) then
        local okc, cname = pcall(function() return obj:GetClass():GetFName():ToString() end)
        if okc and cname == "FontFace" and name ~= "body" then
            -- FSlateFontInfo.FontObject só desenha UFont (IFontProviderInterface); com um UFontFace
            -- o texto fica em branco (título do Confirm sumia, teste de 28/11). Usa a do corpo.
            FONT_ALIAS[name] = "body"
            log("fonte " .. path .. " é FontFace (não desenha como FontObject); usando a do corpo")
            return fontObject(kind)
        end
        if okc and cname == "Font" then
            if not pinObject(obj) then
                FONT_FAIL_AT[name] = os.clock()
                log("fonte nativa não fixada (GC pode descarregar); usando a padrão: " .. path)
                return nil
            end
            S.fonts[name] = obj
            S.fontPinned[name] = true
            log("fonte nativa carregada e fixada: " .. cname .. " " .. path)
            return obj
        end
    end
    FONT_FAIL_AT[name] = os.clock()
    log("fonte nativa indisponível, usando a padrão do TextBlock: " .. path)
    return nil
end

local function applyFont(tb, kind)
    local spec = CONFIG.TEXT[kind] or CONFIG.TEXT[CONFIG.DEFAULT_KIND]
    -- O struct do engine pode vir como userdata (struct "vivo" do TextBlock) ou tabela Lua.
    -- Os dois aceitam leitura/escrita de campo; no userdata a escrita já é aplicada no widget.
    local ok, f = pcall(function() return tb.Font end)
    if not ok or f == nil then return false end
    local okSize = pcall(function() f.Size = spec.size end)
    local fo = fontObject(kind)
    local okObj = true
    if fo then
        okObj = pcall(function() f.FontObject = fo end)
        if spec.face then
            -- FontFace direto: o nome do typeface deve ficar vazio (o padrão do engine é "Bold").
            pcall(function() f.TypefaceFontName = FName("") end)
        end
    end
    local okSet = pcall(function() tb:SetFont(f) end)
    return okSet
end

-- Copia/altera o FSlateColor do próprio TextBlock (userdata ou tabela) e reaplica.
local function applyColor(tb, color)
    local ok, sc = pcall(function() return tb.ColorAndOpacity end)
    if not ok or sc == nil then return false end
    local okSet = pcall(function()
        sc.SpecifiedColor.R = color.R
        sc.SpecifiedColor.G = color.G
        sc.SpecifiedColor.B = color.B
        sc.SpecifiedColor.A = color.A
    end)
    if not okSet then return false end
    return pcall(function() tb:SetColorAndOpacity(sc) end)
end

local function styleText(tb, kind, skipColor)
    if not valid(tb) then return false end
    if not CONFIG.Enabled then return false end
    kind = kind or CONFIG.DEFAULT_KIND
    local spec = CONFIG.TEXT[kind] or CONFIG.TEXT[CONFIG.DEFAULT_KIND]
    local color = CONFIG.COLORS[spec.color] or CONFIG.COLORS.white
    try("StyleText/fonte", applyFont, tb, kind)
    -- skipColor = true quando quem chama já tinge por Border/widget (evita cor aplicada 2x).
    if not skipColor then try("StyleText/cor", applyColor, tb, color) end
    pcall(function() tb:SetShadowOffset({ X = 1, Y = 1 }) end)
    pcall(function() tb:SetShadowColorAndOpacity(CONFIG.COLORS.shadow) end)
    return true, color
end

local function stylePanel(widget, kind)
    if not valid(widget) then return false end
    if not CONFIG.Enabled then return false end
    local color
    if type(kind) == "table" and kind.R then
        color = kind
    else
        local key = CONFIG.PANEL_KINDS[kind or "panel"] or kind or "panel"
        color = CONFIG.COLORS[key]
        if type(color) ~= "table" then color = CONFIG.COLORS.transparent end
    end
    local ok, cname = pcall(function() return widget:GetClass():GetFName():ToString() end)
    if not ok then return false end
    if cname == "Border" then
        return pcall(function() widget:SetBrushColor(color) end), color
    elseif cname == "Image" then
        return pcall(function() widget:SetColorAndOpacity(color) end), color
    end
    -- Widget genérico (CanvasPanel etc.): SetRenderOpacity não é cor; não inventa brush.
    return false, color
end

---------------------------------------------------------------------------
-- Helpers de construção
---------------------------------------------------------------------------
local function slotAnchors(slot, anchor, alignment, position)
    if not valid(slot) then return end
    pcall(function()
        slot:SetAnchors({ Minimum = { X = anchor.X, Y = anchor.Y }, Maximum = { X = anchor.X, Y = anchor.Y } })
    end)
    if alignment then pcall(function() slot:SetAlignment(alignment) end) end
    pcall(function() slot:SetAutoSize(true) end)
    if position then pcall(function() slot:SetPosition(position) end) end
end

-- TextBlock dentro de uma Border transparente: a cor é aplicada na Border (FLinearColor,
-- caminho estável) e também no TextBlock quando o struct ColorAndOpacity é copiável.
local function textInBox(C, tree, kind, colorKey)
    local spec = CONFIG.TEXT[kind] or CONFIG.TEXT[CONFIG.DEFAULT_KIND]
    local color = CONFIG.COLORS[colorKey or spec.color] or CONFIG.COLORS.white
    local tb = construct(C.text, tree, "TextBlock")
    local box = construct(C.border, tree, "Border")
    box:SetBrushColor(CONFIG.COLORS.transparent)
    box:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
    box:SetContentColorAndOpacity(color)
    box:SetContent(tb)
    styleText(tb, kind, true) -- a cor vem da Border (não tinge duas vezes)
    return tb, box, color
end

local function setText(tb, s)
    if not valid(tb) then return end
    pcall(function() tb:SetText(FText(tostring(s or ""))) end)
end

---------------------------------------------------------------------------
-- Prompt de interação (tecla + texto, sem caixa; nativo: MAIÚSCULO, 20px, sombra)
---------------------------------------------------------------------------
-- Vários mods podem pedir prompt ao mesmo tempo (ex.: garagem "G" e contato do MafiaJobs "E" no
-- pátio do Pasquali). Cada dono (3º argumento; sem dono = "default", o comportamento antigo) tem
-- a sua linha; as linhas empilham para cima a partir da posição nativa, na ordem em que surgiram.
-- Donos nomeados que não reafirmam por PROMPT_OWNER_TTL s somem na próxima chamada.
local PROMPT_MAX_ROWS = 3
local PROMPT_ROW_STEP = -40 -- px por linha (para cima)
local PROMPT_OWNER_TTL = 6

S.promptRows = S.promptRows or {}
S.promptOwners = S.promptOwners or {}
S.promptSeq = S.promptSeq or 0

local function promptAlive(p)
    if type(p) ~= "table" or not p.widget then return false end
    local w = safeWorld()
    -- Mundo primeiro: widget de outro mundo pode já estar liberado (não chamar IsValid nele).
    if w == nil or addrOf(w) ~= p.worldAddr then return false end
    return valid(p.widget)
end

local function buildPrompt(row)
    local C = umg()
    if not C then error("classes UMG ausentes") end
    local w, tree, canvas, waddr = newRoot(C, CONFIG.Z_PROMPT)
    local hrow = construct(C.hbox, tree, "HorizontalBox")
    local pos = { X = CONFIG.PROMPT.POSITION.X, Y = CONFIG.PROMPT.POSITION.Y + (row - 1) * PROMPT_ROW_STEP }
    slotAnchors(canvas:AddChildToCanvas(hrow), CONFIG.PROMPT.ANCHOR, { X = 0.5, Y = 0.5 }, pos)

    local capOuter = construct(C.border, tree, "Border")
    capOuter:SetBrushColor(CONFIG.COLORS.white35)
    capOuter:SetPadding({ Left = 1, Top = 1, Right = 1, Bottom = 1 })
    local cap = construct(C.border, tree, "Border")
    cap:SetBrushColor(CONFIG.COLORS.black75)
    cap:SetPadding({ Left = 10, Top = 3, Right = 10, Bottom = 3 })
    local keyTb, keyBox = textInBox(C, tree, "button", "white")
    keyTb:SetJustification(1) -- centro
    cap:SetContent(keyBox)
    capOuter:SetContent(cap)
    hrow:AddChildToHorizontalBox(capOuter)

    local label, labelBox = textInBox(C, tree, "button", "white")
    label:SetJustification(0)
    local ls = hrow:AddChildToHorizontalBox(labelBox)
    if valid(ls) then ls:SetPadding({ Left = 10, Top = 0, Right = 0, Bottom = 0 }) end

    return { widget = w, key = keyTb, label = label, worldAddr = waddr, shown = false }
end

local function hideAllPrompts()
    for i = 1, PROMPT_MAX_ROWS do
        local p = S.promptRows[i]
        if promptAlive(p) then pcall(function() p.widget:SetVisibility(1) end) end
        if type(p) == "table" then p.shown = false end
    end
end

-- Desenha as linhas a partir de S.promptOwners. Devolve false se uma linha necessária não pôde
-- ser montada.
local function renderPrompts()
    -- Seletor de carros em tela cheia: nenhum prompt por cima (os donos continuam registrados).
    if S.cs then hideAllPrompts(); return true end
    local now = os.clock()
    local list = {}
    for owner, e in pairs(S.promptOwners) do
        if owner ~= "default" and now - e.at > PROMPT_OWNER_TTL then
            S.promptOwners[owner] = nil
        else
            list[#list + 1] = e
        end
    end
    table.sort(list, function(a, b) return a.seq < b.seq end)
    local okAll = true
    for i = 1, PROMPT_MAX_ROWS do
        local e = list[i]
        local p = S.promptRows[i]
        if e then
            if not promptAlive(p) then
                destroyWidget(p)
                local ok, built = pcall(buildPrompt, i)
                if ok then p = built; S.promptRows[i] = p
                else log("prompt indisponível: " .. tostring(built)); okAll = false; p = nil end
            end
            if p then
                setText(p.key, e.key)
                setText(p.label, string.upper(e.text))
                -- Reaplica a visibilidade em toda chamada (os mods reafirmam a cada 2 s).
                pcall(function() p.widget:SetVisibility(3) end) -- HitTestInvisible
                p.shown = true
            end
        elseif promptAlive(p) then
            pcall(function() p.widget:SetVisibility(1) end)
            p.shown = false
        end
    end
    return okAll
end

--- Mostra/esconde o prompt de interação de um dono.
---@param text string|nil texto; nil ou "" esconde a linha deste dono
---@param key string|nil tecla (padrão CONFIG.PROMPT.KEY)
---@param owner string|nil dono da linha (padrão "default")
---@return boolean
local function Prompt(text, key, owner)
    if not CONFIG.Enabled then return false end
    owner = (type(owner) == "string" and owner ~= "") and owner or "default"
    if type(text) ~= "string" or text == "" then
        S.promptOwners[owner] = nil
        renderPrompts()
        return true
    end
    local e = S.promptOwners[owner]
    if not e then
        S.promptSeq = S.promptSeq + 1
        e = { seq = S.promptSeq }
        S.promptOwners[owner] = e
    end
    e.text, e.key, e.at = text, key or CONFIG.PROMPT.KEY, os.clock()
    return renderPrompts()
end

---------------------------------------------------------------------------
-- Toast (nativo: texto à direita, 22px, sombra, fio de 2px; sem painel)
---------------------------------------------------------------------------
local TOAST_COLORS = { loot = "white", info = "white", money = "yellow", success = "green", warn = "red" }

local function toastAlive()
    local t = S.toast
    if not valid(t.widget) then return false end
    local w = safeWorld()
    return w ~= nil and addrOf(w) == t.worldAddr
end

local function hideToast()
    local t = S.toast
    if toastAlive() and t.shown then
        pcall(function() t.widget:SetVisibility(1) end)
        t.shown = false
    end
end

local function buildToast()
    local C = umg()
    if not C then error("classes UMG ausentes") end
    local w, tree, canvas, waddr = newRoot(C, CONFIG.Z_TOAST)
    local row = construct(C.hbox, tree, "HorizontalBox")
    slotAnchors(canvas:AddChildToCanvas(row), { X = 1, Y = 0 }, { X = 1, Y = 0 }, CONFIG.TOAST.POSITION)

    local bar = construct(C.border, tree, "Border")
    bar:SetBrushColor(CONFIG.COLORS.yellow)
    local barSize = construct(C.size, tree, "SizeBox")
    barSize:SetWidthOverride(2)
    barSize:SetHeightOverride(22)
    barSize:SetContent(bar)
    local bs = row:AddChildToHorizontalBox(barSize)
    if valid(bs) then bs:SetPadding({ Left = 0, Top = 2, Right = 12, Bottom = 0 }) end

    local label, labelBox = textInBox(C, tree, "loot", "white")
    label:SetJustification(2) -- direita
    label:SetAutoWrapText(true)
    if label.SetMinDesiredWidth then pcall(function() label:SetMinDesiredWidth(240) end) end
    row:AddChildToHorizontalBox(labelBox)

    S.toast = { widget = w, label = label, box = labelBox, bar = bar, worldAddr = waddr, shown = false, token = nil }
end

local function Toast(text, seconds, kind)
    if not CONFIG.Enabled or not CONFIG.ToastEnabled then return false end
    if type(text) ~= "string" or text == "" then hideToast(); return true end
    if not toastAlive() then
        destroyWidget(S.toast)
        local ok, err = pcall(buildToast)
        if not ok then log("toast indisponível: " .. tostring(err)); return false end
    end
    local t = S.toast
    local colorKey = TOAST_COLORS[kind or "loot"] or "white"
    local color = CONFIG.COLORS[colorKey]
    setText(t.label, text)
    pcall(function() t.box:SetContentColorAndOpacity(color) end)
    if valid(t.bar) then
        pcall(function() t.bar:SetBrushColor(colorKey == "white" and CONFIG.COLORS.white or color) end)
    end
    if not t.shown then
        pcall(function() t.widget:SetVisibility(3) end)
        t.shown = true
    end
    local token = {}
    t.token = token
    -- O timer pede integer; segundos*1000 vem float e estourava "No overload found"
    -- (visto no log de 27/11 no toast do saque). floor obrigatório.
    local ms = math.floor(math.max(0.2, tonumber(seconds) or CONFIG.TOAST.DEFAULT_SECONDS) * 1000)
    -- ExecuteInGameThreadWithDelay(ms, fn): roda no game thread. NUNCA ExecuteWithDelay: o
    -- callback dele roda na thread async do mod, em paralelo com os loops, e corrompia o heap
    -- Lua (crash 2026-11-28 18:22, notes/crash-2026-11-28-1822.md).
    ExecuteInGameThreadWithDelay(ms, function()
        if S.toast and S.toast.token == token then hideToast() end
    end)
    return true
end

---------------------------------------------------------------------------
-- Confirmação compacta no estilo do nativo
--   painel 640 de conteúdo, borda 2px Brand_Grey, fundo preto 0.92,
--   título 28 amarelo MAIÚSCULO, divisor 1px branco 25%, corpo 20 centralizado,
--   dois botões 2px (cinza normal / amarelo selecionado). Setas + Enter; Esc = não.
---------------------------------------------------------------------------
local closeConfirm

local function applyButton(btn, selected)
    if not (btn and valid(btn.outer)) then return end
    pcall(function() btn.outer:SetBrushColor(selected and CONFIG.COLORS.yellow or CONFIG.COLORS.grey) end)
    -- Selecionado: fundo amarelo cheio e texto escuro (amarelo sobre amarelo 15% sumia).
    pcall(function() btn.inner:SetBrushColor(selected and CONFIG.COLORS.yellow or CONFIG.COLORS.transparent) end)
    pcall(function() btn.box:SetContentColorAndOpacity(selected and CONFIG.COLORS.black or CONFIG.COLORS.greyLight) end)
end

local function releaseMove(c)
    if not (c and c.ownMove and c.pcAddr) then return end
    local pc = getPC()
    if pc and addrOf(pc) == c.pcAddr then
        pcall(function() pc:SetIgnoreMoveInput(false) end)
    end
    c.ownMove = false
end

local function buildConfirm(title, body)
    local C = umg()
    if not C then error("classes UMG ausentes") end
    local w, tree, canvas, waddr = newRoot(C, CONFIG.Z_CONFIRM)

    -- Scrim de tela cheia (nativo: Brand_PureBlack_75).
    local scrim = construct(C.border, tree, "Border")
    scrim:SetBrushColor(CONFIG.COLORS.scrim)
    local sslot = canvas:AddChildToCanvas(scrim)
    if valid(sslot) then
        pcall(function()
            sslot:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
            sslot:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        end)
    end

    -- Borda externa de 2px (nativo) + fundo preto.
    local outer = construct(C.border, tree, "Border")
    outer:SetBrushColor(CONFIG.COLORS.grey)
    outer:SetPadding({ Left = 2, Top = 2, Right = 2, Bottom = 2 })
    local inner = construct(C.border, tree, "Border")
    inner:SetBrushColor(CONFIG.COLORS.black92)
    inner:SetPadding({ Left = 40, Top = 28, Right = 40, Bottom = 32 })
    outer:SetContent(inner)
    local pslot = canvas:AddChildToCanvas(outer)
    if valid(pslot) then
        pcall(function()
            pslot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
            pslot:SetAlignment({ X = 0.5, Y = 0.5 })
            pslot:SetAutoSize(true)
            pslot:SetPosition({ X = 0, Y = 0 })
        end)
    end

    local width = construct(C.size, tree, "SizeBox")
    width:SetWidthOverride(CONFIG.CONFIRM.WIDTH)
    inner:SetContent(width)

    local vbox = construct(C.vbox, tree, "VerticalBox")
    width:SetContent(vbox)

    local titleTb, titleBox = textInBox(C, tree, "title", "yellow")
    titleTb:SetJustification(1)
    titleTb:SetAutoWrapText(true)
    setText(titleTb, CONFIG.CONFIRM.UPPER_TITLE and string.upper(title or "") or tostring(title or ""))
    local ts = vbox:AddChildToVerticalBox(titleBox)
    if valid(ts) then ts:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 14 }) end

    local line = construct(C.border, tree, "Border")
    line:SetBrushColor(CONFIG.COLORS.white25)
    local lineSize = construct(C.size, tree, "SizeBox")
    lineSize:SetHeightOverride(1)
    lineSize:SetContent(line)
    local ls = vbox:AddChildToVerticalBox(lineSize)
    if valid(ls) then ls:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 18 }) end

    local bodyTb, bodyBox = textInBox(C, tree, "body", "white")
    bodyTb:SetJustification(1)
    bodyTb:SetAutoWrapText(true)
    setText(bodyTb, tostring(body or ""))
    local bs = vbox:AddChildToVerticalBox(bodyBox)
    if valid(bs) then bs:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 26 }) end

    local row = construct(C.hbox, tree, "HorizontalBox")
    local rs = vbox:AddChildToVerticalBox(row)
    if valid(rs) then rs:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 }) end

    -- Espaçadores com peso 1 centralizam os botões (FSlateChildSize simples, não é brush/fonte).
    local function spacer()
        local b = construct(C.border, tree, "Border")
        b:SetBrushColor(CONFIG.COLORS.transparent)
        local s = row:AddChildToHorizontalBox(b)
        if valid(s) then pcall(function() s:SetSize({ Value = 1, SizeRule = 1 }) end) end
    end

    local function makeButton(label)
        local o = construct(C.border, tree, "Border")
        o:SetPadding({ Left = 2, Top = 2, Right = 2, Bottom = 2 })
        local i = construct(C.border, tree, "Border")
        i:SetPadding({ Left = 28, Top = 10, Right = 28, Bottom = 10 })
        o:SetContent(i)
        local tb, box = textInBox(C, tree, "button", "greyLight")
        tb:SetJustification(1)
        setText(tb, string.upper(label))
        i:SetContent(box)
        local slot = row:AddChildToHorizontalBox(o)
        if valid(slot) then slot:SetPadding({ Left = 8, Top = 0, Right = 8, Bottom = 0 }) end
        return { outer = o, inner = i, box = box, text = tb }
    end

    spacer()
    local yes = makeButton(CONFIG.CONFIRM.YES_TEXT)
    local no = makeButton(CONFIG.CONFIRM.NO_TEXT)
    spacer()

    return { widget = w, canvas = canvas, outer = outer, inner = inner,
             title = titleTb, body = bodyTb, yes = yes, no = no, sel = 1,
             worldAddr = waddr }
end

closeConfirm = function(accepted, reason)
    local c = S.confirm
    if not c then return false end
    S.confirm = nil
    if c.loop then pcall(CancelDelayedAction, c.loop) end
    destroyWidget(c)
    releaseMove(c)
    local fn = accepted and c.onYes or c.onNo
    S.lastConfirm = reason
    if type(fn) == "function" then
        local ok, err = pcall(fn)
        if not ok then log("ERRO no callback da confirmação: " .. tostring(err)) end
    end
    return true
end

local function confirmWatch()
    local c = S.confirm
    if not c then return end
    local w = safeWorld()
    if not w or addrOf(w) ~= c.worldAddr then closeConfirm(false, "mundo trocou"); return end
    if gamePaused() then closeConfirm(false, "jogo pausado"); return end
    if uiModalOpen() then closeConfirm(false, "outro painel abriu"); return end
end

local function startConfirmWatch(c)
    local gen = {}
    c.gen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.CONFIRM.WATCH_MS, function()
        if not S.confirm or S.confirm ~= c or c.gen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        try("vigia da confirmação", confirmWatch)
        return false
    end)
    c.loop = handle
end

--- opts (opcional): { defaultNo = true } abre com NÃO em foco (compras: Enter sozinho não paga).
local function Confirm(title, body, onYes, onNo, opts)
    if not CONFIG.Enabled then return false, "UI desativada" end
    if uiModalOpen() then log("confirmação recusada: outro painel aberto"); return false, "painel aberto" end
    if S.confirm then closeConfirm(false, "substituída") end
    local ok, c = pcall(buildConfirm, title, body)
    if not ok or type(c) ~= "table" then
        log("confirmação indisponível: " .. tostring(c))
        return false, "widget indisponível"
    end
    c.onYes = onYes
    c.onNo = onNo
    -- Move: só bloqueia se ninguém já bloqueou (não pisa no MafiaMenu/outro painel).
    local pc = getPC()
    if CONFIG.CONFIRM.BLOCK_MOVE and pc then
        local okIgn, ignored = pcall(function() return pc:IsMoveInputIgnored() end)
        if okIgn and ignored == false then
            local okSet = pcall(function() pc:SetIgnoreMoveInput(true) end)
            if okSet then c.ownMove = true; c.pcAddr = addrOf(pc) end
        end
    end
    S.confirm = c
    if type(opts) == "table" and opts.defaultNo then c.sel = 2 end
    applyButton(c.yes, c.sel == 1)
    applyButton(c.no, c.sel == 2)
    pcall(function() c.widget:SetVisibility(3) end)
    startConfirmWatch(c)
    log("confirmação aberta: " .. tostring(title))
    return true
end

---------------------------------------------------------------------------
-- Guarda do Esc. As teclas do UE4SS não consomem a entrada: o Esc que fecha um menu de mod
-- também chega ao jogo, que abre o menu de pausa nativo. Quem fecha algo com Esc chama
-- armEscGuard (API: GuardPauseAfterEsc). Durante ESC_GUARD.WINDOW_MS, se o pause nativo
-- abrir, ele é fechado por GoBack() no view model, o mesmo efeito do Esc dentro do pause
-- (verificado ao vivo em 2026-11-28, build 24975580). F12/G não abrem o pause.
-- O presenter (BP_PauseMenuPresenter_C, subobjeto do BP_GameUI_C) é achado com FindFirstOf
-- só no momento da tecla, no máximo uma vez por mundo+HUD, e o cache é conferido pelo
-- endereço do mundo e do HUD antes de tocar no objeto. O view model é novo a cada abertura
-- e é lido do presenter na hora. Esc sem menu de mod aberto não arma nada.
---------------------------------------------------------------------------
local ESC_GUARD = { WINDOW_MS = 700, POLL_MS = 50 }

local function hudAddr()
    local pc = getPC()
    if not pc then return nil end
    local ok, hud = pcall(function() return pc:GetHUD() end)
    if not ok then return nil end
    return addrOf(hud)
end

local function pausePresenter(waddr, haddr)
    local c = S.pauseUI
    if type(c) == "table" and c.worldAddr == waddr and c.hudAddr == haddr
        and valid(c.obj) and addrOf(c.obj) == c.addr then
        return c.obj
    end
    S.pauseUI = nil
    local ok, p = pcall(FindFirstOf, "PauseMenuPresenter")
    if not (ok and valid(p)) then return nil end
    local okO, outer = pcall(function() return p:GetOuter() end)
    if not (okO and addrOf(outer) == haddr) then return nil end -- de outro HUD: não usa
    S.pauseUI = { obj = p, addr = addrOf(p), worldAddr = waddr, hudAddr = haddr }
    return p
end

-- Uma checagem do guarda. true = terminou (fechou o pause, janela acabou ou contexto mudou).
local function escGuardPoll(g)
    if S.escGuard ~= g then return true end
    g.ticks = g.ticks + 1
    if addrOf(safeWorld()) ~= g.worldAddr or hudAddr() ~= g.hudAddr then
        S.escGuard = nil
        return true
    end
    local p = g.presenter
    if not (valid(p) and addrOf(p) == g.presenterAddr) then S.escGuard = nil; return true end
    if p.bIsOpened == true then
        local vm = p.BaseViewModel
        if valid(vm) then
            vm:GoBack()
            S.escGuard = nil
            log("pause nativo fechado (Esc do " .. tostring(g.reason) .. ", "
                .. tostring(g.ticks * ESC_GUARD.POLL_MS) .. " ms)")
            return true
        end
    end
    if g.ticks * ESC_GUARD.POLL_MS >= ESC_GUARD.WINDOW_MS then S.escGuard = nil; return true end
    return false
end

local function armEscGuard(reason)
    local waddr = addrOf(safeWorld())
    local haddr = hudAddr()
    if not (waddr and haddr) then return false end
    local p = pausePresenter(waddr, haddr)
    if not p then log("guarda do Esc sem presenter do pause"); return false end
    local g = { reason = reason or "?", ticks = 0, worldAddr = waddr, hudAddr = haddr,
                presenter = p, presenterAddr = addrOf(p) }
    S.escGuard = g -- substitui um guarda anterior (o loop dele para sozinho)
    local handle
    handle = LoopInGameThreadWithDelay(ESC_GUARD.POLL_MS, function()
        local ok, done = pcall(escGuardPoll, g)
        if not ok then
            log("ERRO no guarda do Esc: " .. tostring(done))
            if S.escGuard == g then S.escGuard = nil end
            done = true
        end
        if done and handle then pcall(CancelDelayedAction, handle) end
        return done == true
    end)
    return true
end

local function confirmKey(name)
    local c = S.confirm
    if not c then return end
    if name == "left" or name == "right" then
        c.sel = (c.sel == 1) and 2 or 1
        applyButton(c.yes, c.sel == 1)
        applyButton(c.no, c.sel == 2)
    elseif name == "enter" then
        closeConfirm(c.sel == 1, "enter")
    elseif name == "esc" then
        closeConfirm(false, "esc")
        armEscGuard("confirmação")
    end
end

---------------------------------------------------------------------------
-- CarSelector: tela cheia no estilo da garagem nativa (ui-ref-native-garage-cars-list.png).
--   Título amarelo no alto à esquerda + fio até o saldo (losango + valor) à direita; abas entre
--   as teclas A/D; lista "CARROS n/m" com divisor, item focado amarelo e sublinhado, barra de
--   rolagem fina e a última linha em degradê; coluna direita com marca, linhas rótulo/valor,
--   divisor e barras de 5 segmentos (cheio branco, marcador amarelo); fio no rodapé e dicas de
--   tecla à direita (caixinha branca + rótulo em MAIÚSCULO).
-- Dados (spec) são só tabelas Lua; o componente nunca guarda UObject do chamador. A câmera é um
-- CameraActor nosso apontado para spec/SetSubject ({X,Y,Z,Yaw}); C alterna ângulos, V esconde a
-- UI (visão livre). Entrada do jogo bloqueada (move/olhar + DisableInput no pawn) enquanto aberto.
---------------------------------------------------------------------------
local CSC = CONFIG.CAR_SELECTOR
local csClose -- forward

local function csAtan2(y, x)
    if math.atan2 then return math.atan2(y, x) end
    return math.atan(y, x)
end

local function csLookRotation(from, to)
    local dx, dy, dz = to.X - from.X, to.Y - from.Y, to.Z - from.Z
    local flat = math.sqrt(dx * dx + dy * dy)
    return { Pitch = math.deg(csAtan2(dz, flat)), Yaw = math.deg(csAtan2(dy, dx)), Roll = 0 }
end

-- Cor da paleta com outro alfa (cópia; a paleta não muda).
local function csAlpha(key, a)
    local c = CONFIG.COLORS[key] or CONFIG.COLORS.pureBlack
    return { R = c.R, G = c.G, B = c.B, A = a }
end

local function csVis(widget, on, hidden)
    if not valid(widget) then return end
    pcall(function() widget:SetVisibility(on and 3 or (hidden and 2 or 1)) end)
end

local function csColor(box, key)
    if valid(box) then pcall(function() box:SetContentColorAndOpacity(CONFIG.COLORS[key] or CONFIG.COLORS.white) end) end
end

-- Slot de canvas com âncora num canto. right = âncora à direita (x medido numa tela de 1920).
local function csSlot(canvas, child, x, y, ax, ay, w, h, right)
    local slot = canvas:AddChildToCanvas(child)
    if not valid(slot) then return nil end
    local anchorX = right and 1 or 0
    pcall(function() slot:SetAnchors({ Minimum = { X = anchorX, Y = 0 }, Maximum = { X = anchorX, Y = 0 } }) end)
    pcall(function() slot:SetAlignment({ X = ax or 0, Y = ay or 0 }) end)
    if w and h then
        pcall(function() slot:SetAutoSize(false) end)
        pcall(function() slot:SetSize({ X = w, Y = h }) end)
    else
        pcall(function() slot:SetAutoSize(true) end)
    end
    pcall(function() slot:SetPosition({ X = right and (x - 1920) or x, Y = y }) end)
    return slot
end

local function csFill(canvas, child)
    local slot = canvas:AddChildToCanvas(child)
    if valid(slot) then
        pcall(function()
            slot:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
            slot:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        end)
    end
    return slot
end

-- Fio horizontal de 1px esticado entre margens (acompanha a largura da tela).
local function csHLine(C, tree, canvas, left, right, y, key)
    local b = construct(C.border, tree, "Border")
    b:SetBrushColor(CONFIG.COLORS[key or "white25"])
    local slot = canvas:AddChildToCanvas(b)
    if valid(slot) then
        pcall(function()
            slot:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 0 } })
            slot:SetOffsets({ Left = left, Top = y, Right = right, Bottom = 1 })
        end)
    end
    return b
end

local function csRect(C, tree, canvas, key, x, y, w, h, right)
    local b = construct(C.border, tree, "Border")
    b:SetBrushColor(CONFIG.COLORS[key] or CONFIG.COLORS.transparent)
    return b, csSlot(canvas, b, x, y, 0, 0, w, h, right)
end

local function csText(C, tree, canvas, kind, key, x, y, ax, ay, right)
    local tb, box = textInBox(C, tree, kind, key)
    return { tb = tb, box = box, slot = csSlot(canvas, box, x, y, ax, ay, nil, nil, right) }
end

-- Texto + sublinhado de 2px (largura do texto: a VerticalBox tem o tamanho do filho maior).
local function csUnderlined(C, tree, kind, key)
    local vb = construct(C.vbox, tree, "VerticalBox")
    local tb, box = textInBox(C, tree, kind, key)
    vb:AddChildToVerticalBox(box)
    local ul = construct(C.border, tree, "Border")
    ul:SetBrushColor(CONFIG.COLORS.yellow)
    local us = construct(C.size, tree, "SizeBox")
    us:SetHeightOverride(2)
    us:SetContent(ul)
    local s = vb:AddChildToVerticalBox(us)
    if valid(s) then pcall(function() s:SetPadding({ Left = 0, Top = 4, Right = 0, Bottom = 0 }) end) end
    csVis(us, false, true)
    return { root = vb, tb = tb, box = box, line = us }
end

-- Tecla como no rodapé nativo: caixinha branca com a letra escura.
local function csKeycap(C, tree, text)
    local cap = construct(C.border, tree, "Border")
    cap:SetBrushColor(CONFIG.COLORS.white)
    cap:SetPadding({ Left = 7, Top = 0, Right = 7, Bottom = 0 })
    pcall(function() cap:SetHorizontalAlignment(2) end)
    pcall(function() cap:SetVerticalAlignment(2) end)
    local tb, box = textInBox(C, tree, "keycap", "pureBlack")
    tb:SetJustification(1)
    setText(tb, text)
    cap:SetContent(box)
    local sz = construct(C.size, tree, "SizeBox")
    pcall(function() sz:SetMinDesiredWidth(CSC.KEYCAP) end)
    sz:SetHeightOverride(CSC.KEYCAP)
    sz:SetContent(cap)
    return sz, tb
end

-- Losango (quadrado girado 45°) para o saldo e o marcador das barras.
local function csDiamond(C, tree, key, size)
    local b = construct(C.border, tree, "Border")
    b:SetBrushColor(CONFIG.COLORS[key or "white"])
    local sz = construct(C.size, tree, "SizeBox")
    sz:SetWidthOverride(size)
    sz:SetHeightOverride(size)
    sz:SetContent(b)
    pcall(function() sz:SetRenderTransformAngle(45) end)
    return sz
end

local function csHAdd(hbox, child, padL, padR, fill)
    local s = hbox:AddChildToHorizontalBox(child)
    if valid(s) then
        pcall(function() s:SetPadding({ Left = padL or 0, Top = 0, Right = padR or 0, Bottom = 0 }) end)
        pcall(function() s:SetVerticalAlignment(2) end)
        if fill then pcall(function() s:SetSize({ Value = 1, SizeRule = 1 }) end) end
    end
    return s
end

local function csVAdd(vbox, child, padT, padB)
    local s = vbox:AddChildToVerticalBox(child)
    if valid(s) then pcall(function() s:SetPadding({ Left = 0, Top = padT or 0, Right = 0, Bottom = padB or 0 }) end) end
    return s
end

-- Losango vazado de "equipado" (aba ESTILOS nativa): contorno + ponto central, girado 45°.
local function csDiamondOutline(C, tree, size)
    local outer = construct(C.border, tree, "Border")
    outer:SetBrushColor(CONFIG.COLORS.yellow)
    outer:SetPadding({ Left = 2, Top = 2, Right = 2, Bottom = 2 })
    local inner = construct(C.border, tree, "Border")
    inner:SetBrushColor(CONFIG.COLORS.pureBlack)
    inner:SetPadding({ Left = 3, Top = 3, Right = 3, Bottom = 3 })
    local dot = construct(C.border, tree, "Border")
    dot:SetBrushColor(CONFIG.COLORS.yellow)
    inner:SetContent(dot)
    outer:SetContent(inner)
    local sz = construct(C.size, tree, "SizeBox")
    sz:SetWidthOverride(size)
    sz:SetHeightOverride(size)
    sz:SetContent(outer)
    pcall(function() sz:SetRenderTransformAngle(45) end)
    return { root = sz, outer = outer, dot = dot }
end

local function csBuild(spec)
    local C = umg()
    if not C then error("classes UMG ausentes") end
    spec = type(spec) == "table" and spec or {}
    local listRight = tonumber(spec.listRight) or CSC.LIST_RIGHT
    local w, tree, root, waddr = newRoot(C, CSC.Z)
    local u = { widget = w, worldAddr = waddr }

    u.bg = construct(C.border, tree, "Border")
    csFill(root, u.bg)
    -- Centro sem carro: nome grande (variante "sem prévia"). Fica atrás das colunas.
    u.name = csText(C, tree, root, "display", "white", 960, 500, 0.5, 0.5)
    u.nameSub = csText(C, tree, root, "body", "greyLight", 960, 562, 0.5, 0.5)

    u.main = construct(C.canvas, tree, "CanvasPanel")
    csFill(root, u.main)
    local m = u.main
    -- Degradê lateral: N faixas ancoradas na borda, cada uma mais estreita; o alfa acumulado
    -- cresce para a borda (1 - (1-a)^k) sem corte duro no meio da tela.
    local steps = CSC.SHADE_STEPS
    local a = 1 - (1 - CSC.SHADE_EDGE_A) ^ (1 / steps)
    for k = 1, steps do
        local wk = math.floor(CSC.SHADE_W * k / steps)
        for _, right in ipairs({ false, true }) do
            local b = construct(C.border, tree, "Border")
            b:SetBrushColor(csAlpha(CSC.COLUMN, a))
            csSlot(m, b, right and (1920 - wk) or 0, 0, 0, 0, wk, 1080, right)
        end
    end

    -- Cabeçalho
    u.title = csText(C, tree, m, "screenTitle", "yellow", CSC.X_LEFT, CSC.Y_TITLE, 0, 0.5)
    csHLine(C, tree, m, CSC.TITLE_LINE_LEFT, CSC.TITLE_LINE_RIGHT, CSC.Y_TITLE, "white25")
    local bal = construct(C.hbox, tree, "HorizontalBox")
    csHAdd(bal, csDiamond(C, tree, "white", 13), 0, 16)
    local balTb, balBox = textInBox(C, tree, "body", "white")
    csHAdd(bal, balBox)
    csSlot(m, bal, CSC.X_RIGHT, CSC.Y_TITLE, 1, 0.5, nil, nil, true)
    u.balRow, u.bal = bal, balTb

    -- Abas: [A] aba aba ... [D]
    local tabs = construct(C.hbox, tree, "HorizontalBox")
    u.keyA = csKeycap(C, tree, "A")
    csHAdd(tabs, u.keyA, 10, 10)
    local prevTb, prevBox = textInBox(C, tree, "body", "greyMedium")
    setText(prevTb, "‹")
    csHAdd(tabs, prevBox, 0, 0)
    u.tabPrev = prevBox
    u.tabs = {}
    for i = 1, CSC.MAX_TABS do
        local t = csUnderlined(C, tree, "body", "white")
        csHAdd(tabs, t.root, CSC.TAB_PAD, CSC.TAB_PAD)
        u.tabs[i] = t
    end
    local nextTb, nextBox = textInBox(C, tree, "body", "greyMedium")
    setText(nextTb, "›")
    csHAdd(tabs, nextBox, 0, 0)
    u.tabNext = nextBox
    u.keyD = csKeycap(C, tree, "D")
    csHAdd(tabs, u.keyD, 10, 0)
    csSlot(m, tabs, CSC.X_LEFT, CSC.Y_TABS, 0, 0.5)

    -- Lista. Cada linha: [amostra de cor] + texto sublinhado; losango de equipado à esquerda;
    -- à direita selo (texto) ou preço (losango + valor, como a lista de compra nativa).
    u.listRight = listRight
    u.listTitle = csText(C, tree, m, "body", "white", CSC.X_LEFT, CSC.Y_LIST_HEAD, 0, 0.5)
    u.listCount = csText(C, tree, m, "body", "white", listRight, CSC.Y_LIST_HEAD, 1, 0.5)
    csRect(C, tree, m, "white25", CSC.X_LEFT, CSC.Y_LIST_LINE, listRight - CSC.X_LEFT, 1)
    u.rows = {}
    for r = 1, CSC.VISIBLE do
        local y = CSC.Y_ITEMS_TOP + (r - 1) * CSC.ROW_STEP
        local h = construct(C.hbox, tree, "HorizontalBox")
        local swOuter = construct(C.border, tree, "Border")
        swOuter:SetBrushColor(CONFIG.COLORS.white25)
        swOuter:SetPadding({ Left = 1, Top = 1, Right = 1, Bottom = 1 })
        local swInner = construct(C.border, tree, "Border")
        swOuter:SetContent(swInner)
        local swSize = construct(C.size, tree, "SizeBox")
        swSize:SetWidthOverride(CSC.SWATCH)
        swSize:SetHeightOverride(CSC.SWATCH)
        swSize:SetContent(swOuter)
        local ss = h:AddChildToHorizontalBox(swSize)
        if valid(ss) then
            pcall(function() ss:SetPadding({ Left = 0, Top = 6, Right = 14, Bottom = 0 }) end)
            pcall(function() ss:SetVerticalAlignment(0) end)
        end
        local row = csUnderlined(C, tree, "item", "white")
        h:AddChildToHorizontalBox(row.root)
        csSlot(m, h, CSC.ITEM_X, y, 0, 0)
        csVis(swSize, false)
        row.hbox, row.swatch, row.swatchInner = h, swSize, swInner
        row.mark = csDiamondOutline(C, tree, CSC.MARK)
        csSlot(m, row.mark.root, CSC.X_LEFT + 12, y + 16, 0.5, 0.5)
        csVis(row.mark.root, false, true)
        row.badge = csText(C, tree, m, "option", "greyLight", listRight, y + 15, 1, 0.5)
        local ph = construct(C.hbox, tree, "HorizontalBox")
        local pd = construct(C.border, tree, "Border")
        pd:SetBrushColor(CONFIG.COLORS.white)
        local pdz = construct(C.size, tree, "SizeBox")
        pdz:SetWidthOverride(10)
        pdz:SetHeightOverride(10)
        pdz:SetContent(pd)
        pcall(function() pdz:SetRenderTransformAngle(45) end)
        csHAdd(ph, pdz, 0, 12)
        local pt, pbox = textInBox(C, tree, "body", "white")
        csHAdd(ph, pbox)
        csSlot(m, ph, listRight, y + 15, 1, 0.5)
        csVis(ph, false)
        row.price = { root = ph, diamond = pd, tb = pt, box = pbox }
        u.rows[r] = row
    end
    local scrollX = listRight + (CSC.SCROLL_X - CSC.LIST_RIGHT)
    u.scrollX = scrollX
    u.track = csRect(C, tree, m, "white25", scrollX, CSC.SCROLL_TOP, 2, CSC.SCROLL_H)
    u.thumb, u.thumbSlot = csRect(C, tree, m, "greyLight", scrollX - 3, CSC.SCROLL_TOP, 8, CSC.SCROLL_MIN)

    -- Coluna direita
    u.brand = csText(C, tree, m, "brand", "white", CSC.BRAND_X, CSC.Y_BRAND, 0.5, 0.5, true)
    local col = construct(C.vbox, tree, "VerticalBox")
    local colSize = construct(C.size, tree, "SizeBox")
    colSize:SetWidthOverride(CSC.STATS_W)
    colSize:SetContent(col)
    csSlot(m, colSize, CSC.STATS_X, CSC.Y_STATS, 0, 0, nil, nil, true)
    u.stats = {}
    for i = 1, CSC.MAX_ROWS do
        local h = construct(C.hbox, tree, "HorizontalBox")
        local lt, lb = textInBox(C, tree, "body", "white")
        local vt, vbx = textInBox(C, tree, "body", "white")
        vt:SetJustification(2)
        csHAdd(h, lb, 0, 12, true)
        csHAdd(h, vbx)
        local hs = construct(C.size, tree, "SizeBox")
        hs:SetHeightOverride(CSC.STAT_ROW_H)
        hs:SetContent(h)
        csVAdd(col, hs)
        u.stats[i] = { root = hs, label = lt, value = vt }
    end
    local divB = construct(C.border, tree, "Border")
    divB:SetBrushColor(CONFIG.COLORS.white25)
    local div = construct(C.size, tree, "SizeBox")
    div:SetHeightOverride(1)
    div:SetContent(divB)
    csVAdd(col, div, 14, 28)
    u.div = div
    u.bars = {}
    for i = 1, CSC.MAX_BARS do
        local vb = construct(C.vbox, tree, "VerticalBox")
        local lt, lb = textInBox(C, tree, "body", "white")
        csVAdd(vb, lb, 0, 8)
        -- Linha do marcador: espaçador de largura variável + losango amarelo.
        local mrow = construct(C.hbox, tree, "HorizontalBox")
        local spacer = construct(C.size, tree, "SizeBox")
        spacer:SetWidthOverride(0)
        spacer:SetHeightOverride(CSC.MARKER)
        csHAdd(mrow, spacer)
        local marker = csDiamond(C, tree, "yellow", CSC.MARKER - 2)
        csHAdd(mrow, marker)
        csVAdd(vb, mrow, 0, 3)
        local srow = construct(C.hbox, tree, "HorizontalBox")
        local segs = {}
        for k = 1, CSC.SEGMENTS do
            local outer = construct(C.border, tree, "Border")
            outer:SetPadding({ Left = 1, Top = 1, Right = 1, Bottom = 1 })
            local inner = construct(C.border, tree, "Border")
            outer:SetContent(inner)
            local sz = construct(C.size, tree, "SizeBox")
            sz:SetWidthOverride(CSC.SEG_W)
            sz:SetHeightOverride(CSC.SEG_H)
            sz:SetContent(outer)
            csHAdd(srow, sz, 0, k < CSC.SEGMENTS and CSC.SEG_GAP or 0)
            segs[k] = { outer = outer, inner = inner, size = sz }
        end
        csVAdd(vb, srow, 0, 0)
        csVAdd(col, vb, 0, 22)
        u.bars[i] = { root = vb, label = lt, spacer = spacer, marker = marker, segs = segs }
    end

    csHLine(C, tree, m, CSC.X_LEFT, 1920 - CSC.X_RIGHT, CSC.Y_FOOTER_LINE, "white25")

    -- Rodapé (fora do canvas principal: continua na visão livre) e mensagem à esquerda.
    u.message = csText(C, tree, root, "hint", "greyLight", CSC.X_LEFT, CSC.Y_FOOTER, 0, 0.5)
    local foot = construct(C.hbox, tree, "HorizontalBox")
    u.actions = {}
    for k = 1, CSC.MAX_ACTIONS do
        local h = construct(C.hbox, tree, "HorizontalBox")
        local cap, capTb = csKeycap(C, tree, "")
        csHAdd(h, cap)
        local lt, lb = textInBox(C, tree, "body", "white")
        csHAdd(h, lb, 12, 0)
        csHAdd(foot, h, k > 1 and CSC.ACTION_GAP or 0, 0)
        u.actions[k] = { root = h, key = capTb, label = lt, box = lb }
    end
    csSlot(root, foot, CSC.X_RIGHT, CSC.Y_FOOTER, 1, 0.5, nil, nil, true)
    return u
end

local function csTab(cs) return cs.spec.tabs[cs.tab] or {} end
local function csItems(cs) local t = csTab(cs); return type(t.items) == "table" and t.items or {} end

local function csClampSel(cs)
    local n = #csItems(cs)
    local s = tonumber(cs.sel[cs.tab]) or 1
    s = math.max(1, math.min(s, math.max(n, 1)))
    cs.sel[cs.tab] = s
    local first = cs.first[cs.tab] or 1
    if s < first then first = s end
    if n > CSC.VISIBLE and s > first + CSC.VISIBLE - 2 then first = s - (CSC.VISIBLE - 2) end
    first = math.max(1, math.min(first, math.max(1, n - CSC.VISIBLE + 1)))
    cs.first[cs.tab] = first
    return s, first, n
end

local function csDefaultFullActions(cs)
    local out = {}
    for _, a in ipairs(cs.spec.actions or {}) do
        if a.id == "camera" then out[#out + 1] = a end
        if a.id == "view" then out[#out + 1] = { id = "view", key = a.key or "V", label = CSC.BACK_TEXT } end
    end
    return out
end

local function csRender()
    local cs = S.cs
    if not cs then return end
    local u, spec = cs.ui, cs.spec
    csVis(u.main, not cs.full)
    local solid = spec.background == "solid"
    pcall(function() u.bg:SetBrushColor(CONFIG.COLORS[solid and "pureBlack" or (cs.full and "transparent" or CSC.VEIL)]) end)
    setText(u.title.tb, string.upper(tostring(spec.title or "")))
    if spec.balance ~= nil then
        setText(u.bal, tostring(spec.balance)); csVis(u.balRow, true)
    else
        csVis(u.balRow, false)
    end

    local tabs = spec.tabs or {}
    -- Janela de abas: anda só quando a aba atual sai dela (não pula a cada troca).
    local nt = #tabs
    local win = math.max(1, math.min(math.floor(tonumber(spec.tabWindow) or CSC.TAB_WINDOW), CSC.MAX_TABS))
    local tf = cs.tabFirst or 1
    if cs.tab < tf then tf = cs.tab end
    if cs.tab > tf + win - 1 then tf = cs.tab - win + 1 end
    tf = math.max(1, math.min(tf, math.max(1, nt - win + 1)))
    cs.tabFirst = tf
    for i = 1, CSC.MAX_TABS do
        local ti = tf + i - 1
        local t, w = (i <= win) and tabs[ti] or nil, u.tabs[i]
        if t then
            setText(w.tb, string.upper(tostring(t.label or "")))
            csColor(w.box, ti == cs.tab and "yellow" or "white")
            csVis(w.line, ti == cs.tab, true)
            csVis(w.root, true)
        else
            csVis(w.root, false)
        end
    end
    local windowed = nt > win
    csVis(u.tabPrev, windowed and tf > 1, windowed)
    csVis(u.tabNext, windowed and tf + win - 1 < nt, windowed)
    csVis(u.keyA, nt > 1)
    csVis(u.keyD, nt > 1)

    local tab = csTab(cs)
    local items = csItems(cs)
    local sel, first, n = csClampSel(cs)
    setText(u.listTitle.tb, string.upper(tostring(tab.listTitle or tab.label or "")))
    if tab.countFormat == "position" then
        setText(u.listCount.tb, n > 0 and (tostring(sel) .. "/" .. tostring(n)) or "0/0")
    else
        setText(u.listCount.tb, tostring(tab.count or n))
    end
    local titleMax = tonumber(spec.titleMax) or CSC.TITLE_MAX
    local titleMaxSide = tonumber(spec.titleMaxBadge) or CSC.TITLE_MAX_BADGE
    for r = 1, CSC.VISIBLE do
        local row, idx = u.rows[r], first + r - 1
        local it = items[idx]
        if it then
            local focused = idx == sel
            local title = tostring(it.title or "")
            local max = (it.badge or it.price ~= nil) and titleMaxSide or titleMax
            if #title > max then
                -- corta sem partir um caractere UTF-8 (bytes de continuação 0x80..0xBF)
                local cut = max - 3
                while cut > 1 do
                    local b = title:byte(cut + 1)
                    if not b or b < 128 or b >= 192 then break end
                    cut = cut - 1
                end
                title = title:sub(1, cut):gsub("%s+$", "") .. "..."
            end
            setText(row.tb, title)
            csColor(row.box, focused and "yellow" or (it.enabled == false and "greyMedium" or "white"))
            csVis(row.line, focused, true)
            setText(row.badge.tb, it.badge and string.upper(tostring(it.badge)) or "")
            csColor(row.badge.box, it.badgeColor or "greyLight")
            local sw = type(it.swatch) == "table" and it.swatch or nil
            if sw then
                pcall(function() row.swatchInner:SetBrushColor({ R = sw.R or 0, G = sw.G or 0, B = sw.B or 0, A = sw.A or 1 }) end)
            end
            csVis(row.swatch, sw ~= nil)
            local markKey = focused and "yellow" or "white"
            if it.equipped then
                pcall(function() row.mark.outer:SetBrushColor(CONFIG.COLORS[markKey]) end)
                pcall(function() row.mark.dot:SetBrushColor(CONFIG.COLORS[markKey]) end)
            end
            local showPrice = it.price ~= nil and not it.badge
            if showPrice then
                local pk = it.priceColor or (focused and "yellow" or "white")
                setText(row.price.tb, tostring(it.price))
                csColor(row.price.box, pk)
                pcall(function() row.price.diamond:SetBrushColor(CONFIG.COLORS[pk] or CONFIG.COLORS.white) end)
            end
            local fade = (r == CSC.VISIBLE and idx < n) and CSC.FADE_OPACITY or 1
            for _, wdg in ipairs({ row.hbox, row.badge.box, row.price.root, row.mark.root }) do
                pcall(function() wdg:SetRenderOpacity(fade) end)
            end
            csVis(row.hbox, true); csVis(row.badge.box, it.badge ~= nil)
            csVis(row.price.root, showPrice); csVis(row.mark.root, it.equipped == true, true)
        elseif r == 1 and n == 0 then
            setText(row.tb, tostring(tab.emptyText or ""))
            csColor(row.box, "greyMedium")
            csVis(row.line, false, true)
            csVis(row.swatch, false)
            pcall(function() row.hbox:SetRenderOpacity(1) end)
            csVis(row.hbox, true); csVis(row.badge.box, false)
            csVis(row.price.root, false); csVis(row.mark.root, false, true)
        else
            csVis(row.hbox, false); csVis(row.badge.box, false)
            csVis(row.price.root, false); csVis(row.mark.root, false, true)
        end
    end
    if n > CSC.VISIBLE then
        local h = math.max(CSC.SCROLL_MIN, math.floor(CSC.SCROLL_H * CSC.VISIBLE / n))
        local y = CSC.SCROLL_TOP + math.floor((CSC.SCROLL_H - h) * (first - 1) / (n - CSC.VISIBLE))
        pcall(function() u.thumbSlot:SetPosition({ X = u.scrollX - 3, Y = y }) end)
        pcall(function() u.thumbSlot:SetSize({ X = 8, Y = h }) end)
        csVis(u.thumb, true); csVis(u.track, true)
    else
        csVis(u.thumb, false); csVis(u.track, false)
    end

    local it = items[sel]
    local d = (it and type(it.detail) == "table") and it.detail or {}
    setText(u.brand.tb, d.brand and string.upper(tostring(d.brand)) or "")
    local rows, bars = d.rows or {}, d.bars or {}
    for i = 1, CSC.MAX_ROWS do
        local w, r = u.stats[i], rows[i]
        if r then
            setText(w.label, string.upper(tostring(r.label or "")))
            setText(w.value, tostring(r.value or ""))
            csVis(w.root, true)
        else
            csVis(w.root, false)
        end
    end
    csVis(u.div, #rows > 0 and #bars > 0)
    for i = 1, CSC.MAX_BARS do
        local w, b = u.bars[i], bars[i]
        if b then
            setText(w.label, string.upper(tostring(b.label or "")))
            -- steps: quantos segmentos (níveis reais do item; padrão SEGMENTS), mesma largura total.
            -- after: valor depois da compra; ganho em amarelo, perda em vermelho, marcador no "depois".
            local nseg = math.max(1, math.min(CSC.SEGMENTS, math.floor(tonumber(b.steps) or CSC.SEGMENTS)))
            local total = CSC.SEGMENTS * CSC.SEG_W + (CSC.SEGMENTS - 1) * CSC.SEG_GAP
            local segW = math.floor((total - (nseg - 1) * CSC.SEG_GAP) / nseg)
            local v = math.max(0, math.min(1, tonumber(b.value) or 0))
            local filled = math.floor(v * nseg + 0.5)
            local after = filled
            if b.after ~= nil then after = math.floor(math.max(0, math.min(1, tonumber(b.after) or 0)) * nseg + 0.5) end
            for k, seg in ipairs(w.segs) do
                if k > nseg then
                    csVis(seg.size, false)
                else
                    csVis(seg.size, true)
                    pcall(function() seg.size:SetWidthOverride(segW) end)
                    local outerC, innerC
                    if k <= math.min(filled, after) then
                        outerC, innerC = CONFIG.COLORS.white, CONFIG.COLORS.white
                    elseif k <= filled then
                        outerC, innerC = CONFIG.COLORS.red, csAlpha("red", 0.35)
                    elseif k <= after then
                        outerC, innerC = CONFIG.COLORS.yellow, CONFIG.COLORS.yellow
                    else
                        outerC, innerC = CONFIG.COLORS.grey, csAlpha(CSC.COLUMN, CSC.SEG_EMPTY_A)
                    end
                    pcall(function() seg.outer:SetBrushColor(outerC) end)
                    pcall(function() seg.inner:SetBrushColor(innerC) end)
                end
            end
            local mk = b.marker ~= nil and math.max(0, math.min(1, tonumber(b.marker) or 0)) or (after / nseg)
            local mx = math.floor(mk * nseg * (segW + CSC.SEG_GAP) - CSC.SEG_GAP / 2 - CSC.MARKER / 2)
            pcall(function() w.spacer:SetWidthOverride(math.max(0, mx)) end)
            csVis(w.marker, mk > 0, true)
            csVis(w.root, true)
        else
            csVis(w.root, false)
        end
    end

    -- Centro: só na variante sem carro (fundo sólido).
    local showName = solid and not cs.full and it ~= nil
    setText(u.name.tb, showName and tostring(it.title or "") or "")
    setText(u.nameSub.tb, showName and tostring(it.subtitle or "") or "")

    local acts = cs.full and (spec.fullViewActions or csDefaultFullActions(cs)) or (spec.actions or {})
    for k = 1, CSC.MAX_ACTIONS do
        local w, a = u.actions[k], acts[k]
        if a then
            local label = a.label
            local enabled = true
            if a.id == "primary" then
                label = (it and it.primaryLabel) or label
                enabled = it ~= nil and it.enabled ~= false
            end
            setText(w.key, tostring(a.key or ""))
            setText(w.label, string.upper(tostring(label or "")))
            csColor(w.box, enabled and "white" or "grey")
            csVis(w.root, true)
        else
            csVis(w.root, false)
        end
    end
    -- Visão livre (V) esconde toda a UI menos as teclas, inclusive o aviso do rodapé
    -- ("Compra cancelada", "Vale por esta sessão..."); a mensagem volta ao sair da visão livre.
    setText(u.message.tb, cs.full and "" or tostring(spec.message or ""))
    csColor(u.message.box, spec.messageColor or "greyLight")
end

local function csCall(cs, name, ...)
    local fn = cs.spec[name]
    if type(fn) ~= "function" then return nil end
    local ok, r = pcall(fn, ...)
    if not ok then log("ERRO no callback " .. name .. " do seletor: " .. tostring(r)) end
    return r
end

-- Avisa o chamador do item focado (uma vez por mudança de aba/item).
local function csFocus(cs)
    local tab = csTab(cs)
    local idx = cs.sel[cs.tab] or 1
    local it = csItems(cs)[idx]
    local key = tostring(tab.id or cs.tab) .. "|" .. tostring(it and (it.id or idx) or "-")
    if key == cs.focusKey then return end
    cs.focusKey = key
    csCall(cs, "onFocus", it, idx, tab.id)
end

---------------------------------------------------------------------------
-- Câmera do CarSelector (CameraActor nosso; mesmo caminho do bodyshop, provado em 27/11)
---------------------------------------------------------------------------
local function csCamAlive(cam)
    return type(cam) == "table" and valid(cam.obj) and addrOf(cam.obj) == cam.addr
end

local function csCameraApply(cs, blend)
    local sub = cs.subject
    if not sub then return false end
    local preset = CSC.CAMERAS[cs.camIdx] or CSC.CAMERAS[1]
    local yaw = math.rad((tonumber(sub.Yaw) or 0) + preset.yaw)
    local center = { X = sub.X, Y = sub.Y, Z = sub.Z + CSC.LOOK_Z }
    local l = { X = center.X + math.cos(yaw) * preset.dist, Y = center.Y + math.sin(yaw) * preset.dist,
                Z = center.Z + preset.height }
    local rot = csLookRotation(l, center)
    local cam = cs.cam
    if not csCamAlive(cam) then
        local w, cls = safeWorld(), class("/Script/Engine.CameraActor")
        if not (w and valid(cls)) then return false end
        local ok, obj = pcall(function() return w:SpawnActor(cls, l, rot) end)
        if not (ok and valid(obj)) then log("seletor: câmera não criada"); return false end
        cam = { obj = obj, addr = addrOf(obj) }
        cs.cam = cam
        blend = CSC.CAMERA_BLEND_S
    else
        pcall(function() cam.obj:K2_SetActorLocation(l, false, {}, true) end)
        pcall(function() cam.obj:K2_SetActorRotation(rot, true) end)
    end
    pcall(function() cam.obj.CameraComponent:SetFieldOfView(preset.fov or 50) end)
    local pc = getPC()
    if pc then
        local okV = pcall(function() pc:SetViewTargetWithBlend(cam.obj, blend or 0, 4, 0.5, false) end)
        if not okV then log("seletor: view target recusado") end
    end
    cs.viewMiss = 0
    return true
end

-- Devolve a câmera ao jogador e destrói a nossa depois do blend (o camera manager ainda pode
-- estar usando o ator). Só toca em objetos do mesmo mundo, conferidos por endereço.
local function csCameraStop(cs)
    local cam = cs.cam
    cs.cam = nil
    if type(cam) ~= "table" then return end
    local pc, pawn = getPC(), UEHelpers.GetPlayer()
    local function onCam(p)
        local t = nil
        pcall(function() t = p:GetViewTarget() end)
        return t == nil or not valid(t) or addrOf(t) == cam.addr
    end
    if pc and valid(pawn) and onCam(pc) then
        pcall(function() pc:SetViewTargetWithBlend(pawn, CSC.CAMERA_BLEND_S, 4, 0.5, false) end)
    end
    local waddr, tries = cs.worldAddr, 0
    local function destroyLater()
        tries = tries + 1
        if addrOf(safeWorld()) ~= waddr then return end
        if not csCamAlive(cam) then return end
        local pc2, pawn2 = getPC(), UEHelpers.GetPlayer()
        if pc2 and valid(pawn2) and onCam(pc2) then
            pcall(function() pc2:SetViewTargetWithBlend(pawn2, 0, 0, 0, false) end)
            if tries <= 10 then ExecuteInGameThreadWithDelay(200, destroyLater); return end
        end
        pcall(function() cam.obj:K2_DestroyActor() end)
    end
    ExecuteInGameThreadWithDelay(math.floor((CSC.CAMERA_BLEND_S + 0.3) * 1000), destroyLater)
end

-- Entrada do jogo: move/olhar ignorados e o pawn sem input (F/C/V/A/D não chegam ao personagem).
-- Só desfaz o que este seletor fez, no mesmo PlayerController/pawn.
local function csBlockInput(cs, on)
    local pc = getPC()
    if on then
        if not pc then return end
        cs.pcAddr = addrOf(pc)
        local okM, im = pcall(function() return pc:IsMoveInputIgnored() end)
        if okM and im == false and pcall(function() pc:SetIgnoreMoveInput(true) end) then cs.ownMove = true end
        local okL, il = pcall(function() return pc:IsLookInputIgnored() end)
        if okL and il == false and pcall(function() pc:SetIgnoreLookInput(true) end) then cs.ownLook = true end
        local pawn = UEHelpers.GetPlayer()
        if valid(pawn) then
            if pcall(function() pawn:DisableInput(pc) end) then cs.inputPawn = addrOf(pawn) end
            if cs.spec.hidePlayer and pcall(function() pawn:SetActorHiddenInGame(true) end) then cs.hiddenPawn = addrOf(pawn) end
        end
        -- HUD nativo (vida, arma, prompts de interação do jogo): a tela nativa da garagem o
        -- esconde. AHUD.bShowHUD = false some com tudo (verificado ao vivo em 28/11).
        if cs.spec.hideHud ~= false then
            local okH, hud = pcall(function() return pc:GetHUD() end)
            if okH and valid(hud) then
                local okS, shown = pcall(function() return hud.bShowHUD end)
                if okS and shown == true and pcall(function() hud.bShowHUD = false end) then cs.hudAddr = addrOf(hud) end
            end
        end
        hideAllPrompts()
        return
    end
    if not (pc and addrOf(pc) == cs.pcAddr) then return end
    if cs.ownMove then pcall(function() pc:SetIgnoreMoveInput(false) end) end
    if cs.ownLook then pcall(function() pc:SetIgnoreLookInput(false) end) end
    local pawn = UEHelpers.GetPlayer()
    if valid(pawn) then
        local pa = addrOf(pawn)
        if cs.inputPawn == pa then pcall(function() pawn:EnableInput(pc) end) end
        if cs.hiddenPawn == pa then pcall(function() pawn:SetActorHiddenInGame(false) end) end
    end
    if cs.hudAddr then
        local okH, hud = pcall(function() return pc:GetHUD() end)
        if okH and valid(hud) and addrOf(hud) == cs.hudAddr then pcall(function() hud.bShowHUD = true end) end
    end
    cs.ownMove, cs.ownLook, cs.inputPawn, cs.hiddenPawn, cs.hudAddr = false, false, nil, nil, nil
    pcall(renderPrompts) -- prompts dos outros mods voltam
end

local function csSetPause(cs, on)
    local w, gs = safeWorld(), UEHelpers.GetGameplayStatics()
    if not (w and valid(gs)) then return end
    if on then
        if not gamePaused() and pcall(function() gs:SetGamePaused(w, true) end) then cs.ownPause = true end
    elseif cs.ownPause then
        pcall(function() gs:SetGamePaused(w, false) end)
        cs.ownPause = false
    end
end

csClose = function(reason, worldGone)
    local cs = S.cs
    if not cs then return false end
    S.cs = nil
    if cs.loop then pcall(CancelDelayedAction, cs.loop) end
    if not worldGone then
        destroyWidget(cs.ui)
        pcall(csCameraStop, cs)
        pcall(csBlockInput, cs, false)
        pcall(csSetPause, cs, false)
    end
    log("seletor fechado (" .. tostring(reason) .. ")")
    csCall(cs, "onClose", reason)
    return true
end

local function csWatch(cs)
    if S.cs ~= cs then return true end
    local w = safeWorld()
    if not w or addrOf(w) ~= cs.worldAddr then csClose("mundo trocou", true); return true end
    if menuOpen() then csClose("menu F12"); return true end
    if not valid(UEHelpers.GetPlayer()) then csClose("sem jogador"); return true end
    -- O jogo pode trocar o view target; reafirma por um tempo e depois desiste da câmera.
    local cam = cs.cam
    if csCamAlive(cam) and not cs.camGaveUp then
        local pc = getPC()
        local t = nil
        if pc then pcall(function() t = pc:GetViewTarget() end) end
        if pc and not (valid(t) and addrOf(t) == cam.addr) then
            cs.viewMiss = (cs.viewMiss or 0) + 1
            if cs.viewMiss <= CSC.VIEW_MISS_MAX then
                pcall(function() pc:SetViewTargetWithBlend(cam.obj, 0.2, 2, 0.5, false) end)
            else
                cs.camGaveUp = true
                log("seletor: o jogo não aceitou a câmera; seguindo sem ela")
            end
        end
    end
    return false
end

local function csStartWatch(cs)
    local handle
    handle = LoopInGameThreadWithDelay(CSC.WATCH_MS, function()
        local ok, done = pcall(csWatch, cs)
        if not ok then log("ERRO no vigia do seletor: " .. tostring(done)); done = S.cs ~= cs end
        if done and handle then pcall(CancelDelayedAction, handle) end
        return done == true
    end)
    cs.loop = handle
end

--- Abre o seletor de carros em tela cheia.
--- spec = { title, balance?, background = "veil"|"solid", pause?, hidePlayer?,
---   tabs = { { id, label, listTitle?, count?, countFormat? ("position" = "sel/n"), selected?,
---     emptyText?, items = { { id, title, subtitle?, badge?, badgeColor?, enabled?, primaryLabel?,
---     swatch? {R,G,B,A}, equipped? (losango), price? (texto à direita com losango; o badge vence),
---     priceColor?, detail = { brand?, rows = {{label,value}},
---     bars = {{label, value 0..1, marker?, after? 0..1 (antes/depois), steps? (segmentos)}} } } } } },
---   tab?, selected?, tabWindow?, listRight? (px de referência), titleMax?, titleMaxBadge?,
---   actions = { { id = "primary"|"camera"|"view"|"exit"|<outro>, key, label } },
---   fullViewActions?, message?, messageColor?, onFocus(item, idx, tabId), onAction(id, item, idx, tabId),
---   onTab(tabId, idx), onClose(reason) }
--- Tudo opcional além de title/tabs: o formato de 28/11 (garagem) continua valendo igual.
---@return boolean, string|nil
local function csOpen(spec)
    if not CONFIG.Enabled then return false, "UI desativada" end
    if type(spec) ~= "table" or type(spec.tabs) ~= "table" or #spec.tabs == 0 then return false, "spec sem abas" end
    if menuOpen() then return false, "menu aberto" end
    if S.confirm then closeConfirm(false, "seletor abriu") end
    if S.cs then csClose("substituído") end
    local ok, u = pcall(csBuild, spec)
    if not ok or type(u) ~= "table" then
        log("seletor indisponível: " .. tostring(u))
        return false, "widget indisponível"
    end
    local cs = { spec = spec, ui = u, worldAddr = u.worldAddr, tab = 1, sel = {}, first = {},
                 full = false, camIdx = 1 }
    cs.tab = math.max(1, math.min(tonumber(spec.tab) or 1, #spec.tabs))
    for i, t in ipairs(spec.tabs) do
        if type(t) == "table" and tonumber(t.selected) then cs.sel[i] = tonumber(t.selected) end
    end
    if spec.selected ~= nil or not cs.sel[cs.tab] then cs.sel[cs.tab] = tonumber(spec.selected) or 1 end
    S.cs = cs
    csBlockInput(cs, true)
    if spec.pause then csSetPause(cs, true) end
    csRender()
    pcall(function() u.widget:SetVisibility(3) end) -- HitTestInvisible: não rouba o mouse
    csStartWatch(cs)
    log("seletor aberto: " .. tostring(spec.title))
    csFocus(cs)
    return true
end

local function csUpdate(patch)
    local cs = S.cs
    if not cs or type(patch) ~= "table" then return false end
    for k, v in pairs(patch) do
        if k ~= "tab" and k ~= "selected" then cs.spec[k] = v end
    end
    if patch.tab then cs.tab = math.max(1, math.min(tonumber(patch.tab) or 1, #cs.spec.tabs)) end
    if cs.tab > #cs.spec.tabs then cs.tab = 1 end
    if patch.selected then cs.sel[cs.tab] = tonumber(patch.selected) or 1 end
    csRender()
    csFocus(cs)
    return true
end

local function csSetSubject(sub)
    local cs = S.cs
    if not cs then return false end
    if type(sub) == "table" and type(sub.X) == "number" then
        local same = cs.subject and cs.subject.X == sub.X and cs.subject.Y == sub.Y and cs.subject.Z == sub.Z
        cs.subject = { X = sub.X, Y = sub.Y, Z = sub.Z, Yaw = tonumber(sub.Yaw) or 0 }
        if same and csCamAlive(cs.cam) then return true end
        return csCameraApply(cs, 0.3)
    end
    cs.subject = nil
    csCameraStop(cs)
    return true
end

local function csKey(name)
    local cs = S.cs
    if not cs then return false end
    if name == "esc" then
        if cs.full then cs.full = false; csRender() else csClose("esc") end
        armEscGuard("seletor")
        return true
    end
    if name == "v" then
        cs.full = not cs.full
        csRender()
        return true
    end
    if name == "c" then
        cs.camIdx = (cs.camIdx % #CSC.CAMERAS) + 1
        csCameraApply(cs, 0.5)
        csCall(cs, "onAction", "camera", nil, nil, csTab(cs).id)
        return true
    end
    if cs.full then return true end -- visão livre: só C, V e Esc
    local items = csItems(cs)
    if name == "up" or name == "down" then
        local s = (cs.sel[cs.tab] or 1) + (name == "up" and -1 or 1)
        cs.sel[cs.tab] = math.max(1, math.min(s, math.max(#items, 1)))
        csRender()
        csFocus(cs)
    elseif name == "a" or name == "d" or name == "left" or name == "right" then
        local n = #cs.spec.tabs
        if n > 1 then
            local back = name == "a" or name == "left"
            cs.tab = ((cs.tab - 1 + (back and -1 or 1)) % n) + 1
            csRender()
            csCall(cs, "onTab", csTab(cs).id, cs.tab)
            csFocus(cs)
        end
    elseif name == "f" or name == "enter" then
        local idx = cs.sel[cs.tab] or 1
        local it = items[idx]
        if it and it.enabled ~= false then csCall(cs, "onAction", "primary", it, idx, csTab(cs).id) end
    end
    return true
end

-- Recarga por dofile: o seletor do código anterior é fechado (widget, câmera, entrada).
if type(S.cs) == "table" then
    local okR, errR = pcall(csClose, "recarga")
    if not okR then log("seletor anterior não fechou limpo: " .. tostring(errR)); S.cs = nil end
end

---------------------------------------------------------------------------
-- Teclas (uma vez por estado Lua). O MafiaMenu registra as mesmas teclas; os dois
-- handlers são no-op quando o seu widget não está aberto.
---------------------------------------------------------------------------
_G.MAFIAUI_DISPATCH = {
    -- Confirmação por cima de tudo; depois o seletor de carros.
    key = function(name)
        if S.confirm then return try("tecla " .. name, confirmKey, name) end
        if S.cs then return try("seletor " .. name, csKey, name) end
    end,
}

if not rawget(_G, "MAFIAUI_keysRegistered") then
    _G.MAFIAUI_keysRegistered = true
    local function bind(key, name)
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIAUI_DISPATCH")
                if type(d) == "table" and type(d.key) == "function" then d.key(name) end
            end)
        end)
    end
    bind(Key.LEFT_ARROW, "left")
    bind(Key.RIGHT_ARROW, "right")
    bind(Key.RETURN, "enter")
    bind(Key.ESCAPE, "esc")
end
-- Teclas do CarSelector (2026-11-28): flag própria para entrarem também numa recarga por dofile.
-- Fora do seletor o despacho não faz nada com elas (o jogo continua recebendo A/D/F/C/V).
if not rawget(_G, "MAFIAUI_keys2Registered") then
    _G.MAFIAUI_keys2Registered = true
    local function bind2(key, name)
        if key == nil then return end
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIAUI_DISPATCH")
                if type(d) == "table" and type(d.key) == "function" then d.key(name) end
            end)
        end)
    end
    bind2(Key.UP_ARROW, "up")
    bind2(Key.DOWN_ARROW, "down")
    bind2(Key.A, "a")
    bind2(Key.D, "d")
    bind2(Key.F, "f")
    bind2(Key.C, "c")
    bind2(Key.V, "v")
end

---------------------------------------------------------------------------
-- Config.ini / menu F12 (opcional; só com _G.MFR)
---------------------------------------------------------------------------
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local function setting(key, default)
            local ok, v = pcall(bus.getSetting, "ui", key, default)
            if ok and type(v) == type(default) then return v end
            return default
        end
        CONFIG.Enabled = setting("enabled", true)
        CONFIG.UseNativeFont = setting("font", CONFIG.UseNativeFont)
        CONFIG.ToastEnabled = setting("toast", true)
        CONFIG.NativeUI = setting("native", CONFIG.NativeUI)
        CONFIG.MissionHUD = setting("mission_hud", CONFIG.MissionHUD)
        CONFIG.MISSION_HUD.SHOW_GANG = setting("mission_hud_gang", CONFIG.MISSION_HUD.SHOW_GANG)
        CONFIG.MISSION_HUD.SHOW_POLICE = setting("mission_hud_police", CONFIG.MISSION_HUD.SHOW_POLICE)
        CONFIG.MISSION_HUD.SUBS = setting("mission_hud_subs", CONFIG.MISSION_HUD.SUBS)
    else
        CONFIG.Enabled = true
        CONFIG.ToastEnabled = true
    end
end

do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function"
        and not rawget(_G, "MAFIAUI_TEST_MODE") then
        bus.registerModule({
            id = "ui",
            name = T("Interface (estilo do jogo)", "Interface (game style)"),
            isEnabled = function() return CONFIG.Enabled == true end,
            setEnabled = function(v)
                CONFIG.Enabled = v == true
                if not CONFIG.Enabled then
                    hideAllPrompts()
                    S.promptOwners = {}
                    hideToast()
                    nativeDropAll()
                    -- HUD de missão: suspende/restaura, mas preserva CONFIG.MissionHUD (o
                    -- valor persistido só muda quando o usuário alterna a opção no menu).
                    mhStop()
                elseif CONFIG.MissionHUD then
                    mhStart()
                end
            end,
            options = {
                {
                    id = "font", name = T("Fonte nativa do jogo", "Native game font"), kind = "bool",
                    get = function() return CONFIG.UseNativeFont == true end,
                    set = function(v)
                        CONFIG.UseNativeFont = v == true
                        -- A fonte já aplicada nos widgets existentes não é refeita; vale nos próximos.
                    end,
                },
                {
                    id = "toast", name = T("Avisos na tela", "On-screen notices"), kind = "bool",
                    get = function() return CONFIG.ToastEnabled == true end,
                    set = function(v)
                        CONFIG.ToastEnabled = v == true
                        if not CONFIG.ToastEnabled then hideToast() end
                    end,
                },
                {
                    id = "native", name = T("UI nativa do jogo (experimental)", "Native game UI (experimental)"), kind = "bool",
                    get = function() return CONFIG.NativeUI == true end,
                    set = function(v)
                        CONFIG.NativeUI = v == true
                        -- Desligar remove os widgets Noesis na hora; o UMG continua como está.
                        if not CONFIG.NativeUI then nativeDropAll() end
                    end,
                },
                {
                    id = "mission_hud", name = T("HUD de missão nativo", "Native mission HUD"), kind = "bool",
                    get = function() return CONFIG.MissionHUD == true end,
                    set = function(v)
                        CONFIG.MissionHUD = v == true
                        if CONFIG.MissionHUD and CONFIG.Enabled then
                            mhStart()
                            mhRefresh()
                        else
                            mhStop()
                        end
                    end,
                },
                {
                    id = "mission_hud_gang", name = T("HUD de missão: gangue", "Mission HUD: gang"), kind = "bool",
                    get = function() return CONFIG.MISSION_HUD.SHOW_GANG == true end,
                    set = function(v)
                        CONFIG.MISSION_HUD.SHOW_GANG = v == true
                        mhRefresh()
                    end,
                },
                {
                    id = "mission_hud_police", name = T("HUD de missão: polícia", "Mission HUD: police"), kind = "bool",
                    get = function() return CONFIG.MISSION_HUD.SHOW_POLICE == true end,
                    set = function(v)
                        CONFIG.MISSION_HUD.SHOW_POLICE = v == true
                        mhRefresh()
                    end,
                },
            },
        })
    end
end

-- HUD de missão: registra a notificação do presenter (pode nascer depois do mod) e, se o
-- ini pediu, começa junto com o mod. A descoberta é limitada (4 rodadas) e roda no game thread.
mhRegisterNotify()
if CONFIG.MissionHUD and CONFIG.Enabled then mhStart() end

---------------------------------------------------------------------------
-- Objetivo de outros mods no HUD de missão (contrato Fatia A, notes/jobs.md)
---------------------------------------------------------------------------
-- SetObjective/ClearObjective só gravam dados Lua (strings) em S.objective; quem escreve no
-- view model é o laço do HUD (mhTick, a cada POLL_MS), que já confere validade, missão nativa
-- (modo passivo) e restaura o estado salvo. Assim é seguro chamar de callback do barramento:
-- nenhum UObject é tocado aqui. Último dono que escreveu ganha; Clear só limpa o dono atual.
local function setObjective(ownerId, title, subtitle)
    if type(ownerId) ~= "string" or ownerId == "" then return false end
    if type(title) ~= "string" or title == "" then return false end
    if subtitle ~= nil and type(subtitle) ~= "string" then subtitle = tostring(subtitle) end
    S.objective = { owner = ownerId, title = title, subtitle = subtitle, at = os.time() }
    -- Não chama mhStart/mhRefresh aqui: os dois fazem mhTick síncrono (FindAllOf e escrita
    -- no view model), proibido em callback do barramento. O laço já roda desde o load do mod
    -- (MissionHUD ligado) e aplica no próximo POLL_MS; com o HUD desligado no F12, nada aparece.
    return true
end

local function clearObjective(ownerId)
    local cur = S.objective
    if type(cur) ~= "table" or cur.owner ~= ownerId then return false end
    S.objective = nil
    return true
end

---------------------------------------------------------------------------
-- Destino nativo de outros mods (marcador 3D com distância + GPS das placas)
---------------------------------------------------------------------------
-- Provado ao vivo em 29/11 (notes/native-hud.md, "Destino nativo"):
--  * marcador: TargetPoint nosso + BPFL_FreerideChallengeUtility_C:StartFreerideVIPObjective(
--    id, FText(""), alvo, world). O ObjectiveMarkerPresenter cria um ObjectiveMarkerData com a
--    distância ("84m") e a seta fora da tela. Texto vazio de propósito: o texto do objetivo é do
--    SetObjective/MissionHUD (texto nativo deixaria o MissionHUD em modo passivo).
--  * remover: destruir o TargetPoint tira o elemento (CompleteFreerideObjective NÃO tira).
--  * GPS: ANeroGPSManager:SetDestination(FVector) / RemoveDestination() (rota pelas placas).
-- Troca de mundo: esquece sem tocar (os objetos do mundo antigo já se foram). Recarga: limpa.
-- Chame do game thread (tick/loop do mod); nunca de dentro de NotifyOnNewObject.
local DEST_BPFL = "/Game/Nero/Plotline/FreeRide/fr_010/BPFL_FreerideChallengeUtility.BPFL_FreerideChallengeUtility_C"
local DEST_ID = "MafiaUI_Destination"
local DEST_MOVE_CM = 300 -- só recria o alvo se o destino andar mais que isso

-- CDO da biblioteca BP do Free Ride. A classe /Game é fixada no RootSet (regra do GC);
-- falha tenta de novo no máximo a cada 20 s.
local function destLib()
    if usable(S.destCDO) then return S.destCDO end
    S.destCDO = nil
    if S.destLibFailAt and os.clock() - S.destLibFailAt < 20 then return nil end
    local ok, cls = pcall(LoadAsset, DEST_BPFL)
    local okC, cdo = false, nil
    if ok and usable(cls) then okC, cdo = pcall(function() return cls:GetCDO() end) end
    if not (okC and usable(cdo) and pinObject(cls)) then
        S.destLibFailAt = os.clock()
        log("destino: BPFL_FreerideChallengeUtility indisponível")
        return nil
    end
    S.destCDO = cdo
    return cdo
end

-- O ANeroGPSManager do mundo atual (um só), buscado na hora pela engine; nunca guardado.
local function destGPS(w)
    local cls = class("/Script/Nero.NeroGPSManager")
    if not (w and cls) then return nil end
    local out = {}
    local ok = pcall(function() UEHelpers.GetGameplayStatics():GetAllActorsOfClass(w, cls, out) end)
    if not ok then return nil end
    for _, e in ipairs(out) do
        local a = (type(e) == "userdata" and e.get) and e:get() or e
        if usable(a) then return a end
    end
    return nil
end

-- Destrói o alvo e tira a rota. Só toca no ator se o mundo ainda for o mesmo em que nasceu.
local function destRelease(d)
    if type(d) ~= "table" then return end
    local w = safeWorld()
    if not (w and addrOf(w) == d.worldAddr) then return end
    local tp = d.actor
    if usable(tp) and addrOf(tp) == d.actorAddr then
        pcall(function() tp:K2_DestroyActor() end)
    end
    local gps = destGPS(w)
    if gps then pcall(function() gps:RemoveDestination() end) end
end

-- Nasce o alvo em loc e liga marcador + GPS. Devolve true se o marcador nativo foi pedido.
local function destSpawn(d)
    local w = safeWorld()
    local cls, lib = class("/Script/Engine.TargetPoint"), destLib()
    if not (w and cls and lib) then return false end
    local loc = { X = d.loc.X, Y = d.loc.Y, Z = d.loc.Z }
    local ok, tp = pcall(function() return w:SpawnActor(cls, loc, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
    if not (ok and usable(tp)) then log("destino: TargetPoint não criado"); return false end
    d.actor, d.actorAddr, d.worldAddr = tp, addrOf(tp), addrOf(w)
    local okM = pcall(function() lib:StartFreerideVIPObjective(DEST_ID, FText(""), tp, w) end)
    if not okM then log("destino: StartFreerideVIPObjective falhou") end
    local gps = destGPS(w)
    if gps then pcall(function() gps:SetDestination(loc) end) end
    return okM
end

--- Destino nativo para um local do mundo: marcador 3D com distância (o mesmo das missões do
--- Free Ride) e a rota do GPS pelas placas. Idempotente: pode ser chamado a cada tick com o
--- mesmo ponto. O último dono que chamou ganha (como SetObjective).
--- @param ownerId string dono não vazio
--- @param loc table {X,Y,Z} em cm
--- @param label string|nil só diagnóstico (o marcador nativo não tem rótulo; o texto é do SetObjective)
--- @return boolean true = destino ativo
local function setDestination(ownerId, loc, label)
    if type(ownerId) ~= "string" or ownerId == "" then return false end
    if type(loc) ~= "table" or type(loc.X) ~= "number" or type(loc.Y) ~= "number" or type(loc.Z) ~= "number" then
        return false
    end
    local w = safeWorld()
    if not w then return false end
    local d = S.dest
    if type(d) == "table" and d.worldAddr ~= addrOf(w) then d = nil; S.dest = nil end -- mundo trocou: esquece
    if type(d) == "table" and usable(d.actor) and addrOf(d.actor) == d.actorAddr then
        local dx, dy, dz = loc.X - d.loc.X, loc.Y - d.loc.Y, loc.Z - d.loc.Z
        if dx * dx + dy * dy + dz * dz <= DEST_MOVE_CM * DEST_MOVE_CM then
            d.owner, d.label = ownerId, label
            return true
        end
    end
    if type(d) == "table" then destRelease(d) end
    d = { owner = ownerId, label = label, loc = { X = loc.X, Y = loc.Y, Z = loc.Z } }
    S.dest = d
    local ok, shown = pcall(destSpawn, d)
    if not (ok and shown) then
        if not ok then log("destino: ERRO " .. tostring(shown)) end
        destRelease(d)
        S.dest = nil
        return false
    end
    return true
end

--- Tira o destino se o dono for o atual. @return boolean
local function clearDestination(ownerId)
    local d = S.dest
    if type(d) ~= "table" or d.owner ~= ownerId then return false end
    S.dest = nil
    pcall(destRelease, d)
    return true
end

-- Recarga por dofile: o destino da carga anterior sai (mesmo mundo) ou é esquecido.
if type(S.dest) == "table" then
    pcall(destRelease, S.dest)
    S.dest = nil
end

---------------------------------------------------------------------------
-- API pública
---------------------------------------------------------------------------
_G.MafiaUI = {
    -- Destino nativo (marcador 3D + GPS). Ver setDestination. Chamar do game thread.
    SetDestination = setDestination,
    ClearDestination = clearDestination,
    DestinationOwner = function() return type(S.dest) == "table" and S.dest.owner or nil end,

    -- Objetivo no HUD de missão nativo. true = aceito/limpo; false = argumento inválido ou
    -- (Clear) outro dono no HUD. Não escreve durante missão nativa (HUD em modo passivo).
    SetObjective = setObjective,
    ClearObjective = clearObjective,
    ObjectiveOwner = function() return type(S.objective) == "table" and S.objective.owner or nil end,

    Config = CONFIG,
    State = S,
    Colors = CONFIG.COLORS,

    StyleText = function(tb, kind, skipColor) return styleText(tb, kind, skipColor) end,
    StylePanel = function(widget, kind) return stylePanel(widget, kind) end,
    Color = function(kind) return CONFIG.COLORS[kind or "white"] end,
    PanelColor = function(kind)
        local key = CONFIG.PANEL_KINDS[kind or "panel"] or kind or "panel"
        return CONFIG.COLORS[key] or CONFIG.COLORS.transparent
    end,

    Prompt = function(text, key, owner) return try("Prompt", Prompt, text, key, owner) end,
    Toast = function(text, seconds, kind) return try("Toast", Toast, text, seconds, kind) end,
    Confirm = function(title, body, onYes, onNo, opts) return try("Confirm", Confirm, title, body, onYes, onNo, opts) end,

    -- UI nativa (experimental). false = use o UMG atual; nenhuma delas lança.
    NativeAlert = function(level, status, text)
        return try("NativeAlert", NativeAlert, level, status, text) == true
    end,
    NativePrompt = function(action, key, context)
        return try("NativePrompt", NativePrompt, action, key, context) == true
    end,
    NativeLoot = function(text, lootType)
        local ok, shown = pcall(NativeLoot, text, lootType)
        if ok and shown == true then return true end
        return Toast(text, CONFIG.NATIVE.LOOT_SECONDS, "loot") == true
    end,
    NativeRelease = function(kind)
        local ok = pcall(function()
            if kind == nil then nativeDropAll() else nativeDrop(kind) end
        end)
        return ok
    end,

    -- HUD de missão nativo (presenter vivo). Ligado por padrão; F12 desliga.
    -- Status() devolve nomes completos em string, nunca UObject.
    MissionHUD = {
        SetEnabled = function(v)
            CONFIG.MissionHUD = v == true
            if CONFIG.MissionHUD and CONFIG.Enabled then return mhStart() end
            return mhStop()
        end,
        Refresh = function() return mhRefresh() == true end,
        Status = function() return try("MissionHUD.Status", mhStatus) end,
    },

    -- Helper do mesmo estado Lua (diagnóstico/teste). As fachadas acima são o caminho normal.
    -- Show/Hide controlam a visibilidade do widget inteiro; as fachadas gerenciam o conteúdo.
    NativeUI = {
        Ensure = function(kind) return nativeEnsure(kind) ~= nil end,
        SetVM = function(kind, vm)
            local ent = nativeEnsure(kind)
            if not ent then return false end
            if not valid(vm) then return nativeVM(kind) ~= nil end
            if not pinObject(vm) then return false end
            local ok = pcall(function() ent.widget:SetDataContext(vm) end)
            if ok then
                ent.vm, ent.boundWidget = vm, addrOf(ent.widget)
                ent.button, ent.buttonVm, ent.buttonAdded = nil, nil, nil
            end
            return ok
        end,
        Show = function(kind)
            local ent = nativeEnsure(kind)
            if not ent then return false end
            pcall(function() ent.widget:SetVisibility(3) end) -- HitTestInvisible
            return true
        end,
        Hide = function(kind)
            local ent = S.native and S.native[kind]
            if type(ent) ~= "table" or not valid(ent.widget) then return false end
            pcall(function() ent.widget:SetVisibility(1) end) -- Collapsed
            return true
        end,
        Release = function(kind)
            if kind == nil then nativeDropAll() else nativeDrop(kind) end
            return true
        end,
    },
    CloseConfirm = function(reason) return try("CloseConfirm", closeConfirm, false, reason or "API") end,
    IsConfirmOpen = function() return S.confirm ~= nil end,
    -- Chame logo depois de fechar um menu/painel de mod com Esc: fecha o pause nativo que o
    -- mesmo Esc abre no jogo (janela curta). true = guarda armado.
    GuardPauseAfterEsc = function(reason) return try("GuardPauseAfterEsc", armEscGuard, reason) == true end,
    Key = function(name) return try("Key", confirmKey, name) end,

    -- Seletor de carros em tela cheia (garagem nativa). Ver csOpen para o formato do spec.
    CarSelector = {
        Open = function(spec) return try("CarSelector.Open", csOpen, spec) end,
        Update = function(patch) return try("CarSelector.Update", csUpdate, patch) == true end,
        Close = function(reason) return try("CarSelector.Close", csClose, reason or "API") == true end,
        IsOpen = function() return S.cs ~= nil end,
        Key = function(name) return try("CarSelector.Key", csKey, name) == true end,
        SetSubject = function(sub) return try("CarSelector.SetSubject", csSetSubject, sub) == true end,
        Selected = function()
            local cs = S.cs
            if not cs then return nil end
            local idx = cs.sel[cs.tab] or 1
            return csItems(cs)[idx], idx, csTab(cs).id
        end,
        Status = function()
            local cs = S.cs
            if not cs then return { open = false } end
            return { open = true, tab = cs.tab, selected = cs.sel[cs.tab], full = cs.full, camera = cs.camIdx,
                     hasCamera = csCamAlive(cs.cam), subject = cs.subject and true or false,
                     items = #csItems(cs), title = cs.spec.title }
        end,
    },

    -- Para o menu F12: uma linha divisória nativa (1px branco 25%) e a cor de seleção.
    LineColor = function() return CONFIG.COLORS.white25 end,
    SelectionColor = function() return CONFIG.COLORS.yellow15 end,
    SelectionTextColor = function() return CONFIG.COLORS.yellow end,
}

log("carregado: estilos nativos, prompt, toast, confirmação e UI nativa experimental (F12: Interface)")
