-- MafiaJobs: trabalhos de motorista e transporte de cargas no Free Ride.
--
--   TAXI CLANDESTINO (H)  - com o jogador dirigindo um carro que nao seja de missao, um cliente
--                           nasce num ponto de rua proximo, senta no banco de passageiro e o
--                           jogador o leva a um ponto de rua/PlayerStart a 200-600 m. Pagamento
--                           na chegada (<= 15 m e <= 20 km/h), com gorjeta por rapidez e estado.
--   ENTREGA (J)           - uma encomenda (prop do jogo) e anexada ao carro; entrega a 300-800 m
--                           com tempo limite. A carga some se o carro explodir/for destruido.
--   CARGA/CONTRABANDO (K) - carga licita (vinho/mercadorias) ou ilicita (drogas/armas) entre
--                           pontos de vila (PlayerStarts) ou de rua. Se a policia ja estiver no
--                           encalco (MafiaPolice) e ver o jogador, o procurado sobe.
--   CANCELAR (L)          - abandona o trabalho atual, sem pagamento.
--
-- Salvaguardas: so no Free Ride (interruptor para missoes, padrao desligado), fora de job/
-- atividade, cinematica/input bloqueado, menu F12 aberto, jogo pausado e roubo em andamento.
-- Um trabalho por vez, cooldown, sem tocar em atores de missao (tag), sem save/missao.
-- UI: HUD de uma linha no topo (estilo nativo via _G.MafiaUI.StyleText quando existe) e toast
-- curto via _G.MafiaUI.Toast; ganchos: se _G.MafiaUI.Objective existir, ele e usado no lugar do
-- HUD proprio (e ObjectiveEnd ao esconder).
--
-- Recarga segura: cancela o loop anterior (_G.MAFIAJOBS_loop), chama Cleanup da API anterior,
-- registra as teclas uma unica vez por estado Lua e despacha por _G.MafiaJobs.OnKey. Atores
-- criados levam as tags MafiaJobsClient/MafiaJobsCargo/MafiaJobsSpawner e sao varridos por
-- GetAllActorsWithTag na primeira carga com mundo (nunca FindAllOf/FindFirstOf).
-- Teste pela ponte: _G.MAFIAJOBS_TEST_MODE = true antes do dofile (sem teclas nem loop; Tick()
-- manual; logs tambem em _G.MAFIAJOBS_logbuf).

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
    ModuleId = "jobs",
    StartEnabled = true,
    ActiveInMissions = false,      -- missoes podem ter sequencias de direcao; padrao desligado
    UpdateIntervalMs = 500,

    -- Teclas contextuais (so agem dirigindo; L cancela). H foi sugerida pelo usuario.
    KeyTaxi = Key.H,
    KeyDelivery = Key.J,
    KeyCargo = Key.K,
    KeyCancel = Key.L,

    CooldownSec = 10,
    AbandonSec = 5,                -- s fora do carro antes de falhar
    MinCarHealth = 0.10,           -- GetHealthRatio abaixo disto nao aceita o carro

    -- Destinos por tipo (cm). Taxi 200-600 m; entregas/cargas 300-800 m.
    TaxiMinDist = 20000, TaxiMaxDist = 60000,
    DeliveryMinDist = 30000, DeliveryMaxDist = 80000,
    CargoMinDist = 30000, CargoMaxDist = 80000,
    DestMaxDz = 4500,              -- cm: destino no mesmo nivel (evita rua no pe do morro)
    DestRelaxedDz = 15000,         -- segunda tentativa se nada for achado
    DestTagExclude = { "race", "horse", "stealth", "challenge" }, -- PlayerStart de desafio
    PlayerStartCacheSec = 20,

    -- Cliente do taxi.
    ClientSpawnMin = 700, ClientSpawnMax = 3000, ClientSpawnDesired = 1400,
    ClientSpawnDz = 2500,
    ClientFallbackSide = 380,      -- cm ao lado do carro se nao houver ponto de rua perto
    ClientSpawnTimeoutSec = 7,
    ClientWalkSec = 1.0,           -- pausa curta depois do spawn antes de sentar
    ClientSeatTimeoutSec = 8,
    ClientExitFallbackSec = 2.5,
    ClientLingerSec = 20,          -- depois de sair, some se estiver longe...
    ClientMaxLingerSec = 120,      -- ...ou sempre depois disto
    ClientForgetDist = 15000,

    -- Chegada (a mesma para os tres tipos).
    ArriveRadius = 1500,           -- cm (15 m)
    ArriveMaxSpeed = 556,          -- cm/s (20 km/h)

    -- Pagamento. Distancia em metros, valores em Dinari.
    ParSpeed = 650, ParBuffer = 18,-- s: par = distancia/ParSpeed + ParBuffer (gorjeta por rapidez)
    TaxiBase = 45, TaxiPerMeter = 0.08,
    TaxiSpeedTip = 0.20, TaxiStateTip = 0.10,
    DeliveryBase = 60, DeliveryPerMeter = 0.10, DeliveryTimeBonus = 0.15,
    CargoBase = 100, CargoPerMeter = 0.12,
    CargoIllicitBase = 160, CargoIllicitPerMeter = 0.18,
    TimeLimitSec = 300,            -- entregas/cargas; 0 desliga

    IllicitChance = 0.25,          -- chance de a carga do K ser ilicita
    SmuggleReportCooldown = 20,    -- s entre aumentos de procurado por contrabando visto

    HudY = 54, HudZ = 45, HudScale = 1.10,
    ToastSec = 3,
    CargoZOffset = 170,            -- cm acima do centro do carro (carga no teto)

    -- Props do jogo (classes Blueprint carregadas por LoadAsset e fixadas no RootSet).
    PropPackage = "/Game/Nero/Environment/Props/Generic/Containers/BoxWooden_03/BP_BoxWooden_03_Bread_01_a.BP_BoxWooden_03_Bread_01_a_C",
    PropWine = "/Game/Nero/Environment/Props/Generic/Containers/BoxWhiskey_01/BP_BoxWhiskey_01_a.BP_BoxWhiskey_01_a_C",
    PropMerch = "/Game/Nero/Environment/Props/Generic/Containers/BoxWooden_01/BP_BoxWooden_01_Oranges_01_a.BP_BoxWooden_01_Oranges_01_a_C",
    PropContraband = "/Game/Nero/Environment/Locations/HorseFarm/Props/Blueprints/BP_BoxDrugs_01_c.BP_BoxDrugs_01_c_C",
    PropWeapons = "/Game/Nero/Environment/Props/Generic/Containers/WeaponsCrateBig_01/BP_WeaponStorageCrateBig_01_a.BP_WeaponStorageCrateBig_01_a_C",
    UseWeaponCrate = true,         -- metade das cargas ilicitas usa a caixa de armas

    -- Spawners de civil do proprio jogo (verificados no MafiaEconomy).
    NpcSpawners = {
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Male.BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Female.BP_Spawner_Char_Civ_Townsfolk_Regular_Female_C",
    },

    -- Carro com tag contendo um destes nunca serve (protecao de missao/job).
    MissionTagSubstrings = {
        "mission", "quest", "objective", "story", "cine", "scripted",
        "job", "activity", "chase", "plot", "checkpoint", "nocarjack",
    },
}

local TEST_MODE = rawget(_G, "MAFIAJOBS_TEST_MODE") == true
if TEST_MODE then _G.MAFIAJOBS_logbuf = {} end

