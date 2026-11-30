-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaGarage/Scripts/main.lua. Não editar.
-- MafiaGarage: garagens do jogador (guardar e retirar carros) com uma SEGUNDA tecla nas garagens
-- do mapa. Roda como módulo "garage" do MafiaFreeRide (mesmo estado Lua). Revivido em 2026-11-28
-- com outro propósito (notes/garage.md): o módulo de 2026-11-26 (carros persistentes na rua,
-- limite, "carro dirigido vira seu") foi removido por ser redundante; deste ficam o guardar, o
-- retirar, a gravação e a segurança de recarga.
--
-- Comportamento:
--   * Dirigindo perto de uma garagem + tecla: o carro é guardado (sai da rua e entra na lista).
--     O jogador desce pela saída nativa (CONFIG.AUTO_EXIT) e o carro some quando fica vazio.
--   * A pé + tecla: lista dos carros guardados; escolher um o retira (nasce na rua da garagem).
--   * Garagem do Enzo: a ação SECUNDÁRIA nativa do BP_Garage_C (o jogo mostra a tecla dele,
--     IA_Interact_Secondary) faz o mesmo a pé; o E nativo continua abrindo a tela de garagem do
--     jogo. Nas outras garagens (sem interação nativa) o aviso do mod mostra CONFIG.KEY (G).
--   * Um carro guardado leva TUDO: visual completo (pelo MafiaBodyshop: pintura, cores, livery,
--     aro, pneu, peças escondidas, kit, acessórios, desempenho, motor, placa, capota, sujeira,
--     ferrugem) e o estado (motor, lataria, combustível).
--   * A aba CARROS SALVOS do bodyshop (agora "GARAGEM") lê e age sobre estes registros: uma
--     fonte só. Os registros antigos do bodyshop_saved.json são importados uma vez.
--
-- API _G.MafiaGarage:
--   Store(vehicle, opts?) -> id | nil, err      guarda (some do mundo). opts.anywhere = sem garagem
--   Register(vehicle) -> record | nil, err      registra/atualiza um carro na rua (fica "out")
--   Retrieve(id, opts?) -> ticket | nil, err    opts = { location={X,Y,Z,Yaw}, garage=g|id,
--                                                anywhere=bool, callback=fn(vehicle|nil, err) }
--       Assíncrono (spawner do jogo, ~1-2 s; não completa com o jogo pausado). ticket =
--       { done, vehicle, err, id }. Revalide ticket.vehicle com IsValid antes de usar.
--   Delete(id) -> true | nil, err               apaga o registro (o carro na rua, se houver, fica)
--   List() -> { record... } (cópias)  Get(id)  RecordIdOf(vehicle)  DisplayName(record)
--   ErrText(err) -> texto do erro no idioma do jogo     IsEnabled()  SetEnabled(bool)
--   OwnsKey(name) -> bool   a tecla é da garagem agora (o bodyshop não abre a oficina móvel)
--   NearestGarage(pos?)  OpenPanel(garageId?)  Key()  Tick()  Save()  Shops() (mapa)
--   MarkHere(id?)    calibração ao vivo: imprime posição/yaw do jogador e do carro prontos
--                    para colar em CONFIG.GARAGES (só imprime; nada é gravado)
--   Native()         estado da ação secundária da garagem do Enzo (diagnóstico)
--   _test            lógica pura para mods/lua/MafiaGarage/tests/garage_logic.lua
-- Eventos no _G.MFR: vehicle_stored {id, record, garage}, vehicle_retrieved {vehicle, record},
--   vehicle_lost {id, record, reason="deleted"}, vehicle_state_applied {vehicle, record}.
-- Tags de ator: "MafiaGarageVehicle" e "MafiaGarageId_<id>" (tráfego/polícia/dano não removem).
--
-- Regras de crash (AGENT_BRIEF): nenhum FindAllOf; o único FindFirstOf ("BP_Garage_C") roda
-- no máximo a cada 2 s, só a menos de 150 m da garagem do Enzo e só enquanto o ator não está
-- em cache (achado, para). StaticFindObject só de /Script (cache permanente); assets /Game por
-- LoadAsset com caminho completo, uma vez, fixados num ObjectLibrary no RootSet; veículos nunca
-- guardados entre ticks (endereço + nome, revalidados no GetAllActorsOfClass); nenhum struct
-- complexo montado à mão (o FH13VehicleSavedState nativo NÃO é usado); FName() nos parâmetros
-- FName; o gancho nativo só compara endereços.

local UEHelpers = rawget(_G, "UEHelpers")
if type(UEHelpers) ~= "table" then
    local ok, mod = pcall(require, "UEHelpers")
    if ok and type(mod) == "table" then UEHelpers = mod end
end

-- Idioma dos textos para o jogador: segue o idioma do jogo (pt* = português, outro = inglês).
-- No bundle usa _G.MFR.text, que grava o par para trocar os textos já montados quando o jogo
-- aplica o idioma dele (isso acontece depois do carregamento dos mods). Sozinho, relê o idioma
-- do motor a cada 10 s. Logs ficam em português.
local T
do
    local cached, checkedAt = nil, -math.huge
    local function engineLang()
        if type(StaticFindObject) ~= "function" then return nil end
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
    MODULE_ID = "garage",
    NAME = T("Garagem (guardar e retirar carros)", "Garage (store and retrieve cars)"),
    START_ENABLED = true,
    TICK_MS = 500,
    MISSIONS = false,              -- desligado em missões/jobs por padrão (F12)

    -- Tecla das garagens sem interação nativa (e do carro, ao guardar dirigindo). Nome de
    -- Key.<NOME> do UE4SS; config.ini [garage] key = G. Registrada uma vez por estado Lua:
    -- trocar exige reiniciar o jogo. G é também a "oficina móvel" do MafiaBodyshop: com o aviso
    -- da garagem na tela a tecla é da garagem (MafiaBodyshop pergunta OwnsKey("G")).
    KEY = "G",
    -- Ação secundária nativa na garagem do Enzo (BP_Garage_C). Desligada no F12 = aviso do mod.
    NATIVE_SECONDARY = true,
    NATIVE_TEXT = T("Guardar / retirar carro", "Store / retrieve car"),
    NATIVE_SCAN_RADIUS = 15000,    -- cm: só procura o ator a menos de 150 m (ele some a ~200 m)
    NATIVE_SCAN_SEC = 2,
    NATIVE_ANCHOR_MAX = 5000,      -- cm: o BP_Garage_C achado precisa estar perto do anchor

    -- Tela da garagem (MafiaUI.CarSelector, réplica da garagem nativa). false = painel antigo do F12.
    SELECTOR = true,
    -- Prévia: o carro guardado focado nasce no ponto de saída da garagem e a câmera do seletor
    -- aponta para ele. O palco nativo (BP_Garage_C.StagePos, 25 m abaixo do chão) não tem piso
    -- fora da tela nativa (visto ao vivo em 28/11): não serve.
    PREVIEW = true,
    PREVIEW_DEBOUNCE_MS = 350,     -- foco parado por isso antes de criar o carro
    PREVIEW_TAG = "MafiaGaragePreview",
    -- Garagem do Enzo: toque no E = nossa tela; segurar = tela nativa (só ela).
    TAP_MAX_SEC = 0.45,
    TAP_FALLBACK_MS = 2000,        -- sem evento de soltar a tecla: decide por aqui

    CAPACITY = 40,                 -- registros na garagem (guardados + na rua)
    CAPACITY_VALUES = { 12, 20, 40, 80 },
    AUTO_EXIT = true,              -- ao guardar dirigindo, a saída nativa tira o jogador do carro
    STORE_MAX_SPEED_CMS = 200,     -- carro precisa estar quase parado para guardar
    PENDING_STORE_SEC = 20,        -- tempo para o jogador descer (e os passageiros) e o carro sumir
    EXIT_HINT_SEC = 4,             -- sem descer em 4 s: avisa para sair do carro

    -- Garagens (dados). Cada uma:
    --   id, name, enabled, verified (ponto conferido ao vivo; só verificadas vão para o mapa),
    --   pos = onde o jogador fica (a pé) e o centro onde o carro é aceito,
    --   spawn = { X, Y, Z, Yaw } rua onde o carro retirado nasce (nil = usa o ponto onde o último
    --           carro foi guardado nesta garagem, gravado em spots; sem nenhum, a retirada recusa),
    --   promptRadius / storeRadius (cm), native = "BP_Garage_C" (ação secundária nativa),
    --   anchor = posição do ator nativo (conferência do FindFirstOf).
    GARAGES = {
        {
            id = "enzo", name = T("Garagem do Enzo", "Enzo's Garage"),
            enabled = true, verified = true, marker = true,
            native = "BP_Garage_C",
            anchor = { X = 269, Y = -55570, Z = 15432 },
            -- Ponto da interação nativa (Interaction do BP_Garage_C, alcance 200 cm), 2026-11-28.
            pos = { X = 263, Y = -55558, Z = 15573 },
            -- Escolhido pelo usuário ao vivo (2026-11-28 20:2x): onde o personagem estava, em frente
            -- à garagem; Z = pés do jogador (cápsula 15527 - ~90) + folga; yaw = direção dele.
            spawn = { X = -166, Y = -56002, Z = 15460, Yaw = -62 },
            promptRadius = 1000, storeRadius = 2500,
        },
        {
            -- Villa Torrisi: medido ao vivo (2026-11-28) com o jogador em frente à garagem. O usuário
            -- quer o carro saindo onde ele estava: pos = spawn (Z = pés + folga; yaw = direção dele).
            -- Nunca teleporte até lá antes de carregar (cai do chão).
            id = "torrisi", name = T("Garagem da Villa Torrisi", "Villa Torrisi Garage"),
            enabled = true, verified = true,
            pos = { X = 38101, Y = 41031, Z = 3161 },
            spawn = { X = 38101, Y = 41031, Z = 3100, Yaw = 82 },
            promptRadius = 1800, storeRadius = 3000,
        },
        {
            -- Posto do Pasquale: o mesmo ponto do desmanche fence_pasquali (notes/economy.md:90).
            -- NÃO VERIFICADO como garagem (pátio do FenceGalante, yaw -48).
            id = "pasquali_gas", name = T("Garagem do posto do Pasquale", "Pasquale's Gas Station Garage"),
            enabled = true, verified = false,
            pos = { X = -102381, Y = 81582, Z = 3604 },
            spawn = nil,
            promptRadius = 1200, storeRadius = 2500,
        },
        {
            -- Loja do Pasquale (ícone The_Fence no mapa): medido ao vivo (2026-11-29) com o jogador em
            -- frente à garagem; pos = spawn, como pedido pelo usuário (Z = pés + folga).
            id = "pasquali_store", name = T("Garagem da loja do Pasquale", "Pasquale's Store Garage"),
            enabled = true, verified = true,
            pos = { X = 1692, Y = -104148, Z = 12610 },
            spawn = { X = 1692, Y = -104148, Z = 12550, Yaw = -5 },
            promptRadius = 1200, storeRadius = 2500,
        },
        {
            -- Porto Almaro: pedido do usuário e medido ao vivo (2026-11-29) com o jogador em frente
            -- à garagem; pos = spawn (Z = pés + folga). Com o jogador no ponto, o carro sai ao lado.
            id = "porto_almaro", name = T("Garagem de Porto Almaro", "Porto Almaro Garage"),
            enabled = true, verified = true,
            pos = { X = -26681, Y = 129892, Z = 2001 },
            spawn = { X = -26681, Y = 129892, Z = 1940, Yaw = 143 },
            promptRadius = 1200, storeRadius = 2500,
        },
        {
            -- L'Antica Riva: pedido do usuário e medido ao vivo (2026-11-29), mesmo critério.
            id = "antica_riva", name = T("Garagem de L'Antica Riva", "L'Antica Riva Garage"),
            enabled = true, verified = true,
            pos = { X = 150612, Y = 108676, Z = 9986 },
            spawn = { X = 150612, Y = 108676, Z = 9925, Yaw = 80 },
            promptRadius = 1200, storeRadius = 2500,
        },
        {
            -- Fontanella: pedido do usuário e medido ao vivo (2026-11-29), mesmo critério.
            id = "fontanella", name = T("Garagem de Fontanella", "Fontanella Garage"),
            enabled = true, verified = true,
            pos = { X = -78852, Y = -144817, Z = 18695 },
            spawn = { X = -78852, Y = -144817, Z = 18635, Yaw = 149 },
            promptRadius = 1200, storeRadius = 2500,
        },
        {
            -- Collezolfo: pedido do usuário e medido ao vivo (2026-11-29), mesmo critério.
            id = "collezolfo", name = T("Garagem de Collezolfo", "Collezolfo Garage"),
            enabled = true, verified = true,
            pos = { X = -186504, Y = -40708, Z = 12675 },
            spawn = { X = -186504, Y = -40708, Z = 12615, Yaw = 24 },
            promptRadius = 1200, storeRadius = 2500,
        },
        {
            -- San Celeste (a ~330 m da garagem do Enzo): pedido do usuário e medido ao vivo
            -- (2026-11-29), mesmo critério.
            id = "san_celeste", name = T("Garagem de San Celeste", "San Celeste Garage"),
            enabled = true, verified = true,
            pos = { X = -20140, Y = -29556, Z = 17534 },
            spawn = { X = -20140, Y = -29556, Z = 17475, Yaw = -180 },
            promptRadius = 1200, storeRadius = 2500,
        },
    },
    SPAWN_ACCEPT_RADIUS = 1500,    -- cm: o carro também é aceito perto do ponto de saída (rua)
    PANEL_CLOSE_RADIUS = 3000,     -- cm: o painel fecha se o jogador se afastar
    SPAWN_CLEARANCE = 400,         -- cm: outro veículo mais perto que isso ocupa o ponto
    SPAWN_OFFSETS = { 0, 700, -700, 1400, -1400 }, -- ao longo da rua, se o ponto estiver ocupado
    SPAWN_TIMEOUT_SEC = 20,        -- tempo de jogo (não conta pausa)

    SAVE_MIN_INTERVAL_SEC = 2,
    SAVE_FILE = "garage_cars.json",
    SCHEMA = 2,

    MISSION_TAG_SUBSTRINGS = { "mission", "quest", "objective", "story", "cine", "scripted", "job",
        "activity", "chase", "plot", "checkpoint", "nocarjack", "invulner", "nodamage" },

    TAG = "MafiaGarageVehicle",
    ID_TAG_PREFIX = "MafiaGarageId_",
    SPAWNER_TAG = "MafiaGarageSpawner",
    RELEASED_TAG = "MafiaGarageReleased",
    DEBUG = false,
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, nil)
    end
end

