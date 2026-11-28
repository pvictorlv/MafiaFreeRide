-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaBodyshop/Scripts/main.lua. Não editar.
-- MafiaBodyshop: oficina de carroceria visual.
--
-- O jogo NÃO tem tela nativa de customização além da garagem/loja Noesis (XAML) com lista de
-- liveries; ela não é UMG e não dá para inserir abas/categorias por Lua. Este módulo é o bodyshop
-- POR FORA, com aparência de menu do jogo: abas, amostras de cor, prévia ao vivo no próprio carro,
-- preço em Dinari e confirmação.
--
-- OFICINA FÍSICA (decisão do usuário, 2026-11-27): o carro entra numa vaga cadastrada em
-- CONFIG.SHOPS, o jogador desce e o prompt "E — OFICINA" abre o painel. Com o painel aberto, uma
-- câmera cinematográfica orbita o carro (CONFIG.CAMERA) e volta ao jogador ao fechar. O G "em
-- qualquer lugar" continua como "oficina móvel" (opção do F12), desligado quando há oficinas.
-- Abas: PINTURA (cores externas + liveries), INTERIOR, MOTOR (potência/torque, estágios),
--       PLACA (presets seguros + cores da paleta), CAPOTA (só se o modelo tiver capota),
--       CARROS SALVOS (registro local: aplicar, trazer, salvar, apagar) e RODAS (só aparece
--       depois que TestWheels provar, ao vivo, uma troca de mesh; ver notes/bodyshop.md).
--
-- Persistência (decisão do usuário, 2026-11-27): registro LOCAL em
--   <MafiaFreeRide>/bodyshop_saved.json  (ou _G.MAFIABODYSHOP_SAVE_PATH nos testes)
-- NUNCA toca em save/missão/entitlements. A garagem nativa do jogo não tem API para guardar um
-- carro por Lua (pesquisa read-only, 2026-11-27); StoreInNativeGarage é um stub honesto que
-- devolve false + motivo, com ponto de delegação opcional para _G.MafiaGarage se um dia existir.
--
-- Integrações (todas opcionais, resolvidas na hora):
--   _G.MafiaEconomy        GetMoney / TrySpend / AddMoney  (sem ele, a cobrança é ignorada)
--   _G.MafiaVehicleDamage  Rebaseline(v)                  (chamado depois de cada compra)
--   _G.MFR                 registerModule + evento vehicle_customized / vehicle_state_applied
--   _G.MafiaMenu           IsOpen() (não abre por cima do menu)
--   _G.MafiaUI             StyleText / Confirm / IsConfirmOpen / CloseConfirm
--
-- API pública em _G.MafiaBodyshop (ver fim do arquivo). Modo de teste:
--   _G.MAFIABODYSHOP_TEST_MODE = true  (G/E não abrem; use MafiaBodyshop.OpenFor(carro))
-- MafiaBodyshop.Shops() alimenta o marcador de cada oficina no mapa (MafiaMapMarkers).
--
-- Seguro para recarga por dofile: estado em _G.MAFIABODYSHOP_S, widget antigo desmontado e prévia
-- pendente restaurada no carregamento; teclas registradas uma vez; loop cancelado/recriado.

local TAG = "[MafiaBodyshop] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

-- No estado real do MafiaFreeRide, UEHelpers é global; no estado MafiaDevTools (teste por dofile)
-- só existe via require. Resolve uma vez, sem tocar em nada do jogo.
local UEHelpers = rawget(_G, "UEHelpers")
if type(UEHelpers) ~= "table" then
    local ok, mod = pcall(require, "UEHelpers")
    if ok and type(mod) == "table" then UEHelpers = mod end
end
if type(UEHelpers) ~= "table" then
    log("UEHelpers indisponível: módulo inativo")
    return
end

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
    -- Tecla de interação (a pé). E já é roubo/saque; F12 é o menu; G estava livre.
    OPEN_KEY = Key.G,
    KEYS = {
        up = Key.UP_ARROW, down = Key.DOWN_ARROW, left = Key.LEFT_ARROW, right = Key.RIGHT_ARROW,
        enter = Key.RETURN, esc = Key.ESCAPE,
    },
    RANGE_M = 6.0,                 -- distância horizontal máxima para abrir (a pé)
    MAX_DZ_M = 3.0,                -- diferença vertical máxima (chão/rampa)
    CLOSE_DISTANCE_M = 16.0,       -- fecha se o jogador se afastar
    WATCH_MS = 500,                -- vigia; só age com o painel aberto, sem varreduras
    BLOCK_MOVE = true,             -- SetIgnoreMoveInput enquanto aberto
    CLOSE_WHEN_PAUSED = true,
    ALLOW_IN_MISSIONS = false,     -- opção "missions" do F12; ver missionContextOk

    -- OFICINAS FÍSICAS (dados). Uma entrada por vaga, medidos ao vivo (notes/bodyshop.md):
    --   { id, name, loc = { X = cm, Y = cm, Z = cm },   -- ponto da vaga (onde o carro para)
    --     radius = 8.0,         -- área do jogador em metros em volta de loc
    --     bayRadius = 4.5,      -- o carro conta como "na vaga" até X metros de loc
    --     spawn = { X=, Y=, Z=, yaw= },  -- opcional: onde "Trazer" carro salvo aparece
    --     markerTitle, markerDesc,       -- marcador no mapa (MafiaMapMarkers)
    --     camAngle = 35 }                -- opcional: ângulo inicial da câmera (graus)
    -- Vazio = modo antigo: G abre em qualquer lugar (enquanto "mobile" estiver ligado).
    SHOPS = {},
    PROMPT_KEY = "E",
    SHOP_RADIUS_M = 8.0,
    SHOP_BAY_RADIUS_M = 4.5,
    SHOP_SCAN_SEC = 2,             -- varredura de carros só dentro de uma oficina
    SHOP_RESCAN_SEC = 10,          -- com um carro já achado na vaga, só reconfere de 10 em 10 s
    SHOP_PARK_MAX_CMS = 150,       -- carro "parado na vaga" (cm/s); acima disso é passagem
    MOBILE = false,                -- "oficina móvel" (G em qualquer lugar); F12. Default em
                                   -- applySettings: ligado enquanto não houver oficinas.

    -- Câmera cinematográfica ao abrir: sai da câmera do jogador, orbita o carro e volta ao fechar.
    CAMERA = true,
    CAMERA_MS = 100,               -- passo da órbita
    CAMERA_BLEND_S = 0.6,
    CAMERA_RADIUS_M = 4.6,
    CAMERA_HEIGHT_M = 1.6,
    CAMERA_LOOK_Z_CM = 80,         -- ponto de mira acima da base do carro
    CAMERA_FOV = 58,
    CAMERA_ORBIT_DEG = 0.8,        -- por passo de 100 ms (~8°/s; volta completa em ~45 s)

    -- Preços em Dinari (x1). Lidos de [bodyshop] do config.ini via MFR.getSetting (ver
    -- applySettings); estes valores são só o padrão. O menu F12 permite trocar cada um e grava.
    PRICES = {
        exterior = 150,
        livery = 300,
        interior = 100,
        plate = 80,
        roof = 80,
        wheels = 250,              -- só usado quando a aba RODAS existir (prova ao vivo)
    },
    -- Estágios de motor: multiplicador aplicado em PowerMax/TorqueMax/TorqueMin.
    -- O valor 1 é o original; o preço do estágio 1..3 está em ENGINE_PRICES.
    ENGINE_MULTS = { 1.0, 1.12, 1.25, 1.40 },
    ENGINE_PRICES = { 400, 900, 1600 },
    ENGINE_PRICE_MULT = 1.0,       -- data-driven: [bodyshop] engine_price_mult
    ENGINE_NAMES = {
        T("Original de fábrica", "Factory original"), T("Estágio I", "Stage I"),
        T("Estágio II", "Stage II"), T("Estágio III", "Stage III"),
    },
    ENGINE_PROPS = { "PowerMax", "TorqueMax", "TorqueMin" },

    -- Confirmação (MafiaUI.Confirm quando disponível): acima deste valor em D.
    CONFIRM_ABOVE = 300,

    -- Valores oferecidos no menu F12 (kind="choice"). O valor efetivo pode vir do config.ini
    -- fora desta lista (edição manual); o jogo usa o valor lido.
    PRICE_OPTIONS = {
        price_exterior = { 50, 100, 150, 200, 300 },
        price_livery = { 100, 200, 300, 500 },
        price_interior = { 50, 100, 150, 200 },
        price_plate = { 0, 25, 50, 80 },
        price_roof = { 0, 25, 50, 80 },
        price_wheels = { 100, 250, 400 },
        engine_price_mult = { 0.5, 1.0, 1.5, 2.0 },
        confirm_above = { 0, 100, 300, 500, 1000 },
    },

    -- PLACA: a faixa de LetterId não está confirmada (só 1-2-3-4 foi lido do jogo). Por isso só
    -- presets seguros de letras; a cor é um FLinearColor livre e usa a paleta nativa.
    -- name é o id estável (valor da linha e do evento); label é o texto mostrado ao jogador.
    PLATE_PRESETS = {
        { name = "Placa 1-2-3-4", label = T("Placa 1-2-3-4", "Plate 1-2-3-4"), letters = { 1, 2, 3, 4 } },
    },
    PLATE_COLORS = {
        { name = "Branca", label = T("Letras brancas", "White letters"), color = { R = 0.910, G = 0.910, B = 0.910, A = 1 } }, -- Brand_White
        { name = "Amarela", label = T("Letras amarelas", "Yellow letters"), color = { R = 0.941, G = 0.847, B = 0.349, A = 1 } }, -- Brand_Yellow
        { name = "Vermelha", label = T("Letras vermelhas", "Red letters"), color = { R = 0.969, G = 0.314, B = 0.314, A = 1 } }, -- Brand_Red
        { name = "Preta", label = T("Letras pretas", "Black letters"), color = { R = 0.149, G = 0.149, B = 0.149, A = 1 } },   -- Brand_Black
    },

    -- RODAS: nomes de componentes vistos nos dumps (BP_CelesteMark2_b: WheelMeshFL/FR/BL/BR;
    -- BP_BaseCar: Wheel_BR_MB). A descoberta é feita por tentativa + IsA(StaticMeshComponent).
    WHEEL_COMPONENT_NAMES = {
        "WheelMeshFL", "WheelMeshFR", "WheelMeshBL", "WheelMeshBR",
        "Wheel_FL_MB", "Wheel_FR_MB", "Wheel_BL_MB", "Wheel_BR_MB",
    },
    -- Candidato para o caminho A do TestWheels (roda universal citada pelo coordenador em
    -- 2026-11-27). Não foi verificado neste workspace: loadStaticMesh valida LoadAsset + IsA e,
    -- se não existir, o teste cai na troca entre meshes distintos do próprio modelo.
    WHEEL_TEST_MESH_PATH = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_Disc_01.SM_Disc_01",

    -- Aparência da UI (UMG montado em código). Tokens da UI nativa (notes/ui-native-impl.md);
    -- com o MafiaUI carregado a fonte/tamanho também são os do jogo.
    SCALE = 0.80,
    -- -70 px: a safezone nativa é 50 px; -42 invadia a margem (higiene de 2026-11-27).
    POSITION = { X = -70, Y = 0 },
    Z_ORDER = 62,
    MAX_VISIBLE_ROWS = 12,
    LABEL_WIDTH = 330,
    PRICE_WIDTH = 100,
    SWATCH = 20,
    TITLE = T("CARROÇARIA", "BODY SHOP"),
    FOOTER = T("Cima/baixo escolher   ·   esq./dir. aba   ·   Enter aplicar   ·   Esc fechar",
        "Up/down select   ·   left/right tab   ·   Enter apply   ·   Esc close"),
    TAB_HINTS = {
        engine = T("Vale nesta sessão. Para guardar o estágio, salve o carro em CARROS SALVOS.",
            "Lasts this session. To keep the stage, save the car under SAVED CARS."),
        plate = T("A placa é aplicada na hora; as cores são da paleta do jogo.",
            "The plate is applied at once; the colors come from the game's palette."),
        roof = T("A capota abre e fecha no próprio carro.", "The roof opens and closes on the car itself."),
        saved = T("Aplicar usa o estado pago. Salvar guarda pintura, placa, capota e motor.",
            "Apply uses the paid state. Save keeps paint, plate, roof and engine."),
        wheels = T("Rodas validadas no teste ao vivo; restaurar volta às de série.",
            "Wheels validated in the live test; restoring goes back to stock."),
    },

    SPAWN_DISTANCE_M = 8.0,        -- distância à frente do jogador para trazer um carro salvo

    PANEL_BG = { R = 0.149, G = 0.149, B = 0.149, A = 0.90 },   -- Brand_Black a 90%
    HEADER_BG = { R = 0.149, G = 0.149, B = 0.149, A = 0.96 },
    TAB_BG = { R = 0.149, G = 0.149, B = 0.149, A = 0.50 },
    TAB_ACTIVE_BG = { R = 0.941, G = 0.847, B = 0.349, A = 0.15 }, -- Brand_Yellow_15
    ROW_SEL_BG = { R = 0.941, G = 0.847, B = 0.349, A = 0.15 },
    NO_BG = { R = 0, G = 0, B = 0, A = 0 },
    LINE_COLOR = { R = 0.910, G = 0.910, B = 0.910, A = 0.25 },
    GOLD = { R = 0.941, G = 0.847, B = 0.349, A = 1 },          -- #F0D859
    PARCHMENT = { R = 0.910, G = 0.910, B = 0.910, A = 1 },     -- #E8E8E8
    GREY_LIGHT = { R = 0.729, G = 0.729, B = 0.729, A = 1 },    -- #BABABA
    DIM = { R = 0.329, G = 0.329, B = 0.329, A = 1 },           -- #545454
    GREEN = { R = 0.518, G = 0.863, B = 0.396, A = 1 },         -- #84DC65
    RED = { R = 0.969, G = 0.314, B = 0.314, A = 1 },           -- #F75050
    FOOTER_COLOR = { R = 0.627, G = 0.627, B = 0.627, A = 1 },  -- #A0A0A0
    SHADOW_COLOR = { R = 0, G = 0, B = 0, A = 0.50 },

    MISSION_TAG_SUBSTRINGS = { "mission", "quest", "objective", "story", "cine", "job" },
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, { name = true })
    end
end

---------------------------------------------------------------------------
-- Helpers básicos (mesmo padrão do MafiaMenu/MafiaEconomy)
---------------------------------------------------------------------------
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

-- MafiaUI opcional: fonte/cores nativas e diálogo de confirmação. Sem ele, paleta nativa e
-- confirmação em linha no próprio painel (mesma linguagem visual).
local function mafiaUI()
    local m = rawget(_G, "MafiaUI")
    if type(m) == "table" and type(m.StyleText) == "function" then return m end
    return nil
end

-- O build copia MafiaUI para ui.lua ao lado deste módulo. Carrega uma vez no mesmo estado Lua
-- (pcall); sem ele o painel segue com a paleta nativa e a fonte padrão do TextBlock.
local function ensureMafiaUI()
    if mafiaUI() then return end
    local src = debug.getinfo(1, "S").source
    local dir = type(src) == "string" and src:match("^@(.*[/\\])") or nil
    if not dir then return end
    local ok, err = pcall(dofile, dir .. "ui.lua")
    if not ok then log("MafiaUI não carregou (opcional): " .. tostring(err)) end
end

local function addrOf(o)
    if not valid(o) then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function nameOf(o)
    if not valid(o) then return nil end
    local ok, n = pcall(function() return o:GetFullName() end)
    return ok and n or nil
end

local function getWorld()
    local w = UEHelpers.GetWorld()
    if valid(w) then return w end
    return nil
end

local function getPlayer()
    local p = UEHelpers.GetPlayer()
    if valid(p) then return p end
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

-- Classes /Script: vivem o processo inteiro; cache permanente. StaticFindObject só para o que
-- com certeza existe (nativas/CDOs), nunca como teste de "asset carregado".
local CLASSES = rawget(_G, "MAFIABODYSHOP_classes")
if type(CLASSES) ~= "table" then CLASSES = {}; _G.MAFIABODYSHOP_classes = CLASSES end
local function class(path)
    local c = CLASSES[path]
    if valid(c) then return c end
    if c == false then return nil end
    local ok, found = pcall(StaticFindObject, path)
    if ok and valid(found) then CLASSES[path] = found; return found end
    CLASSES[path] = false
    log("classe não encontrada: " .. tostring(path))
    return nil
end

local P = {
    vehicle = "/Script/H13Vehicles.H13Vehicle",
    staticMesh = "/Script/Engine.StaticMesh",
    staticMeshComp = "/Script/Engine.StaticMeshComponent",
    objectLibrary = "/Script/Engine.ObjectLibrary",
    dtLib = "/Script/Engine.Default__DataTableFunctionLibrary",
    subsysLib = "/Script/Engine.Default__SubsystemBlueprintLibrary",
    missionSubsys = "/Script/H13MissionSystem.H13MissionSubsystem",
}

local function fnameString(x)
    if type(x) == "string" then return x end
    if type(x) == "userdata" then
        local ok, s = pcall(function() return x:ToString() end)
        if ok and s ~= nil then return tostring(s) end
    end
    return tostring(x)
end

-- Getter de FName (cor/livery) normalizado: "None" = padrão do modelo = "Default" nas tabelas.
local function readName(v, getter)
    if not valid(v) then return nil end
    local ok, x = pcall(function() return v[getter](v) end)
    if not ok then return nil end
    local s = fnameString(x)
    if s == "None" then return "Default" end
    return s
end

local function pairName(a, b)
    return a == b or (a == "Default" and b == "Default")
end

local function readFloat(v, getter)
    if not valid(v) then return nil end
    local ok, x = pcall(function() return v[getter](v) end)
    if ok and type(x) == "number" then return x end
    return nil
end

