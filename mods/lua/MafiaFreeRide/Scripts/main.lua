-- MafiaFreeRide: carrega os mods de Free Ride no MESMO estado Lua.
-- Cada mod do UE4SS tem um estado Lua próprio; juntos aqui, o roubo de carros enxerga a API
-- de fuga do combate a civis (_G.MCC_API). Os módulos são cópias geradas por
-- scripts/build-freeride.ps1 a partir de mods/lua/<Mod>/Scripts/main.lua (não editar aqui).

local MODULES = {
    "ui",              -- MafiaUI: fontes/cores/estilo nativo para os HUDs e menu (carrega primeiro)
    "civilian_combat", -- MafiaCivilianCombat: expõe _G.MCC_API (fuga em pânico)
    "ambient",         -- MafiaAmbient: puppets de cenário viram civis reais (usa MCC_API)
    "voice",           -- MafiaVoice: sons de reação e murmúrio (ouve MFR/Ambient)
    "car_theft",       -- MafiaCarTheft: usa _G.MCC_API.fleeFrom quando existe
    "traffic",         -- MafiaTraffic
    "police",          -- MafiaPolice: ouve crimes no barramento _G.MFR
    "pedestrians",     -- MafiaPedestrians: usa MCC_API (pânico), MafiaTraffic.State.samples e MafiaPolice
    "ai",              -- MafiaAI: reaquisição de agachado, busca na LKP e audição de tiros
    "allies",          -- MafiaAllies: aliados recrutáveis (gangue), follow/combate/carro
    "vehicle_damage",  -- MafiaVehicleDamage: fumaça, fogo, explosão e cadeia
    "world",           -- MafiaWorld: ciclo de dia e noite e clima dinâmico
    "economy",         -- MafiaEconomy: desmanche do Pasquali
    "map_markers",     -- MafiaMapMarkers: ícones das lojas no mapa nativo
    "bodyshop",        -- MafiaBodyshop: oficina de carroceria visual (pintura, interior, motor)
    "garage",          -- MafiaGarage: guardar/retirar carros nas garagens (depois do bodyshop: usa o visual dele)
    "interiors",       -- MafiaInteriors: abre interiores de missão no Free Ride (Data Layers + portas)
    "jobs",            -- MafiaJobs: entregas do Pasquale, modo táxi e ponto de táxi (antes do menu)
    "events",          -- MafiaEvents: eventos de rua (emboscada, assalto, briga, pedido de ajuda)
    "food",            -- MafiaFood: comida (cura) e bebida (embriaguez) em balcões de venda
    "menu",            -- MafiaMenu: menu F12 dos módulos registrados (por último)
}

local function log(msg)
    print("[MafiaFreeRide] " .. msg .. "\n")
end

-- UEHelpers.GetPlayerController() faz FindAllOf("PlayerController") a cada chamada, e GetPlayer()
-- e GetWorld() passam por ela. FindAllOf em código repetido já derrubou o jogo (crash das 18:46,
-- dentro de UObjectBase::IsA). Aqui a tabela do UEHelpers deste estado Lua é corrigida antes dos
-- módulos carregarem: o require deles recebe esta mesma tabela (package.loaded), e as funções
-- internas do UEHelpers que chamam GetWorld/GetPlayerController também passam a usar a versão
-- sem varredura. Caminho verificado ao vivo: GameEngine.GameViewport.World +
-- GameplayStatics:GetPlayerController/GetPlayerPawn(world, 0) devolvem o mesmo pawn do original.
local UEHelpers = require("UEHelpers")

local function isValid(obj)
    return obj ~= nil and type(obj) == "userdata" and obj.IsValid ~= nil and obj:IsValid()
end

local function safeGetWorld()
    local engine = UEHelpers.GetEngine() -- FindFirstOf("Engine") só quando o cache está inválido
    if not isValid(engine) then return CreateInvalidObject() end
    local viewport = engine.GameViewport
    if not isValid(viewport) then return CreateInvalidObject() end
    local world = viewport.World
    if not isValid(world) then return CreateInvalidObject() end
    return world
end

local function safeGetPlayerController()
    local world = safeGetWorld()
    if not isValid(world) then return CreateInvalidObject() end
    local pc = UEHelpers.GetGameplayStatics():GetPlayerController(world, 0)
    if not isValid(pc) then return CreateInvalidObject() end
    return pc