local LOGTAG = "[MafiaGarage] "
_G.MAFIAGARAGE_logbuf = rawget(_G, "MAFIAGARAGE_logbuf") or {}
local function log(msg)
    msg = tostring(msg)
    print(LOGTAG .. msg .. "\n")
    local buf = _G.MAFIAGARAGE_logbuf
    buf[#buf + 1] = os.date("%H:%M:%S ") .. msg
    if #buf > 200 then table.remove(buf, 1) end
end
local function dbg(msg) if CONFIG.DEBUG then log(msg) end end

local TEST_MODE = rawget(_G, "MAFIAGARAGE_TEST_MODE") == true

---------------------------------------------------------------------------
-- Utilidades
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

local function addrOf(o)
    if not valid(o) then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function fname(o)
    local ok, s = pcall(function() return o:GetFName():ToString() end)
    return ok and s or nil
end

local function num(v, d)
    if type(v) == "number" and v == v then return v end
    return d
end

local function bus()
    local b = rawget(_G, "MFR")
    if type(b) == "table" then return b end
    return nil
end

local function emit(event, data)
    local b = bus()
    if b and type(b.emit) == "function" then pcall(b.emit, event, data) end
end

local function copy(t)
    if type(t) ~= "table" then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = copy(v) end
    return o
end

local function ui()
    local m = rawget(_G, "MafiaUI")
    if type(m) == "table" then return m end
    return nil
end

local function toast(text, kind)
    local m = ui()
    if m and type(m.Toast) == "function" then pcall(m.Toast, text, 3, kind or "info") end
end

-- /Script: StaticFindObject uma vez, cache permanente (vivem o processo inteiro).
_G.MAFIAGARAGE_static = rawget(_G, "MAFIAGARAGE_static") or {}
local STATIC = _G.MAFIAGARAGE_static
local function static(path)
    local c = STATIC[path]
    if c == false then return nil end
    if c ~= nil and valid(c) then return c end
    local ok, o = pcall(StaticFindObject, path)
    if ok and valid(o) then STATIC[path] = o; return o end
    STATIC[path] = false
    log("não encontrado: " .. path)
    return nil
end

local P = {
    vehicleClass = "/Script/H13Vehicles.H13Vehicle",
    spawnerClass = "/Script/Nero.NeroActorSpawner",
    subsystemLib = "/Script/Engine.Default__SubsystemBlueprintLibrary",
    missionSubsystem = "/Script/H13MissionSystem.H13MissionSubsystem",
    dismountCdo = "/Script/Nero.Default__NeroVehicleDismountAsyncAction",
    hook = "/Script/H13InteractionSystem.H13InteractableComponent:OnInteractionInputStarted",
    hookEnd = "/Script/H13InteractionSystem.H13InteractableComponent:OnInteractionInputEnded",
}

---------------------------------------------------------------------------
-- Assets /Game: LoadAsset uma vez + fixação no RootSet (padrão do MafiaTraffic)
---------------------------------------------------------------------------
local RF_ROOTSET, RF_UNREACHABLE = 0x40000000, 0x10000000
local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_UNREACHABLE) end)
    return (not ok) or r == true
