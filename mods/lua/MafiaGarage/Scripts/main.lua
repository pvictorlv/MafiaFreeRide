-- MafiaGarage: garagem persistente, veículos do jogador e persistência no mundo (Módulo A da
-- economia, notes/ECONOMY_SPEC.md). Roda como módulo "garage" do MafiaFreeRide (mesmo estado Lua).
--
-- API _G.MafiaGarage (contrato com o MafiaEconomy):
--   Describe(vehicle) -> record | nil, err
--   Spawn(record, location, rotation, callback?) -> ticket | nil, err
--       Assíncrono (spawner do jogo, ~1-2 s; não completa com o jogo pausado). ticket =
--       { done=bool, vehicle=UObject|nil, err=string|nil, id=record.id }. callback(vehicle|nil, err)
--       roda no game thread quando termina. Revalide ticket.vehicle com IsValid antes de usar.
--   Store(vehicle) -> id | nil, err          guarda (some do mundo); precisa estar numa garagem
--   List() -> { record, ... }                cópias dos registros guardados
--   Retrieve(id, location?, callback?) -> ticket | nil, err
--   Own(vehicle, origin) -> record | nil, err   origin = "stolen" | "bought"
--   GetPlayerVehicle() -> vehicle | nil      atual (dirigindo) ou o último usado
--   IsOwned(vehicle), RecordOf(vehicle), UpdateRecord(vehicle) (relê o estado e grava),
--   Forget(vehicle|id, reason?) -> record|nil  esquece o carro (rua e garagem), grava e emite
--       vehicle_lost {id, record, reason} (padrão "sold"); o ator, se dado, perde as tags da garagem.
--       Também chamado pelo evento vehicle_sold {id, ...} do MafiaEconomy (idempotente).
--   WorldList(), NearestGarage(), OpenPanel(), Tick(), Config, State, SetEnabled(bool)
-- Eventos no _G.MFR: vehicle_owned {vehicle, record}, vehicle_stored {id, record},
--   vehicle_retrieved {vehicle, record}, vehicle_lost {id, record, reason},
--   vehicle_state_applied {vehicle, record} (estado salvo aplicado num carro recriado)
-- Tags de ator: "MafiaGarageVehicle" e "MafiaGarageId_<id>" (tráfego/polícia/dano não removem).
--
-- Regras de crash (AGENT_BRIEF): nada de FindAllOf/FindFirstOf; StaticFindObject só de /Script
-- (cache permanente); assets /Game por LoadAsset uma vez e fixados num ObjectLibrary no RootSet;
-- atores nunca guardados entre ticks (só endereço + nome, revalidados no conjunto vivo de
-- GetAllActorsOfClass); nenhum struct complexo montado à mão.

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
    MODULE_ID = "garage",
    NAME = T("Garagem e carros do jogador", "Garage and player cars"),
    START_ENABLED = true,
    TICK_MS = 1000,
    MISSIONS = false,              -- desligado em missões/jobs por padrão
    CAPACITY = 12,                 -- carros guardados (Store recusa acima disso)
    CAPACITY_VALUES = { 6, 12, 20, 40 },
    WORLD_LIMIT = 5,               -- carros do jogador na rua; acima disso o mais antigo vai p/ garagem
    WORLD_LIMIT_VALUES = { 0, 3, 5, 8, 10 },
    OWN_ON_DRIVE = true,           -- carro dirigido pelo jogador por OWN_DRIVE_SEC vira dele ("stolen")
    OWN_DRIVE_SEC = 3,

    -- Pontos de garagem. pos = onde o jogador fica (E abre o painel); spawn = onde o carro nasce.
    GARAGES = {
        {
            id = "san_celeste", name = T("Garagem de San Celeste", "San Celeste Garage"),
            -- pos: o ponto de início do Free Ride (praça); spawn: a estrada que passa 22 m abaixo,
            -- num ponto amostrado do LivingWorldSpline (sentido -125°). Ver notes/garage.md.
            pos = { X = -3989, Y = -55530, Z = 15910 },
            spawn = { X = -5871, Y = -54571, Z = 15424, Yaw = -125 },
        },
    },
    -- Lockup do Free Ride (DLC): só vira garagem se IsFreerideLockupUnlocked = true.
    LOCKUP = {
        id = "lockup", name = "Lockup (Porto Almaro)",
        pos = { X = -49717, Y = 150186, Z = 69 },
        spawn = { X = -49717, Y = 150586, Z = 69, Yaw = 0 },
    },
    GARAGE_RADIUS = 1200,          -- cm: jogador a até 12 m do ponto
    STORE_RADIUS = 3500,           -- cm: carro a até 35 m do ponto para guardar
    SPAWN_CLEARANCE = 400,         -- cm: outro veículo mais perto que isso ocupa o ponto

    -- Carros no mundo: virtuais (só registro) longe, recriados perto (o chão longe não carrega).
    MATERIALIZE_DIST = 15000,      -- 150 m
    VIRTUALIZE_DIST = 25000,       -- 250 m
    FALL_DROP = 3000,              -- caiu mais de 30 m abaixo da última posição boa: volta
    POSITION_UPDATE_SEC = 10,
    LIMIT_MOVE_MIN_DIST = 6000,    -- o excedente só é recolhido com o jogador a mais de 60 m
    SPAWN_TIMEOUT_SEC = 20,        -- tempo de jogo (não conta pausa)

    SAVE_MIN_INTERVAL_SEC = 2,
    SCHEMA = 1,

    MISSION_TAG_SUBSTRINGS = { "mission", "quest", "objective", "story", "cine", "scripted", "job",
        "activity", "chase", "plot", "checkpoint", "nocarjack", "invulner", "nodamage" },

    TAG = "MafiaGarageVehicle",
    ID_TAG_PREFIX = "MafiaGarageId_",
    SPAWNER_TAG = "MafiaGarageSpawner",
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

