-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaVoice/Scripts/main.lua. Não editar.
-- MafiaVoice: sons de reação e murmúrio ambiente para civis e puppets.
--
-- Fonte de áudio: eventos Wwise/AkAudio do próprio jogo, postados por
-- UKismetSystemLibrary? Não: por AkGameplayStatics (CDO nativo), o mesmo caminho verificado no
-- MafiaWorld (PostEventAtLocation; fallback SpawnAkComponentAtLocation). LoadAsset exige o
-- caminho completo do pacote + "." + nome do asset; os eventos carregados são fixados no RootSet
-- para não serem coletados (pinObject/_G.MAFIAVOICE_PIN).
--
-- Entradas (barramento _G.MFR, uma inscrição por dono):
--   civilian_killed    (MCC)  -> voz de morte no local/gênero da vítima (todos os civis)
--   civilian_threatened(MCC)  -> voz de medo (panicrun se carregar; senão paniccower)
--   puppet_hit         (Ambient, começo de promoção de morte) -> dor/impacto curto
--   puppet_fled        (Ambient, promoção de fuga/fallback)  -> medo
--   puppet_downed      (Ambient, fallback de morte sem civil real) -> morte
--   shots_fired        (MCC)  -> apenas marca combate recente para o murmúrio
--
-- O payload dos eventos de puppet é só tabela (location/gender/path), sem UObject. Os eventos
-- do MCC trazem a vítima como UObject: o listener extrai caminho/gênero/local IMEDIATAMENTE e
-- enfileira apenas strings/números (nunca guarda a vítima).
--
-- Murmúrio: a cada 25-40 s, com MCC ativo e sem tiro/grito recente, escolhe um civil/puppet a
-- <=25 m e toca uma fala de mercado no ponto dele. Se as falas de mercado não carregarem
-- (pakchunk400 pode não estar no Free Ride), ativa o loop EMT_Amb_ConversationGroup_Small_*
-- (Start ao entrar no raio, Stop ao sair/desligar). Reações só tocam a <=40 m.
--
-- Nada de K2_GetComponentsByClass(nil), FindAllOf em tick ou memória crua; atores vêm de
-- GetAllActorsOfClass e todo UObject passa por valid/alive + pcall.

local TAG = "[MafiaVoice] "
local MODULE_ID = "voice"
local STATE_VERSION = 1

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

local function log(msg)
    print(TAG .. tostring(msg) .. "\n")
end

---------------------------------------------------------------------------
-- Configuração
---------------------------------------------------------------------------
local SYSTEMIC_PREFIX = "/Game/Nero/WwiseAudio/Events/Lexicon/DIALOG_SYSTEMIC/"
local WALLA_DIR = "/Game/Nero/WwiseAudio/Events/Emitters/Emitters_World/World/Emitters_HumanActivity/Human_Activity/Voices/GroupConversation/"

local function systemic(rel)
    local name = rel:match("([^/]+)$") or rel
    return SYSTEMIC_PREFIX .. rel .. "." .. name
end

local function walla(name)
    return WALLA_DIR .. name .. "." .. name
end