local function log(msg)
    local line = "[MafiaJobs] " .. tostring(msg)
    print(line .. "\n")
    if TEST_MODE then
        local buf = _G.MAFIAJOBS_logbuf
        buf[#buf + 1] = line
    end
end

math.randomseed(os.time())

-- Recarga no mesmo estado Lua: cancela o loop anterior e limpa o trabalho dele ANTES de
-- substituir a API. Os atores criados levam tags e tambem seriam varridos no primeiro tick.
if _G.MAFIAJOBS_loop then
    pcall(CancelDelayedAction, _G.MAFIAJOBS_loop)
    _G.MAFIAJOBS_loop = nil
end
do
    local prevApi = rawget(_G, "MafiaJobs")
    if type(prevApi) == "table" and type(prevApi.Cleanup) == "function" then
        pcall(prevApi.Cleanup, "recarga")
    end
end

---------------------------------------------------------------------------
-- Utilitarios de UObject (pcall nao protege access violation: sempre valid() antes)
---------------------------------------------------------------------------
local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function alive(o)
    if not valid(o) then return false end
    local ok, dead = pcall(function() return o.bActorIsBeingDestroyed end)
    return not (ok and dead == true)
end

local function addrOf(o)
    if o == nil or type(o) ~= "userdata" then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local function fullName(o)
    local ok, n = pcall(function() return o:GetFullName() end)
    return ok and n or "?"
end

local function addTag(actor, tag)
    if not alive(actor) then return end
    local ok, has = pcall(function() return actor:ActorHasTag(FName(tag)) end)
    if ok and has then return end
    pcall(function()
        local tags = actor.Tags
        tags[#tags + 1] = FName(tag)
    end)
end

local function destroy(actor)
    if alive(actor) then pcall(function() actor:K2_DestroyActor() end) end
end

local function dist3(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return math.huge end
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function yawRad(rot)
    if type(rot) == "table" and type(rot.Yaw) == "number" then return math.rad(rot.Yaw) end
    return 0
end

---------------------------------------------------------------------------
-- Classes nativas (/Script: vivem o processo inteiro; StaticFindObject seguro)
---------------------------------------------------------------------------
local NATIVE = {}
local function native(path)
    local o = NATIVE[path]
    if valid(o) then return o end
    local ok, found = pcall(StaticFindObject, path)
    if ok and valid(found) then NATIVE[path] = found; return found end
    return nil
end

---------------------------------------------------------------------------
-- Classes Blueprint (/Game: LoadAsset uma vez + fixacao no RootSet)
-- Regra do workspace: nunca guardar UClass de BP sem RootSet; nunca StaticFindObject /Game.
---------------------------------------------------------------------------
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000
local ASSETS = {}
local ASSET_FAIL_AT = {}
local pinObject -- definido abaixo

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAJOBS_PIN")
    if valid(lib) then return lib end
    local libCls = native("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local engine = UEHelpers.GetEngine()
        local vp = valid(engine) and engine.GameViewport or nil
        local w = valid(vp) and vp.World or nil
        local gi = valid(w) and w.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    if not (valid(libCls) and valid(pkg)) then return nil end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName("MafiaJobs_Pin"), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: nao criou o objeto de fixacao"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: fixacao fora do RootSet"); return nil end
    _G.MAFIAJOBS_PIN = created
    return created
end

pinObject = function(o)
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

local function gameAsset(path)
    local o = ASSETS[path]
    if o ~= nil then
        if valid(o) and not condemned(o) then return o end
        ASSETS[path] = nil
    end
    local failAt = ASSET_FAIL_AT[path]
    local nowS = os.time()
    if failAt and nowS - failAt < 20 then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    if not ok or not valid(loaded) or condemned(loaded) then
        ASSET_FAIL_AT[path] = nowS
        return nil
    end
    if not pinObject(loaded) then
        ASSET_FAIL_AT[path] = nowS
        log("nao fixou a classe: " .. path)
        return nil
    end
    ASSET_FAIL_AT[path] = nil
    ASSETS[path] = loaded
    return loaded
end

local function unpinAll()
    local lib = rawget(_G, "MAFIAJOBS_PIN")
    if valid(lib) then pcall(function() lib.Objects:Empty() end) end
    for path in pairs(ASSETS) do ASSETS[path] = nil end
end

---------------------------------------------------------------------------
-- Mundo, jogador e tempo
---------------------------------------------------------------------------
-- Mundo/pawn sem FindAllOf: GameViewport.World + GameplayStatics(GetPlayerPawn). Este caminho
-- (o mesmo do MafiaFreeRide/MafiaPolice) tambem funciona se o mod rodar num estado Lua avulso,
-- onde o UEHelpers original faria FindAllOf a cada GetPlayer.
local function world()
    local ok, engine = pcall(function() return UEHelpers.GetEngine() end)
    if not (ok and valid(engine)) then return nil end
    local vp = engine.GameViewport
    if not valid(vp) then return nil end
    local w = vp.World
    if valid(w) then return w end
    return nil
end

local function player()
    local w = world()
    if not valid(w) then return nil end
    local ok, p = pcall(function()
        return UEHelpers.GetGameplayStatics():GetPlayerPawn(w, 0)
    end)
    if ok and valid(p) then return p end
    return nil
end

local function playerController()
    local w = world()
    if not valid(w) then return nil end
    local ok, pc = pcall(function()
        return UEHelpers.GetGameplayStatics():GetPlayerController(w, 0)
    end)
    if ok and valid(pc) then return pc end
    return nil
end

local function gameTime()
    local gs, w = UEHelpers.GetGameplayStatics(), world()
    if valid(gs) and valid(w) then
        local ok, t = pcall(function() return gs:GetTimeSeconds(w) end)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

local function gamePaused()
    local gs, w = UEHelpers.GetGameplayStatics(), world()
    if not (valid(gs) and valid(w)) then return true end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function menuOpen()
    local m = rawget(_G, "MafiaMenu")
    if type(m) == "table" and type(m.IsOpen) == "function" then
        local ok, r = pcall(m.IsOpen)
        return ok and r == true
    end
    return false
end

local function inputBlocked()
    local pc = playerController()
    if not valid(pc) then return false end
    local okA, a = pcall(function() return pc:IsMoveInputIgnored() end)
    if okA and a == true then return true end
    local okB, b = pcall(function() return pc:IsInputEnabled() end)
    if okB and b == false then return true end
    return false
end

---------------------------------------------------------------------------
-- Barramento de eventos (_G.MFR)
---------------------------------------------------------------------------
local MFR = rawget(_G, "MFR")
if type(MFR) ~= "table" then
    _G.MFR = { listeners = {} }
    function _G.MFR.on(event, owner, fn)
        local list = _G.MFR.listeners[event] or {}
        _G.MFR.listeners[event] = list
        list[owner] = fn
    end
    function _G.MFR.emit(event, data)
        for owner, fn in pairs(_G.MFR.listeners[event] or {}) do
            local ok, err = pcall(fn, data)
            if not ok then print(string.format("[MFR] ouvinte %s de %s falhou: %s\n", owner, event, tostring(err))) end
        end
    end
    MFR = _G.MFR
end

local function emit(event, data)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then pcall(bus.emit, event, data) end
end

---------------------------------------------------------------------------
-- Estado
---------------------------------------------------------------------------
local S = {
    version = 1,
    enabled = CONFIG.StartEnabled,
    job = nil,
    leftovers = {},
    hud = {},
    worldName = nil,
    worldAddr = nil,
    swept = false,
    menuRegistered = false,
    lastMenuTry = 0,
    cooldownUntil = 0,
    modeCache = nil,
    modeAt = 0,
    psCache = nil,
    lastSmuggleAt = 0,
    fallbackToast = nil,
    fallbackToastUntil = 0,
}

do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.getSetting) == "function" then
        S.enabled = mfr.getSetting(CONFIG.ModuleId, "enabled", CONFIG.StartEnabled) == true
        CONFIG.ActiveInMissions = mfr.getSetting(CONFIG.ModuleId, "missions", CONFIG.ActiveInMissions) == true
        local il = tonumber(mfr.getSetting(CONFIG.ModuleId, "illicit", CONFIG.IllicitChance))
        if il then CONFIG.IllicitChance = math.max(0, math.min(1, il)) end
    end
end

local failJob, finishSuccess -- atribuidos depois (usados pelos passos)

---------------------------------------------------------------------------
-- HUD e avisos
---------------------------------------------------------------------------
local function uiObjective(line)
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Objective) == "function" then
        local ok, r = pcall(ui.Objective, line)
        return ok and r ~= false
    end
    return false
end

local function hudEnsure()
    local h = S.hud
    if valid(h.widget) and valid(h.text) then return true end
    if h.failedAt and os.time() - h.failedAt < 30 then return false end
    local ok, err = pcall(function()
        local w = world()
        if not valid(w) then error("sem mundo") end
        local gi = UEHelpers.GetGameplayStatics():GetGameInstance(w)
        if not valid(gi) then error("sem GameInstance") end
        local uwCls = native("/Script/UMG.UserWidget")
        local wtCls = native("/Script/UMG.WidgetTree")
        local cpCls = native("/Script/UMG.CanvasPanel")
        local tbCls = native("/Script/UMG.TextBlock")
        if not (uwCls and wtCls and cpCls and tbCls) then error("classes UMG ausentes") end
        local wdg = StaticConstructObject(uwCls, gi, 0)
        if not valid(wdg) then error("UserWidget nao construido") end
        local tree = StaticConstructObject(wtCls, wdg, 0)
        if not valid(tree) then error("WidgetTree nao construida") end
        wdg.WidgetTree = tree
        local canvas = StaticConstructObject(cpCls, tree, 0)
        tree.RootWidget = canvas
        local text = StaticConstructObject(tbCls, tree, 0)
        if not (valid(canvas) and valid(text)) then error("Canvas/TextBlock nao construidos") end
        local slot = canvas:AddChildToCanvas(text)
        if valid(slot) then
            slot:SetAnchors({ Minimum = { X = 0.5, Y = 0 }, Maximum = { X = 0.5, Y = 0 } })
            slot:SetAlignment({ X = 0.5, Y = 0 })
            slot:SetAutoSize(true)
            slot:SetPosition({ X = 0, Y = CONFIG.HudY })
        end
        text:SetJustification(1) -- centro
        text:SetRenderScale({ X = CONFIG.HudScale, Y = CONFIG.HudScale })
        text:SetRenderTransformPivot({ X = 0.5, Y = 0 })
        local ui = rawget(_G, "MafiaUI")
        if type(ui) == "table" and type(ui.StyleText) == "function" then
            pcall(ui.StyleText, text, "hud")
        end
        wdg:AddToViewport(CONFIG.HudZ)
        wdg:SetVisibility(1) -- Collapsed
        S.hud = { widget = wdg, text = text, line = nil, shown = false }
    end)
    if not ok then
        log("HUD indisponivel: " .. tostring(err))
        S.hud = { failedAt = os.time() }
        return false
    end
    return true
end

local function hudShow(line)
    if uiObjective(line) then return end
    if not hudEnsure() then return end
    local h = S.hud
    if h.line ~= line then
        h.line = line
        pcall(function() h.text:SetText(FText(tostring(line))) end)
    end
    if not h.shown and valid(h.widget) then
        pcall(function() h.widget:SetVisibility(3) end) -- HitTestInvisible
        h.shown = true
    end
end

local function hudHide()
    local h = S.hud
    if valid(h.widget) then pcall(function() h.widget:SetVisibility(1) end) end
    h.shown = false
    h.line = nil
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.ObjectiveEnd) == "function" then pcall(ui.ObjectiveEnd) end
end

