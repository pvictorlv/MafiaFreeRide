-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaFood/Scripts/main.lua. Não editar.
-- MafiaFood: comida e bebida nos balcões do mundo (Free Ride e missões, com salvaguardas).
--   * Perto de um ponto de venda, a pé: prompt "Balcão" (E). E abre a lista no estilo da garagem
--     nativa (MafiaUI.CarSelector) com item, preço e efeito. Comprar cobra em Dinari pelo
--     MafiaEconomy.TrySpend e consome na hora (toast). Sem MafiaEconomy: recusa (nada de graça).
--   * Comida cura na hora pelo BPFL_AbilityUtility.ApplyGenericHealingToActor (fração da vida
--     máxima; vida do jogador é pequena, 15 no Free Ride) e corta o álcool. Fallback: atributo
--     Health do UH13HealthAttributeSet, com teto em MaxHealth.
--   * Bebida soma pontos de álcool que caem com o tempo. Níveis: 1 Alegre (balanço leve da
--     câmera), 2 Bêbado (BP_CameraModifier_Drunk nativo, que põe o MI_PP_Drunk no pós-processo,
--     mais balanço e direção bêbada nativa AH13Vehicle::SetDrunkDriverMode no carro), 3 Muito
--     bêbado (balanço forte). Câmera lenta do nível 3: desligada, sem curva segura no jogo (notes).
--   * Tudo é limpo ao ficar sóbrio, na morte, na troca de mundo, ao desligar e na recarga.
-- Pontos de venda vêm do config.ini ([food] vendor_N = id|tipo|X,Y[,Z]|Nome[|nomarker]).
-- Desenho: notes/food.md. Sondas ao vivo: notes/food-probes.md (build 24975580).
--
-- API _G.MafiaFood: Shops(), State, Config, Items, Vendors(), Status(), Eat(id), Drink(id),
-- Buy(vendorId, itemId, mode "now"|"keep"), Open(vendorId), SetAlcohol(n) (debug), ClearEffects(),
-- ClaimsInteract(), Tick(), Inventory(), AddItem(id), UseItem(slot), DropItem(slot), OpenPocket(),
-- Discover(), LastScan().
-- Barracas automáticas: pontos WISO de mercado perto do jogador viram pontos "stall" (auto_N no ini).
-- Bolso: até 4 itens (tela da tecla I; no carro só parado), gravado em [food] pocket.
-- Eventos no barramento _G.MFR: food.eat {item, healed}, food.drunk_level {level}.

local UEHelpers = require("UEHelpers")

-- Idioma: mesmo padrão dos outros módulos (MFR.text no bundle; sozinho relê o motor a cada 10 s).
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
    ---@param pt string
    ---@param en string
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
    MODULE_ID = "food",
    ENABLED = true,
    ACTIVE_IN_MISSIONS = true,      -- comprar é inofensivo; cinemática/entrada bloqueada sempre barram
    DRUNK_EFFECTS = true,           -- menu: efeitos visuais da bebida
    DRUNK_DRIVING = true,           -- menu: direção bêbada nativa no carro (nível >= 2)

    TICK_MS = 250,
    INTERACT_RADIUS_M = 3.5,        -- raio horizontal do balcão
    INTERACT_RADIUS_NOZ_M = 6,      -- pontos sem Z (ou aproximados): só 2D e raio maior
    INTERACT_MAX_DZ_M = 3,
    THEFT_CHECK_S = 1.0,            -- cadência da consulta ao roubo de carro com o prompt na tela
    E_DEFER_MS = 200,               -- espera para ver se o saque (MCC) pegou o mesmo E

    -- Qualquer banca de mercado à frente do jogador vira balcão (trace; ver lookStall).
    LOOK_STALLS = true,
    LOOK_REACH_M = 2.0,             -- alcance do trace a partir do centro do jogador
    LOOK_HEIGHTS = { -40, -70 },    -- cm em relação ao centro da cápsula (altura da mesa)
    LOOK_CACHE_S = 0.4,

    -- Álcool: pontos; nível = maior limiar atingido. Queda por minuto de jogo não pausado.
    ALCOHOL_MAX = 10,
    LEVEL_THRESHOLDS = { 1.0, 3.0, 6.0 },
    DECAY_PER_MIN = 0.4,
    FOOD_DECAY_MULT = 3,            -- depois de comer, o álcool cai N vezes mais rápido...
    FOOD_DECAY_BOOST_S = 120,       -- ...por este tempo
    MODIFIER_MIN_LEVEL = 2,         -- pós-processo nativo a partir deste nível
    DRIVING_MIN_LEVEL = 2,
    -- Balanço da câmera (AddYaw/PitchInput como derivada de um seno: não acumula desvio).
    -- Unidades de input do controller; conferidas ao vivo (notes/food.md).
    SWAY = {
        [1] = { yaw = 0.05, pitch = 0.02, period = 7 },
        [2] = { yaw = 0.12, pitch = 0.05, period = 5.5 },
        [3] = { yaw = 0.25, pitch = 0.10, period = 4 },
    },
    -- Câmera lenta curta no nível 3 pelo TriggerWorldSlowdown: precisa de um UCurveFloat do jogo,
    -- e nenhum asset de curva de desaceleração foi achado (só curvas de foco/aim assist). Fica
    -- desligado; ver notes/food.md.
    SLOWMO = false,

    HEAL_FLASH_S = 1.5,             -- BP_CameraModifier_Heal (flash nativo) ao comer

    -- Viagem rápida pelo mapa nativo (o MafiaMapMarkers detecta a confirmação no mapa).
    -- config.ini [food] fast_travel_kinds = stall (lista de tipos: stall,bar,grocery; vazio = nenhum).
    FAST_TRAVEL_KINDS = { stall = true },
    FT_DIST_CM = 300,               -- o jogador chega a esta distância do ponto (na frente da barraca)
    FT_MAX_DZ_CM = 250,             -- chão aceito no máximo a esta diferença de altura do ponto
    FT_FADE_S = 0.35,               -- fade nativo da câmera (PlayerCameraManager:StartCameraFade)
    FT_POLL_MS = 300,               -- tela preta: refaz o trace de chão a cada N ms...
    FT_POLL_TRIES = 15,             -- ...até N vezes (célula do destino ainda carregando)
    FT_FALL_DZ_CM = 300,            -- caiu mais que isto abaixo do ponto provisório: recoloca

    ASSETS = {
        abilityLib = "/Game/Nero/Core/Abilities/BPFL_AbilityUtility.BPFL_AbilityUtility_C",
        drunkMod = "/Game/Nero/Camera/Modifiers/BP_CameraModifier_Drunk.BP_CameraModifier_Drunk_C",
        healMod = "/Game/Nero/Camera/Modifiers/BP_CameraModifier_Heal.BP_CameraModifier_Heal_C",
    },

    -- Cardápio por tipo de ponto (lista de ids; config.ini menu_<tipo> = a,b,c)
    MENUS = {
        grocery = { "bread", "sandwich", "meal" },
        stall = { "bread", "sandwich", "wine", "coffee" },
        bar = { "beer", "wine", "grappa", "coffee" },
    },

    -- Pontos padrão (usados só se o config.ini não tiver nenhum vendor_N). loc.Z nil = só 2D.
    -- Fontes: notes/food-probes.md e MafiaInteriors (porta do Galante, sem Z).
    DEFAULT_VENDORS = {
        { id = "market_sanceleste", kind = "grocery", loc = { X = -9674, Y = -46961, Z = 16188 } },
        { id = "market_table", kind = "stall", loc = { X = -6390, Y = -42804, Z = 16125 } },
        { id = "bar_galante", kind = "bar", loc = { X = -46369, Y = 142054 } },
        -- Posição aproximada (inverso da afim do mapa); o jogo já tem o ícone nativo "bar".
        { id = "bar_ginevra", kind = "bar", loc = { X = -57257, Y = 153717 }, nomarker = true },
        -- Barraca de bebidas da praça de San Celeste (posição lida ao vivo em 2026-11-29).
        { id = "bar_sanceleste_stand", kind = "bar", loc = { X = -8211, Y = -45461, Z = 16115 } },
    },
    MAX_VENDORS = 64,

    -- Barracas automáticas: as bancas são cenário fixo; os únicos atores são os pontos de
    -- animação WISO (base nativa NeroBaseAnimSequenceWiActor, ~85 carregados perto do jogador).
    -- A cada DISCOVER_S: GetAllActorsOfClass da base (classe /Script em cache), filtro pelo nome
    -- da classe (sem ler struct) e só então a posição dos poucos que casam.
    DISCOVER = true,
    DISCOVER_S = 5,
    -- Endurecido em 2026-11-29 (auto_3, barraca isolada no campo achada de carro): só a pé,
    -- perto, na mesma altura do jogador e com chão logo abaixo do ponto. Ver notes/food.md.
    DISCOVER_RANGE_M = 25,
    DISCOVER_MAX_DZ_M = 3,          -- |Z do ponto - pés do jogador|
    DISCOVER_GROUND_M = 1.5,        -- o trace para baixo tem de achar chão até esta distância
    DISCOVER_MERGE_M = 8,           -- pontos a menos disto viram um só (inclui os do ini)
    DISCOVER_MAX_READS = 12,        -- teto de posições lidas por varredura
    AUTO_MAX = 40,                  -- teto de barracas gravadas no ini (auto_N)
    WI_BASE_CLASS = "/Script/Nero.NeroBaseAnimSequenceWiActor",
    -- Nome da classe (minúsculo) contém um destes: classes de mercado que existem nos assets
    -- (BP_WISOStandTalkingVendorCustomer{Mix,Male}, BP_WISOVendorCalling, BP_WISOMeatSeller_v1,
    -- BP_WISOStandCookCutVeg, BP_WISOStandBrowseWares{Table,Stall}, BP_WISOPUPPETStandBrowseWaresTable_NoEntry).
    STALL_CLASS_PATTERNS = { "vendor", "cookcutveg", "browsewares", "meatseller", "market", "butcher", "fishseller", "fruitseller" },

    -- Bolso: itens comprados para depois (comida e bebida juntas). Tecla I (sem uso nativo:
    -- IMC_OnFoot liga IA_Inventory_Tap só à roda do mouse e ao LB). No carro só parado.
    POCKET_MAX = 4,
    POCKET_VEHICLE_MAX_SPEED = 150, -- cm/s
}