end

local function safeGetPlayer()
    local world = safeGetWorld()
    if not isValid(world) then return CreateInvalidObject() end
    local pawn = UEHelpers.GetGameplayStatics():GetPlayerPawn(world, 0)
    if not isValid(pawn) then return CreateInvalidObject() end
    return pawn
end

UEHelpers.GetWorld = safeGetWorld
UEHelpers.GetPlayerController = safeGetPlayerController
UEHelpers.GetPlayer = safeGetPlayer

-- Barramento de eventos entre os módulos (mesmo estado Lua). Quem emite não depende de quem ouve.
-- Eventos combinados (data = tabela):
--   crime: civilian_killed {victim, cause="shot"|"runover"|..., location}
--          shots_fired {location}            car_stolen {vehicle, driver|nil, location}
--          civilian_threatened {victim, location} (arma apontada)
-- Os ouvintes rodam dentro de pcall: um ouvinte com erro não derruba quem emitiu.
-- Preservado entre recargas para não perder inscrições de módulos já carregados.
_G.MFR = rawget(_G, "MFR") or { listeners = {} }
function _G.MFR.on(event, owner, fn)
    local list = _G.MFR.listeners[event] or {}
    _G.MFR.listeners[event] = list
    list[owner] = fn -- uma inscrição por dono: recarregar um módulo substitui a anterior
end
function _G.MFR.emit(event, data)
    for owner, fn in pairs(_G.MFR.listeners[event] or {}) do
        local ok, err = pcall(fn, data)
        if not ok then print(string.format("[MafiaFreeRide] ouvinte %s de %s falhou: %s\n", owner, event, tostring(err))) end
    end
end

---------------------------------------------------------------------------
-- Idioma dos textos dos mods: segue o idioma do jogo. "pt" quando o jogo está em português
-- (pt, pt-BR, pt-PT), "en" para qualquer outro idioma. Lido de
-- KismetInternationalizationLibrary:GetCurrentLanguage, com cache de 10 s.
--
-- O idioma do boot NÃO é o do jogo: no carregamento dos mods o motor ainda está na cultura do
-- Windows, e o jogo só aplica o idioma dele depois (visto no build 24975580: "pt" às 11:12:20 no
-- carregamento, "en" às 11:13:20). Por isso:
--   * MFR.text(pt, en) (usado pelo T de cada módulo) grava cada par num dicionário;
--   * quando o idioma efetivo muda, relocalize() troca os textos já montados: nomes, opções e
--     rótulos do menu F12 (MFR.modules) e os campos de tabelas registradas com
--     MFR.trackLocalized(tabela, pularChaves); depois atualiza o menu e emite "language_changed";
--   * um loop de 10 s confere o idioma mesmo sem ninguém chamar T.
-- A troca é por valor, então cada texto precisa de uma tradução única entre os módulos do bundle
-- (conferido por tests/i18n_pairs_check.py no CI).
-- MFR.langOverride ("pt"/"en") força um idioma, para testes pela ponte; trocar também relocaliza.
---------------------------------------------------------------------------
local LANG_REFRESH_S = 10
local langCache, langCheckedAt, langEffective = nil, -math.huge, nil
_G.MFR.i18n = rawget(_G.MFR, "i18n") or { toEn = {}, toPt = {}, tracked = {} }
local I18N = _G.MFR.i18n
I18N.tracked = {} -- recarga do bundle: os módulos registram de novo as tabelas novas

local function detectLanguage()
    local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
    if not lib or not lib:IsValid() then return nil end
    local ok, value = pcall(function() return lib:GetCurrentLanguage():ToString() end)
    if not ok or type(value) ~= "string" or value == "" then return nil end
    return value:lower():match("^pt") and "pt" or "en"
end

--- Texto do par no idioma pedido; strings fora do dicionário voltam sem mudança.
local function swapText(s, lang)
    if type(s) ~= "string" then return s end
    if lang == "pt" then return I18N.toPt[s] or s end
    return I18N.toEn[s] or s
end