local CONFIG = {
    ModuleId = MODULE_ID,
    StartEnabled = true,

    Reactions = true,                  -- opção F12 reactions
    Murmur = true,                     -- opção F12 murmur
    Logs = false,                      -- opção F12 logs

    UpdateIntervalMs = 500,
    MaxReactionDistance = 4000,        -- cm (~40 m)
    MaxMurmurDistance = 2500,          -- cm (~25 m)
    MurmurLoopExitDistance = 3000,     -- cm para parar o loop walla (~30 m)
    GlobalShoutCooldownSec = 1.0,      -- no máximo ~1 grito por segundo
    ActorCooldownSec = 4.0,            -- por ator/kind (3-5 s)
    PendingMaxAgeSec = 3,
    MaxPending = 8,

    MurmurIntervalMin = 25,
    MurmurIntervalMax = 40,
    MurmurCombatQuietSec = 10,

    CivClass = "/Script/Nero.NeroCivilianCharacter",

    -- Assets exatos (eventos AkAudioEvent) por gênero. O primeiro que carregar é usado; a
    -- escolha entre variantes é aleatória dentro da lista.
    Death = {
        male = {
            "death/vo_town_male_1_death_010",
            "death/vo_town_male_2_death_010",
            "death/vo_rural_male_1_death_010",
        },
        female = {
            "death/vo_town_female_1_death_010",
            "death/vo_town_female_2_death_010",
            "death/vo_rural_female_1_death_010",
        },
    },
    Panic = {
        male = {
            "paniccower/vo_town_male_1_paniccower_010",
            "paniccower/vo_town_male_2_paniccower_010",
        },
        female = {
            "paniccower/vo_town_female_1_paniccower_010",
            "paniccower/vo_town_female_2_paniccower_010",
        },
    },
    PanicRun = {
        male = { "panicrun/vo_town_male_2_panicrun_010" },
        female = { "panicrun/vo_town_female_1_panicrun_020" },
    },
    Pain = {
        male = {
            "hit_by_horse/vo_town_male_1_hit_by_horse_010",
            "hit_by_horse/vo_rural_male_2_hit_by_horse_010",
        },
        female = {
            "hit_by_horse/vo_town_female_1_hit_by_horse_010",
            "hit_by_horse/vo_rural_female_1_hit_by_horse_010",
        },
    },
    Market = {
        male = {
            "wi_market_trader/vo_rural_male_1_wi_market_trader_010",
            "wi_market_trader/vo_rural_male_2_wi_market_trader_020",
            "wi_market_trader_prices/vo_town_male_1_wi_market_trader_prices_010",
        },
        female = {
            "wi_street_meeting_females_pt1/vo_town_female_1_wi_street_meeting_females_pt1_010",
            "wi_street_meeting_females_pt1/vo_town_female_2_wi_street_meeting_females_pt1_020",
            "wi_market_haggle_pt1/vo_rural_female_elderly_1_wi_market_haggle_pt1_010",
        },
    },

    -- Pares Start/Stop do loop de walla (fallback do murmúrio). Tenta Mixed, Men, Women, Medium.
    WallaStart = {
        walla("EMT_Amb_ConversationGroup_Small_Mixed_Start"),
        walla("EMT_Amb_ConversationGroup_Small_Men_Start"),
        walla("EMT_Amb_ConversationGroup_Small_Women_Start"),
        walla("EMT_Amb_ConversationGroup_Small_Medium_Start"),
    },
    WallaStop = {
        walla("EMT_Amb_ConversationGroup_Small_Mixed_Stop"),
        walla("EMT_Amb_ConversationGroup_Small_Men_Stop"),
        walla("EMT_Amb_ConversationGroup_Small_Women_Stop"),
        walla("EMT_Amb_ConversationGroup_Small_Medium_Stop"),
    },
}

---------------------------------------------------------------------------
-- Estado (reaproveitado entre recargas; para o loop walla na carga)
---------------------------------------------------------------------------
local prevApi = rawget(_G, "MafiaVoice")
local prevState = type(prevApi) == "table" and type(prevApi.State) == "table" and prevApi.State or nil
local S
if prevState and prevState.version == STATE_VERSION and not _G.MAFIAVOICE_TEST_MODE then
    S = prevState
    S.menuRegistered = false
    S.pending = {}
else
    S = {
        version = STATE_VERSION,
        enabled = CONFIG.StartEnabled,
        events = {},          -- [caminho completo] = AkAudioEvent | false
        eventFailed = {},     -- [kind] = true (log uma vez)
        pending = {},         -- fila de reações (tabelas Lua puras)
        cooldowns = {},       -- ["chave|kind"] = os.clock
        lastShoutAt = nil,
        lastShotAt = nil,
        nextMurmurAt = nil,
        marketFailed = false,
        wallaStarted = false,
        wallaIndex = nil,
        wallaCenter = nil,
        murmurDisabled = false,
        stats = { played = 0, failed = 0, murmur = 0, wallaStart = 0, wallaStop = 0 },
        menuRegistered = false,
        testWallaIndex = nil,
    }
end
S.events = S.events or {}
S.eventFailed = S.eventFailed or {}
S.pending = S.pending or {}
S.cooldowns = S.cooldowns or {}
S.stats = S.stats or {}