local function hudDestroy()
    local h = S.hud
    if valid(h.widget) then pcall(function() h.widget:RemoveFromParent() end) end
    S.hud = {}
end

local function toast(text, kind)
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Toast) == "function" then
        local ok = pcall(ui.Toast, tostring(text), CONFIG.ToastSec, kind)
        if ok then return end
    end
    -- Sem MafiaUI: usa a mesma linha do HUD como aviso curto.
    S.fallbackToast = tostring(text)
    S.fallbackToastUntil = gameTime() + CONFIG.ToastSec
    if hudEnsure() then hudShow(S.fallbackToast) end
end

---------------------------------------------------------------------------
-- Contexto e elegibilidade
---------------------------------------------------------------------------
local function missionSubsystem()
    local w = world()
    if not valid(w) then return nil end
    local lib = native("/Script/Engine.Default__SubsystemBlueprintLibrary")
    local cls = native("/Script/H13MissionSystem.H13MissionSubsystem")
    if not (valid(lib) and valid(cls)) then return nil end
    local ok, sub = pcall(function() return lib:GetWorldSubsystem(w, cls) end)
    if ok and valid(sub) then return sub end
    return nil
end

local function context()
    local t = os.time()
    if S.modeCache and t - S.modeAt < 3 then return S.modeCache end
    local sub = missionSubsystem()
    local tag, jobActive = nil, false
    if valid(sub) then
        pcall(function()
            local pm = sub:GetProgressionMode()
            if pm ~= nil then tag = pm.TagName:ToString() end
        end)
        pcall(function() jobActive = sub:IsActiveJobActivity() == true end)
    end
    local mission = tag ~= nil and not tag:lower():find("freeride", 1, true)
    local c = { tag = tag, mission = mission, jobActive = jobActive }
    S.modeCache, S.modeAt = c, t
    return c
end