local function relocalize(lang)
    local defs, fields = 0, 0
    for _, def in pairs(_G.MFR.modules or {}) do
        if type(def) == "table" then
            def.name = swapText(def.name, lang)
            if type(def.help) == "string" then def.help = swapText(def.help, lang) end
            for _, opt in ipairs(type(def.options) == "table" and def.options or {}) do
                if type(opt) == "table" then
                    opt.name = swapText(opt.name, lang)
                    if type(opt.help) == "string" then opt.help = swapText(opt.help, lang) end
                    if type(opt.labels) == "table" then
                        for k, v in pairs(opt.labels) do opt.labels[k] = swapText(v, lang) end
                    end
                end
            end
            defs = defs + 1
        end
    end
    for _, pos in ipairs(I18N.tracked) do
        local t, k = pos[1], pos[2]
        if type(t) == "table" and type(t[k]) == "string" then
            t[k] = swapText(t[k], lang)
            fields = fields + 1
        end
    end
    print(string.format("[MafiaFreeRide] textos relocalizados para %s: %d módulos, %d campos\n",
        lang, defs, fields))
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.Refresh) == "function" then pcall(menu.Refresh) end
    _G.MFR.emit("language_changed", { lang = lang })
end

function _G.MFR.lang()
    local forced = _G.MFR.langOverride
    local lang
    if forced == "pt" or forced == "en" then
        lang = forced
    else
        local now = os.clock()
        if langCache == nil or now - langCheckedAt >= LANG_REFRESH_S then
            langCheckedAt = now
            local detected = detectLanguage()
            if detected and detected ~= langCache then
                print(string.format("[MafiaFreeRide] idioma do jogo: %s\n", detected))
            end
            langCache = detected or langCache or "en"
        end
        lang = langCache
    end
    if langEffective ~= nil and lang ~= langEffective then
        langEffective = lang -- antes de relocalizar: T chamado lá dentro já vê o idioma novo
        local ok, err = pcall(relocalize, lang)
        if not ok then print("[MafiaFreeRide] ERRO ao relocalizar: " .. tostring(err) .. "\n") end
    end
    langEffective = lang
    return lang
end

--- Grava o par e devolve o texto do idioma atual. É o que o T(pt, en) de cada módulo chama.
---@param pt string
---@param en string
---@return string
function _G.MFR.text(pt, en)
    if type(pt) == "string" and type(en) == "string" and pt ~= en then
        I18N.toEn[pt] = en
        I18N.toPt[en] = pt
    end
    return _G.MFR.lang() == "pt" and pt or en
end