-- Config lida a cada carga (config.ini é a fonte da verdade; menu grava cada mudança).
do
    local bus = rawget(_G, "MFR")
    local function setting(key, default)
        if type(bus) == "table" and type(bus.getSetting) == "function" then
            local ok, v = pcall(bus.getSetting, MODULE_ID, key, default)
            if ok and type(v) == type(default) then return v end
        end
        return default
    end
    S.enabled = setting("enabled", CONFIG.StartEnabled)
    CONFIG.Reactions = setting("reactions", CONFIG.Reactions)
    CONFIG.Murmur = setting("murmur", CONFIG.Murmur)
    CONFIG.Logs = setting("logs", CONFIG.Logs)
end

local function dbg(msg)
    if CONFIG.Logs or _G.MAFIAVOICE_TEST_MODE then log(msg) end
end

---------------------------------------------------------------------------
-- Utilitários de UObject
---------------------------------------------------------------------------
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function alive(a)
    if not valid(a) then return false end
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(0x10000000) end)
    if not okU or unreach then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

local function now() return os.clock() end

local function objPath(o)
    local ok, s = pcall(function() return o:GetFullName() end)
    if not ok or type(s) ~= "string" then return nil end
    return (s:gsub("^%S+ ", ""))
end

local function classNameOf(o)
    local ok, n = pcall(function() return o:GetClass():GetFName():ToString() end)
    return ok and n or ""
end

local function locOf(o)
    if not alive(o) then return nil end
    local ok, l = pcall(function() return o:K2_GetActorLocation() end)
    if ok and type(l) == "table" and type(l.X) == "number" then return l end
    return nil
end

local function copyLoc(l)
    if type(l) ~= "table" or type(l.X) ~= "number" or type(l.Y) ~= "number" then return nil end
    return { X = l.X, Y = l.Y, Z = l.Z or 0 }
end