---------------------------------------------------------------------------
-- Configuração persistida ([bodyshop] no config.ini via MFR)
---------------------------------------------------------------------------
local function setting(key, default)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local ok, v = pcall(bus.getSetting, "bodyshop", key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end

local function nonNegative(v, default)
    v = tonumber(v)
    if v == nil or v < 0 then return default end
    return v
end

local function applySettings()
    CONFIG.PRICES.exterior = nonNegative(setting("price_exterior", CONFIG.PRICES.exterior), CONFIG.PRICES.exterior)
    CONFIG.PRICES.livery = nonNegative(setting("price_livery", CONFIG.PRICES.livery), CONFIG.PRICES.livery)
    CONFIG.PRICES.interior = nonNegative(setting("price_interior", CONFIG.PRICES.interior), CONFIG.PRICES.interior)
    CONFIG.PRICES.plate = nonNegative(setting("price_plate", CONFIG.PRICES.plate), CONFIG.PRICES.plate)
    CONFIG.PRICES.roof = nonNegative(setting("price_roof", CONFIG.PRICES.roof), CONFIG.PRICES.roof)
    CONFIG.PRICES.wheels = nonNegative(setting("price_wheels", CONFIG.PRICES.wheels), CONFIG.PRICES.wheels)
    local mult = setting("engine_price_mult", CONFIG.ENGINE_PRICE_MULT)
    if tonumber(mult) and tonumber(mult) > 0 then CONFIG.ENGINE_PRICE_MULT = tonumber(mult) end
    CONFIG.CONFIRM_ABOVE = nonNegative(setting("confirm_above", CONFIG.CONFIRM_ABOVE), CONFIG.CONFIRM_ABOVE)
    -- Sem oficinas cadastradas o G continua sendo o único jeito de abrir (modo antigo).
    CONFIG.MOBILE = setting("mobile", #CONFIG.SHOPS == 0) == true
end
applySettings()

local function engineStagePrice(stage)
    if stage == 0 then return 0 end
    local base = CONFIG.ENGINE_PRICES[stage] or 0
    return math.floor(base * (CONFIG.ENGINE_PRICE_MULT or 1.0) + 0.5)
end

local function fmtMoney(n)
    n = math.floor((tonumber(n) or 0) + 0.5)
    local s = tostring(math.abs(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1."):reverse():gsub("^%.", "")
    if n < 0 then return "-" .. out end
    return out
end

---------------------------------------------------------------------------
-- Estado (preservado na recarga)
--   S.tabs = { {id, name, rows={...}}, ... }; rows = {kind, value, label, price, ...}
--   S.original = snapshot do carro pago; S.pending = prévia ainda não paga
--   S.engineByCar[chave] = { base = {PowerMax,...}, stage = n }  (persiste entre aberturas)
--   S.saved = registros locais; S.savedNextId = próximo id
--   S.wheelsProven = só true depois de TestWheels constatar mudança real de mesh (sessão)
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIABODYSHOP_S")
if type(S) ~= "table" then
    S = {
        open = false, ui = {}, car = nil, tabs = nil, tab = 1, sel = {},
        original = nil, pending = {}, engineByCar = {}, status = nil, statusErr = false,
        enabled = true, missions = CONFIG.ALLOW_IN_MISSIONS, blockedPc = nil, testOpen = false,
        saved = {}, savedNextId = 1,
        -- Oficina física / câmera (2026-11-27). shop = oficina aberta; promptVehicle = carro da
        -- vaga enquanto o prompt está na tela; cam = câmera orbitando.
        shop = nil, title = nil, promptShown = false, promptShop = nil, promptVehicle = nil,
        bayVehicle = nil, bayScanAt = nil, bayScanShop = nil, cam = nil,
    }
    _G.MAFIABODYSHOP_S = S
end
S.sel = S.sel or {}
S.engineByCar = S.engineByCar or {}
S.saved = S.saved or {}
S.savedNextId = S.savedNextId or 1
S.pending = S.pending or {}
S.confirming = false
S.inlineConfirm = nil

local close, render -- definidos mais abaixo (usados por openFor/render/refreshTabs)

---------------------------------------------------------------------------
-- JSON mínimo (o UE4SS não traz biblioteca JSON). Mesmo formato local já usado no workspace
-- (MafiaGarage, histórico): objetos/arrays/strings/números/booleanos. Só o necessário para o
-- registro local; não é um parser genérico de terceiros.
---------------------------------------------------------------------------
local JSON = {}
do
    local function isArray(t)
        local n = 0
        for k in pairs(t) do
            if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
            n = n + 1
        end
        for i = 1, n do if t[i] == nil then return false end end
        return true, n
    end
    local function esc(s)
        return (s:gsub('[%c"\\]', function(c)
            if c == '"' then return '\\"' elseif c == "\\" then return "\\\\"
            elseif c == "\n" then return "\\n" elseif c == "\r" then return "\\r"
            elseif c == "\t" then return "\\t" end
            return string.format("\\u%04x", c:byte())
        end))
    end
    local function enc(v, ind, out)
        local t = type(v)
        if t == "nil" then out[#out + 1] = "null"
        elseif t == "boolean" then out[#out + 1] = v and "true" or "false"
        elseif t == "number" then
            if v ~= v or v == math.huge or v == -math.huge then out[#out + 1] = "0"
            elseif v % 1 == 0 and math.abs(v) < 1e15 then out[#out + 1] = string.format("%d", v)
            else out[#out + 1] = (string.format("%.6f", v):gsub("0+$", ""):gsub("%.$", ".0")) end
        elseif t == "string" then out[#out + 1] = '"' .. esc(v) .. '"'
        elseif t == "table" then
            local arr, n = isArray(v)
            local ni = ind .. "  "
            if arr and n == 0 and next(v) == nil then out[#out + 1] = "[]"; return end
            if arr then
                out[#out + 1] = "[\n"
                for i = 1, n do
                    out[#out + 1] = ni; enc(v[i], ni, out)
                    out[#out + 1] = i < n and ",\n" or "\n"
                end
                out[#out + 1] = ind .. "]"
            else
                local keys = {}
                for k in pairs(v) do keys[#keys + 1] = tostring(k) end
                table.sort(keys)
                out[#out + 1] = "{\n"
                for i, k in ipairs(keys) do
                    local val = v[k]
                    if val == nil then val = v[tonumber(k)] end
                    out[#out + 1] = ni .. '"' .. esc(k) .. '": '
                    enc(val, ni, out)
                    out[#out + 1] = i < #keys and ",\n" or "\n"
                end
                out[#out + 1] = ind .. "}"
            end
        else out[#out + 1] = "null" end
    end
    function JSON.encode(v) local out = {}; enc(v, "", out); return table.concat(out) end

    function JSON.decode(s)
        local pos = 1
        local function ws() pos = s:find("[^ \t\r\n]", pos) or (#s + 1) end
        local function err(m) error(string.format("JSON: %s na posição %d", m, pos), 0) end
        local function str()
            pos = pos + 1
            local out = {}
            while true do
                local c = s:sub(pos, pos)
                if c == "" then err("string sem fim") end
                if c == '"' then pos = pos + 1; break end
                if c == "\\" then
                    local e = s:sub(pos + 1, pos + 1)
                    local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f",
                                  ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
                    if map[e] then out[#out + 1] = map[e]; pos = pos + 2
                    elseif e == "u" then
                        local h = tonumber(s:sub(pos + 2, pos + 5), 16) or 63
                        out[#out + 1] = h < 128 and string.char(h) or (utf8 and utf8.char(h) or "?")
                        pos = pos + 6
                    else err("escape inválido") end
                else out[#out + 1] = c; pos = pos + 1 end
            end
            return table.concat(out)
        end
        local function val()
            ws()
            local c = s:sub(pos, pos)
            if c == "{" then
                pos = pos + 1; local t = {}
                ws(); if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
                while true do
                    ws(); if s:sub(pos, pos) ~= '"' then err("chave esperada") end
                    local k = str(); ws()
                    if s:sub(pos, pos) ~= ":" then err(": esperado") end
                    pos = pos + 1
                    t[k] = val(); ws()
                    local d = s:sub(pos, pos); pos = pos + 1
                    if d == "}" then return t end
                    if d ~= "," then err(", ou } esperado") end
                end
            elseif c == "[" then
                pos = pos + 1; local t = {}
                ws(); if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
                while true do
                    t[#t + 1] = val(); ws()
                    local d = s:sub(pos, pos); pos = pos + 1
                    if d == "]" then return t end
                    if d ~= "," then err(", ou ] esperado") end
                end
            elseif c == '"' then return str()
            elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
            elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
            elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
            else
                local n = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
                if not n or n == "" then err("valor inválido") end
                pos = pos + #n
                return tonumber(n) or err("número inválido")
            end
        end
        local r = val(); ws()
        if pos <= #s then err("lixo no fim") end
        return r
    end
end

---------------------------------------------------------------------------
-- Persistência do registro local: bodyshop_saved.json
--   { schema=1, nextId=n, cars={ {id, name, model, modelClass, exterior, interior, livery,
--     plate={l1..l4,color}, engineStage, roof, dirt, mud, rust, burn, wetness, spawner,
--     savedAt}, ... } }
-- Nunca usa endereço de ator como chave: o id é numérico e o modelo é o caminho da classe.
-- Escrita atômica (.tmp -> .bak -> arquivo); arquivo ilegível vira .corrupt-<data> e o registro
-- recomeça vazio, sem crash.
---------------------------------------------------------------------------
local function scriptDir()
    local src = debug.getinfo(1, "S").source
    local dir = type(src) == "string" and src:match("^@(.*[/\\])") or nil
    return dir
end

local function savePath()
    local override = rawget(_G, "MAFIABODYSHOP_SAVE_PATH")
    if type(override) == "string" and override ~= "" then return override end
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.configPath) == "string" then
        return bus.configPath:gsub("[^/\\]+$", "") .. "bodyshop_saved.json"
    end
    local dir = scriptDir()
    if dir then
        local parent = dir:gsub("[/\\][Ss]cripts[/\\]$", "/")
        if parent ~= dir then return parent .. "bodyshop_saved.json" end
        return dir .. "bodyshop_saved.json"
    end
    return "bodyshop_saved.json"
end

local function readFile(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
end

local function normalizePlate(p)
    if type(p) ~= "table" then return nil end
    local c = p.color or p.LettersColor
    local color = { R = 1, G = 1, B = 1, A = 1 }
    if type(c) == "table" then
        color.R = tonumber(c.R) or 1; color.G = tonumber(c.G) or 1
        color.B = tonumber(c.B) or 1; color.A = tonumber(c.A) or 1
    end
    return {
        l1 = math.floor(tonumber(p.l1 or p.LetterId1) or 1),
        l2 = math.floor(tonumber(p.l2 or p.LetterId2) or 2),
        l3 = math.floor(tonumber(p.l3 or p.LetterId3) or 3),
        l4 = math.floor(tonumber(p.l4 or p.LetterId4) or 4),
        color = color,
    }
end

local function normalizeRecord(r)
    if type(r) ~= "table" then return nil end
    local name, model = r.name, r.model
    if type(name) ~= "string" or name == "" then return nil end
    if type(model) ~= "string" or model == "" then return nil end
    local id = tonumber(r.id) or 0
    if id <= 0 then return nil end
    local function num(x, d) x = tonumber(x); if x == nil then return d end; return x end
    return {
        id = math.floor(id), name = name, model = model,
        modelClass = type(r.modelClass) == "string" and r.modelClass or "",
        exterior = type(r.exterior) == "string" and r.exterior or "Default",
        interior = type(r.interior) == "string" and r.interior or "Default",
        livery = type(r.livery) == "string" and r.livery or "Default",
        plate = normalizePlate(r.plate),
        engineStage = math.max(0, math.min(#CONFIG.ENGINE_MULTS - 1, math.floor(num(r.engineStage, 0)))),
        roof = (type(r.roof) == "boolean") and r.roof or nil,
        dirt = num(r.dirt, 0), mud = num(r.mud, 0), rust = num(r.rust, 0),
        burn = num(r.burn, 0), wetness = num(r.wetness, 0),
        spawner = type(r.spawner) == "string" and r.spawner or "",
        savedAt = type(r.savedAt) == "string" and r.savedAt or "",
    }
end

local function loadRegistry()
    local path = savePath()
    for _, p in ipairs({ path, path .. ".bak", path .. ".tmp" }) do
        local text = readFile(p)
        if text then
            local ok, d = pcall(JSON.decode, text)
            if ok and type(d) == "table" and type(d.cars) == "table" and type(d.nextId) == "number" then
                local cars = {}
                for _, r in ipairs(d.cars) do
                    local rec = normalizeRecord(r)
                    if rec then cars[#cars + 1] = rec end
                end
                table.sort(cars, function(a, b) return a.id < b.id end)
                S.saved, S.savedNextId = cars, math.max(1, math.floor(d.nextId))
                log(string.format("registro lido de %s: %d carro(s)", p, #cars))
                return
            end
            local bad = p .. ".corrupt-" .. os.date("%Y%m%d-%H%M%S")
            pcall(os.rename, p, bad)
            log("AVISO: registro ilegível em " .. p .. " (" .. tostring(d) .. "); movido para " .. bad)
        end
    end
    S.saved, S.savedNextId = {}, 1
    log("sem registro salvo: começando vazio (" .. path .. ")")
end

local function saveRegistry()
    if rawget(_G, "MAFIABODYSHOP_TEST_MODE") and type(rawget(_G, "MAFIABODYSHOP_SAVE_PATH")) ~= "string" then
        log("modo de teste: gravação desativada (defina MAFIABODYSHOP_SAVE_PATH)")
        return false
    end
    local d = { schema = 1, nextId = S.savedNextId, cars = S.saved }
    local text = JSON.encode(d)
    local path = savePath()
    local tmp, bak = path .. ".tmp", path .. ".bak"
    local f, err = io.open(tmp, "wb")
    if not f then log("ERRO ao gravar registro " .. tmp .. ": " .. tostring(err)); return false end
    local okw, werr = f:write(text)
    f:close()
    if not okw then
        log("ERRO ao gravar registro: " .. tostring(werr)); pcall(os.remove, tmp); return false
    end
    pcall(os.remove, bak)
    local hadOld = os.rename(path, bak)
    local okr, rerr = os.rename(tmp, path)
    if not okr then
        if hadOld then os.rename(bak, path) end
        log("ERRO ao trocar registro " .. path .. ": " .. tostring(rerr)); return false
    end
    if hadOld then os.remove(bak) end
    return true
end

loadRegistry()

---------------------------------------------------------------------------
-- Dinheiro / integrações. Sem MafiaEconomy a cobrança é ignorada (ambiente de teste); a UI não
-- anuncia isso como texto de debug e os erros técnicos vão só para o log.
---------------------------------------------------------------------------
local function economy()
    local e = rawget(_G, "MafiaEconomy")
    if type(e) == "table" and type(e.TrySpend) == "function" then return e end
    return nil
end

local function money()
    local e = economy()
    if not e or type(e.GetMoney) ~= "function" then return nil end
    local ok, v = pcall(e.GetMoney)
    if ok and type(v) == "number" then return v end
    return nil
end

local function spend(price)
    if not price or price <= 0 then return true end
    local e = economy()
    if not e then return true end
    local ok, r, why = pcall(e.TrySpend, price)
    if ok and r == true then return true end
    local tech = (ok and type(why) == "string") and why or "falha ao debitar"
    return false, tech
end

local function notifyChanged(v, item, value, price)
    local vd = rawget(_G, "MafiaVehicleDamage")
    if type(vd) == "table" and type(vd.Rebaseline) == "function" then
        pcall(vd.Rebaseline, v)
    end
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then
        pcall(bus.emit, "vehicle_customized", {
            vehicle = v, item = item, value = value, price = price, source = "bodyshop",
        })
    end
end

local function emitStateApplied(v, source)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then
        pcall(bus.emit, "vehicle_state_applied", { vehicle = v, source = source or "bodyshop" })
    end
end

---------------------------------------------------------------------------
-- Tabelas do carro (mesmo caminho verificado do MafiaEconomy)
---------------------------------------------------------------------------
local function rowNames(v, field)
    local lib = class(P.dtLib)
    local names = {}
    if not (valid(v) and valid(lib)) then return names end
    local ok = pcall(function()
        local dt = v[field]
        if not valid(dt) then return end
        local out = {}
        lib:GetDataTableRowNames(dt, out)
        for _, x in ipairs(out) do
            local n = x
            if type(x) == "userdata" and x.get then n = x:get() end
            names[#names + 1] = fnameString(n)
        end
    end)
    if not ok then log("não leu a tabela " .. tostring(field)) end
    return names
end

local function vehicleId(v)
    local ok, id = pcall(function() return v:GetVehicleId() end)
    if ok and id ~= nil then
        local s = fnameString(id)
        if s ~= "" and s ~= "None" then return s end
    end
    local n = nameOf(v) or "carro"
    n = n:match("([^%.]+)$") or n
    return (n:gsub("_C$", ""))
end

local function classPathOf(v)
    if not valid(v) then return nil end
    local c = nil
    pcall(function() c = v:GetClass() end)
    if not valid(c) then return nil end
    local ok, full = pcall(function() return c:GetFullName() end)
    if not ok or type(full) ~= "string" then return nil end
    local path = full:match("^Class%s+(.+)$") or full
    if path:sub(1, 1) ~= "/" then return nil end
    return path
end

-- "BP_Dufort30_C" -> "Dufort30" (chave estável para nome amigável e spawner).
local function modelKeyOf(v)
    local path = classPathOf(v)
    if not path then return nil end
    local leaf = path:match("([^%.]+)$") or path
    leaf = leaf:gsub("_C$", "")
    if leaf:sub(1, 3) == "BP_" then leaf = leaf:sub(4) end
    return leaf
end

local function friendlyModel(key)
    if type(key) ~= "string" or key == "" then return "Carro" end
    return (key:gsub("_", " "):gsub("(%l)(%u)", "%1 %2"))
end

---------------------------------------------------------------------------
-- Cor exterior / interior / livery (setters e getters verificados ao vivo)
---------------------------------------------------------------------------
local function applyExterior(v, name)
    if not valid(v) then return false end
    local ok = pcall(function() v:SetVehicleExteriorColorByName(FName(name)) end)
    return ok and pairName(readName(v, "GetExteriorColorName"), name)
end

local function applyInterior(v, name)
    if not valid(v) then return false end
    local ok = pcall(function() v:SetVehicleInteriorColorByName(FName(name)) end)
    return ok and pairName(readName(v, "GetInteriorColorName"), name)
end

local function applyLivery(v, name)
    if not valid(v) then return false end
    local ok = pcall(function() v:SetVehicleLiveryByName(FName(name)) end)
    return ok and pairName(readName(v, "GetLiveryName"), name)
end

local function readPaint(v)
    return {
        exterior = readName(v, "GetExteriorColorName") or "Default",
        interior = readName(v, "GetInteriorColorName") or "Default",
        livery = readName(v, "GetLiveryName") or "Default",
    }
end

---------------------------------------------------------------------------
-- Placa (FH13VehicleLicencePlateState: LetterId1..4 + LettersColor — struct simples verificada)
-- Só presets seguros: a faixa de LetterId não está confirmada; a cor é FLinearColor livre.
---------------------------------------------------------------------------
local function plateColorTable(c)
    if type(c) == "table" or type(c) == "userdata" then
        local r, g, b, a = nil, nil, nil, nil
        pcall(function() r, g, b, a = c.R, c.G, c.B, c.A end)
        if type(r) == "number" then
            return { R = r, G = type(g) == "number" and g or 1,
                     B = type(b) == "number" and b or 1, A = type(a) == "number" and a or 1 }
        end
    end
    return { R = 1, G = 1, B = 1, A = 1 }
end

local function readPlate(v)
    if not valid(v) then return nil end
    local ok, p = pcall(function() return v:GetVehicleLicencePlateState() end)
    if not ok or p == nil then return nil end
    local l1, l2, l3, l4, color
    pcall(function()
        l1, l2, l3, l4 = p.LetterId1, p.LetterId2, p.LetterId3, p.LetterId4
        color = p.LettersColor
    end)
    if type(l1) ~= "number" then return nil end
    return {
        l1 = math.floor(l1), l2 = math.floor(tonumber(l2) or l1),
        l3 = math.floor(tonumber(l3) or l1), l4 = math.floor(tonumber(l4) or l1),
        color = plateColorTable(color),
    }
end

local function samePlate(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    if a.l1 ~= b.l1 or a.l2 ~= b.l2 or a.l3 ~= b.l3 or a.l4 ~= b.l4 then return false end
    local ca, cb = a.color or {}, b.color or {}
    return math.abs((ca.R or 1) - (cb.R or 1)) < 0.02
        and math.abs((ca.G or 1) - (cb.G or 1)) < 0.02
        and math.abs((ca.B or 1) - (cb.B or 1)) < 0.02
end

local function applyPlate(v, plate)
    if not valid(v) or type(plate) ~= "table" then return false, "placa inválida" end
    local t = {
        LetterId1 = math.floor(plate.l1 or 1), LetterId2 = math.floor(plate.l2 or 2),
        LetterId3 = math.floor(plate.l3 or 3), LetterId4 = math.floor(plate.l4 or 4),
        LettersColor = plate.color or { R = 1, G = 1, B = 1, A = 1 },
    }
    local ok = pcall(function() v:SetVehicleLicencePlateState(t) end)
    if not ok then return false, "o carro recusou a placa" end
    local got = readPlate(v)
    if not got then return false, "leitura da placa não bateu" end
    if not samePlate(got, plate) then return false, "leitura da placa não bateu" end
    return true
end

---------------------------------------------------------------------------
-- Capota: só existe se o modelo expõe RoofComponentName ~= "None".
-- GetVehicleRoofState() -> bool; SetVehicleRoofState(bCollapsed, bInstant). Escrita não testada
-- ao vivo neste workspace: revalidar com re-leitura (feita abaixo) e marcar no notes.
---------------------------------------------------------------------------
local function roofSupported(v)
    if not valid(v) then return false end
    local n = nil
    pcall(function() n = v.RoofComponentName end)
    if n == nil then return false end
    local s = fnameString(n)
    return s ~= "" and s ~= "None"
end

local function readRoof(v)
    if not valid(v) then return nil end
    local ok, r = pcall(function() return v:GetVehicleRoofState() end)
    if not ok then return nil end
    if type(r) == "boolean" then return r end
    if type(r) == "table" or type(r) == "userdata" then
        local b = nil
        pcall(function() b = r.bRoofCollapsed or r.RoofCollapsed end)
        if type(b) == "boolean" then return b end
    end
    return nil
end

local function applyRoof(v, collapsed)
    if not valid(v) then return false, "carro inválido" end
    local ok = pcall(function() v:SetVehicleRoofState(collapsed == true, true) end)
    if not ok then return false, "o carro recusou a capota" end
    local got = readRoof(v)
    if got ~= (collapsed == true) then return false, "leitura da capota não bateu" end
    return true
end

---------------------------------------------------------------------------
-- Motor (UH13VehicleDriveWheeledICE): leitura e escrita de propriedades (verificado ao vivo)
---------------------------------------------------------------------------
local function driveOf(v)
    if not valid(v) then return nil end
    local d = nil
    pcall(function() d = v.H13VehicleDriveWheeledICE end)
    if valid(d) then return d end
    return nil
end

local function readEngine(v)
    local d = driveOf(v)
    if not valid(d) then return nil end
    local out = {}
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok, val = pcall(function() return d[k] end)
        if not ok or type(val) ~= "number" then return nil end
        out[k] = val
    end
    return out
end

local function engineValues(base, stage)
    local mult = CONFIG.ENGINE_MULTS[stage + 1] or 1.0
    local out = {}
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do out[k] = base[k] * mult end
    return out
end

local function applyEngine(v, base, stage)
    local d = driveOf(v)
    if not valid(d) or type(base) ~= "table" then return false, "este carro não tem motor ICE" end
    local want = engineValues(base, stage)
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok = pcall(function() d[k] = want[k] end)
        if not ok then return false, "falha ao gravar " .. k end
    end
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok, val = pcall(function() return d[k] end)
        if not ok or type(val) ~= "number" or math.abs(val - want[k]) > 0.02 then
            return false, "leitura não bateu em " .. k
        end
    end
    return true
end

local function engineMatches(v, base, stage)
    local d = driveOf(v)
    if not valid(d) or type(base) ~= "table" then return false end
    local want = engineValues(base, stage)
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok, val = pcall(function() return d[k] end)
        if not ok or type(val) ~= "number" or math.abs(val - want[k]) > 0.02 then return false end
    end
    return true
end

-- Chave de sessão por carro (endereço + nome). NUNCA persistida no arquivo.
local function engineKey(v)
    local a = addrOf(v)
    if not a then return nil end
    return tostring(a) .. ":" .. tostring(nameOf(v))
end

-- Base de motor conhecida na sessão. Só é consultada ao ABRIR o carro: durante a sessão,
-- S.original.engineBase é a referência (a prévia não pode re-basear o motor).
local function engineEntry(v)
    local key = engineKey(v)
    if not key then return nil end
    local e = S.engineByCar[key]
    local cur = readEngine(v)
    if not cur then return nil end
    if type(e) ~= "table" or type(e.base) ~= "table" then
        e = { base = cur, stage = 0 }
        S.engineByCar[key] = e
        return e
    end
    if not engineMatches(v, e.base, e.stage or 0) then
        e.base, e.stage = cur, 0
    end
    return e
end

---------------------------------------------------------------------------
-- Rodas: componentes StaticMeshComponent por nome + livery (WheelMesh1/2, soft pointers).
-- Nada é liberado para o jogador antes de TestWheels provar uma mudança real de mesh.
---------------------------------------------------------------------------
local function isStaticMesh(o)
    local cls = class(P.staticMesh)
    if not (valid(o) and valid(cls)) then return false end
    local ok, r = pcall(function() return o:IsA(cls) end)
    return ok and r == true
end

local function isStaticMeshComponent(o)
    local cls = class(P.staticMeshComp)
    if not (valid(o) and valid(cls)) then return false end
    local ok, r = pcall(function() return o:IsA(cls) end)
    return ok and r == true
end

local function meshOf(comp)
    if not valid(comp) then return nil end
    local m = nil
    pcall(function() m = comp.StaticMesh end)
    if valid(m) then return m end
    return nil
end

local function meshName(mesh)
    if not valid(mesh) then return "nil" end
    local n = nameOf(mesh)
    if not n then return "mesh" end
    return (n:gsub("^StaticMesh%s+", ""))
end

local function wheelSnapshot(v)
    local out = {}
    if not valid(v) then return out end
    for _, name in ipairs(CONFIG.WHEEL_COMPONENT_NAMES) do
        local comp = nil
        pcall(function() comp = v[name] end)
        if isStaticMeshComponent(comp) then
            out[#out + 1] = { name = name, comp = comp, mesh = meshOf(comp) }
        end
    end
    return out
end

local function snapshotEqual(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i].name ~= b[i].name or meshName(a[i].mesh) ~= meshName(b[i].mesh) then return false end
    end
    return true
end

local function restoreWheelSnapshot(snap)
    if type(snap) ~= "table" then return false end
    local okAll = true
    for _, s in ipairs(snap) do
        if valid(s.comp) then
            local ok = pcall(function() s.comp:SetStaticMesh(s.mesh) end)
            if not ok then okAll = false end
        else
            okAll = false
        end
    end
    return okAll
end

local function readWheels(v)
    local out = {}
    if not valid(v) then return out end
    for _, k in ipairs({ "AxleFront", "AxleRear" }) do
        local ax = nil
        pcall(function() ax = v[k] end)
        if valid(ax) then
            local ok, val = pcall(function() return ax.WheelVisualType end)
            if ok and type(val) == "number" then out[k] = val end
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Assets /Game: LoadAsset uma vez e fixado num ObjectLibrary no RootSet (regra do GC do brief).
-- Só em ações pontuais (aplicar/trazer/salvar/teste de rodas), nunca em loop.
---------------------------------------------------------------------------
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end
local function usable(o) return valid(o) and not condemned(o) end

local function pinLibrary()
    local lib = rawget(_G, "MAFIABODYSHOP_PIN")
    if usable(lib) then return lib end
    local libCls = class(P.objectLibrary)
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local pk = valid(eng) and eng:GetOuter() or nil
        if valid(pk) and pk:GetFullName() == "Package /Engine/Transient" then pkg = pk end
    end)
    if not (usable(libCls) and valid(pkg)) then return nil end
    local name = string.format("MafiaBodyshop_Pin_%d", os.time())
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName(name), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIABODYSHOP_PIN = created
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

local ASSETS = rawget(_G, "MAFIABODYSHOP_assets")
if type(ASSETS) ~= "table" then ASSETS = {}; _G.MAFIABODYSHOP_assets = ASSETS end
local FAIL_AT = {}
local function gameAsset(path)
    if type(path) ~= "string" or path == "" then return nil end
    local o = ASSETS[path]
    if o ~= nil then
        if usable(o) then return o end
        ASSETS[path] = nil
    end
    if FAIL_AT[path] and os.clock() - FAIL_AT[path] < 20 then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    if not ok or not usable(loaded) then
        FAIL_AT[path] = os.clock(); log("não carregou: " .. path); return nil
    end
    if not pinObject(loaded) then
        FAIL_AT[path] = os.clock(); log("não fixou: " .. path); return nil
    end
    ASSETS[path] = loaded
    return loaded
end

local function loadStaticMesh(path)
    local o = gameAsset(path)
    if not isStaticMesh(o) then
        if o ~= nil then log("asset não é StaticMesh: " .. path) end
        return nil
    end
    return o
end

---------------------------------------------------------------------------
-- Elegibilidade: só carro comum, não carro de missão, não carcaça/em chamas, a pé.
---------------------------------------------------------------------------
local function actorTags(actor)
    local names = {}
    pcall(function()
        local tags = actor.Tags
        for i = 1, #tags do names[#names + 1] = fnameString(tags[i]) end
    end)
    return names
end

local function missionTagged(v)
    for _, t in ipairs(actorTags(v)) do
        local l = t:lower()
        if l:find("mafiavehicledamagewreck", 1, true) then return true, "carcaça" end
        for _, bad in ipairs(CONFIG.MISSION_TAG_SUBSTRINGS) do
            if l:find(bad, 1, true) then return true, "tag de missão: " .. t end
        end
    end
    return false
end

local function distance2D(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy) / 100.0 -- cm -> m
end

local function playerInVehicle(v)
    local ok, inside = pcall(function() return v:IsPlayerInVehicle() end)
    return ok and inside == true
end

local function eligible(v)
    if not valid(v) then return false, "carro inválido" end
    if playerInVehicle(v) then return false, "saia do carro para abrir o bodyshop" end
    local bad, why = missionTagged(v)
    if bad then return false, why end
    local vd = rawget(_G, "MafiaVehicleDamage")
    if type(vd) == "table" and type(vd.StageOf) == "function" then
        local ok, stage = pcall(vd.StageOf, v)
        if ok and (stage == "burning" or stage == "wreck") then return false, "carro em chamas/destruído" end
    end
    return true
end

local function missionContextOk(pawn)
    if CONFIG.ALLOW_IN_MISSIONS then return true end
    local lib, cls = class(P.subsysLib), class(P.missionSubsys)
    if not (valid(lib) and valid(cls)) then return true end
    local ok, ms = pcall(function() return lib:GetWorldSubsystem(pawn, cls) end)
    if not ok or not valid(ms) then return true end
    local okMode, mode = pcall(function() return ms:GetProgressionMode() end)
    if not okMode or mode == nil then return true end
    local tag = ""
    pcall(function() tag = fnameString(mode.TagName) end)
    if not tag:find("FreeRide", 1, true) then return false end
    local okJob, job = pcall(function() return ms:IsActiveJobActivity() end)
    if okJob and job == true then return false end
    return true
end

---------------------------------------------------------------------------
-- Carros por perto (uma varredura pontual, só ao abrir pela tecla; nunca em loop)
---------------------------------------------------------------------------
local function getAllVehicles()
    local gs, w, cls = UEHelpers.GetGameplayStatics(), getWorld(), class(P.vehicle)
    if not (valid(gs) and w and valid(cls)) then return {} end
    local arr = {}
    local ok = pcall(function() gs:GetAllActorsOfClass(w, cls, arr) end)
    if not ok then log("GetAllActorsOfClass falhou") return {} end
    local out = {}
    for _, e in ipairs(arr) do
        local a = nil
        pcall(function() a = e:get() end)
        if valid(a) then out[#out + 1] = a end
    end
    return out
end

local function findNearbyVehicle(pawn)
    local ppos = nil
    pcall(function() ppos = pawn:K2_GetActorLocation() end)
    if not ppos then return nil end
    local best, bestD = nil, CONFIG.RANGE_M
    for _, v in ipairs(getAllVehicles()) do
        if valid(v) then
            local loc = nil
            pcall(function() loc = v:K2_GetActorLocation() end)
            if loc and math.abs(loc.Z - ppos.Z) <= CONFIG.MAX_DZ_M * 100 then
                local d = distance2D(ppos, loc)
                if d <= bestD then best, bestD = v, d end
            end
        end
    end
    return best, bestD
end

---------------------------------------------------------------------------
-- Oficinas físicas (CONFIG.SHOPS) e câmera cinematográfica.
--
-- Fluxo: o carro para na vaga (loc), o jogador desce e fica na área (radius). A cada passo do
-- vigia o módulo procura um carro elegível na vaga (varredura espaçada de 2 s, só dentro da
-- oficina) e mostra "E — OFICINA" pela MafiaUI. O E é dividido com a entrada nativa do jogo:
-- quando o jogo oferece "entrar no carro" (Interactable_Enter em alcance/available), o prompt da
-- oficina NÃO aparece — o E continua sendo entrar. Assim não há bloqueio nenhum no carro e o
-- jogador nunca fica preso: basta andar até a porta para entrar, ou ficar ao lado para a oficina.
---------------------------------------------------------------------------
local function shopRadiusM(shop)
    return tonumber(shop.radius) or CONFIG.SHOP_RADIUS_M
end

local function shopBayRadiusM(shop)
    return tonumber(shop.bayRadius) or CONFIG.SHOP_BAY_RADIUS_M
end

local function shopAtPlayer(pawn)
    local p = nil
    pcall(function() p = pawn:K2_GetActorLocation() end)
    if not p then return nil end
    for _, s in ipairs(CONFIG.SHOPS) do
        if type(s) == "table" and type(s.loc) == "table" and type(s.loc.X) == "number" then
            local d = distance2D(p, s.loc)
            if d <= shopRadiusM(s)
                and math.abs(p.Z - (s.loc.Z or p.Z)) <= 400 then -- 4 m de diferença vertical
                return s, p, d
            end
        end
    end
    return nil, p
end

-- Oficina dona da vaga onde o carro está (usado pelo G móvel para herdar título/câmera/spawn).
local function shopForVehicle(v)
    local loc = nil
    pcall(function() loc = v:K2_GetActorLocation() end)
    if not loc then return nil end
    for _, s in ipairs(CONFIG.SHOPS) do
        if type(s) == "table" and type(s.loc) == "table" and type(s.loc.X) == "number"
            and distance2D(loc, s.loc) <= shopBayRadiusM(s) then
            return s
        end
    end
    return nil
end

-- Velocidade como escalar (GetVelocitySize/GetForwardVelocity): sem leitura de struct por ator
-- no ciclo de 2 s. Se os dois campos faltarem, conta como parado (o raio da vaga é curto).
local function vehicleSpeedCms(v)
    local size = nil
    pcall(function() size = v:GetVelocitySize() end)
    if type(size) == "number" then return math.abs(size) end
    local f = nil
    pcall(function() f = v:GetForwardVelocity() end)
    if type(f) == "number" then return math.abs(f) end
    return 0
end

-- Carro parado na vaga: mais próximo de loc dentro de bayRadius (elegível). Uma varredura
-- GetAllActorsOfClass por passo de SHOP_SCAN_SEC, nunca por frame.
local function vehicleInBay(shop)
    if not (shop and shop.loc) then return nil end
    local best, bestD = nil, shopBayRadiusM(shop)
    for _, v in ipairs(getAllVehicles()) do
        if valid(v) then
            local loc = nil
            pcall(function() loc = v:K2_GetActorLocation() end)
            if loc and math.abs(loc.Z - (shop.loc.Z or loc.Z)) <= CONFIG.MAX_DZ_M * 100 then
                local d = distance2D(loc, shop.loc)
                if d <= bestD and vehicleSpeedCms(v) <= CONFIG.SHOP_PARK_MAX_CMS and eligible(v) then
                    best, bestD = v, d
                end
            end
        end
    end
    return best, bestD
end

local function hidePromptText()
    if not S.promptShown then return end
    S.promptShown = false
    local ui = mafiaUI()
    if ui and type(ui.Prompt) == "function" then pcall(ui.Prompt, "") end
end

local function clearPrompt(reason)
    hidePromptText()
    S.promptShop = nil
    S.promptVehicle = nil
end

-- A entrada nativa (E do jogo) está disponível agora? Mesmos campos que o MafiaCarTheft usa
-- (Interactable_Enter.InteractableState + PrimaryInteraction.CurrentInteractState; leituras
-- protegidas: campo ausente conta como "não disponível"). Quando o jogo oferece a entrada, o
-- prompt da oficina não aparece: o E da porta continua sendo entrar no carro.
local INTERACTABLE_IN_RANGE = 3
local INTERACTABLE_BEST = 4
local INTERACTION_AVAILABLE = 2

local function nativeEntryAvailable(v)
    if not valid(v) then return false end
    local blocked = false
    pcall(function() blocked = v:IsPlayerEnteringBlocked() == true end)
    if blocked then return false end
    local comp = nil
    pcall(function() comp = v.Interactable_Enter end)
    if not valid(comp) then return false end
    local state = nil
    pcall(function() state = comp.InteractableState end)
    if state ~= INTERACTABLE_IN_RANGE and state ~= INTERACTABLE_BEST then return false end
    local interaction = nil
    pcall(function() interaction = comp.PrimaryInteraction end)
    if not valid(interaction) then return false end
    local cur = nil
    pcall(function() cur = interaction.CurrentInteractState end)
    return cur == INTERACTION_AVAILABLE
end

local function showPrompt(shop, v)
    local ui = mafiaUI()
    if not (ui and type(ui.Prompt) == "function") then
        if not S.promptNoUi then S.promptNoUi = true; log("oficina: MafiaUI ausente; prompt indisponível") end
        return false
    end
    S.promptShop = shop
    S.promptVehicle = { obj = v, addr = addrOf(v), name = nameOf(v) }
    local nowS = os.time()
    if not S.promptShown then
        local okP, shown = pcall(ui.Prompt, T("Oficina", "Body shop"), CONFIG.PROMPT_KEY)
        if not (okP and shown) then
            if not S.promptNoUi then
                S.promptNoUi = true
                log("oficina: MafiaUI.Prompt falhou; prompt indisponível")
            end
            return false
        end
        S.promptShown, S.promptAt = true, nowS
        log("oficina: prompt E na vaga (" .. tostring(shop.name or shop.id) .. ")")
    elseif not S.promptAt or nowS - S.promptAt >= 2 then
        -- O MafiaUI reconstrói o widget na troca de mundo; reemite de 2 em 2 s enquanto mostrado.
        S.promptAt = nowS
        local okP, shown = pcall(ui.Prompt, T("Oficina", "Body shop"), CONFIG.PROMPT_KEY)
        if not (okP and shown) then S.promptShown = false end
    end
    return true
end

-- Chamado pelo vigia (500 ms). Não roda com o painel aberto.
local function shopWatch()
    if #CONFIG.SHOPS == 0 then
        if S.promptShown then clearPrompt("sem oficinas") end
        return
    end
    if S.open then return end
    if rawget(_G, "MAFIABODYSHOP_TEST_MODE") then return end
    if not S.enabled then return clearPrompt("desligado") end
    if gamePaused() then return clearPrompt("pausado") end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        if ok and open then return clearPrompt("menu aberto") end
    end
    local pawn = getPlayer()
    if not pawn then return clearPrompt("sem jogador") end
    local attached = nil
    pcall(function() attached = pawn:GetAttachParentActor() end)
    if valid(attached) then return clearPrompt("dentro de veículo") end

    -- A mesma porta de missão/job do openFor, checada a cada 2 s (não oferece o que vai recusar).
    local now = os.time()
    if not S.missionOkAt or now - S.missionOkAt >= CONFIG.SHOP_SCAN_SEC then
        S.missionOkAt = now
        S.missionOk = missionContextOk(pawn)
    end
    if S.missionOk == false then return clearPrompt("fora do Free Ride/job") end

    local shop, ppos = shopAtPlayer(pawn)
    if not shop then return clearPrompt("saiu") end

    -- Varredura espaçada: 2 s enquanto não há carro; 10 s quando um já está na vaga (o carro
    -- guardado é revalidado a cada passo e largado se sair do raio da vaga).
    local haveBay = type(S.bayVehicle) == "table" and valid(S.bayVehicle.obj)
    local due = S.bayScanShop ~= shop.id or not S.bayScanAt
        or now - S.bayScanAt >= (haveBay and CONFIG.SHOP_RESCAN_SEC or CONFIG.SHOP_SCAN_SEC)
    if due then
        S.bayScanShop, S.bayScanAt = shop.id, now
        local v = vehicleInBay(shop)
        S.bayVehicle = valid(v) and { obj = v, addr = addrOf(v), name = nameOf(v) } or nil
    end
    local b = S.bayVehicle
    if not (type(b) == "table" and valid(b.obj) and addrOf(b.obj) == b.addr
            and nameOf(b.obj) == b.name) then
        return clearPrompt("sem carro na vaga")
    end
    local vloc = nil
    pcall(function() vloc = b.obj:K2_GetActorLocation() end)
    if not vloc or distance2D(vloc, shop.loc) > shopBayRadiusM(shop) + 0.5 then
        S.bayVehicle, S.bayScanAt = nil, nil
        return clearPrompt("carro saiu da vaga")
    end
    if distance2D(ppos, vloc) > CONFIG.RANGE_M then
        return clearPrompt("longe do carro")
    end
    -- O E da porta é a entrada nativa; a oficina só aparece quando o jogo não está oferecendo entrar.
    if nativeEntryAvailable(b.obj) then return clearPrompt("entrada nativa") end
    showPrompt(shop, b.obj)
end

---------------------------------------------------------------------------
-- Câmera cinematográfica: camera actor nativo (/Script/Engine.CameraActor), órbita lenta em
-- volta do carro, com volta para o pawn ao fechar. Qualquer falha cai na câmera normal.
---------------------------------------------------------------------------
local function cameraClass()
    return class("/Script/Engine.CameraActor")
end

-- Lua 5.4 não tem math.atan2 (o atan de 2 args já é atan2); LuaJIT tem math.atan2.
local function atan2(y, x)
    if math.atan2 then return math.atan2(y, x) end
    return math.atan(y, x)
end

local function lookRotation(from, to)
    local dx, dy, dz = to.X - from.X, to.Y - from.Y, to.Z - from.Z
    local flat = math.sqrt(dx * dx + dy * dy)
    return { Pitch = math.deg(atan2(dz, flat)), Yaw = math.deg(atan2(dy, dx)), Roll = 0 }
end

local function cameraStop(reason)
    if rawget(_G, "MAFIABODYSHOP_camLoop") then
        pcall(CancelDelayedAction, _G.MAFIABODYSHOP_camLoop)
        _G.MAFIABODYSHOP_camLoop = nil
    end
    _G.MAFIABODYSHOP_camGen = {}
    local c = S.cam
    S.cam = nil
    if type(c) ~= "table" then return end
    local pc = getPC()
    local cam, camAddr = c.obj, c.addr

    -- Devolve o jogador se o view target ainda for a nossa câmera (ou um alvo inválido).
    local function restorePlayer(blend)
        if not valid(pc) then return end
        local back = getPlayer()
        if not valid(back) then pcall(function() back = pc.Pawn end) end
        if valid(back) then
            pcall(function()
                pc:SetViewTargetWithBlend(back, blend or CONFIG.CAMERA_BLEND_S, 4, 0.5, false)
            end)
        end
    end
    local function currentlyCam()
        if not valid(pc) then return false end
        local t = nil
        pcall(function() t = pc:GetViewTarget() end)
        return valid(t) and addrOf(t) == camAddr
    end
    local function viewBroken()
        if not valid(pc) then return false end
        local t = nil
        pcall(function() t = pc:GetViewTarget() end)
        return t == nil or not valid(t)
    end

    if currentlyCam() or viewBroken() then restorePlayer() end
    if not valid(cam) then return end

    -- Destruir só depois que o blend sair da câmera: o camera manager ainda pode estar usando
    -- o ator pendurado. Se o blend não terminar (pausa/morte), insiste por ~3 s e depois força.
    local tries = 0
    local function tryDestroy()
        tries = tries + 1
        if not valid(cam) then return end
        if currentlyCam() or viewBroken() then
            if tries <= 15 then
                restorePlayer(0.2)
                ExecuteWithDelay(200, function() ExecuteInGameThread(tryDestroy) end)
                return
            end
            restorePlayer(0.0)
        end
        if valid(cam) then pcall(function() cam:K2_DestroyActor() end) end
    end
    ExecuteWithDelay(math.floor((CONFIG.CAMERA_BLEND_S + 0.4) * 1000), function()
        ExecuteInGameThread(tryDestroy)
    end)
    log("câmera: voltou ao jogador (" .. tostring(reason or "fechou") .. ")")
end

local function cameraStart(v, shop)
    if not CONFIG.CAMERA then return end
    local world, pc = getWorld(), getPC()
    if not (world and pc) then return end
    local car = nil
    pcall(function() car = v:K2_GetActorLocation() end)
    if not car then return end
    local cls = cameraClass()
    if not valid(cls) then return end
    cameraStop("reabriu")

    local center = { X = car.X, Y = car.Y, Z = car.Z + CONFIG.CAMERA_LOOK_Z_CM }
    local angle = tonumber(shop and shop.camAngle)
    if not angle then
        angle = 35
        local pawn = getPlayer()
        if valid(pawn) then
            local ppos = nil
            pcall(function() ppos = pawn:K2_GetActorLocation() end)
            if ppos then angle = math.deg(atan2(ppos.Y - center.Y, ppos.X - center.X)) + 20 end
        end
    end

    local function orbitPoint(a)
        local rad = math.rad(a)
        local r = CONFIG.CAMERA_RADIUS_M * 100
        return { X = center.X + math.cos(rad) * r, Y = center.Y + math.sin(rad) * r,
                 Z = center.Z + CONFIG.CAMERA_HEIGHT_M * 100 }
    end
    local function place(cam, a)
        local loc = orbitPoint(a)
        pcall(function() cam:K2_SetActorLocation(loc, false, {}, true) end)
        pcall(function() cam:K2_SetActorRotation(lookRotation(loc, center), true) end)
    end

    local loc0 = orbitPoint(angle)
    local ok, cam = pcall(function() return world:SpawnActor(cls, loc0, lookRotation(loc0, center)) end)
    if not (ok and valid(cam)) then log("câmera: spawn falhou; seguindo sem câmera"); return end
    pcall(function() cam.CameraComponent:SetFieldOfView(CONFIG.CAMERA_FOV) end)
    local okBlend = pcall(function()
        pc:SetViewTargetWithBlend(cam, CONFIG.CAMERA_BLEND_S, 4, 0.5, false)
    end)
    if not okBlend then
        log("câmera: SetViewTargetWithBlend recusou; seguindo sem câmera")
        pcall(function() cam:K2_DestroyActor() end)
        return
    end
    S.cam = { obj = cam, addr = addrOf(cam), center = center, angle = angle,
              car = v, carAddr = addrOf(v), pc = pc, pcAddr = addrOf(pc) }
    log("câmera: orbitando o carro")

    local gen = {}
    _G.MAFIABODYSHOP_camGen = gen
    local ticks = 0
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.CAMERA_MS, function()
        if _G.MAFIABODYSHOP_camGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        local c = S.cam
        if not (S.open and type(c) == "table" and valid(c.obj)) then
            if handle then pcall(CancelDelayedAction, handle) end
            _G.MAFIABODYSHOP_camLoop = nil
            return true
        end
        -- O carro assenta/rola alguns cm ao estacionar; recentra a cada ~2 s (uma leitura só).
        ticks = ticks + 1
        if ticks % 20 == 0 and valid(c.car) and addrOf(c.car) == c.carAddr then
            local l = nil
            pcall(function() l = c.car:K2_GetActorLocation() end)
            if l then
                center.X, center.Y, center.Z = l.X, l.Y, l.Z + CONFIG.CAMERA_LOOK_Z_CM
            end
        end
        c.angle = (c.angle + CONFIG.CAMERA_ORBIT_DEG) % 360
        place(c.obj, c.angle)
        -- O jogo pode trocar o view target (modos de câmera nativos); reafirma se acontecer.
        -- Se ele recusar por ~3 s seguidos, desiste e volta à câmera do jogador.
        -- O PlayerController é guardado no início (getPC() é FindAllOf; nada de busca em loop);
        -- só é readquirido, no máximo 1x/s, se o guardado morrer.
        local pc2 = c.pc
        if not (valid(pc2) and addrOf(pc2) == c.pcAddr) then
            if not c.pcAt or os.time() - c.pcAt >= 1 then
                c.pcAt = os.time()
                pc2 = getPC()
                c.pc, c.pcAddr = pc2, (valid(pc2) and addrOf(pc2)) or nil
            else
                pc2 = nil
            end
        end
        if valid(pc2) then
            local cur = nil
            pcall(function() cur = pc2:GetViewTarget() end)
            if valid(cur) and addrOf(cur) == c.addr then
                c.miss = 0
            else
                c.miss = (c.miss or 0) + 1
                if c.miss <= 30 then
                    pcall(function() pc2:SetViewTargetWithBlend(c.obj, 0.2, 2, 0.5, false) end)
                elseif not c.missLogged then
                    c.missLogged = true
                    log("câmera: o jogo não aceitou o view target; voltando à câmera normal")
                    cameraStop("view target recusado")
                    return true
                end
            end
        end
        return false
    end)
    _G.MAFIABODYSHOP_camLoop = handle
end

---------------------------------------------------------------------------
-- TestWheels: diagnóstico dos dois caminhos de roda. NÃO altera nada de forma permanente:
-- restaura os meshes originais no fim. Só marca S.wheelsProven quando um caminho realmente
-- mudou o StaticMesh de algum componente (prova objetiva; a confirmação visual é humana).
-- ORDEM DE SEGURANÇA (2026-11-27): A primeiro (SetStaticMesh, sem soft pointer). B
-- (SetVehicleWheelVisuals, que faz marshalling de TSoftObjectPtr e pode derrubar o jogo) só roda
-- se opts.pathB == true, ou se A não mudou nada. Assim o primeiro contato com rodas é o caminho
-- mais seguro.
--   A) SetStaticMesh nos componentes (WheelMeshFL/FR/BL/BR, Wheel_BR_MB, ...), com um mesh
--      alternativo: opts.meshPath; senão CONFIG.WHEEL_TEST_MESH_PATH (candidato universal,
--      validado por LoadAsset+IsA, pode não existir); senão a troca entre meshes distintos que o
--      próprio modelo já usa (dianteira x traseira).
--   B) SetVehicleWheelVisuals com TSoftObjectPtr lido de PendingLiveryItem.WheelMesh1/2.
-- WheelVisualType é só diagnosticado (leitura); nunca escrito.
---------------------------------------------------------------------------
local function TestWheels(opts)
    opts = type(opts) == "table" and opts or {}
    local v = opts.vehicle
    if not valid(v) then v = S.car and S.car.obj or nil end
    if not valid(v) then
        local p = getPlayer()
        if p then v = findNearbyVehicle(p) end
    end
    if not valid(v) then return { ok = false, reason = "sem carro" } end

    local result = {
        ok = false, reason = "", components = 0, changed = false, restored = false,
        a = {}, b = {}, wheelVisualType = readWheels(v), names = {},
    }
    local before = wheelSnapshot(v)
    result.components = #before
    for _, s in ipairs(before) do result.names[#result.names + 1] = s.name .. "=" .. meshName(s.mesh) end
    if #before == 0 then
        result.reason = "nenhum componente de roda reconhecido"
        log("TestWheels: " .. result.reason)
        return result
    end

    -- Caminho A (primeiro, sem soft pointer).
    local assignment = {}
    local meshPath = type(opts.meshPath) == "string" and opts.meshPath or CONFIG.WHEEL_TEST_MESH_PATH
    local meshObj = nil
    if type(meshPath) == "string" and meshPath ~= "" then
        meshObj = loadStaticMesh(meshPath)
        result.a.meshPath = meshPath
        result.a.meshLoaded = meshObj ~= nil
    end
    if meshObj then
        for _, s in ipairs(before) do assignment[#assignment + 1] = { name = s.name, mesh = meshObj } end
    else
        -- Sem asset externo: troca entre os meshes distintos que o carro já tem (se houver 2+).
        local distinct, order = {}, {}
        for _, s in ipairs(before) do
            local key = meshName(s.mesh)
            if not distinct[key] then distinct[key] = s.mesh; order[#order + 1] = key end
        end
        if #order >= 2 then
            local first, second = distinct[order[1]], distinct[order[2]]
            for i, s in ipairs(before) do
                assignment[#assignment + 1] = { name = s.name, mesh = (i % 2 == 1) and second or first }
            end
        end
    end
    result.a.assignment = #assignment
    if #assignment > 0 then
        local okAll = true
        for _, a in ipairs(assignment) do
            local comp = nil
            for _, s in ipairs(before) do if s.name == a.name then comp = s.comp; break end end
            if valid(comp) and valid(a.mesh) then
                local ok = pcall(function() comp:SetStaticMesh(a.mesh) end)
                if not ok then okAll = false end
            else
                okAll = false
            end
        end
        result.a.applied = okAll
        result.a.changed = not snapshotEqual(before, wheelSnapshot(v))
    else
        result.a.applied = false
        result.a.reason = "sem mesh alternativo (passe opts.meshPath com o caminho completo)"
    end
    restoreWheelSnapshot(before)
    result.a.restored = snapshotEqual(before, wheelSnapshot(v))

    -- Caminho B: só depois de A e só com opt-in ou quando A não mudou nada.
    local allowB = opts.pathB == true or result.a.changed ~= true
    result.b.enabled = allowB
    if allowB then
        local item, soft1, soft2 = nil, nil, nil
        pcall(function() item = v.PendingLiveryItem end)
        if item ~= nil then
            pcall(function() soft1 = item.WheelMesh1 end)
            pcall(function() soft2 = item.WheelMesh2 end)
        end
        result.b.soft1 = type(soft1)
        result.b.soft2 = type(soft2)
        if soft1 ~= nil or soft2 ~= nil then
            local okCall, err = pcall(function() v:SetVehicleWheelVisuals(soft1, soft2) end)
            result.b.called = okCall
            result.b.error = okCall and nil or tostring(err)
            local after = wheelSnapshot(v)
            result.b.changed = not snapshotEqual(before, after)
            restoreWheelSnapshot(before)
            result.b.restored = snapshotEqual(before, wheelSnapshot(v))
        else
            result.b.called = false
            result.b.error = "PendingLiveryItem sem WheelMesh1/2"
        end
    else
        result.b.skipped = true
        result.b.reason = "caminho A já mudou; B não tentado (use opts.pathB=true)"
    end

    if not snapshotEqual(before, wheelSnapshot(v)) then restoreWheelSnapshot(before) end
    result.restored = snapshotEqual(before, wheelSnapshot(v))

    result.changed = result.a.changed == true or result.b.changed == true
    result.ok = result.changed and result.restored
    if result.changed then
        if result.a.changed then
            S.wheelProof = { kind = "A", assignment = assignment }
        else
            S.wheelProof = { kind = "B" }
        end
        S.wheelsProven = true
        result.proven = true
        log("TestWheels: PROVADO (" .. tostring(S.wheelProof.kind) .. "); meshes restaurados=" .. tostring(result.restored))
    else
        result.reason = "nenhum caminho mudou o mesh das rodas"
        log("TestWheels: " .. result.reason)
    end
    return result
end

---------------------------------------------------------------------------
-- Registro local: recriar o estado pago de um carro em outro carro (ou num carro novo).
-- Ordem de aplicação: livery ANTES das cores, depois placa, sujeira etc., motor, e (no spawn)
-- destravar interações + ligar ao entrar. Nada de save/missão; emite vehicle_state_applied.
---------------------------------------------------------------------------
local function recordById(id)
    local n = tonumber(id)
    if not n then return nil end
    for _, r in ipairs(S.saved) do if r.id == n then return r end end
    return nil
end

local function recordByName(name)
    if type(name) ~= "string" then return nil end
    local l = name:lower()
    for _, r in ipairs(S.saved) do if r.name:lower() == l then return r end end
    return nil
end

local function spawnerPathForModel(model)
    if type(model) ~= "string" or model == "" then return nil end
    return string.format(
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_%s.BP_Spawner_Vehicle_%s_C",
        model, model)
end

local function spawnerPathOf(v)
    local key = modelKeyOf(v)
    return key and spawnerPathForModel(key) or nil
end

local function readDirt(v)
    if not valid(v) then return {} end
    return {
        dirt = readFloat(v, "GetVehicleDirt") or 0,
        mud = readFloat(v, "GetVehicleMud") or 0,
        rust = readFloat(v, "GetVehicleRust") or 0,
        burn = readFloat(v, "GetVehicleBurn") or 0,
        wetness = readFloat(v, "GetVehicleWetness") or 0,
    }
end

local function applyDirt(v, rec)
    if not valid(v) or type(rec) ~= "table" then return end
    local function call(label, fn)
        local ok, err = pcall(fn)
        if not ok then log("sujeira: " .. label .. " falhou: " .. tostring(err)) end
    end
    if type(rec.dirt) == "number" then call("dirt", function() v:SetVehicleDirt(rec.dirt, true) end) end
    if type(rec.mud) == "number" then call("mud", function() v:SetVehicleMud(rec.mud, true) end) end
    if type(rec.rust) == "number" then call("rust", function() v:SetVehicleRust(rec.rust) end) end
    if type(rec.burn) == "number" then call("burn", function() v:SetVehicleBurn(rec.burn) end) end
    if type(rec.wetness) == "number" then call("wetness", function() v:SetVehicleWetness(rec.wetness, true) end) end
end

local function recordMatchesModel(v, rec)
    local cls, key = classPathOf(v), modelKeyOf(v)
    if rec.modelClass ~= "" and cls and rec.modelClass == cls then return true end
    if key and rec.model and key:lower() == rec.model:lower() then return true end
    return false
end

-- baseOverride: base de motor do carro atual (S.original.engineBase), para não empilhar estágio.
local function applyRecordToVehicle(v, rec, baseOverride, spawned)
    if not (valid(v) and type(rec) == "table") then return false, "carro/registro inválido" end
    if not recordMatchesModel(v, rec) then return false, "modelo diferente" end

    local okL = applyLivery(v, rec.livery or "Default")
    local okE = applyExterior(v, rec.exterior or "Default")
    local okI = applyInterior(v, rec.interior or "Default")
    if not (okL and okE and okI) then log("registro: uma cor/livery não foi aceita") end

    if rec.plate then
        local okP, whyP = applyPlate(v, rec.plate)
        if not okP then log("registro: placa falhou: " .. tostring(whyP)) end
    end

    applyDirt(v, rec)

    -- Aplica inclusive o estágio 0 (volta ao original), para que um registro "de fábrica"
    -- realmente desfaça um motor que estava tunado no carro de destino.
    local base = baseOverride or readEngine(v)
    if type(base) == "table" then
        local okM, whyM = applyEngine(v, base, rec.engineStage or 0)
        if not okM then log("registro: motor falhou: " .. tostring(whyM)) end
    end

    if rec.roof ~= nil and roofSupported(v) then
        local okR, whyR = applyRoof(v, rec.roof)
        if not okR then log("registro: capota falhou: " .. tostring(whyR)) end
    end

    if spawned then
        pcall(function() v:BlockAllPlayerInteractions(false) end)
        pcall(function() v.bStartEngineOnEntry = true end)
    end
    emitStateApplied(v, spawned and "bodyshop_spawn" or "bodyshop_apply")
    return true
end

local function autoNameFor(model)
    local base = friendlyModel(model)
    local n = 1
    for _, r in ipairs(S.saved) do
        if r.model:lower() == model:lower() then n = n + 1 end
    end
    local name = base .. " #" .. n
    while recordByName(name) do n = n + 1; name = base .. " #" .. n end
    return name
end

local function buildRecord(v, name)
    local paint = readPaint(v)
    local plate = (S.original and S.original.plate) or readPlate(v)
        or { l1 = 1, l2 = 2, l3 = 3, l4 = 4, color = { R = 1, G = 1, B = 1, A = 1 } }
    local stage = (S.original and S.original.engineStage) or 0
    local dirt = readDirt(v)
    return {
        name = name, model = modelKeyOf(v) or "Carro",
        modelClass = classPathOf(v) or "",
        exterior = (S.original and S.original.exterior) or paint.exterior,
        interior = (S.original and S.original.interior) or paint.interior,
        livery = (S.original and S.original.livery) or paint.livery,
        plate = plate, engineStage = stage,
        roof = (S.original and S.original.roof) or readRoof(v),
        dirt = dirt.dirt, mud = dirt.mud, rust = dirt.rust, burn = dirt.burn, wetness = dirt.wetness,
        spawner = spawnerPathOf(v) or "",
        savedAt = os.date("%Y-%m-%d %H:%M:%S"),
    }
end

local function saveCurrentCar(name, overwriteId)
    local v = S.car and S.car.obj
    if not S.open or not valid(v) then return nil, "sem carro aberto" end
    local base = buildRecord(v, name or "")
    local rec = nil
    if overwriteId then rec = recordById(overwriteId) end
    if not rec and type(name) == "string" and name ~= "" then rec = recordByName(name) end
    if not rec and S.car.savedId then rec = recordById(S.car.savedId) end
    if rec then
        local keepName = rec.name
        for k, val in pairs(base) do rec[k] = val end
        rec.id = rec.id
        rec.name = (type(name) == "string" and name ~= "") and name or keepName
    else
        rec = base
        rec.id = S.savedNextId
        S.savedNextId = S.savedNextId + 1
        rec.name = (type(name) == "string" and name ~= "") and name or autoNameFor(base.model)
        S.saved[#S.saved + 1] = rec
    end
    table.sort(S.saved, function(a, b) return a.id < b.id end)
    S.car.savedId, S.car.savedName = rec.id, rec.name
    saveRegistry()
    log(string.format("salvo: %s (id %d, %d registro(s))", rec.name, rec.id, #S.saved))
    return rec
end

local function deleteRecord(id)
    local rec = recordById(id)
    if not rec then return false, "registro não encontrado" end
    for i, r in ipairs(S.saved) do
        if r.id == rec.id then table.remove(S.saved, i); break end
    end
    if S.car and S.car.savedId == rec.id then S.car.savedId, S.car.savedName = nil, nil end
    saveRegistry()
    log("registro apagado: " .. rec.name)
    return true
end

-- vehicle opcional: sem ele, aplica no carro aberto no bodyshop. Com ele, serve para teste ao
-- vivo em qualquer carro do mesmo modelo (não mexe no estado do painel se não for o carro atual).
local function applySavedToCurrent(idOrRec, vehicle)
    local rec = type(idOrRec) == "table" and idOrRec or recordById(idOrRec)
    local v = vehicle
    if not valid(v) then v = S.car and S.car.obj end
    if not (valid(v) and type(rec) == "table") then return false, "carro/registro inválido" end
    if not recordMatchesModel(v, rec) then return false, "modelo diferente" end
    local isCurrent = S.open == true and S.car and S.car.obj == v
    local base = isCurrent and S.original and S.original.engineBase or nil
    local ok, why = applyRecordToVehicle(v, rec, base, false)
    if not ok then return false, why end
    if isCurrent then
        local paint = readPaint(v)
        S.original.exterior, S.original.interior, S.original.livery =
            paint.exterior, paint.interior, paint.livery
        S.original.plate = readPlate(v) or rec.plate
        S.original.roof = readRoof(v)
        S.original.engineStage = rec.engineStage or 0
        local e = S.engineByCar[engineKey(v)]
        if e then e.stage = S.original.engineStage end
        S.pending = {}
        S.car.savedId, S.car.savedName = rec.id, rec.name
    end
    log("registro aplicado: " .. rec.name)
    return true
end

---------------------------------------------------------------------------
-- Trazer um carro salvo: spawner completo do jogo quando existir; senão SpawnActor da classe.
-- O spawner é assíncrono (SpawnAsynchronous + SpawnedActorInstances, caminho do MafiaGarage);
-- o carro é solto (RemoveSpawnedActorInstance) e o spawner destruído antes de aplicar o estado.
---------------------------------------------------------------------------
local function destroyActor(a)
    if not valid(a) then return end
    pcall(function() a:K2_DestroyActor() end)
end

local function spawnPoint()
    -- Numa oficina, "Trazer" nasce no ponto de spawn da própria vaga (não dentro da parede).
    local shop = S.shop
    if type(shop) == "table" and type(shop.spawn) == "table" and shop.spawn.X then
        return { X = shop.spawn.X, Y = shop.spawn.Y, Z = shop.spawn.Z + 60 }
    end
    local p = getPlayer()
    if not p then return nil end
    local loc, fwd = nil, nil
    pcall(function() loc = p:K2_GetActorLocation(); fwd = p:GetActorForwardVector() end)
    if not loc then return nil end
    local d = (CONFIG.SPAWN_DISTANCE_M or 8) * 100
    local fx, fy = 1, 0
    if fwd then fx, fy = tonumber(fwd.X) or 1, tonumber(fwd.Y) or 0 end
    local len = math.sqrt(fx * fx + fy * fy)
    if len > 0.001 then fx, fy = fx / len, fy / len end
    return { X = loc.X + fx * d, Y = loc.Y + fy * d, Z = loc.Z + 60 }
end

local function spawnRot()
    local shop = S.shop
    local yaw = type(shop) == "table" and type(shop.spawn) == "table" and tonumber(shop.spawn.yaw)
    return { Pitch = 0, Yaw = yaw or 0, Roll = 0 }
end

local function spawnDirect(rec, loc)
    local world = getWorld()
    if not world then return nil, "sem mundo" end
    local cls = gameAsset(rec.modelClass)
    if not valid(cls) then return nil, "classe do carro não carregou" end
    local ok, v = pcall(function() return world:SpawnActor(cls, loc, spawnRot()) end)
    if not ok or not valid(v) then return nil, "SpawnActor falhou" end
    return v
end

local function finishSpawned(rec, v, ticket)
    if not valid(v) then
        ticket.failed = true
        if S.open then S.status, S.statusErr = T("Não foi possível trazer o carro.", "Could not bring out the car."), true; render() end
        return false
    end
    local ok, why = applyRecordToVehicle(v, rec, nil, true)
    if not ok then
        log("carro trazido, mas estado não aplicou: " .. tostring(why))
        if S.open then
            S.status, S.statusErr = T("Carro trazido; estado não aplicou.", "Car brought out; its setup did not apply."), true
            render()
        end
    else
        log("carro trazido: " .. rec.name)
        if S.open then
            S.status, S.statusErr = string.format(T("Trazido: %s.", "Brought out: %s."), rec.name), false
            render()
        end
    end
    ticket.vehicle = v
    ticket.done = true
    return ok
end

local function spawnSavedCar(idOrRec)
    local rec = type(idOrRec) == "table" and idOrRec or recordById(idOrRec)
    if type(rec) ~= "table" then return nil, "registro não encontrado" end
    local world = getWorld()
    if not world then return nil, "sem mundo" end
    local loc = spawnPoint()
    if not loc then return nil, "sem jogador" end
    local ticket = { rec = rec, done = false, failed = false, kind = nil, vehicle = nil }

    local spPath = (rec.spawner ~= "" and rec.spawner) or spawnerPathForModel(rec.model)
    local spCls = spPath and gameAsset(spPath) or nil
    if valid(spCls) then
        local ok, sp = pcall(function() return world:SpawnActor(spCls, loc, spawnRot()) end)
        if ok and valid(sp) then
            local comp = nil
            pcall(function() comp = sp.ActorSpawner end)
            if valid(comp) then
                pcall(function() if not comp.bAutoSpawn then comp:SpawnAsynchronous() end end)
                ticket.kind = "spawner"
                if rawget(_G, "MAFIABODYSHOP_spawnLoop") then
                    pcall(CancelDelayedAction, _G.MAFIABODYSHOP_spawnLoop)
                end
                local gen = {}
                _G.MAFIABODYSHOP_spawnGen = gen
                local attempts = 0
                local handle
                handle = LoopInGameThreadWithDelay(500, function()
                    if _G.MAFIABODYSHOP_spawnGen ~= gen then
                        if handle then pcall(CancelDelayedAction, handle) end
                        destroyActor(sp)
                        return true
                    end
                    attempts = attempts + 1
                    local inst = nil
                    if valid(comp) and valid(sp) then
                        pcall(function()
                            local arr = comp.SpawnedActorInstances
                            for i = 1, #arr do
                                local a = arr[i]
                                if valid(a) then inst = a; break end
                            end
                        end)
                    else
                        destroyActor(sp)
                        local v2, why2 = spawnDirect(rec, loc)
                        if valid(v2) then
                            finishSpawned(rec, v2, ticket)
                        else
                            ticket.failed = true
                            ticket.reason = why2 or "spawn falhou"
                            log("spawn falhou: " .. tostring(ticket.reason))
                        end
                        return true
                    end
                    if valid(inst) then
                        pcall(function() comp:RemoveSpawnedActorInstance(inst) end)
                        destroyActor(sp)
                        finishSpawned(rec, inst, ticket)
                        return true
                    end
                    if attempts >= 12 then
                        destroyActor(sp)
                        local v = nil
                        local why = nil
                        v, why = spawnDirect(rec, loc)
                        if valid(v) then
                            finishSpawned(rec, v, ticket)
                        else
                            ticket.failed = true
                            ticket.reason = why or "spawn falhou"
                            log("spawn falhou: " .. tostring(ticket.reason))
                        end
                        return true
                    end
                    return false
                end)
                _G.MAFIABODYSHOP_spawnLoop = handle
                log("trazendo (spawner): " .. rec.name)
                return ticket
            end
            destroyActor(sp)
        else
            log("spawner não criado; usando SpawnActor direto")
        end
    end

    local v, why = spawnDirect(rec, loc)
    if not valid(v) then
        log("spawn falhou: " .. tostring(why))
        return nil, why
    end
    ticket.kind = "direct"
    finishSpawned(rec, v, ticket)
    log("trazendo (direto): " .. rec.name)
    return ticket
end

---------------------------------------------------------------------------
-- Ponto de integração limpo com a garagem nativa. NÃO finge sucesso:
-- a pesquisa read-only de 2026-11-27 não encontrou UFunction que aceite um veículo na Vehicle
-- List do BP_Garage; a tela recebe FNeroUIOpenGarageMessageData pronta. Sem H13SaveGame/missão/
-- entitlements. Se um dia existir _G.MafiaGarage com Store(v), delega; hoje devolve false.
---------------------------------------------------------------------------
local function StoreInNativeGarage(v)
    if not valid(v) then return false, "carro inválido" end
    local g = rawget(_G, "MafiaGarage")
    if type(g) == "table" and type(g.Store) == "function" then
        local ok, r, why = pcall(g.Store, v)
        if ok then return r == true, why end
        log("ERRO em MafiaGarage.Store: " .. tostring(r))
        return false, "falha no módulo de garagem"
    end
    return false, "garagem nativa sem API de guardar carro"
end

---------------------------------------------------------------------------
-- Cores para as amostras visuais. Nomes vêm das DataTables do jogo; o mapa abaixo cobre os
-- nomes vistos nos modelos e o resto cai num tom determinístico pela hash do nome.
---------------------------------------------------------------------------
local NAMED_COLORS = {
    Default = { 0.22, 0.22, 0.24 }, Black = { 0.03, 0.03, 0.035 }, White = { 0.92, 0.92, 0.88 },
    Ivory = { 0.86, 0.82, 0.70 }, Yellow = { 0.85, 0.69, 0.12 }, Orange = { 0.82, 0.36, 0.09 },
    DarkRed = { 0.36, 0.05, 0.05 }, Red = { 0.72, 0.09, 0.09 }, DarkGreen = { 0.07, 0.20, 0.09 },
    Green = { 0.12, 0.38, 0.16 }, LightGreen = { 0.46, 0.66, 0.35 }, KhakiGreen = { 0.42, 0.45, 0.26 },
    DarkBlue = { 0.05, 0.09, 0.26 }, Blue = { 0.10, 0.24, 0.55 }, LightBlue = { 0.44, 0.62, 0.78 },
    NavyBlue = { 0.05, 0.10, 0.22 }, Brown = { 0.34, 0.22, 0.12 }, DarkBrown = { 0.20, 0.12, 0.07 },
    LightBrown = { 0.58, 0.42, 0.27 }, ReddishBrown = { 0.45, 0.20, 0.13 }, Beige = { 0.76, 0.68, 0.55 },
    LightBeige = { 0.85, 0.79, 0.66 }, Grey = { 0.45, 0.45, 0.45 }, Gray = { 0.45, 0.45, 0.45 },
    Silver = { 0.72, 0.73, 0.74 },
}

local function hsvToRgb(h, s, v)
    local c = v * s
    local x = c * (1 - math.abs((h / 60) % 2 - 1))
    local m = v - c
    local r, g, b
    if h < 60 then r, g, b = c, x, 0
    elseif h < 120 then r, g, b = x, c, 0
    elseif h < 180 then r, g, b = 0, c, x
    elseif h < 240 then r, g, b = 0, x, c
    elseif h < 300 then r, g, b = x, 0, c
    else r, g, b = c, 0, x end
    return { r + m, g + m, b + m }
end

local function colorOf(name)
    local c = NAMED_COLORS[name]
    if c then return { R = c[1], G = c[2], B = c[3], A = 1 } end
    local h = 0
    for i = 1, #name do h = (h * 31 + name:byte(i)) % 360 end
    local rgb = hsvToRgb(h, 0.45, 0.72)
    return { R = rgb[1], G = rgb[2], B = rgb[3], A = 1 }
end

---------------------------------------------------------------------------
-- Modelo de abas/linhas
---------------------------------------------------------------------------
local function paintRows(v)
    local rows = {}
    for _, n in ipairs(rowNames(v, "VehicleExteriorColorsTable")) do
        rows[#rows + 1] = {
            kind = "exterior", value = n, label = (n == "Default" and T("Original de fábrica", "Factory original") or n),
            price = CONFIG.PRICES.exterior, swatch = colorOf(n),
        }
    end
    for _, n in ipairs(rowNames(v, "VehicleLiveryTable")) do
        rows[#rows + 1] = {
            kind = "livery", value = n,
            label = (n == "Default" and T("Pintura especial: nenhuma", "Livery: none")
                or string.format(T("Pintura especial · %s", "Livery · %s"), n)),
            price = CONFIG.PRICES.livery, swatch = { R = 0.32, G = 0.28, B = 0.20, A = 1 },
        }
    end
    if #rows == 0 then rows[1] = { kind = "none", value = "", label = T("Este modelo não tem pintura.", "This model has no paint options."), price = 0 } end
    return rows
end

local function interiorRows(v)
    local rows = {}
    for _, n in ipairs(rowNames(v, "VehicleInteriorColorsTable")) do
        rows[#rows + 1] = {
            kind = "interior", value = n, label = (n == "Default" and T("Original de fábrica", "Factory original") or n),
            price = CONFIG.PRICES.interior, swatch = colorOf(n),
        }
    end
    if #rows == 0 then rows[1] = { kind = "none", value = "", label = T("Este modelo não tem interior.", "This model has no interior options."), price = 0 } end
    return rows
end

local function engineRows(v)
    local d = driveOf(v)
    if not valid(d) then
        return { { kind = "none", value = "", label = T("Este carro não tem motor ICE.", "This car has no combustion engine."), price = 0 } }
    end
    local rows = {}
    for stage = 0, #CONFIG.ENGINE_MULTS - 1 do
        rows[#rows + 1] = {
            kind = "engine", value = stage, stage = stage,
            label = CONFIG.ENGINE_NAMES[stage + 1] or string.format(T("Estágio %d", "Stage %d"), stage),
            price = engineStagePrice(stage),
            swatch = { R = 0.28, G = 0.26, B = 0.24, A = 1 },
        }
    end
    return rows
end

local function currentPlate(v)
    return (S.original and S.original.plate) or readPlate(v)
end

local function plateRows(v)
    local rows = {}
    local cur = currentPlate(v)
    local curColor = (cur and cur.color) or { R = 1, G = 1, B = 1, A = 1 }
    for _, p in ipairs(CONFIG.PLATE_PRESETS) do
        rows[#rows + 1] = {
            kind = "plate", value = p.name, letters = p.letters, label = p.label or p.name,
            price = CONFIG.PRICES.plate, swatch = curColor,
        }
    end
    for _, c in ipairs(CONFIG.PLATE_COLORS) do
        rows[#rows + 1] = {
            kind = "plate_color", value = c.name, color = c.color,
            label = c.label or c.name, price = CONFIG.PRICES.plate, swatch = c.color,
        }
    end
    return rows
end

local function roofRows(v)
    return {
        { kind = "roof", value = false, collapsed = false, label = T("Capota levantada", "Roof up"),
          price = CONFIG.PRICES.roof },
        { kind = "roof", value = true, collapsed = true, label = T("Capota recolhida", "Roof down"),
          price = CONFIG.PRICES.roof },
    }
end

local function savedRows(v)
    local rows = {}
    local saveLabel = T("Salvar carro atual", "Save current car")
    if S.car and S.car.savedId then
        local rec = recordById(S.car.savedId)
        if rec then saveLabel = string.format(T("Sobrescrever: %s", "Overwrite: %s"), rec.name) end
    end
    rows[#rows + 1] = { kind = "saved_save", value = "save", label = saveLabel, price = 0, previewable = false }
    for _, rec in ipairs(S.saved) do
        rows[#rows + 1] = { kind = "saved_apply", value = rec.id, rec = rec,
                            label = string.format(T("Aplicar: %s", "Apply: %s"), rec.name), price = 0, previewable = false }
    end
    for _, rec in ipairs(S.saved) do
        rows[#rows + 1] = { kind = "saved_spawn", value = rec.id, rec = rec,
                            label = string.format(T("Trazer: %s", "Bring out: %s"), rec.name), price = 0, previewable = false }
    end
    for _, rec in ipairs(S.saved) do
        rows[#rows + 1] = { kind = "saved_delete", value = rec.id, rec = rec,
                            label = string.format(T("Apagar: %s", "Delete: %s"), rec.name), price = 0, previewable = false }
    end
    if #S.saved == 0 then
        rows[#rows + 1] = { kind = "none", value = "", label = T("Nenhum carro salvo ainda.", "No saved cars yet."),
                            price = 0, previewable = false }
    end
    return rows
end

local function wheelRows(v)
    if not S.wheelsProven then return nil end
    local rows = {
        { kind = "wheels_restore", value = "restore", label = T("Rodas de série", "Stock wheels"), price = 0 },
    }
    if S.wheelProof and S.wheelProof.kind == "A" then
        rows[#rows + 1] = { kind = "wheels_A", value = "A", label = T("Rodas alternativas (teste A)", "Alternative wheels (test A)"),
                            price = CONFIG.PRICES.wheels, swatch = { R = 0.30, G = 0.30, B = 0.32, A = 1 } }
    elseif S.wheelProof and S.wheelProof.kind == "B" then
        rows[#rows + 1] = { kind = "wheels_B", value = "B", label = T("Rodas da pintura especial (teste B)", "Livery wheels (test B)"),
                            price = CONFIG.PRICES.wheels, swatch = { R = 0.30, G = 0.30, B = 0.32, A = 1 } }
    end
    return rows
end

local function buildTabs(v)
    local tabs = {
        { id = "paint", name = T("PINTURA", "PAINT"), rows = paintRows(v) },
        { id = "interior", name = T("INTERIOR", "INTERIOR"), rows = interiorRows(v) },
        { id = "engine", name = T("MOTOR", "ENGINE"), rows = engineRows(v) },
        { id = "plate", name = T("PLACA", "PLATE"), rows = plateRows(v) },
    }
    if roofSupported(v) then
        tabs[#tabs + 1] = { id = "roof", name = T("CAPOTA", "ROOF"), rows = roofRows(v) }
    end
    tabs[#tabs + 1] = { id = "saved", name = T("CARROS SALVOS", "SAVED CARS"), rows = savedRows(v) }
    local wr = wheelRows(v)
    if wr then tabs[#tabs + 1] = { id = "wheels", name = T("RODAS", "WHEELS"), rows = wr } end
    return tabs
end

local function currentRows()
    local t = S.tabs and S.tabs[S.tab]
    return t and t.rows or {}
end

local function clampWindow(n, sel, top, visible)
    if n == 0 then return 1, 1 end
    if sel < 1 then sel = 1 elseif sel > n then sel = n end
    if top > sel then top = sel end
    if sel > top + visible - 1 then top = sel - visible + 1 end
    if top > n - visible + 1 then top = n - visible + 1 end
    if top < 1 then top = 1 end
    return sel, top
end

---------------------------------------------------------------------------
-- Estado efetivo (prévia ou o estado pago)
---------------------------------------------------------------------------
local function effectiveExterior() return S.pending.exterior or (S.original and S.original.exterior) or "Default" end
local function effectiveLivery() return S.pending.livery or (S.original and S.original.livery) or "Default" end
local function effectiveInterior() return S.pending.interior or (S.original and S.original.interior) or "Default" end
local function effectiveEngineStage()
    if S.pending.engine ~= nil then return S.pending.engine end
    return (S.original and S.original.engineStage) or 0
end
local function effectivePlate()
    return S.pending.plate or (S.original and S.original.plate) or nil
end
local function effectiveRoof()
    if S.pending.roof ~= nil then return S.pending.roof end
    return S.original and S.original.roof or nil
end
local function effectiveWheelMethod()
    if S.pending.wheels ~= nil then return S.pending.wheels end
    return S.original and S.original.wheelMethod or "restore"
end

local function rowIsCurrent(row)
    if row.kind == "exterior" then return pairName(row.value, effectiveExterior()) end
    if row.kind == "livery" then return pairName(row.value, effectiveLivery()) end
    if row.kind == "interior" then return pairName(row.value, effectiveInterior()) end
    if row.kind == "engine" then return row.stage == effectiveEngineStage() end
    if row.kind == "plate" then
        local p = effectivePlate()
        if not p or type(row.letters) ~= "table" then return false end
        return p.l1 == row.letters[1] and p.l2 == row.letters[2]
            and p.l3 == row.letters[3] and p.l4 == row.letters[4]
    end
    if row.kind == "plate_color" then
        local p = effectivePlate()
        if not p or type(row.color) ~= "table" then return false end
        local c = p.color or {}
        return math.abs((c.R or 1) - row.color.R) < 0.02 and math.abs((c.G or 1) - row.color.G) < 0.02
            and math.abs((c.B or 1) - row.color.B) < 0.02
    end
    if row.kind == "roof" then return effectiveRoof() == row.collapsed end
    if row.kind == "wheels_restore" then return effectiveWheelMethod() == "restore" end
    if row.kind == "wheels_A" then return effectiveWheelMethod() == "A" end
    if row.kind == "wheels_B" then return effectiveWheelMethod() == "B" end
    if row.kind == "none" then return true end
    return false
end

local function rowPendingDiffers(row)
    if not S.original then return false end
    if row.kind == "exterior" then
        return S.pending.exterior ~= nil and not pairName(S.pending.exterior, S.original.exterior)
    elseif row.kind == "livery" then
        return S.pending.livery ~= nil and not pairName(S.pending.livery, S.original.livery)
    elseif row.kind == "interior" then
        return S.pending.interior ~= nil and not pairName(S.pending.interior, S.original.interior)
    elseif row.kind == "engine" then
        return S.pending.engine ~= nil and S.pending.engine ~= S.original.engineStage
    elseif row.kind == "plate" or row.kind == "plate_color" then
        return S.pending.plate ~= nil and not samePlate(S.pending.plate, S.original.plate)
    elseif row.kind == "roof" then
        return S.pending.roof ~= nil and S.pending.roof ~= S.original.roof
    elseif row.kind == "wheels_restore" or row.kind == "wheels_A" or row.kind == "wheels_B" then
        return S.pending.wheels ~= nil
    end
    return false
end

---------------------------------------------------------------------------
-- Prévia ao vivo (sem cobrar) e reversão
---------------------------------------------------------------------------
local function applyPaintPreview(v)
    local okL = applyLivery(v, effectiveLivery())
    local okE = applyExterior(v, effectiveExterior())
    if not okL or not okE then return false, "o carro recusou a pintura" end
    return true
end

local function previewWheels(v, mode)
    if mode == "restore" then
        local orig = S.original and S.original.wheelMeshes
        if type(orig) ~= "table" or #orig == 0 then return false, "sem rodas originais capturadas" end
        restoreWheelSnapshot(orig)
        if not snapshotEqual(orig, wheelSnapshot(v)) then return false, "não restaurou as rodas" end
        return true
    elseif mode == "A" then
        local proof = S.wheelProof
        if not (proof and type(proof.assignment) == "table" and #proof.assignment > 0) then
            return false, "teste A sem atribuição salva"
        end
        local comps = {}
        for _, s in ipairs(S.original and S.original.wheelMeshes or {}) do comps[s.name] = s.comp end
        local applied = 0
        for _, a in ipairs(proof.assignment) do
            local comp = comps[a.name]
            if valid(comp) and valid(a.mesh) then
                local ok = pcall(function() comp:SetStaticMesh(a.mesh) end)
                if ok then applied = applied + 1 end
            end
        end
        if applied == 0 then return false, "nenhum componente casou com o teste A" end
        return true
    elseif mode == "B" then
        local item, s1, s2 = nil, nil, nil
        pcall(function() item = v.PendingLiveryItem end)
        if item ~= nil then
            pcall(function() s1 = item.WheelMesh1 end)
            pcall(function() s2 = item.WheelMesh2 end)
        end
        if s1 == nil and s2 == nil then return false, "pintura especial sem rodas" end
        local before = wheelSnapshot(v)
        local ok = pcall(function() v:SetVehicleWheelVisuals(s1, s2) end)
        if not ok then return false, "o carro recusou as rodas" end
        if snapshotEqual(before, wheelSnapshot(v)) then return false, "as rodas não mudaram" end
        return true
    end
    return false, "rodas desconhecidas"
end

local function previewRow(v, row)
    if row.kind == "none" then return true end
    if row.kind == "exterior" then
        S.pending.exterior = row.value
        return applyPaintPreview(v)
    elseif row.kind == "livery" then
        S.pending.livery = row.value
        return applyPaintPreview(v)
    elseif row.kind == "interior" then
        S.pending.interior = row.value
        local ok = applyInterior(v, row.value)
        return ok, ok and nil or "o carro recusou a cor interna"
    elseif row.kind == "engine" then
        S.pending.engine = row.stage
        return applyEngine(v, S.original.engineBase, row.stage)
    elseif row.kind == "plate" then
        -- Mantém a cor efetiva (inclusive uma cor em prévia) ao trocar as letras.
        local cur = effectivePlate() or readPlate(v)
        local color = (cur and cur.color) or { R = 1, G = 1, B = 1, A = 1 }
        local plate = { l1 = row.letters[1], l2 = row.letters[2], l3 = row.letters[3],
                        l4 = row.letters[4], color = color }
        S.pending.plate = plate
        return applyPlate(v, plate)
    elseif row.kind == "plate_color" then
        -- Mantém as letras efetivas (inclusive um preset em prévia) ao trocar a cor.
        local cur = effectivePlate() or readPlate(v)
        if not cur then return false, "placa ilegível" end
        local plate = { l1 = cur.l1, l2 = cur.l2, l3 = cur.l3, l4 = cur.l4, color = row.color }
        S.pending.plate = plate
        return applyPlate(v, plate)
    elseif row.kind == "roof" then
        S.pending.roof = row.collapsed
        return applyRoof(v, row.collapsed)
    elseif row.kind == "wheels_restore" or row.kind == "wheels_A" or row.kind == "wheels_B" then
        S.pending.wheels = row.value
        return previewWheels(v, row.value)
    end
    return true
end

local function revertAspect(kind)
    local v = S.car and S.car.obj
    if not valid(v) or not S.original then return end
    pcall(function()
        if kind == "paint" then
            applyLivery(v, S.original.livery or "Default")
            applyExterior(v, S.original.exterior or "Default")
        elseif kind == "interior" then
            applyInterior(v, S.original.interior or "Default")
        elseif kind == "plate" then
            if S.original.plate then applyPlate(v, S.original.plate) end
        elseif kind == "roof" then
            if S.original.roof ~= nil and roofSupported(v) then applyRoof(v, S.original.roof) end
        elseif kind == "wheels" then
            if S.original.wheelMeshes then restoreWheelSnapshot(S.original.wheelMeshes) end
        elseif kind == "engine" then
            applyEngine(v, S.original.engineBase, S.original.engineStage or 0)
        end
    end)
end

---------------------------------------------------------------------------
-- Cobrar / confirmar
---------------------------------------------------------------------------
local function finishCommit(row, price, moneyBefore)
    local v = S.car and S.car.obj
    if row.kind == "exterior" then
        S.original.exterior = row.value; S.pending.exterior = nil
    elseif row.kind == "livery" then
        S.original.livery = row.value; S.pending.livery = nil
    elseif row.kind == "interior" then
        S.original.interior = row.value; S.pending.interior = nil
    elseif row.kind == "engine" then
        local e = S.engineByCar[engineKey(v)]
        if e then e.stage = row.stage end
        S.original.engineStage = row.stage; S.pending.engine = nil
    elseif row.kind == "plate" or row.kind == "plate_color" then
        S.original.plate = readPlate(v) or S.pending.plate; S.pending.plate = nil
    elseif row.kind == "roof" then
        S.original.roof = readRoof(v); if S.original.roof == nil then S.original.roof = row.collapsed end
        S.pending.roof = nil
    elseif row.kind == "wheels_restore" or row.kind == "wheels_A" or row.kind == "wheels_B" then
        S.original.wheelMeshes = wheelSnapshot(v)
        S.original.wheelMethod = row.value
        S.pending.wheels = nil
    end
    notifyChanged(v, row.kind, row.value, price)
    local balAfter = money()
    local status = string.format(T("Aplicado: %s.", "Applied: %s."), tostring(row.label))
    if price > 0 and moneyBefore ~= nil then
        status = status .. "  −" .. fmtMoney(price) .. " D"
        if balAfter ~= nil then
            status = status .. string.format(T(" · Saldo %s D", " · Balance %s D"), fmtMoney(balAfter))
        end
    end
    S.status, S.statusErr = status, false
    log(string.format("aplicado: %s = %s (%d D)", row.kind, tostring(row.value), price))
    return true
end

local function commitNow(row)
    local v = S.car and S.car.obj
    if not S.open then return false end
    if not valid(v) then S.status, S.statusErr = T("O carro sumiu.", "The car is gone."), true; return false end
    if not row or row.kind == "none" then return false end
    if rowIsCurrent(row) and not rowPendingDiffers(row) then
        S.status, S.statusErr = T("Já está assim.", "Already like this."), false
        return false
    end
    local price = row.price or 0
    local moneyBefore = money()
    local okPrev, whyPrev = previewRow(v, row)
    if not okPrev then
        S.status, S.statusErr = T("O carro recusou esta opção.", "The car rejected this option."), true
        log("prévia falhou: " .. tostring(whyPrev))
        return false
    end
    if moneyBefore ~= nil and moneyBefore < price then
        S.status, S.statusErr = T("Dinheiro insuficiente.", "Not enough money."), true
        return false
    end
    local okPay, whyPay = spend(price)
    if not okPay then
        local gameMsg = (whyPay == "saldo insuficiente") and T("Dinheiro insuficiente.", "Not enough money.")
            or T("Não foi possível concluir a compra.", "Could not complete the purchase.")
        S.status, S.statusErr = gameMsg, true
        log("economia recusou: " .. tostring(whyPay))
        return false
    end
    return finishCommit(row, price, moneyBefore)
end

local function askInline(text, onYes)
    S.inlineConfirm = { onYes = onYes }
    S.status, S.statusErr = text, false
    if render then render() end
end

local function requestCommit(row)
    local price = row.price or 0
    if price <= CONFIG.CONFIRM_ABOVE then return commitNow(row) end
    local bal = money()
    if bal ~= nil and bal < price then
        S.status, S.statusErr = T("Dinheiro insuficiente.", "Not enough money."), true
        return false
    end
    local body = string.format("%s — %s D.%s", tostring(row.label), fmtMoney(price),
        bal ~= nil and string.format(T("  Saldo: %s D.", "  Balance: %s D."), fmtMoney(bal)) or "")
    local ui = mafiaUI()
    if ui and type(ui.Confirm) == "function" then
        S.confirming = true
        local ok, opened = pcall(ui.Confirm, T("Confirmar compra", "Confirm purchase"), body,
            function()
                S.confirming = false
                commitNow(row)
                if render then render() end
            end,
            function()
                S.confirming = false
                S.status, S.statusErr = T("Compra cancelada.", "Purchase cancelled."), false
                if render then render() end
            end)
        if ok and opened then
            if render then render() end
            return true
        end
        S.confirming = false
        log("MafiaUI.Confirm indisponível: " .. tostring(opened))
    end
    askInline(T("Confirmar compra? Enter: sim · Esc: não", "Confirm purchase? Enter: yes · Esc: no"),
        function() commitNow(row) end)
    return true
end

---------------------------------------------------------------------------
-- UI UMG (montada em código, no estilo do menu do jogo)
---------------------------------------------------------------------------
local function construct(cls, outer, what)
    local o = StaticConstructObject(cls, outer, 0)
    if not valid(o) then error(what .. " não construído") end
    return o
end

local function styleText(tb, kind)
    local m = mafiaUI()
    if m then
        local ok, applied = pcall(m.StyleText, tb, kind, true)
        if ok and applied then return end
    end
    pcall(function()
        tb:SetShadowOffset({ X = 1, Y = 1 })
        tb:SetShadowColorAndOpacity(CONFIG.SHADOW_COLOR)
    end)
end

local function destroyUi()
    local ui = S.ui
    if ui and valid(ui.widget) then pcall(function() ui.widget:RemoveFromParent() end) end
    S.ui = {}
end

local function buildUi()
    local world = getWorld()
    if not world then error("sem mundo") end
    local gi = UEHelpers.GetGameplayStatics():GetGameInstance(world)
    if not valid(gi) then error("sem GameInstance") end

    local C = {
        uw = class("/Script/UMG.UserWidget"), wt = class("/Script/UMG.WidgetTree"),
        canvas = class("/Script/UMG.CanvasPanel"), border = class("/Script/UMG.Border"),
        vbox = class("/Script/UMG.VerticalBox"), hbox = class("/Script/UMG.HorizontalBox"),
        text = class("/Script/UMG.TextBlock"), size = class("/Script/UMG.SizeBox"),
    }
    for k, v in pairs(C) do if not valid(v) then error("classe UMG ausente: " .. k) end end

    local w = construct(C.uw, gi, "UserWidget")
    local tree = construct(C.wt, w, "WidgetTree")
    w.WidgetTree = tree
    local canvas = construct(C.canvas, tree, "CanvasPanel")
    tree.RootWidget = canvas

    local panel = construct(C.border, tree, "Border")
    local pslot = canvas:AddChildToCanvas(panel)
    if valid(pslot) then
        pslot:SetAnchors({ Minimum = { X = 1, Y = 0.5 }, Maximum = { X = 1, Y = 0.5 } })
        pslot:SetAlignment({ X = 1, Y = 0.5 })
        pslot:SetAutoSize(true)
        pslot:SetPosition(CONFIG.POSITION)
    end
    panel:SetBrushColor(CONFIG.PANEL_BG)
    panel:SetPadding({ Left = 16, Top = 12, Right = 16, Bottom = 12 })
    panel:SetRenderTransformPivot({ X = 1, Y = 0.5 })
    panel:SetRenderScale({ X = CONFIG.SCALE, Y = CONFIG.SCALE })

    local vbox = construct(C.vbox, tree, "VerticalBox")
    panel:SetContent(vbox)

    -- TextBlock numa Border transparente: a cor do texto vem de SetContentColorAndOpacity.
    local function textInBox(color, minWidth, kind)
        local tb = construct(C.text, tree, "TextBlock")
        if minWidth then tb:SetMinDesiredWidth(minWidth) end
        styleText(tb, kind or "body")
        local box = construct(C.border, tree, "Border")
        box:SetBrushColor(CONFIG.NO_BG)
        box:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        box:SetContentColorAndOpacity(color)
        box:SetContent(tb)
        return tb, box
    end

    local function padSlot(owner, child, pad)
        local slot = owner:AddChildToVerticalBox(child)
        if valid(slot) and pad then slot:SetPadding(pad) end
        return slot
    end

    -- Cabeçalho: título dourado + saldo à direita
    local head = construct(C.border, tree, "Border")
    head:SetBrushColor(CONFIG.HEADER_BG)
    head:SetPadding({ Left = 8, Top = 6, Right = 8, Bottom = 6 })
    local hh = construct(C.hbox, tree, "HorizontalBox")
    head:SetContent(hh)
    local title, titleBox = textInBox(CONFIG.GOLD, 240, "header")
    local bal, balBox = textInBox(CONFIG.PARCHMENT, 130, "value")
    hh:AddChildToHorizontalBox(titleBox)
    hh:AddChildToHorizontalBox(balBox)
    padSlot(vbox, head, { Left = 0, Top = 0, Right = 0, Bottom = 8 })

    -- Divisor de 1px do cabeçalho (nativo: Brand_White_25).
    do
        local line = construct(C.border, tree, "Border")
        line:SetBrushColor(CONFIG.LINE_COLOR)
        local lineSize = construct(C.size, tree, "SizeBox")
        lineSize:SetHeightOverride(1)
        lineSize:SetContent(line)
        padSlot(vbox, lineSize, { Left = 0, Top = 0, Right = 0, Bottom = 8 })
    end

    -- Subtítulo: carro, aba e faixa da lista
    local sub, subBox = textInBox(CONFIG.GREY_LIGHT, nil, "hint")
    padSlot(vbox, subBox, { Left = 6, Top = 0, Right = 6, Bottom = 4 })

    -- Abas
    local tabs = S.tabs or {}
    local tabWidgets = {}
    local tabBar = construct(C.hbox, tree, "HorizontalBox")
    for i, t in ipairs(tabs) do
        local tb = construct(C.text, tree, "TextBlock")
        styleText(tb, "button")
        local box = construct(C.border, tree, "Border")
        box:SetPadding({ Left = 8, Top = 4, Right = 8, Bottom = 4 })
        box:SetContentColorAndOpacity(i == S.tab and CONFIG.GOLD or CONFIG.GREY_LIGHT)
        box:SetBrushColor(i == S.tab and CONFIG.TAB_ACTIVE_BG or CONFIG.TAB_BG)
        box:SetContent(tb)
        pcall(function() tb:SetText(FText(t.name)) end)
        local slot = tabBar:AddChildToHorizontalBox(box)
        if valid(slot) then slot:SetPadding({ Left = 0, Top = 0, Right = 3, Bottom = 0 }) end
        tabWidgets[i] = { box = box, text = tb, cache = {} }
    end
    padSlot(vbox, tabBar, { Left = 4, Top = 0, Right = 4, Bottom = 2 })

    -- Dica da aba (uma linha curta; vazia nas abas que não precisam).
    local hint, hintBox = textInBox(CONFIG.GREY_LIGHT, nil, "hint")
    local hintSlot = padSlot(vbox, hintBox, { Left = 6, Top = 0, Right = 6, Bottom = 6 })

    -- Linhas
    local visible = math.min(#currentRows(), CONFIG.MAX_VISIBLE_ROWS)
    if visible < 1 then visible = 1 end
    local uiRows = {}
    for i = 1, visible do
        local rowBox = construct(C.border, tree, "Border")
        rowBox:SetBrushColor(CONFIG.NO_BG)
        rowBox:SetPadding({ Left = 6, Top = 2, Right = 6, Bottom = 2 })
        local h = construct(C.hbox, tree, "HorizontalBox")
        rowBox:SetContent(h)

        local size = construct(C.size, tree, "SizeBox")
        size:SetWidthOverride(CONFIG.SWATCH)
        size:SetHeightOverride(CONFIG.SWATCH)
        local sw = construct(C.border, tree, "Border")
        sw:SetBrushColor(CONFIG.NO_BG)
        size:SetContent(sw)
        local ss = h:AddChildToHorizontalBox(size)
        if valid(ss) then ss:SetPadding({ Left = 0, Top = 0, Right = 8, Bottom = 0 }) end

        local label, labelBox = textInBox(CONFIG.PARCHMENT, CONFIG.LABEL_WIDTH, "body")
        local price, priceBox = textInBox(CONFIG.GOLD, CONFIG.PRICE_WIDTH, "value")
        h:AddChildToHorizontalBox(labelBox)
        h:AddChildToHorizontalBox(priceBox)

        padSlot(vbox, rowBox, { Left = 0, Top = 0, Right = 0, Bottom = 0 })
        uiRows[i] = { box = rowBox, label = label, labelBox = labelBox,
                      price = price, priceBox = priceBox, swatch = sw, cache = {} }
    end

    -- Status e rodapé
    local status, statusBox = textInBox(CONFIG.GOLD, nil, "body")
    local statusSlot = padSlot(vbox, statusBox, { Left = 6, Top = 8, Right = 6, Bottom = 0 })
    local footer, footerBox = textInBox(CONFIG.FOOTER_COLOR, nil, "hint")
    padSlot(vbox, footerBox, { Left = 6, Top = 6, Right = 6, Bottom = 0 })

    w:AddToViewport(CONFIG.Z_ORDER)
    w:SetVisibility(1) -- Collapsed até mostrar

    S.ui = {
        widget = w, rows = uiRows, tabs = tabWidgets, visible = visible, worldAddr = addrOf(world),
        title = title, balance = bal, balanceBox = balBox, subtitle = sub,
        hint = hint, hintBox = hintBox,
        status = status, statusBox = statusBox,
        footer = footer, shown = false, sig = tostring(S.tab) .. ":" .. tostring(#currentRows()),
        statusSlot = statusSlot, cache = {},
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
    if not (ui and valid(ui.widget)) then return false end
    local w = getWorld()
    return w ~= nil and addrOf(w) == ui.worldAddr
end

local function rangeText(top, visible)
    local n = #currentRows()
    if n > visible then return string.format(T("%d-%d de %d", "%d-%d of %d"), top, top + visible - 1, n) end
    if n == 1 then return string.format(T("%d opção", "%d option"), n) end
    return string.format(T("%d opções", "%d options"), n)
end

render = function()
    if not S.open then return false end
    if not S.tabs or #S.tabs < 1 then return false end
    if S.tab < 1 then S.tab = 1 elseif S.tab > #S.tabs then S.tab = #S.tabs end
    local rows = currentRows()
    local visible = math.min(#rows, CONFIG.MAX_VISIBLE_ROWS)
    if visible < 1 then visible = 1 end
    if visible ~= S.ui.visible or S.ui.sig ~= (tostring(S.tab) .. ":" .. tostring(#rows)) then
        local wasShown = S.ui.shown
        destroyUi()
        local ok, err = pcall(buildUi)
        if not ok then log("UI indisponível: " .. tostring(err)); destroyUi(); return false end
        if wasShown then pcall(function() S.ui.widget:SetVisibility(3) end); S.ui.shown = true end
    end
    local ui = S.ui
    if not uiAlive() then return false end

    local sel = S.sel[S.tab] or 1
    local top
    sel, top = clampWindow(#rows, sel, S.sel.top or 1, visible)
    S.sel[S.tab], S.sel.top = sel, top

    setText(ui.cache, "title", ui.title, S.title or CONFIG.TITLE)
    local bal = money()
    setText(ui.cache, "balance", ui.balance,
        bal and string.format(T("SALDO  %s D", "BALANCE  %s D"), fmtMoney(bal)) or "")
    setColor(ui.cache, "balanceColor", ui.balanceBox, "SetContentColorAndOpacity", CONFIG.GOLD)

    local tab = S.tabs[S.tab]
    local carName = S.car and S.car.label or "?"
    setText(ui.cache, "sub", ui.subtitle, string.format("%s  ·  %s  ·  %s",
        carName, tab and tab.name or "", rangeText(top, visible)))
    local hintText = (tab and CONFIG.TAB_HINTS[tab.id]) or ""
    setText(ui.cache, "hint", ui.hint, hintText)
    setVisible(ui.cache, "hintShow", ui.hintBox, hintText ~= "")

    for i, u in ipairs(ui.rows) do
        local idx = top + i - 1
        local row = rows[idx]
        if row then
            setVisible(u.cache, "show", u.box, true)
            local current = rowIsCurrent(row)
            local pending = rowPendingDiffers(row)
            setText(u.cache, "label", u.label, row.label or "")
            local priceText, priceColor
            if row.kind:sub(1, 6) == "saved_" or row.kind == "none" then
                priceText, priceColor = "", CONFIG.DIM
            elseif pending then
                priceText, priceColor = T("prévia", "preview"), CONFIG.GREEN
            elseif current then
                priceText, priceColor = T("atual", "current"), CONFIG.DIM
            elseif row.price and row.price > 0 then
                priceText = fmtMoney(row.price) .. " D"
                priceColor = (bal == nil or bal >= row.price) and CONFIG.GOLD or CONFIG.RED
            else
                priceText, priceColor = "", CONFIG.DIM
            end
            setText(u.cache, "price", u.price, priceText)
            setColor(u.cache, "pcolor", u.priceBox, "SetContentColorAndOpacity", priceColor)
            setColor(u.cache, "lcolor", u.labelBox, "SetContentColorAndOpacity",
                idx == sel and CONFIG.GOLD or ((row.kind == "none") and CONFIG.DIM or CONFIG.PARCHMENT))
            setColor(u.cache, "bg", u.box, "SetBrushColor", idx == sel and CONFIG.ROW_SEL_BG or CONFIG.NO_BG)
            setColor(u.cache, "sw", u.swatch, "SetBrushColor", row.swatch or CONFIG.NO_BG)
        else
            setVisible(u.cache, "show", u.box, false)
        end
    end

    setText(ui.cache, "status", ui.status, S.status or "")
    setColor(ui.cache, "statusColor", ui.statusBox, "SetContentColorAndOpacity",
        S.statusErr and CONFIG.RED or CONFIG.GOLD)
    setText(ui.cache, "footer", ui.footer, CONFIG.FOOTER)
    return true
end

local function refreshTabs()
    local v = S.car and S.car.obj
    if not (S.open and valid(v)) then return end
    S.tabs = buildTabs(v)
    if S.tab > #S.tabs then S.tab = #S.tabs end
    if S.tab < 1 then S.tab = 1 end
    render()
end

local function show(on)
    local ui = S.ui
    if not valid(ui.widget) then return end
    if ui.shown == on then return end
    ui.shown = on
    pcall(function() ui.widget:SetVisibility(on and 3 or 1) end)
end

local function blockMove(on)
    if not CONFIG.BLOCK_MOVE then return end
    local pc = getPC()
    if on then
        if S.blockedPc then return end
        if not pc then return end
        -- Move e olhar: com a câmera cinematográfica, o mouse giraria o pawn e a volta ficaria torta.
        local ok = pcall(function() pc:SetIgnoreMoveInput(true); pc:SetIgnoreLookInput(true) end)
        if ok then S.blockedPc = addrOf(pc) end
    else
        local addr = S.blockedPc
        S.blockedPc = nil
        if not addr or not pc then return end
        if addrOf(pc) == addr then
            pcall(function() pc:SetIgnoreMoveInput(false); pc:SetIgnoreLookInput(false) end)
        end
    end
end

---------------------------------------------------------------------------
-- Abrir / fechar
---------------------------------------------------------------------------
local function cancelUiConfirm(reason)
    local ui = mafiaUI()
    if not ui then return end
    if type(ui.IsConfirmOpen) == "function" and type(ui.CloseConfirm) == "function" then
        local ok, open = pcall(ui.IsConfirmOpen)
        if ok and open then pcall(ui.CloseConfirm, reason or "bodyshop") end
    end
end

local function openFor(v, isTest, shop)
    if S.open then close("recarregar") end
    if not valid(v) then log("carro inválido"); return false end
    local ok, why = eligible(v)
    if not ok then log("recusado: " .. tostring(why)); return false, why end
    local pawn = getPlayer()
    if not pawn then return false, "sem jogador" end
    if not isTest and not missionContextOk(pawn) then
        log("recusado: fora do Free Ride/job ativo (opção missions desligada)")
        return false, "fora do Free Ride"
    end

    local paint = readPaint(v)
    local engines = engineEntry(v)
    local plate = readPlate(v)
    local roof = roofSupported(v) and readRoof(v) or nil
    S.open = true
    S.testOpen = isTest == true
    S.shop = shop or nil
    S.title = shop and string.upper(tostring(shop.title or shop.name or T("Oficina", "Body shop"))) or CONFIG.TITLE
    hidePromptText() -- o texto some com o painel aberto; o carro não fica bloqueado
    S.car = {
        obj = v, addr = addrOf(v), name = nameOf(v), label = vehicleId(v),
        modelClass = classPathOf(v), modelKey = modelKeyOf(v), savedId = nil,
    }
    S.tab = 1
    S.sel = {}
    S.sel.top = 1
    S.pending = {}
    S.inlineConfirm = nil
    S.confirming = false
    -- S.original antes de buildTabs: as linhas de PLACA leem o estado pago como referência.
    S.original = {
        exterior = paint.exterior, interior = paint.interior, livery = paint.livery,
        plate = plate,
        roof = roof,
        engineBase = engines and engines.base or nil,
        engineStage = engines and (engines.stage or 0) or 0,
        wheelMeshes = wheelSnapshot(v),
        wheelMethod = "restore",
    }
    S.tabs = buildTabs(v)
    S.status, S.statusErr = nil, false
    local okB, errB = pcall(buildUi)
    if not okB then
        log("UI indisponível: " .. tostring(errB))
        destroyUi()
        S.open = false
        S.shop, S.title = nil, nil
        return false, "UI indisponível"
    end
    show(true)
    blockMove(true)
    -- Normal (E/G): câmera. Teste por API: só com oficina explícita (deixa a sonda livre).
    if shop or not isTest then cameraStart(v, shop) end
    log("aberto: " .. S.car.label .. (shop and (" na " .. tostring(shop.name or shop.id)) or "")
        .. " (" .. tostring(#currentRows()) .. " opções na aba " .. S.tabs[S.tab].name .. ")")
    return true
end

close = function(reason)
    if not S.open then return false end
    if S.confirming then
        S.confirming = false
        cancelUiConfirm("bodyshop fechou")
    end
    local v = S.car and S.car.obj
    local p = S.pending or {}
    if valid(v) then
        if p.exterior or p.livery then revertAspect("paint") end
        if p.interior then revertAspect("interior") end
        if p.plate then revertAspect("plate") end
        if p.roof ~= nil then revertAspect("roof") end
        if p.wheels ~= nil then revertAspect("wheels") end
        if p.engine ~= nil then revertAspect("engine") end
    end
    S.pending = {}
    S.inlineConfirm = nil
    S.open = false
    S.testOpen = false
    -- Câmera + vaga: volta a câmera do jogador e limpa o contexto da oficina. O carro não tem
    -- bloqueio nenhum (a arbitragem do E é pelo estado da entrada nativa do jogo).
    S.shop, S.title = nil, nil
    S.bayVehicle, S.bayScanAt = nil, nil
    pcall(cameraStop, reason) -- nunca deixa destroyUi/blockMove(false) sem rodar
    hidePromptText()
    S.promptShop, S.promptVehicle = nil, nil
    destroyUi()
    blockMove(false)
    log("fechado (" .. tostring(reason or "sem motivo") .. ")")
    return true
end

local function openNearby()
    if S.open then return close("G") end
    if not S.enabled then log("desligado no menu F12"); return false end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        if ok and open then return false end
    end
    local pawn = getPlayer()
    if not pawn then return false end
    local v, d = findNearbyVehicle(pawn)
    if not v then log("nenhum carro a até " .. CONFIG.RANGE_M .. " m"); return false end
    if d and d > CONFIG.RANGE_M then return false end
    -- Perto de uma vaga, herda o contexto daquela oficina (título, câmera, ponto de spawn).
    return openFor(v, false, shopForVehicle(v))
end

---------------------------------------------------------------------------
-- Ações da aba CARROS SALVOS
---------------------------------------------------------------------------
local function doSavedApply(row)
    local rec = row.rec or recordById(row.value)
    if not rec then S.status, S.statusErr = T("Registro não encontrado.", "Saved car not found."), true; return end
    if not recordMatchesModel(S.car and S.car.obj or nil, rec) then
        S.status, S.statusErr = T("Este carro é de outro modelo.", "This car is a different model."), true
        return
    end
    local ok, why = applySavedToCurrent(rec)
    if ok then
        S.status, S.statusErr = string.format(T("Aplicado: %s.", "Applied: %s."), rec.name), false
    else
        S.status, S.statusErr = T("Não foi possível aplicar o registro.", "Could not apply the saved car."), true
        log("aplicar registro falhou: " .. tostring(why))
    end
    refreshTabs()
end

local function doSavedSpawn(row)
    local rec = row.rec or recordById(row.value)
    if not rec then S.status, S.statusErr = T("Registro não encontrado.", "Saved car not found."), true; return end
    local ticket, why = spawnSavedCar(rec)
    if ticket then
        S.status, S.statusErr = string.format(T("Trazendo: %s...", "Bringing out: %s..."), rec.name), false
        if ticket.done and valid(ticket.vehicle) then
            S.status, S.statusErr = string.format(T("Trazido: %s.", "Brought out: %s."), rec.name), false
        end
    else
        S.status, S.statusErr = T("Não foi possível trazer o carro.", "Could not bring out the car."), true
        log("trazer carro falhou: " .. tostring(why))
    end
end

local function doSavedSave()
    local rec, why = saveCurrentCar(nil, nil)
    if rec then
        S.status, S.statusErr = string.format(T("Salvo: %s.", "Saved: %s."), rec.name), false
    else
        S.status, S.statusErr = T("Não foi possível salvar.", "Could not save."), true
        log("salvar falhou: " .. tostring(why))
    end
    refreshTabs()
end

local function doSavedDelete(row)
    local rec = row.rec or recordById(row.value)
    if not rec then return end
    askInline(string.format(T("Apagar %s? Enter: sim · Esc: não", "Delete %s? Enter: yes · Esc: no"), rec.name), function()
        local ok, why = deleteRecord(rec.id)
        if ok then
            S.status, S.statusErr = T("Registro apagado.", "Saved car deleted."), false
        else
            S.status, S.statusErr = T("Não foi possível apagar.", "Could not delete."), true
            log("apagar falhou: " .. tostring(why))
        end
        refreshTabs()
    end)
end

local function activateSaved(row)
    if row.kind == "saved_save" then return doSavedSave() end
    if row.kind == "saved_apply" then return doSavedApply(row) end
    if row.kind == "saved_spawn" then return doSavedSpawn(row) end
    if row.kind == "saved_delete" then return doSavedDelete(row) end
end

---------------------------------------------------------------------------
-- Teclas
---------------------------------------------------------------------------
local function switchTab(delta)
    local n = S.tabs and #S.tabs or 0
    if n == 0 then return end
    S.tab = ((S.tab - 1 + delta) % n) + 1
    S.sel[S.tab] = S.sel[S.tab] or 1
    S.status, S.statusErr = nil, false
    render()
end

local function activateRow(row)
    if not row or row.kind == "none" then return end
    if row.kind:sub(1, 6) == "saved_" then return activateSaved(row) end
    local v = S.car and S.car.obj
    if not valid(v) then S.status, S.statusErr = T("O carro sumiu.", "The car is gone."), true; return end
    local ok, why = previewRow(v, row)
    if not ok then
        S.status, S.statusErr = T("O carro recusou esta opção.", "The car rejected this option."), true
        log("prévia falhou: " .. tostring(why))
        return
    end
    requestCommit(row)
end

local function onKey(name)
    if name == "g" then
        if S.open then return close("G") end
        if rawget(_G, "MAFIABODYSHOP_TEST_MODE") then return end
        -- Com oficinas cadastradas, o G só abre se a "oficina móvel" estiver ligada no F12.
        if #CONFIG.SHOPS > 0 and not CONFIG.MOBILE then
            log("G desligado: use a vaga da oficina (E). Ligue \"Oficina móvel\" no F12.")
            return false
        end
        return openNearby()
    end
    if name == "e" then
        if S.open then return end
        if rawget(_G, "MAFIABODYSHOP_TEST_MODE") then return end
        local p, shop = S.promptVehicle, S.promptShop
        if not (S.promptShown and type(p) == "table" and shop) then return end
        local v = p.obj
        if not (valid(v) and addrOf(v) == p.addr and nameOf(v) == p.name) then
            return clearPrompt("carro sumiu")
        end
        -- Reavalia no instante da tecla (o prompt foi montado há até 500 ms): se o jogo passou a
        -- oferecer a entrada nativa, o E é da porta; o painel não pode abrir junto com a entrada.
        local pawn = getPlayer()
        local ppos, vloc = nil, nil
        if pawn then pcall(function() ppos = pawn:K2_GetActorLocation() end) end
        pcall(function() vloc = v:K2_GetActorLocation() end)
        if nativeEntryAvailable(v) then
            return clearPrompt("entrada nativa")
        end
        if not (ppos and vloc and distance2D(ppos, vloc) <= CONFIG.RANGE_M) then
            return clearPrompt("longe do carro")
        end
        if distance2D(vloc, shop.loc) > shopBayRadiusM(shop) + 0.5 then
            return clearPrompt("carro saiu da vaga")
        end
        local okElig, why = eligible(v)
        if not okElig then
            clearPrompt("carro não elegível")
            log("oficina: E recusado (" .. tostring(why) .. ")")
            return false
        end
        return openFor(v, false, shop)
    end
    if not S.open then return end
    if S.confirming then return end
    local ui = mafiaUI()
    if ui and type(ui.IsConfirmOpen) == "function" then
        local ok, open = pcall(ui.IsConfirmOpen)
        if ok and open then return end
    end
    if S.inlineConfirm then
        if name == "enter" then
            local fn = S.inlineConfirm.onYes
            S.inlineConfirm = nil
            if type(fn) == "function" then pcall(fn) end
            render()
        elseif name == "esc" then
            S.inlineConfirm = nil
            S.status, S.statusErr = T("Compra cancelada.", "Purchase cancelled."), false
            render()
        end
        return
    end
    if name == "esc" then return close("Esc") end
    local rows = currentRows()
    local n = #rows
    if n == 0 then return end
    local sel = S.sel[S.tab] or 1
    if name == "up" then
        sel = sel - 1; if sel < 1 then sel = n end
    elseif name == "down" then
        sel = sel + 1; if sel > n then sel = 1 end
    elseif name == "left" then
        return switchTab(-1)
    elseif name == "right" then
        return switchTab(1)
    elseif name == "enter" then
        local row = rows[sel]
        if row then activateRow(row) end
        S.sel[S.tab] = sel
        render()
        return
    else
        return
    end
    S.sel[S.tab] = sel
    -- A prévia acompanha a seleção (visual, sem cobrar) nas linhas que são opções de verdade.
    local row = rows[sel]
    if row and row.previewable ~= false and row.kind ~= "none" then
        local ok, why = previewRow(S.car.obj, row)
        if not ok then
            S.status, S.statusErr = T("O carro recusou esta opção.", "The car rejected this option."), true
            log("prévia falhou: " .. tostring(why))
        end
    end
    render()
end

---------------------------------------------------------------------------
-- Vigia: fecha com pausa, troca de mundo, carro sumido ou jogador longe.
-- Nunca faz varredura: usa a referência guardada e revalida.
---------------------------------------------------------------------------
local function watch()
    if not S.open then return end
    local v = S.car and S.car.obj
    if not valid(v) or addrOf(v) ~= S.car.addr or nameOf(v) ~= S.car.name then
        return close("carro sumiu")
    end
    if not getPC() then return close("sem jogador") end
    if CONFIG.CLOSE_WHEN_PAUSED and gamePaused() then return close("jogo pausado") end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        if ok and open then return close("menu aberto") end
    end
    if not S.testOpen then
        local pawn = getPlayer()
        if not pawn then return close("sem jogador") end
        local ppos, vpos = nil, nil
        pcall(function() ppos = pawn:K2_GetActorLocation() end)
        pcall(function() vpos = v:K2_GetActorLocation() end)
        if ppos and vpos and distance2D(ppos, vpos) > CONFIG.CLOSE_DISTANCE_M then
            return close("longe do carro")
        end
    end
end

---------------------------------------------------------------------------
-- Registro no menu F12 (preços data-driven)
---------------------------------------------------------------------------
local function priceLabels(values)
    local t = {}
    for _, v in ipairs(values) do t[v] = fmtMoney(v) .. " D" end
    return t
end

local function multLabels(values)
    local t = {}
    for _, v in ipairs(values) do t[v] = "x" .. T((tostring(v):gsub("%.", ",")), tostring(v)) end
    return t
end

local function confirmLabels(values)
    local t = {}
    for _, v in ipairs(values) do
        if v == 0 then t[v] = T("sempre", "always")
        else t[v] = string.format(T("acima de %s D", "above %s D"), fmtMoney(v)) end
    end
    return t
end

local function registerMenu()
    local bus = rawget(_G, "MFR")
    if type(bus) ~= "table" or type(bus.registerModule) ~= "function" then return false end
    S.enabled = setting("enabled", S.enabled ~= false) and true or false
    S.missions = setting("missions", CONFIG.ALLOW_IN_MISSIONS) and true or false
    CONFIG.ALLOW_IN_MISSIONS = S.missions

    local options = {
        {
            id = "missions", name = T("Permitir em missões/jobs", "Allow during missions/jobs"), kind = "bool",
            get = function() return S.missions end,
            set = function(v)
                S.missions = v and true or false
                CONFIG.ALLOW_IN_MISSIONS = S.missions
            end,
        },
    }

    local priceOpts = {
        { id = "price_exterior", name = T("Preço: pintura", "Price: paint"), key = "exterior",
          values = CONFIG.PRICE_OPTIONS.price_exterior, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_exterior) },
        { id = "price_livery", name = T("Preço: pintura especial", "Price: livery"), key = "livery",
          values = CONFIG.PRICE_OPTIONS.price_livery, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_livery) },
        { id = "price_interior", name = T("Preço: interior", "Price: interior"), key = "interior",
          values = CONFIG.PRICE_OPTIONS.price_interior, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_interior) },
        { id = "price_plate", name = T("Preço: placa", "Price: plate"), key = "plate",
          values = CONFIG.PRICE_OPTIONS.price_plate, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_plate) },
        { id = "price_roof", name = T("Preço: capota", "Price: roof"), key = "roof",
          values = CONFIG.PRICE_OPTIONS.price_roof, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_roof) },
        { id = "price_wheels", name = T("Preço: rodas", "Price: wheels"), key = "wheels",
          values = CONFIG.PRICE_OPTIONS.price_wheels, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_wheels) },
    }
    for _, opt in ipairs(priceOpts) do
        local key = opt.key
        options[#options + 1] = {
            id = opt.id, name = opt.name, kind = "choice",
            values = opt.values, labels = opt.labels,
            get = function() return CONFIG.PRICES[key] end,
            set = function(v)
                local n = tonumber(v)
                if n and n >= 0 then CONFIG.PRICES[key] = n end
            end,
        }
    end
    options[#options + 1] = {
        id = "engine_price_mult", name = T("Preço: motor", "Price: engine"), kind = "choice",
        values = CONFIG.PRICE_OPTIONS.engine_price_mult,
        labels = multLabels(CONFIG.PRICE_OPTIONS.engine_price_mult),
        get = function() return CONFIG.ENGINE_PRICE_MULT end,
        set = function(v)
            local n = tonumber(v)
            if n and n > 0 then CONFIG.ENGINE_PRICE_MULT = n end
        end,
    }
    options[#options + 1] = {
        id = "confirm_above", name = T("Confirmar compra acima de", "Confirm purchases above"), kind = "choice",
        values = CONFIG.PRICE_OPTIONS.confirm_above,
        labels = confirmLabels(CONFIG.PRICE_OPTIONS.confirm_above),
        get = function() return CONFIG.CONFIRM_ABOVE end,
        set = function(v)
            local n = tonumber(v)
            if n and n >= 0 then CONFIG.CONFIRM_ABOVE = n end
        end,
    }

    options[#options + 1] = {
        id = "mobile", name = T("Oficina móvel (G em qualquer lugar)", "Mobile body shop (G anywhere)"), kind = "bool",
        get = function() return CONFIG.MOBILE == true end,
        set = function(v) CONFIG.MOBILE = v == true end,
    }
    options[#options + 1] = {
        id = "camera", name = T("Câmera cinematográfica ao abrir", "Cinematic camera on open"), kind = "bool",
        get = function() return CONFIG.CAMERA == true end,
        set = function(v)
            CONFIG.CAMERA = v == true
            if not CONFIG.CAMERA then cameraStop("desligada no menu") end
        end,
    }

    pcall(bus.registerModule, {
        id = "bodyshop",
        name = T("Oficina de carroceria (bodyshop)", "Body shop (customization)"),
        isEnabled = function() return S.enabled end,
        setEnabled = function(b)
            S.enabled = b and true or false
            if not S.enabled and S.open then close("desligado") end
        end,
        options = options,
    })
    return true
end

---------------------------------------------------------------------------
-- Recarga por dofile: devolve a prévia pendente, fecha confirmação e desmonta o widget antigo.
---------------------------------------------------------------------------
local function cleanupPrevious()
    local ui = mafiaUI()
    if ui and type(ui.IsConfirmOpen) == "function" and type(ui.CloseConfirm) == "function" then
        local ok, open = pcall(ui.IsConfirmOpen)
        if ok and open then pcall(ui.CloseConfirm, "recarga do bodyshop") end
    end
    if S.open then close("recarga") end
    cameraStop("recarga")
    clearPrompt("recarga")
    S.ui = {}
    S.tabs = nil
    S.pending = {}
    S.inlineConfirm = nil
    S.confirming = false
end
cleanupPrevious()

---------------------------------------------------------------------------
-- Teclas e loop (registrados uma vez; recarga preserva as teclas e troca o loop)
---------------------------------------------------------------------------
_G.MAFIABODYSHOP_DISPATCH = { key = function(name) try("tecla " .. tostring(name), onKey, name) end }

if not rawget(_G, "MAFIABODYSHOP_keysRegistered") then
    _G.MAFIABODYSHOP_keysRegistered = true
    local function bind(key, name)
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIABODYSHOP_DISPATCH")
                if type(d) == "table" and type(d.key) == "function" then d.key(name) end
            end)
        end)
    end
    bind(CONFIG.OPEN_KEY, "g")
    for name, key in pairs(CONFIG.KEYS) do bind(key, name) end
end

-- E da oficina: registro com flag própria. Uma sessão que já carregou a versão sem E tem
-- _G.MAFIABODYSHOP_keysRegistered=true e não registraria a tecla nova no dofile.
if not rawget(_G, "MAFIABODYSHOP_eRegistered") then
    _G.MAFIABODYSHOP_eRegistered = true
    RegisterKeyBind(Key.E, function()
        ExecuteInGameThread(function()
            local d = rawget(_G, "MAFIABODYSHOP_DISPATCH")
            if type(d) == "table" and type(d.key) == "function" then d.key("e") end
        end)
    end)
end

if rawget(_G, "MAFIABODYSHOP_spawnLoop") then pcall(CancelDelayedAction, _G.MAFIABODYSHOP_spawnLoop) end
_G.MAFIABODYSHOP_spawnGen = {}

if rawget(_G, "MAFIABODYSHOP_loop") then pcall(CancelDelayedAction, _G.MAFIABODYSHOP_loop) end
do
    local gen = {}
    _G.MAFIABODYSHOP_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.WATCH_MS, function()
        if _G.MAFIABODYSHOP_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        try("vigia", watch)
        try("oficina", shopWatch)
        return false
    end)
    _G.MAFIABODYSHOP_loop = handle
end

registerMenu()

---------------------------------------------------------------------------
-- API pública
-- IsOpen responde false DURANTE a confirmação: a MafiaUI.Confirm recusa abrir com outro modal
-- (uiModalOpen consulta MafiaBodyshop.IsOpen); o bodyshop continua aberto por baixo do diálogo.
---------------------------------------------------------------------------
_G.MafiaBodyshop = {
    Config = CONFIG,
    State = S,
    IsOpen = function() return S.open == true and S.confirming ~= true end,
    OpenFor = function(v, shop) return openFor(v, true, shop) end,
    OpenNearby = function() return openNearby() end,
    Close = function(reason) return close(reason or "API") end,
    Key = function(name) return try("Key", onKey, name) end,
    Rows = function()
        local rows = currentRows()
        local sel = S.sel[S.tab] or 1
        local out = {}
        for i, r in ipairs(rows) do
            out[i] = (i == sel and "> " or "  ") .. tostring(r.label)
                .. ((r.price and r.price > 0) and (" = " .. fmtMoney(r.price) .. " D") or "")
                .. (rowIsCurrent(r) and "  (atual)" or "")
        end
        return out
    end,

    -- Rodas: só marca provado com mudança real de mesh + restauração. Ver TestWheels acima.
    TestWheels = function(opts) return try("TestWheels", TestWheels, opts) end,
    WheelsProven = function() return S.wheelsProven == true, S.wheelProof end,

    -- Registro local (CARROS SALVOS)
    SaveCurrent = function(name, overwriteId) return saveCurrentCar(name, overwriteId) end,
    ListSaved = function()
        local out = {}
        for _, r in ipairs(S.saved) do
            out[#out + 1] = { id = r.id, name = r.name, model = r.model,
                              modelClass = r.modelClass, savedAt = r.savedAt }
        end
        return out
    end,
    ApplySavedCar = function(idOrRec, vehicle) return applySavedToCurrent(idOrRec, vehicle) end,
    SpawnSavedCar = function(idOrRec) return spawnSavedCar(idOrRec) end,
    DeleteSaved = function(id) return deleteRecord(id) end,
    SavedPath = function() return savePath() end,

    -- Oficinas cadastradas, no formato que o MafiaMapMarkers consome (id/name/desc/loc/rot).
    Shops = function()
        -- Módulo desligado no F12: não anuncia oficina que o prompt não vai atender.
        if S.enabled == false then return {} end
        local out = {}
        for _, s in ipairs(CONFIG.SHOPS) do
            if type(s) == "table" and type(s.loc) == "table" and s.loc.X then
                out[#out + 1] = {
                    id = "bodyshop_" .. tostring(s.id or "oficina"),
                    name = s.markerTitle or s.name or T("Oficina", "Body shop"),
                    desc = s.markerDesc or T("Oficina de carroceria. Personalize o carro.", "Body shop. Customize your car."),
                    loc = { X = s.loc.X, Y = s.loc.Y, Z = s.loc.Z },
                    rot = { Pitch = 0, Yaw = tonumber(s.markerYaw) or 0, Roll = 0 },
                }
            end
        end
        return out
    end,

    -- Stub honesto: a garagem nativa não tem API de guardar carro (pesquisa 2026-11-27).
    StoreInNativeGarage = function(v) return StoreInNativeGarage(v) end,
}

try("ensureMafiaUI", ensureMafiaUI)

log("carregado. E na vaga da oficina; G = oficina móvel (F12). API em _G.MafiaBodyshop.")