-- Itens. heal = fração da vida máxima; alcohol = pontos (negativo corta); cut = quanto a comida
-- corta do álcool. Preços em Dinari. Ajustáveis no config.ini (price_/heal_/alcohol_<id>).
local ITEMS = {
    bread = { kind = "food", price = 3, heal = 0.25, cut = 0.5 },
    sandwich = { kind = "food", price = 6, heal = 0.50, cut = 1.0 },
    meal = { kind = "food", price = 12, heal = 1.00, cut = 2.0 },
    beer = { kind = "drink", price = 2, alcohol = 1.5 },
    wine = { kind = "drink", price = 4, alcohol = 2.0 },
    grappa = { kind = "drink", price = 6, alcohol = 3.5 },
    coffee = { kind = "drink", price = 2, alcohol = -2.0 },
}
local ITEM_ORDER = { "bread", "sandwich", "meal", "beer", "wine", "grappa", "coffee" }

-- Textos como funções: T no carregamento ainda não sabe o idioma do jogo.
local TXT = {}
function TXT.item(id)
    if id == "bread" then return T("Pão", "Bread") end
    if id == "sandwich" then return T("Sanduíche", "Sandwich") end
    if id == "meal" then return T("Refeição completa", "Full meal") end
    if id == "beer" then return T("Cerveja", "Beer") end
    if id == "wine" then return T("Vinho", "Wine") end
    if id == "grappa" then return T("Grappa", "Grappa") end
    if id == "coffee" then return T("Café", "Coffee") end
    return tostring(id)
end
function TXT.level(n)
    if n == 1 then return T("Alegre", "Tipsy") end
    if n == 2 then return T("Bêbado", "Drunk") end
    if n >= 3 then return T("Muito bêbado", "Very drunk") end
    return T("Sóbrio", "Sober")
end
function TXT.vendor(id, kind)
    if id == "market_sanceleste" then return T("Mercado de San Celeste", "San Celeste Market") end
    if id == "market_table" then return T("Banca da feira", "Market stall") end
    if id == "bar_galante" then return T("Bar do Galante", "Galante Bar") end
    if id == "bar_ginevra" then return T("Bar Caffè Ginevra", "Bar Caffè Ginevra") end
    if id == "bar_sanceleste_stand" then return T("Barraca de bebidas", "Drinks stand") end
    if kind == "bar" then return T("Bar", "Bar") end
    if kind == "stall" then return T("Barraca de comida", "Food stall") end
    return T("Mercearia", "Grocery")
end
function TXT.kindDesc(kind)
    if kind == "bar" then return T("Bebidas e café", "Drinks and coffee") end
    if kind == "stall" then return T("Lanches e café", "Snacks and coffee") end
    return T("Comida que recupera a vida", "Food that restores health")
end

local TAG = "[MafiaFood] "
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

local function emit(event, data)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then pcall(bus.emit, event, data) end
end

local function fmtMoney(n)
    n = math.floor((n or 0) + 0.5)
    local s = tostring(math.abs(n))
    local sep = T(".", ",")
    local out = s:reverse():gsub("(%d%d%d)", "%1" .. sep):reverse():gsub("^%" .. sep, "")
    return (n < 0 and "-" or "") .. out .. " D"
end

local function now() return os.clock() end

---------------------------------------------------------------------------
-- Estado (preservado entre recargas)
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIAFOOD_S")
if type(S) ~= "table" then
    S = { enabled = CONFIG.ENABLED, alcohol = 0, level = 0, fx = {}, worldAddr = nil }
    _G.MAFIAFOOD_S = S
end
S.fx = S.fx or {}
S.alcohol = tonumber(S.alcohol) or 0
S.level = tonumber(S.level) or 0