local function dist3(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function getWorld()
    local ok, w = pcall(function() return UEHelpers.GetWorld() end)
    if ok and valid(w) then return w end
    return nil
end

local function getPlayer()
    local ok, p = pcall(function() return UEHelpers.GetPlayer() end)
    if ok and alive(p) then return p end
    return nil
end

local function findStatic(pathName)
    if type(pathName) ~= "string" or pathName:sub(1, 8) ~= "/Script/" then return nil end
    local ok, o = pcall(StaticFindObject, pathName)
    if ok and valid(o) then return o end
    return nil
end

local function actorsOfClass(cls)
    if not valid(cls) then return nil end
    local world = getWorld()
    if not world then return nil end
    local gs = nil
    pcall(function() gs = UEHelpers.GetGameplayStatics() end)
    if not valid(gs) then return nil end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return nil end
    local out = {}
    for _, e in ipairs(arr) do
        local a = e
        if type(e) == "userdata" and e.get then
            local ok, v = pcall(function() return e:get() end)
            a = ok and v or nil
        end
        if alive(a) then out[#out + 1] = a end
    end
    return out
end

local function genderOfActor(a)
    local s = ((objPath(a) or "") .. " " .. (classNameOf(a) or "")):lower()
    if s:find("female", 1, true) or s:find("fem", 1, true) then return "female" end
    return "male"
end

local function genderFromPath(path)
    local l = tostring(path or ""):lower()
    if l:find("female", 1, true) or l:find("fem", 1, true) then return "female" end
    return "male"
end

---------------------------------------------------------------------------
-- Fixação no RootSet (mesmo padrão verificado do MafiaWorld/MafiaAmbient)
---------------------------------------------------------------------------
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

local function resolveNative(path)
    local ok, loaded = pcall(LoadAsset, path)
    if ok and valid(loaded) and not condemned(loaded) then return loaded end
    local ok2, found = pcall(StaticFindObject, path)
    if ok2 and valid(found) and not condemned(found) then return found end
    return nil
end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAVOICE_PIN")
    if valid(lib) then return lib end
    local libCls = resolveNative("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    if not (libCls and valid(pkg)) then
        log("ERRO: sem pacote transiente para fixar eventos")
        return nil
    end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, 0, 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then
        log("ERRO: não criou o objeto de fixação de eventos")
        return nil
    end
    _G.MAFIAVOICE_PIN = created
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

---------------------------------------------------------------------------
-- Eventos Wwise
---------------------------------------------------------------------------
local function loadEvent(fullPath)
    if type(fullPath) ~= "string" then return nil end
    local cached = S.events[fullPath]
    if cached ~= nil then
        if cached == false then return nil end
        if valid(cached) and not condemned(cached) then return cached end
        S.events[fullPath] = nil
    end
    local ok, loaded = pcall(LoadAsset, fullPath)
    if not ok or not valid(loaded) or condemned(loaded) then
        S.events[fullPath] = false
        return nil
    end
    if not pinObject(loaded) then
        S.events[fullPath] = false
        return nil
    end
    S.events[fullPath] = loaded
    return loaded
end

-- Tenta uma lista de caminhos relativos (prefixo DIALOG_SYSTEMIC) em ordem aleatória.
local function tryRelativeList(list)
    if type(list) ~= "table" or #list == 0 then return nil end
    local n = #list
    local i0 = math.random(n)
    for k = 0, n - 1 do
        local rel = list[((i0 + k - 1) % n) + 1]
        local full = systemic(rel)
        local ev = loadEvent(full)
        if ev then return ev, full end
    end
    return nil
end

-- Só aceita um par Start/Stop em que AMBOS carregam; senão o loop ficaria tocando sem Stop.
local function chooseWallaPair()
    for i, full in ipairs(CONFIG.WallaStart) do
        local startEv = loadEvent(full)
        local stopEv = loadEvent(CONFIG.WallaStop[i])
        if startEv and stopEv then return startEv, stopEv, i end
    end
    return nil
end

local function akLibrary()
    if valid(rawget(_G, "MAFIAVOICE_AKLIB")) then return rawget(_G, "MAFIAVOICE_AKLIB") end
    local lib = findStatic("/Script/AkAudio.Default__AkGameplayStatics")
    if valid(lib) then _G.MAFIAVOICE_AKLIB = lib end
    return lib
end

-- Retorna playingID (>0), -1 quando só o componente foi criado, ou nil+motivo.
local function playAt(ev, loc, label)
    if not valid(ev) then return nil, "evento inválido" end
    local lib = akLibrary()
    local world = getWorld()
    if not (valid(lib) and valid(world)) then return nil, "sem AkGameplayStatics/world" end
    local at = { X = loc.X, Y = loc.Y, Z = loc.Z }
    local rot = { Pitch = 0, Yaw = 0, Roll = 0 }
    local ok, id = pcall(function() return lib:PostEventAtLocation(ev, at, rot, world) end)
    if ok and type(id) == "number" and id > 0 then
        dbg(string.format("Wwise %s: id=%d", tostring(label), id))
        return id, "PostEventAtLocation"
    end
    local ok2, comp = pcall(function()
        return lib:SpawnAkComponentAtLocation(world, ev, at, rot, true, "", true)
    end)
    if ok2 and valid(comp) then
        dbg("Wwise " .. tostring(label) .. ": componente criado (sem playingID)")
        return -1, "SpawnAkComponentAtLocation"
    end
    return nil, "PostEvent/SpawnAkComponent falharam"
end

local function chooseReaction(kind, gender)
    gender = gender == "female" and "female" or "male"
    if kind == "death" then
        return tryRelativeList(CONFIG.Death[gender] or CONFIG.Death.male)
    elseif kind == "pain" then
        return tryRelativeList(CONFIG.Pain[gender] or CONFIG.Pain.male)
    elseif kind == "panic" then
        local ev, full = tryRelativeList(CONFIG.PanicRun[gender])
        if ev then return ev, full end
        return tryRelativeList(CONFIG.Panic[gender] or CONFIG.Panic.male)
    end
    return nil
end

---------------------------------------------------------------------------
-- Fila de reações (captura no evento, toca no tick)
---------------------------------------------------------------------------
local function queue(kind, gender, loc, path)
    if not CONFIG.Reactions or not S.enabled then return end
    loc = copyLoc(loc)
    if not loc then return end
    local player = getPlayer()
    local ploc = player and locOf(player) or nil
    if not ploc then return end
    if dist3(loc, ploc) > CONFIG.MaxReactionDistance then return end
    S.pending[#S.pending + 1] = {
        kind = kind,
        gender = gender == "female" and "female" or "male",
        loc = loc,
        path = path,
        at = now(),
    }
    while #S.pending > CONFIG.MaxPending do table.remove(S.pending, 1) end
end

local function actorKey(path, loc)
    if path then return path end
    return string.format("%.0f,%.0f,%.0f", loc.X, loc.Y, loc.Z)
end

local function processPending(t)
    if not CONFIG.Reactions then
        S.pending = {}
        return
    end
    if #S.pending == 0 then return end
    local i = 1
    while i <= #S.pending do
        local e = S.pending[i]
        if not e or (t - (e.at or t)) > CONFIG.PendingMaxAgeSec then
            table.remove(S.pending, i)
        else
            local key = actorKey(e.path, e.loc) .. "|" .. e.kind
            local shoutOk = (t - (S.lastShoutAt or -1e9)) >= CONFIG.GlobalShoutCooldownSec
            local actorOk = t >= (S.cooldowns[key] or 0)
            if shoutOk and actorOk then
                local ev, full = chooseReaction(e.kind, e.gender)
                if ev then
                    local id = playAt(ev, e.loc, e.kind .. "/" .. e.gender)
                    if id then
                        S.lastShoutAt = t
                        S.cooldowns[key] = t + CONFIG.ActorCooldownSec
                        S.stats.played = (S.stats.played or 0) + 1
                    else
                        S.stats.failed = (S.stats.failed or 0) + 1
                    end
                else
                    if not S.eventFailed[e.kind] then
                        S.eventFailed[e.kind] = true
                        log("evento de " .. tostring(e.kind) .. " não carregou; reação sem som")
                    end
                    S.stats.failed = (S.stats.failed or 0) + 1
                end
                table.remove(S.pending, i)
            else
                i = i + 1
            end
        end
    end
end

-- Poda ocasional dos cooldowns por ator (evita crescimento indefinido).
local function pruneCooldowns(t)
    for k, untilT in pairs(S.cooldowns) do
        if t >= untilT then S.cooldowns[k] = nil end
    end
end

---------------------------------------------------------------------------
-- Murmúrio: fala de mercado por perto ou loop walla de fallback
---------------------------------------------------------------------------
local function nearbyVoiceActor(player, ploc)
    local cands = {}
    local cls = S.civClass
    if not (valid(cls) and not condemned(cls)) then
        cls = resolveNative(CONFIG.CivClass)
        S.civClass = cls
    end
    local civs = cls and actorsOfClass(cls) or nil
    if civs then
        local MCC = rawget(_G, "MCC")
        for _, civ in ipairs(civs) do
            local p = objPath(civ)
            local dead = p and type(MCC) == "table" and type(MCC.dead) == "table" and MCC.dead[p] ~= nil
            if not dead then
                local l = locOf(civ)
                if l and dist3(l, ploc) <= CONFIG.MaxMurmurDistance then
                    cands[#cands + 1] = { loc = copyLoc(l), path = p, gender = genderOfActor(civ) }
                end
            end
        end
    end
    local amb = rawget(_G, "MafiaAmbient")
    if type(amb) == "table" and type(amb.State) == "table" then
        local state = amb.State
        for path, rec in pairs(state.puppets or {}) do
            if not (state.promotions and state.promotions[path]) and rec and alive(rec.actor) then
                local l = locOf(rec.actor)
                if l and dist3(l, ploc) <= CONFIG.MaxMurmurDistance then
                    cands[#cands + 1] = { loc = copyLoc(l), path = path, gender = genderFromPath(path) }
                end
            end
        end
    end
    if #cands == 0 then return nil end
    return cands[math.random(#cands)]
end

local function startWalla(loc)
    if S.wallaStarted or S.murmurDisabled then return false end
    local ev, stopEv, index = chooseWallaPair()
    if not ev then
        S.murmurDisabled = true
        log("loop walla também indisponível; murmúrio desligado")
        return false
    end
    local id = playAt(ev, loc, "walla_start")
    if not id then
        S.murmurDisabled = true
        log("não consegui iniciar o loop walla; murmúrio desligado")
        return false
    end
    S.wallaStarted = true
    S.wallaIndex = index
    S.wallaCenter = copyLoc(loc)
    S.stats.wallaStart = (S.stats.wallaStart or 0) + 1
    log("loop walla iniciado (fallback do murmúrio)")
    return true
end

local function stopWalla()
    if not S.wallaStarted then return end
    local idx = S.wallaIndex or 1
    local full = CONFIG.WallaStop[idx]
    local ev = loadEvent(full)
    -- Fallback: qualquer Stop do grupo encerra a conversa; se o par original falhou, tenta os
    -- outros antes de desistir.
    if not ev then
        for i = 1, #CONFIG.WallaStop do
            ev = loadEvent(CONFIG.WallaStop[i])
            if ev then break end
        end
    end
    if ev then
        local center = S.wallaCenter
        local player = getPlayer()
        local ploc = player and locOf(player) or nil
        local loc = center or ploc
        if loc then playAt(ev, loc, "walla_stop") end
    end
    S.wallaStarted = false
    S.wallaIndex = nil
    S.wallaCenter = nil
    S.stats.wallaStop = (S.stats.wallaStop or 0) + 1
    log("loop walla parado")
end

local function tryMurmur(t)
    if not CONFIG.Murmur or not S.enabled or S.murmurDisabled then return end
    if S.nextMurmurAt and t < S.nextMurmurAt then return end
    S.nextMurmurAt = t + math.random(CONFIG.MurmurIntervalMin, CONFIG.MurmurIntervalMax)

    local MCC = rawget(_G, "MCC")
    if type(MCC) ~= "table" or MCC.active ~= true then return end
    if t - (S.lastShotAt or -1e9) < CONFIG.MurmurCombatQuietSec then return end
    if t - (S.lastShoutAt or -1e9) < CONFIG.MurmurCombatQuietSec then return end

    local player = getPlayer()
    local ploc = player and locOf(player) or nil
    if not ploc then return end
    local target = nearbyVoiceActor(player, ploc)
    if not target then return end

    if S.marketFailed then
        startWalla(target.loc)
        return
    end
    local ev, full = tryRelativeList(CONFIG.Market[target.gender] or CONFIG.Market.male)
    if ev then
        local id = playAt(ev, target.loc, "murmur/" .. target.gender)
        if id then
            S.stats.murmur = (S.stats.murmur or 0) + 1
            S.lastMurmurAt = t
        end
    else
        S.marketFailed = true
        log("falas de mercado indisponíveis; usando loop walla")
        startWalla(target.loc)
    end
end

local function updateWalla()
    if not S.wallaStarted then return end
    if not CONFIG.Murmur or not S.enabled then
        stopWalla()
        return
    end
    local player = getPlayer()
    local ploc = player and locOf(player) or nil
    if not ploc or not S.wallaCenter or dist3(ploc, S.wallaCenter) > CONFIG.MurmurLoopExitDistance then
        stopWalla()
    end
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function Tick()
    if not S.enabled then return end
    local t = now()
    processPending(t)
    updateWalla()
    tryMurmur(t)
    if not S.lastPruneAt or t - S.lastPruneAt > 60 then
        S.lastPruneAt = t
        pruneCooldowns(t)
    end
end

local function safeTick()
    local ok, err = pcall(Tick)
    if not ok then log("erro no tick: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- API pública / menu / barramento / loop
---------------------------------------------------------------------------
local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        stopWalla()
        S.pending = {}
        log("desligado")
    else
        S.nextMurmurAt = nil
        log("ligado")
    end
end

-- Teste manual (probe): toca no ponto do jogador, sem spawn/matar. Retorna tabela de resultado.
local function playTest(kind, gender)
    local player = getPlayer()
    local loc = player and locOf(player) or nil
    if not loc then return { ok = false, error = "sem jogador/posição" } end
    gender = gender == "female" and "female" or "male"
    local ev, full, label = nil, nil, nil
    if kind == "hit" then
        ev, full = tryRelativeList(CONFIG.Pain[gender])
        label = "hit"
    elseif kind == "death" then
        ev, full = tryRelativeList(CONFIG.Death[gender])
        label = "death"
    elseif kind == "panic" then
        ev, full = tryRelativeList(CONFIG.PanicRun[gender])
        if not ev then ev, full = tryRelativeList(CONFIG.Panic[gender]) end
        label = "panic"
    elseif kind == "market" then
        ev, full = tryRelativeList(CONFIG.Market[gender])
        label = "market"
    elseif kind == "loop_start" or kind == "loopstart" then
        local startEv, stopEv, idx = chooseWallaPair()
        ev = startEv
        full = ev and CONFIG.WallaStart[idx] or CONFIG.WallaStart[1]
        S.testWallaIndex = idx
        label = "loop_start"
    elseif kind == "loop_stop" or kind == "loopstop" then
        local idx = S.testWallaIndex or 1
        full = CONFIG.WallaStop[idx]
        ev = loadEvent(full)
        label = "loop_stop"
    else
        return { ok = false, kind = tostring(kind), error = "kind inválido" }
    end
    if not ev then
        return { ok = false, kind = tostring(kind), gender = gender, event = full,
            error = "LoadAsset falhou/evento indisponível" }
    end
    local id, how = playAt(ev, loc, "test/" .. tostring(label))
    return {
        ok = id ~= nil, kind = tostring(kind), gender = gender,
        event = full, id = id, method = how,
        error = id and nil or tostring(how or "play falhou"),
    }
end

_G.MafiaVoice = {
    CONFIG = CONFIG,
    State = S,
    Tick = Tick,
    SetEnabled = setEnabled,
    playTest = playTest,
    stats = S.stats,
}

-- Barramento: uma inscrição por dono; recarregar substitui. Os callbacks só extraem dados e
-- enfileiram (a reprodução/cooldown roda no tick).
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.on) == "function" then
        bus.on("civilian_killed", "MafiaVoice", function(data)
            if not S.enabled or not CONFIG.Reactions or type(data) ~= "table" then return end
            local victim = data.victim
            local loc = copyLoc(data.location)
            local path, gender = nil, "male"
            if valid(victim) then
                path = objPath(victim)
                gender = genderOfActor(victim)
                if not loc then loc = copyLoc(locOf(victim)) end
            end
            if loc then queue("death", gender, loc, path) end
        end)
        bus.on("civilian_threatened", "MafiaVoice", function(data)
            if not S.enabled or not CONFIG.Reactions or type(data) ~= "table" then return end
            local victim = data.victim
            local loc = copyLoc(data.location)
            local path, gender = nil, "male"
            if valid(victim) then
                path = objPath(victim)
                gender = genderOfActor(victim)
                if not loc then loc = copyLoc(locOf(victim)) end
            end
            if loc then queue("panic", gender, loc, path) end
        end)
        bus.on("puppet_hit", "MafiaVoice", function(data)
            if not S.enabled or not CONFIG.Reactions or type(data) ~= "table" then return end
            queue("pain", data.gender, data.location, data.path)
        end)
        bus.on("puppet_fled", "MafiaVoice", function(data)
            if not S.enabled or not CONFIG.Reactions or type(data) ~= "table" then return end
            queue("panic", data.gender, data.location, data.path)
        end)
        bus.on("puppet_downed", "MafiaVoice", function(data)
            if not S.enabled or not CONFIG.Reactions or type(data) ~= "table" then return end
            queue("death", data.gender, data.location, data.path)
        end)
        bus.on("shots_fired", "MafiaVoice", function(data)
            if type(data) == "table" then S.lastShotAt = now() end
        end)
    end
end

-- Menu F12 (MafiaFreeRide).
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function"
        and not _G.MAFIAVOICE_TEST_MODE and not S.menuRegistered then
        S.menuRegistered = true
        bus.registerModule({
            id = MODULE_ID,
            name = T("Vozes e gritos", "Voices and screams"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "reactions", name = T("Reações (dor/grito/morte)", "Reactions (pain/scream/death)"), kind = "bool",
                    get = function() return CONFIG.Reactions == true end,
                    set = function(v) CONFIG.Reactions = v == true end,
                },
                {
                    id = "murmur", name = T("Murmúrio de mercado", "Market murmur"), kind = "bool",
                    get = function() return CONFIG.Murmur == true end,
                    set = function(v) CONFIG.Murmur = v == true end,
                },
                {
                    id = "logs", name = "Logs", kind = "bool",
                    get = function() return CONFIG.Logs == true end,
                    set = function(v) CONFIG.Logs = v == true end,
                },
            },
        })
    end
end

-- Loop próprio com cancelamento por geração (recarga por dofile cancela o anterior).
if not _G.MAFIAVOICE_TEST_MODE then
    if _G.MAFIAVOICE_loop then pcall(CancelDelayedAction, _G.MAFIAVOICE_loop) end
    local gen = {}
    _G.MAFIAVOICE_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.MAFIAVOICE_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.MAFIAVOICE_loop = handle
end

-- Recarga: se a instância anterior deixou o loop walla tocando, para antes de assumir.
if S.wallaStarted then
    stopWalla()
end

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; menu F12)"
    .. (_G.MAFIAVOICE_TEST_MODE and " (modo de teste: sem loop)" or ""))