end
local function usable(o) return valid(o) and not condemned(o) end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAGARAGE_PIN")
    if usable(lib) then return lib end
    local libCls = static("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local pk = valid(eng) and eng:GetOuter() or nil
        if valid(pk) and pk:GetFullName() == "Package /Engine/Transient" then pkg = pk end
    end)
    if not (libCls and valid(pkg)) then return nil end
    local ok, created = pcall(StaticConstructObject, libCls, pkg,
        FName(string.format("MafiaGarage_Pin_%d", os.time())), 0, RF_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIAGARAGE_PIN = created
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

_G.MAFIAGARAGE_assets = rawget(_G, "MAFIAGARAGE_assets") or {}
local ASSETS = _G.MAFIAGARAGE_assets
local FAIL_AT = {}
local function resolve(path)
    if type(path) ~= "string" or path == "" then return nil end
    local o = ASSETS[path]
    if o ~= nil then
        if usable(o) then return o end
        ASSETS[path] = nil
    end
    if FAIL_AT[path] and os.time() - FAIL_AT[path] < 20 then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    if not ok or not usable(loaded) then FAIL_AT[path] = os.time(); return nil end
    if path:sub(1, 8) ~= "/Script/" and not pinObject(loaded) then FAIL_AT[path] = os.time(); return nil end
    FAIL_AT[path] = nil
    ASSETS[path] = loaded
    return loaded
end

---------------------------------------------------------------------------
-- Modelos: classe do veículo -> spawner do jogo e nome amigável
---------------------------------------------------------------------------
local SPAWNERS = { -- /Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_<x> (lista conferida)
    "Beneventi24Hp", "BoltModel1", "CelesteMark2", "CelesteMark2_b", "CelesteMark2_broken",
    "DeliziaType65", "DeliziaType65_Story", "Dufort30", "Dufort30_Intermezzo", "DufortCamionette",
    "DufortCamionette_HighBed", "DufortCamionette_Police", "DufortCamionette_Spadaro",
    "EckhartSolitaire", "TrautenbergRennwagen", "TrautenbergRennwagen_race",
    "WineCart_v1", "WineCart_v2", "WineCart_wide",
}
local SPAWNER_ALIAS = { -- classe (sem BP_ e _C, minúsculo) -> spawner, quando o nome difere
    dufortcamionette_v2_police = "DufortCamionette_Police",
    winecart_v3_wide = "WineCart_wide",
}
local FRIENDLY = {
    beneventi24hp = "Beneventi 24 HP", boltmodel1 = "Bolt Model 1", celestemark2 = "Celeste Mark 2",
    deliziatype65 = "Delizia Type 65", dufort30 = "Dufort 30", dufortcamionette = "Dufort Camionette",
    eckhartsolitaire = "Eckhart Solitaire", trautenbergrennwagen = "Trautenberg Rennwagen",
    garzatumulto = "Garza Tumulto", shubertsixtaxi = "Shubert Six (táxi)", winecart = "Carroça",
    offroad = "Offroad",
}
local FRIENDLY_EN = { shubertsixtaxi = "Shubert Six (taxi)", winecart = "Wine Cart" }

-- "/Game/Nero/Vehicles/BoltModel1/BP_BoltModel1.BP_BoltModel1_C" ou "BoltModel1" -> "BoltModel1"
local function modelKey(classPath)
    local short = tostring(classPath):match("([^%.]+)$") or tostring(classPath)
    return (short:gsub("^BP_", ""):gsub("_C$", ""))
end

local function spawnerPathFor(classPath)
    if type(classPath) ~= "string" or classPath == "" then return nil end
    local key = modelKey(classPath):lower()
    local name = SPAWNER_ALIAS[key]
    if not name then
        for _, s in ipairs(SPAWNERS) do if s:lower() == key then name = s; break end end
    end
    if not name then return nil end
    return string.format("/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_%s.BP_Spawner_Vehicle_%s_C", name, name)
end

local function friendlyName(classPath, translated)
    local key = modelKey(classPath)
    local base = key:match("^([^_]+)") or key
    local f = FRIENDLY[base:lower()]
    if f then
        if translated then f = T(f, FRIENDLY_EN[base:lower()] or f) end
        local suffix = key:sub(#base + 1):gsub("_", " ")
        return f .. suffix
    end
    return (key:gsub("_", " "):gsub("(%l)(%u)", "%1 %2"))
end

--- Nome do carro no idioma atual do jogo: o nome dado no bodyshop antigo, se houver; senão o
--- modelo e o número do registro ("Dufort 30 #3").
---@param rec table|nil registro da garagem
---@return string
local function displayName(rec)
    if type(rec) ~= "table" then return T("carro", "car") end
    if type(rec.label) == "string" and rec.label ~= "" then return rec.label end
    local base = friendlyName(rec.modelClass ~= "" and rec.modelClass or rec.model or "?", true)
    local n = type(rec.id) == "string" and rec.id:match("(%d+)$") or nil
    return n and (base .. " #" .. n) or base
end

---------------------------------------------------------------------------
-- JSON (só o necessário: tabelas, arrays, strings, números, booleanos)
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
            elseif c == "\n" then return "\\n" elseif c == "\r" then return "\\r" elseif c == "\t" then return "\\t" end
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
        local val
        local function str()
            pos = pos + 1
            local out = {}
            while true do
                local c = s:sub(pos, pos)
                if c == "" then err("string sem fim") end
                if c == '"' then pos = pos + 1; break end
                if c == "\\" then
                    local e = s:sub(pos + 1, pos + 1)
                    local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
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
        function val()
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
-- Lógica pura (sem UObject): normalização, importação, escolha de garagem, regras de guardar.
-- Testada por mods/lua/MafiaGarage/tests/garage_logic.lua (via MafiaGarage._test).
---------------------------------------------------------------------------
local L = {}

local function clamp01(x, d)
    x = tonumber(x)
    if x == nil or x ~= x then return d end
    return math.max(0, math.min(1, x))
end

local function stringList(t)
    if type(t) ~= "table" then return nil end
    local out, seen = {}, {}
    for _, s in ipairs(t) do
        if type(s) == "string" and s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end
    end
    table.sort(out)
    return out
end

local function str(x) if type(x) == "string" and x ~= "" then return x end return nil end

--- Placa { l1..l4 inteiros, color {R,G,B,A} } ou nil. Aceita também o formato do jogo.
function L.normalizePlate(p)
    if type(p) ~= "table" then return nil end
    local l1 = tonumber(p.l1 or p.LetterId1)
    if not l1 then return nil end
    local c = type(p.color) == "table" and p.color or (type(p.LettersColor) == "table" and p.LettersColor) or {}
    return {
        l1 = math.floor(l1), l2 = math.floor(tonumber(p.l2 or p.LetterId2) or l1),
        l3 = math.floor(tonumber(p.l3 or p.LetterId3) or l1), l4 = math.floor(tonumber(p.l4 or p.LetterId4) or l1),
        color = { R = num(tonumber(c.R), 1), G = num(tonumber(c.G), 1), B = num(tonumber(c.B), 1), A = num(tonumber(c.A), 1) },
    }
end

--- Visual: os campos do registro do bodyshop (o bodyshop valida o resto ao aplicar). Campo
--- ausente = aquele aspecto não é tocado no carro de destino.
function L.normalizeLook(l)
    if type(l) ~= "table" then return {} end
    local out = {
        exterior = str(l.exterior), interior = str(l.interior), livery = str(l.livery),
        plate = L.normalizePlate(l.plate),
        roof = (type(l.roof) == "boolean") and l.roof or nil,
        dirt = clamp01(l.dirt, nil), mud = clamp01(l.mud, nil), rust = clamp01(l.rust, nil),
        burn = clamp01(l.burn, nil), wetness = clamp01(l.wetness, nil),
        rim = str(l.rim), tire = str(l.tire), kit = str(l.kit),
        hiddenParts = stringList(l.hiddenParts), accessories = stringList(l.accessories),
    }
    local st = tonumber(l.engineStage)
    if st then out.engineStage = math.max(0, math.floor(st)) end
    if type(l.perf) == "table" then
        local perf = {}
        for k, v in pairs(l.perf) do
            local n = tonumber(v)
            if type(k) == "string" and n and n >= 1 then perf[k] = math.floor(n) end
        end
        out.perf = perf
    end
    return out
end

--- Estado: motor (ratio), lataria (0..1) e combustível (0..1). nil = cheio/intacto.
function L.normalizeCondition(c)
    if type(c) ~= "table" then return nil end
    local out = { engine = clamp01(c.engine, nil), body = clamp01(c.body, nil), fuel = clamp01(c.fuel, nil) }
    if out.engine == nil and out.body == nil and out.fuel == nil then return nil end
    return out
end

--- Registro da garagem (schema 2) ou nil se não for um carro utilizável.
function L.normalizeRecord(r)
    if type(r) ~= "table" then return nil end
    local id = str(r.id)
    local modelClass, model = str(r.modelClass) or "", str(r.model)
    if not model and modelClass ~= "" then model = modelKey(modelClass) end
    if not (id and model) then return nil end
    local spawner = str(r.spawner) or spawnerPathFor(modelClass ~= "" and modelClass or model) or ""
    return {
        id = id, model = model, modelClass = modelClass, spawner = spawner,
        label = str(r.label),
        look = L.normalizeLook(r.look),
        condition = L.normalizeCondition(r.condition),
        status = (r.status == "out") and "out" or "stored",
        garage = str(r.garage),
        origin = str(r.origin) or "garage",
        legacyId = tonumber(r.legacyId),
        savedAt = str(r.savedAt) or "",
        storedAt = tonumber(r.storedAt),
    }
end

--- Registro do bodyshop_saved.json (schema 1 do bodyshop) -> registro da garagem (guardado).
function L.fromBodyshopRecord(b, id)
    if type(b) ~= "table" or not str(b.model) then return nil end
    local look = {}
    for _, k in ipairs({ "exterior", "interior", "livery", "plate", "engineStage", "roof", "dirt", "mud",
        "rust", "burn", "wetness", "rim", "tire", "kit", "hiddenParts", "accessories", "perf" }) do
        look[k] = b[k]
    end
    return L.normalizeRecord({
        id = id, label = str(b.name), model = b.model, modelClass = b.modelClass,
        -- o spawner do registro antigo é montado pelo nome do modelo (pode não existir): recalcula
        spawner = spawnerPathFor(str(b.modelClass) or b.model) or "",
        look = look, status = "stored", origin = "bodyshop", legacyId = b.id,
        savedAt = b.savedAt,
    })
end

--- Importação ÚNICA dos registros do bodyshop. db.migrated.bodyshop marca que já rodou (nunca
--- repete, mesmo que o arquivo antigo mude). Não toca no arquivo do bodyshop.
---@return integer importados
function L.migrateLegacy(d, legacy, newIdFn)
    if type(d) ~= "table" or type(legacy) ~= "table" then return 0 end
    d.migrated = type(d.migrated) == "table" and d.migrated or {}
    if d.migrated.bodyshop then return 0 end
    local have = {}
    for _, r in ipairs(d.cars) do if r.origin == "bodyshop" and r.legacyId then have[r.legacyId] = true end end
    local n = 0
    for _, b in ipairs(legacy) do
        local lid = type(b) == "table" and tonumber(b.id) or nil
        if lid and not have[lid] then
            local rec = L.fromBodyshopRecord(b, newIdFn())
            if rec then d.cars[#d.cars + 1] = rec; have[lid] = true; n = n + 1 end
        end
    end
    d.migrated.bodyshop = { at = os.date("%Y-%m-%d %H:%M:%S"), count = n }
    return n
end

local function dist(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end
L.dist = dist

--- Garagem ligada e com ponto mais perto de pos. maxDist (cm) opcional.
---@return table|nil garagem, number distância
function L.nearestGarage(pos, garages, maxDist)
    if type(pos) ~= "table" or type(pos.X) ~= "number" then return nil, math.huge end
    local best, bd = nil, math.huge
    for _, g in ipairs(garages or {}) do
        if g.enabled ~= false and type(g.pos) == "table" and type(g.pos.X) == "number" then
            local d = dist(pos, g.pos)
            if d < bd then best, bd = g, d end
        end
    end
    if maxDist and bd > maxDist then return nil, bd end
    return best, bd
end

--- O carro (posição) está numa garagem: perto de pos ou do ponto de saída (rua).
function L.carAtGarage(carPos, g, acceptSpawnRadius)
    if type(carPos) ~= "table" or type(g) ~= "table" or type(g.pos) ~= "table" then return false end
    if dist(carPos, g.pos) <= (g.storeRadius or 2500) then return true end
    local sp = g.spawn
    return type(sp) == "table" and type(sp.X) == "number" and dist(carPos, sp) <= (acceptSpawnRadius or 1500)
end

--- Regras para guardar. info = { enabled, atGarage, wreck, missionTag, speed, maxSpeed,
--- existing, count, capacity, final, playerInside, occupants }. final = no instante de sumir
--- com o carro (o jogador já desceu). Devolve ok, motivo (português; ErrText traduz).
function L.storeCheck(info)
    if type(info) ~= "table" then return false, "veículo inválido" end
    if not info.enabled then return false, "garagem desligada" end
    if not info.atGarage then return false, "o carro não está na garagem" end
    if info.wreck then return false, "carcaça não pode ser guardada" end
    if info.missionTag then return false, "carro de missão não pode ser guardado" end
    if (info.speed or 0) > (info.maxSpeed or 200) then return false, "pare o carro primeiro" end
    if not info.existing and (info.count or 0) >= (info.capacity or 0) then
        return false, string.format("garagem cheia (%d)", info.capacity or 0)
    end
    if info.final then
        if info.playerInside then return false, "saia do carro primeiro" end
        if (info.occupants or 0) > 0 then return false, "há alguém no carro" end
    end
    return true
end

--- Pontos candidatos ao longo da rua (yaw em graus) a partir do ponto de saída.
function L.spawnCandidates(base, offsets)
    local out = {}
    if type(base) ~= "table" or type(base.X) ~= "number" then return out end
    local yaw = math.rad(num(base.Yaw, 0))
    local rx, ry = math.cos(yaw), math.sin(yaw)
    for _, off in ipairs(offsets or { 0 }) do
        out[#out + 1] = { X = base.X + rx * off, Y = base.Y + ry * off, Z = base.Z, Yaw = num(base.Yaw, 0) }
    end
    return out
end

--- Toque (não segurar): soltou a tecla até maxSec depois de apertar.
function L.isTap(pressAt, releaseAt, maxSec)
    if type(pressAt) ~= "number" or type(releaseAt) ~= "number" then return false end
    local d = releaseAt - pressAt
    return d >= 0 and d <= (maxSec or 0.45)
end

--- Placa como texto: "1234" quando são dígitos, senão "a-b-c-d"; nil sem placa.
function L.plateText(p)
    p = L.normalizePlate(p)
    if not p then return nil end
    local l = { p.l1, p.l2, p.l3, p.l4 }
    local digits = true
    for _, v in ipairs(l) do if v < 0 or v > 9 then digits = false end end
    if digits then return string.format("%d%d%d%d", l[1], l[2], l[3], l[4]) end
    return string.format("%d-%d-%d-%d", l[1], l[2], l[3], l[4])
end

--- Ficha do carro para a coluna direita do seletor (só dados do registro, nada inventado):
--- marca, linhas rótulo/valor e barras de estado (motor, lataria, tanque; 1 = cheio/intacto).
---@param rec table registro (ou { model, modelClass, look, condition, status })
---@param state string|nil "stored" | "street" | "lost"
function L.recordDetail(rec, state)
    if type(rec) ~= "table" then return { rows = {}, bars = {} } end
    local look, c = type(rec.look) == "table" and rec.look or {}, type(rec.condition) == "table" and rec.condition or {}
    local model = friendlyName((rec.modelClass and rec.modelClass ~= "") and rec.modelClass or rec.model or "?", true)
    local stage = tonumber(look.engineStage) or 0
    local paint = look.livery
    if paint == nil or paint == "Default" then paint = look.exterior end
    if paint == nil or paint == "Default" then paint = T("De série", "Stock") end
    local states = { stored = T("Guardado", "Stored"), street = T("Na rua", "On the street"), lost = T("Perdido", "Lost") }
    local function pctOf(x) return string.format("%d%%", math.floor((x or 1) * 100 + 0.5)) end
    local rows = {
        { label = T("Modelo", "Model"), value = model },
        { label = T("Motor", "Engine"), value = stage > 0 and string.format(T("Estágio %d", "Stage %d"), stage) or T("De série", "Stock") },
        { label = T("Placa", "Plate"), value = L.plateText(look.plate) or "-" },
        { label = T("Pintura", "Paint"), value = tostring(paint):gsub("_", " ") },
    }
    if state and states[state] then rows[#rows + 1] = { label = T("Situação", "Status"), value = states[state] } end
    return {
        brand = (model:match("^(%S+)") or model),
        rows = rows,
        bars = {
            { label = T("Saúde do motor", "Engine health") .. "  " .. pctOf(c.engine), value = c.engine or 1 },
            { label = T("Lataria", "Body") .. "  " .. pctOf(c.body), value = c.body or 1 },
            { label = T("Tanque", "Fuel") .. "  " .. pctOf(c.fuel), value = c.fuel or 1 },
        },
    }
end

--- Maior número usado nos ids "g<n>" (para não repetir id depois de importar/editar à mão).
function L.maxIdNumber(cars)
    local m = 0
    for _, r in ipairs(cars or {}) do
        local n = type(r.id) == "string" and tonumber(r.id:match("^g(%d+)$")) or nil
        if n and n > m then m = n end
    end
    return m
end

---------------------------------------------------------------------------
-- Estado (herdado por dofile; nunca guarda UObject entre ticks, exceto o cache do ator nativo
-- do Enzo, revalidado por endereço + nome antes de cada uso)
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIAGARAGE_S")
if type(S) ~= "table" or S.version ~= 2 then
    S = {
        version = 2,
        db = nil,           -- { schema, nextId, cars = {record...}, spots = {[garage]=pos}, migrated }
        tickets = {},       -- spawns em andamento
        lastVeh = nil,      -- { addr, name } último carro do jogador
        pending = nil,      -- guardar em andamento (jogador descendo)
        prompt = nil,       -- { garage, mode = "store"|"list" } aviso na tela
        promptShown = false, promptAt = 0,
        native = nil,       -- { actor, comp, sec, addr, name, compAddr, applied }
        nativeScanAt = 0,
        panel = nil,
        dirty = false, lastSave = 0,
        worldAddr = nil, swept = false,
    }
    _G.MAFIAGARAGE_S = S
end

local function setting(key, default)
    local b = bus()
    if b and type(b.getSetting) == "function" then
        local ok, v = pcall(b.getSetting, CONFIG.MODULE_ID, key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end
S.enabled = setting("enabled", CONFIG.START_ENABLED)
CONFIG.CAPACITY = setting("capacity", CONFIG.CAPACITY)
CONFIG.AUTO_EXIT = setting("auto_exit", CONFIG.AUTO_EXIT)
CONFIG.NATIVE_SECONDARY = setting("native_secondary", CONFIG.NATIVE_SECONDARY)
CONFIG.MISSIONS = setting("missions", CONFIG.MISSIONS)
CONFIG.KEY = tostring(setting("key", CONFIG.KEY)):upper()

local function garageById(id)
    if type(id) == "table" then return id end
    for _, g in ipairs(CONFIG.GARAGES) do if g.id == id then return g end end
    return nil
end

local function garagesAvailable()
    local list = {}
    for _, g in ipairs(CONFIG.GARAGES) do
        if g.enabled ~= false and type(g.pos) == "table" then list[#list + 1] = g end
    end
    return list
end

---------------------------------------------------------------------------
-- Persistência: MafiaFreeRide/economy/garage_cars.json (nunca os saves do jogo)
---------------------------------------------------------------------------
local function saveDir()
    local b = bus()
    local cfg = b and b.configPath
    if type(cfg) == "string" then
        local d = cfg:gsub("[^/\\]+$", "")
        return d .. "economy/"
    end
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return (src:match("^(.*[/\\])") or "./") .. "../economy/"
end

-- economy/ pode não existir numa instalação nova (Lua não cria pasta sem os.execute, que abre
-- janela de console): sem ela, grava ao lado do config.ini.
local savePathCache = nil
local function savePath()
    local override = rawget(_G, "MAFIAGARAGE_SAVE_PATH")
    if type(override) == "string" then return override end
    if savePathCache then return savePathCache end
    local dir = saveDir()
    local probe = dir .. ".write_test"
    local f = io.open(probe, "wb")
    if f then
        f:close(); os.remove(probe)
        savePathCache = dir .. CONFIG.SAVE_FILE
    else
        savePathCache = dir:gsub("economy/$", "") .. CONFIG.SAVE_FILE
        log("pasta " .. dir .. " indisponível; usando " .. savePathCache)
    end
    return savePathCache
end

local function readFile(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
end

local function emptyDb() return { schema = CONFIG.SCHEMA, nextId = 1, cars = {}, spots = {}, migrated = {} } end

--- Banco lido do texto (JSON) e normalizado; nil + erro se não for um banco válido.
function L.parseDb(text)
    local ok, d = pcall(JSON.decode, text)
    if not ok then return nil, d end
    if not (type(d) == "table" and type(d.cars) == "table" and type(d.nextId) == "number") then
        return nil, "formato inesperado"
    end
    local cars, seen = {}, {}
    for _, r in ipairs(d.cars) do
        local rec = L.normalizeRecord(r)
        if rec and not seen[rec.id] then seen[rec.id] = true; cars[#cars + 1] = rec end
    end
    local spots = {}
    if type(d.spots) == "table" then
        for k, p in pairs(d.spots) do
            if type(k) == "string" and type(p) == "table" and type(p.X) == "number" and type(p.Y) == "number"
                and type(p.Z) == "number" then
                spots[k] = { X = p.X, Y = p.Y, Z = p.Z, Yaw = num(p.Yaw, 0) }
            end
        end
    end
    return {
        schema = CONFIG.SCHEMA, cars = cars, spots = spots,
        nextId = math.max(math.floor(d.nextId), L.maxIdNumber(cars) + 1, 1),
        migrated = type(d.migrated) == "table" and d.migrated or {},
    }
end

local function loadDb()
    local path = savePath()
    for _, p in ipairs({ path, path .. ".bak", path .. ".tmp" }) do
        local text = readFile(p)
        if text then
            local d, err = L.parseDb(text)
            if d then
                log(string.format("dados lidos de %s: %d carro(s)", p, #d.cars))
                return d
            end
            -- corrompido: guarda uma cópia e segue para o próximo candidato
            local bad = p .. ".corrupt-" .. os.date("%Y%m%d-%H%M%S")
            os.rename(p, bad)
            log("AVISO: " .. p .. " ilegível (" .. tostring(err) .. "); movido para " .. bad)
        end
    end
    log("sem dados salvos: garagem vazia (" .. path .. ")")
    return emptyDb()
end

local function saveDb(force)
    if TEST_MODE and not rawget(_G, "MAFIAGARAGE_SAVE_PATH") then return false end
    if not S.db then return false end
    local now = os.time()
    if not force and now - (S.lastSave or 0) < CONFIG.SAVE_MIN_INTERVAL_SEC then S.dirty = true; return false end
    S.db.schema = CONFIG.SCHEMA
    S.db.savedAt = os.date("%Y-%m-%d %H:%M:%S")
    local text = JSON.encode(S.db)
    local path = savePath()
    local tmp, bak = path .. ".tmp", path .. ".bak"
    local f, err = io.open(tmp, "wb")
    if not f then log("ERRO ao gravar " .. tmp .. ": " .. tostring(err)); return false end
    local okw, werr = f:write(text)
    f:close()
    if not okw then log("ERRO ao gravar: " .. tostring(werr)); os.remove(tmp); return false end
    os.remove(bak)
    local hadOld = os.rename(path, bak)
    local okr, rerr = os.rename(tmp, path)
    if not okr then
        if hadOld then os.rename(bak, path) end
        log("ERRO ao trocar " .. path .. ": " .. tostring(rerr))
        return false
    end
    if hadOld then os.remove(bak) end
    S.dirty, S.lastSave = false, now
    return true
end

local function db()
    if not S.db then S.db = loadDb() end
    return S.db
end

local function newId()
    local d = db()
    local id = string.format("g%d", d.nextId)
    d.nextId = d.nextId + 1
    return id
end

local function findRecord(id)
    for i, r in ipairs(db().cars) do if r.id == id then return r, i end end
    return nil
end

-- Importação única do bodyshop_saved.json (pela API pública do MafiaBodyshop). Sem o bodyshop
-- carregado, tenta de novo no próximo passo; o arquivo antigo nunca é alterado.
local function migrateBodyshop()
    local d = db()
    if type(d.migrated) == "table" and d.migrated.bodyshop then return end
    local bs = rawget(_G, "MafiaBodyshop")
    if type(bs) ~= "table" or type(bs.LegacySaved) ~= "function" then return end
    local ok, legacy = pcall(bs.LegacySaved)
    if not ok or type(legacy) ~= "table" then log("importação do bodyshop: lista ilegível"); return end
    local n = L.migrateLegacy(d, legacy, newId)
    saveDb(true)
    local from = (type(bs.SavedPath) == "function" and select(2, pcall(bs.SavedPath))) or "bodyshop_saved.json"
    log(string.format("importados %d carro(s) salvos do bodyshop (%s fica como cópia de segurança)", n, tostring(from)))
end

---------------------------------------------------------------------------
-- Mundo, jogador, conjunto vivo de veículos
---------------------------------------------------------------------------
local function getWorld() local w = UEHelpers.GetWorld(); if valid(w) then return w end return nil end
local function getPlayer() local p = UEHelpers.GetPlayer(); if valid(p) then return p end return nil end

local function isPaused()
    local w, gs = getWorld(), UEHelpers.GetGameplayStatics()
    if not w or not valid(gs) then return true end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function gameTime()
    local w = getWorld()
    if not w then return 0 end
    local ok, t = pcall(function() return UEHelpers.GetGameplayStatics():GetTimeSeconds(w) end)
    return ok and num(t, 0) or 0
end

-- Conjunto vivo: endereço -> ator (só vale no passo atual). Chamado só em ações pontuais
-- (guardar, retirar, painel) e enquanto há spawn em andamento.
local function vehicleSet()
    local set = {}
    local w = getWorld()
    local cls = static(P.vehicleClass)
    if not (w and cls) then return set end
    local out = {}
    local ok = pcall(function() UEHelpers.GetGameplayStatics():GetAllActorsOfClass(w, cls, out) end)
    if not ok then return set end
    for i = 1, #out do
        local a = out[i]
        if a ~= nil and a.get then a = a:get() end
        if valid(a) then
            local ad = addrOf(a)
            if ad then set[ad] = a end
        end
    end
    return set
end

local function beingDestroyed(a)
    local ok, r = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and r == true
end

-- Ator guardado por {addr, name} ainda vivo no conjunto (nunca toca no ponteiro antigo)
local function lookup(set, ref)
    if not ref or not ref.addr then return nil end
    local a = set[ref.addr]
    if a == nil or not valid(a) then return nil end
    if fname(a) ~= ref.name then return nil end
    if beingDestroyed(a) then return nil end
    return a
end

local function refOf(a) return { addr = addrOf(a), name = fname(a) } end

local function isVehicle(a)
    local cls = static(P.vehicleClass)
    if not (cls and valid(a)) then return false end
    local ok, r = pcall(function() return a:IsA(cls) end)
    return ok and r == true
end

local function loc(a)
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if ok and type(l) == "table" then return { X = l.X, Y = l.Y, Z = l.Z } end
    return nil
end

local function yawOf(a)
    local ok, r = pcall(function() return a:K2_GetActorRotation().Yaw end)
    if ok and type(r) == "number" then return r end
    return 0
end

local function speedOf(v)
    local ok, s = pcall(function()
        local vel = v:GetVelocity()
        return math.sqrt(vel.X * vel.X + vel.Y * vel.Y + vel.Z * vel.Z)
    end)
    return (ok and type(s) == "number") and s or 0
end

local function playerVehicleNow(player)
    player = player or getPlayer()
    if not player then return nil end
    local ok, v = pcall(function() return player:GetAttachParentActor() end)
    if ok and valid(v) and isVehicle(v) then return v end
    return nil
end

local function tagsOf(a)
    local list = {}
    pcall(function()
        local t = a.Tags
        for i = 1, #t do list[#list + 1] = t[i]:ToString() end
    end)
    return list
end

local function hasTag(a, tag)
    local ok, r = pcall(function() return a:ActorHasTag(FName(tag)) end)
    return ok and r == true
end

local function addTag(a, tag)
    if hasTag(a, tag) then return true end
    pcall(function() local t = a.Tags; t[#t + 1] = FName(tag) end)
    return hasTag(a, tag)
end

local function idOf(a)
    if not hasTag(a, CONFIG.TAG) then return nil end
    for _, t in ipairs(tagsOf(a)) do
        local id = t:match("^" .. CONFIG.ID_TAG_PREFIX .. "(.+)$")
        if id then return id end
    end
    return nil
end

-- Troca as tags da garagem por MafiaGarageReleased (o carro vira um carro comum).
local function releaseTags(v)
    pcall(function()
        local t = v.Tags
        for j = 1, #t do
            local s = t[j]:ToString()
            if s == CONFIG.TAG or s:find(CONFIG.ID_TAG_PREFIX, 1, true) == 1 then t[j] = FName(CONFIG.RELEASED_TAG) end
        end
    end)
end

local function isPlayerIn(v)
    local pv = playerVehicleNow()
    if pv and addrOf(pv) == addrOf(v) then return true end
    local ok, r = pcall(function() return v:IsPlayerInVehicle() end)
    return ok and r == true
end

local function occupants(v)
    local n = 0
    pcall(function()
        local seats = v:GetVehicleSeatsComponent()
        if not valid(seats) then return end
        local c = seats:GetSeatsCount() or 0
        for i = 0, c - 1 do
            local s = seats:GetSeat(i)
            if valid(s) and valid(s.SeatedCharacter) then n = n + 1 end
        end
    end)
    return n
end

-- Ids com carro vivo na rua (tags), para não retirar duas vezes o mesmo carro.
local function aliveIds(set)
    local ids = {}
    for _, a in pairs(set) do
        if hasTag(a, CONFIG.TAG) and not beingDestroyed(a) then
            local id = idOf(a)
            if id then ids[id] = a end
        end
    end
    return ids
end

---------------------------------------------------------------------------
-- Contexto: Free Ride / missão
---------------------------------------------------------------------------
local msCache = { sub = nil, worldAddr = nil, freeAt = 0, free = false }
local function missionSubsystem()
    local w = getWorld()
    if not w then return nil end
    local wa = addrOf(w)
    if msCache.sub and msCache.worldAddr == wa and valid(msCache.sub) then return msCache.sub end
    msCache.sub = nil
    local p = getPlayer()
    local lib, cls = static(P.subsystemLib), static(P.missionSubsystem)
    if not (p and lib and cls) then return nil end
    local ok, ms = pcall(function() return lib:GetWorldSubsystem(p, cls) end)
    if ok and valid(ms) then msCache.sub, msCache.worldAddr = ms, wa end
    return msCache.sub
end

local function inFreeRide()
    local now = os.time()
    if now - msCache.freeAt < 3 then return msCache.free end
    local ms = missionSubsystem()
    local free = false
    if ms then
        local ok, name = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
        free = ok and type(name) == "string" and name:lower():find("freeride", 1, true) ~= nil
        if free then
            local okj, job = pcall(function() return ms:IsActiveJobActivity() end)
            if okj and job == true then free = false end
        end
    end
    msCache.freeAt, msCache.free = now, free
    return free
end

local function activeContext()
    if not S.enabled then return false, "desligado" end
    if not getPlayer() then return false, "sem jogador" end
    if inFreeRide() then return true end
    if CONFIG.MISSIONS then return true end
    return false, "missão"
end

local function missionTag(v)
    for _, t in ipairs(tagsOf(v)) do
        local l = t:lower()
        if t ~= CONFIG.TAG and not t:find(CONFIG.ID_TAG_PREFIX, 1, true) then
            for _, sub in ipairs(CONFIG.MISSION_TAG_SUBSTRINGS) do
                if l:find(sub, 1, true) then return t end
            end
        end
    end
    return nil
end

local function getNum(v, fn)
    local ok, r = pcall(function() return v[fn](v) end)
    if ok and type(r) == "number" then return r end
    return nil
end

local function isWreck(v)
    if hasTag(v, "MafiaVehicleDamageWreck") then return true end
    if num(getNum(v, "GetVehicleBurn"), 0) > 0.3 then return true end
    local h = getNum(v, "GetHealthRatio")
    return h ~= nil and h <= 0
end

---------------------------------------------------------------------------
-- Visual e estado do carro. Visual completo pelo MafiaBodyshop (CaptureLook/ApplyLook); sem ele,
-- o básico verificado em 2026-11-26 (cores, livery, placa, sujeira, capota).
---------------------------------------------------------------------------
local function bodyshop()
    local b = rawget(_G, "MafiaBodyshop")
    if type(b) == "table" and type(b.CaptureLook) == "function" and type(b.ApplyLook) == "function" then return b end
    return nil
end

local function getName(v, fn)
    local ok, r = pcall(function() return v[fn](v):ToString() end)
    if ok and type(r) == "string" and r ~= "None" and r ~= "" then return r end
    return nil
end

local function basicLook(v)
    local plate = nil
    pcall(function()
        local p = v:GetVehicleLicencePlateState()
        if type(p) == "table" then plate = L.normalizePlate(p) end
    end)
    local roof = nil
    pcall(function() local r = v:GetVehicleRoofState(); if type(r) == "boolean" then roof = r end end)
    return {
        exterior = getName(v, "GetExteriorColorName"), interior = getName(v, "GetInteriorColorName"),
        livery = getName(v, "GetLiveryName"), plate = plate, roof = roof,
        dirt = getNum(v, "GetVehicleDirt"), mud = getNum(v, "GetVehicleMud"), rust = getNum(v, "GetVehicleRust"),
        burn = getNum(v, "GetVehicleBurn"), wetness = getNum(v, "GetVehicleWetness"),
    }
end

local function bodyHealth(v)
    local hc = nil
    pcall(function() hc = v.H13Health end)
    if not valid(hc) then return nil end
    local okh, h = pcall(function() return hc:GetHealth() end)
    local okm, m = pcall(function() return hc:GetMaxHealth() end)
    if okh and okm and type(h) == "number" and type(m) == "number" and m > 0 then return h / m end
    return nil
end

local function classPathOf(v)
    local cls
    local ok = pcall(function() cls = v:GetClass():GetFullName() end)
    if not ok or type(cls) ~= "string" then return nil end
    local path = cls:match("^%S+%s+(/.+)$") or cls
    if path:sub(1, 1) ~= "/" then return nil end
    return path
end

--- Lê o carro inteiro: { model, modelClass, spawner, look, condition } (sem id/status).
local function capture(v)
    if not valid(v) then return nil, "veículo inválido" end
    local classPath = classPathOf(v)
    if not classPath then return nil, "classe ilegível" end
    local look, how = nil, "básico"
    local bs = bodyshop()
    if bs then
        local ok, l, why = pcall(bs.CaptureLook, v)
        if ok and type(l) == "table" then look, how = l, "bodyshop"
        else log("visual pelo bodyshop falhou (" .. tostring(ok and why or l) .. "); usando o básico") end
    end
    look = look or basicLook(v)
    dbg("visual lido (" .. how .. ")")
    return {
        model = modelKey(classPath), modelClass = classPath,
        spawner = spawnerPathFor(classPath) or "",
        look = L.normalizeLook(look),
        condition = L.normalizeCondition({
            engine = getNum(v, "GetHealthRatio"), body = bodyHealth(v), fuel = getNum(v, "GetFuelLevel"),
        }),
    }
end

local function basicApplyLook(v, a)
    local function call(label, fn) local ok, e = pcall(fn); if not ok then log("aplicar " .. label .. ": " .. tostring(e)) end end
    -- a pintura (livery) traz cores próprias: aplicar antes das cores (visto ao vivo)
    if a.livery then call("pintura", function() v:SetVehicleLiveryByName(FName(a.livery)) end) end
    if a.exterior then call("cor externa", function() v:SetVehicleExteriorColorByName(FName(a.exterior)) end) end
    if a.interior then call("cor interna", function() v:SetVehicleInteriorColorByName(FName(a.interior)) end) end
    if type(a.plate) == "table" then
        call("placa", function()
            local c = a.plate.color or {}
            v:SetVehicleLicencePlateState({
                LetterId1 = a.plate.l1, LetterId2 = a.plate.l2, LetterId3 = a.plate.l3, LetterId4 = a.plate.l4,
                LettersColor = { R = num(c.R, 1), G = num(c.G, 1), B = num(c.B, 1), A = num(c.A, 1) },
            })
        end)
    end
    if a.dirt then call("sujeira", function() v:SetVehicleDirt(a.dirt, true) end) end
    if a.mud then call("lama", function() v:SetVehicleMud(a.mud, true) end) end
    if a.rust then call("ferrugem", function() v:SetVehicleRust(a.rust) end) end
    if a.burn and a.burn > 0 then call("queima", function() v:SetVehicleBurn(a.burn) end) end
    if a.wetness then call("umidade", function() v:SetVehicleWetness(a.wetness, true) end) end
    if type(a.roof) == "boolean" then
        call("capota", function()
            if v:GetVehicleRoofState() ~= a.roof then v:SetVehicleRoofState(a.roof, true) end
        end)
    end
end

local function applyCondition(v, c)
    if type(c) ~= "table" then return end
    local function call(label, fn) local ok, e = pcall(fn); if not ok then log("aplicar " .. label .. ": " .. tostring(e)) end end
    if c.fuel then call("combustível", function() v:SetFuelLevel(c.fuel) end) end
    if c.engine and c.engine < 0.999 then
        -- fiel ao salvo; o MafiaVehicleDamage rebaseia no evento vehicle_state_applied
        call("motor", function() v:SetHealthRatio(math.max(c.engine, 0.05), true) end)
    end
    if c.body and c.body < 0.999 then
        call("lataria", function()
            local hc = v.H13Health
            if not valid(hc) then return end
            local set = hc.HealthAttributeSet
            if not valid(set) then return end
            local m = hc:GetMaxHealth()
            if type(m) ~= "number" or m <= 0 then return end
            local val = math.max(c.body, 0.05) * m
            local hs = set.Health
            hs.BaseValue = val
            hs.CurrentValue = val
        end)
    end
end

-- Aplica o registro inteiro num carro recém-criado: visual, estado, pronto para dirigir, tags.
local function applyRecord(v, rec, preview)
    local look = copy(rec.look or {})
    local bs = bodyshop()
    local done = false
    if bs then
        look.model, look.modelClass = rec.model, rec.modelClass or ""
        local ok, applied, why = pcall(bs.ApplyLook, v, look, true)
        done = ok and applied == true
        if not done then log("visual pelo bodyshop falhou (" .. tostring(ok and why or applied) .. "); usando o básico") end
    end
    if not done then basicApplyLook(v, rec.look or {}) end
    applyCondition(v, rec.condition)
    if preview then
        -- Prévia do seletor: vitrine, não um carro do jogador (sem tags da garagem, sem evento).
        pcall(function() v:BlockAllPlayerInteractions(true) end)
        addTag(v, CONFIG.PREVIEW_TAG)
        return
    end
    pcall(function() v:BlockAllPlayerInteractions(false) end)
    pcall(function() v.bStartEngineOnEntry = true end)
    addTag(v, CONFIG.TAG)
    addTag(v, CONFIG.ID_TAG_PREFIX .. rec.id)
    -- o MafiaVehicleDamage relê a saúde como nova base (senão a queda 1,0 -> salvo vira "batida")
    emit("vehicle_state_applied", { vehicle = v, record = copy(rec) })
end

---------------------------------------------------------------------------
-- Spawn (assíncrono pelo spawner do jogo; sem spawner, SpawnActor da classe). Verificado ao
-- vivo em 2026-11-26 (canal y) no módulo anterior; o mesmo código.
---------------------------------------------------------------------------
local function destroyActor(a)
    if valid(a) then pcall(function() a:K2_DestroyActor() end) end
end

local function releaseSpawner(sp, inst)
    if not valid(sp) then return end
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if valid(comp) then
        pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
        if valid(inst) then pcall(function() comp:RemoveSpawnedActorInstance(inst) end) end
        local left = 0
        pcall(function()
            local arr = comp.SpawnedActorInstances
            for i = 1, #arr do if arr[i] ~= nil and valid(arr[i]) then left = left + 1 end end
        end)
        if left > 0 then log("spawner ainda ligado a " .. left .. " instância(s): mantido"); return end
    end
    destroyActor(sp)
end

local function finishTicket(t, vehicle, err)
    t.done, t.err = true, err
    if vehicle then t.vehicle = vehicle end
    if t.onDone then pcall(t.onDone, vehicle, err) end
    if t.callback then
        local ok, e = pcall(t.callback, vehicle, err)
        if not ok then log("callback de spawn falhou: " .. tostring(e)) end
    end
end

local function spawnRecord(rec, location, callback)
    if type(rec) ~= "table" or type(rec.model) ~= "string" then return nil, "registro sem modelo" end
    if type(location) ~= "table" or type(location.X) ~= "number" then return nil, "posição inválida" end
    local world = getWorld()
    if not world then return nil, "sem mundo" end
    local r = { Pitch = 0, Yaw = num(location.Yaw, 0), Roll = 0 }
    local l = { X = location.X, Y = location.Y, Z = location.Z + 60 }
    local t = { rec = rec, done = false, id = rec.id, callback = callback, startedAt = gameTime(), loc = l, before = {} }
    for a in pairs(vehicleSet()) do t.before[a] = true end
    local spPath = (rec.spawner ~= "" and rec.spawner) or spawnerPathFor(rec.modelClass ~= "" and rec.modelClass or rec.model)
    local spCls = spPath and resolve(spPath) or nil
    if spCls then
        local ok, sp = pcall(function() return world:SpawnActor(spCls, l, r) end)
        if not ok or not valid(sp) then return nil, "spawner não criado" end
        addTag(sp, CONFIG.SPAWNER_TAG)
        pcall(function()
            local comp = sp.ActorSpawner
            if valid(comp) and not comp.bAutoSpawn then comp:SpawnAsynchronous() end
        end)
        t.spawner = refOf(sp)
        t.kind = "spawner"
    else
        if rec.modelClass == "" then return nil, "registro sem classe do carro" end
        local cls = resolve(rec.modelClass)
        if not cls then return nil, "classe do veículo não carregou: " .. rec.modelClass end
        local ok, v = pcall(function() return world:SpawnActor(cls, l, r) end)
        if not ok or not valid(v) then return nil, "SpawnActor falhou" end
        t.kind = "direct"
        t.direct = refOf(v)
    end
    S.tickets[#S.tickets + 1] = t
    dbg(string.format("spawn %s (%s) em %.0f %.0f %.0f", rec.id, t.kind, l.X, l.Y, l.Z))
    return t
end

local function findNewVehicle(set, t)
    local want = modelKey(t.rec.modelClass ~= "" and t.rec.modelClass or t.rec.model)
    for a, v in pairs(set) do
        if not t.before[a] and not beingDestroyed(v) then
            local l = loc(v)
            if l and math.sqrt((l.X - t.loc.X) ^ 2 + (l.Y - t.loc.Y) ^ 2) < 1000 then
                local ok, c = pcall(function() return v:GetClass():GetFName():ToString() end)
                if ok and c and modelKey(c) == want and not hasTag(v, CONFIG.TAG) and not hasTag(v, "MafiaTraffic")
                    and not hasTag(v, CONFIG.PREVIEW_TAG) then return v end
            end
        end
    end
    return nil
end

local function spawnerByRef(ref)
    local w, spCls = getWorld(), static(P.spawnerClass)
    if not (w and spCls and ref) then return nil end
    local out = {}
    pcall(function() UEHelpers.GetGameplayStatics():GetAllActorsOfClass(w, spCls, out) end)
    for i = 1, #out do
        local a = out[i]; if a and a.get then a = a:get() end
        if valid(a) and addrOf(a) == ref.addr and fname(a) == ref.name then return a end
    end
    return nil
end

local function pumpTickets(set)
    if #S.tickets == 0 then return end
    local keep = {}
    local now = gameTime()
    for _, t in ipairs(S.tickets) do
        local v = nil
        if t.kind == "direct" then
            v = lookup(set, t.direct)
            if not v then finishTicket(t, nil, "veículo sumiu") end
        else
            local sp = spawnerByRef(t.spawner)
            local inst = nil
            if sp then pcall(function() inst = sp.ActorSpawner:GetSpawnedActorInstance() end) end
            if valid(inst) then
                releaseSpawner(sp, inst)
                v = inst
            else
                -- o spawner pode se destruir sozinho depois de criar o carro (visto ao vivo):
                -- procura um veículo novo da classe pedida perto do ponto
                v = findNewVehicle(set, t)
                if v then
                    if sp then releaseSpawner(sp, v) end
                elseif not sp and now - t.startedAt > 3 then
                    finishTicket(t, nil, "spawner sumiu sem criar o carro")
                elseif now - t.startedAt > CONFIG.SPAWN_TIMEOUT_SEC then
                    if sp then releaseSpawner(sp, nil) end
                    finishTicket(t, nil, "tempo esgotado")
                end
            end
        end
        if v and not t.done then
            try("aplicar registro", applyRecord, v, t.rec, t.preview)
            finishTicket(t, v, nil)
        end
        if not t.done then keep[#keep + 1] = t end
    end
    S.tickets = keep
end

---------------------------------------------------------------------------
-- Guardar / registrar / retirar / apagar
---------------------------------------------------------------------------
local function storeInfo(v, g, final, anywhere)
    local d = db()
    local id = idOf(v)
    local vp = loc(v)
    return {
        enabled = S.enabled == true,
        atGarage = anywhere == true or (g ~= nil and L.carAtGarage(vp, g, CONFIG.SPAWN_ACCEPT_RADIUS)),
        wreck = isWreck(v), missionTag = missionTag(v),
        speed = speedOf(v), maxSpeed = CONFIG.STORE_MAX_SPEED_CMS,
        existing = id ~= nil and findRecord(id) ~= nil,
        count = #d.cars, capacity = CONFIG.CAPACITY,
        final = final, playerInside = final and isPlayerIn(v) or false,
        occupants = final and occupants(v) or 0,
    }, id, vp
end

-- Garagem onde o carro está (a mais perto do carro, ou a do jogador).
local function garageForCar(v)
    local vp = loc(v)
    if not vp then return nil end
    local best = nil
    for _, g in ipairs(garagesAvailable()) do
        if L.carAtGarage(vp, g, CONFIG.SPAWN_ACCEPT_RADIUS) then
            if not best or dist(vp, g.pos) < dist(vp, best.pos) then best = g end
        end
    end
    return best
end

local function store(vehicle, opts)
    opts = type(opts) == "table" and opts or {}
    if not valid(vehicle) or not isVehicle(vehicle) then return nil, "veículo inválido" end
    local g = garageById(opts.garage) or garageForCar(vehicle)
    local info, id, vp = storeInfo(vehicle, g, true, opts.anywhere)
    local ok, why = L.storeCheck(info)
    if not ok then return nil, why end
    local data, err = capture(vehicle)
    if not data then return nil, err end
    local d = db()
    local rec = id and findRecord(id) or nil
    if not rec then
        rec = { id = newId(), origin = "garage" }
        d.cars[#d.cars + 1] = rec
    end
    rec.model, rec.modelClass, rec.spawner = data.model, data.modelClass, data.spawner
    rec.look, rec.condition = data.look, data.condition
    rec.status, rec.garage = "stored", g and g.id or rec.garage
    rec.storedAt, rec.savedAt = os.time(), os.date("%Y-%m-%d %H:%M:%S")
    -- o carro parou aqui: o ponto serve de saída para garagens sem spawn calibrado
    if g and vp then d.spots[g.id] = { X = vp.X, Y = vp.Y, Z = vp.Z, Yaw = yawOf(vehicle) } end
    releaseTags(vehicle)
    destroyActor(vehicle)
    saveDb(true)
    log(string.format("guardado: %s (%s) em %s", displayName(rec), rec.id, g and g.id or "(API)"))
    emit("vehicle_stored", { id = rec.id, record = copy(rec), garage = g and g.id or nil })
    return rec.id
end

-- Registra (ou atualiza) um carro que fica na rua: a aba GARAGEM do bodyshop.
local function register(vehicle)
    if not S.enabled then return nil, "garagem desligada" end
    if not valid(vehicle) or not isVehicle(vehicle) then return nil, "veículo inválido" end
    if isWreck(vehicle) then return nil, "carcaça não pode ser guardada" end
    if missionTag(vehicle) then return nil, "carro de missão não pode ser guardado" end
    local d = db()
    local id = idOf(vehicle)
    local rec = id and findRecord(id) or nil
    if not rec and #d.cars >= CONFIG.CAPACITY then return nil, string.format("garagem cheia (%d)", CONFIG.CAPACITY) end
    local data, err = capture(vehicle)
    if not data then return nil, err end
    if not rec then
        rec = { id = newId(), origin = "garage", status = "out" }
        d.cars[#d.cars + 1] = rec
    end
    rec.model, rec.modelClass, rec.spawner = data.model, data.modelClass, data.spawner
    rec.look, rec.condition = data.look, data.condition
    rec.status = "out"
    rec.savedAt = os.date("%Y-%m-%d %H:%M:%S")
    local traffic = rawget(_G, "MafiaTraffic")
    if type(traffic) == "table" and type(traffic.ReleaseVehicle) == "function" then pcall(traffic.ReleaseVehicle, vehicle) end
    addTag(vehicle, CONFIG.TAG)
    addTag(vehicle, CONFIG.ID_TAG_PREFIX .. rec.id)
    pcall(function() vehicle.bStartEngineOnEntry = true end)
    saveDb(true)
    log(string.format("registrado: %s (%s), fica na rua", displayName(rec), rec.id))
    return copy(rec)
end

-- Ponto livre perto da saída da garagem (desloca ao longo da rua se houver veículo)
local function freeSpawnPoint(base, set)
    -- O jogador também ocupa a vaga: na Torrisi e na loja do Pasquale o ponto de saída é o próprio
    -- ponto do aviso, e ao vivo (2026-11-29) o carro nasceu em cima dele e o empurrou para dentro
    -- da garagem.
    local pawn = getPlayer()
    local pl = pawn and loc(pawn) or nil
    for _, p in ipairs(L.spawnCandidates(base, CONFIG.SPAWN_OFFSETS)) do
        local busy = pl ~= nil and dist(pl, p) < CONFIG.SPAWN_CLEARANCE
        for _, a in pairs(set) do
            -- a prévia do seletor (ou um ator morrendo) não ocupa a vaga: some antes da retirada
            if not beingDestroyed(a) and not hasTag(a, CONFIG.PREVIEW_TAG) then
                local l = loc(a)
                if l and dist(l, p) < CONFIG.SPAWN_CLEARANCE then busy = true; break end
            end
        end
        for _, t in ipairs(S.tickets) do
            if not t.preview and t.loc and dist(t.loc, p) < CONFIG.SPAWN_CLEARANCE then busy = true end
        end
        if not busy then return p end
    end
    return nil
end

local function retrieve(id, opts)
    opts = type(opts) == "table" and opts or {}
    if not S.enabled then return nil, "garagem desligada" end
    local rec = findRecord(id)
    if not rec then return nil, "não está na garagem: " .. tostring(id) end
    for _, t in ipairs(S.tickets) do if t.id == id and not t.preview then return nil, "o carro já está saindo" end end
    local set = vehicleSet()
    if rec.status == "out" and aliveIds(set)[id] then return nil, "o carro já está na rua" end
    local l = nil
    if type(opts.location) == "table" and type(opts.location.X) == "number" then
        l = { X = opts.location.X, Y = opts.location.Y, Z = opts.location.Z, Yaw = num(opts.location.Yaw, 0) }
    else
        local g = garageById(opts.garage)
        if not g then
            local p = getPlayer()
            g = L.nearestGarage(p and loc(p), garagesAvailable(), CONFIG.PANEL_CLOSE_RADIUS)
        end
        if not g then return nil, "o jogador não está numa garagem" end
        local base = g.spawn or db().spots[g.id]
        if not base then return nil, "sem ponto de saída nesta garagem" end
        l = freeSpawnPoint(base, set)
        if not l then return nil, "a saída da garagem está ocupada" end
    end
    local ticket, err = spawnRecord(rec, l, opts.callback)
    if not ticket then return nil, err end
    ticket.onDone = function(v, e)
        if v then
            rec.status, rec.storedAt = "out", nil
            log(string.format("retirado: %s (%s)", displayName(rec), rec.id))
            emit("vehicle_retrieved", { vehicle = v, record = copy(rec) })
            toast(string.format(T("%s saiu da garagem.", "%s left the garage."), displayName(rec)), "success")
        else
            log(string.format("retirada de %s falhou (%s)", rec.id, tostring(e)))
            toast(T("O carro não saiu da garagem.", "The car did not leave the garage."), "warn")
        end
        saveDb(true)
    end
    return ticket
end

local function delete(id)
    local rec, i = findRecord(id)
    if not rec then return nil, "não registrado: " .. tostring(id) end
    table.remove(db().cars, i)
    -- spawn em andamento deste id: o carro que nascer vira carro comum
    for _, t in ipairs(S.tickets) do
        if t.id == id then t.onDone = function(nv) if nv then releaseTags(nv) end end end
    end
    local alive = aliveIds(vehicleSet())[id]
    if alive then releaseTags(alive) end
    saveDb(true)
    log(string.format("apagado: %s (%s)", displayName(rec), id))
    emit("vehicle_lost", { id = id, record = copy(rec), reason = "deleted" })
    return true
end

---------------------------------------------------------------------------
-- Guardar dirigindo: o jogador desce (saída nativa) e o carro some quando fica vazio.
---------------------------------------------------------------------------
local ERR_EN = {
    ["garagem desligada"] = "garage is off",
    ["veículo inválido"] = "invalid vehicle",
    ["o jogador não está numa garagem"] = "you are not at a garage",
    ["o carro não está na garagem"] = "the car is not at the garage",
    ["saia do carro primeiro"] = "get out of the car first",
    ["há alguém no carro"] = "someone is in the car",
    ["carcaça não pode ser guardada"] = "a wreck cannot be stored",
    ["carro de missão não pode ser guardado"] = "a mission car cannot be stored",
    ["pare o carro primeiro"] = "stop the car first",
    ["a saída da garagem está ocupada"] = "the garage exit is blocked",
    ["sem ponto de saída nesta garagem"] = "this garage has no exit spot yet",
    ["o carro já está na rua"] = "the car is already out",
    ["o carro já está saindo"] = "the car is already coming out",
    ["registro sem modelo"] = "record has no model",
    ["registro sem classe do carro"] = "record has no car class",
    ["posição inválida"] = "invalid position",
    ["sem mundo"] = "no world loaded",
    ["spawner não criado"] = "spawner not created",
    ["SpawnActor falhou"] = "SpawnActor failed",
    ["classe ilegível"] = "unreadable class",
    ["tempo esgotado"] = "timed out",
}

--- Texto de um erro da API no idioma atual do jogo.
---@param err any erro devolvido pela API (em português)
---@return string
local function errText(err)
    err = tostring(err)
    local en = ERR_EN[err]
    if not en then
        local n = err:match("^garagem cheia %((%d+)%)$")
        if n then en = "garage full (" .. n .. ")" end
    end
    if not en then
        local rest = err:match("^não está na garagem: (.*)$") or err:match("^não registrado: (.*)$")
        if rest then en = "not in the garage: " .. rest end
    end
    return T(err, en or err)
end

local function dismountPlayer(pawn)
    local act = static(P.dismountCdo)
    if not (act and valid(pawn)) then return false end
    local ok = pcall(function()
        local a = act:DismountCharacterFromVehicle(pawn, pawn, true, true)
        if valid(a) then a:Activate() end
    end)
    return ok
end

local function cancelPending(reasonPt, reasonEn)
    if not S.pending then return end
    S.pending = nil
    if reasonPt then
        log("guardar cancelado: " .. reasonPt)
        toast(string.format(T("Guardar cancelado: %s", "Store cancelled: %s"), T(reasonPt, reasonEn or reasonPt)), "warn")
    end
end

local function startStore(g)
    local v = playerVehicleNow()
    if not v then return false end
    local info = storeInfo(v, g, false, false)
    local ok, why = L.storeCheck(info)
    if ok then
        local okD, driving = pcall(function() return v:IsPlayerDriving() end)
        if okD and driving == false then ok, why = false, "só o motorista guarda o carro" end
    end
    if not ok then
        toast(string.format(T("Não deu: %s", "Failed: %s"), why == "só o motorista guarda o carro"
            and T(why, "only the driver can store the car") or errText(why)), "warn")
        return false
    end
    S.pending = { ref = refOf(v), garage = g.id, since = gameTime(), hinted = false }
    log(string.format("guardar: esperando o jogador descer (%s)", g.id))
    if CONFIG.AUTO_EXIT and dismountPlayer(getPlayer()) then
        toast(T("Guardando o carro...", "Storing the car..."), "info")
    else
        toast(T("Saia do carro para guardar.", "Get out of the car to store it."), "info")
        S.pending.hinted = true
    end
    return true
end

local function tickPending(pv)
    local p = S.pending
    if not p then return end
    local now = gameTime()
    if now - p.since > CONFIG.PENDING_STORE_SEC then
        return cancelPending("demorou para descer", "took too long to get out")
    end
    if pv then
        if addrOf(pv) ~= p.ref.addr then return cancelPending("entrou em outro carro", "got into another car") end
        if not p.hinted and now - p.since > CONFIG.EXIT_HINT_SEC then
            p.hinted = true
            toast(T("Saia do carro para guardar.", "Get out of the car to store it."), "info")
        end
        return
    end
    -- jogador a pé: acha o carro pelo conjunto vivo (uma leitura por passo, só nesta janela)
    local v = lookup(vehicleSet(), p.ref)
    if not v then return cancelPending("o carro sumiu", "the car is gone") end
    if occupants(v) > 0 then return end -- passageiros ainda descendo; o tempo limite vale
    local id, err = store(v, { garage = p.garage })
    S.pending = nil
    if id then
        local rec = findRecord(id)
        toast(string.format(T("%s guardado na garagem.", "%s stored in the garage."), displayName(rec)), "success")
    else
        log("guardar falhou: " .. tostring(err))
        toast(string.format(T("Não deu: %s", "Failed: %s"), errText(err)), "warn")
    end
end

---------------------------------------------------------------------------
-- Painel da garagem (lista). Usa _G.MafiaMenu.OpenPanel.
---------------------------------------------------------------------------
local function pct(x) return x and string.format("%d%%", math.floor(x * 100 + 0.5)) or "100%" end

local function panelRows(g)
    local rows = {}
    local set = vehicleSet()
    local alive = aliveIds(set)
    local d = db()
    -- a pé, com o último carro parado na garagem e vazio: guardar direto da lista
    local last = S.lastVeh and lookup(set, S.lastVeh)
    if last and not playerVehicleNow() and L.carAtGarage(loc(last), g, CONFIG.SPAWN_ACCEPT_RADIUS)
        and occupants(last) == 0 then
        local id = idOf(last)
        local rec = id and findRecord(id)
        rows[#rows + 1] = {
            label = string.format(T("Guardar: %s", "Store: %s"), rec and displayName(rec) or friendlyName(classPathOf(last) or "?", true)),
            right = string.format("%d/%d", #d.cars, CONFIG.CAPACITY),
            enabled = rec ~= nil or #d.cars < CONFIG.CAPACITY,
            data = { action = "store", ref = refOf(last) },
        }
    end
    local list = {}
    for _, r in ipairs(d.cars) do list[#list + 1] = r end
    table.sort(list, function(a, b)
        if (a.status == "stored") ~= (b.status == "stored") then return a.status == "stored" end
        return (tonumber(a.id:match("%d+")) or 0) < (tonumber(b.id:match("%d+")) or 0)
    end)
    for _, r in ipairs(list) do
        local c = r.condition or {}
        local out = r.status == "out"
        local onStreet = out and alive[r.id] ~= nil
        local state = onStreet and T("  (na rua)", "  (on the street)") or (out and T("  (perdido)", "  (lost)") or "")
        rows[#rows + 1] = {
            label = string.format(T("Retirar: %s", "Retrieve: %s"), displayName(r)),
            -- espaço inicial: o painel do F12 cola label e right ("bonus #2engine 100%", 28/11)
            right = "  " .. string.format(T("motor %s  tanque %s%s", "engine %s  fuel %s%s"), pct(c.engine), pct(c.fuel), state),
            enabled = not onStreet,
            data = { action = "retrieve", id = r.id, garage = g.id },
        }
    end
    if #rows == 0 then rows[1] = { label = T("Garagem vazia", "Garage empty"), right = "", enabled = false, data = { action = "none" } } end
    return rows
end

local function panelTitle(g)
    return string.format("%s  (%d/%d)", g.name, #db().cars, CONFIG.CAPACITY)
end

local function panelSelect(row)
    local data = type(row) == "table" and (row.data or row) or nil
    if type(data) ~= "table" then return end
    local msg, retrieving = nil, false
    if data.action == "store" then
        local v = lookup(vehicleSet(), data.ref)
        if not v then
            msg = T("O carro não está mais aqui.", "The car is no longer here.")
        else
            local id, err = store(v, { garage = S.panel and S.panel.garage })
            msg = id and T("Guardado.", "Stored.") or string.format(T("Não deu: %s", "Failed: %s"), errText(err))
            if not id then log("painel: guardar falhou: " .. tostring(err)) end
        end
    elseif data.action == "retrieve" then
        local t, err = retrieve(data.id, { garage = data.garage })
        if t then
            retrieving = true
            msg = T("Retirando...", "Retrieving...")
        else
            log("painel: retirar falhou: " .. tostring(err))
            msg = string.format(T("Não deu: %s", "Failed: %s"), errText(err))
        end
    end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and S.panel then
        if retrieving and type(menu.ClosePanel) == "function" then
            pcall(menu.ClosePanel)
            S.panel = nil
        elseif type(menu.UpdatePanel) == "function" then
            local g = garageById(S.panel.garage)
            if g then
                pcall(menu.UpdatePanel, { id = "garage", rows = panelRows(g), footer = msg or false, title = panelTitle(g) })
            end
        end
    end
    return msg
end

local function openPanel(g)
    g = garageById(g)
    if not g then
        local p = getPlayer()
        g = L.nearestGarage(p and loc(p), garagesAvailable(), CONFIG.PANEL_CLOSE_RADIUS)
    end
    if not g then return false, "longe da garagem" end
    local rows = panelRows(g)
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.OpenPanel) == "function" then
        local ok, opened, why = pcall(menu.OpenPanel, {
            id = "garage", title = panelTitle(g),
            subtitle = T("Enter: guardar ou retirar    Esc: fechar", "Enter: store or retrieve    Esc: close"),
            rows = rows,
            onSelect = function(row) try("painel", panelSelect, row) end,
            onClose = function() S.panel = nil end,
        })
        if ok and opened then S.panel = { garage = g.id }; return true end
        log("OpenPanel falhou: " .. tostring(ok and why or opened))
        return false, tostring(ok and why or opened)
    end
    log(panelTitle(g) .. " (painel do menu indisponível):")
    for i, r in ipairs(rows) do log(string.format("  %d. %s  %s", i, r.label, r.right or "")) end
    return false, "painel indisponível"
end

local function closePanel()
    local menu = rawget(_G, "MafiaMenu")
    if S.panel and type(menu) == "table" and type(menu.ClosePanel) == "function"
        and (type(menu.CurrentPanelId) ~= "function" or menu.CurrentPanelId() == "garage") then
        pcall(menu.ClosePanel)
    end
    S.panel = nil
end

local function tickPanel(ppos)
    if not S.panel then return end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.CurrentPanelId) == "function" and menu.CurrentPanelId() ~= "garage" then
        S.panel = nil
        return
    end
    local g = garageById(S.panel.garage)
    if not (g and ppos and dist(ppos, g.pos) <= CONFIG.PANEL_CLOSE_RADIUS) then closePanel() end
end

---------------------------------------------------------------------------
-- Tela da garagem: MafiaUI.CarSelector (réplica da tela nativa). Sem o componente, ou com
-- CONFIG.SELECTOR desligado, cai no painel antigo (openPanel). Nenhum UObject fica guardado:
-- a prévia e o carro da aba GUARDAR são {addr, name}, relidos por vehicleSet() a cada uso.
---------------------------------------------------------------------------
local function selectorApi()
    local m = ui()
    if m and type(m.CarSelector) == "table" and type(m.CarSelector.Open) == "function" then return m.CarSelector end
    return nil
end

local function selectorOpen()
    local cs = selectorApi()
    if not cs then return false end
    local ok, open = pcall(cs.IsOpen)
    return ok and open == true
end

-- Destrói toda prévia nossa ainda viva (tag), inclusive de uma recarga no meio da sessão.
local function sweepPreviews(set)
    local n = 0
    for _, a in pairs(set or vehicleSet()) do
        if hasTag(a, CONFIG.PREVIEW_TAG) and not beingDestroyed(a) then destroyActor(a); n = n + 1 end
    end
    if n > 0 then dbg("prévias removidas: " .. n) end
    return n
end

local function destroyPreview()
    local sel = S.sel
    if not sel then return end
    sel.ticket = nil -- o onDone do ticket destrói o carro se ele nascer depois
    sel.token = {}
    if sel.previewRef then
        local v = lookup(vehicleSet(), sel.previewRef)
        if v then destroyActor(v) end
        sel.previewRef = nil
    end
    sel.previewId = nil
end

local function selectorMessage(text)
    local cs = selectorApi()
    if cs and S.sel then pcall(cs.Update, { message = text or "" }) end
end

local function moneyText()
    local eco = rawget(_G, "MafiaEconomy")
    if type(eco) ~= "table" or type(eco.GetMoney) ~= "function" then return nil end
    local ok, m = pcall(eco.GetMoney)
    if ok and type(m) == "number" then return tostring(math.floor(m)) end
    return nil
end

local function selectorTabs(g)
    local set = vehicleSet()
    local alive = aliveIds(set)
    local d = db()
    local list = {}
    for _, r in ipairs(d.cars) do list[#list + 1] = r end
    table.sort(list, function(a, b)
        if (a.status == "stored") ~= (b.status == "stored") then return a.status == "stored" end
        return (tonumber(a.id:match("%d+")) or 0) < (tonumber(b.id:match("%d+")) or 0)
    end)
    local items = {}
    for _, r in ipairs(list) do
        local onStreet = r.status == "out" and alive[r.id] ~= nil
        local state = onStreet and "street" or (r.status == "out" and "lost" or "stored")
        items[#items + 1] = {
            id = r.id, title = displayName(r),
            subtitle = friendlyName(r.modelClass ~= "" and r.modelClass or r.model, true),
            badge = onStreet and T("Na rua", "On the street") or (state == "lost" and T("Perdido", "Lost") or nil),
            enabled = not onStreet,
            primaryLabel = T("Retirar", "Retrieve"),
            detail = L.recordDetail(r, state),
            data = { action = "retrieve", id = r.id, garage = g.id },
        }
    end
    local tabs = {
        {
            id = "stored", label = T("Carros guardados", "Stored cars"), listTitle = T("Carros", "Cars"),
            count = string.format("%d/%d", #d.cars, CONFIG.CAPACITY), items = items,
            emptyText = T("Garagem vazia", "Garage empty"),
        },
    }
    -- A pé, com o último carro parado na garagem e vazio: aba para guardar direto.
    local last = S.lastVeh and lookup(set, S.lastVeh)
    if last and not playerVehicleNow() and L.carAtGarage(loc(last), g, CONFIG.SPAWN_ACCEPT_RADIUS)
        and occupants(last) == 0 then
        local id = idOf(last)
        local rec = id and findRecord(id)
        local data = capture(last)
        local name = rec and displayName(rec) or friendlyName(classPathOf(last) or "?", true)
        tabs[2] = {
            id = "store", label = T("Guardar", "Store"), listTitle = T("Carro na garagem", "Car at the garage"),
            count = string.format("%d/%d", #d.cars, CONFIG.CAPACITY),
            items = { {
                id = "store", title = name, subtitle = T("Parado na garagem", "Parked at the garage"),
                enabled = rec ~= nil or #d.cars < CONFIG.CAPACITY,
                primaryLabel = T("Guardar", "Store"),
                detail = L.recordDetail(data or {}, nil),
                data = { action = "store", ref = refOf(last) },
            } },
        }
    end
    return tabs
end

local function spawnPreview(token, id)
    local sel = S.sel
    if not (sel and sel.token == token and sel.spot) then return end
    local rec = findRecord(id)
    if not rec then return end
    local t, err = spawnRecord(rec, sel.spot, nil)
    if not t then
        log("prévia indisponível: " .. tostring(err))
        selectorMessage(T("Prévia indisponível", "Preview unavailable"))
        return
    end
    t.preview = true
    sel.ticket, sel.previewId = t, id
    t.onDone = function(v)
        if not v then return end
        local s2 = S.sel
        if not (s2 and s2.ticket == t) then destroyActor(v); return end -- foco mudou ou fechou
        s2.ticket = nil
        s2.previewRef = refOf(v)
        dbg("prévia pronta: " .. tostring(id))
    end
end

local function onSelectorFocus(item, tabId)
    local sel = S.sel
    if not sel then return end
    local cs = selectorApi()
    if tabId == "store" then
        destroyPreview()
        local v = item and item.data and lookup(vehicleSet(), item.data.ref)
        local l = v and loc(v)
        if cs and l then pcall(cs.SetSubject, { X = l.X, Y = l.Y, Z = l.Z, Yaw = yawOf(v) }) end
        return
    end
    if cs and sel.spot then pcall(cs.SetSubject, sel.spot) end
    if not (sel.spot and item and item.data and item.data.action == "retrieve") then destroyPreview(); return end
    if sel.previewId == item.id and (sel.ticket or sel.previewRef) then return end
    destroyPreview()
    local token = sel.token
    ExecuteInGameThreadWithDelay(CONFIG.PREVIEW_DEBOUNCE_MS, function()
        try("prévia", spawnPreview, token, item.id)
    end)
end

local function onSelectorClosed(reason)
    destroyPreview()
    S.sel = nil
    S.keyAt = os.clock()
    try("prévias", sweepPreviews)
    dbg("tela da garagem fechada: " .. tostring(reason))
end

local function closeSelector(reason)
    local cs = selectorApi()
    if S.sel and cs then pcall(cs.Close, reason or "garagem") end
    if S.sel then onSelectorClosed(reason) end
end

local function onSelectorAction(id, item, tabId)
    if id ~= "primary" or not (item and item.data) then return end
    local sel = S.sel
    if not sel then return end
    local g = garageById(sel.garage)
    local cs = selectorApi()
    if item.data.action == "retrieve" then
        local rid, gid = item.data.id, sel.garage
        closeSelector("retirar")
        -- Um passo depois: a prévia destruída já não conta como carro na vaga.
        ExecuteInGameThreadWithDelay(300, function()
            local t, err = retrieve(rid, { garage = gid })
            if t then
                toast(T("Retirando...", "Retrieving..."), "info")
            else
                log("tela: retirar falhou: " .. tostring(err))
                toast(string.format(T("Não deu: %s", "Failed: %s"), errText(err)), "warn")
            end
        end)
    elseif item.data.action == "store" then
        local v = lookup(vehicleSet(), item.data.ref)
        local msg
        if not v then
            msg = T("O carro não está mais aqui.", "The car is no longer here.")
        else
            local sid, err = store(v, { garage = sel.garage })
            if sid then
                msg = string.format(T("%s guardado.", "%s stored."), displayName(findRecord(sid)))
                toast(msg, "success")
            else
                log("tela: guardar falhou: " .. tostring(err))
                msg = string.format(T("Não deu: %s", "Failed: %s"), errText(err))
            end
        end
        if cs and g and S.sel then pcall(cs.Update, { tabs = selectorTabs(g), tab = 1, selected = 1, message = msg }) end
    end
end

local function openSelector(g)
    local cs = selectorApi()
    if not (CONFIG.SELECTOR and cs) then return false, "seletor indisponível" end
    local set = vehicleSet()
    sweepPreviews(set)
    local spot = nil
    local base = g.spawn or db().spots[g.id]
    if CONFIG.PREVIEW and base then spot = freeSpawnPoint(base, set) end
    S.sel = { garage = g.id, spot = spot, token = {} }
    local spec = {
        title = g.name,
        balance = moneyText(),
        background = spot and "veil" or "solid",
        hidePlayer = true,
        tabs = selectorTabs(g),
        actions = {
            { id = "primary", key = "F", label = T("Retirar", "Retrieve") },
            { id = "camera", key = "C", label = T("Câmera", "Camera") },
            { id = "view", key = "V", label = T("Visão", "View") },
            { id = "exit", key = "Esc", label = T("Sair", "Exit") },
        },
        message = spot and "" or T("Sem prévia nesta garagem", "No preview at this garage"),
        onFocus = function(item, _, tabId) try("foco", onSelectorFocus, item, tabId) end,
        onAction = function(id, item, _, tabId) try("ação", onSelectorAction, id, item, tabId) end,
        onClose = function(reason) try("fechar", onSelectorClosed, reason) end,
    }
    local ok, opened, why = pcall(cs.Open, spec)
    if not (ok and opened) then
        S.sel = nil
        log("tela da garagem falhou: " .. tostring(ok and why or opened))
        return false, tostring(ok and why or opened)
    end
    log(string.format("tela da garagem aberta: %s (%d registros, prévia %s)", g.id, #db().cars, spot and "sim" or "não"))
    return true
end

-- Entrada única das teclas: a tela nova; sem ela, o painel antigo.
local function openGarageUI(g)
    g = garageById(g)
    if not g then
        local p = getPlayer()
        g = L.nearestGarage(p and loc(p), garagesAvailable(), CONFIG.PANEL_CLOSE_RADIUS)
    end
    if not g then return false, "longe da garagem" end
    if CONFIG.SELECTOR then
        local ok = openSelector(g)
        if ok then return true end
    end
    return openPanel(g)
end

-- Tela nativa aberta (garagem do jogo, cinemática): o view target deixou de ser o pawn.
local function nativeViewActive()
    local p = getPlayer()
    if not p then return false end
    local okC, pc = pcall(UEHelpers.GetPlayerController)
    if not (okC and valid(pc)) then return false end
    local ok, t = pcall(function() return pc:GetViewTarget() end)
    if not (ok and valid(t)) then return false end
    return addrOf(t) ~= addrOf(p)
end

---------------------------------------------------------------------------
-- Garagem do Enzo: ação SECUNDÁRIA nativa do BP_Garage_C (provada ao vivo em 2026-11-28,
-- production/qa/live/garage_secondary_probe.lua). O ator é do World Partition: some a ~200 m
-- e volta perto, sempre uma instância nova (a secundária volta inerte e é ligada de novo).
---------------------------------------------------------------------------
local function nativeGarage()
    for _, g in ipairs(CONFIG.GARAGES) do if g.native and g.enabled ~= false then return g end end
    return nil
end

-- Cache vivo? Só valid() + endereço + nome (nenhuma outra chamada num ator possivelmente velho).
local function nativeAlive()
    local n = S.native
    if not n then return false end
    if not (valid(n.actor) and valid(n.comp) and valid(n.sec)) then return false end
    return addrOf(n.actor) == n.addr and fname(n.actor) == n.name
end

local function nativeDisable(reason)
    local n = S.native
    if n and n.applied and nativeAlive() then
        pcall(function() n.comp:SetInteractionEnable(false, 1) end)
        pcall(function() n.sec:SetCurrentState(0) end)
        log("secundária nativa desligada (" .. tostring(reason) .. ")")
    end
    if n then n.applied = false end
end

local function nativeApply()
    local n = S.native
    if not (n and nativeAlive()) then return false end
    local ok, err = pcall(function()
        local range = n.comp.PrimaryInteraction.InteractionData.InteractionRange
        n.sec:SetInteractContextText(FText(CONFIG.NATIVE_TEXT))
        n.sec:SetInteractionRange(range)
        n.sec:EnableInteraction(true)
        n.comp:SetInteractionEnable(true, 1)
        n.sec:SetCurrentState(2)
    end)
    if not ok then log("secundária nativa: falhou ao ligar (" .. tostring(err) .. ")"); return false end
    local okS, st = pcall(function() return n.sec.CurrentInteractState end)
    n.applied = okS and st == 2
    log(string.format("secundária nativa %s (estado %s) em %s", n.applied and "ligada" or "NÃO ligou", tostring(st), n.name))
    return n.applied
end

local function tickNative(ppos, now)
    local g = nativeGarage()
    if not g then return end
    if not CONFIG.NATIVE_SECONDARY then
        if S.native and S.native.applied then nativeDisable("opção desligada") end
        return
    end
    if not (ppos and dist(ppos, g.anchor or g.pos) <= CONFIG.NATIVE_SCAN_RADIUS) then
        -- longe: o ator vai descarregar; esquece sem tocar nele
        S.native = nil
        return
    end
    if now - (S.nativeScanAt or 0) < CONFIG.NATIVE_SCAN_SEC then return end
    S.nativeScanAt = now
    if S.native and not nativeAlive() then S.native = nil end
    if not S.native then
        local ok, a = pcall(FindFirstOf, g.native)
        if not ok or not valid(a) then return end
        local al = loc(a)
        if not (al and dist(al, g.anchor or g.pos) <= CONFIG.NATIVE_ANCHOR_MAX) then return end
        local comp, sec = nil, nil
        pcall(function() comp = a.Interaction end)
        if valid(comp) then pcall(function() sec = comp.SecondaryInteraction end) end
        if not (valid(comp) and valid(sec)) then return end
        S.native = { actor = a, comp = comp, sec = sec, addr = addrOf(a), name = fname(a),
                     compAddr = addrOf(comp), applied = false, garage = g.id }
        log("garagem nativa achada: " .. tostring(S.native.name))
    end
    local n = S.native
    if not n.applied then nativeApply(); return end
    -- O jogo pode pausar a secundária (ex.: depois da tela nativa): religa só com a primária
    -- disponível (estado 2), para não mexer na tela de garagem do jogo aberta.
    local okP, ps = pcall(function() return n.comp.PrimaryInteraction.CurrentInteractState end)
    local okS, ss = pcall(function() return n.sec.CurrentInteractState end)
    if okP and okS and ps == 2 and ss ~= 2 then
        pcall(function() n.comp:SetInteractionEnable(true, 1) end)
        pcall(function() n.sec:SetCurrentState(2) end)
        dbg("secundária nativa religada (estava " .. tostring(ss) .. ")")
    end
end

local function nativeActive()
    return CONFIG.NATIVE_SECONDARY and S.native ~= nil and S.native.applied == true and nativeAlive()
end

---------------------------------------------------------------------------
-- Aviso na tela (MafiaUI.Prompt) e tecla
---------------------------------------------------------------------------
local function uiBlocked()
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" then
        if type(menu.IsOpen) == "function" then
            local ok, o = pcall(menu.IsOpen); if ok and o then return true end
        end
        if type(menu.IsPanelOpen) == "function" then
            local ok, o = pcall(menu.IsPanelOpen); if ok and o then return true end
        end
    end
    local bs = rawget(_G, "MafiaBodyshop")
    if type(bs) == "table" and type(bs.IsOpen) == "function" then
        local ok, o = pcall(bs.IsOpen); if ok and o then return true end
    end
    -- seletor aberto por outro mod (o nosso é S.sel)
    if not S.sel and selectorOpen() then return true end
    return false
end

local function hidePrompt()
    S.prompt = nil
    if not S.promptShown then return end
    S.promptShown = false
    local m = ui()
    if m and type(m.Prompt) == "function" then pcall(m.Prompt, "", nil, "garage") end
end

local function showPrompt(g, mode)
    local m = ui()
    if not (m and type(m.Prompt) == "function") then return end
    local text = mode == "store" and T("Guardar carro", "Store car") or g.name
    local same = S.prompt and S.prompt.garage == g.id and S.prompt.mode == mode
    S.prompt = { garage = g.id, mode = mode }
    local now = os.time()
    -- o MafiaUI reconstrói o widget na troca de mundo: reemite de 2 em 2 s enquanto mostrado
    if S.promptShown and same and now - (S.promptAt or 0) < 2 then return end
    local ok, shown = pcall(m.Prompt, text, CONFIG.KEY, "garage") -- dono: linha própria
    S.promptShown, S.promptAt = ok and shown ~= false, now
end

local function tickPrompt(ppos, pv)
    if S.pending or S.panel or S.sel or S.secPress or uiBlocked() then return hidePrompt() end
    local avail = garagesAvailable()
    if pv then
        local vp = loc(pv)
        local g = L.nearestGarage(vp, avail)
        if g and L.carAtGarage(vp, g, CONFIG.SPAWN_ACCEPT_RADIUS) then return showPrompt(g, "store") end
        return hidePrompt()
    end
    local g, d = L.nearestGarage(ppos, avail)
    if not (g and d <= (g.promptRadius or 1000)) then return hidePrompt() end
    -- Tela nativa (garagem do jogo) aberta: o aviso G ficava por cima dela (captura de 28/11).
    if nativeViewActive() then return hidePrompt() end
    -- Também no Enzo o aviso G aparece: ao vivo (2026-11-28) a garagem nativa usa um aviso próprio
    -- que só desenha a ação principal, então a secundária nativa funciona mas fica invisível.
    -- Ela continua ligada como atalho extra (onNativeSecondary).
    showPrompt(g, "list")
end

local function onKey()
    if TEST_MODE or not S.enabled then return end
    if isPaused() then return end
    S.keyAt = os.clock()
    if S.sel then return closeSelector("tecla " .. CONFIG.KEY) end
    if S.panel then return closePanel() end
    if S.pending then return cancelPending("cancelado pelo jogador", "cancelled by the player") end
    local p = S.prompt
    if not (S.promptShown and p) then return end
    if uiBlocked() then return end
    if not activeContext() then return end
    local g = garageById(p.garage)
    if not g then return end
    hidePrompt()
    if p.mode == "store" then startStore(g) else openGarageUI(g) end
end

-- Gancho nativo: o jogador apertou a tecla secundária num componente de interação.
-- itype 1 = tecla secundária própria (abre direto); itype 0 = o E da porta (primária nativa, que
-- abre a tela do jogo segurando ~1,5 s). Ao vivo (28/11) o toque no E dispara só o tipo 0: a
-- decisão toque x segurar é feita sobre ele, no soltar (OnInteractionInputEnded).
local function onNativeSecondary(compAddr, itype)
    if TEST_MODE or not S.enabled then return end
    local n = S.native
    if not (n and n.compAddr == compAddr and nativeActive()) then return end
    if uiBlocked() or isPaused() or not activeContext() then return end
    local g = garageById(n.garage)
    if not g then return end
    if itype == 1 then
        log("tecla secundária nativa na " .. g.id)
        if playerVehicleNow() then return startStore(g) end
        return openGarageUI(g)
    end
    if playerVehicleNow() then return end
    -- O E da porta é toque (secundária: nossa tela) E segurar (primária: tela nativa); os dois
    -- começam com este mesmo evento. Decide no soltar (onNativeSecondaryEnd): toque abre a nossa,
    -- segurar deixa só a nativa. Sem evento de soltar, decide em TAP_FALLBACK_MS pelo view target.
    local press = { at = os.clock(), garage = g.id, compAddr = compAddr }
    S.secPress = press
    hidePrompt()
    ExecuteInGameThreadWithDelay(CONFIG.TAP_FALLBACK_MS, function()
        if S.secPress ~= press then return end
        S.secPress = nil
        if S.endSeen then return end -- o soltar existe e não veio: segurou e cancelou
        if nativeViewActive() or uiBlocked() or isPaused() then return end
        log("secundária: sem evento de soltar; abrindo pela espera")
        try("tela", openGarageUI, press.garage)
    end)
end

-- Soltou a tecla da interação no componente da garagem nativa.
local function onNativeSecondaryEnd(compAddr, itype)
    local press = S.secPress
    if not (press and press.compAddr == compAddr) then return end
    S.endSeen = true
    S.secPress = nil
    local now = os.clock()
    if not L.isTap(press.at, now, CONFIG.TAP_MAX_SEC) then
        log(string.format("secundária: segurou %.2f s (tipo %s): só a tela nativa", now - press.at, tostring(itype)))
        return
    end
    if uiBlocked() or isPaused() or not activeContext() then return end
    try("tela", openGarageUI, press.garage)
end

-- A tecla é da garagem agora? (o MafiaBodyshop não abre a oficina móvel por cima)
local function ownsKey(name)
    if not S.enabled or type(name) ~= "string" or name:upper() ~= CONFIG.KEY then return false end
    if S.promptShown or S.panel or S.sel or S.pending then return true end
    return os.clock() - (S.keyAt or -10) < 0.6
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function sweepSpawners()
    -- Estado Lua novo: spawners nossos que sobraram de uma recarga no meio de um spawn somem.
    local w, spCls = getWorld(), static(P.spawnerClass)
    if not (w and spCls) then return end
    local out = {}
    pcall(function() UEHelpers.GetGameplayStatics():GetAllActorsOfClass(w, spCls, out) end)
    for i = 1, #out do
        local a = out[i]; if a and a.get then a = a:get() end
        if valid(a) and hasTag(a, CONFIG.SPAWNER_TAG) then
            local inst = nil
            pcall(function() inst = a.ActorSpawner:GetSpawnedActorInstance() end)
            releaseSpawner(a, valid(inst) and inst or nil)
        end
    end
end

local function tick()
    local w = getWorld()
    if not w then return end
    local wa = addrOf(w)
    if S.worldAddr == nil then
        S.worldAddr = wa
    elseif S.worldAddr ~= wa then
        -- mundo novo: tudo o que estava vivo morreu com o anterior (não toca em nada)
        S.worldAddr, S.tickets, S.lastVeh, S.pending, S.panel, S.native = wa, {}, nil, nil, nil, nil
        S.sel, S.secPress = nil, nil
        S.prompt, S.promptShown, S.swept = nil, false, false
    end
    if not getPlayer() then return end
    if isPaused() then return end
    db()
    migrateBodyshop()
    if not S.swept then
        S.swept = true
        try("spawners", sweepSpawners)
        if not S.sel then try("prévias", sweepPreviews) end
    end
    if #S.tickets > 0 then pumpTickets(vehicleSet()) end
    local ok = activeContext()
    if not ok then
        hidePrompt()
        cancelPending(nil)
        if S.native and S.native.applied then nativeDisable("fora do contexto") end
    else
        local p = getPlayer()
        local ppos = p and loc(p)
        local pv = playerVehicleNow(p)
        if pv then S.lastVeh = refOf(pv) end
        try("guardar", tickPending, pv)
        try("nativa", tickNative, ppos, os.time())
        try("aviso", tickPrompt, ppos, pv)
        try("painel", tickPanel, ppos)
    end
    if S.dirty then saveDb(false) end
end

local function setEnabled(on)
    on = on == true
    if S.enabled == on then return end
    S.enabled = on
    if not on then
        closeSelector("módulo desligado")
        closePanel()
        hidePrompt()
        cancelPending(nil)
        nativeDisable("módulo desligado")
        saveDb(true)
    end
    log(on and "ligado" or "desligado")
end

---------------------------------------------------------------------------
-- Calibração ao vivo e mapa
---------------------------------------------------------------------------
local function fmtPos(p, yaw)
    if yaw then return string.format("{ X = %d, Y = %d, Z = %d, Yaw = %d }", math.floor(p.X + 0.5),
        math.floor(p.Y + 0.5), math.floor(p.Z + 0.5), math.floor(yaw + 0.5)) end
    return string.format("{ X = %d, Y = %d, Z = %d }", math.floor(p.X + 0.5), math.floor(p.Y + 0.5), math.floor(p.Z + 0.5))
end

-- Só imprime (print vai para a resposta da ponte e para o log); nada é gravado.
local function markHere(id)
    local p = getPlayer()
    if not p then print("MarkHere: sem jogador"); return nil end
    local pp = loc(p)
    if not pp then print("MarkHere: posição ilegível"); return nil end
    local out = { id = id, player = pp, playerYaw = yawOf(p) }
    local lines = { string.format("-- %s (MarkHere %s)", tostring(id or "?"), os.date("%Y-%m-%d %H:%M")) }
    lines[#lines + 1] = "pos = " .. fmtPos(pp) .. ","
    local v = playerVehicleNow(p) or (S.lastVeh and lookup(vehicleSet(), S.lastVeh))
    if v and loc(v) and dist(loc(v), pp) < 3000 then
        out.car, out.carYaw = loc(v), yawOf(v)
        lines[#lines + 1] = "spawn = " .. fmtPos(out.car, out.carYaw) .. ",  -- carro a " ..
            string.format("%.1f m", dist(out.car, pp) / 100)
    else
        lines[#lines + 1] = "-- sem carro a menos de 30 m: pare um carro no ponto de saída e repita"
    end
    local g, d = L.nearestGarage(pp, garagesAvailable())
    if g then lines[#lines + 1] = string.format("-- garagem mais perto: %s a %.1f m", g.id, d / 100) end
    for _, l in ipairs(lines) do print(l); log("MarkHere: " .. l) end
    return out
end

local function shops()
    if not S.enabled then return {} end
    local out = {}
    for _, g in ipairs(CONFIG.GARAGES) do
        if g.enabled ~= false and g.verified == true and g.marker ~= false and type(g.pos) == "table" then
            out[#out + 1] = {
                id = "garage_" .. g.id, name = g.name,
                desc = T("Garagem: guarde e retire seus carros.", "Garage: store and retrieve your cars."),
                loc = { X = g.pos.X, Y = g.pos.Y, Z = g.pos.Z },
                rot = { Pitch = 0, Yaw = 0, Roll = 0 },
            }
        end
    end
    return out
end

---------------------------------------------------------------------------
-- API pública
---------------------------------------------------------------------------
local function safe(fn)
    return function(...)
        local ok, a, b = pcall(fn, ...)
        if ok then return a, b end
        log("ERRO na API: " .. tostring(a))
        return nil, tostring(a)
    end
end

_G.MafiaGarage = {
    Store = safe(store),
    Register = safe(register),
    Retrieve = safe(retrieve),
    Delete = safe(delete),
    List = function() local out = {}; for i, r in ipairs(db().cars) do out[i] = copy(r) end; return out end,
    Get = function(id) local r = findRecord(id); return r and copy(r) or nil end,
    RecordIdOf = function(v)
        if not valid(v) then return nil end
        local id = idOf(v)
        return (id and findRecord(id)) and id or nil
    end,
    DisplayName = displayName,
    ErrText = errText,
    IsEnabled = function() return S.enabled == true end,
    SetEnabled = setEnabled,
    OwnsKey = ownsKey,
    NearestGarage = function(pos)
        if not pos then local p = getPlayer(); pos = p and loc(p) end
        return L.nearestGarage(pos, garagesAvailable())
    end,
    OpenPanel = function(g) return try("OpenPanel", openPanel, g) end,
    -- Tela da garagem (CarSelector); cai no painel antigo sem o MafiaUI.
    Open = function(g) return try("Open", openGarageUI, g) end,
    CloseSelector = function(reason) return try("CloseSelector", closeSelector, reason or "API") end,
    Selector = function()
        local sel = S.sel
        if not sel then return { open = false } end
        return { open = true, garage = sel.garage, spot = sel.spot and copy(sel.spot) or nil,
                 previewId = sel.previewId, previewReady = sel.previewRef ~= nil, spawning = sel.ticket ~= nil }
    end,
    SweepPreviews = function() return try("SweepPreviews", sweepPreviews) end,
    PanelRows = function(g) g = garageById(g); return g and (try("PanelRows", panelRows, g)) or nil end,
    PanelSelect = function(row) return try("PanelSelect", panelSelect, row) end,
    Key = function() try("tecla", onKey) end,
    Tick = function() try("tick", tick) end,
    Save = function() return saveDb(true) end,
    Shops = shops,
    MarkHere = function(id) return try("MarkHere", markHere, id) end,
    Native = function()
        local n = S.native
        if not n then return { found = false } end
        local alive = nativeAlive()
        local st = { found = true, alive = alive, applied = n.applied, name = n.name, garage = n.garage }
        if alive then
            pcall(function() st.secondaryState = n.sec.CurrentInteractState end)
            pcall(function() st.primaryState = n.comp.PrimaryInteraction.CurrentInteractState end)
            pcall(function() st.uiSecondary = n.comp.InteractionUIState.SecondaryInteractionState end)
        end
        return st
    end,
    Config = CONFIG,
    State = S,
    JSON = JSON,
    _test = L,
}

---------------------------------------------------------------------------
-- Menu F12, tecla, gancho nativo, loop
---------------------------------------------------------------------------
local function registerMenu()
    local b = bus()
    if not (b and type(b.registerModule) == "function") then return false end
    local labels = {}
    for _, v in ipairs(CONFIG.CAPACITY_VALUES) do labels[v] = tostring(v) end
    return b.registerModule({
        id = CONFIG.MODULE_ID, name = CONFIG.NAME,
        isEnabled = function() return S.enabled == true end,
        setEnabled = setEnabled,
        options = {
            { id = "capacity", name = T("Vagas na garagem", "Garage slots"), kind = "choice",
                values = CONFIG.CAPACITY_VALUES, labels = labels,
                get = function() return CONFIG.CAPACITY end, set = function(v) CONFIG.CAPACITY = tonumber(v) or CONFIG.CAPACITY end },
            { id = "selector", name = T("Tela da garagem (estilo do jogo)", "Garage screen (game style)"), kind = "bool",
                get = function() return CONFIG.SELECTOR end,
                set = function(v) CONFIG.SELECTOR = v == true; if not CONFIG.SELECTOR then closeSelector("opção desligada") end end },
            { id = "preview", name = T("Prévia do carro na tela", "Car preview on the screen"), kind = "bool",
                get = function() return CONFIG.PREVIEW end,
                set = function(v) CONFIG.PREVIEW = v == true end },
            { id = "auto_exit", name = T("Descer do carro ao guardar", "Get out of the car when storing"), kind = "bool",
                get = function() return CONFIG.AUTO_EXIT end, set = function(v) CONFIG.AUTO_EXIT = v == true end },
            { id = "native_secondary", name = T("Tecla secundária na garagem do Enzo", "Secondary key at Enzo's garage"), kind = "bool",
                get = function() return CONFIG.NATIVE_SECONDARY end,
                set = function(v)
                    CONFIG.NATIVE_SECONDARY = v == true
                    if not CONFIG.NATIVE_SECONDARY then nativeDisable("opção desligada") end
                end },
            { id = "missions", name = T("Também nas missões", "Also during missions"), kind = "bool",
                get = function() return CONFIG.MISSIONS end, set = function(v) CONFIG.MISSIONS = v == true end },
        },
    })
end

-- Gancho em /Script (os ganchos de UFunction BP não disparam neste build). Registrado uma vez
-- por estado Lua; o despacho vai para a tabela atual (_G.MAFIAGARAGE_DISPATCH), então a recarga
-- por dofile troca o código sem duplicar o gancho. O callback só compara números.
local function registerEndHook()
    -- Soltar a tecla (toque x segurar na porta do Enzo). Falha aqui não derruba o resto: sem ele,
    -- a decisão vem pela espera (TAP_FALLBACK_MS).
    if not rawget(_G, "MAFIAGARAGE_hookEndRegistered") then
        local okE, errE = pcall(RegisterHook, P.hookEnd, function(self, itype)
            local okA, a = pcall(function() return self:get():GetAddress() end)
            if not okA or not a then return end
            local okT, t = pcall(function() return itype:get() end)
            local dsp = rawget(_G, "MAFIAGARAGE_DISPATCH")
            if type(dsp) == "table" and type(dsp.secondaryEnd) == "function" and dsp.wants(a) then
                ExecuteInGameThread(function() dsp.secondaryEnd(a, okT and t or nil) end)
            end
        end)
        if okE then _G.MAFIAGARAGE_hookEndRegistered = true; log("gancho de soltar a tecla registrado")
        else log("gancho de soltar a tecla falhou: " .. tostring(errE)) end
    end
end

local function registerHook()
    registerEndHook()
    -- v2 (28/11): despacha os tipos 0 e 1 (o gancho v1, que só passava o tipo 1, pode seguir
    -- registrado num estado Lua antigo; o despacho dele, "secondary", virou no-op).
    if rawget(_G, "MAFIAGARAGE_hookV2Registered") then return true end
    local ok, err = pcall(RegisterHook, P.hook, function(self, itype)
        local okT, t = pcall(function() return itype:get() end)
        if not okT or (t ~= 0 and t ~= 1) then return end
        local okA, a = pcall(function() return self:get():GetAddress() end)
        if not okA or not a then return end
        local dsp = rawget(_G, "MAFIAGARAGE_DISPATCH")
        if type(dsp) == "table" and type(dsp.started) == "function" and dsp.wants(a) then
            ExecuteInGameThread(function() dsp.started(a, t) end)
        end
    end)
    if not ok then log("gancho da tecla secundária falhou: " .. tostring(err)); return false end
    _G.MAFIAGARAGE_hookV2Registered = true
    _G.MAFIAGARAGE_hookRegistered = true
    log("gancho da tecla secundária registrado")
    return true
end

if not TEST_MODE then
    if registerMenu() then log("registrado no menu F12") end

    _G.MAFIAGARAGE_DISPATCH = {
        key = function() try("tecla", onKey) end,
        wants = function(a) return S.native ~= nil and S.native.compAddr == a end,
        secondary = function() end, -- gancho v1 (só tipo 1) de um estado antigo: o v2 trata
        started = function(a, t) try("interação", onNativeSecondary, a, t) end,
        secondaryEnd = function(a, t) try("secundária (soltar)", onNativeSecondaryEnd, a, t) end,
    }
    if not rawget(_G, "MAFIAGARAGE_keyRegistered") then
        local key = Key[CONFIG.KEY]
        if key == nil then
            log("tecla '" .. CONFIG.KEY .. "' desconhecida; usando G")
            CONFIG.KEY, key = "G", Key.G
        end
        _G.MAFIAGARAGE_keyRegistered = CONFIG.KEY
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local dsp = rawget(_G, "MAFIAGARAGE_DISPATCH")
                if type(dsp) == "table" and type(dsp.key) == "function" then dsp.key() end
            end)
        end)
    else
        -- a tecla registrada vale até reiniciar o jogo (não dá para desregistrar no UE4SS)
        CONFIG.KEY = tostring(_G.MAFIAGARAGE_keyRegistered)
    end
    registerHook()

    if rawget(_G, "MAFIAGARAGE_loop") then pcall(CancelDelayedAction, _G.MAFIAGARAGE_loop) end
    local gen = {}
    _G.MAFIAGARAGE_loopGen = gen
    local handle
    local registered = rawget(_G, "MFR") and rawget(_G, "MFR").modules and rawget(_G, "MFR").modules[CONFIG.MODULE_ID] ~= nil
    local hookRetryAt = os.time()
    handle = LoopInGameThreadWithDelay(CONFIG.TICK_MS, function()
        if _G.MAFIAGARAGE_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        if not registered then registered = registerMenu() == true end
        if not rawget(_G, "MAFIAGARAGE_hookV2Registered") and os.time() - hookRetryAt >= 10 then
            hookRetryAt = os.time(); registerHook()
        end
        try("tick", tick)
        return false
    end)
    _G.MAFIAGARAGE_loop = handle
else
    log("modo de teste: sem loop, tecla, gancho nem menu (use _G.MafiaGarage.Tick())")
end

log("carregado. Tecla " .. CONFIG.KEY .. " nas garagens; secundária nativa na garagem do Enzo.")
