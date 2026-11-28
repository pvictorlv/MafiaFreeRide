-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaPedestrians/Scripts/main.lua. Não editar.
-- MafiaPedestrians: pedestres ambientais (civis, policiais e gangsters) andando pelas ruas.
--
-- Escopo desta versão (MVP, 2026-11-27):
--   * Pedestres nascem perto do jogador, andam por pernas curtas no navmesh, param/loiter e
--     somem por distância ou quando o módulo é desligado. O teto e o intervalo vêm da densidade
--     do menu F12 (config.ini, seção "pedestrians").
--   * Tipos: civil (spawners Civ verificados pelo MafiaTraffic), policial (Guarda/Carabinieri,
--     spawner verificado pelo MafiaPolice) e gangster (Bandit, spawner indicado no ROADMAP/
--     PHASE3_PLAN; a facção Bandits é a alternativa documentada no MafiaPolice).
--   * Reação a crimes pelo barramento _G.MFR:
--       - civil a até PanicRadius do tiro: _G.MCC_API.fleeFrom (pânico nativo do MCC);
--       - policial/gangster a até ReactRadius: SetFactionOfAgent + SetAgentToFullyAwareForTarget
--         (a MESMA mecânica verificada ao vivo pelo MafiaPolice). Daí em diante quem luta é a IA
--         de combate nativa do jogo; este módulo não implementa tiro próprio.
--     O evento é enfileirado e processado no tick (nunca toca UObject dentro do callback do
--     barramento), e o conjunto vivo é refeito por tag antes de cada lote de reação.
--   * Salvaguardas: nada em missão por padrão, nada com jogo pausado, menu F12 aberto ou input
--     bloqueado/cinemática; nada perto de marcador de objetivo; só atores criados por este módulo
--     são tocados ou destruídos.
--
-- Regras de segurança aplicadas (notes/AGENT_BRIEF.md):
--   * nunca FindAllOf/FindFirstOf; GetAllActorsOfClass/GetAllActorsWithTag só fora de loop
--     apertado (varredura por tag a cada 2 s e por objetivo a cada 5 s, no máximo);
--   * LoadAsset só com caminho completo de objeto e classes /Game fixadas no RootSet
--     (UObjectLibrary), senão o GC da engine derruba o jogo;
--   * todo UObject guardado é conferido por endereço no conjunto vivo + nome antes de ser tocado
--     (valid() sozinho não basta para ator já liberado);
--   * nada de TMap do jogo nem structs complexos montados à mão.
--
-- Teste pela ponte (sem loop/menu): _G.PEDESTRIANS_TEST_MODE = true antes do dofile; depois
-- _G.MafiaPedestrians.Tick() roda um passo e _G.MafiaPedestrians.Status() lê o estado.
-- API pública em _G.MafiaPedestrians (State, Config, SpawnOne, DespawnAll, Status, SetEnabled...).
-- Liga/desliga, missões, densidade, policiais e gangsters pelo menu F12 (MFR.registerModule).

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

local MOD = "[MafiaPedestrians] "
local function log(msg)
    print(MOD .. tostring(msg) .. "\n")
    if _G.PEDESTRIANS_TEST_MODE then
        _G.PEDESTRIANS_logbuf = _G.PEDESTRIANS_logbuf or {}
        table.insert(_G.PEDESTRIANS_logbuf, tostring(msg))
    end
end
local function dbg(msg) if _G.PEDESTRIANS_TEST_MODE then log(msg) end end