local function setting(key, default)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local ok, v = pcall(bus.getSetting, CONFIG.MODULE_ID, key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end

---------------------------------------------------------------------------
-- Configuração do ini (pura: testável sem o jogo)
---------------------------------------------------------------------------
local L = {}

--- "id|tipo|X,Y[,Z]|Nome[|nomarker]" -> vendor ou nil, motivo.
function L.parseVendor(raw)
    if type(raw) ~= "string" or not raw:match("%S") then return nil, "vazio" end
    local parts = {}
    for p in (raw .. "|"):gmatch("([^|]*)|") do parts[#parts + 1] = (p:gsub("^%s+", ""):gsub("%s+$", "")) end
    local id, kind, pos, name, flag = parts[1], parts[2], parts[3], parts[4], parts[5]
    if not id or id == "" or not id:match("^[%w_%-]+$") then return nil, "id inválido" end
    if not CONFIG.MENUS[kind or ""] then return nil, "tipo inválido (grocery|bar|stall)" end
    local x, y, z = (pos or ""):match("^(-?[%d%.]+)%s*,%s*(-?[%d%.]+)%s*,?%s*(-?[%d%.]*)$")
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y) then return nil, "posição inválida (X,Y[,Z] em cm)" end
    return { id = id, kind = kind, loc = { X = x, Y = y, Z = z },
             name = (name and name ~= "") and name or nil,
             nomarker = flag ~= nil and flag:lower() == "nomarker" }
end

--- Nível pelo total de álcool.
function L.levelFor(a)
    local lv = 0
    for i, th in ipairs(CONFIG.LEVEL_THRESHOLDS) do if a >= th then lv = i end end
    return lv
end

--- Álcool depois de dt segundos.
function L.decay(a, dt, boosted)
    local rate = CONFIG.DECAY_PER_MIN / 60 * (boosted and CONFIG.FOOD_DECAY_MULT or 1)
    return math.max(0, a - rate * math.max(0, dt))
end

--- Pontos de vida a curar (fração da máxima, sem passar dela).
function L.healAmount(hp, max, frac)
    if not (hp and max) or max <= 0 then return 0 end
    return math.max(0, math.min(max - hp, max * frac))
end

--- "stall, bar" -> { stall = true, bar = true } (só tipos conhecidos; vazio = nenhum).
function L.parseKinds(raw)
    local out = {}
    if type(raw) ~= "string" then return out end
    for k in raw:lower():gmatch("[%a_]+") do
        if CONFIG.MENUS[k] then out[k] = true end
    end
    return out
end

--- Pontos candidatos para chegar a `dist` cm de `loc`, em `n` direções a partir de `yaw0`
--- (graus). Cada um traz a posição 2D e o yaw que olha para o ponto. Pura.
function L.travelCandidates(loc, dist, n, yaw0)
    local out = {}
    n = math.max(1, math.floor(n or 8))
    for i = 0, n - 1 do
        local yaw = (yaw0 or 0) + i * 360 / n
        local r = math.rad(yaw)
        local x, y = loc.X + math.cos(r) * dist, loc.Y + math.sin(r) * dist
        local face = math.deg(math.atan(loc.Y - y, loc.X - x))
        out[#out + 1] = { X = x, Y = y, dirYaw = yaw, faceYaw = face }
    end
    return out
end

local function loadSettings()
    S.enabled = setting("enabled", CONFIG.ENABLED)
    CONFIG.ACTIVE_IN_MISSIONS = setting("missions", CONFIG.ACTIVE_IN_MISSIONS)
    CONFIG.DRUNK_EFFECTS = setting("drunk_effects", CONFIG.DRUNK_EFFECTS)
    CONFIG.DRUNK_DRIVING = setting("drunk_driving", CONFIG.DRUNK_DRIVING)
    CONFIG.DECAY_PER_MIN = math.max(0, setting("decay_per_min", CONFIG.DECAY_PER_MIN))
    CONFIG.FOOD_DECAY_MULT = math.max(1, setting("food_decay_mult", CONFIG.FOOD_DECAY_MULT))
    CONFIG.INTERACT_RADIUS_M = math.max(1, setting("interact_radius_m", CONFIG.INTERACT_RADIUS_M))
    for id, it in pairs(ITEMS) do
        it.price = math.max(0, math.floor(setting("price_" .. id, it.price)))
        if it.kind == "food" then
            it.heal = math.max(0, math.min(1, setting("heal_" .. id, it.heal)))
        else
            it.alcohol = setting("alcohol_" .. id, it.alcohol)
        end
    end
    for kind in pairs(CONFIG.MENUS) do
        local raw = setting("menu_" .. kind, "")
        if raw:match("%S") then
            local list = {}
            for id in raw:gmatch("[%w_]+") do if ITEMS[id] then list[#list + 1] = id end end
            if #list > 0 then CONFIG.MENUS[kind] = list end
        end
    end
    CONFIG.FAST_TRAVEL_KINDS = L.parseKinds(setting("fast_travel_kinds", "stall"))
    CONFIG.DISCOVER = setting("discover", CONFIG.DISCOVER)
    CONFIG.AUTO_MAX = math.max(0, math.floor(setting("auto_max", CONFIG.AUTO_MAX)))
    local vendors, seen = {}, {}
    local function readKey(prefix, i, auto)
        local raw = setting(prefix .. i, "")
        if not raw:match("%S") then return end
        local v, why = L.parseVendor(raw)
        if v and not seen[v.id] then
            seen[v.id] = true
            v.auto = auto
            vendors[#vendors + 1] = v
        else
            log(string.format("[food] %s%d ignorado (%s): %s", prefix, i, tostring(why or "id repetido"), raw))
        end
    end
    for i = 1, CONFIG.MAX_VENDORS do readKey("vendor_", i, false) end
    if #vendors == 0 then
        for _, d in ipairs(CONFIG.DEFAULT_VENDORS) do
            seen[d.id] = true
            vendors[#vendors + 1] = { id = d.id, kind = d.kind, nomarker = d.nomarker,
                loc = { X = d.loc.X, Y = d.loc.Y, Z = d.loc.Z } }
        end
    end
    local autoCount = 0
    for i = 1, CONFIG.AUTO_MAX do
        local before = #vendors
        readKey("auto_", i, true)
        if #vendors > before then autoCount = i end
    end
    S.autoNext = autoCount + 1 -- próxima chave auto_N livre
    S.vendors = vendors
    -- Bolso: "bread,wine" (só ids conhecidos, até POCKET_MAX)
    S.pocket = {}
    for id in setting("pocket", ""):gmatch("[%w_]+") do
        if ITEMS[id] and #S.pocket < CONFIG.POCKET_MAX then S.pocket[#S.pocket + 1] = id end
    end
end

--- Mescla: o ponto novo está a menos de r cm (2D) de algum existente?
function L.nearAny(list, loc, r)
    for _, v in ipairs(list) do
        if v.loc and math.abs(v.loc.X - loc.X) <= r and math.abs(v.loc.Y - loc.Y) <= r then
            local dx, dy = v.loc.X - loc.X, v.loc.Y - loc.Y
            if dx * dx + dy * dy <= r * r then return v end
        end
    end
    return nil
end

--- Nome de classe é de barraca/vendedor?
function L.isStallClass(name)
    if type(name) ~= "string" then return false end
    local n = name:lower()
    if not n:find("wiso", 1, true) then return false end
    for _, p in ipairs(CONFIG.STALL_CLASS_PATTERNS) do
        if n:find(p, 1, true) then return true end
    end
    return false
end
loadSettings()

local function vendorName(v) return v.name or TXT.vendor(v.id, v.kind) end
local function vendorById(id)
    for _, v in ipairs(S.vendors or {}) do if v.id == id then return v end end
    return nil
end

---------------------------------------------------------------------------
-- Classes e assets. /Script: cache permanente. /Game: LoadAsset uma vez e fixado num
-- ObjectLibrary no RootSet (regra do GC do AGENT_BRIEF); nunca em loop.
---------------------------------------------------------------------------
_G.MAFIAFOOD_classes = rawget(_G, "MAFIAFOOD_classes") or {}
local NATIVE = _G.MAFIAFOOD_classes
local function native(p)
    local c = NATIVE[p]
    if valid(c) then return c end
    if c == false then return nil end
    local ok, found = pcall(StaticFindObject, p)
    if ok and valid(found) then NATIVE[p] = found; return found end
    NATIVE[p] = false
    log("não encontrado: " .. p)
    return nil
end

local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000
local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end
local function usable(o) return valid(o) and not condemned(o) end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAFOOD_PIN")
    if usable(lib) then return lib end
    local libCls = native("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local pk = valid(eng) and eng:GetOuter() or nil
        if valid(pk) and pk:GetFullName() == "Package /Engine/Transient" then pkg = pk end
    end)
    if not (usable(libCls) and valid(pkg)) then return nil end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName(string.format("MafiaFood_Pin_%d", os.time())), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIAFOOD_PIN = created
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

_G.MAFIAFOOD_assets = rawget(_G, "MAFIAFOOD_assets") or {}
local ASSETS = _G.MAFIAFOOD_assets
local FAIL_AT = {}
--- Asset /Game fixado (ações pontuais e a 1ª aplicação de efeito; nunca por tick).
local function gameAsset(p)
    local o = ASSETS[p]
    if o ~= nil then
        if usable(o) then return o end
        ASSETS[p] = nil
    end
    if FAIL_AT[p] and now() - FAIL_AT[p] < 20 then return nil end
    local ok, loaded = pcall(LoadAsset, p)
    if not ok or not usable(loaded) then FAIL_AT[p] = now(); log("não carregou: " .. p); return nil end
    if not pinObject(loaded) then FAIL_AT[p] = now(); log("não fixou: " .. p); return nil end
    ASSETS[p] = loaded
    return loaded
end

local P = {
    vehicle = "/Script/H13Vehicles.H13Vehicle",
    healthSet = "/Script/H13Health.H13HealthAttributeSet",
    subsysLib = "/Script/Engine.Default__SubsystemBlueprintLibrary",
    missionSubsys = "/Script/H13MissionSystem.H13MissionSubsystem",
    cineSubsys = "/Script/H13Cinematic.H13CinematicSubsystem",
}

local function getWorld() local w = UEHelpers.GetWorld(); return valid(w) and w or nil end
local function getPlayer() local p = UEHelpers.GetPlayer(); return valid(p) and p or nil end
local function getPC()
    local ok, pc = pcall(UEHelpers.GetPlayerController)
    return (ok and valid(pc)) and pc or nil
end
local function cameraManager()
    local pc = getPC()
    if not pc then return nil end
    local cm = nil
    pcall(function() cm = pc.PlayerCameraManager end)
    return valid(cm) and cm or nil
end

local function isPaused()
    local gs, w = UEHelpers.GetGameplayStatics(), getWorld()
    if not (valid(gs) and w) then return true end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function dist2D(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

---------------------------------------------------------------------------
-- Contexto (mesmas leituras do MafiaEconomy). Só leitura.
---------------------------------------------------------------------------
local ctxCache = { at = -1, free = false }
local function inFreeRide(pawn)
    local t = now()
    if t - ctxCache.at < 3 then return ctxCache.free end
    local free = false
    local lib, cls = native(P.subsysLib), native(P.missionSubsys)
    if lib and cls then
        pcall(function()
            local ms = lib:GetWorldSubsystem(pawn, cls)
            if not valid(ms) then return end
            free = ms:GetProgressionMode().TagName:ToString():find("FreeRide", 1, true) ~= nil
            if free and ms:IsActiveJobActivity() then free = false end
        end)
    end
    ctxCache.at, ctxCache.free = t, free
    return free
end

local function cinematicPlaying(pawn)
    local lib, cls = native(P.subsysLib), native(P.cineSubsys)
    if not (lib and cls) then return false end
    local ok, sub = pcall(function() return lib:GetGameInstanceSubsystem(pawn, cls) end)
    if not ok or not valid(sub) then return false end
    local seqActor = sub.PrimaryLevelSequenceActor
    if not valid(seqActor) then return false end
    local seqPlayer = seqActor.SequencePlayer
    if not valid(seqPlayer) then return false end
    local okP, playing = pcall(function() return seqPlayer:IsPlaying() end)
    return okP and playing == true
end

local function inputBlocked()
    local pc = getPC()
    if not pc then return true end
    local ok, b = pcall(function() return pc:IsMoveInputIgnored() or pc:IsLookInputIgnored() end)
    return ok and b == true
end

local function menuOpen()
    local m = rawget(_G, "MafiaMenu")
    if type(m) == "table" and type(m.IsOpen) == "function" then
        local ok, o = pcall(m.IsOpen)
        if ok and o then return true end
    end
    return false
end

local function mafiaUI()
    local ui = rawget(_G, "MafiaUI")
    return type(ui) == "table" and ui or nil
end

local function uiModalOpen()
    local ui = mafiaUI()
    if not ui then return false end
    if type(ui.IsConfirmOpen) == "function" then
        local ok, o = pcall(ui.IsConfirmOpen)
        if ok and o then return true end
    end
    if type(ui.CarSelector) == "table" and type(ui.CarSelector.IsOpen) == "function" then
        local ok, o = pcall(ui.CarSelector.IsOpen)
        if ok and o then return true end
    end
    return false
end

local function isActive(pawn)
    if not S.enabled then return false end
    if CONFIG.ACTIVE_IN_MISSIONS then return true end
    return inFreeRide(pawn)
end

local function isVehicle(a)
    local cls = native(P.vehicle)
    if not (cls and valid(a)) then return false end
    local ok, r = pcall(function() return a:IsA(cls) end)
    return ok and r == true
end

local function playerVehicle(pawn)
    local parent = nil
    pcall(function() parent = pawn:GetAttachParentActor() end)
    if valid(parent) and isVehicle(parent) then return parent end
    return nil
end

local function attachedToAnything(pawn)
    local parent = nil
    pcall(function() parent = pawn:GetAttachParentActor() end)
    return valid(parent)
end

---------------------------------------------------------------------------
-- Vida
---------------------------------------------------------------------------
local function readHealth(pawn)
    local hp, max = nil, nil
    pcall(function()
        local h = pawn.NeroHealthComponent
        if valid(h) then hp, max = h:GetHealth(), h:GetMaxHealth() end
    end)
    if type(hp) ~= "number" or type(max) ~= "number" then return nil, nil end
    return hp, max
end

-- Fallback: atributo Health do UH13HealthAttributeSet (mesmo caminho do MafiaAllies.Toughness),
-- só floats existentes, teto em MaxHealth.
local function healByAttribute(pawn, amount)
    local cls = native(P.healthSet)
    if not cls then return false end
    local as = nil
    pcall(function()
        local asc = pawn.NeroHealthComponent.AbilitySystemComponent
        if valid(asc) then as = asc:GetAttributeSet(cls) end
    end)
    if not valid(as) then return false end
    local okR, hp, max = pcall(function() return as.Health.CurrentValue, as.MaxHealth.CurrentValue end)
    if not (okR and type(hp) == "number" and type(max) == "number") or hp <= 0 then return false end
    local v = math.min(max, hp + amount)
    return pcall(function() as.Health.BaseValue = v; as.Health.CurrentValue = v end)
end

--- Cura amount pontos; devolve pontos realmente curados (lidos de volta).
local function heal(pawn, amount)
    if amount <= 0 then return 0 end
    local before = readHealth(pawn)
    if not before or before <= 0 then return 0 end
    local done = false
    local cls = gameAsset(CONFIG.ASSETS.abilityLib)
    if cls then
        local okC, lib = pcall(function() return cls:GetCDO() end)
        if okC and usable(lib) then
            done = pcall(function() lib:ApplyGenericHealingToActor(pawn, amount, pawn) end)
        end
    end
    local after = readHealth(pawn)
    if not done or not after or after <= before then
        if healByAttribute(pawn, amount) then
            log("cura pelo atributo (fallback)")
            after = readHealth(pawn)
        end
    end
    return math.max(0, (after or before) - before)
end

---------------------------------------------------------------------------
-- Efeitos (idempotentes; aplicados a cada tick conforme o nível)
---------------------------------------------------------------------------
local FX = {}

-- Modificador de câmera nosso: { obj, addr, cm = endereço do camera manager }.
function FX.dropMod(slot)
    local m = S.fx[slot]
    S.fx[slot] = nil
    if type(m) ~= "table" then return end
    local cm = cameraManager()
    if cm and addrOf(cm) == m.cm and valid(m.obj) and addrOf(m.obj) == m.addr then
        pcall(function() cm:RemoveCameraModifier(m.obj) end)
    end
end

function FX.addMod(slot, path)
    local m = S.fx[slot]
    local cm = cameraManager()
    if not cm then return false end
    if type(m) == "table" then
        if m.cm == addrOf(cm) and valid(m.obj) and addrOf(m.obj) == m.addr then return true end
        S.fx[slot] = nil -- camera manager trocou (mundo/recarga): a referência é velha, não toca
    end
    local cls = gameAsset(path)
    if not cls then return false end
    local ok, mod = pcall(function() return cm:AddNewCameraModifier(cls) end)
    if not (ok and valid(mod)) then log("modificador de câmera não entrou: " .. path); return false end
    S.fx[slot] = { obj = mod, addr = addrOf(mod), cm = addrOf(cm) }
    return true
end

function FX.setDrunkDriving(veh)
    local cur = S.fx.veh
    if cur and (not veh or addrOf(veh) ~= cur.addr) then
        if valid(cur.obj) and addrOf(cur.obj) == cur.addr then
            pcall(function() cur.obj:SetDrunkDriverMode(false) end)
        end
        S.fx.veh = nil
        log("direção bêbada desligada")
    end
    if veh and not S.fx.veh then
        local ok = pcall(function() veh:SetDrunkDriverMode(true) end)
        if ok then
            S.fx.veh = { obj = veh, addr = addrOf(veh) }
            log("direção bêbada ligada")
        end
    end
end

function FX.sway(level, pawn)
    local cfg = CONFIG.SWAY[level]
    local pc = getPC()
    if not (cfg and pc) then S.fx.swayT = nil; return end
    local t = now()
    local prev = S.fx.swayT
    S.fx.swayT = t
    if not prev or t - prev > 1 then return end -- recomeça sem salto
    local w = 2 * math.pi / cfg.period
    local dy = cfg.yaw * (math.sin(w * t) - math.sin(w * prev))
    local dp = cfg.pitch * (math.sin(1.7 * w * t) - math.sin(1.7 * w * prev))
    pcall(function() pc:AddYawInput(dy); pc:AddPitchInput(dp) end)
end

--- Remove todos os efeitos (pós-processo, flash, direção bêbada, balanço).
local function clearEffects(reason)
    FX.dropMod("drunk")
    FX.dropMod("heal")
    S.fx.healUntil = nil
    FX.setDrunkDriving(nil)
    S.fx.swayT = nil
    if reason then log("efeitos limpos (" .. tostring(reason) .. ")") end
end

local function setLevel(lv)
    if lv == S.level then return end
    local old = S.level
    S.level = lv
    log(string.format("nível %d -> %d (álcool %.2f)", old, lv, S.alcohol))
    if lv == 0 then clearEffects("sóbrio") end
    emit("food.drunk_level", { level = lv })
end

local function setAlcohol(n)
    S.alcohol = math.max(0, math.min(CONFIG.ALCOHOL_MAX, tonumber(n) or 0))
    setLevel(L.levelFor(S.alcohol))
    return S.alcohol, S.level
end

local function applyEffects(pawn)
    local lv = S.level
    local blocked = cinematicPlaying(pawn) or menuOpen() or uiModalOpen()
    local wantFx = S.enabled and CONFIG.DRUNK_EFFECTS and lv >= 1 and not cinematicPlaying(pawn)
    if wantFx and lv >= CONFIG.MODIFIER_MIN_LEVEL then
        FX.addMod("drunk", CONFIG.ASSETS.drunkMod)
    elseif S.fx.drunk then
        FX.dropMod("drunk")
    end
    local veh = playerVehicle(pawn)
    local wantDrive = S.enabled and CONFIG.DRUNK_DRIVING and lv >= CONFIG.DRIVING_MIN_LEVEL and veh ~= nil
    FX.setDrunkDriving(wantDrive and veh or nil)
    if wantFx and not veh and not blocked and not attachedToAnything(pawn) then
        FX.sway(lv, pawn)
    else
        S.fx.swayT = nil
    end
    if S.fx.healUntil and now() >= S.fx.healUntil then
        FX.dropMod("heal")
        S.fx.healUntil = nil
    end
end

local function healFlash()
    if not FX.addMod("heal", CONFIG.ASSETS.healMod) then return end
    S.fx.healUntil = now() + CONFIG.HEAL_FLASH_S
    ExecuteInGameThreadWithDelay(math.floor(CONFIG.HEAL_FLASH_S * 1000), function()
        if S.fx.healUntil and now() >= S.fx.healUntil - 0.05 then
            try("flash", function() FX.dropMod("heal"); S.fx.healUntil = nil end)
        end
    end)
end

---------------------------------------------------------------------------
-- Consumo
---------------------------------------------------------------------------
--- Come o item (sem cobrar). Devolve os pontos de vida curados ou nil, motivo.
local function eat(id)
    local it = ITEMS[id]
    if not (it and it.kind == "food") then return nil, "não é comida" end
    local pawn = getPlayer()
    if not pawn then return nil, "sem jogador" end
    local hp, max = readHealth(pawn)
    if not hp then return nil, "vida ilegível" end
    if hp <= 0 then return nil, "morto" end
    local healed = heal(pawn, L.healAmount(hp, max, it.heal))
    if healed > 0 and CONFIG.DRUNK_EFFECTS then healFlash() end
    if S.alcohol > 0 then
        S.foodBoostUntil = now() + CONFIG.FOOD_DECAY_BOOST_S
        setAlcohol(S.alcohol - (it.cut or 0))
    end
    log(string.format("comeu %s: +%.2f vida (%.2f/%.2f)", id, healed, hp + healed, max))
    emit("food.eat", { item = id, healed = healed })
    return healed
end

--- Bebe o item (sem cobrar). Devolve o nível novo.
local function drink(id)
    local it = ITEMS[id]
    if not (it and it.kind == "drink") then return nil, "não é bebida" end
    setAlcohol(S.alcohol + (it.alcohol or 0))
    log(string.format("bebeu %s: álcool %.2f, nível %d", id, S.alcohol, S.level))
    return S.level
end

local function money()
    local eco = rawget(_G, "MafiaEconomy")
    if type(eco) == "table" and type(eco.GetMoney) == "function" then
        local ok, m = pcall(eco.GetMoney)
        if ok and type(m) == "number" then return m end
    end
    return nil
end

local function toast(text, kind)
    local ui = mafiaUI()
    if ui and type(ui.Toast) == "function" then pcall(ui.Toast, text, 3, kind) end
end

local function effectText(id)
    local it = ITEMS[id]
    if it.kind == "food" then
        if it.heal >= 1 then return T("Vida cheia", "Full health") end
        return string.format(T("+%d%% de vida", "+%d%% health"), math.floor(it.heal * 100 + 0.5))
    end
    if (it.alcohol or 0) < 0 then return T("Corta o álcool", "Sobers you up") end
    if it.alcohol >= 3 then return T("Teor forte", "Strong drink") end
    if it.alcohol >= 2 then return T("Teor médio", "Medium drink") end
    return T("Teor leve", "Light drink")
end

---------------------------------------------------------------------------
-- Bolso
---------------------------------------------------------------------------
local POCKET = {}

function POCKET.save()
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.setSetting) == "function" then
        pcall(bus.setSetting, CONFIG.MODULE_ID, "pocket", table.concat(S.pocket, ","))
    end
end

--- Guarda um item. Devolve ok, motivo.
function POCKET.add(id)
    if not ITEMS[id] then return false, "item desconhecido" end
    if #S.pocket >= CONFIG.POCKET_MAX then return false, "cheio" end
    S.pocket[#S.pocket + 1] = id
    POCKET.save()
    return true
end

function POCKET.remove(slot)
    slot = tonumber(slot)
    if not slot or not S.pocket[slot] then return nil end
    local id = table.remove(S.pocket, slot)
    POCKET.save()
    return id
end

--- Comida com vida cheia e sóbrio: não desperdiça.
local function notHungry(pawn, it)
    if it.kind ~= "food" then return false end
    local hp, max = readHealth(pawn)
    return hp ~= nil and max ~= nil and hp >= max and S.alcohol <= 0
end

--- Consome o item do slot. Devolve ok, mensagem.
function POCKET.use(slot)
    local id = S.pocket[tonumber(slot) or 0]
    if not id then return false, "slot vazio" end
    local pawn = getPlayer()
    if not pawn then return false, "sem jogador" end
    local it = ITEMS[id]
    if notHungry(pawn, it) then return false, T("Você está satisfeito", "You are not hungry") end
    POCKET.remove(slot)
    if it.kind == "food" then eat(id) else drink(id) end
    toast(TXT.item(id), it.kind == "food" and "success" or "info")
    log("usou do bolso: " .. id)
    return true, TXT.item(id)
end

local function pocketLabel()
    return string.format(T("Guardar (%d/%d)", "Keep (%d/%d)"), #S.pocket, CONFIG.POCKET_MAX)
end

--- Cobra e consome (mode "now") ou guarda no bolso (mode "keep"). Devolve ok, mensagem.
local function buy(vendorId, itemId, mode)
    local it = ITEMS[itemId]
    if not it then return false, "item desconhecido" end
    local keep = mode == "keep"
    if keep and #S.pocket >= CONFIG.POCKET_MAX then
        toast(T("Bolso cheio", "Pocket is full"), "warn")
        return false, T("Bolso cheio", "Pocket is full")
    end
    local eco = rawget(_G, "MafiaEconomy")
    if not (type(eco) == "table" and type(eco.TrySpend) == "function") then
        log("compra recusada: MafiaEconomy ausente (nada de graça)")
        return false, T("Caixa fechado", "Till closed")
    end
    local pawn = getPlayer()
    if not pawn then return false, "sem jogador" end
    if not keep and notHungry(pawn, it) then
        return false, T("Você está satisfeito", "You are not hungry")
    end
    local ok, spent, why = pcall(eco.TrySpend, it.price)
    if not (ok and spent) then
        log("compra recusada: " .. tostring(ok and why or spent))
        return false, T("Dinheiro insuficiente", "Not enough money")
    end
    local name = TXT.item(itemId)
    if keep then
        POCKET.add(itemId)
        toast(string.format(T("%s no bolso  -%s", "%s pocketed  -%s"), name, fmtMoney(it.price)), "money")
        log(string.format("guardou %s (%s) por %d; bolso %d/%d", itemId, tostring(vendorId), it.price,
            #S.pocket, CONFIG.POCKET_MAX))
        return true, name
    end
    if it.kind == "food" then
        local healed = eat(itemId)
        toast(string.format("%s  -%s", name, fmtMoney(it.price)), (healed or 0) > 0 and "success" or "money")
    else
        drink(itemId)
        toast(string.format("%s  -%s", name, fmtMoney(it.price)), "money")
    end
    log(string.format("comprou %s em %s por %d", itemId, tostring(vendorId), it.price))
    return true, name
end

---------------------------------------------------------------------------
-- Pontos de venda, prompt e tela
---------------------------------------------------------------------------
local PROMPT_OWNER = "food"

local function nearestVendor(ploc)
    local best, bestD = nil, math.huge
    for _, v in ipairs(S.vendors or {}) do
        local d = dist2D(ploc, v.loc)
        local noZ = v.loc.Z == nil
        local r = (noZ and CONFIG.INTERACT_RADIUS_NOZ_M or CONFIG.INTERACT_RADIUS_M) * 100
        if d <= r and d < bestD and (noZ or math.abs(ploc.Z - v.loc.Z) <= CONFIG.INTERACT_MAX_DZ_M * 100) then
            best, bestD = v, d
        end
    end
    return best
end

-- Banca à frente do jogador. Os vendedores do mercado usam animações genéricas (mãos na cintura,
-- braços cruzados), então a classe WISO não acha a maioria. As bancas em si são instâncias de
-- mesh do ator empacotado BPP_Market_*_Props_C (lido ao vivo em 2026-11-29: trace na altura da
-- cintura acerta SM_TableSquare_01_Cloth_01_a de BPP_Market_Day_Props_C). Poucos traces curtos,
-- com resultado em cache por LOOK_CACHE_S; nada de struct lido além do componente atingido.
local LOOK = { at = nil, v = nil }

local function hitOwnerClass(hit)
    local comp = nil
    pcall(function() comp = hit.Component:Get() end)
    if not valid(comp) then pcall(function() comp = hit.Component end) end
    if not valid(comp) then return nil end
    local own = nil
    pcall(function() own = comp:GetOwner() end)
    if not valid(own) then return nil end
    local n = nil
    pcall(function() n = own:GetClass():GetFName():ToString() end)
    return n
end

local function lookStall(pawn, ploc)
    local t = now()
    if LOOK.at and t - LOOK.at < CONFIG.LOOK_CACHE_S then return LOOK.v end
    LOOK.at, LOOK.v = t, nil
    local lib = nil
    pcall(function() lib = UEHelpers.GetKismetSystemLibrary() end)
    if not valid(lib) then return nil end
    local f = nil
    pcall(function() f = pawn:GetActorForwardVector() end)
    if not (f and type(f.X) == "number") then return nil end
    local reach = CONFIG.LOOK_REACH_M * 100
    for _, h in ipairs(CONFIG.LOOK_HEIGHTS) do
        local from = { X = ploc.X, Y = ploc.Y, Z = ploc.Z + h }
        local to = { X = ploc.X + f.X * reach, Y = ploc.Y + f.Y * reach, Z = ploc.Z + h }
        local hit = {}
        local ok, blocked = pcall(function()
            return lib:LineTraceSingle(pawn, from, to, 0, false, { pawn }, 0, hit, true,
                { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
        end)
        if ok and blocked == true then
            local cls = hitOwnerClass(hit)
            if cls and cls:lower():find("market", 1, true) then
                -- Id estável por banca (grade de 4 m), para o prompt não piscar entre traces.
                local gx, gy = math.floor((ploc.X + f.X * 150) / 400), math.floor((ploc.Y + f.Y * 150) / 400)
                LOOK.v = { id = string.format("look_%d_%d", gx, gy), kind = "stall", auto = true,
                    loc = { X = ploc.X, Y = ploc.Y, Z = ploc.Z }, name = T("Barraca", "Stall"), look = true }
                return LOOK.v
            end
            return nil -- acertou outra coisa primeiro (parede, NPC): não é banca
        end
    end
    return nil
end

local function theftWantsE(pawn)
    local ct = rawget(_G, "CARTHEFT")
    if type(ct) == "table" and type(ct.findNearestVehicle) == "function" then
        local ok, veh = pcall(ct.findNearestVehicle, pawn, true)
        if ok and veh ~= nil and valid(veh) then return true end
    end
    return false
end

local function othersClaimE()
    for _, name in ipairs({ "MafiaEvents", "MafiaJobs" }) do
        local api = rawget(_G, name)
        if type(api) == "table" and type(api.ClaimsInteract) == "function" then
            local ok, c = pcall(api.ClaimsInteract)
            if ok and c then return true end
        end
    end
    local mcc = rawget(_G, "MCC_API")
    if type(mcc) == "table" and type(mcc.isLooting) == "function" then
        local ok, l = pcall(mcc.isLooting)
        if ok and l then return true end
    end
    return false
end

--- Ponto onde o E é nosso agora (ou nil, motivo). Só leitura.
local function eligibleVendor(pawn, skipTheft)
    if not isActive(pawn) then return nil, "inativo" end
    if menuOpen() then return nil, "menu" end
    if uiModalOpen() then return nil, "tela aberta" end
    if attachedToAnything(pawn) then return nil, "no veículo" end
    if inputBlocked() then return nil, "entrada bloqueada" end
    local ok, ploc = pcall(function() return pawn:K2_GetActorLocation() end)
    if not (ok and ploc) then return nil, "posição" end
    local v = nearestVendor(ploc)
    if not v and CONFIG.LOOK_STALLS then v = lookStall(pawn, ploc) end
    if not v then return nil, "longe" end
    local hp = readHealth(pawn)
    if hp and hp <= 0 then return nil, "morto" end
    if cinematicPlaying(pawn) then return nil, "cinemática" end
    if othersClaimE() then return nil, "E de outro mod" end
    if not skipTheft and theftWantsE(pawn) then return nil, "carro perto" end
    return v
end

local function hidePrompt()
    if S.promptVendor then
        local ui = mafiaUI()
        if ui and type(ui.Prompt) == "function" then pcall(ui.Prompt, nil, nil, PROMPT_OWNER) end
    end
    S.promptVendor, S.promptAt = nil, nil
end

local function showPrompt(v)
    local ui = mafiaUI()
    if not (ui and type(ui.Prompt) == "function") then return end
    local t = now()
    if S.promptVendor ~= v.id or not S.promptAt or t - S.promptAt >= 2 then
        pcall(ui.Prompt, T("Balcão", "Counter"), "E", PROMPT_OWNER)
        S.promptAt = t
    end
    S.promptVendor = v.id
end

local function menuItems(v)
    local items = {}
    for _, id in ipairs(CONFIG.MENUS[v.kind] or {}) do
        local it = ITEMS[id]
        if it then
            items[#items + 1] = {
                id = id, title = TXT.item(id), subtitle = effectText(id), price = fmtMoney(it.price),
                detail = { brand = vendorName(v), rows = {
                    { label = T("Preço", "Price"), value = fmtMoney(it.price) },
                    { label = T("Efeito", "Effect"), value = effectText(id) },
                    { label = T("Estado", "State"), value = TXT.level(S.level) },
                } },
            }
        end
    end
    return items
end

local function balanceText()
    local m = money()
    return m and fmtMoney(m) or nil
end

local function openVendor(v)
    local ui = mafiaUI()
    if not (ui and type(ui.CarSelector) == "table" and type(ui.CarSelector.Open) == "function") then
        return false, "MafiaUI ausente"
    end
    if not rawget(_G, "MafiaEconomy") then
        toast(T("Caixa fechado", "Till closed"), "warn")
        log("balcão não abriu: MafiaEconomy ausente")
        return false, "sem economia"
    end
    -- Duas abas com a mesma lista (A/D): consumir agora ou guardar no bolso. F compra na aba atual.
    local function tabs()
        return {
            { id = "now", label = T("Consumir agora", "Consume now"), listTitle = T("Cardápio", "Menu"), items = menuItems(v) },
            { id = "keep", label = pocketLabel(), listTitle = T("Cardápio", "Menu"), items = menuItems(v) },
        }
    end
    local spec = {
        title = vendorName(v),
        balance = balanceText(),
        background = "veil",
        tabs = tabs(),
        actions = {
            { id = "primary", key = "F", label = T("Comprar", "Buy") },
            { id = "exit", key = "Esc", label = T("Sair", "Exit") },
        },
        message = "",
        onAction = function(id, item, _, tabId)
            if id ~= "primary" or type(item) ~= "table" then return end
            try("compra", function()
                local ok, msg = buy(v.id, item.id, tabId == "keep" and "keep" or "now")
                pcall(ui.CarSelector.Update, { balance = balanceText(), tabs = tabs(),
                    message = ok and "" or tostring(msg), messageColor = ok and nil or "red" })
            end)
        end,
        onClose = function() S.selectorVendor = nil end,
    }
    hidePrompt()
    local ok, opened, why = pcall(ui.CarSelector.Open, spec)
    if not (ok and opened) then
        log("balcão não abriu: " .. tostring(ok and why or opened))
        return false, tostring(ok and why or opened)
    end
    S.selectorVendor = v.id
    log("balcão aberto: " .. v.id)
    return true
end

local function onKeyE()
    local pawn = getPlayer()
    if not pawn then return end
    local v = eligibleVendor(pawn, false)
    if not v then return end
    -- O saque do MCC pode estar tratando o mesmo E agora: confere de novo um pouco depois.
    local id = v.id
    ExecuteInGameThreadWithDelay(CONFIG.E_DEFER_MS, function()
        try("E", function()
            local p = getPlayer()
            if not p then return end
            local v2 = eligibleVendor(p, true)
            if v2 and v2.id == id then openVendor(v2) end
        end)
    end)
end

---------------------------------------------------------------------------
-- Tela do bolso (tecla I): aba Usar (F come/bebe) e aba Descartar (F joga fora)
---------------------------------------------------------------------------
local function pocketItems()
    local items = {}
    for i, id in ipairs(S.pocket) do
        local it = ITEMS[id]
        if it then
            items[#items + 1] = { id = id, slot = i, title = TXT.item(id), subtitle = effectText(id),
                detail = { brand = T("Bolso", "Pocket"), rows = {
                    { label = T("Efeito", "Effect"), value = effectText(id) },
                    { label = T("Estado", "State"), value = TXT.level(S.level) },
                } } }
        end
    end
    return items
end

local function vehicleSpeed(veh)
    local ok, v = pcall(function() return veh:GetVelocity() end)
    if not (ok and type(v) == "table" and type(v.X) == "number") then return math.huge end
    return math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)
end

--- Por que o bolso não abre agora (nil = pode). Só leitura.
local function pocketBlocked(pawn)
    if not S.enabled then return "desligado" end
    if menuOpen() then return "menu" end
    if uiModalOpen() then return "tela aberta" end
    if inputBlocked() then return "entrada bloqueada" end
    if cinematicPlaying(pawn) then return "cinemática" end
    local hp = readHealth(pawn)
    if hp and hp <= 0 then return "morto" end
    local veh = playerVehicle(pawn)
    if veh then
        if vehicleSpeed(veh) > CONFIG.POCKET_VEHICLE_MAX_SPEED then return "carro andando" end
    elseif attachedToAnything(pawn) then
        return "montado/entrando"
    end
    return nil
end

local function openPocket()
    local ui = mafiaUI()
    if not (ui and type(ui.CarSelector) == "table" and type(ui.CarSelector.Open) == "function") then
        return false, "MafiaUI ausente"
    end
    if #S.pocket == 0 then
        toast(T("Bolso vazio", "Pocket is empty"), "info")
        return false, "vazio"
    end
    local function tabs()
        local items = pocketItems()
        return {
            { id = "use", label = T("Usar", "Use"), listTitle = string.format(T("Bolso %d/%d", "Pocket %d/%d"), #S.pocket, CONFIG.POCKET_MAX),
              emptyText = T("Bolso vazio", "Pocket is empty"), items = items },
            { id = "drop", label = T("Descartar", "Drop"), listTitle = string.format(T("Bolso %d/%d", "Pocket %d/%d"), #S.pocket, CONFIG.POCKET_MAX),
              emptyText = T("Bolso vazio", "Pocket is empty"), items = items },
        }
    end
    local spec = {
        title = T("Bolso", "Pocket"),
        background = "veil",
        tabs = tabs(),
        actions = {
            { id = "primary", key = "F", label = T("Confirmar", "Confirm") },
            { id = "exit", key = "Esc", label = T("Sair", "Exit") },
        },
        message = "",
        onAction = function(id, item, _, tabId)
            if id ~= "primary" or type(item) ~= "table" then return end
            try("bolso", function()
                local ok, msg
                if tabId == "drop" then
                    local gone = POCKET.remove(item.slot)
                    ok, msg = gone ~= nil, gone and "" or "slot vazio"
                    if gone then log("descartou do bolso: " .. gone) end
                else
                    ok, msg = POCKET.use(item.slot)
                end
                if #S.pocket == 0 then pcall(ui.CarSelector.Close, "bolso vazio"); return end
                pcall(ui.CarSelector.Update, { tabs = tabs(), selected = 1,
                    message = ok and "" or tostring(msg), messageColor = ok and nil or "red" })
            end)
        end,
        onClose = function() S.pocketOpen = nil end,
    }
    hidePrompt()
    local ok, opened, why = pcall(ui.CarSelector.Open, spec)
    if not (ok and opened) then
        log("bolso não abriu: " .. tostring(ok and why or opened))
        return false, tostring(ok and why or opened)
    end
    S.pocketOpen = true
    return true
end

local function onKeyI()
    local ui = mafiaUI()
    -- I de novo com o bolso aberto fecha
    if S.pocketOpen and ui and type(ui.CarSelector) == "table" then
        local okO, open = pcall(ui.CarSelector.IsOpen)
        if okO and open then pcall(ui.CarSelector.Close, "tecla I"); return end
        S.pocketOpen = nil
    end
    local pawn = getPlayer()
    if not pawn then return end
    local why = pocketBlocked(pawn)
    if why then
        if why == "carro andando" then toast(T("Pare o carro primeiro", "Stop the car first"), "info") end
        return
    end
    openPocket()
end

---------------------------------------------------------------------------
-- Descoberta de barracas (pontos WISO de mercado perto do jogador)
---------------------------------------------------------------------------
local DISC = {}

local function unwrap(e)
    if type(e) == "userdata" and e.get then
        local ok, v = pcall(function() return e:get() end)
        return ok and v or nil
    end
    return e
end

local function classNameOf(a)
    local ok, n = pcall(function() return a:GetClass():GetFName():ToString() end)
    return ok and n or nil
end

local function capsuleHalfOf(pawn)
    local h = 90
    pcall(function()
        local c = pawn.CapsuleComponent
        if valid(c) then h = c:GetScaledCapsuleHalfHeight() end
    end)
    return (type(h) == "number" and h > 20) and h or 90
end

--- O ponto é alcançável a pé? O jogador está a pé (descoberta só andando), o ponto está na
--- altura dos pés dele e há chão logo abaixo do ponto (trace de cima para baixo).
function DISC.reachable(pawn, ploc, loc)
    if attachedToAnything(pawn) then return false, "jogador em veículo" end
    local feet = ploc.Z - capsuleHalfOf(pawn)
    if math.abs(loc.Z - feet) > CONFIG.DISCOVER_MAX_DZ_M * 100 then
        return false, string.format("altura %.0f m diferente dos pés", (loc.Z - feet) / 100)
    end
    local lib = nil
    pcall(function() lib = UEHelpers.GetKismetSystemLibrary() end)
    if not valid(lib) then return false, "sem trace" end
    local g = CONFIG.DISCOVER_GROUND_M * 100
    local hit = {}
    local ok, blocked = pcall(function()
        return lib:LineTraceSingle(pawn, { X = loc.X, Y = loc.Y, Z = loc.Z + 100 },
            { X = loc.X, Y = loc.Y, Z = loc.Z - g }, 0, false, { pawn }, 0, hit, true,
            { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
    end)
    if not ok then return false, "trace falhou" end
    if blocked ~= true then return false, "sem chão abaixo do ponto" end
    return true
end

--- Uma varredura: devolve a lista de pontos achados {cls, loc} (já filtrados por raio).
function DISC.scan(pawn, ploc)
    local cls = native(CONFIG.WI_BASE_CLASS)
    local gs, w = UEHelpers.GetGameplayStatics(), getWorld()
    if not (cls and valid(gs) and w) then return {} end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(w, cls, arr) end) then return {} end
    local found, reads = {}, 0
    local r = CONFIG.DISCOVER_RANGE_M * 100
    for _, e in ipairs(arr) do
        if reads >= CONFIG.DISCOVER_MAX_READS then break end
        local a = unwrap(e)
        if valid(a) then
            local n = classNameOf(a)
            if L.isStallClass(n) then
                reads = reads + 1
                local okL, l = pcall(function() return a:K2_GetActorLocation() end)
                if okL and type(l) == "table" and type(l.X) == "number" then
                    local loc = { X = math.floor(l.X + 0.5), Y = math.floor(l.Y + 0.5), Z = math.floor(l.Z + 0.5) }
                    if dist2D(loc, ploc) <= r then
                        local ok2, why = DISC.reachable(pawn, ploc, loc)
                        if ok2 then
                            found[#found + 1] = { cls = n, loc = loc }
                        else
                            S.discRejected = (S.discRejected or 0) + 1
                            local key = string.format("%d_%d", math.floor(loc.X / 100), math.floor(loc.Y / 100))
                            S.discRejectedLog = S.discRejectedLog or {}
                            if not S.discRejectedLog[key] then
                                S.discRejectedLog[key] = true
                                log(string.format("barraca recusada (%s) em %d,%d,%d: %s", n, loc.X, loc.Y, loc.Z, why))
                            end
                        end
                    end
                end
            end
        end
    end
    S.lastScan = { at = os.time(), actors = #arr, matches = reads, found = found }
    return found
end

--- Mescla os achados nos pontos e grava os novos em auto_N. Devolve quantos entraram.
function DISC.merge(found)
    local added = 0
    local merge = CONFIG.DISCOVER_MERGE_M * 100
    for _, f in ipairs(found) do
        if not L.nearAny(S.vendors, f.loc, merge) then
            if S.autoNext > CONFIG.AUTO_MAX then
                if not S.autoFullWarned then S.autoFullWarned = true; log("barracas: teto auto_max atingido") end
                break
            end
            local id = string.format("stall_%d_%d", math.floor(f.loc.X / 100), math.floor(f.loc.Y / 100))
            local v = { id = id, kind = "stall", auto = true, loc = f.loc }
            S.vendors[#S.vendors + 1] = v
            local raw = string.format("%s|stall|%d,%d,%d|", id, f.loc.X, f.loc.Y, f.loc.Z)
            local bus = rawget(_G, "MFR")
            if type(bus) == "table" and type(bus.setSetting) == "function" then
                pcall(bus.setSetting, CONFIG.MODULE_ID, "auto_" .. S.autoNext, raw)
            end
            S.autoNext = S.autoNext + 1
            added = added + 1
            log(string.format("barraca nova: %s (%s)", raw, f.cls))
        end
    end
    return added
end

function DISC.run()
    local pawn = getPlayer()
    if not pawn then return 0, {} end
    local ok, ploc = pcall(function() return pawn:K2_GetActorLocation() end)
    if not (ok and ploc) then return 0, {} end
    if attachedToAnything(pawn) then return 0, {} end -- de carro não descobre (auto_3)
    local found = DISC.scan(pawn, ploc)
    return DISC.merge(found), found
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function tick()
    local w = getWorld()
    local waddr = w and addrOf(w) or nil
    if waddr ~= S.worldAddr then
        -- troca de mundo: as referências antigas morreram com o mundo; não toca nelas
        local had = S.worldAddr ~= nil
        S.worldAddr = waddr
        S.fx = {}
        S.promptVendor, S.promptAt = nil, nil
        if had and (S.alcohol > 0 or S.level > 0) then
            S.alcohol = 0
            setLevel(0)
            log("troca de mundo: sóbrio")
        end
    end
    local pawn = getPlayer()
    if not (w and pawn) then return end
    if isPaused() then S.lastT = nil; return end

    local t = now()
    local dt = S.lastT and (t - S.lastT) or 0
    S.lastT = t
    if dt > 5 then dt = 0 end -- carregamento/travada: não conta

    -- morte: sóbrio e sem efeitos
    local hp = readHealth(pawn)
    if hp and hp <= 0 then
        if S.alcohol > 0 or S.level > 0 then
            S.alcohol = 0
            setLevel(0)
        end
        clearEffects()
        hidePrompt()
        return
    end

    if S.alcohol > 0 and dt > 0 then
        local boosted = S.foodBoostUntil and t < S.foodBoostUntil
        local a = L.decay(S.alcohol, dt, boosted)
        S.alcohol = a
        local lv = L.levelFor(a)
        if lv ~= S.level then setLevel(lv) end
    end
    applyEffects(pawn)

    -- barracas: varredura leve a cada DISCOVER_S (nunca por tick)
    if S.enabled and CONFIG.DISCOVER and (not S.discoverAt or t - S.discoverAt >= CONFIG.DISCOVER_S) then
        S.discoverAt = t
        try("descoberta", DISC.run)
    end

    -- prompt
    local v = eligibleVendor(pawn, true)
    if v then
        if S.promptVendor ~= v.id or not S.theftAt or t - S.theftAt >= CONFIG.THEFT_CHECK_S then
            S.theftAt = t
            S.theftBusy = theftWantsE(pawn)
        end
        if S.theftBusy then hidePrompt() else showPrompt(v) end
    elseif S.promptVendor then
        hidePrompt()
    end
end

---------------------------------------------------------------------------
-- Recarga, tecla, loop, menu, API
---------------------------------------------------------------------------
do -- recarga por dofile: limpa os efeitos do código anterior e recomeça no nível atual
    try("recarga", clearEffects, "recarga")
    S.fx = {}
    hidePrompt()
    S.lastT = nil
end

_G.MAFIAFOOD_DISPATCH = {
    e = function() try("tecla E", onKeyE) end,
    i = function() try("tecla I", onKeyI) end,
}

if not rawget(_G, "MAFIAFOOD_TEST_MODE") then
    -- E é ação de jogo compartilhada (roubo/saque/desmanche), não liga/desliga.
    if not rawget(_G, "MAFIAFOOD_keysRegistered") then
        _G.MAFIAFOOD_keysRegistered = true
        RegisterKeyBind(Key.E, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIAFOOD_DISPATCH")
                if type(d) == "table" and type(d.e) == "function" then d.e() end
            end)
        end)
    end
    -- I = bolso (ação de jogo; sem uso nativo no IMC_OnFoot/IMC_Default/IMC_Vehicle/IMC_Default_UI).
    -- Flag própria: entra também numa recarga por dofile de um estado que já tinha o E.
    if not rawget(_G, "MAFIAFOOD_keyIRegistered") then
        _G.MAFIAFOOD_keyIRegistered = true
        RegisterKeyBind(Key.I, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIAFOOD_DISPATCH")
                if type(d) == "table" and type(d.i) == "function" then d.i() end
            end)
        end)
    end
    if rawget(_G, "MAFIAFOOD_loop") then pcall(CancelDelayedAction, _G.MAFIAFOOD_loop) end
    local gen = {}
    _G.MAFIAFOOD_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.TICK_MS, function()
        if _G.MAFIAFOOD_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        try("tick", tick)
        return false
    end)
    _G.MAFIAFOOD_loop = handle
end

local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        clearEffects("desligado")
        hidePrompt()
        local ui = mafiaUI()
        if S.selectorVendor and ui and type(ui.CarSelector) == "table" then pcall(ui.CarSelector.Close, "food desligado") end
    end
    log(S.enabled and "ligado" or "desligado")
end

do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function" then
        bus.registerModule({
            id = CONFIG.MODULE_ID,
            name = T("Comida e bebida", "Food and drink"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                { id = "drunk_effects", name = T("Efeitos da bebida", "Drinking effects"), kind = "bool",
                  get = function() return CONFIG.DRUNK_EFFECTS == true end,
                  set = function(v) CONFIG.DRUNK_EFFECTS = v == true; if not CONFIG.DRUNK_EFFECTS then FX.dropMod("drunk"); S.fx.swayT = nil end end },
                { id = "drunk_driving", name = T("Direção bêbada", "Drunk driving"), kind = "bool",
                  get = function() return CONFIG.DRUNK_DRIVING == true end,
                  set = function(v) CONFIG.DRUNK_DRIVING = v == true; if not CONFIG.DRUNK_DRIVING then FX.setDrunkDriving(nil) end end },
                { id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                  get = function() return CONFIG.ACTIVE_IN_MISSIONS == true end,
                  set = function(v) CONFIG.ACTIVE_IN_MISSIONS = v == true end },
            },
        })
    end
end

---------------------------------------------------------------------------
-- Viagem rápida até um ponto (pedida pelo MafiaMapMarkers ao confirmar no mapa nativo).
-- O jogo nativo bloqueia a viagem com a tag Character.FastTravelDisabled (lida do
-- UH13CharacterGlobalSettings.BlockFastTravelTag, a mesma de TagToDisableFastTravel do
-- BP_PauseMenuPresenter, conferida ao vivo em 2026-11-29). Aqui também: procurado pelo
-- MafiaPolice, cinemática, missão/trabalho ativo e veículo (o carro não vai junto).
---------------------------------------------------------------------------
local FT = {}

local function blockFastTravelTag()
    if S.ftBlockTag ~= nil then return S.ftBlockTag end
    local name = false
    pcall(function()
        local gs = StaticFindObject("/Script/H13CapsuleChar.Default__H13CharacterGlobalSettings")
        if valid(gs) then name = gs.BlockFastTravelTag.TagName:ToString() end
    end)
    if type(name) ~= "string" or name == "" or name == "None" then name = "Character.FastTravelDisabled" end
    S.ftBlockTag = name
    return name
end

local function pawnHasTag(pawn, tagName)
    local found = false
    pcall(function()
        local t = {}
        pawn:GetOwnedGameplayTags(t)
        for _, x in ipairs(t.GameplayTags or {}) do
            local n = nil
            pcall(function() n = x:get().TagName:ToString() end)
            if n == nil then pcall(function() n = x.TagName:ToString() end) end
            if n == tagName then found = true; break end
        end
    end)
    return found
end

local function policeWanted()
    local pol = rawget(_G, "MafiaPolice")
    if type(pol) ~= "table" or type(pol.Status) ~= "function" then return false end
    local ok, st = pcall(pol.Status)
    return ok and type(st) == "table" and (tonumber(st.level) or 0) > 0
end

--- Ponto de viagem do id do mapa ("food_<id>") ou nil.
function FT.vendorFor(shopId)
    if type(shopId) ~= "string" then return nil end
    local v = vendorById((shopId:gsub("^food_", "")))
    if not (v and v.loc and v.loc.Z) then return nil end -- sem Z não há chão de referência
    if not CONFIG.FAST_TRAVEL_KINDS[v.kind] then return nil end
    return v
end

--- Pode viajar agora? Devolve true ou false, motivo (texto para o jogador).
--- `inMenu`: a checagem roda com o mapa aberto (a entrada do jogador pode estar parada pelo menu).
function FT.check(shopId, inMenu)
    if not S.enabled then return false, T("Comida desligada no menu F12", "Food is off in the F12 menu") end
    if not FT.vendorFor(shopId) then return false, T("Sem viagem rápida para este ponto", "No fast travel to this place") end
    local pawn = getPlayer()
    if not pawn then return false, T("Jogador indisponível", "Player unavailable") end
    if policeWanted() then return false, T("Indisponível enquanto a polícia procura você", "Unavailable while the police are after you") end
    if pawnHasTag(pawn, blockFastTravelTag()) then return false, T("Viagem rápida indisponível agora", "Fast travel is unavailable right now") end
    if playerVehicle(pawn) or attachedToAnything(pawn) then return false, T("Saia do veículo para viajar", "Leave the vehicle to fast travel") end
    if cinematicPlaying(pawn) then return false, T("Indisponível durante a cena", "Unavailable during a cutscene") end
    if not inFreeRide(pawn) then return false, T("Indisponível durante uma missão", "Unavailable during a mission") end
    if not inMenu and inputBlocked() then return false, T("Viagem rápida indisponível agora", "Fast travel is unavailable right now") end
    return true
end

local function traceHit(lib, ctx, from, to, ignore)
    local hit = {}
    local ok, blocked = pcall(function()
        return lib:LineTraceSingle(ctx, from, to, 0, false, ignore, 0, hit, true,
            { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
    end)
    if not ok then return nil, "trace falhou" end
    if blocked ~= true then return false end
    local l = nil
    pcall(function() l = hit.Location or hit.ImpactPoint end)
    if type(l) == "table" and type(l.X) == "number" then return { X = l.X, Y = l.Y, Z = l.Z } end
    if type(l) == "userdata" then
        local p = nil
        pcall(function() p = { X = l.X, Y = l.Y, Z = l.Z } end)
        if p and type(p.Z) == "number" then return p end
    end
    return true -- bateu, sem ponto legível
end

local function capsuleHalf(pawn)
    local h = 90
    pcall(function()
        local c = pawn.CapsuleComponent
        if valid(c) then h = c:GetScaledCapsuleHalfHeight() end
    end)
    return (type(h) == "number" and h > 20) and h or 90
end

--- Escolhe o ponto de chegada: a FT_DIST_CM do ponto, com linha livre a partir do ponto
--- e chão até FT_MAX_DZ_CM. A primeira direção é a que vem do jogador (chega "pela frente"
--- de quem vinha andando); sem chão carregado em nenhuma, usa o Z do ponto + meia cápsula.
function FT.destination(v, pawn)
    local loc, half = v.loc, capsuleHalf(pawn)
    local yaw0 = 0
    pcall(function()
        local p = pawn:K2_GetActorLocation()
        yaw0 = math.deg(math.atan(p.Y - loc.Y, p.X - loc.X))
    end)
    local cands = L.travelCandidates(loc, CONFIG.FT_DIST_CM, 8, yaw0)
    local lib = nil
    pcall(function() lib = UEHelpers.GetKismetSystemLibrary() end)
    if valid(lib) then
        for _, c in ipairs(cands) do
            local r = math.rad(c.dirYaw)
            -- começa a 0,8 m do centro para não nascer dentro da própria mesa
            local from = { X = loc.X + math.cos(r) * 80, Y = loc.Y + math.sin(r) * 80, Z = loc.Z + 100 }
            local blocked = traceHit(lib, pawn, from, { X = c.X, Y = c.Y, Z = loc.Z + 100 }, { pawn })
            if blocked == false then
                local g = traceHit(lib, pawn, { X = c.X, Y = c.Y, Z = loc.Z + 200 },
                    { X = c.X, Y = c.Y, Z = loc.Z - 500 }, { pawn })
                if type(g) == "table" and math.abs(g.Z - loc.Z) <= CONFIG.FT_MAX_DZ_CM then
                    return { X = c.X, Y = c.Y, Z = g.Z + half + 5 }, c.faceYaw, "chão"
                end
            end
        end
    end
    local c = cands[1]
    return { X = c.X, Y = c.Y, Z = loc.Z + half + 20 }, c.faceYaw, "sem chão (Z do ponto)"
end

local function fade(from, to, seconds, hold)
    local cm = cameraManager()
    if not cm then return false end
    return pcall(function()
        cm:StartCameraFade(from, to, seconds, { R = 0, G = 0, B = 0, A = 1 }, false, hold == true)
    end)
end

local function placePawn(pawn, pos, yaw)
    local rot = { Pitch = 0, Yaw = yaw or 0, Roll = 0 }
    local ok, r = pcall(function() return pawn:K2_TeleportTo(pos, rot) end)
    if not (ok and r ~= false) then
        ok, r = pcall(function() return pawn:K2_SetActorLocation(pos, false, {}, true) end)
    end
    local pc = getPC()
    if pc then pcall(function() pc:SetControlRotation(rot) end) end
    return ok and r ~= false
end

--- Viaja até o ponto: fade nativo, teleporte a pé, fade de volta e conferência de queda.
--- Só roda com o jogo despausado (o MafiaMapMarkers fecha o mapa antes).
function FT.go(shopId)
    local ok, why = FT.check(shopId, false)
    if not ok then toast(why, "warn"); log("viagem rápida recusada (" .. tostring(shopId) .. "): " .. tostring(why)); return false, why end
    if isPaused() then return false, "jogo pausado" end
    if S.ftBusy and now() - S.ftBusy < 5 then return false, "viagem em andamento" end
    S.ftBusy = now()
    local v = FT.vendorFor(shopId)
    local gen = rawget(_G, "MAFIAFOOD_FT_GEN") or 0
    local function alive() return gen == (rawget(_G, "MAFIAFOOD_FT_GEN") or 0) end
    fade(0, 1, CONFIG.FT_FADE_S, true)
    ExecuteInGameThreadWithDelay(math.floor(CONFIG.FT_FADE_S * 1000) + 50, function()
        if not alive() then return end
        local pawn = getPlayer()
        if not pawn then fade(1, 0, CONFIG.FT_FADE_S, false); S.ftBusy = nil; return end
        local pos, yaw, how = FT.destination(v, pawn)
        local placed = placePawn(pawn, pos, yaw)
        S.ftLast = { id = shopId, pos = pos, how = how, placed = placed, at = now() }
        log(string.format("viagem rápida até %s: (%.0f, %.0f, %.0f) %s%s", tostring(shopId),
            pos.X, pos.Y, pos.Z, how, placed and "" or " [TELEPORTE RECUSADO]"))
        local function finish(note)
            fade(1, 0, CONFIG.FT_FADE_S, false)
            S.ftBusy = nil
            if note then log("viagem rápida: " .. note) end
            if placed then toast(vendorName(v), "info") end
        end
        if not placed then finish(); return end
        -- Com a tela preta, espera a célula do destino carregar: refaz o trace de chão a cada
        -- FT_POLL_MS e assenta o jogador quando o chão aparecer; se ele cair antes disso,
        -- volta para o ponto provisório. Depois de FT_POLL_TRIES, abre a tela de qualquer jeito.
        local tries = 0
        local function poll()
            if not alive() then return end
            tries = tries + 1
            local p = getPlayer()
            if not p then finish("sem jogador"); return end
            local z = nil
            pcall(function() z = p:K2_GetActorLocation().Z end)
            if how ~= "chão" then
                local np, nyaw, nhow = FT.destination(v, p)
                if nhow == "chão" then
                    pos, yaw, how = np, nyaw, nhow
                    placePawn(p, pos, yaw)
                    S.ftLast.pos, S.ftLast.how = pos, how
                    log(string.format("viagem rápida: chão carregado, assentado em Z %.0f", pos.Z))
                elseif type(z) == "number" and z < pos.Z - CONFIG.FT_FALL_DZ_CM then
                    placePawn(p, pos, yaw)
                end
            end
            if (how == "chão" and tries >= 2) or tries >= CONFIG.FT_POLL_TRIES then
                finish(how == "chão" and nil or "chão não carregou a tempo; Z do ponto mantido")
                return
            end
            ExecuteInGameThreadWithDelay(CONFIG.FT_POLL_MS, poll)
        end
        ExecuteInGameThreadWithDelay(CONFIG.FT_POLL_MS, poll)
    end)
    return true
end
_G.MAFIAFOOD_FT_GEN = (rawget(_G, "MAFIAFOOD_FT_GEN") or 0) + 1

_G.MafiaFood = {
    State = S, Config = CONFIG, Items = ITEMS, ItemOrder = ITEM_ORDER, Logic = L,
    -- Viagem rápida (MafiaMapMarkers): FastTravelCheck(id, inMenu) -> ok, motivo;
    -- FastTravel(id) -> ok, motivo; FastTravelDestination(id) -> pos, yaw, como (só leitura).
    FastTravelCheck = function(shopId, inMenu)
        local ok, a, b = pcall(FT.check, shopId, inMenu)
        if not ok then log("ERRO em FastTravelCheck: " .. tostring(a)); return false, "erro" end
        return a, b
    end,
    FastTravel = function(shopId)
        local ok, a, b = pcall(FT.go, shopId)
        if not ok then S.ftBusy = nil; log("ERRO em FastTravel: " .. tostring(a)); return false, "erro" end
        return a, b
    end,
    FastTravelDestination = function(shopId)
        local v, pawn = FT.vendorFor(shopId), getPlayer()
        if not (v and pawn) then return nil, "sem ponto/jogador" end
        return FT.destination(v, pawn)
    end,
    Vendors = function() return S.vendors end,
    -- Para o MafiaMapMarkers: mesma forma de MafiaBodyshop.Shops() (id/name/desc/loc/rot).
    -- Pontos com nomarker (o jogo já tem ícone nativo) ficam de fora.
    Shops = function()
        local out = {}
        for _, v in ipairs(S.vendors or {}) do
            if not v.nomarker then
                out[#out + 1] = { id = "food_" .. v.id, foodKind = v.kind, name = vendorName(v),
                    fastTravel = S.enabled and CONFIG.FAST_TRAVEL_KINDS[v.kind] == true and v.loc.Z ~= nil,
                    desc = TXT.kindDesc(v.kind), loc = { X = v.loc.X, Y = v.loc.Y, Z = v.loc.Z or 0 },
                    rot = { Pitch = 0, Yaw = 0, Roll = 0 } }
            end
        end
        return out
    end,
    Status = function()
        local pawn = getPlayer()
        local hp, max = nil, nil
        if pawn then hp, max = readHealth(pawn) end
        local d = S.fx.drunk
        return {
            enabled = S.enabled, alcohol = S.alcohol, level = S.level, levelName = TXT.level(S.level),
            hp = hp, maxHp = max, drunkModifier = type(d) == "table" and valid(d.obj),
            healFlash = S.fx.heal ~= nil, drunkVehicle = S.fx.veh ~= nil, sway = S.fx.swayT ~= nil,
            prompt = S.promptVendor, selector = S.selectorVendor, vendors = #(S.vendors or {}),
            money = money(),
        }
    end,
    Eat = function(id) return try("Eat", eat, id) end,
    Drink = function(id) return try("Drink", drink, id) end,
    Buy = function(vendorId, itemId, mode) return try("Buy", buy, vendorId, itemId, mode) end,
    -- Bolso: lista de ids (cópia), guardar (sem cobrar; debug/integração), usar um slot.
    Inventory = function()
        local out = {}
        for i, id in ipairs(S.pocket) do out[i] = id end
        return out, CONFIG.POCKET_MAX
    end,
    AddItem = function(id)
        local ok, why = POCKET.add(id)
        if not ok and why == "cheio" then toast(T("Bolso cheio", "Pocket is full"), "warn") end
        return ok, why
    end,
    UseItem = function(slot) return try("UseItem", POCKET.use, slot) end,
    DropItem = function(slot) return POCKET.remove(slot) end,
    OpenPocket = function() return try("OpenPocket", openPocket) end,
    Discover = function() return try("Discover", DISC.run) end,
    LastScan = function() return S.lastScan end,
    Open = function(vendorId)
        local v = vendorById(vendorId)
        if not v then return false, "ponto desconhecido" end
        return try("Open", openVendor, v)
    end,
    SetAlcohol = function(n) return try("SetAlcohol", setAlcohol, n) end,
    ClearEffects = function() return try("ClearEffects", clearEffects, "API") end,
    ClaimsInteract = function() return S.enabled and S.promptVendor ~= nil end,
    Tick = function() try("tick", tick) end,
}

log(string.format("carregado (%s; %d pontos; menu F12)", S.enabled and "ligado" or "desligado", #S.vendors))