local function tagsOf(actor)
    local list = {}
    local ok, tags = pcall(function() return actor.Tags end)
    if ok and tags then
        for i = 1, #tags do
            local ok2, s = pcall(function() return tags[i]:ToString() end)
            if ok2 and s then list[#list + 1] = s end
        end
    end
    return list
end

local function vehicleBlockedTag(v)
    for _, s in ipairs(tagsOf(v)) do
        local l = s:lower()
        for _, m in ipairs(CONFIG.MissionTagSubstrings) do
            if l:find(m, 1, true) then return s end
        end
    end
    return nil
end

local function healthRatio(v)
    if not alive(v) then return nil end
    local ok, r = pcall(function() return v:GetHealthRatio() end)
    if ok and type(r) == "number" then return r end
    return nil
end

local function freePassengerSeat(v)
    if not alive(v) then return nil end
    local ok, seats = pcall(function() return v:GetVehicleSeatsComponent() end)
    if not (ok and valid(seats)) then return nil end
    local okN, n = pcall(function() return seats:GetSeatsCount() end)
    if not (okN and type(n) == "number") then return nil end
    for i = 0, n - 1 do
        local okS, seat = pcall(function() return seats:GetSeat(i) end)
        if okS and valid(seat) then
            local okD, isDriver = pcall(function() return seat:IsDriverSeat() end)
            local okC, seated = pcall(function() return seat.SeatedCharacter end)
            if not (okD and isDriver == true) and not (okC and alive(seated)) then return seat end
        end
    end
    return nil
end

local function playerVehicle()
    local p, w = player(), world()
    if not (alive(p) and valid(w)) then return nil end
    local cls = native("/Script/H13Vehicles.H13Vehicle")
    if not valid(cls) then return nil end
    local gs = UEHelpers.GetGameplayStatics()
    local out = {}
    pcall(function() gs:GetAllActorsOfClass(w, cls, out) end)
    for i = 1, #out do
        local v = out[i]
        if type(v) == "userdata" and v.get then v = v:get() end
        if alive(v) then
            local ok, driving = pcall(function() return v:IsPlayerDriving() end)
            if ok and driving == true then return v end
        end
    end
    return nil
end

-- Recusa: o motivo em portugues vai para o log; o texto no idioma do jogo, para o toast.
local function refuse(pt, en) return false, pt, T(pt, en) end

local function canStart()
    if not S.enabled then return refuse("trabalhos desligados", "jobs are off") end
    local w = world()
    if not valid(w) then return refuse("sem mundo", "no world loaded") end
    if gamePaused() then return refuse("jogo pausado", "game paused") end
    if menuOpen() then return refuse("menu aberto", "menu open") end
    if inputBlocked() then return refuse("input bloqueado", "input blocked") end
    local c = context()
    if c.jobActive then return refuse("termine a atividade atual", "finish the current activity first") end
    if c.mission and not CONFIG.ActiveInMissions then return refuse("so no Free Ride", "Free Ride only") end
    if S.job then return refuse("ja tem um trabalho ativo (L cancela)", "a job is already active (L cancels)") end
    if gameTime() < S.cooldownUntil then return refuse("espere um pouco", "wait a moment") end
    if rawget(_G, "CARTHEFT_job") ~= nil then return refuse("termine o roubo primeiro", "finish the theft first") end
    return true
end

---------------------------------------------------------------------------
-- Destinos (amostras de rua do MafiaTraffic + PlayerStarts)
---------------------------------------------------------------------------
local function labelFromTag(tag)
    if type(tag) ~= "string" or tag == "" then return "ponto de entrega" end
    local loc = tag:match("(ch_%d+_[%w_]+)%.cp%d") or tag
    loc = loc:gsub("^ch_%d+_", ""):gsub("_", " ")
    if #loc > 28 then loc = loc:sub(1, 28) end
    return loc
end

local function playerStarts()
    local w = world()
    if not valid(w) then return {} end
    local wa, t = addrOf(w), os.time()
    local c = S.psCache
    if c and c.worldAddr == wa and t - c.at < CONFIG.PlayerStartCacheSec then return c.list end
    local cls = native("/Script/Engine.PlayerStart")
    if not valid(cls) then return {} end
    local out = {}
    pcall(function() UEHelpers.GetGameplayStatics():GetAllActorsOfClass(w, cls, out) end)
    local list = {}
    for i = 1, #out do
        local a = out[i]
        if type(a) == "userdata" and a.get then a = a:get() end
        if alive(a) then
            local loc = nil
            pcall(function() loc = a:K2_GetActorLocation() end)
            local tag = ""
            pcall(function() tag = a.PlayerStartTag:ToString() end)
            if loc then
                list[#list + 1] = { pos = { X = loc.X, Y = loc.Y, Z = loc.Z }, tag = tag }
            end
        end
    end
    S.psCache = { worldAddr = wa, at = t, list = list }
    return list
end

local function pickDestination(kind, origin)
    local minD, maxD
    if kind == "taxi" then minD, maxD = CONFIG.TaxiMinDist, CONFIG.TaxiMaxDist
    elseif kind == "delivery" then minD, maxD = CONFIG.DeliveryMinDist, CONFIG.DeliveryMaxDist
    else minD, maxD = CONFIG.CargoMinDist, CONFIG.CargoMaxDist end
    local desired = (minD + maxD) * 0.5
    local best, bestScore = nil, -1e18

    local function consider(p, label, extra)
        if type(p) ~= "table" or type(p.X) ~= "number" or type(p.Y) ~= "number" then return end
        local d = dist3(origin, p)
        local dz = math.abs((p.Z or origin.Z) - origin.Z)
        if d < minD or d > maxD or dz > CONFIG.DestMaxDz then return end
        local score = -math.abs(d - desired) * 0.001 + math.random() * 2 + (extra or 0)
        if score > bestScore then
            bestScore = score
            best = { X = p.X, Y = p.Y, Z = p.Z, name = label, dist = d }
        end
    end

    local function scanSamples(extra)
        local tr = rawget(_G, "MafiaTraffic")
        if type(tr) ~= "table" or type(tr.State) ~= "table" then return end
        local samples = tr.State.samples
        if type(samples) ~= "table" then return end
        for _, arr in pairs(samples) do
            if type(arr) == "table" then
                for i = 1, #arr do consider(arr[i], "ponto de rua", extra) end
            end
        end
    end

    -- Pontos de rua (amostras do MafiaTraffic) sao a primeira escolha: estao sobre a malha
    -- dirigivel. PlayerStarts entram como reserva e, na carga, como nome da regiao de entrega.
    scanSamples(1)

    local function scanPlayerStarts(relaxed)
        for _, ps in ipairs(playerStarts()) do
            local tag = ps.tag or ""
            local l = tag:lower()
            local skip = false
            for _, x in ipairs(CONFIG.DestTagExclude) do
                if l:find(x, 1, true) then skip = true; break end
            end
            if not skip then
                local extra = tag:find("Plotline.Main", 1, true) and 2 or 0
                if relaxed then extra = 0 end
                consider(ps.pos, labelFromTag(tag), extra)
            end
        end
    end

    if not best then scanPlayerStarts(false) end

    if not best then
        -- Segunda tentativa com tolerancia maior de altura (vale para vales/encostas).
        local old = CONFIG.DestMaxDz
        CONFIG.DestMaxDz = CONFIG.DestRelaxedDz
        local ok = pcall(function()
            scanSamples(1)
            scanPlayerStarts(true)
        end)
        CONFIG.DestMaxDz = old
        if not ok then CONFIG.DestMaxDz = old end
    end

    -- Carga: da um nome de vila/regiao ao ponto de rua (PlayerStart a menos de 300 m), sem
    -- trocar o destino por um PlayerStart inalcancavel.
    if best and kind == "cargo" then
        local nearest, nearestD = nil, 30000
        for _, ps in ipairs(playerStarts()) do
            local d = dist3(best, ps.pos)
            if d < nearestD then nearest, nearestD = ps, d end
        end
        if nearest then best.name = labelFromTag(nearest.tag) end
    end
    return best
end

---------------------------------------------------------------------------
-- Props e cliente
---------------------------------------------------------------------------
local function cargoPath(job)
    if job.kind == "delivery" then return CONFIG.PropPackage end
    if job.illicit then
        if CONFIG.UseWeaponCrate and math.random() < 0.5 then return CONFIG.PropWeapons end
        return CONFIG.PropContraband
    end
    if math.random() < 0.5 then return CONFIG.PropWine end
    return CONFIG.PropMerch
end

local function attachCargo(job)
    local car = job.vehicle
    local w = world()
    if not (alive(car) and valid(w)) then return false, "sem carro/mundo" end
    local loc = car:K2_GetActorLocation()
    local rot = car:K2_GetActorRotation()
    local spawnLoc = { X = loc.X, Y = loc.Y, Z = loc.Z + CONFIG.CargoZOffset }
    local cls = gameAsset(cargoPath(job))
    local prop = nil
    if cls then prop = w:SpawnActor(cls, spawnLoc, rot) end
    if not alive(prop) then
        local actorCls = native("/Script/Engine.Actor")
        if valid(actorCls) then
            prop = w:SpawnActor(actorCls, spawnLoc, rot)
            job.cargoPlaceholder = true
        end
    end
    if not alive(prop) then return false, "a carga nao spawnou" end
    addTag(prop, "MafiaJobsCargo")
    pcall(function() prop:SetActorEnableCollision(false) end)
    local root = nil
    pcall(function() root = prop:GetRootComponent() end)
    if valid(root) then
        pcall(function() root:SetSimulatePhysics(false) end)
        pcall(function() root:SetCollisionEnabled(0) end) -- NoCollision
    end
    pcall(function() prop:K2_AttachToActor(car, FName("None"), 1, 1, 1, false) end) -- KeepWorld
    job.cargo = prop
    if job.cargoPlaceholder then toast(T("Carga sem visual (prop indisponivel).", "Cargo has no model (prop unavailable)."), "warn") end
    log("carga anexada: " .. fullName(prop))
    return true
end

local function clientSpawnPoint(car)
    local origin = car:K2_GetActorLocation()
    local best, bestScore = nil, -1e18
    local tr = rawget(_G, "MafiaTraffic")
    if type(tr) == "table" and type(tr.State) == "table" and type(tr.State.samples) == "table" then
        for _, arr in pairs(tr.State.samples) do
            if type(arr) == "table" then
                for i = 1, #arr do
                    local p = arr[i]
                    if p and type(p.X) == "number" then
                        local d = dist3(origin, p)
                        local dz = math.abs((p.Z or origin.Z) - origin.Z)
                        if d >= CONFIG.ClientSpawnMin and d <= CONFIG.ClientSpawnMax and dz <= CONFIG.ClientSpawnDz then
                            local score = -math.abs(d - CONFIG.ClientSpawnDesired) + math.random() * 300
                            if score > bestScore then
                                bestScore = score
                                best = { X = p.X, Y = p.Y, Z = p.Z }
                            end
                        end
                    end
                end
            end
        end
    end
    if best then return best end
    local rot = car:K2_GetActorRotation()
    local yaw = yawRad(rot)
    local fx, fy = math.cos(yaw), math.sin(yaw)
    local rx, ry = -fy, fx
    return {
        X = origin.X + rx * CONFIG.ClientFallbackSide,
        Y = origin.Y + ry * CONFIG.ClientFallbackSide,
        Z = origin.Z + 80,
    }
end

local function spawnClient(job)
    local cls = gameAsset(CONFIG.NpcSpawners[math.random(#CONFIG.NpcSpawners)])
    if not cls then return false, "spawner de cliente indisponivel" end
    local w = world()
    if not valid(w) then return false, "sem mundo" end
    local p = clientSpawnPoint(job.vehicle)
    local rot = { Pitch = 0, Yaw = 0, Roll = 0 }
    local ok, sp = pcall(function() return w:SpawnActor(cls, p, rot) end)
    if not (ok and alive(sp)) then return false, "nao criou o spawner do cliente" end
    addTag(sp, "MafiaJobsSpawner")
    local comp = sp.ActorSpawner
    if valid(comp) then
        local okA, auto = pcall(function() return comp.bAutoSpawn end)
        if okA and not auto then pcall(function() comp:SpawnAsynchronous() end) end
    end
    job.spawner = sp
    job.phase = "clientSpawning"
    job.phaseT = gameTime()
    log(string.format("cliente a caminho (%.0f m do carro)", dist3(p, job.vehicle:K2_GetActorLocation()) / 100))
    return true
end

local function releaseClient(job)
    local npc = job.client
    if not alive(npc) then job.client = nil; return end
    local seat = job.seat
    local launched = false
    local cdo = native("/Script/Nero.Default__NeroVehicleDismountAsyncAction")
    if valid(cdo) then
        local ok, action = pcall(function() return cdo:DismountCharacterFromVehicle(npc, npc, true, true) end)
        if ok and valid(action) then
            pcall(function() action:Activate() end)
            launched = true
        end
    end
    if not launched and valid(seat) then
        pcall(function() seat:ExitSeatAndTeleportOut(npc) end)
    end
    S.leftovers[#S.leftovers + 1] = {
        npc = npc, seat = seat, t = gameTime(), outAt = nil, fled = false,
    }
    job.client = nil
    job.seat = nil
end

local function destroyCargo(job)
    if alive(job.cargo) then destroy(job.cargo) end
    job.cargo = nil
end

local function updateLeftovers()
    local t = gameTime()
    local p = player()
    local ploc = alive(p) and p:K2_GetActorLocation() or nil
    for i = #S.leftovers, 1, -1 do
        local l = S.leftovers[i]
        local npc = l.npc
        local remove = false
        if not alive(npc) then
            remove = true
        else
            local seated = false
            if valid(l.seat) then
                local ok, s = pcall(function() return l.seat.SeatedCharacter end)
                seated = ok and alive(s)
            end
            if seated and not l.outAt and t - l.t >= CONFIG.ClientExitFallbackSec then
                pcall(function() l.seat:ExitSeatAndTeleportOut(npc) end)
                l.outAt = t
            end
            if not seated and not l.fled then
                l.fled = true
                local mcc = rawget(_G, "MCC_API")
                if type(mcc) == "table" and type(mcc.fleeFrom) == "function" and ploc then
                    pcall(mcc.fleeFrom, npc, ploc)
                end
            end
            local far = false
            if ploc then
                local okL, loc = pcall(function() return npc:K2_GetActorLocation() end)
                if okL and loc then far = dist3(loc, ploc) > CONFIG.ClientForgetDist end
            end
            local age = t - l.t
            if (l.fled and far and age > CONFIG.ClientLingerSec) or age > CONFIG.ClientMaxLingerSec then
                destroy(npc)
                remove = true
            end
        end
        if remove then table.remove(S.leftovers, i) end
    end
end

---------------------------------------------------------------------------
-- Pagamento (MafiaEconomy ou BPFL_Economy do jogo)
---------------------------------------------------------------------------
local function economyCdo()
    local cls = gameAsset("/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C")
    if not cls then return nil end
    local ok, cdo = pcall(function() return cls:GetCDO() end)
    if ok and valid(cdo) then return cdo end
    return nil
end

local function moneySnapshot()
    local eco = rawget(_G, "MafiaEconomy")
    if type(eco) == "table" and type(eco.GetMoney) == "function" then
        local ok, m = pcall(eco.GetMoney)
        if ok and type(m) == "number" then return m end
    end
    local cdo, p = economyCdo(), player()
    if not (valid(cdo) and alive(p)) then return nil end
    local out = {}
    local ok = pcall(function() cdo:GetDinari(p, out) end)
    if ok and type(out.Dinari) == "number" then return out.Dinari end
    return nil
end

local function pay(n)
    n = math.floor(n + 0.5)
    if n <= 0 then return false end
    local eco = rawget(_G, "MafiaEconomy")
    if type(eco) == "table" and type(eco.AddMoney) == "function" then
        local ok, r = pcall(eco.AddMoney, n)
        if ok and r then return true end
    end
    local cdo, p = economyCdo(), player()
    if not (valid(cdo) and alive(p)) then return false end
    local out = {}
    local ok = pcall(function() cdo:AddDinari(n, p, out) end)
    return ok
end

local function fareFor(job, elapsed)
    local meters = job.destDist / 100
    local base, tipSpeed, tipState = 0, 0, 0
    if job.kind == "taxi" then
        base = CONFIG.TaxiBase + meters * CONFIG.TaxiPerMeter
        if elapsed <= job.parSec then tipSpeed = base * CONFIG.TaxiSpeedTip end
        local hr = healthRatio(job.vehicle)
        if hr and hr >= 0.8 then tipState = base * CONFIG.TaxiStateTip end
    elseif job.kind == "delivery" then
        base = CONFIG.DeliveryBase + meters * CONFIG.DeliveryPerMeter
        if job.deadlineAt and gameTime() <= job.deadlineAt - CONFIG.TimeLimitSec * 0.25 then
            tipSpeed = base * CONFIG.DeliveryTimeBonus
        end
    else
        if job.illicit then
            base = CONFIG.CargoIllicitBase + meters * CONFIG.CargoIllicitPerMeter
        else
            base = CONFIG.CargoBase + meters * CONFIG.CargoPerMeter
        end
    end
    return math.floor(base), math.floor(tipSpeed), math.floor(tipState)
end

local function endJobActors(job)
    if job.kind == "taxi" then
        releaseClient(job)
    else
        destroyCargo(job)
    end
    local sp = job.spawner
    if alive(sp) then
        local comp = nil
        pcall(function() comp = sp.ActorSpawner end)
        if valid(comp) then
            pcall(function()
                if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end
            end)
            local inst = nil
            pcall(function() inst = comp:GetSpawnedActorInstance() end)
            if alive(inst) then pcall(function() comp:RemoveSpawnedActorInstance(inst) end) end
        end
        destroy(sp)
    end
    job.spawner = nil
end

-- Motivos de falha sao ids em portugues (vao para o log); esta tabela traduz os que nao
-- tem mensagem propria quando aparecem no toast "Trabalho cancelado: <motivo>".
local FAIL_REASON_EN = {
    ["jogador morreu"] = "player died",
    ["saiu do Free Ride"] = "left Free Ride",
    ["carro trocado"] = "changed cars",
    ["cliente nao chegou"] = "the passenger never showed up",
    ["cliente nao entrou"] = "the passenger did not get in",
    ["spawner do cliente invalido"] = "passenger spawner invalid",
    ["spawner de cliente indisponivel"] = "passenger spawner unavailable",
    ["nao criou o spawner do cliente"] = "could not create the passenger spawner",
    ["sem banco de passageiro"] = "no passenger seat",
    ["sem carro/mundo"] = "no car or world",
    ["sem mundo"] = "no world loaded",
    ["a carga nao spawnou"] = "the cargo did not spawn",
    ["erro interno"] = "internal error",
}

failJob = function(job, reason)
    if not job or S.job ~= job then return end
    S.job = nil
    log("falhou: " .. tostring(reason))
    pcall(endJobActors, job)
    hudHide()
    S.cooldownUntil = gameTime() + CONFIG.CooldownSec
    local why = tostring(reason)
    local msg = ({
        ["carro abandonado"] = T("Voce abandonou o carro.", "You abandoned the car."),
        ["carro destruido"] = T("O carro foi destruido. Trabalho perdido.", "The car was destroyed. Job lost."),
        ["cliente morreu"] = T("O cliente morreu.", "The passenger died."),
        ["carga perdida"] = T("A carga foi perdida.", "The cargo was lost."),
        ["tempo esgotado"] = T("Tempo esgotado.", "Time's up."),
    })[reason] or string.format(T("Trabalho cancelado: %s", "Job cancelled: %s"), T(why, FAIL_REASON_EN[why] or why))
    toast(msg, "warn")
end

finishSuccess = function(job)
    if not job or S.job ~= job then return end
    S.job = nil
    local t = gameTime()
    local elapsed = math.max(0, t - job.startedAt)
    local base, tipSpeed, tipState = fareFor(job, elapsed)
    local total = base + tipSpeed + tipState
    local okPay = pay(total)
    log(string.format(
        "%s concluido: base=%d rapidez=%d estado=%d total=%d (%s)",
        job.kind, base, tipSpeed, tipState, total, okPay and "pago" or "FALHA no pagamento"))
    pcall(endJobActors, job)
    hudHide()
    S.cooldownUntil = t + CONFIG.CooldownSec
    if okPay then
        local extra = tipSpeed + tipState
        toast(extra > 0 and string.format(T("+%d Dinari (gorjeta %d)", "+%d Dinari (tip %d)"), total, extra) or ("+" .. total .. " Dinari"), "money")
    else
        toast(T("Entrega concluida, mas o pagamento falhou.", "Job done, but the payment failed."), "warn")
    end
    emit("job_completed", {
        kind = job.kind, fare = total, illicit = job.illicit == true,
        location = job.dest, vehicle = job.vehicle,
    })
end

---------------------------------------------------------------------------
-- Passos do cliente (taxi)
---------------------------------------------------------------------------
local function stepClientSpawning(job)
    local sp = job.spawner
    if not alive(sp) then failJob(job, "cliente nao chegou"); return false end
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if not valid(comp) then failJob(job, "spawner do cliente invalido"); return false end
    local inst = nil
    pcall(function() inst = comp:GetSpawnedActorInstance() end)
    if alive(inst) then
        pcall(function() comp:RemoveSpawnedActorInstance(inst) end)
        pcall(function()
            if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end
        end)
        destroy(sp)
        job.spawner = nil
        addTag(inst, "MafiaJobsClient")
        job.client = inst
        job.phase = "clientApproach"
        job.phaseT = gameTime()
        log("cliente nasceu: " .. fullName(inst))
        return true
    end
    if gameTime() - job.phaseT > CONFIG.ClientSpawnTimeoutSec then
        failJob(job, "cliente nao chegou")
        return false
    end
    hudShow(T("TAXI  ·  procurando cliente...", "TAXI  ·  looking for a passenger..."))
    return true
end

local function stepClientApproach(job)
    if not alive(job.client) then failJob(job, "cliente morreu"); return false end
    if gameTime() - job.phaseT < CONFIG.ClientWalkSec then
        hudShow(T("TAXI  ·  cliente a caminho do carro...", "TAXI  ·  passenger walking to the car..."))
        return true
    end
    local seat = freePassengerSeat(job.vehicle)
    if not seat then failJob(job, "sem banco de passageiro"); return false end
    pcall(function() seat:EnterSeat(job.client) end)
    job.seat = seat
    job.phase = "clientSeating"
    job.phaseT = gameTime()
    job.nextSeatTry = 0
    return true
end

local function stepClientSeating(job)
    if not alive(job.client) then failJob(job, "cliente morreu"); return false end
    local seat = job.seat
    local seated = false
    if valid(seat) then
        local ok, s = pcall(function() return seat.SeatedCharacter end)
        seated = ok and alive(s)
    end
    if seated then
        job.phase = "driving"
        job.phaseT = gameTime()
        toast(T("Cliente a bordo. Leve-o ao destino.", "Passenger aboard. Take them to the destination."), "info")
        log("cliente sentado; destino " .. tostring(job.dest.name))
        return true
    end
    local t = gameTime()
    if not job.nextSeatTry or t >= job.nextSeatTry then
        job.nextSeatTry = t + 2
        local s = freePassengerSeat(job.vehicle)
        if s then
            job.seat = s
            pcall(function() s:EnterSeat(job.client) end)
        end
    end
    if t - job.phaseT > CONFIG.ClientSeatTimeoutSec then
        failJob(job, "cliente nao entrou")
        return false
    end
    hudShow(T("TAXI  ·  cliente entrando...", "TAXI  ·  passenger getting in..."))
    return true
end

---------------------------------------------------------------------------
-- Contrabando e fiscalizacao da policia
---------------------------------------------------------------------------
local function checkSmuggling(job)
    if not job.illicit then return end
    local t = gameTime()
    if t - S.lastSmuggleAt < CONFIG.SmuggleReportCooldown then return end
    local pol = rawget(_G, "MafiaPolice")
    if type(pol) ~= "table" then return end
    local level = 0
    if type(pol.GetLevel) == "function" then
        local ok, r = pcall(pol.GetLevel)
        if ok then level = tonumber(r) or 0 end
    end
    if level <= 0 or level >= 3 then return end
    local st = pol.State
    if type(st) ~= "table" or st.status ~= "seen" then return end
    S.lastSmuggleAt = t
    if type(pol.SetLevel) == "function" then pcall(pol.SetLevel, math.min(3, level + 1)) end
    log(string.format("contrabando visto pela policia: procurado %d -> %d", level, math.min(3, level + 1)))
    toast(T("A policia viu a carga! Nivel de procurado subiu.", "The police saw the cargo! Wanted level raised."), "warn")
end

---------------------------------------------------------------------------
-- HUD do trabalho e tick
---------------------------------------------------------------------------
local function jobLine(job)
    local pos = job.vehicle:K2_GetActorLocation()
    local d = dist3(pos, job.dest)
    local prefix
    if job.kind == "taxi" then prefix = "TAXI"
    elseif job.kind == "delivery" then prefix = T("ENTREGA", "DELIVERY")
    elseif job.illicit then prefix = T("CARGA (CONTRABANDO)", "CARGO (CONTRABAND)")
    else prefix = T("CARGA", "CARGO") end
    local s = string.format("%s  ·  %.0f m", prefix, d / 100)
    -- "ponto de rua" e "ponto de entrega" sao rotulos internos (tambem no log); traduz so aqui.
    local destName = job.dest.name
    if destName == "ponto de entrega" then destName = T("ponto de entrega", "delivery point") end
    if destName and destName ~= "ponto de rua" then s = s .. "  ·  " .. destName end
    if job.deadlineAt then
        local left = math.max(0, math.floor(job.deadlineAt - gameTime()))
        s = s .. string.format("  ·  %d:%02d", math.floor(left / 60), left % 60)
    end
    return s
end

local function jobStep(job)
    local t = gameTime()
    local p = player()
    if not alive(p) then failJob(job, "jogador morreu"); return end
    local c = context()
    if (c.mission and not CONFIG.ActiveInMissions) or c.jobActive then
        failJob(job, "saiu do Free Ride")
        return
    end
    local v = job.vehicle
    if not alive(v) or v.bActorIsBeingDestroyed == true then failJob(job, "carro destruido"); return end
    if addrOf(v) ~= job.vehicleAddr then failJob(job, "carro trocado"); return end
    local driving = false
    pcall(function() driving = v:IsPlayerDriving() == true end)
    if not driving then
        job.outSince = job.outSince or t
        if t - job.outSince > CONFIG.AbandonSec then failJob(job, "carro abandonado"); return end
    else
        job.outSince = nil
    end

    if job.kind == "taxi" then
        if job.phase == "clientSpawning" then
            if not stepClientSpawning(job) then return end
        elseif job.phase == "clientApproach" then
            if not stepClientApproach(job) then return end
        elseif job.phase == "clientSeating" then
            if not stepClientSeating(job) then return end
        end
        if job.client and not alive(job.client) then failJob(job, "cliente morreu"); return end
    elseif not alive(job.cargo) then
        failJob(job, "carga perdida")
        return
    end

    if job.illicit then checkSmuggling(job) end

    if job.deadlineAt and t > job.deadlineAt then
        failJob(job, "tempo esgotado")
        return
    end

    if job.phase == "driving" then
        local pos = v:K2_GetActorLocation()
        local speed = 0
        pcall(function() speed = math.abs(v:GetSpeedometerVelocity()) end)
        if dist3(pos, job.dest) <= CONFIG.ArriveRadius and speed <= CONFIG.ArriveMaxSpeed then
            finishSuccess(job)
            return
        end
        hudShow(jobLine(job))
    elseif job.phase == "clientSpawning" then
        hudShow(T("TAXI  ·  procurando cliente...", "TAXI  ·  looking for a passenger..."))
    elseif job.phase == "clientApproach" or job.phase == "clientSeating" then
        hudShow(T("TAXI  ·  cliente chegando...", "TAXI  ·  passenger on the way..."))
    else
        hudShow(jobLine(job))
    end
end

---------------------------------------------------------------------------
-- Inicio / cancelamento / limpeza
---------------------------------------------------------------------------
local function startJob(kind, opts)
    opts = opts or {}
    local ok, why, msg = canStart()
    if not ok then
        toast(msg or why, "warn")
        log("recusado: " .. why)
        return false
    end
    local v = playerVehicle()
    if not alive(v) then
        toast(T("Dirija um carro para comecar.", "Drive a car to start."), "warn")
        return false
    end
    local blocked = vehicleBlockedTag(v)
    if blocked then
        toast(T("Este carro e de missao. Use um carro comum.", "This is a mission car. Use a regular one."), "warn")
        log("carro com tag de missao: " .. blocked)
        return false
    end
    local hr = healthRatio(v)
    if hr and hr < CONFIG.MinCarHealth then
        toast(T("O carro esta destruido demais.", "This car is too badly damaged."), "warn")
        return false
    end
    if kind == "taxi" and not freePassengerSeat(v) then
        toast(T("Precisa de um banco de passageiro livre.", "You need a free passenger seat."), "warn")
        return false
    end
    local origin = v:K2_GetActorLocation()
    local dest = pickDestination(kind, origin)
    if not dest then
        toast(T("Sem destino por perto. Va para outra area.", "No destination nearby. Try another area."), "warn")
        log("sem destino para " .. kind)
        return false
    end
    local illicit = false
    if kind == "cargo" then
        if opts.illicit ~= nil then illicit = opts.illicit == true
        else illicit = math.random() < CONFIG.IllicitChance end
    end
    local t = gameTime()
    local job = {
        kind = kind,
        illicit = illicit,
        vehicle = v,
        vehicleAddr = addrOf(v),
        vehicleName = fullName(v),
        playerAddr = addrOf(player()),
        startLoc = origin,
        dest = dest,
        destDist = dist3(origin, dest),
        startedAt = t,
        phase = "starting",
    }
    job.parSec = job.destDist / CONFIG.ParSpeed + CONFIG.ParBuffer
    if kind ~= "taxi" and CONFIG.TimeLimitSec > 0 then job.deadlineAt = t + CONFIG.TimeLimitSec end
    S.job = job
    log(string.format("%s iniciado: %s a %.0f m%s",
        kind, tostring(dest.name), job.destDist / 100, illicit and " (contrabando)" or ""))
    if kind == "taxi" then
        local okS, err = spawnClient(job)
        if not okS then failJob(job, err or "cliente nao chegou"); return false end
        toast(T("Taxi: um cliente esta a caminho.", "Taxi: a passenger is on the way."), "info")
    else
        local okC, err = attachCargo(job)
        if not okC then failJob(job, err or "carga perdida"); return false end
        job.phase = "driving"
        if kind == "cargo" then
            toast(illicit and T("Carga de contrabando carregada. Nao deixe a policia ver.", "Contraband loaded. Don't let the police see it.")
                or T("Carga carregada.", "Cargo loaded."), "info")
        else
            toast(T("Encomenda carregada. Leve ao destino.", "Package loaded. Take it to the destination."), "info")
        end
    end
    hudShow(jobLine(job))
    return true
end

local function cancelJob(reason)
    local job = S.job
    if not job then
        toast(T("Nenhum trabalho ativo.", "No active job."), "info")
        return false
    end
    S.job = nil
    log("cancelado: " .. tostring(reason))
    pcall(endJobActors, job)
    hudHide()
    S.cooldownUntil = gameTime() + CONFIG.CooldownSec
    toast(T("Trabalho cancelado.", "Job cancelled."), "warn")
    return true
end

local function cleanupAll(reason)
    local job = S.job
    if job then
        S.job = nil
        pcall(endJobActors, job)
    end
    for i = #S.leftovers, 1, -1 do
        destroy(S.leftovers[i].npc)
        table.remove(S.leftovers, i)
    end
    S.leftovers = {}
    hudDestroy()
    unpinAll()
    log("limpo (" .. tostring(reason) .. ")")
end

local function setEnabled(v)
    S.enabled = v == true
    log(S.enabled and "ligado" or "desligado")
    if not S.enabled then cleanupAll("desligado") end
end

---------------------------------------------------------------------------
-- Primeira carga: atores orfaos de um estado Lua anterior
---------------------------------------------------------------------------
local function sweepOrphans()
    if S.swept then return end
    local w, gs = world(), UEHelpers.GetGameplayStatics()
    if not (valid(w) and valid(gs)) then return end
    for _, tag in ipairs({ "MafiaJobsClient", "MafiaJobsCargo", "MafiaJobsSpawner" }) do
        local out = {}
        local ok = pcall(function() gs:GetAllActorsWithTag(w, FName(tag), out) end)
        if ok then
            for i = 1, #out do
                local a = out[i]
                if type(a) == "userdata" and a.get then a = a:get() end
                if alive(a) then
                    log("orfao de carga anterior: " .. tag .. " " .. fullName(a))
                    destroy(a)
                end
            end
        end
    end
    S.swept = true
end

---------------------------------------------------------------------------
-- Troca de mundo
---------------------------------------------------------------------------
local function checkWorld(w)
    local wa, wn = addrOf(w), fullName(w)
    if S.worldAddr == wa and S.worldName == wn then return false end
    if S.job then log("troca de mundo: esquecendo o trabalho sem tocar nos atores antigos") end
    hudDestroy()
    S.job = nil
    S.leftovers = {}
    S.swept = false
    S.psCache = nil
    S.modeCache = nil
    S.worldAddr, S.worldName = wa, wn
    return true
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function registerMenu()
    local mfr = rawget(_G, "MFR")
    if type(mfr) ~= "table" or type(mfr.registerModule) ~= "function" then return false end
    local ok = pcall(mfr.registerModule, {
        id = CONFIG.ModuleId,
        name = T("Trabalhos (taxi, entregas, cargas)", "Jobs (taxi, deliveries, cargo)"),
        isEnabled = function() return S.enabled end,
        setEnabled = function(v) setEnabled(v) end,
        options = {
            {
                id = "missions", name = T("Tambem nas missoes", "Also during missions"), kind = "bool",
                get = function() return CONFIG.ActiveInMissions == true end,
                set = function(v) CONFIG.ActiveInMissions = v == true end,
            },
            {
                id = "illicit", name = T("Contrabando", "Contraband"), kind = "choice",
                values = { "0", "0.25", "0.5", "1" },
                get = function() return tostring(CONFIG.IllicitChance) end,
                set = function(v) CONFIG.IllicitChance = math.max(0, math.min(1, tonumber(v) or CONFIG.IllicitChance)) end,
            },
        },
    })
    S.menuRegistered = ok
    if ok then log("registrado no menu F12 (jobs)") end
    return ok
end

local function tick()
    if not S.enabled then return end
    local w = world()
    if not valid(w) then return end
    if gamePaused() then return end
    checkWorld(w)
    sweepOrphans()
    updateLeftovers()
    if not S.menuRegistered then
        local t = os.time()
        if t - S.lastMenuTry > 5 then
            S.lastMenuTry = t
            registerMenu()
        end
    end
    local job = S.job
    if job then
        local ok, err = pcall(jobStep, job)
        if not ok then
            log("ERRO no trabalho: " .. tostring(err))
            pcall(failJob, job, "erro interno")
        end
    elseif S.fallbackToast then
        if gameTime() < S.fallbackToastUntil then
            hudShow(S.fallbackToast)
        elseif S.hud.shown then
            hudHide()
            S.fallbackToast = nil
        end
    elseif S.hud.shown then
        hudHide()
    end
end

---------------------------------------------------------------------------
-- API, teclas, barramento e loop
---------------------------------------------------------------------------
local function status()
    local j = S.job
    local t = {
        enabled = S.enabled,
        hasJob = j ~= nil,
        money = moneySnapshot(),
        phase = j and j.phase or nil,
        kind = j and j.kind or nil,
        illicit = j and j.illicit or nil,
        dest = j and j.dest or nil,
        destDist = j and j.destDist or nil,
        client = j and alive(j.client) or false,
        cargo = j and alive(j.cargo) or false,
        paid = j and j.paid or nil,
        vehicle = j and j.vehicleName or nil,
    }
    return t
end

local function onKey(name)
    if name == "cancel" then return cancelJob("tecla") end
    if not S.enabled then
        toast(T("Trabalhos desligados (F12).", "Jobs are off (F12)."), "warn")
        return false
    end
    if menuOpen() then return false end
    if name == "taxi" then return startJob("taxi")
    elseif name == "delivery" then return startJob("delivery")
    elseif name == "cargo" then return startJob("cargo")
    end
    return false
end

_G.MafiaJobs = {
    Config = CONFIG,
    State = S,
    OnKey = onKey,
    StartTaxi = function() return startJob("taxi") end,
    StartDelivery = function() return startJob("delivery") end,
    StartCargo = function(forceIllicit) return startJob("cargo", { illicit = forceIllicit }) end,
    Cancel = function(reason) return cancelJob(reason or "API") end,
    Cleanup = function(reason) cleanupAll(reason or "API") end,
    Tick = tick,
    Status = status,
    SetEnabled = setEnabled,
    IsEnabled = function() return S.enabled end,
    Debug = {
        PickDestination = function(kind)
            local p = player()
            if not alive(p) then return nil end
            return pickDestination(kind or "taxi", p:K2_GetActorLocation())
        end,
        Money = moneySnapshot,
        PlayerVehicle = playerVehicle,
        PlayerStarts = playerStarts,
    },
}

-- Eventos do jogo: carro explodiu/cliente morreu encerram o trabalho na hora.
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.on) == "function" then
        bus.on("vehicle_exploded", "MafiaJobs", function(data)
            local job = S.job
            if not job or type(data) ~= "table" then return end
            if data.vehicle ~= nil and addrOf(data.vehicle) == job.vehicleAddr then
                failJob(job, "carro destruido")
            end
        end)
        bus.on("civilian_killed", "MafiaJobs", function(data)
            local job = S.job
            if not job or not job.client or type(data) ~= "table" then return end
            if addrOf(data.victim) == addrOf(job.client) then
                failJob(job, "cliente morreu")
            end
        end)
    end
end

-- Teclas: uma unica vez por estado Lua; o despacho resolve a API atual (recarga troca a
-- implementacao sem registrar de novo).
if not TEST_MODE and not rawget(_G, "MAFIAJOBS_KEYS") then
    _G.MAFIAJOBS_KEYS = true
    local function bind(key, name)
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local api = rawget(_G, "MafiaJobs")
                if type(api) == "table" and type(api.OnKey) == "function" then
                    pcall(api.OnKey, name)
                end
            end)
        end)
    end
    bind(CONFIG.KeyTaxi, "taxi")
    bind(CONFIG.KeyDelivery, "delivery")
    bind(CONFIG.KeyCargo, "cargo")
    bind(CONFIG.KeyCancel, "cancel")
end

registerMenu()

if not TEST_MODE then
    local gen = {}
    _G.MAFIAJOBS_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.MAFIAJOBS_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        pcall(tick) -- tick ja usa pcall nos passos; aqui protege o loop inteiro
        return false
    end)
    _G.MAFIAJOBS_loop = handle
end

log("carregado: taxi (H), entrega (J), carga (K), cancelar (L)"
    .. (TEST_MODE and " [modo de teste]" or ""))