local function dist(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function dist2d(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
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
    subsystemLib = "/Script/Engine.Default__SubsystemBlueprintLibrary",
    missionSubsystem = "/Script/H13MissionSystem.H13MissionSubsystem",
    dataTableLib = "/Script/Engine.Default__DataTableFunctionLibrary",
    freerideJobLib = "/Game/Nero/Plotline/DLC/BPFL_FreerideJob.BPFL_FreerideJob_C",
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

local function cdo(path)
    local c = resolve(path)
    if not c then return nil end
    local ok, d = pcall(function() return c:GetCDO() end)
    if ok and usable(d) then return d end
    return nil
end

---------------------------------------------------------------------------
-- Modelos: classe do veículo -> spawner do jogo e nome amigável
---------------------------------------------------------------------------
local SPAWNERS = { -- /Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_<x>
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
-- Nomes que mudam com o idioma. O rec.name salvo fica em português (é dado); o painel
-- traduz na exibição com displayName().
local FRIENDLY_EN = { shubertsixtaxi = "Shubert Six (taxi)", winecart = "Wine Cart" }

-- "/Game/Nero/Vehicles/BoltModel1/BP_BoltModel1.BP_BoltModel1_C" -> "BoltModel1"
local function modelKey(classPath)
    local short = tostring(classPath):match("([^%.]+)$") or tostring(classPath)
    return (short:gsub("^BP_", ""):gsub("_C$", ""))
end

local function spawnerPathFor(classPath)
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

--- Nome do carro no idioma atual do jogo (o rec.name salvo fica em português).
---@param rec table|nil registro da garagem
---@return string
local function displayName(rec)
    if type(rec) ~= "table" then return T("carro", "car") end
    if type(rec.model) == "string" then return friendlyName(rec.model, true) end
    return rec.name or T("carro", "car")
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
-- Estado (herdado por dofile; nunca guarda UObject)
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIAGARAGE_S")
if type(S) ~= "table" or S.version ~= 1 then
    S = {
        version = 1,
        db = nil,           -- { schema, nextId, garage = {record...}, world = {entry...} }
        live = {},          -- [id] = { addr, name }  (ator materializado)
        tickets = {},       -- spawns em andamento
        lastVeh = nil,      -- { addr, name }
        drive = nil,        -- { addr, name, since }
        dirty = false, lastSave = 0, lastPosUpdate = 0,
        worldAddr = nil, swept = false,
        panel = nil,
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
CONFIG.WORLD_LIMIT = setting("world_limit", CONFIG.WORLD_LIMIT)
CONFIG.CAPACITY = setting("capacity", CONFIG.CAPACITY)
CONFIG.OWN_ON_DRIVE = setting("own_on_drive", CONFIG.OWN_ON_DRIVE)
CONFIG.MISSIONS = setting("missions", CONFIG.MISSIONS)

---------------------------------------------------------------------------
-- Persistência: MafiaFreeRide/economy/garage.json (nunca os saves do jogo)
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
-- janela de console): sem ela, grava ao lado do config.ini como economy_garage.json.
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
        savePathCache = dir .. "garage.json"
    else
        savePathCache = dir:gsub("economy/$", "") .. "economy_garage.json"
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

local function emptyDb() return { schema = CONFIG.SCHEMA, nextId = 1, garage = {}, world = {} } end

local function validDb(d)
    return type(d) == "table" and type(d.garage) == "table" and type(d.world) == "table"
        and type(d.nextId) == "number"
end

local function loadDb()
    local path = savePath()
    for _, p in ipairs({ path, path .. ".bak", path .. ".tmp" }) do
        local text = readFile(p)
        if text then
            local ok, d = pcall(JSON.decode, text)
            if ok and validDb(d) then
                if (d.schema or 0) > CONFIG.SCHEMA then
                    log("AVISO: " .. p .. " tem schema " .. tostring(d.schema) .. " (mais novo); lendo assim mesmo")
                end
                log(string.format("dados lidos de %s: %d na garagem, %d na rua", p, #d.garage, #d.world))
                return d
            end
            -- corrompido: guarda uma cópia e segue para o próximo candidato
            local bad = p .. ".corrupt-" .. os.date("%Y%m%d-%H%M%S")
            os.rename(p, bad)
            log("AVISO: " .. p .. " ilegível (" .. tostring(d) .. "); movido para " .. bad)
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

local function markDirty() S.dirty = true end

local function newId()
    local d = db()
    local id = string.format("v%d", d.nextId)
    d.nextId = d.nextId + 1
    return id
end

local function copy(t)
    if type(t) ~= "table" then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = copy(v) end
    return o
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

-- Conjunto vivo: endereço -> ator (só vale no passo atual).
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

local function rot(a)
    local ok, r = pcall(function() return a:K2_GetActorRotation() end)
    if ok and type(r) == "table" then return { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll } end
    return nil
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
    for _, t in ipairs(tagsOf(a)) do
        local id = t:match("^" .. CONFIG.ID_TAG_PREFIX .. "(.+)$")
        if id then return id end
    end
    return nil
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

local function eligibleTags(v)
    local tags = tagsOf(v)
    for _, t in ipairs(tags) do
        local l = t:lower()
        if t ~= CONFIG.TAG and not t:find(CONFIG.ID_TAG_PREFIX, 1, true) then
            for _, sub in ipairs(CONFIG.MISSION_TAG_SUBSTRINGS) do
                if l:find(sub, 1, true) then return false, "tag " .. t end
            end
        end
        if t == "MafiaVehicleDamageWreck" then return false, "carcaça" end
    end
    return true
end

---------------------------------------------------------------------------
-- Describe: estado serializável
---------------------------------------------------------------------------
local function getName(v, fn)
    local ok, r = pcall(function() return v[fn](v):ToString() end)
    if ok and type(r) == "string" and r ~= "None" and r ~= "" then return r end
    return nil
end

local function getNum(v, fn)
    local ok, r = pcall(function() return v[fn](v) end)
    if ok and type(r) == "number" then return r end
    return nil
end

local function bodyHealth(v)
    local hc = nil
    pcall(function() hc = v.H13Health end)
    if not valid(hc) then return nil, nil end
    local okh, h = pcall(function() return hc:GetHealth() end)
    local okm, m = pcall(function() return hc:GetMaxHealth() end)
    if okh and okm and type(h) == "number" and type(m) == "number" and m > 0 then return h, m end
    return nil, nil
end

local function describe(v)
    if not valid(v) then return nil, "veículo inválido" end
    local cls
    local okc = pcall(function() cls = v:GetClass():GetFullName() end)
    if not okc or type(cls) ~= "string" then return nil, "classe ilegível" end
    local classPath = cls:gsub("^%S+ ", "")
    local plate = nil
    pcall(function()
        local p = v:GetVehicleLicencePlateState()
        if type(p) == "table" then
            local c = p.LettersColor
            plate = { l1 = p.LetterId1, l2 = p.LetterId2, l3 = p.LetterId3, l4 = p.LetterId4 }
            if type(c) == "table" then plate.color = { R = c.R, G = c.G, B = c.B, A = c.A } end
        end
    end)
    local h, hmax = bodyHealth(v)
    local roof = nil
    pcall(function() local r = v:GetVehicleRoofState(); if type(r) == "boolean" then roof = r end end)
    local rec = {
        model = classPath,
        spawner = spawnerPathFor(classPath),
        name = friendlyName(classPath),
        vehicleId = getName(v, "GetVehicleId"),
        appearance = {
            exterior = getName(v, "GetExteriorColorName"),
            interior = getName(v, "GetInteriorColorName"),
            livery = getName(v, "GetLiveryName"),
            plate = plate,
            dirt = getNum(v, "GetVehicleDirt"),
            mud = getNum(v, "GetVehicleMud"),
            rust = getNum(v, "GetVehicleRust"),
            burn = getNum(v, "GetVehicleBurn"),
            wetness = getNum(v, "GetVehicleWetness"),
            roofCollapsed = roof,
        },
        health = (h and hmax) and (h / hmax) or nil,   -- H13Health / máximo (lataria; explosão zera)
        engineHealth = getNum(v, "GetHealthRatio"),      -- ratio do motor (fumaça < 0,5, fogo em 0)
        fuel = getNum(v, "GetFuelLevel"),                -- 0..1 do tanque (H13VehicleFuel)
        id = idOf(v),
    }
    return rec
end

---------------------------------------------------------------------------
-- Aplicar estado num veículo recém-criado
---------------------------------------------------------------------------
local function applyState(v, rec)
    local a = rec.appearance or {}
    local function call(label, fn) local ok, e = pcall(fn); if not ok then log("aplicar " .. label .. ": " .. tostring(e)) end end
    -- a pintura (livery) traz cores próprias: aplicar antes das cores (visto ao vivo)
    if a.livery then call("pintura", function() v:SetVehicleLiveryByName(FName(a.livery)) end) end
    if a.exterior then call("cor externa", function() v:SetVehicleExteriorColorByName(FName(a.exterior)) end) end
    if a.interior then call("cor interna", function() v:SetVehicleInteriorColorByName(FName(a.interior)) end) end
    if type(a.plate) == "table" and type(a.plate.l1) == "number" then
        call("placa", function()
            -- struct simples (4 int + FLinearColor), lido antes do jogo para confirmar o formato
            local cur = v:GetVehicleLicencePlateState()
            local col = a.plate.color or (type(cur) == "table" and cur.LettersColor) or { R = 0, G = 0, B = 0, A = 1 }
            v:SetVehicleLicencePlateState({
                LetterId1 = a.plate.l1, LetterId2 = a.plate.l2 or 0, LetterId3 = a.plate.l3 or 0,
                LetterId4 = a.plate.l4 or 0,
                LettersColor = { R = num(col.R, 0), G = num(col.G, 0), B = num(col.B, 0), A = num(col.A, 1) },
            })
        end)
    end
    if a.dirt then call("sujeira", function() v:SetVehicleDirt(a.dirt, true) end) end
    if a.mud then call("lama", function() v:SetVehicleMud(a.mud, true) end) end
    if a.rust then call("ferrugem", function() v:SetVehicleRust(a.rust) end) end
    if a.burn and a.burn > 0 then call("queima", function() v:SetVehicleBurn(a.burn) end) end
    if a.wetness then call("umidade", function() v:SetVehicleWetness(a.wetness, true) end) end
    if type(a.roofCollapsed) == "boolean" then
        call("capota", function()
            local cur = v:GetVehicleRoofState()
            if cur ~= a.roofCollapsed then v:SetVehicleRoofState(a.roofCollapsed, true) end
        end)
    end
    if rec.fuel then call("combustível", function() v:SetFuelLevel(rec.fuel) end) end
    if rec.engineHealth and rec.engineHealth < 0.999 then
        -- fiel ao salvo; o MafiaVehicleDamage rebaseia no evento vehicle_state_applied (não conta como dano)
        call("motor", function() v:SetHealthRatio(math.max(rec.engineHealth, 0), true) end)
    end
    if rec.health and rec.health < 0.999 then
        call("lataria", function()
            local hc = v.H13Health
            if not valid(hc) then return end
            local set = hc.HealthAttributeSet
            if not valid(set) then return end
            local m = hc:GetMaxHealth()
            if type(m) ~= "number" or m <= 0 then return end
            local val = math.max(rec.health, 0.05) * m
            local hs = set.Health
            hs.BaseValue = val
            hs.CurrentValue = val
        end)
    end
    -- pronto para dirigir
    call("destravar", function() v:BlockAllPlayerInteractions(false) end)
    call("motor na entrada", function() v.bStartEngineOnEntry = true end)
    -- só carro com id é "do jogador"; Spawn de um registro sem id (ex.: loja) cria um carro comum,
    -- que vira do jogador com Own(v, "bought")
    if rec.id then
        addTag(v, CONFIG.TAG)
        addTag(v, CONFIG.ID_TAG_PREFIX .. rec.id)
    end
end

---------------------------------------------------------------------------
-- Spawn (assíncrono pelo spawner do jogo; sem spawner, SpawnActor da classe)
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
    if t.callback then
        local ok, e = pcall(t.callback, vehicle, err)
        if not ok then log("callback de spawn falhou: " .. tostring(e)) end
    end
    if t.onDone then pcall(t.onDone, vehicle, err) end
end

local function spawnRecord(rec, location, rotation, callback)
    if type(rec) ~= "table" or type(rec.model) ~= "string" then return nil, "registro sem modelo" end
    if type(location) ~= "table" or type(location.X) ~= "number" then return nil, "posição inválida" end
    local world = getWorld()
    if not world then return nil, "sem mundo" end
    local r = { Pitch = 0, Yaw = num(rotation and rotation.Yaw, 0), Roll = 0 }
    local l = { X = location.X, Y = location.Y, Z = location.Z + 60 }
    local t = { rec = rec, done = false, id = rec.id, callback = callback, startedAt = gameTime(), loc = l, before = {} }
    for a in pairs(vehicleSet()) do t.before[a] = true end
    local spPath = rec.spawner or spawnerPathFor(rec.model)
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
        local cls = resolve(rec.model)
        if not cls then return nil, "classe do veículo não carregou: " .. rec.model end
        local ok, v = pcall(function() return world:SpawnActor(cls, l, r) end)
        if not ok or not valid(v) then return nil, "SpawnActor falhou" end
        t.kind = "direct"
        t.direct = refOf(v)
    end
    S.tickets[#S.tickets + 1] = t
    dbg(string.format("spawn %s (%s) em %.0f %.0f %.0f", rec.name or "?", t.kind, l.X, l.Y, l.Z))
    return t
end

local function findNewVehicle(set, t)
    local want = modelKey(t.rec.model)
    for a, v in pairs(set) do
        if not t.before[a] and not beingDestroyed(v) then
            local l = loc(v)
            if l and dist2d(l, t.loc) < 1000 then
                local ok, c = pcall(function() return v:GetClass():GetFName():ToString() end)
                if ok and c and modelKey(c) == want and not hasTag(v, CONFIG.TAG) and not hasTag(v, "MafiaTraffic") then return v end
            end
        end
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
            local sp = nil
            -- spawner não é veículo: guarda só o endereço/nome e pega pelo conjunto de spawners
            local w = getWorld()
            local spCls = static("/Script/Nero.NeroActorSpawner")
            if w and spCls and t.spawner then
                local out = {}
                pcall(function() UEHelpers.GetGameplayStatics():GetAllActorsOfClass(w, spCls, out) end)
                for i = 1, #out do
                    local a = out[i]; if a and a.get then a = a:get() end
                    if valid(a) and addrOf(a) == t.spawner.addr and fname(a) == t.spawner.name then sp = a; break end
                end
            end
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
            try("aplicar estado", applyState, v, t.rec)
            -- o MafiaVehicleDamage relê a saúde como nova base (senão a queda 1,0 -> salvo vira "batida")
            emit("vehicle_state_applied", { vehicle = v, record = copy(t.rec) })
            finishTicket(t, v, nil)
        end
        if not t.done then keep[#keep + 1] = t end
    end
    S.tickets = keep
end

---------------------------------------------------------------------------
-- Registros do jogador
---------------------------------------------------------------------------
local function findWorld(id)
    for i, e in ipairs(db().world) do if e.rec.id == id then return e, i end end
    return nil
end
local function findGarage(id)
    for i, r in ipairs(db().garage) do if r.id == id then return r, i end end
    return nil
end

local function liveVehicle(id, set)
    local ref = S.live[id]
    if not ref then return nil end
    return lookup(set or vehicleSet(), ref)
end

local function garagesAvailable()
    local list = {}
    for _, g in ipairs(CONFIG.GARAGES) do list[#list + 1] = g end
    if CONFIG.LOCKUP then
        local now = os.time()
        if not S.lockupAt or now - S.lockupAt > 30 then
            S.lockupAt = now
            S.lockupOpen = false
            local lib, p = cdo(P.freerideJobLib), getPlayer()
            if lib and p then
                local out = {}
                if pcall(function() lib:IsFreerideLockupUnlocked(p, out) end) then S.lockupOpen = out.bIsUnlocked == true end
            end
        end
        if S.lockupOpen then list[#list + 1] = CONFIG.LOCKUP end
    end
    return list
end

local function nearestGarage(pos, radius)
    if not pos then local p = getPlayer(); pos = p and loc(p) end
    if not pos then return nil end
    local best, bd = nil, math.huge
    for _, g in ipairs(garagesAvailable()) do
        local d = dist(pos, g.pos)
        if d < bd then best, bd = g, d end
    end
    if radius and bd > radius then return nil, bd end
    return best, bd
end

-- Ponto livre perto do spawn da garagem (desloca ao longo da rua se houver veículo)
local function freeSpawnPoint(g, set)
    local base = g.spawn or g.pos
    local yaw = math.rad(num(base.Yaw, 0))
    local rx, ry = math.cos(yaw), math.sin(yaw)
    for _, off in ipairs({ 0, 700, -700, 1400, -1400 }) do
        local p = { X = base.X + rx * off, Y = base.Y + ry * off, Z = base.Z }
        local busy = false
        for _, a in pairs(set) do
            local l = loc(a)
            if l and dist(l, p) < CONFIG.SPAWN_CLEARANCE then busy = true; break end
        end
        for _, t in ipairs(S.tickets) do if t.loc and dist(t.loc, p) < CONFIG.SPAWN_CLEARANCE then busy = true end end
        if not busy then return p, { Yaw = num(base.Yaw, 0) } end
    end
    return nil
end

local function rememberLive(id, v) S.live[id] = refOf(v) end

-- Excedente do limite de carros na rua vai para a garagem (nunca some sem registro).
local function enforceWorldLimit(set, ppos)
    local d = db()
    local limit = CONFIG.WORLD_LIMIT
    local guard = 0
    while #d.world > limit and guard < 20 do
        guard = guard + 1
        local pv = playerVehicleNow()
        local pva = pv and addrOf(pv)
        local oldest, oi = nil, nil
        for i, e in ipairs(d.world) do
            local ref = S.live[e.rec.id]
            local isPlayers = ref and pva and ref.addr == pva
            local v = ref and lookup(set, ref)
            local tooClose = v and ppos and loc(v) and dist(loc(v), ppos) < CONFIG.LIMIT_MOVE_MIN_DIST
            if not isPlayers and not tooClose and not e.wrecked then
                if not oldest or (e.lastUsed or 0) < (oldest.lastUsed or 0) then oldest, oi = e, i end
            end
        end
        if not oldest then break end
        local v = liveVehicle(oldest.rec.id, set)
        if #d.garage >= CONFIG.CAPACITY and oldest.rec.origin ~= "bought" then
            -- garagem cheia: carro roubado excedente deixa de ser do jogador (fica no mundo como
            -- carro comum, se estiver vivo). Comprado nunca é solto: vai para a garagem acima da
            -- capacidade. Registrado no log e no evento vehicle_lost.
            if v then
                pcall(function()
                    local t = v.Tags
                    for j = 1, #t do
                        local s = t[j]:ToString()
                        if s == CONFIG.TAG or s:find(CONFIG.ID_TAG_PREFIX, 1, true) == 1 then t[j] = FName("MafiaGarageReleased") end
                    end
                end)
            end
            S.live[oldest.rec.id] = nil
            table.remove(d.world, oi)
            log(string.format("limite de %d na rua e garagem cheia: %s (%s) deixou de ser seu", limit, oldest.rec.name, oldest.rec.id))
            emit("vehicle_lost", { id = oldest.rec.id, record = copy(oldest.rec), reason = "released" })
            markDirty()
            goto continue
        end
        if v then
            local fresh = describe(v)
            if fresh then fresh.id, fresh.origin, fresh.ownedAt = oldest.rec.id, oldest.rec.origin, oldest.rec.ownedAt; oldest.rec = fresh end
            destroyActor(v)
        end
        S.live[oldest.rec.id] = nil
        table.remove(d.world, oi)
        oldest.rec.storedAt = os.time()
        oldest.rec.impounded = true
        d.garage[#d.garage + 1] = oldest.rec
        log(string.format("limite de %d carros na rua: %s (%s) foi para a garagem", limit, oldest.rec.name, oldest.rec.id))
        emit("vehicle_stored", { id = oldest.rec.id, record = copy(oldest.rec), reason = "limit" })
        markDirty()
        ::continue::
    end
end

local function own(vehicle, origin)
    if not valid(vehicle) or not isVehicle(vehicle) then return nil, "veículo inválido" end
    origin = (origin == "bought") and "bought" or "stolen"
    local id = idOf(vehicle)
    if id and hasTag(vehicle, CONFIG.TAG) then
        local e = findWorld(id)
        if e then
            if origin == "bought" then e.rec.origin = "bought" end
            e.lastUsed = os.time()
            rememberLive(id, vehicle)
            return copy(e.rec)
        end
    end
    local ok, why = eligibleTags(vehicle)
    if not ok then return nil, "não elegível (" .. tostring(why) .. ")" end
    local rec, err = describe(vehicle)
    if not rec then return nil, err end
    rec.id = newId()
    rec.origin = origin
    rec.ownedAt = os.time()
    local traffic = rawget(_G, "MafiaTraffic")
    if type(traffic) == "table" and type(traffic.ReleaseVehicle) == "function" then pcall(traffic.ReleaseVehicle, vehicle) end
    addTag(vehicle, CONFIG.TAG)
    addTag(vehicle, CONFIG.ID_TAG_PREFIX .. rec.id)
    pcall(function() vehicle.bStartEngineOnEntry = true end)
    local d = db()
    d.world[#d.world + 1] = { rec = rec, loc = loc(vehicle), rot = rot(vehicle), lastUsed = os.time() }
    rememberLive(rec.id, vehicle)
    log(string.format("%s (%s) agora é do jogador (%s)", rec.name, rec.id, origin))
    emit("vehicle_owned", { vehicle = vehicle, record = copy(rec) })
    enforceWorldLimit(vehicleSet(), (function() local p = getPlayer(); return p and loc(p) end)())
    saveDb(true)
    return copy(rec)
end

local function store(vehicle)
    if not S.enabled then return nil, "garagem desligada" end
    if not valid(vehicle) or not isVehicle(vehicle) then return nil, "veículo inválido" end
    local p = getPlayer()
    local ppos = p and loc(p)
    local g = nearestGarage(ppos, CONFIG.GARAGE_RADIUS * 1.5)
    if not g then return nil, "o jogador não está numa garagem" end
    local vpos = loc(vehicle)
    if not vpos or dist(vpos, g.pos) > CONFIG.STORE_RADIUS then return nil, "o carro não está na garagem" end
    if isPlayerIn(vehicle) then return nil, "saia do carro primeiro" end
    if occupants(vehicle) > 0 then return nil, "há alguém no carro" end
    if hasTag(vehicle, "MafiaVehicleDamageWreck") or (num(getNum(vehicle, "GetVehicleBurn"), 0) > 0.3) then
        return nil, "carcaça não pode ser guardada"
    end
    local d = db()
    if #d.garage >= CONFIG.CAPACITY then return nil, string.format("garagem cheia (%d)", CONFIG.CAPACITY) end
    local id = idOf(vehicle)
    local entry, wi = nil, nil
    if id then entry, wi = findWorld(id) end
    if not entry then
        local r, err = own(vehicle, "stolen")
        if not r then return nil, err end
        id = r.id
        entry, wi = findWorld(id)
        if not entry then return nil, "registro perdido" end
    end
    local rec = describe(vehicle) or entry.rec
    rec.id, rec.origin, rec.ownedAt = id, entry.rec.origin, entry.rec.ownedAt
    rec.storedAt = os.time()
    rec.impounded = nil
    table.remove(d.world, wi)
    d.garage[#d.garage + 1] = rec
    S.live[id] = nil
    destroyActor(vehicle)
    saveDb(true)
    log(string.format("guardado: %s (%s) em %s", rec.name, id, g.name))
    emit("vehicle_stored", { id = id, record = copy(rec), garage = g.id })
    return id
end

local function retrieve(id, location, callback)
    if not S.enabled then return nil, "garagem desligada" end
    local rec, gi = findGarage(id)
    if not rec then return nil, "não está na garagem: " .. tostring(id) end
    local set = vehicleSet()
    local l, r = nil, nil
    if type(location) == "table" and type(location.X) == "number" then
        l, r = location, { Yaw = num(location.Yaw, 0) }
    else
        local g = nearestGarage(nil, CONFIG.GARAGE_RADIUS * 1.5)
        if not g then return nil, "o jogador não está numa garagem" end
        l, r = freeSpawnPoint(g, set)
        if not l then return nil, "a saída da garagem está ocupada" end
    end
    local d = db()
    table.remove(d.garage, gi)  -- sai da lista já (evita retirar duas vezes); volta se falhar
    local ticket, err = spawnRecord(rec, l, r, callback)
    if not ticket then
        table.insert(d.garage, gi, rec)
        return nil, err
    end
    ticket.onDone = function(v, e)
        if v then
            rec.storedAt, rec.impounded = nil, nil
            d.world[#d.world + 1] = { rec = rec, loc = loc(v) or l, rot = rot(v) or r, lastUsed = os.time() }
            rememberLive(rec.id, v)
            log(string.format("retirado: %s (%s)", rec.name, rec.id))
            emit("vehicle_retrieved", { vehicle = v, record = copy(rec) })
            enforceWorldLimit(vehicleSet(), nil)
        else
            d.garage[#d.garage + 1] = rec
            log(string.format("retirada de %s falhou (%s): continua na garagem", rec.name, tostring(e)))
        end
        saveDb(true)
    end
    return ticket
end

---------------------------------------------------------------------------
-- Painel da garagem (E perto do ponto). Usa _G.MafiaMenu.OpenPanel quando existir.
---------------------------------------------------------------------------
local function pct(x) return x and string.format("%d%%", math.floor(x * 100 + 0.5)) or "?" end

-- Os erros da API ficam em português (vão para o log e para outros mods); o painel traduz
-- na exibição com errText().
local ERR_EN = {
    ["garagem desligada"] = "garage is off",
    ["veículo inválido"] = "invalid vehicle",
    ["o jogador não está numa garagem"] = "you are not at a garage",
    ["o carro não está na garagem"] = "the car is not at the garage",
    ["saia do carro primeiro"] = "get out of the car first",
    ["há alguém no carro"] = "someone is in the car",
    ["carcaça não pode ser guardada"] = "a wreck cannot be stored",
    ["registro perdido"] = "record lost",
    ["a saída da garagem está ocupada"] = "the garage exit is blocked",
    ["registro sem modelo"] = "record has no model",
    ["posição inválida"] = "invalid position",
    ["sem mundo"] = "no world loaded",
    ["spawner não criado"] = "spawner not created",
    ["SpawnActor falhou"] = "SpawnActor failed",
}

--- Texto de um erro da API no idioma atual do jogo.
---@param err any erro devolvido por store/retrieve (em português)
---@return string
local function errText(err)
    err = tostring(err)
    local en = ERR_EN[err]
    if not en then
        local n = err:match("^garagem cheia %((%d+)%)$")
        if n then en = "garage full (" .. n .. ")" end
    end
    if not en then
        local rest = err:match("^não está na garagem: (.*)$")
        if rest then en = "not in the garage: " .. rest end
    end
    if not en then
        local rest = err:match("^classe do veículo não carregou: (.*)$")
        if rest then en = "vehicle class did not load: " .. rest end
    end
    return T(err, en or err)
end

local function panelRows()
    local rows = {}
    local set = vehicleSet()
    local g = nearestGarage(nil, CONFIG.GARAGE_RADIUS * 1.5)
    local d = db()
    -- carros perto para guardar: o atual/último do jogador e os dele na área
    local cand, seen = {}, {}
    local function addCand(v)
        local a = addrOf(v)
        if a and not seen[a] then seen[a] = true; cand[#cand + 1] = v end
    end
    local last = S.lastVeh and lookup(set, S.lastVeh)
    if last then addCand(last) end
    for _, e in ipairs(d.world) do local v = liveVehicle(e.rec.id, set); if v then addCand(v) end end
    for _, v in ipairs(cand) do
        local vp = loc(v)
        if g and vp and dist(vp, g.pos) <= CONFIG.STORE_RADIUS then
            local rec = describe(v)
            rows[#rows + 1] = { label = string.format(T("Guardar: %s", "Store: %s"), displayName(rec)),
                right = string.format("%d/%d", #d.garage, CONFIG.CAPACITY), enabled = #d.garage < CONFIG.CAPACITY,
                data = { action = "store", ref = refOf(v) } }
        end
    end
    for _, r in ipairs(d.garage) do
        rows[#rows + 1] = { label = string.format(T("Retirar: %s", "Retrieve: %s"), displayName(r)),
            right = string.format(T("motor %s  tanque %s%s", "engine %s  fuel %s%s"), pct(r.engineHealth), pct(r.fuel),
                r.impounded and T("  (rebocado)", "  (impounded)") or ""),
            enabled = true, data = { action = "retrieve", id = r.id } }
    end
    if #rows == 0 then rows[1] = { label = T("Garagem vazia", "Garage empty"), right = "", enabled = false, data = { action = "none" } } end
    return rows, g
end

local function panelSelect(row)
    local data = type(row) == "table" and (row.data or row) or nil
    if type(data) ~= "table" then return end
    -- logMsg fica em português (log); msg é o rodapé no idioma do jogo.
    local msg, logMsg, retrieving = nil, nil, false
    if data.action == "store" then
        local v = lookup(vehicleSet(), data.ref)
        if not v then
            logMsg, msg = "o carro não está mais aqui", T("o carro não está mais aqui", "the car is no longer here")
        else
            local id, err = store(v)
            if id then
                logMsg, msg = "Guardado", T("Guardado", "Stored")
            else
                logMsg = "Não deu: " .. tostring(err)
                msg = string.format(T("Não deu: %s", "Failed: %s"), errText(err))
            end
        end
    elseif data.action == "retrieve" then
        local t, err = retrieve(data.id)
        if t then
            retrieving = true
            logMsg, msg = "Retirando...", T("Retirando...", "Retrieving...")
        else
            logMsg = "Não deu: " .. tostring(err)
            msg = string.format(T("Não deu: %s", "Failed: %s"), errText(err))
        end
    end
    if logMsg then log("painel: " .. logMsg) end
    S.panelStatus = msg
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and S.panel then
        if retrieving and type(menu.ClosePanel) == "function" then
            pcall(menu.ClosePanel)
        elseif type(menu.UpdatePanel) == "function" then
            local rows, g = panelRows()
            pcall(menu.UpdatePanel, { id = "garage", rows = rows, footer = msg or false,
                title = g and string.format("%s  (%d/%d)", g.name, #db().garage, CONFIG.CAPACITY) or nil })
        end
    end
    return msg
end

local function openPanel()
    local rows, g = panelRows()
    if not g then return false, "longe da garagem" end
    local title = string.format("%s  (%d/%d)", g.name, #db().garage, CONFIG.CAPACITY)
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.OpenPanel) == "function" then
        local ok, opened, why = pcall(menu.OpenPanel, {
            id = "garage", title = title,
            subtitle = T("Enter: guardar ou retirar    Esc: fechar", "Enter: store or retrieve    Esc: close"),
            rows = rows,
            onSelect = function(row) try("painel", panelSelect, row) end,
            onClose = function() S.panel = nil end,
        })
        if ok and opened then S.panel = { garage = g.id }; return true end
        log("OpenPanel falhou: " .. tostring(ok and why or opened))
        return false, tostring(ok and why or opened)
    end
    -- Sem o painel genérico: lista no log (a API Store/Retrieve continua funcionando)
    log(title .. " (painel do menu indisponível):")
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

local function onInteractKey()
    local ok = activeContext()
    if not ok then return end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" and menu.IsOpen() then return end
    if type(menu) == "table" and type(menu.IsPanelOpen) == "function" and menu.IsPanelOpen() then return end
    if playerVehicleNow() then return end -- no carro o E é a saída do jogo
    if isPaused() then return end
    if not nearestGarage(nil, CONFIG.GARAGE_RADIUS) then return end
    openPanel()
end

---------------------------------------------------------------------------
-- Tick: carros no mundo (materializar / virtualizar), dono ao dirigir, painel
---------------------------------------------------------------------------
local function sweepPrevious(set)
    -- Estado Lua novo (ou mundo novo): readota os carros com a tag; duplicados e spawners somem.
    local d = db()
    local seenIds = {}
    for _, a in pairs(set) do
        if hasTag(a, CONFIG.TAG) and not beingDestroyed(a) then
            local id = idOf(a)
            if id and findGarage(id) then
                log("duplicado na garagem e na rua: " .. id .. " (destruído o da rua)")
                destroyActor(a)
            elseif id and seenIds[id] then
                destroyActor(a)
            elseif id then
                seenIds[id] = true
                local e = findWorld(id)
                if not e then
                    local rec = describe(a)
                    if rec then
                        rec.id, rec.origin, rec.ownedAt = id, "stolen", os.time()
                        d.world[#d.world + 1] = { rec = rec, loc = loc(a), rot = rot(a), lastUsed = os.time() }
                        markDirty()
                    end
                end
                rememberLive(id, a)
            end
        end
    end
    local w, spCls = getWorld(), static("/Script/Nero.NeroActorSpawner")
    if w and spCls then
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
end

local function virtualize(e, v, reason)
    local fresh = describe(v)
    if fresh then fresh.id, fresh.origin, fresh.ownedAt = e.rec.id, e.rec.origin, e.rec.ownedAt; e.rec = fresh end
    e.loc, e.rot = loc(v) or e.loc, rot(v) or e.rot
    S.live[e.rec.id] = nil
    destroyActor(v)
    dbg("virtualizado " .. e.rec.id .. " (" .. reason .. ")")
    markDirty()
end

local function tickWorld(set, ppos)
    local d = db()
    local now = os.time()
    local pv = playerVehicleNow()
    local pva = pv and addrOf(pv)
    local updatePos = now - (S.lastPosUpdate or 0) >= CONFIG.POSITION_UPDATE_SEC
    if updatePos then S.lastPosUpdate = now end
    local i = 1
    while i <= #d.world do
        local e = d.world[i]
        local id = e.rec.id
        local ref = S.live[id]
        local v = ref and lookup(set, ref)
        local removed = false
        if ref and not v then
            -- o ator sumiu sem passar por nós
            S.live[id] = nil
            if e.wrecked then
                table.remove(d.world, i); removed = true
                log(string.format("%s (%s) perdido: explodiu", e.rec.name, id))
                emit("vehicle_lost", { id = id, record = copy(e.rec), reason = "exploded" })
                markDirty()
            else
                log(string.format("%s (%s) saiu do mundo sem registro; fica na última posição", e.rec.name, id))
            end
        elseif v then
            local vp = loc(v)
            local isPlayers = pva and ref.addr == pva
            if isPlayers then e.lastUsed = now end
            if vp and e.loc and vp.Z < e.loc.Z - CONFIG.FALL_DROP and not isPlayers then
                log(string.format("%s (%s) caiu do mundo: volta para a última posição boa", e.rec.name, id))
                S.live[id] = nil
                destroyActor(v)
            elseif vp and not isPlayers and ppos and dist(vp, ppos) > CONFIG.VIRTUALIZE_DIST and not e.wrecked then
                virtualize(e, v, "longe")
            elseif vp and (updatePos or isPlayers) then
                local moved = not e.loc or dist(vp, e.loc) > 100
                if moved and (not ppos or dist(vp, ppos) < CONFIG.VIRTUALIZE_DIST) then
                    -- só guarda posição "boa": parado ou dirigido pelo jogador
                    e.loc, e.rot = vp, rot(v) or e.rot
                    markDirty()
                end
                if updatePos then
                    local h = getNum(v, "GetHealthRatio"); if h then e.rec.engineHealth = h end
                    local f = getNum(v, "GetFuelLevel"); if f then e.rec.fuel = f end
                end
            end
        elseif not e.wrecked and e.loc and ppos and dist(e.loc, ppos) < CONFIG.MATERIALIZE_DIST then
            local pending = false
            for _, t in ipairs(S.tickets) do if t.id == id then pending = true end end
            if not pending then
                local t = spawnRecord(e.rec, e.loc, e.rot)
                if t then
                    t.onDone = function(nv, err)
                        if nv then rememberLive(id, nv); dbg("materializado " .. id)
                        else log("recriar " .. id .. " falhou: " .. tostring(err)) end
                    end
                end
            end
        end
        if not removed then i = i + 1 end
    end
    enforceWorldLimit(set, ppos)
end

local function tickDrive(set)
    local pv = playerVehicleNow()
    if not pv then S.drive = nil; return end
    local ref = refOf(pv)
    S.lastVeh = ref
    if not CONFIG.OWN_ON_DRIVE then return end
    if hasTag(pv, CONFIG.TAG) then
        local id = idOf(pv)
        local e = id and findWorld(id)
        if e then e.lastUsed = os.time(); if not S.live[id] then rememberLive(id, pv) end end
        S.drive = nil
        return
    end
    local driving = false
    pcall(function() driving = pv:IsPlayerDriving() == true end)
    if not driving then S.drive = nil; return end
    if not S.drive or S.drive.addr ~= ref.addr then S.drive = { addr = ref.addr, name = ref.name, since = gameTime() }; return end
    if gameTime() - S.drive.since >= CONFIG.OWN_DRIVE_SEC then
        S.drive = nil
        local r, err = own(pv, "stolen")
        if not r then dbg("não virou do jogador: " .. tostring(err)) end
    end
end

local function tickPanel(ppos)
    if not S.panel then return end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.CurrentPanelId) == "function" and menu.CurrentPanelId() ~= "garage" then S.panel = nil; return end
    if not nearestGarage(ppos, CONFIG.GARAGE_RADIUS * 2) then closePanel() end
end

local function tick()
    local w = getWorld()
    if not w then return end
    local wa = addrOf(w)
    if S.worldAddr == nil then
        S.worldAddr = wa
    elseif S.worldAddr ~= wa then
        -- mundo novo: tudo o que estava vivo morreu com o anterior (não toca em nada)
        S.worldAddr, S.live, S.tickets, S.lastVeh, S.drive, S.panel = wa, {}, {}, nil, nil, nil
        S.swept = false
    end
    if not getPlayer() then return end
    if isPaused() then return end
    db()
    local set = vehicleSet()
    if not S.swept then S.swept = true; try("readotar", sweepPrevious, set) end
    pumpTickets(set)
    local ok = activeContext()
    if ok then
        local p = getPlayer()
        local ppos = p and loc(p)
        try("dirigir", tickDrive, set)
        try("mundo", tickWorld, set, ppos)
        try("painel", tickPanel, ppos)
    end
    if S.dirty then saveDb(false) end
end

local function setEnabled(on)
    on = on == true
    if S.enabled == on then return end
    S.enabled = on
    if not on then
        -- recolhe os carros vivos para o registro (voltam quando religar), fecha o painel
        closePanel()
        local set = vehicleSet()
        local pv = playerVehicleNow()
        for _, e in ipairs(db().world) do
            local v = liveVehicle(e.rec.id, set)
            if v and not (pv and addrOf(pv) == addrOf(v)) then virtualize(e, v, "desligado") end
        end
        saveDb(true)
    end
    log(on and "ligado" or "desligado")
end

---------------------------------------------------------------------------
-- Eventos do barramento
---------------------------------------------------------------------------
local function onCarStolen(data)
    if not S.enabled or type(data) ~= "table" then return end
    local v = data.vehicle
    if not valid(v) then return end
    local r, err = own(v, "stolen")
    if not r then dbg("car_stolen ignorado: " .. tostring(err)) end
end

local function onExploded(data)
    if type(data) ~= "table" or not valid(data.vehicle) then return end
    local v = data.vehicle
    if not hasTag(v, CONFIG.TAG) then return end
    local id = idOf(v)
    local e = id and findWorld(id)
    if e and not e.wrecked then
        e.wrecked = true
        e.rec.wrecked = true
        log(string.format("%s (%s) explodiu: vira carcaça (sai do registro quando sumir)", e.rec.name, id))
        markDirty()
    end
end

-- Esquece um carro (vendido/desmanchado): sai da rua e da garagem, sem recriar.
local function forget(target, reason)
    reason = type(reason) == "string" and reason or "sold"
    local id, v = nil, nil
    if type(target) == "string" then id = target
    elseif valid(target) then v = target; id = idOf(target) end
    if not id then return nil, "sem id da garagem" end
    local d = db()
    local rec = nil
    local e, wi = findWorld(id)
    if e then rec = e.rec; table.remove(d.world, wi) end
    local g, gi = findGarage(id)
    if g then rec = rec or g; table.remove(d.garage, gi) end
    -- spawn em andamento deste id: o carro que nascer não volta para o registro
    for _, t in ipairs(S.tickets) do
        if t.id == id then t.onDone = function(nv) if nv then destroyActor(nv) end end end
    end
    if not v then v = liveVehicle(id) end
    S.live[id] = nil
    if v then
        pcall(function()
            local tags = v.Tags
            for j = 1, #tags do
                local s = tags[j]:ToString()
                if s == CONFIG.TAG or s:find(CONFIG.ID_TAG_PREFIX, 1, true) == 1 then tags[j] = FName("MafiaGarageReleased") end
            end
        end)
    end
    if not rec then return nil, "não registrado: " .. id end
    saveDb(true)
    log(string.format("%s (%s) esquecido (%s)", rec.name or rec.model or "?", id, reason))
    emit("vehicle_lost", { id = id, record = copy(rec), reason = reason })
    return copy(rec)
end

local function onSold(data)
    if type(data) ~= "table" then return end
    local id = data.id
    if type(id) ~= "string" and type(data.record) == "table" then id = data.record.id end
    if type(id) ~= "string" and valid(data.vehicle) then id = idOf(data.vehicle) end
    if type(id) == "string" then forget(id, "sold") end
end

local b0 = bus()
if b0 and type(b0.on) == "function" then
    b0.on("car_stolen", "MafiaGarage", function(d) try("car_stolen", onCarStolen, d) end)
    b0.on("vehicle_exploded", "MafiaGarage", function(d) try("vehicle_exploded", onExploded, d) end)
    b0.on("vehicle_sold", "MafiaGarage", function(d) try("vehicle_sold", onSold, d) end)
end

---------------------------------------------------------------------------
-- API pública
---------------------------------------------------------------------------
local function playerVehicle()
    local pv = playerVehicleNow()
    if pv then return pv end
    if S.lastVeh then return lookup(vehicleSet(), S.lastVeh) end
    return nil
end

local function recordOf(v)
    if not valid(v) then return nil end
    local id = idOf(v)
    if not id then return nil end
    local e = findWorld(id)
    return e and copy(e.rec) or nil
end

local function updateRecord(v)
    if not valid(v) then return nil, "veículo inválido" end
    local id = idOf(v)
    local e = id and findWorld(id)
    if not e then return nil, "não é do jogador" end
    local fresh = describe(v)
    if not fresh then return nil, "ilegível" end
    fresh.id, fresh.origin, fresh.ownedAt = id, e.rec.origin, e.rec.ownedAt
    e.rec = fresh
    saveDb(true)
    return copy(fresh)
end

_G.MafiaGarage = {
    Describe = function(v) local ok, r, e = pcall(describe, v); if ok then return r, e end return nil, tostring(r) end,
    Spawn = function(rec, l, r, cb) local ok, t, e = pcall(spawnRecord, rec, l, r, cb); if ok then return t, e end return nil, tostring(t) end,
    Store = function(v) local ok, id, e = pcall(store, v); if ok then return id, e end return nil, tostring(id) end,
    List = function() local out = {}; for i, r in ipairs(db().garage) do out[i] = copy(r) end; return out end,
    WorldList = function() local out = {}; for i, e in ipairs(db().world) do out[i] = copy(e) end; return out end,
    Retrieve = function(id, l, cb) local ok, t, e = pcall(retrieve, id, l, cb); if ok then return t, e end return nil, tostring(t) end,
    Own = function(v, origin) local ok, r, e = pcall(own, v, origin); if ok then return r, e end return nil, tostring(r) end,
    GetPlayerVehicle = function() local ok, v = pcall(playerVehicle); if ok then return v end return nil end,
    IsOwned = function(v) return valid(v) and hasTag(v, CONFIG.TAG) and idOf(v) ~= nil and findWorld(idOf(v)) ~= nil end,
    RecordOf = recordOf,
    Forget = function(x, reason) local ok, r, e = pcall(forget, x, reason); if ok then return r, e end return nil, tostring(r) end,
    UpdateRecord = function(v) local ok, r, e = pcall(updateRecord, v); if ok then return r, e end return nil, tostring(r) end,
    NearestGarage = function(pos) local g, d = nearestGarage(pos); return g, d end,
    OpenPanel = function() return try("OpenPanel", openPanel) end,
    PanelSelect = function(row) return try("PanelSelect", panelSelect, row) end,
    PanelRows = function() return (try("PanelRows", panelRows)) end,
    Interact = function() try("E", onInteractKey) end,
    Tick = function() try("tick", tick) end,
    Save = function() return saveDb(true) end,
    SetEnabled = setEnabled,
    Config = CONFIG,
    State = S,
    JSON = JSON,
}

---------------------------------------------------------------------------
-- Menu F12, tecla E, loop
---------------------------------------------------------------------------
local function register()
    local b = bus()
    if not (b and type(b.registerModule) == "function") then return false end
    local function choice(id, name, key, values, suffix)
        local labels = {}
        for _, v in ipairs(values) do labels[v] = tostring(v) .. (suffix or "") end
        return { id = id, name = name, kind = "choice", values = values, labels = labels,
            get = function() return CONFIG[key] end, set = function(v) CONFIG[key] = v end }
    end
    return b.registerModule({
        id = CONFIG.MODULE_ID, name = CONFIG.NAME,
        isEnabled = function() return S.enabled == true end,
        setEnabled = setEnabled,
        options = {
            choice("world_limit", T("Carros seus na rua (limite)", "Your cars on the street (limit)"), "WORLD_LIMIT", CONFIG.WORLD_LIMIT_VALUES),
            choice("capacity", T("Vagas na garagem", "Garage slots"), "CAPACITY", CONFIG.CAPACITY_VALUES),
            { id = "own_on_drive", name = T("Carro dirigido vira seu", "Driven car becomes yours"), kind = "bool",
                get = function() return CONFIG.OWN_ON_DRIVE end, set = function(v) CONFIG.OWN_ON_DRIVE = v == true end },
            { id = "missions", name = T("Também nas missões", "Also during missions"), kind = "bool",
                get = function() return CONFIG.MISSIONS end, set = function(v) CONFIG.MISSIONS = v == true end },
        },
    })
end

if not TEST_MODE then
    if register() then log("registrado no menu F12") end

    _G.MAFIAGARAGE_DISPATCH = { interact = function() try("E", onInteractKey) end }
    if not rawget(_G, "MAFIAGARAGE_keyRegistered") then
        _G.MAFIAGARAGE_keyRegistered = true
        RegisterKeyBind(Key.E, function()
            ExecuteInGameThread(function()
                local dsp = rawget(_G, "MAFIAGARAGE_DISPATCH")
                if type(dsp) == "table" and type(dsp.interact) == "function" then dsp.interact() end
            end)
        end)
    end

    if rawget(_G, "MAFIAGARAGE_loop") then pcall(CancelDelayedAction, _G.MAFIAGARAGE_loop) end
    local gen = {}
    _G.MAFIAGARAGE_loopGen = gen
    local handle
    local registered = rawget(_G, "MFR") and rawget(_G, "MFR").modules and rawget(_G, "MFR").modules[CONFIG.MODULE_ID] ~= nil
    handle = LoopInGameThreadWithDelay(CONFIG.TICK_MS, function()
        if _G.MAFIAGARAGE_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        if not registered then registered = register() == true end
        try("tick", tick)
        return false
    end)
    _G.MAFIAGARAGE_loop = handle
else
    log("modo de teste: sem loop, tecla nem menu (use _G.MafiaGarage.Tick())")
end

log("carregado")