-- Acesso ao mundo/jogador sem FindAllOf. O UEHelpers do MafiaFreeRide já é corrigido; este
-- caminho também funciona quando o módulo roda avulso (GameEngine.GameViewport.World).
local function okObj(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end
local function safeWorld()
    local engine = UEHelpers.GetEngine()
    if not okObj(engine) then return nil end
    local vp = engine.GameViewport
    if not okObj(vp) then return nil end
    local w = vp.World
    if okObj(w) then return w end
    return nil
end
local GS = {
    GetGameplayStatics = function() return UEHelpers.GetGameplayStatics() end,
    GetWorld = function() return safeWorld() end,
    GetPlayerController = function()
        local w = safeWorld()
        if not w then return nil end
        local pc = UEHelpers.GetGameplayStatics():GetPlayerController(w, 0)
        if okObj(pc) then return pc end
        return nil
    end,
    GetPlayer = function()
        local w = safeWorld()
        if not w then return nil end
        local p = UEHelpers.GetGameplayStatics():GetPlayerPawn(w, 0)
        if okObj(p) then return p end
        return nil
    end,
}

local CONFIG = {
    ModuleId = "pedestrians",          -- seção do config.ini; os valores aqui são o padrão
    StartEnabled = true,

    -- Onde vale. O modo é lido de UH13MissionSubsystem:GetProgressionMode() (só leitura).
    ActiveInFreeRide = true,
    ActiveInMissions = false,          -- NPC armado em missão pode quebrar sequência roteirizada
    FreeRideTagMatch = "freeride",
    MissionSubsystemClass = "/Script/H13MissionSystem.H13MissionSubsystem",

    UpdateIntervalMs = 500,

    -- Densidade (menu F12). O teto conta spawners pendentes e personagens vivos.
    Density = "normal",
    DensityMax = { baixa = 6, normal = 12, alta = 18 },
    DensitySpawnSec = { baixa = 2.5, normal = 1.4, alta = 0.8 },
    MaxSpawnsPerTick = 1,
    SpawnTimeoutSec = 14,
    PreloadRetrySec = 30,

    -- Tipos e pesos. Policial/gangster podem ser desligados no menu (F12).
    SpawnPolice = true,
    SpawnGangsters = true,
    WeightCivil = 7,
    WeightPolice = 1,
    WeightGangster = 2,

    -- Anel de spawn em volta do jogador (cm). Na vista, só nasce além de InViewMinDistance.
    SpawnMin = 2500,
    SpawnMax = 9000,
    InViewMinDistance = 8000,
    ViewConeCos = 0.35,
    MinGapFromPlayer = 2000,
    MinGapBetweenPeds = 600,
    SpawnZOffset = 100,                -- centro da cápsula acima do navmesh/pista

    -- Ruas/calçadas: usa MafiaTraffic.State.samples (só tabelas Lua) e desloca para o lado da
    -- pista; sem amostra, cai no navmesh em volta do jogador. Sem dados de calçada no jogo.
    SidewalkOffset = 350,              -- cm para o lado do eixo da rua
    SampleStepAdvance = 2,             -- amostras do tráfego por perna (passo de 15 m => ~30 m)
    NavExtent = nil,                   -- preenchido abaixo (tabela única, não é struct do jogo)
    NavSnapMax = 300,
    WalkLegMin = 1200,                 -- perna no fallback de navmesh (12..28 m)
    WalkLegMax = 2800,
    LegAcceptRadius = 120,
    LegTimeoutMin = 8,
    LegTimeoutMax = 40,
    StuckCheckSec = 2,
    StuckSpeed = 15,                   -- cm/s horizontais: abaixo disso conta como preso
    StuckSec = 6,
    NoControllerTimeoutSec = 20,

    -- Pausas/loiter (o MVP para e fica idle; conversa em par é fase 2).
    PauseChance = 0.28,
    PauseMin = 2,
    PauseMax = 6,

    -- Reação a crimes (MFR shots_fired/civilian_killed). Raio horizontal em cm.
    PanicRadius = 3500,
    PanicSec = 10,
    ReactRadius = 4000,
    ThreatMaxAgeSec = 3,
    DeferPoliceToMafiaPolice = true,   -- com nível de procurado > 0, o MafiaPolice já responde

    -- Facções nativas (ENeroFaction em NeroAI_enums.hpp): 4 Carabinieri, 5 Bandits.
    CopFaction = 4,
    GangsterFaction = 5,

    -- Despawn. Hostil ganha mais distância para a luta acontecer.
    DespawnDistance = 18000,
    HostileDespawnDistance = 30000,
    -- O conjunto vivo é renovado a cada tick (ver Tick); não há mais intervalo de 2 s.
    ObjectiveRefreshSec = 5,
    ObjectiveClearRadius = 8000,
    ObjectiveIconClass = "/Script/H13MissionSystem.H13ObjectiveIconActor",

    -- Civil anda em passo de pedestre. Só civis: não mexer na velocidade de combate da polícia.
    SetCivilWalkSpeed = true,
    CivilWalkSpeed = 200,

    -- Tags de ator (nunca usar tags de missão/outros mods).
    ActorTag = "MafiaPedestrians",
    SpawnerTag = "MafiaPedestriansSpawner",
    KindTags = {
        civil = "MafiaPedestriansCivil",
        police = "MafiaPedestriansPolice",
        gangster = "MafiaPedestriansGangster",
    },

    -- Spawners de personagem do jogo (caminho completo do objeto _C, exigido pelo LoadAsset).
    -- Civis: os mesmos verificados ao vivo pelo MafiaTraffic (dirigentes) + família Civilian.
    CivilSpawners = {
        "/Game/Nero/Core/Spawners/Characters/Civilian/Paesants/BP_Spawner_Char_Civ_Paesant_Generic_Male.BP_Spawner_Char_Civ_Paesant_Generic_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Male.BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Rich_Male.BP_Spawner_Char_Civ_Townsfolk_Rich_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Merchant_Male.BP_Spawner_Char_Civ_Townsfolk_Merchant_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Paesants/BP_Spawner_Char_Civ_Paesant_Farmer_Male.BP_Spawner_Char_Civ_Paesant_Farmer_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/BP_Spawner_Char_Civ_Female_01.BP_Spawner_Char_Civ_Female_01_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/BP_Spawner_Char_Civ_Female_02.BP_Spawner_Char_Civ_Female_02_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/BP_Spawner_Char_Civ_Male_Peasant_02.BP_Spawner_Char_Civ_Male_Peasant_02_C",
    },
    -- Polícia: BP_Spawner_Char_Guarda_Pistolero foi verificado ao vivo pelo MafiaPolice
    -- (cria BP_Carabinieri_Pistolero_C com BP_NeroNPCAIController_C e combate nativo).
    PoliceSpawners = {
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Pistolero.BP_Spawner_Char_Guarda_Pistolero_C",
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Pistolero.BP_Spawner_Char_Guarda_Pistolero_C",
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Longgunner.BP_Spawner_Char_Guarda_Longgunner_C",
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Shotgunner.BP_Spawner_Char_Guarda_Shotgunner_C",
    },
    -- Gangster: spawners Bandit, apontados como o caminho do agente de gangsters armados em
    -- notes/ROADMAP.md e notes/PHASE3_PLAN.md. A facção 5 (Bandits) é a alternativa documentada
    -- no MafiaPolice; hostilidade ao jogador NÃO foi verificada ao vivo (ver notes/pedestrians.md).
    GangsterSpawners = {
        "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Pistolero.BP_Spawner_Char_Bandit_Pistolero_C",
        "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Pistolero.BP_Spawner_Char_Bandit_Pistolero_C",
        "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Longgunner.BP_Spawner_Char_Bandit_Longgunner_C",
        "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Shotgunner.BP_Spawner_Char_Bandit_Shotgunner_C",
    },
}
CONFIG.NavExtent = { X = 500, Y = 500, Z = 1000 }

---------------------------------------------------------------------------
-- Estado (recarga segura)
---------------------------------------------------------------------------
local STATE_VERSION = 1
local prevApi = rawget(_G, "MafiaPedestrians")
local prevState = type(prevApi) == "table" and type(prevApi.State) == "table" and prevApi.State or nil
local S
if prevState and prevState.version == STATE_VERSION and not _G.PEDESTRIANS_TEST_MODE then
    S = prevState
    S.menuRegistered = false
    S.swept = true                    -- os peds já são nossos: varrer de novo os destruiria
else
    S = {
        version = STATE_VERSION,
        peds = {},                    -- { kind, spawner, char, phase, t0, ... } (UObjects conferidos)
        enabled = false,
        active = false,
        swept = false,                -- varredura única de órfãos por estado Lua novo/mapa novo
        live = nil,                   -- [endereço] = true no tick atual (nunca guarda UObject)
        liveAt = nil,
        objectives = {},
        objectivesAt = nil,
        nextSpawnAt = 0,
        pendingThreat = nil,
        modeName = nil,
        worldName = nil,
        worldAddr = nil,
        missionSubsystem = nil,
        classCache = {},              -- nativos /Script: cache permanente
        bpClassCache = {},            -- classes /Game fixadas no RootSet
        preloadAt = nil,
        stats = { spawned = 0, despawned = 0, hostile = 0, panic = 0 },
    }
end

-- Campos novos também em estado herdado.
S.peds = S.peds or {}
S.stats = S.stats or { spawned = 0, despawned = 0, hostile = 0, panic = 0 }
S.objectives = S.objectives or {}
S.classCache = S.classCache or {}
S.bpClassCache = S.bpClassCache or {}
S.live = S.live or {}

-- Config lida a cada carga: o config.ini é a fonte da verdade (o menu grava cada mudança).
do
    local bus = rawget(_G, "MFR")
    local function setting(key, default)
        if type(bus) == "table" and type(bus.getSetting) == "function" then
            local ok, v = pcall(bus.getSetting, CONFIG.ModuleId, key, default)
            if ok and type(v) == type(default) then return v end
        end
        return default
    end
    S.enabled = setting("enabled", CONFIG.StartEnabled)
    CONFIG.ActiveInMissions = setting("missions", CONFIG.ActiveInMissions)
    CONFIG.SpawnPolice = setting("police", CONFIG.SpawnPolice)
    CONFIG.SpawnGangsters = setting("gangsters", CONFIG.SpawnGangsters)
    local density = setting("density", CONFIG.Density)
    if CONFIG.DensityMax[density] then CONFIG.Density = density end
end

---------------------------------------------------------------------------
-- Utilitários (pcall NÃO pega access violation: confira antes de tocar)
---------------------------------------------------------------------------
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

-- Ator vivo: válido e não marcado para destruição. O campo é confiável; IsActorBeingDestroyed()
-- chamado pela Lua devolveu false para atores já destruídos (notes/traffic.md).
local function alive(a)
    if not valid(a) then return false end
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(0x10000000) end) -- Unreachable
    if not okU or unreach then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

-- Ler o endereço é seguro mesmo em referência já liberada (só lê o ponteiro guardado).
local function addrOf(o)
    if o == nil then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok then return a end
    return nil
end

local function nameOf(o)
    if o == nil then return nil end
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    if ok then return n end
    return nil
end

local function vec(x, y, z) return { X = x, Y = y, Z = z } end

local function dist2(a, b)
    if not (a and b) then return math.huge end
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