--- Registra os campos de texto já traduzidos de uma tabela (CONFIG) para trocar de idioma
--- junto com o jogo. Só entram strings que vieram de um par do T; chaves em skipKeys (ids que
--- coincidem com um texto, como o name das placas do Bodyshop) ficam de fora.
---@param tbl table
---@param skipKeys table|nil conjunto { [chave] = true }
---@return integer campos registrados
function _G.MFR.trackLocalized(tbl, skipKeys)
    if type(tbl) ~= "table" then return 0 end
    skipKeys = type(skipKeys) == "table" and skipKeys or {}
    local seen, count = {}, 0
    local function walk(t, depth)
        if seen[t] or depth > 6 then return end
        seen[t] = true
        for k, v in pairs(t) do
            if type(v) == "string" then
                if not skipKeys[k] and (I18N.toEn[v] or I18N.toPt[v]) then
                    I18N.tracked[#I18N.tracked + 1] = { t, k }
                    count = count + 1
                end
            elseif type(v) == "table" then
                walk(v, depth + 1)
            end
        end
    end
    walk(tbl, 0)
    return count
end

local function scriptDir()
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return src:match("^(.*[/\\])") or "./"
end

local dir = scriptDir()

---------------------------------------------------------------------------
-- config.ini (MafiaFreeRide/config.ini): uma seção por id de módulo, "chave = valor", UTF-8.
-- Carregado ANTES dos módulos: cada um lê o estado inicial com MFR.getSetting.
-- Gravação: arquivo .tmp completo, depois troca (config.ini -> .bak, .tmp -> config.ini, apaga .bak).
-- No Windows os.rename não sobrescreve, daí o .bak. Se o jogo cair no meio da troca, a leitura
-- usa config.ini, senão .bak (versão anterior completa), senão .tmp.
---------------------------------------------------------------------------
local CONFIG_PATH = (dir:gsub("[/\\][Ss]cripts[/\\]$", "/")) .. "config.ini"
local MFR = _G.MFR
MFR.configPath = CONFIG_PATH
MFR.config = MFR.config or {}      -- [secao][chave] = texto
MFR.modules = MFR.modules or {}    -- [id] = def (registerModule)
MFR.moduleOrder = MFR.moduleOrder or {}

local function trim(x) return (x:gsub("^%s+", ""):gsub("%s+$", "")) end

local function parseIni(text)
    local cfg, section = {}, nil
    text = text:gsub("^\239\187\191", "") -- BOM UTF-8
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        line = trim(line)
        if line ~= "" and not line:match("^[;#]") then
            local sec = line:match("^%[(.-)%]$")
            if sec then
                section = trim(sec)
                cfg[section] = cfg[section] or {}
            elseif section then
                local k, v = line:match("^([^=]+)=(.*)$")
                if k then cfg[section][trim(k)] = trim(v) end
            end
        end
    end
    return cfg
end
MFR.parseIni = parseIni

local function readFile(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
end

function MFR.loadConfig()
    for _, p in ipairs({ CONFIG_PATH, CONFIG_PATH .. ".bak", CONFIG_PATH .. ".tmp" }) do
        local text = readFile(p)
        if text then
            local ok, cfg = pcall(parseIni, text)
            if ok then
                MFR.config = cfg
                log("config lida de " .. p)
                return true
            end
            log("config ilegível em " .. p .. ": " .. tostring(cfg))
        end
    end
    MFR.config = {}
    log("sem config.ini: usando os padrões dos módulos")
    return false
end

local function toText(v)
    if type(v) == "boolean" then return v and "true" or "false" end
    return (tostring(v):gsub("[\r\n]", " "))
end

local function sortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

function MFR.saveConfig()
    local out = { "; MafiaFreeRide: gravado pelo menu de mods (F12). Pode editar com o jogo fechado.", "" }
    for _, sec in ipairs(sortedKeys(MFR.config)) do
        out[#out + 1] = "[" .. sec .. "]"
        for _, k in ipairs(sortedKeys(MFR.config[sec])) do
            out[#out + 1] = k .. " = " .. MFR.config[sec][k]
        end
        out[#out + 1] = ""
    end
    local text = table.concat(out, "\r\n")
    local tmp, bak = CONFIG_PATH .. ".tmp", CONFIG_PATH .. ".bak"
    local f, err = io.open(tmp, "wb")
    if not f then log("ERRO ao gravar " .. tmp .. ": " .. tostring(err)); return false end
    local okw, werr = f:write(text)
    f:close()
    if not okw then log("ERRO ao gravar " .. tmp .. ": " .. tostring(werr)); os.remove(tmp); return false end
    os.remove(bak)
    local hadOld = os.rename(CONFIG_PATH, bak)
    local okr, rerr = os.rename(tmp, CONFIG_PATH)
    if not okr then
        if hadOld then os.rename(bak, CONFIG_PATH) end
        log("ERRO ao trocar config.ini: " .. tostring(rerr))
        return false
    end
    if hadOld then os.remove(bak) end
    return true
end

-- Valor tipado pelo default: boolean aceita true/false/1/0/on/off/yes/no; number usa tonumber.
function MFR.getSetting(moduleId, key, default)
    local sec = MFR.config[moduleId]
    local raw = sec and sec[key]
    if raw == nil then return default end
    if type(default) == "boolean" then
        local l = raw:lower()
        if l == "true" or l == "1" or l == "on" or l == "yes" then return true end
        if l == "false" or l == "0" or l == "off" or l == "no" then return false end
        return default
    elseif type(default) == "number" then
        return tonumber(raw) or default
    end
    return raw
end

function MFR.setSetting(moduleId, key, value)
    MFR.config[moduleId] = MFR.config[moduleId] or {}
    MFR.config[moduleId][key] = toText(value)
    return MFR.saveConfig()
end

-- def = { id, name, isEnabled=fn, setEnabled=fn(bool),
--         options = { {id, name, kind="bool"|"choice", values={...}, labels={[v]=texto}?, get=fn, set=fn(v)} } }
-- Registrar de novo o mesmo id substitui (recarga), mantendo a posição na lista.
function MFR.registerModule(def)
    if type(def) ~= "table" or type(def.id) ~= "string" or type(def.isEnabled) ~= "function"
        or type(def.setEnabled) ~= "function" then
        log("registerModule: definição inválida (precisa de id, isEnabled, setEnabled)")
        return false
    end
    def.name = def.name or def.id
    def.options = type(def.options) == "table" and def.options or {}
    if not MFR.modules[def.id] then MFR.moduleOrder[#MFR.moduleOrder + 1] = def.id end
    MFR.modules[def.id] = def
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.Refresh) == "function" then pcall(menu.Refresh) end
    return true
end

function MFR.getModules()
    local list = {}
    for _, id in ipairs(MFR.moduleOrder) do
        if MFR.modules[id] then list[#list + 1] = MFR.modules[id] end
    end
    return list
end

-- Usados pelo menu: aplicam no módulo (em pcall) e só gravam se aplicou. Retornam ok, gravou | erro.
function MFR.setModuleEnabled(moduleId, value)
    local def = MFR.modules[moduleId]
    if not def then return false, "módulo desconhecido" end
    value = value == true
    local ok, err = pcall(def.setEnabled, value)
    if not ok then log("ERRO em " .. moduleId .. ".setEnabled: " .. tostring(err)); return false, err end
    local saved = MFR.setSetting(moduleId, "enabled", value)
    log(string.format("%s: %s", def.name, value and "ligado" or "desligado"))
    return true, saved
end

function MFR.setModuleOption(moduleId, optionId, value)
    local def = MFR.modules[moduleId]
    if not def then return false, "módulo desconhecido" end
    for _, opt in ipairs(def.options) do
        if opt.id == optionId then
            local ok, err = pcall(opt.set, value)
            if not ok then log("ERRO em " .. moduleId .. "." .. optionId .. ": " .. tostring(err)); return false, err end
            local saved = MFR.setSetting(moduleId, optionId, value)
            log(string.format("%s / %s = %s", def.name, opt.name or opt.id, toText(value)))
            return true, saved
        end
    end
    return false, "opção desconhecida"
end

MFR.loadConfig()

-- Ponte de desenvolvimento: carregada só quando o arquivo de flag existe no workspace.
-- Default do release "nativo" = DESLIGADA; para testar, crie bridge/devtools.on.
-- Quando ligada, o comportamento é o antigo (canais u..z neste estado Lua).
-- A raiz do workspace vem de MAFIA_MODDING_ROOT; sem ela, o caminho do workspace do autor. Num PC
-- de jogador a flag não existe e a ponte fica desligada.
local DEV_ROOT = ((os.getenv("MAFIA_MODDING_ROOT") or "E:/MafiaTOC-Modding"):gsub("\\", "/"))
local DEV_BRIDGE = DEV_ROOT .. "/mods/lua/MafiaDevTools/Scripts/bridge.lua"
local DEV_FLAG = DEV_ROOT .. "/bridge/devtools.on"

local function fileExists(p)
    local f = io.open(p, "r")
    if not f then return false end
    f:close()
    return true
end

if fileExists(DEV_FLAG) then
    if fileExists(DEV_BRIDGE) then
        _G.BRIDGE_CHANNELS = { "u", "v", "w", "x", "y", "z" }
        local ok, err = pcall(dofile, DEV_BRIDGE)
        log(ok and ("ponte de dev ligada (flag " .. DEV_FLAG .. ", canais u..z)")
            or ("ponte de dev falhou: " .. tostring(err)))
    else
        log("ponte de dev ligada pela flag, mas o script não existe: " .. DEV_BRIDGE)
    end
else
    log("ponte de dev desligada (crie " .. DEV_FLAG .. " para ligar nos testes)")
end

for _, name in ipairs(MODULES) do
    local ok, err = pcall(dofile, dir .. name .. ".lua")
    if ok then
        log(name .. " carregado")
    else
        log("ERRO ao carregar " .. name .. ": " .. tostring(err))
    end
end

-- Confere o idioma a cada 10 s: o jogo aplica o idioma dele depois do carregamento dos mods, e a
-- troca (relocalize) precisa acontecer mesmo que nenhum módulo chame T. Recarga cancela o anterior.
do
    if _G.MFR_langLoop then pcall(CancelDelayedAction, _G.MFR_langLoop) end
    local gen = {}
    _G.MFR_langLoopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(LANG_REFRESH_S * 1000, function()
        if _G.MFR_langLoopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        pcall(_G.MFR.lang)
        return false
    end)
    _G.MFR_langLoop = handle
end