local function pick(list)
    if type(list) ~= "table" or #list == 0 then return nil end
    return list[math.random(1, #list)]
end

-- Tempo de jogo (para na pausa). os.clock() é CPU e corre muito mais rápido.
local function now()
    local gs, w = GS.GetGameplayStatics(), GS.GetWorld()
    if valid(gs) and valid(w) then
        local ok, t = pcall(function() return gs:GetTimeSeconds(w) end)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

local function playerContext()
    local world, player, pc = GS.GetWorld(), GS.GetPlayer(), GS.GetPlayerController()
    if not (valid(world) and valid(player)) then return nil end
    local okL, loc = pcall(function() return player:K2_GetActorLocation() end)
    if not okL or type(loc) ~= "table" then return nil end
    local camLoc, camFwd = nil, nil
    if valid(pc) then
        local okC, cm = pcall(function() return pc.PlayerCameraManager end)
        if okC and valid(cm) then
            local ok1, l = pcall(function() return cm:GetCameraLocation() end)
            local ok2, r = pcall(function() return cm:GetCameraRotation() end)
            if ok1 and ok2 and type(l) == "table" and type(r) == "table" then
                camLoc = l
                local yaw, pitch = math.rad(r.Yaw), math.rad(r.Pitch)
                camFwd = vec(math.cos(pitch) * math.cos(yaw),
                             math.cos(pitch) * math.sin(yaw),
                             math.sin(pitch))
            end
        end
    end
    return { world = world, player = player, pc = pc, playerLoc = loc,
             camLoc = camLoc, camFwd = camFwd }
end

local function inView(camLoc, camFwd, p)
    if not (camLoc and camFwd) then return false end
    local dx, dy, dz = p.X - camLoc.X, p.Y - camLoc.Y, p.Z - camLoc.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1 then return true end
    return (dx * camFwd.X + dy * camFwd.Y + dz * camFwd.Z) / len > CONFIG.ViewConeCos
end

local function playerAlive(player)
    if not valid(player) then return false end
    local ok, hc = pcall(function() return player.NeroHealthComponent end)
    if not ok or not valid(hc) then return true end
    local ok2, isAlive = pcall(function() return hc:IsAlive() end)
    if ok2 and isAlive == false then return false end
    return true
end

local function gamePaused()
    local gs, w = GS.GetGameplayStatics(), GS.GetWorld()
    if not (valid(gs) and valid(w)) then return false end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function menuOpen()
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        return ok and open == true
    end
    return false
end

-- Cinemática/input bloqueado pelo jogo. O menu F12 também ignora input, por isso ele é
-- descontado antes (já saímos mais cedo quando o menu está aberto).
local function playerBlocked(pc)
    if not valid(pc) then return true end
    local ok, ignored = pcall(function() return pc:IsMoveInputIgnored() end)
    if ok and ignored == true then return true end
    local ok2, enabled = pcall(function() return pc:IsInputEnabled() end)
    if ok2 and enabled == false then return true end
    return false
end

local function densityMax()
    return CONFIG.DensityMax[CONFIG.Density] or CONFIG.DensityMax.normal
end

local function densityInterval()
    return CONFIG.DensitySpawnSec[CONFIG.Density] or CONFIG.DensitySpawnSec.normal
end

---------------------------------------------------------------------------
-- Classes e fixação no RootSet (lição do crash de GC do MafiaTraffic)
---------------------------------------------------------------------------
-- Nativos (/Script/.../Default__...): nunca liberados; cada caminho é resolvido uma vez.
-- LoadAsset primeiro (sem varredura); StaticFindObject só como tentativa única para path nativo.
local MISSING = {}
local function cdo(path)
    local c = S.classCache[path]
    if c ~= nil then return c end
    if MISSING[path] then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    c = (ok and valid(loaded)) and loaded or nil
    if not c then
        local ok2, found = pcall(StaticFindObject, path)
        if ok2 and valid(found) then c = found end
    end
    if valid(c) then S.classCache[path] = c; return c end
    MISSING[path] = true
    log("não encontrado: " .. tostring(path))
    return nil
end

local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

-- Objeto de fixação próprio (um por estado Lua, guardado em _G). Pacote transiente achado por
-- GameInstance -> GameEngine -> Package /Enginetransient (mesmo caminho verificado no MafiaPolice).
local function pinLibrary()
    local lib = rawget(_G, "MAFIAPEDESTRIANS_PIN")
    if valid(lib) then return lib end
    local libCls = cdo("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = GS.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    if not (libCls and valid(pkg)) then
        log("ERRO: sem pacote transiente para fixar classes")
        return nil
    end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, 0, 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then
        log("ERRO: não criou o objeto de fixação de classes")
        return nil
    end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then
        log("ERRO: objeto de fixação fora do RootSet")
        return nil
    end
    _G.MAFIAPEDESTRIANS_PIN = created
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

local function unpinAll()
    local lib = rawget(_G, "MAFIAPEDESTRIANS_PIN")
    if valid(lib) then pcall(function() lib.Objects:Empty() end) end
    S.bpClassCache = {}
    S.preloadAt = nil
end

local function getClass(fullPath)
    local c = S.bpClassCache and S.bpClassCache[fullPath]
    if c ~= nil and valid(c) and not condemned(c) then return c end
    return nil
end

local function loadAndPin(fullPath)
    local ok, c = pcall(LoadAsset, fullPath)
    if not ok or not valid(c) or condemned(c) then return nil end
    if not pinObject(c) then return nil end
    return c
end

-- Carrega e fixa todas as classes de spawner. Chamado quando ativo; no tick só lê o cache.
-- Uma falha fica em espera de PreloadRetrySec para não repetir LoadAsset a cada tick.
local function preloadClasses(t)
    S.bpClassCache = S.bpClassCache or {}
    local all = {}
    for _, p in ipairs(CONFIG.CivilSpawners) do all[p] = true end
    for _, p in ipairs(CONFIG.PoliceSpawners) do all[p] = true end
    for _, p in ipairs(CONFIG.GangsterSpawners) do all[p] = true end
    local missing = 0
    for p in pairs(all) do
        if not getClass(p) then
            if S.preloadAt and t - S.preloadAt < CONFIG.PreloadRetrySec then
                missing = missing + 1
            else
                local c = loadAndPin(p)
                if c then S.bpClassCache[p] = c else missing = missing + 1; dbg("classe indisponível: " .. p) end
            end
        end
    end
    if missing > 0 and not (S.preloadAt and t - S.preloadAt < CONFIG.PreloadRetrySec) then
        S.preloadAt = t
    end
    return missing == 0
end

---------------------------------------------------------------------------
-- Conjunto vivo e tags (nunca tocar referência fora do conjunto)
---------------------------------------------------------------------------
local function addTag(actor, tag)
    if not alive(actor) then return end
    pcall(function()
        local name = FName(tag)
        if actor:ActorHasTag(name) then return end
        local tags = actor.Tags
        tags[#tags + 1] = name
    end)
end

local function outActors(out)
    local list = {}
    for _, a in ipairs(out) do
        local actor = (type(a) == "userdata" and a.get) and a:get() or a
        if alive(actor) then list[#list + 1] = actor end
    end
    return list
end

local function actorsWithTag(tag)
    local gs, world = GS.GetGameplayStatics(), GS.GetWorld()
    if not (valid(gs) and valid(world)) then return {} end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsWithTag(world, FName(tag), out) end)
    if not ok then return {} end
    return outActors(out)
end

local function actorsOfClass(classPath)
    local cls, gs, world = cdo(classPath), GS.GetGameplayStatics(), GS.GetWorld()
    if not (cls and valid(gs) and valid(world)) then return {} end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsOfClass(world, cls, out) end)
    if not ok then return {} end
    return outActors(out)
end

-- Conjunto vivo do tick: endereços de atores com a nossa tag. Renovado a cada tick (e antes
-- cada lote de reação (evento de tiro). Referência guardada só é tocada se o endereço está aqui
-- e o nome bate (valid() em ator liberado pode ler memória solta).
local function refreshLive()
    local set = {}
    for _, a in ipairs(actorsWithTag(CONFIG.ActorTag)) do
        local ad = addrOf(a)
        if ad then set[ad] = true end
    end
    S.live = set
    S.liveAt = now()
end

local function liveAdd(o)
    local ad = addrOf(o)
    if ad then
        S.live = S.live or {}
        S.live[ad] = true
    end
end

local function isLive(o, name)
    if o == nil then return false end
    local ad = addrOf(o)
    if not ad or not (S.live and S.live[ad] == true) then return false end
    if name then
        local n = nameOf(o)
        if n ~= name then return false end
    end
    return true
end

local function destroyActor(a)
    if not alive(a) then return end
    pcall(function() a:K2_DestroyActor() end)
end

local function locOf(a)
    if a == nil then return nil end
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if ok and type(l) == "table" then return l end
    return nil
end

---------------------------------------------------------------------------
-- Modo de jogo e subsistema de missão (só leitura)
---------------------------------------------------------------------------
local function missionSubsystem()
    if valid(S.missionSubsystem) then return S.missionSubsystem end
    local lib = cdo("/Script/Engine.Default__SubsystemBlueprintLibrary")
    local cls = cdo(CONFIG.MissionSubsystemClass)
    local world = GS.GetWorld()
    if not (lib and cls and valid(world)) then return nil end
    local ok, ss = pcall(function() return lib:GetWorldSubsystem(world, cls) end)
    if ok and valid(ss) then S.missionSubsystem = ss; return ss end
    return nil
end

local function progressionName()
    local ms = missionSubsystem()
    if not valid(ms) then return nil end
    local ok, name = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
    if not ok or type(name) ~= "string" or name == "" or name == "None" then return nil end
    return name
end

---------------------------------------------------------------------------
-- Navmesh e pontos de spawn/anda
---------------------------------------------------------------------------
local function projectToNav(nav, world, p, extent)
    if not (nav and world and p) then return nil end
    local out = {}
    local ok, r = pcall(function()
        return nav:K2_ProjectPointToNavigation(world, p, out, nil, nil,
            extent or CONFIG.NavExtent)
    end)
    if ok and r == true and type(out) == "table"
        and type(out.X) == "number" and type(out.Y) == "number" and type(out.Z) == "number" then
        return out
    end
    return nil
end

local function navigation()
    return cdo("/Script/NavigationSystem.Default__NavigationSystemV1")
end

-- Amostras de rua do MafiaTraffic: apenas tabelas Lua (nunca toca spline/ator de outro mod).
-- Formato verificado em notes/traffic.md: nome da rua -> { { d=, X=, Y=, Z= }, ... }.
local function trafficSamples()
    local api = rawget(_G, "MafiaTraffic")
    local state = type(api) == "table" and api.State or nil
    local samples = type(state) == "table" and state.samples or nil
    if type(samples) ~= "table" then return nil end
    return samples
end

local function refreshObjectives()
    if S.objectivesAt and now() - S.objectivesAt < CONFIG.ObjectiveRefreshSec then return end
    S.objectivesAt = now()
    local list = {}
    for _, a in ipairs(actorsOfClass(CONFIG.ObjectiveIconClass)) do
        local l = locOf(a)
        if l then list[#list + 1] = vec(l.X, l.Y, l.Z) end
    end
    S.objectives = list
end

local function nearObjective(p)
    for _, o in ipairs(S.objectives or {}) do
        if dist2(o, p) < CONFIG.ObjectiveClearRadius then return true end
    end
    return false
end

local function farFromPeds(p)
    for _, rec in ipairs(S.peds) do
        local o = rec.char or rec.spawner
        local nm = rec.charName or rec.spawnerName
        if o and isLive(o, nm) then
            local l = locOf(o)
            if l and dist2(l, p) < CONFIG.MinGapBetweenPeds then return false end
        end
    end
    return true
end

-- Ponto de spawn: amostras de rua deslocadas para o lado (calçada aproximada) ou navmesh.
-- Evita vista a menos de InViewMinDistance, objetivo de missão, outros peds e perto demais do
-- jogador. Devolve loc, roadKey, sampleIdx, side (os três últimos podem ser nil).
local function spawnPointNear(ctx)
    -- dist2() deste módulo devolve distância LINEAR (sqrt), não quadrada; comparar com
    -- SpawnMin^2/InView^2 zerava todos os candidatos (bug visto ao vivo: cand=0). Use linear.
    local minD, maxD = CONFIG.SpawnMin, CONFIG.SpawnMax
    local viewD = CONFIG.InViewMinDistance
    local nav, world = navigation(), ctx.world
    local samples = trafficSamples()
    local candidates = {}
    S.spawnPointDiag = { samples = samples ~= nil, nav = nav ~= nil, candidates = 0 }

    if samples then
        for key, pts in pairs(samples) do
            if type(pts) == "table" and #pts >= 2 then
                for i = 1, #pts do
                    local p = pts[i]
                    if type(p) == "table" and type(p.X) == "number" and type(p.Y) == "number" then
                        local d = dist2(p, ctx.playerLoc)
                        if d >= math.max(minD, CONFIG.MinGapFromPlayer) and d <= maxD then
                            local ok = true
                            if d < viewD and inView(ctx.camLoc, ctx.camFwd, p) then ok = false end
                            if ok and not farFromPeds(p) then ok = false end
                            if ok and nearObjective(p) then ok = false end
                            if ok then
                                candidates[#candidates + 1] = { key = key, idx = i, p = p }
                                if #candidates >= 60 then break end
                            end
                        end
                    end
                end
            end
            if #candidates >= 60 then break end
        end
    end

    S.spawnPointDiag.candidates = #candidates
    if #candidates > 0 then
        local c = candidates[math.random(1, #candidates)]
        local pts = samples[c.key]
        local i2 = c.idx + ((c.idx < #pts) and 1 or -1)
        local q = pts[i2] or pts[c.idx]
        local dx, dy = (q.X or 0) - c.p.X, (q.Y or 0) - c.p.Y
        local len = math.sqrt(dx * dx + dy * dy)
        local side = (math.random() < 0.5) and -1 or 1
        local raw = vec(c.p.X, c.p.Y, c.p.Z)
        if len > 1 then
            raw = vec(c.p.X + (-dy / len) * side * CONFIG.SidewalkOffset,
                      c.p.Y + (dx / len) * side * CONFIG.SidewalkOffset,
                      c.p.Z)
        end
        local snapped = projectToNav(nav, world, raw)
        if snapped then
            if dist2(snapped, raw) <= CONFIG.NavSnapMax then
                return vec(snapped.X, snapped.Y, snapped.Z + CONFIG.SpawnZOffset), c.key, c.idx, side
            end
        end
        -- Sem navmesh: nasce sobre a pista (a rua é um lugar válido; MoveTo tenta a partir dali).
        S.spawnPointDiag.result = "sample"
        return vec(c.p.X, c.p.Y, c.p.Z + CONFIG.SpawnZOffset), c.key, c.idx, side
    end

    -- Fallback: ponto no navmesh em volta do jogador, atrás/fora da vista quando perto.
    for _ = 1, 8 do
        local a = math.random() * math.pi * 2
        local d = CONFIG.SpawnMin + math.random() * (CONFIG.SpawnMax - CONFIG.SpawnMin)
        local raw = vec(ctx.playerLoc.X + math.cos(a) * d,
                        ctx.playerLoc.Y + math.sin(a) * d,
                        ctx.playerLoc.Z)
        local d = dist2(raw, ctx.playerLoc)
        if d >= CONFIG.MinGapFromPlayer
            and not (d < viewD and inView(ctx.camLoc, ctx.camFwd, raw))
            and farFromPeds(raw) and not nearObjective(raw) then
            local snapped = projectToNav(nav, world, raw)
            if snapped and dist2(snapped, raw) <= CONFIG.NavSnapMax then
                S.spawnPointDiag.result = "navmesh"
                return vec(snapped.X, snapped.Y, snapped.Z + CONFIG.SpawnZOffset), nil, nil, nil
            end
        end
    end
    S.spawnPointDiag.result = "nil"
    return nil, nil, nil, nil
end

---------------------------------------------------------------------------
-- Spawners do jogo (padrão verificado MafiaPolice/MafiaTraffic)
---------------------------------------------------------------------------
local function spawnSpawner(classPath, loc, rot)
    local cls = getClass(classPath)
    if not cls then S.lastSpawnReason = "classe nao fixada"; dbg("classe não fixada: " .. tostring(classPath)); return nil end
    local world = GS.GetWorld()
    if not valid(world) then S.lastSpawnReason = "sem world"; return nil end
    local actor = nil
    local ok, err = pcall(function() actor = world:SpawnActor(cls, loc, rot) end)
    if not ok then S.lastSpawnReason = "SpawnActor erro: " .. tostring(err); return nil end
    if not alive(actor) then S.lastSpawnReason = "SpawnActor nil"; return nil end
    addTag(actor, CONFIG.ActorTag)
    addTag(actor, CONFIG.SpawnerTag)
    local comp = nil
    pcall(function() comp = actor.ActorSpawner end)
    if not valid(comp) then
        S.lastSpawnReason = "sem ActorSpawner"
        log("spawner sem ActorSpawner: " .. tostring(classPath))
        destroyActor(actor)
        return nil
    end
    local okAuto, auto = pcall(function() return comp.bAutoSpawn end)
    if not (okAuto and auto == true) then
        pcall(function() comp:SpawnAsynchronous() end)
    end
    return actor
end

local function spawnedInstance(spawnerActor)
    if not alive(spawnerActor) then return nil end
    local comp = nil
    pcall(function() comp = spawnerActor.ActorSpawner end)
    if not valid(comp) then return nil end
    local ok, inst = pcall(function() return comp:GetSpawnedActorInstance() end)
    if ok and alive(inst) then return inst end
    return nil
end

-- Cancela pendência, solta a instância (o ator continua no mundo) e destrói o spawner.
-- Destruir um spawner com bAutoDestroy sem soltar destruiria a instância junto.
local function detachAndDestroySpawner(spawner, instance)
    if not alive(spawner) then return end
    local comp = nil
    pcall(function() comp = spawner.ActorSpawner end)
    if valid(comp) then
        pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
        if instance ~= nil and alive(instance) then
            pcall(function() comp:RemoveSpawnedActorInstance(instance) end)
        end
    end
    destroyActor(spawner)
end

---------------------------------------------------------------------------
-- Facção e combate nativo (nada de IA de tiro própria)
---------------------------------------------------------------------------
local function aiLib()
    return cdo("/Script/NeroAI.Default__NeroAIFunctionLibrary")
end

local function controllerOf(ch)
    if not alive(ch) then return nil end
    local ok, c = pcall(function() return ch.Controller end)
    if ok and alive(c) then return c end
    return nil
end

local function controllerNavFilter(ctrl)
    if not alive(ctrl) then return nil end
    local ok, f = pcall(function() return ctrl.DefaultNavigationFilterClass end)
    if ok and type(f) == "userdata" and valid(f) then return f end
    return nil
end

local function setFaction(ch, faction)
    local lib = aiLib()
    if not (lib and alive(ch)) then return false end
    return pcall(function() lib:SetFactionOfAgent(ch, faction) end)
end

-- Torna o policial/gangster ciente do jogador com a facção nativa. É o caminho verificado ao
-- vivo pelo MafiaPolice: depois disto a IA de combate do jogo persegue e atira sozinha.
local function makeHostile(rec, player)
    local ch = rec and rec.char
    if not (alive(ch) and alive(player)) then return false end
    local lib = aiLib()
    if not lib then return false end
    local faction = (rec.kind == "police") and CONFIG.CopFaction or CONFIG.GangsterFaction
    local okF = pcall(function() lib:SetFactionOfAgent(ch, faction) end)
    if not okF then dbg("SetFactionOfAgent falhou") end
    local ok = pcall(function()
        lib:SetAgentToFullyAwareForTarget(ch, player, {}, false, false)
    end)
    if not ok then dbg("SetAgentToFullyAwareForTarget falhou") end
    return ok
end

local function mafiaPoliceLevel()
    local api = rawget(_G, "MafiaPolice")
    if type(api) ~= "table" or type(api.GetLevel) ~= "function" then return nil end
    local ok, level = pcall(api.GetLevel)
    if ok and type(level) == "number" then return level end
    return nil
end

local function deferPolice()
    if not CONFIG.DeferPoliceToMafiaPolice then return false end
    local level = mafiaPoliceLevel()
    return level ~= nil and level > 0
end

---------------------------------------------------------------------------
-- Anda: pernas curtas por MoveToLocation (mesma chamada verificada no MCC/Polícia)
---------------------------------------------------------------------------
local function roadDestination(rec, samples)
    if not (samples and rec.roadKey) then return nil end
    local pts = samples[rec.roadKey]
    if type(pts) ~= "table" or #pts < 2 then return nil end
    local i = rec.sampleIdx or 1
    local dir = rec.sampleDir or 1
    local step = math.max(1, CONFIG.SampleStepAdvance)
    local j = i + dir * step
    if j < 1 or j > #pts then
        dir = -dir
        j = i + dir * step
    end
    if j < 1 or j > #pts then return nil end
    local a, b = pts[i], pts[j]
    if not (type(a) == "table" and type(b) == "table") then return nil end
    local dx, dy = (b.X or 0) - (a.X or 0), (b.Y or 0) - (a.Y or 0)
    local len = math.sqrt(dx * dx + dy * dy)
    local side = rec.side or 1
    local raw = vec(b.X, b.Y, b.Z)
    if len > 1 then
        raw = vec(b.X + (-dy / len) * side * CONFIG.SidewalkOffset,
                  b.Y + (dx / len) * side * CONFIG.SidewalkOffset,
                  b.Z)
    end
    local nav, world = navigation(), GS.GetWorld()
    local snapped = projectToNav(nav, world, raw)
    if snapped and dist2(snapped, raw) <= CONFIG.NavSnapMax then
        rec.sampleIdx, rec.sampleDir = j, dir
        return vec(snapped.X, snapped.Y, snapped.Z)
    end
    rec.sampleIdx, rec.sampleDir = j, dir
    return vec(b.X, b.Y, b.Z)
end

local function navDestination(rec)
    local ch = rec.char
    local l = locOf(ch)
    if not l then return nil end
    local nav, world = navigation(), GS.GetWorld()
    for _ = 1, 4 do
        local a = math.random() * math.pi * 2
        local d = CONFIG.WalkLegMin + math.random() * (CONFIG.WalkLegMax - CONFIG.WalkLegMin)
        local raw = vec(l.X + math.cos(a) * d, l.Y + math.sin(a) * d, l.Z)
        local snapped = projectToNav(nav, world, raw)
        if snapped and dist2(snapped, raw) <= CONFIG.NavSnapMax then
            return vec(snapped.X, snapped.Y, snapped.Z)
        end
    end
    return nil
end

local function setPause(rec, t, seconds)
    rec.pauseUntil = t + (seconds or (CONFIG.PauseMin + math.random() * (CONFIG.PauseMax - CONFIG.PauseMin)))
    rec.legUntil = nil
    local ctrl = controllerOf(rec.char)
    if ctrl then pcall(function() ctrl:StopMovement() end) end
end

local function beginLeg(rec, ctx, t)
    -- Primeira perna sempre anda; depois pode parar para loiter.
    if rec.legs and rec.legs > 0 and math.random() < CONFIG.PauseChance then
        setPause(rec, t)
        return
    end
    local ch, ctrl = rec.char, controllerOf(rec.char)
    if not (alive(ch) and alive(ctrl)) then
        rec.legUntil = t + 1
        return
    end
    local samples = trafficSamples()
    local dest = roadDestination(rec, samples) or navDestination(rec)
    if not dest then
        setPause(rec, t, 2)
        return
    end
    local l = locOf(ch)
    local ok = pcall(function()
        ctrl:MoveToLocation(dest, CONFIG.LegAcceptRadius, false, true, true, false,
            controllerNavFilter(ctrl), true)
    end)
    if not ok then
        setPause(rec, t, 2)
        return
    end
    rec.legs = (rec.legs or 0) + 1
    rec.legUntil = t + math.max(CONFIG.LegTimeoutMin,
        math.min(CONFIG.LegTimeoutMax, (l and dist2(l, dest) or 1500) / 180 + 5))
    rec.lastCheckAt = nil
    rec.stuckFor = 0
    if l then rec.legStart = vec(l.X, l.Y, l.Z) end
end

local function mccIsFleeing(ch)
    local mcc = rawget(_G, "MCC_API")
    if type(mcc) ~= "table" or type(mcc.isFleeing) ~= "function" then return false end
    local ok, r = pcall(mcc.isFleeing, ch)
    return ok and r == true
end

---------------------------------------------------------------------------
-- Estado dos peds: criação, adoção, despawn
---------------------------------------------------------------------------
local function kindList(kind)
    if kind == "police" then return CONFIG.PoliceSpawners end
    if kind == "gangster" then return CONFIG.GangsterSpawners end
    return CONFIG.CivilSpawners
end

local function chooseKind()
    local wCivil = CONFIG.WeightCivil
    local wPolice = CONFIG.SpawnPolice and CONFIG.WeightPolice or 0
    local wGangster = CONFIG.SpawnGangsters and CONFIG.WeightGangster or 0
    local total = wCivil + wPolice + wGangster
    if total <= 0 then return "civil" end
    local r = math.random() * total
    if r < wCivil then return "civil" end
    if r < wCivil + wPolice then return "police" end
    return "gangster"
end

local function setupChar(rec)
    local ch = rec.char
    if not alive(ch) then return end
    if rec.kind == "civil" and CONFIG.SetCivilWalkSpeed then
        local ok, cm = pcall(function() return ch.CharacterMovement end)
        if ok and valid(cm) then
            pcall(function() cm.MaxWalkSpeed = CONFIG.CivilWalkSpeed end)
        end
    elseif rec.kind == "police" then
        setFaction(ch, CONFIG.CopFaction)
    elseif rec.kind == "gangster" then
        setFaction(ch, CONFIG.GangsterFaction)
    end
end

local function despawnRecord(rec, reason)
    -- Só toca o que está no conjunto vivo (nome + endereço). Fora dele, a referência pode ser
    -- memória já liberada: descarta sem chamar IsValid/método.
    local spLive = rec.spawner ~= nil and isLive(rec.spawner, rec.spawnerName)
    local chLive = rec.char ~= nil and isLive(rec.char, rec.charName)
    if spLive then detachAndDestroySpawner(rec.spawner, chLive and rec.char or nil) end
    if chLive then destroyActor(rec.char) end
    rec.spawner, rec.char = nil, nil
    rec.spawnerName, rec.charName = nil, nil
    S.stats.despawned = (S.stats.despawned or 0) + 1
    dbg("despawn (" .. tostring(reason or "?") .. "): " .. tostring(rec.kind))
end

local function markDead(rec, reason)
    if rec.dead then return end
    rec.dead = true
    despawnRecord(rec, reason)
end

local function adopt(rec, t)
    local inst = spawnedInstance(rec.spawner)
    if not inst then
        if t - (rec.t0 or t) > CONFIG.SpawnTimeoutSec then
            detachAndDestroySpawner(rec.spawner, nil)
            rec.spawner = nil
            rec.dead = true
            S.stats.despawned = (S.stats.despawned or 0) + 1
            dbg("timeout de spawn: " .. tostring(rec.kind))
        end
        return false
    end
    addTag(inst, CONFIG.ActorTag)
    local kindTag = CONFIG.KindTags[rec.kind]
    if kindTag then addTag(inst, kindTag) end
    rec.char = inst
    rec.charName = nameOf(inst)
    liveAdd(inst)
    -- Solta a instância antes de destruir o spawner (senão bAutoDestroy a leva junto).
    detachAndDestroySpawner(rec.spawner, inst)
    rec.spawner = nil
    rec.spawnerName = nil
    rec.phase = "walking"
    rec.adoptedAt = t
    rec.legs = 0
    setupChar(rec)
    S.stats.spawned = (S.stats.spawned or 0) + 1
    dbg("adotado: " .. tostring(rec.kind) .. " " .. tostring(rec.charName))
    return true
end

local function spawnOne(forcedKind, ctx)
    ctx = ctx or playerContext()
    if not ctx then S.lastSpawnReason = "sem ctx"; return false end
    refreshObjectives()
    local tries = forcedKind and 1 or math.min(CONFIG.MaxSpawnsPerTick + 2, 3)
    for _ = 1, tries do
        local kind = forcedKind or chooseKind()
        local path = pick(kindList(kind))
        local cls = path and getClass(path) or nil
        if not cls then S.lastSpawnReason = "sem classe " .. tostring(path) end
        if cls then
            local loc, roadKey, sampleIdx, side = spawnPointNear(ctx)
            if not loc then S.lastSpawnReason = "sem ponto" end
            if loc then
                local yaw = math.random() * 360
                local spawner = spawnSpawner(path, loc, { Pitch = 0, Yaw = yaw, Roll = 0 })
                if not spawner then
                    S.lastSpawnReason = string.format("spawner nil em %.0f,%.0f,%.0f", loc.X, loc.Y, loc.Z)
                end
                if spawner then
                    S.lastSpawnReason = "ok"
                    local rec = {
                        kind = kind,
                        spawner = spawner,
                        spawnerName = nameOf(spawner),
                        phase = "spawning",
                        t0 = now(),
                        roadKey = roadKey,
                        sampleIdx = sampleIdx,
                        side = side or ((math.random() < 0.5) and -1 or 1),
                        sampleDir = (math.random() < 0.5) and -1 or 1,
                    }
                    S.peds[#S.peds + 1] = rec
                    liveAdd(spawner)
                    dbg("spawn pedido: " .. tostring(kind) .. " " .. tostring(spawner))
                    return true
                end
            end
        end
        if forcedKind then break end
    end
    return false
end

---------------------------------------------------------------------------
-- Reação a crimes (processada no tick, nunca no callback do barramento)
---------------------------------------------------------------------------
local function reactToThreat(th)
    local ctx = playerContext()
    if not ctx then return end
    local t = now()
    -- byPlayer=false = tiro de NPC (MCC emite para todo atirador). Civil foge de qualquer tiro;
    -- policial/gangster só reage ao tiro do jogador. nil (evento antigo/sem o campo) mantém o
    -- comportamento anterior.
    local byPlayer = th.byPlayer
    for _, rec in ipairs(S.peds) do
        local ch = rec.char
        if ch and not rec.dead and isLive(ch, rec.charName) then
            local cl = locOf(ch)
            if cl then
                local d2 = dist2(cl, th)
                if rec.kind == "civil" then
                    if d2 <= CONFIG.PanicRadius ^ 2 and t >= (rec.panicUntil or 0) then
                        rec.panicUntil = t + CONFIG.PanicSec
                        rec.pauseUntil = nil
                        rec.legUntil = nil
                        rec.stuckFor = 0
                        local mcc = rawget(_G, "MCC_API")
                        local ok = false
                        if type(mcc) == "table" and type(mcc.fleeFrom) == "function" then
                            ok = pcall(mcc.fleeFrom, ch, th)
                        end
                        if not ok then
                            local ctrl = controllerOf(ch)
                            if ctrl then pcall(function() ctrl:ForceToPanic(true, false) end) end
                        end
                        S.stats.panic = (S.stats.panic or 0) + 1
                    end
                elseif byPlayer ~= false and not rec.hostile and d2 <= CONFIG.ReactRadius ^ 2 then
                    if not (rec.kind == "police" and deferPolice()) then
                        if makeHostile(rec, ctx.player) then
                            rec.hostile = true
                            rec.hostileAt = t
                            rec.pauseUntil = nil
                            rec.legUntil = nil
                            local ctrl = controllerOf(ch)
                            if ctrl then pcall(function() ctrl:StopMovement() end) end
                            S.stats.hostile = (S.stats.hostile or 0) + 1
                            dbg("hostil: " .. tostring(rec.kind) .. " " .. tostring(rec.charName))
                        end
                    end
                end
            end
        end
    end
end

-- O callback só guarda a última posição do crime. O tick seguinte renova o conjunto vivo e
-- processa em lote (tiro automático não dispara uma varredura por evento).
local function onThreat(event, data)
    if type(data) ~= "table" then return end
    -- Vítima morta sai do conjunto vivo na hora: o tick seguinte não pode chamar getter de
    -- posição num ator que o jogo vai destruir (crash 15:41:38). addrOf só lê o ponteiro.
    if event == "civilian_killed" and data.victim ~= nil then
        local ad = addrOf(data.victim)
        if ad then
            if S.live then S.live[ad] = nil end
            for _, rec in ipairs(S.peds) do
                if not rec.dead and addrOf(rec.char) == ad then
                    rec.dead = true
                    break
                end
            end
        end
    end
    local l = data.location
    if type(l) ~= "table" or type(l.X) ~= "number" or type(l.Y) ~= "number" then return end
    S.pendingThreat = { X = l.X, Y = l.Y, Z = l.Z or 0, t = now(), byPlayer = data.byPlayer }
    if _G.PEDESTRIANS_TEST_MODE then dbg("ameaça enfileirada: " .. tostring(event)) end
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function checkWorld()
    local w = GS.GetWorld()
    if not valid(w) then
        S.worldName, S.worldAddr = nil, nil
        return nil
    end
    local addr = addrOf(w)
    local name = nameOf(w)
    if S.worldAddr ~= nil and (S.worldAddr ~= addr or S.worldName ~= name) then
        -- Troca de mapa: a engine já destruiu os atores; esquece sem tocar em nada guardado.
        S.peds = {}
        S.live = {}
        S.swept = false
        S.liveAt = nil
        S.objectives = {}
        S.objectivesAt = nil
        S.missionSubsystem = nil
        S.pendingThreat = nil
        S.nextSpawnAt = 0
        log("mundo mudou: estado de peds esquecido")
    end
    S.worldAddr, S.worldName = addr, name
    return w
end

-- Varredura única por estado Lua novo/mapa novo: destrói spawners e peds órfãos de uma carga
-- anterior. Só atores com a NOSSA tag são tocados.
local function sweepOrphans()
    local list = actorsWithTag(CONFIG.ActorTag)
    for _, a in ipairs(list) do
        local comp = nil
        pcall(function() comp = a.ActorSpawner end)
        if valid(comp) then
            pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
        end
        destroyActor(a)
    end
    S.peds = {}
    S.live = {}
    S.swept = true
    if #list > 0 then log("varredura: " .. #list .. " ator(es) órfão(s) removido(s)") end
end

local function clearAll(reason)
    -- Chamado pelo tick, pelo menu e pela API: renova o conjunto vivo antes de tocar em
    -- referência guardada que pode ter sido destruída desde o último tick.
    if valid(GS.GetWorld()) then refreshLive() end
    for i = #S.peds, 1, -1 do
        despawnRecord(S.peds[i], reason)
    end
    S.peds = {}
    -- Restos sem registro (ex.: spawner criado e estado perdido) com a nossa tag.
    for _, a in ipairs(actorsWithTag(CONFIG.ActorTag)) do
        local comp = nil
        pcall(function() comp = a.ActorSpawner end)
        if valid(comp) then
            pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
        end
        destroyActor(a)
    end
    S.live = {}
end

local function despawnKind(kind)
    if kind ~= "police" and kind ~= "gangster" then return end
    if valid(GS.GetWorld()) then refreshLive() end
    for i = #S.peds, 1, -1 do
        local rec = S.peds[i]
        if rec.kind == kind then
            despawnRecord(rec, "opção desligada")
            table.remove(S.peds, i)
        end
    end
end

local function trimToMax(ctx)
    local max = densityMax()
    while #S.peds > max do
        local worstIdx, worstD = nil, -1
        for i, rec in ipairs(S.peds) do
            local o = rec.char or rec.spawner
            local nm = rec.charName or rec.spawnerName
            local l = (o and isLive(o, nm)) and locOf(o) or nil
            local d = l and dist2(l, ctx.playerLoc) or 1e18
            if d > worstD then worstD, worstIdx = d, i end
        end
        if not worstIdx then break end
        despawnRecord(S.peds[worstIdx], "densidade")
        table.remove(S.peds, worstIdx)
    end
end

local function updatePed(rec, ctx, t)
    local ch = rec.char
    if not isLive(ch, rec.charName) then
        rec.dead = true
        return
    end
    local cl = locOf(ch)
    if not cl then return end

    -- Hostil: quem luta é a IA nativa; aqui só cuidamos de despawn de distância.
    if rec.hostile then
        if dist2(cl, ctx.playerLoc) > CONFIG.HostileDespawnDistance
            and not inView(ctx.camLoc, ctx.camFwd, cl) then
            markDead(rec, "hostil longe")
        end
        return
    end

    -- Pânico do MCC: não emitir MoveTo por cima da fuga.
    if t < (rec.panicUntil or 0) or mccIsFleeing(ch) then
        rec.panicUntil = math.max(rec.panicUntil or 0, t + 1)
        return
    end

    -- Despawn normal por distância (fora da vista).
    if dist2(cl, ctx.playerLoc) > CONFIG.DespawnDistance
        and not inView(ctx.camLoc, ctx.camFwd, cl) then
        markDead(rec, "longe")
        return
    end

    local ctrl = controllerOf(ch)
    if not ctrl then
        rec.noCtrlSince = rec.noCtrlSince or t
        if t - rec.noCtrlSince > CONFIG.NoControllerTimeoutSec then
            markDead(rec, "sem controller")
        end
        return
    end
    rec.noCtrlSince = nil

    if rec.pauseUntil then
        if t < rec.pauseUntil then return end
        rec.pauseUntil = nil
    end

    if not rec.legUntil or t >= rec.legUntil then
        beginLeg(rec, ctx, t)
        return
    end

    -- Watchdog de travamento: parado por StuckSec, escolhe outra perna/pausa.
    if not rec.lastCheckAt or t - rec.lastCheckAt >= CONFIG.StuckCheckSec then
        rec.lastCheckAt = t
        local ok, v = pcall(function() return ch:GetVelocity() end)
        local speed = 0
        if ok and type(v) == "table" then
            speed = math.sqrt((v.X or 0) ^ 2 + (v.Y or 0) ^ 2)
        end
        if speed < CONFIG.StuckSpeed then
            rec.stuckFor = (rec.stuckFor or 0) + CONFIG.StuckCheckSec
        else
            rec.stuckFor = 0
        end
        if rec.stuckFor >= CONFIG.StuckSec then
            rec.stuckFor = 0
            beginLeg(rec, ctx, t)
        end
    end
end

local function updatePeds(ctx, t)
    for i = #S.peds, 1, -1 do
        local rec = S.peds[i]
        if rec.dead then
            table.remove(S.peds, i)
        elseif rec.spawner then
            if not isLive(rec.spawner, rec.spawnerName) then
                rec.dead = true
                table.remove(S.peds, i)
            else
                adopt(rec, t)
                if rec.dead then table.remove(S.peds, i) end
            end
        elseif rec.char then
            updatePed(rec, ctx, t)
            if rec.dead then table.remove(S.peds, i) end
        else
            table.remove(S.peds, i)
        end
    end
    trimToMax(ctx)
end

local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        S.active = false
        clearAll("menu")
        unpinAll()
        log("desligado")
    else
        log("ligado")
    end
end

local function setDensity(v)
    if not CONFIG.DensityMax[v] then return end
    CONFIG.Density = v
end

local function setMissions(v)
    CONFIG.ActiveInMissions = v == true
end

local function setPolice(v)
    CONFIG.SpawnPolice = v == true
    if not CONFIG.SpawnPolice then despawnKind("police") end
end

local function setGangsters(v)
    CONFIG.SpawnGangsters = v == true
    if not CONFIG.SpawnGangsters then despawnKind("gangster") end
end

local function Tick()
    local world = checkWorld()
    if not world then return end

    if not S.swept then sweepOrphans() end

    local mode = progressionName()
    S.modeName = mode
    local fr = nil
    if mode then fr = mode:lower():find(CONFIG.FreeRideTagMatch, 1, true) ~= nil end
    local allowed = (fr == true and CONFIG.ActiveInFreeRide) or (fr == false and CONFIG.ActiveInMissions)
    local want = S.enabled and allowed == true
    if want ~= S.active then
        S.active = want
        log(want and "ativo" or "inativo")
        if not want then
            clearAll("inativo")
            unpinAll()
        end
    end
    if not S.active then return end

    local t = now()
    preloadClasses(t)

    local ctx = playerContext()
    if not ctx then return end
    if gamePaused() then return end
    if menuOpen() then return end
    if playerBlocked(ctx.pc) then return end
    if not playerAlive(ctx.player) then return end

    -- Renovado a cada tick, antes de qualquer getter de posição: um ped destruído entre duas
    -- renovações derrubava o UE4SS (crash 15:41:38). Custo medido: ~1,6 ms com 12 atores.
    if #S.peds > 0 then refreshLive() end

    if S.pendingThreat then
        local th = S.pendingThreat
        S.pendingThreat = nil
        if t - th.t <= CONFIG.ThreatMaxAgeSec then
            refreshLive()               -- estado fresco antes de tocar em qualquer personagem
            reactToThreat(th)
        end
    end

    updatePeds(ctx, t)

    if #S.peds < densityMax() and t >= (S.nextSpawnAt or 0) then
        local ok = spawnOne(nil, ctx)
        S.nextSpawnAt = t + (ok and densityInterval() or 1.0)
    end
end

local function safeTick()
    local ok, err = pcall(Tick)
    if not ok then log("ERRO no tick: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- API pública e barramento
---------------------------------------------------------------------------
local function countKind(kind)
    local n = 0
    for _, rec in ipairs(S.peds) do if rec.kind == kind and not rec.dead then n = n + 1 end end
    return n
end

local function Status()
    return {
        enabled = S.enabled == true,
        active = S.active == true,
        mode = S.modeName,
        density = CONFIG.Density,
        max = densityMax(),
        count = #S.peds,
        civil = countKind("civil"),
        police = countKind("police"),
        gangster = countKind("gangster"),
        hostile = S.stats.hostile or 0,
        panicked = S.stats.panic or 0,
        spawned = S.stats.spawned or 0,
        despawned = S.stats.despawned or 0,
        classes = (function()
            local n = 0
            for _ in pairs(S.bpClassCache or {}) do n = n + 1 end
            return n
        end)(),
    }
end

local function DespawnAll()
    clearAll("api")
    return true
end

_G.MafiaPedestrians = {
    State = S,
    Config = CONFIG,
    Tick = Tick,
    Status = Status,
    SpawnOne = function(kind)
        preloadClasses(now())          -- API de teste pode ser chamada antes do primeiro tick
        return spawnOne(kind, playerContext())
    end,
    DespawnAll = DespawnAll,
    SetEnabled = setEnabled,
    SetDensity = setDensity,
    SetMissions = setMissions,
    SetPolice = setPolice,
    SetGangsters = setGangsters,
    Shutdown = function()
        setEnabled(false)
        clearAll("shutdown")
        unpinAll()
    end,
}

-- Barramento MFR: um ouvinte por dono; recarregar substitui. O callback só enfileira.
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.on) == "function" then
        bus.on("shots_fired", "MafiaPedestrians", function(data) onThreat("shots_fired", data) end)
        bus.on("civilian_killed", "MafiaPedestrians", function(data) onThreat("civilian_killed", data) end)
    end
end

-- Menu F12 (MafiaFreeRide). A mudança vale no próximo tick (<= UpdateIntervalMs).
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function"
        and not _G.PEDESTRIANS_TEST_MODE and not S.menuRegistered then
        S.menuRegistered = true
        bus.registerModule({
            id = CONFIG.ModuleId,
            name = T("Pedestres (vida nas ruas)", "Pedestrians (street life)"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                    get = function() return CONFIG.ActiveInMissions == true end,
                    set = function(v) setMissions(v) end,
                },
                {
                    id = "density", name = T("Densidade", "Density"), kind = "choice",
                    values = { "baixa", "normal", "alta" },
                    labels = {
                        baixa = T("baixa (6)", "low (6)"),
                        normal = T("normal (12)", "normal (12)"),
                        alta = T("alta (18)", "high (18)"),
                    },
                    get = function() return CONFIG.Density end,
                    set = function(v) setDensity(v) end,
                },
                {
                    id = "police", name = T("Policiais nas ruas", "Police on the streets"), kind = "bool",
                    get = function() return CONFIG.SpawnPolice == true end,
                    set = function(v) setPolice(v) end,
                },
                {
                    id = "gangsters", name = T("Gangsters (bandidos)", "Gangsters (bandits)"), kind = "bool",
                    get = function() return CONFIG.SpawnGangsters == true end,
                    set = function(v) setGangsters(v) end,
                },
            },
        })
    end
end

-- Loop próprio com cancelamento por geração (recarga por dofile cancela o antigo).
if not _G.PEDESTRIANS_TEST_MODE then
    if _G.PEDESTRIANS_loop then pcall(CancelDelayedAction, _G.PEDESTRIANS_loop) end
    local gen = {}
    _G.PEDESTRIANS_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.PEDESTRIANS_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.PEDESTRIANS_loop = handle
end

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; menu F12)"
    .. (_G.PEDESTRIANS_TEST_MODE and " (modo de teste: sem loop)" or ""))
