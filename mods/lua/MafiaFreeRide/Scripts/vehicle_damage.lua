-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaVehicleDamage/Scripts/main.lua. Não editar.
-- MafiaVehicleDamage: dano, fogo e explosão de veículos (módulo do MafiaFreeRide).
--
-- O jogo já tem tudo isso nativo no AH13Vehicle (verificado ao vivo, ver notes/vehicle-damage.md):
--   * saúde do veículo (GetHealthRatio/SetHealthRatio) que cai em colisões; abaixo de 0,5 o motor
--     solta fumaça (NS_Smoke_car_engine_damaged_lp) e em 0 pega fogo (NS_Fire_car_engine_burning_lp);
--   * Explode(): explosão completa (NS_Explosion_car_lp, som, dano em área pelo
--     H13ExplosionComponent do tanque, impulso do H13VehicleDestructionComponent, GE_Kill nos
--     ocupantes com saúde, carcaça queimada por SetVehicleBurn até 1,0 e fogo residual).
-- O que falta no jogo é só o gatilho: nada chama Explode() fora das missões, e tiros não contam.
-- Este módulo:
--   1. soma dano de tiros (hook em NeroGAFireWeapon:AggregateHits, jogador e NPCs), amplifica ou
--      reduz o dano nativo de colisão conforme a "resistência" e lê o dano nativo de explosões
--      (granada/molotov baixam o H13HealthComponent do carro);
--   2. com a saúde no fim: fogo (saúde 0 = fogo nativo, fogo residual repetido), ocupantes NPC
--      saem e fogem, o carro sai do tráfego; depois de alguns segundos, Explode();
--   3. na explosão: dano nativo em área (raio/dano ajustados no H13ExplosionComponent, com queda
--      pela distância), carros vizinhos pegam fogo ou levam dano (cadeia), civis perto morrem
--      (_G.MCC_API.killCivilian, arremessados), os de longe fogem, carros vizinhos são empurrados;
--      evento vehicle_exploded {vehicle, location, cause} no barramento _G.MFR.
-- Sem teclas. Liga/desliga, missões, resistência e fogo por batida de trânsito pelo menu F12
-- (seção vehicle_damage). Auditoria 2026-11-27: batida entre carros de IA não acende o tráfego
-- por padrão (opção "traffic_fire"); o dano continua.
--
-- Regras de segurança (AGENT_BRIEF): valid() antes de qualquer uso de UObject; nenhum
-- FindAllOf/FindFirstOf/StaticFindObject em código repetido (classes /Script em cache permanente,
-- uma busca por caminho); nenhum struct montado à mão passado a UFunction (só FVector/FRotator);
-- nenhum parâmetro soft object; atores guardados entre ticks só são tocados se o endereço está no
-- conjunto vivo (GetAllActorsOfClass) com o mesmo nome.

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
    ModuleId = "vehicle_damage",
    StartEnabled = true,
    ActiveInMissions = true,      -- menu "Em missões"; em missão só carros LivingWorld/MafiaTraffic
    Resistance = "normal",        -- menu: "baixa" | "normal" | "alta"
    ResistanceMult = { baixa = 1.6, normal = 1.0, alta = 0.5 },

    TickMs = 500,

    -- Dano de tiro (fração da saúde 0..1 por projétil que acerta o carro, antes da resistência).
    -- ~25 tiros do jogador levam um carro inteiro ao fogo.
    ShotDamagePlayer = 0.045,
    ShotDamageNpc = 0.03,

    -- Estágios (saúde 0..1). A fumaça abaixo de 0,5 é nativa (DamageEffectHealthRatio = 0,5).
    FireAt = 0.06,                -- saúde <= isto: fogo
    BurnSeconds = { 6.0, 9.0 },   -- tempo em chamas até explodir (o jogador tem tempo de sair)
    ChainBurnSeconds = { 3.0, 6.0 }, -- carro aceso por outra explosão
    ResidualFireEverySec = 2.5,   -- TriggerResidualFire (labareda nativa de 3 s) enquanto queima

    -- Auditoria 2026-11-27: batida entre carros de IA não deve acender carro do tráfego. Antes,
    -- qualquer colisão somava dano até FireAt e um engarrafamento virava carros em chamas e
    -- explosões em cadeia. Desligado por padrão (menu F12, id/ini "traffic_fire"); ligado, vale o
    -- comportamento antigo para carros com a tag MafiaTraffic. Batida do jogador (byPlayer)
    -- continua incendiando normalmente.
    TrafficCollisionFire = false,
    TrafficFireMenuId = "traffic_fire",
    -- Tag de ator do MafiaAllies (membro da gangue): tiro dele não danifica o carro do jogador.
    AllyMemberTag = "MafiaAlliesMember",
    TrafficFireMenuName = T("Fogo por batida de trânsito", "Fire from traffic crashes"),

    -- Explosão nativa (escrito em H13ExplosionComponent.ExplosionData antes de Explode()).
    -- Padrão do jogo: BaseDamage 10, Radius 500, InnerRadius 1. Jogador tem 15 de vida.
    ExplosionRadius = 900,        -- cm
    ExplosionInnerRadius = 200,
    ExplosionBaseDamage = 10,     -- 14 matou o jogador a ~6 m numa cadeia de 2 explosões (teste ao vivo)

    -- Efeitos do mod em volta da explosão (cm).
    ChainIgniteRadius = 550,      -- carro com o centro até aqui pega fogo (cadeia)
    ChainDamageRadius = 1100,     -- até aqui leva dano proporcional à distância
    ChainDamageMax = 0.9,         -- dano (saúde) no limite do raio de ignição, cai a 0 no raio
    CivKillRadius = 500,          -- civil a pé até aqui morre arremessado
    CivPanicRadius = 3000,        -- civis até aqui fogem
    PushRadius = 1100,            -- carros até aqui são empurrados
    PushVelocity = 700,           -- cm/s no centro (cai com a distância), mais um pouco para cima
    CivThrowVelocity = 900,       -- cm/s do ragdoll do civil no centro

    -- Carcaças que o mod explodiu (tag MafiaVehicleDamageWreck): no máximo MaxWrecks; as mais
    -- velhas fora da vista e longe (WreckDespawnDistance) somem. As do tráfego o tráfego remove.
    MaxWrecks = 8,
    WreckDespawnDistance = 25000,

    -- Contexto de missão / carros permitidos (mesma política do MafiaCarTheft).
    WorldVehicleTags = { "LivingWorld", "MafiaTraffic" },
    FreeRideAlsoTags = { "MafiaPolice", "MafiaVehicleDamage", "MafiaGarageVehicle" },
    FreeRideAllowUntagged = true,
    MissionTagSubstrings = { "mission", "quest", "objective", "story", "cine", "scripted",
        "job", "activity", "chase", "plot", "checkpoint", "nocarjack", "invulner", "nodamage" },
    FreeRideTagSubstring = "FreeRide",

    -- M.Damage/M.Ignite (testes, outros módulos) recusam carro a menos disto do jogador (cm).
    ScriptMinPlayerDistance = 4000,

    -- Atribuição (polícia): batida conta como do jogador se o carro dele está a menos disto (cm);
    -- dano de explosão nativa (granada/molotov) conta como do jogador se ele está a menos disto.
    CrashPlayerRadius = 900,
    NativeExplosionPlayerRadius = 4000,

    Debug = false,
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, nil)
    end
end

local TAG = "[MafiaVehicleDamage] "
local WRECK_TAG = "MafiaVehicleDamageWreck"
local P = {
    vehicle = "/Script/H13Vehicles.H13Vehicle",
    character = "/Script/Engine.Character",
    civilian = "/Script/Nero.NeroCivilianCharacter",
    explosionComp = "/Script/H13Explosion.H13ExplosionComponent",
    healthComp = "/Script/H13Health.H13HealthComponent",
    subsystemLib = "/Script/Engine.Default__SubsystemBlueprintLibrary",
    missionSubsystem = "/Script/H13MissionSystem.H13MissionSubsystem",
    cinematicSubsystem = "/Script/H13Cinematic.H13CinematicSubsystem",
}

---------------------------------------------------------------------------
-- Básico
---------------------------------------------------------------------------
local function log(msg)
    print(TAG .. tostring(msg) .. "\n")
    if rawget(_G, "MVD_TEST_MODE") then
        _G.MVD_logbuf = _G.MVD_logbuf or {}
        table.insert(_G.MVD_logbuf, tostring(msg))
    end
end
local function dlog(msg) if CONFIG.Debug then log(msg) end end

-- pcall NÃO pega access violation: todo UObject é conferido aqui antes de ser tocado.
local function valid(o)
    if type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

-- Ator vivo: válido, não condenado pelo GC (flag Unreachable) e não marcado para destruição
-- (o campo é confiável; a função IsActorBeingDestroyed, não).
local function alive(a)
    if not valid(a) then return false end
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(0x10000000) end)
    if not okU or unreach then return false end
    local ok, d = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and d ~= true
end

local function try(ctx, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("ERRO em " .. ctx .. ": " .. tostring(err)) end
    return ok, err
end

local function addrOf(o)
    if o == nil then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function nameOf(o)
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    return ok and n or "?"
end

local function dist(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function randRange(r) return r[1] + math.random() * (r[2] - r[1]) end

local function bus() local b = rawget(_G, "MFR"); return type(b) == "table" and b or nil end

local function setting(key, default)
    local b = bus()
    if b and type(b.getSetting) == "function" then
        local ok, v = pcall(b.getSetting, CONFIG.ModuleId, key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end

local function emit(event, data)
    local b = bus()
    if b and type(b.emit) == "function" then pcall(b.emit, event, data) end
end

---------------------------------------------------------------------------
-- Estado (sobrevive a dofile no mesmo estado Lua)
---------------------------------------------------------------------------
local S = rawget(_G, "MVD_STATE")
if type(S) == "table" and S.version == 1 and S.victims == nil then S.victims = {} end
if type(S) ~= "table" or S.version ~= 1 then
    S = {
        version = 1,
        enabled = true,
        cars = {},          -- endereço -> entrada {name, ratio, stage, ...}
        wrecks = {},        -- lista {addr, name, at}
        pendingKills = {},  -- civis tirados do banco, a matar no próximo tick
        victims = {},       -- endereço -> {name, byPlayer, at}: civis mortos pelo mod (atribuição)
        worldAddr = nil,
        swept = false,
        static = {},        -- cache permanente de /Script (false = não existe)
        stats = { shots = 0, fires = 0, explosions = 0 },
    }
    _G.MVD_STATE = S
end
S.enabled = setting("enabled", CONFIG.StartEnabled)
CONFIG.ActiveInMissions = setting("missions", CONFIG.ActiveInMissions)
-- Auditoria 2026-11-27: opção nova; estado herdado sem a chave "traffic_fire" lê o padrão false.
CONFIG.TrafficCollisionFire = setting(CONFIG.TrafficFireMenuId, CONFIG.TrafficCollisionFire) == true
do
    local r = setting("resistance", CONFIG.Resistance)
    if CONFIG.ResistanceMult[r] then CONFIG.Resistance = r end
end

-- Só /Script (nativos vivem o processo inteiro): uma busca por caminho, para sempre.
local function static(path)
    local c = S.static[path]
    if c == false then return nil end
    if c ~= nil and valid(c) then return c end
    local ok, o = pcall(StaticFindObject, path)
    if ok and valid(o) then S.static[path] = o; return o end
    S.static[path] = false
    return nil
end

local function now()
    local world, gs = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    if valid(world) and valid(gs) then
        local ok, t = pcall(function() return gs:GetTimeSeconds(world) end)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

local function actorsOf(classPath)
    local cls = static(classPath)
    local world, gs = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    if not (cls and valid(world) and valid(gs)) then return {} end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsOfClass(world, cls, out) end)
    if not ok then return {} end
    local list = {}
    for i = 1, #out do
        local okg, a = pcall(function() return out[i]:get() end)
        if okg and alive(a) then list[#list + 1] = a end
    end
    return list
end

local function hasTag(actor, tag)
    local ok, r = pcall(function() return actor:ActorHasTag(FName(tag)) end)
    return ok and r == true
end

-- Carro do tráfego de IA (tag do MafiaTraffic). Mesmo padrão de hasTag: pcall + ActorHasTag,
-- porque pcall não pega access violation e o ator só deve ser tocado se ainda estiver vivo.
-- Auditoria 2026-11-27: a política de fogo por batida de IA depende desta tag.
local function isTraffic(v)
    return hasTag(v, "MafiaTraffic")
end

local function addTag(actor, tag)
    if hasTag(actor, tag) then return end
    pcall(function() actor.Tags[#actor.Tags + 1] = FName(tag) end)
end

local function tagList(actor)
    local list = {}
    pcall(function()
        local tags = actor.Tags
        for i = 1, #tags do list[#list + 1] = tags[i]:ToString() end
    end)
    return list
end

---------------------------------------------------------------------------
-- Contexto de jogo (só leitura): Free Ride, missão, cinemática
---------------------------------------------------------------------------
local ctxCache = { at = -math.huge }

local function missionSubsystem()
    local player = UEHelpers.GetPlayer()
    local lib, cls = static(P.subsystemLib), static(P.missionSubsystem)
    if not (valid(player) and lib and cls) then return nil end
    local ok, ms = pcall(function() return lib:GetWorldSubsystem(player, cls) end)
    if ok and valid(ms) then return ms end
    return nil
end

local function cinematicPlaying(player)
    local lib, cls = static(P.subsystemLib), static(P.cinematicSubsystem)
    if not (lib and cls) then return false end
    local ok, sub = pcall(function() return lib:GetGameInstanceSubsystem(player, cls) end)
    if not ok or not valid(sub) then return false end
    local seqActor = sub.PrimaryLevelSequenceActor
    if not valid(seqActor) then return false end
    local seqPlayer = seqActor.SequencePlayer
    if not valid(seqPlayer) then return false end
    local okP, playing = pcall(function() return seqPlayer:IsPlaying() end)
    return okP and playing == true
end

-- { mission = bool, unsafe = motivo|nil }, com cache curto.
local function gameContext(player)
    local t = os.clock() -- só para o cache: não é tempo real, mas é monotônico
    if ctxCache.value and t - ctxCache.at < 0.5 then return ctxCache.value end
    local c = { mission = true, unsafe = nil }
    local ms = missionSubsystem()
    if ms then
        local okM, tagName = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
        local freeRide = okM and type(tagName) == "string" and tagName:find(CONFIG.FreeRideTagSubstring, 1, true) ~= nil
        local okJ, job = pcall(function() return ms:IsActiveJobActivity() end)
        c.mission = not freeRide or (okJ and job == true)
        local okT, tele = pcall(function() return ms:GetIsTeleporting() end)
        if okT and tele == true then c.unsafe = "teleporte do jogo" end
    else
        c.unsafe = "sem subsistema de missão"
    end
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) then
        c.unsafe = "sem PlayerController"
    else
        local okI, inputOn = pcall(function() return pc:IsInputEnabled() end)
        if okI and inputOn == false then c.unsafe = "input desligado" end
        local okM2, moveIgnored = pcall(function() return pc:IsMoveInputIgnored() end)
        if okM2 and moveIgnored == true then c.unsafe = "input de movimento bloqueado" end
    end
    if not c.unsafe and cinematicPlaying(player) then c.unsafe = "cinemática" end
    ctxCache.value, ctxCache.at = c, t
    return c
end

-- Motivo para nunca agir neste carro, ou nil. Carro de missão nunca.
local function ineligibleReason(v, mission)
    local tags = tagList(v)
    for _, t in ipairs(tags) do
        local low = t:lower()
        for _, s in ipairs(CONFIG.MissionTagSubstrings) do
            if low:find(s, 1, true) then return "tag " .. t end
        end
    end
    for _, t in ipairs(tags) do
        for _, w in ipairs(CONFIG.WorldVehicleTags) do if t == w then return nil end end
    end
    if mission then return "em missão, sem tag do mundo vivo" end
    for _, t in ipairs(tags) do
        for _, w in ipairs(CONFIG.FreeRideAlsoTags) do if t == w then return nil end end
        if t == WRECK_TAG then return nil end
    end
    if #tags == 0 and CONFIG.FreeRideAllowUntagged then return nil end
    return "tags desconhecidas"
end

-- Só carros com o sistema nativo de explosão (carroças não têm).
local function explosionComponent(v)
    local cls = static(P.explosionComp)
    if not cls then return nil end
    local ok, c = pcall(function() return v:GetComponentByClass(cls) end)
    if ok and valid(c) then return c end
    return nil
end

local function healthFraction(v)
    local ok, h = pcall(function() return v.H13Health end)
    if not ok or not valid(h) then return nil end
    local okH, hp, mx = pcall(function() return h:GetHealth(), h:GetMaxHealth() end)
    if okH and type(hp) == "number" and type(mx) == "number" and mx > 0 then return hp / mx end
    return nil
end

local function ratioOf(v)
    local ok, r = pcall(function() return v:GetHealthRatio() end)
    if ok and type(r) == "number" then return r end
    return nil
end

local function resistanceMult() return CONFIG.ResistanceMult[CONFIG.Resistance] or 1.0 end

---------------------------------------------------------------------------
-- Registro de carros
---------------------------------------------------------------------------
-- Conjunto vivo deste tick: endereço -> ator (lido do iterador da engine agora).
local live = {}

local function entryFor(v)
    local a = addrOf(v)
    if not a then return nil end
    local e = S.cars[a]
    local n = nameOf(v)
    if e and e.name ~= n then e = nil end
    if not e then
        e = { addr = a, name = n, stage = "ok", lastRatio = ratioOf(v), cause = nil,
              eligibleAt = -math.huge, eligible = false, hasExplosion = nil,
              -- Auditoria 2026-11-27: supressões de fogo do tráfego logadas uma vez por carro.
              -- Em estado herdado os campos faltam e nil já conta como false.
              trafficNoFireLogged = false, chainNoFireLogged = false }
        -- Carcaça (do mod ou queimada pelo jogo): nunca pega fogo de novo.
        local burnt = false
        pcall(function() burnt = v:GetVehicleBurn() > 0.3 end)
        if burnt or hasTag(v, WRECK_TAG) then e.stage = "wreck" end
        S.cars[a] = e
    end
    return e
end

-- Ator de uma entrada, só se está vivo neste tick (endereço no conjunto e mesmo nome).
local function actorOf(e)
    local v = live[e.addr]
    if v and alive(v) and nameOf(v) == e.name then return v end
    return nil
end

local function refreshEligibility(e, v, mission, t)
    if t - e.eligibleAt < 5 and e.eligibleMission == mission then return e.eligible end
    e.eligibleAt, e.eligibleMission = t, mission
    if e.hasExplosion == nil then e.hasExplosion = explosionComponent(v) ~= nil end
    local why = "sem H13ExplosionComponent"
    if e.hasExplosion then why = ineligibleReason(v, mission) end
    if why ~= e.whyNot then dlog(string.format("%s: %s", e.name, why or "elegível")) end
    e.whyNot = why
    e.eligible = why == nil
    return e.eligible
end

-- Escreve a saúde nativa (fumaça/fogo do motor se atualizam junto).
local function setRatio(v, e, r)
    r = math.max(0, math.min(1, r))
    local ok = pcall(function() v:SetHealthRatio(r, true) end)
    if ok then e.lastRatio = r end
    return ok
end

---------------------------------------------------------------------------
-- Estágios
---------------------------------------------------------------------------
local M = {} -- API pública (_G.MafiaVehicleDamage)
local explode -- adiante

local function playerOf()
    local p = UEHelpers.GetPlayer()
    return valid(p) and p or nil
end

local function seatedCharacters(v)
    local list = {}
    pcall(function()
        local seats = v:GetVehicleSeatsComponent()
        if not valid(seats) then return end
        for i = 0, (seats:GetSeatsCount() or 0) - 1 do
            local s = seats:GetSeat(i)
            if valid(s) then
                local c = s.SeatedCharacter
                if alive(c) then list[#list + 1] = c end
            end
        end
    end)
    return list, (function() local ok, s = pcall(function() return v:GetVehicleSeatsComponent() end); return ok and valid(s) and s or nil end)()
end

local function isCivilian(c)
    local cls = static(P.civilian)
    if not cls then return false end
    local ok, r = pcall(function() return c:IsA(cls) end)
    return ok and r == true
end

-- Ocupantes NPC saem e fogem (o jogador decide sozinho). O carro para e sai do tráfego.
local function evacuate(v, e)
    local loc = v:K2_GetActorLocation()
    local chars, seats = seatedCharacters(v)
    local player = playerOf()
    local pAddr = addrOf(player)
    for _, c in ipairs(chars) do
        if addrOf(c) ~= pAddr and seats then
            try("ExitSeatAndTeleportOut", function() seats:ExitSeatAndTeleportOut(c) end)
            if isCivilian(c) then
                local api = rawget(_G, "MCC_API")
                if type(api) == "table" and type(api.fleeFrom) == "function" then
                    pcall(api.fleeFrom, c, { X = loc.X, Y = loc.Y, Z = loc.Z })
                end
            end
        end
    end
end

local function stopAiCar(v)
    local playerDriving = false
    pcall(function() playerDriving = v:IsPlayerDriving() == true end)
    if playerDriving then return end
    pcall(function() v:StopFollowingSplinePath() end)
    pcall(function() v:SetBrake(1.0) end)
    pcall(function() v:SetHandbrake(1.0) end)
end

local function releaseFromTraffic(v)
    local tr = rawget(_G, "MafiaTraffic")
    if type(tr) == "table" and type(tr.ReleaseVehicle) == "function" then
        local ok, r = pcall(tr.ReleaseVehicle, v)
        return ok and r
    end
    return false
end

-- byPlayer: o último dano antes do fogo veio do jogador (atribuição para a polícia).
local function ignite(v, e, t, cause, chained, byPlayer)
    if e.stage == "burning" or e.stage == "wreck" then return end
    e.stage = "burning"
    e.cause = e.cause or cause
    if byPlayer ~= nil then e.byPlayer = byPlayer == true end
    e.fireAt = t
    e.explodeAt = t + randRange(chained and CONFIG.ChainBurnSeconds or CONFIG.BurnSeconds)
    e.nextResidual = t
    S.stats.fires = S.stats.fires + 1
    setRatio(v, e, 0)
    releaseFromTraffic(v)
    stopAiCar(v)
    try("evacuate", evacuate, v, e)
    log(string.format("%s pegou fogo (%s%s); explode em %.1f s", e.name, tostring(e.cause),
        e.byPlayer and ", jogador" or "", e.explodeAt - t))
end

-- Dano na saúde (0..1) com a resistência. cause: "shot" | "collision" | "explosion" | ...
-- noIgnite: pula o ignite mesmo abaixo de FireAt (cadeia que só aplica dano em carro de
-- tráfego). forceFire: o force de M.Damage — ignora a política de batida de IA.
local function applyDamage(v, e, amount, cause, t, chained, byPlayer, noIgnite, forceFire)
    if e.stage == "burning" or e.stage == "wreck" then return end
    local r = ratioOf(v)
    if not r then return end
    local nr = r - amount * resistanceMult()
    e.cause = cause
    e.byPlayer = byPlayer == true
    -- Auditoria 2026-11-27: batida entre carros de IA (sem o jogador) não acende carro do
    -- tráfego enquanto a opção estiver desligada. O dano na saúde continua (setRatio abaixo);
    -- só o ignite é suprimido. byPlayer = true e forceFire = true mantêm o comportamento antigo.
    if cause == "collision" and not forceFire and byPlayer ~= true
        and isTraffic(v) and not CONFIG.TrafficCollisionFire then
        noIgnite = true
        if not e.trafficNoFireLogged then
            e.trafficNoFireLogged = true
            dlog(string.format("%s: batida de IA não incendeia carro de tráfego (%s desligado)",
                e.name, CONFIG.TrafficFireMenuId))
        end
    end
    if nr <= CONFIG.FireAt and not noIgnite then
        ignite(v, e, t, cause, chained, byPlayer)
    else
        -- Sem ignite, deixar a ratio em 0 chamaria o fogo nativo do motor (SetHealthRatio(0)).
        -- Mantém logo acima do limiar: fumaça sim, chama não.
        if noIgnite and nr <= CONFIG.FireAt then nr = CONFIG.FireAt + 0.01 end
        setRatio(v, e, nr)
    end
end

---------------------------------------------------------------------------
-- Explosão
---------------------------------------------------------------------------
local function tuneExplosion(v)
    local comp = explosionComponent(v)
    if not comp then return false end
    return pcall(function()
        local d = comp.ExplosionData
        -- Leitura antes de escrever (tipos conferidos: floats, verificado ao vivo).
        if type(d.Radius) ~= "number" or type(d.BaseDamage) ~= "number" then error("ExplosionData inesperado") end
        d.Radius = CONFIG.ExplosionRadius
        d.InnerRadius = CONFIG.ExplosionInnerRadius
        d.BaseDamage = CONFIG.ExplosionBaseDamage
    end)
end

local function pushActorMesh(a, from, maxVel, radius)
    pcall(function()
        local l = a:K2_GetActorLocation()
        local d = dist(l, from)
        if d > radius then return end
        local k = (1 - d / radius) * maxVel
        local dx, dy = l.X - from.X, l.Y - from.Y
        local h = math.sqrt(dx * dx + dy * dy)
        if h < 1 then dx, dy, h = 1, 0, 1 end
        local mesh = a.MeshComponent
        if not valid(mesh) then return end
        mesh:AddImpulse({ X = dx / h * k, Y = dy / h * k, Z = k * 0.45 }, FName("None"), true)
    end)
end

-- Mortes de civis causadas pelo mod: registradas (endereço + nome) antes da chamada, para que o
-- civilian_killed emitido de dentro do MCC_API.killCivilian (que não aceita opções) possa ser
-- atribuído: M.KillInfo(victim) -> { byPlayer, cause = "vehicle_explosion" } por 15 s.
local function killCivilianAttributed(api, c, from, velocity, text, byPlayer)
    local a = addrOf(c)
    if a then S.victims[a] = { name = nameOf(c), byPlayer = byPlayer == true, at = os.time() } end
    pcall(api.killCivilian, c, from, false, velocity, text)
end

-- Efeitos do mod em volta da explosão: cadeia, civis, empurrão.
-- srcCause: a causa que acendeu o carro que explodiu (para a política de fogo do tráfego).
local function areaEffects(srcAddr, loc, t, byPlayer, srcCause)
    -- Carros vizinhos
    for addr, v in pairs(live) do
        if addr ~= srcAddr and alive(v) then
            local okL, l = pcall(function() return v:K2_GetActorLocation() end)
            if okL then
                local d = dist(l, loc)
                if d <= CONFIG.ChainDamageRadius then
                    local e = entryFor(v)
                    pushActorMesh(v, loc, CONFIG.PushVelocity, CONFIG.PushRadius)
                    if e and refreshEligibility(e, v, S.missionNow == true, t) and e.stage ~= "wreck" then
                        -- Auditoria 2026-11-27: cadeia nascida de batida de IA (byPlayer false
                        -- e origem que não é explosão nativa) não acende carro do tráfego;
                        -- aplica só o dano. Fogo do jogador ou de granada/molotov (cause
                        -- "explosion") continua propagando. Vale para TODO o raio de cadeia:
                        -- antes o anel externo (550–1100 cm) ainda podia incendiar o tráfego
                        -- porque chamava applyDamage com cause "explosion" sem noIgnite.
                        local trafficNoFire = isTraffic(v) and byPlayer ~= true
                            and srcCause ~= "explosion" and not CONFIG.TrafficCollisionFire
                        if d <= CONFIG.ChainIgniteRadius then
                            e.cause = "explosion"
                            if trafficNoFire then
                                if not e.chainNoFireLogged then
                                    e.chainNoFireLogged = true
                                    dlog(string.format(
                                        "%s: cadeia de IA não incendeia tráfego; só dano", e.name))
                                end
                                applyDamage(v, e, CONFIG.ChainDamageMax, "explosion", t, true,
                                    byPlayer, true)
                            else
                                ignite(v, e, t, "explosion", true, byPlayer)
                            end
                        else
                            local span = CONFIG.ChainDamageRadius - CONFIG.ChainIgniteRadius
                            local k = 1 - (d - CONFIG.ChainIgniteRadius) / span
                            applyDamage(v, e, CONFIG.ChainDamageMax * k, "explosion", t, true,
                                byPlayer, trafficNoFire)
                        end
                    end
                end
            end
        end
    end
    -- Civis (sem componente de saúde: o dano nativo não os atinge)
    local api = rawget(_G, "MCC_API")
    if type(api) == "table" then
        for _, c in ipairs(actorsOf(P.civilian)) do
            local okL, l = pcall(function() return c:K2_GetActorLocation() end)
            if okL then
                local d = dist(l, loc)
                local attached = false
                pcall(function() attached = valid(c:GetAttachParentActor()) end)
                if d <= CONFIG.CivKillRadius and not attached and type(api.killCivilian) == "function" then
                    local k = (1 - d / CONFIG.CivKillRadius * 0.6) * CONFIG.CivThrowVelocity
                    local dx, dy = l.X - loc.X, l.Y - loc.Y
                    local h = math.max(1, math.sqrt(dx * dx + dy * dy))
                    killCivilianAttributed(api, c, { X = loc.X, Y = loc.Y, Z = loc.Z },
                        { X = dx / h * k, Y = dy / h * k, Z = k * 0.6 }, "explosão de carro", byPlayer)
                end
            end
        end
        if type(api.panicAround) == "function" then
            pcall(api.panicAround, { X = loc.X, Y = loc.Y, Z = loc.Z }, CONFIG.CivPanicRadius, nil)
        end
    end
end

explode = function(v, e, t)
    if e.stage == "wreck" then return end
    local okL, loc = pcall(function() return v:K2_GetActorLocation() end)
    if not okL then return end
    loc = { X = loc.X, Y = loc.Y, Z = loc.Z }
    -- Civis ainda sentados: tirados agora e mortos no próximo tick (o seated soltando do carro).
    local chars, seats = seatedCharacters(v)
    for _, c in ipairs(chars) do
        if isCivilian(c) and seats then
            try("ExitSeatAndTeleportOut", function() seats:ExitSeatAndTeleportOut(c) end)
            S.pendingKills[#S.pendingKills + 1] = { addr = addrOf(c), name = nameOf(c), from = loc, byPlayer = e.byPlayer == true }
        end
    end
    if not tuneExplosion(v) then log("aviso: explosão sem ajuste de raio/dano (" .. e.name .. ")") end
    local ok = try("Explode", function() v:Explode() end)
    if not ok then return end
    e.stage = "wreck"
    S.stats.explosions = S.stats.explosions + 1
    addTag(v, WRECK_TAG)
    S.wrecks[#S.wrecks + 1] = { addr = e.addr, name = e.name, at = t }
    local byPlayer = e.byPlayer == true
    log(string.format("%s explodiu (%s%s) em %.0f, %.0f, %.0f", e.name, tostring(e.cause),
        byPlayer and ", jogador" or "", loc.X, loc.Y, loc.Z))
    try("areaEffects", areaEffects, e.addr, loc, t, byPlayer, e.cause)
    emit("vehicle_exploded", { vehicle = v, location = loc, cause = e.cause or "unknown", byPlayer = byPlayer })
end

---------------------------------------------------------------------------
-- Tiros (hook AggregateHits; jogador e NPCs)
---------------------------------------------------------------------------
local function onAggregateHits(ctx)
    if not S.enabled or not S.activeNow then return end
    local ab = ctx:get()
    if not valid(ab) then return end
    local vcls = static(P.vehicle)
    if not vcls then return end
    local byPlayer = ab.bFiredByPlayer == true
    local hits = {}
    ab.HitActors:ForEach(function(_, el)
        local a = el:get()
        if alive(a) then
            local okI, isV = pcall(function() return a:IsA(vcls) end)
            if okI and isV then hits[#hits + 1] = a end
        end
    end)
    if #hits == 0 then return end
    -- Fogo amigo da gangue (bug 2026-11-28): tiro de um membro do MafiaAllies (tag
    -- MafiaAlliesMember, atirador resolvido do próprio AggregateHits como no MafiaCivilianCombat)
    -- não soma dano no carro em que o jogador está. Tag de ator, não global de outro mod.
    local allyShooter = false
    if not byPlayer then
        local shooter = nil
        pcall(function() shooter = ab:GetOwningActorFromActorInfo() end)
        if not alive(shooter) then
            shooter = nil
            pcall(function() shooter = ab:GetAvatarActorFromActorInfo() end)
        end
        allyShooter = alive(shooter) and hasTag(shooter, CONFIG.AllyMemberTag)
    end
    local mission = S.missionNow == true
    local t = now()
    for _, v in ipairs(hits) do
        local e = entryFor(v)
        local friendly = false
        if allyShooter then pcall(function() friendly = v:IsPlayerInVehicle() == true end) end
        if friendly then
            dlog(string.format("tiro de aliado em %s (carro do jogador) ignorado", e and e.name or "?"))
        elseif e and refreshEligibility(e, v, mission, t) then
            S.stats.shots = S.stats.shots + 1
            applyDamage(v, e, byPlayer and CONFIG.ShotDamagePlayer or CONFIG.ShotDamageNpc, "shot", t, false, byPlayer)
            dlog(string.format("tiro (%s) em %s -> %.2f", byPlayer and "jogador" or "NPC", e.name, ratioOf(v) or -1))
        end
    end
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function processPendingKills()
    if #S.pendingKills == 0 then return end
    local list = S.pendingKills
    S.pendingKills = {}
    local api = rawget(_G, "MCC_API")
    local byAddr = nil
    for _, k in ipairs(list) do
        byAddr = byAddr or (function()
            local m = {}
            for _, c in ipairs(actorsOf(P.civilian)) do local a = addrOf(c); if a then m[a] = c end end
            return m
        end)()
        local c = byAddr[k.addr]
        if c and alive(c) and nameOf(c) == k.name and type(api) == "table" and type(api.killCivilian) == "function" then
            killCivilianAttributed(api, c, k.from, { X = 0, Y = 0, Z = 400 }, "morto na explosão do carro", k.byPlayer)
        end
    end
end

-- Carcaça protegida pelo MafiaTraffic (carro do jogador/roubo em andamento) nunca é removida
-- aqui. Resolvido na hora: sem o tráfego no estado Lua, não há proteção e vale o comportamento
-- antigo.
local function protectedByTraffic(v)
    local tr = rawget(_G, "MafiaTraffic")
    if type(tr) ~= "table" or type(tr.IsProtectedVehicle) ~= "function" then return false end
    local ok, res = pcall(tr.IsProtectedVehicle, v)
    return ok and res == true
end

-- Carcaça ocupada (jogador ou qualquer NPC sentado) também não é removida.
local function occupiedVehicle(v)
    local inV = false
    pcall(function() inV = v:IsPlayerInVehicle() == true end)
    if inV then return true end
    local ok, chars = pcall(seatedCharacters, v)
    return ok and type(chars) == "table" and #chars > 0
end

local function cleanupWrecks(player)
    if #S.wrecks <= CONFIG.MaxWrecks then return end
    local pl = player:K2_GetActorLocation()
    local keep = {}
    local excess = #S.wrecks - CONFIG.MaxWrecks
    for _, w in ipairs(S.wrecks) do
        local v = live[w.addr]
        local okName = v and alive(v) and nameOf(v) == w.name
        if not okName then
            -- já sumiu: some da lista
        elseif excess > 0 and not hasTag(v, "MafiaTraffic") and not hasTag(v, "MafiaGarageVehicle") then
            -- carcaça de carro da garagem do jogador nunca é removida aqui (a garagem decide, ouvindo
            -- vehicle_exploded); a do tráfego, o MafiaTraffic remove.
            local far = false
            pcall(function() far = dist(v:K2_GetActorLocation(), pl) > CONFIG.WreckDespawnDistance end)
            local seen = false
            pcall(function() seen = v:WasRecentlyRendered(0.5) == true end)
            -- Protegido (jogador/roubo) ou ocupado (jogador/NPC sentado): nunca remove a carcaça.
            local occupied = occupiedVehicle(v)
            local protected = protectedByTraffic(v)
            if far and not seen and not occupied and not protected then
                pcall(function() v:K2_DestroyActor() end)
                excess = excess - 1
            else
                keep[#keep + 1] = w
            end
        else
            keep[#keep + 1] = w
        end
    end
    S.wrecks = keep
end

local function playerNear(v, radius)
    local player = playerOf()
    if not player then return false end
    local ok, d = pcall(function() return dist(v:K2_GetActorLocation(), player:K2_GetActorLocation()) end)
    return ok and d <= radius
end

-- Colisão causada pelo jogador: ele está neste carro, ou o carro em que ele está (attach) está a
-- menos de CrashPlayerRadius deste. (Atropelar/bater a pé num carro não baixa a saúde.)
local function playerInvolvedInCrash(v, addr)
    local player = playerOf()
    if not player then return false end
    local inThis = false
    pcall(function() inThis = v:IsPlayerInVehicle() == true end)
    if inThis then return true end
    local pv = nil
    pcall(function() local par = player:GetAttachParentActor(); if alive(par) then pv = par end end)
    if not pv or addrOf(pv) == addr then return false end
    local vcls = static(P.vehicle)
    local okI, isV = pcall(function() return pv:IsA(vcls) end)
    if not (okI and isV) then return false end
    local ok, d = pcall(function() return dist(v:K2_GetActorLocation(), pv:K2_GetActorLocation()) end)
    return ok and d <= CONFIG.CrashPlayerRadius
end

local function tick()
    local world = UEHelpers.GetWorld()
    local player = playerOf()
    if not valid(world) or not player then return end
    local waddr = addrOf(world)
    if waddr ~= S.worldAddr then
        if S.worldAddr then log("troca de mundo: esquecendo carros sem tocar neles") end
        -- Os atores do mundo anterior foram destruídos pela engine. Quem guarda/recria carro
        -- protegido (roubo/jogador) no mundo novo é o MafiaTraffic; aqui nada é segurado. A
        -- identidade endereço + nome (entryFor/actorOf) e as guardas de cleanupWrecks
        -- (protetor/ocupado) continuam valendo para os carros do mundo novo.
        S.worldAddr, S.cars, S.wrecks, S.pendingKills = waddr, {}, {}, {}
    end

    -- Conjunto vivo
    live = {}
    for _, v in ipairs(actorsOf(P.vehicle)) do
        local a = addrOf(v)
        if a then live[a] = v end
    end
    for a in pairs(S.cars) do if not live[a] then S.cars[a] = nil end end

    -- Estado Lua novo: readota as carcaças do mod (tag) para a limpeza.
    if not S.swept then
        S.swept = true
        for a, v in pairs(live) do
            if hasTag(v, WRECK_TAG) then
                local e = entryFor(v)
                if e then e.stage = "wreck"; S.wrecks[#S.wrecks + 1] = { addr = a, name = e.name, at = now() } end
            end
        end
    end

    local ctx = gameContext(player)
    S.missionNow = ctx.mission
    local active = S.enabled and (not ctx.mission or CONFIG.ActiveInMissions)
    S.activeNow = active and not ctx.unsafe
    if not active then return end
    if ctx.unsafe then
        -- Nada novo acontece; quem queima espera (o relógio é empurrado).
        for _, e in pairs(S.cars) do
            if e.stage == "burning" then e.explodeAt = e.explodeAt + CONFIG.TickMs / 1000 end
        end
        return
    end

    local t = now()
    processPendingKills()
    local wall = os.time()
    for va, info in pairs(S.victims) do if wall - info.at > 30 then S.victims[va] = nil end end
    local mult = resistanceMult()
    for a, v in pairs(live) do
        local e = entryFor(v)
        if e and refreshEligibility(e, v, ctx.mission, t) then
            if e.stage == "burning" then
                if t >= e.explodeAt then
                    explode(v, e, t)
                elseif t >= (e.nextResidual or 0) then
                    e.nextResidual = t + CONFIG.ResidualFireEverySec
                    pcall(function() v:TriggerResidualFire() end)
                    if (ratioOf(v) or 0) > 0 then setRatio(v, e, 0) end
                end
            elseif e.stage ~= "wreck" then
                local r = ratioOf(v)
                local hf = healthFraction(v)
                if r and not e.observed then
                    -- 1ª observação (ou depois de Rebaseline): só linha de base, nunca dano nem fogo.
                    -- Um carro recriado pela garagem com o motor a 0,6 não é uma batida.
                    e.observed, e.lastRatio, e.lastHf = true, r, hf
                elseif r then
                    -- Dano nativo vindo de fora do mod, sempre relativo à observação anterior:
                    -- colisão (ratio e H13Health caem juntos), granada/molotov (só o H13Health cai).
                    -- Subida (reparo, estado aplicado) só rebaseia.
                    local prev = e.lastRatio or r
                    local damaged = false
                    if r < prev - 0.001 then
                        damaged = true
                        e.cause = "collision"
                        e.byPlayer = playerInvolvedInCrash(v, a)
                        if mult > 1 then r = math.max(0, r - (prev - r) * (mult - 1)); setRatio(v, e, r) end
                    end
                    if hf and e.lastHf and hf < e.lastHf - 0.02 and hf < r - 0.02 then
                        damaged = true
                        e.cause = "explosion"
                        -- Granada/molotov do jogo: sem instigador à mão. Suposição: foi o jogador se
                        -- ele está perto (no Free Ride só ele lança explosivos).
                        e.byPlayer = playerNear(v, CONFIG.NativeExplosionPlayerRadius)
                        r = hf
                        setRatio(v, e, r)
                    end
                    e.lastRatio, e.lastHf = r, hf
                    if damaged and r <= CONFIG.FireAt then
                        -- Auditoria 2026-11-27: queda nativa por batida entre carros de IA não
                        -- acende carro do tráfego enquanto a opção estiver desligada. A saúde e a
                        -- fumaça nativa ficam como o jogo deixou (não força ratio 0).
                        local trafficNoFire = e.cause == "collision" and isTraffic(v)
                            and not e.byPlayer and not CONFIG.TrafficCollisionFire
                        if trafficNoFire then
                            if r <= CONFIG.FireAt then
                                -- Não deixa a ratio nativa em 0: SetHealthRatio(0) acende o fogo
                                -- nativo do motor. Fica logo acima do limiar (fumaça, sem chama).
                                setRatio(v, e, CONFIG.FireAt + 0.01)
                                r = CONFIG.FireAt + 0.01
                            end
                            if not e.trafficNoFireLogged then
                                e.trafficNoFireLogged = true
                                dlog(string.format(
                                    "%s: batida de IA não incendeia carro de tráfego (%s desligado)",
                                    e.name, CONFIG.TrafficFireMenuId))
                            end
                        else
                            ignite(v, e, t, e.cause or "damage", false, e.byPlayer)
                        end
                    end
                end
                -- Resistência alta: o jogo reduz o dano nativo de colisão.
                local want = mult < 1 and (1 - mult) or 0
                if e.resistanceSet ~= want then
                    if pcall(function() v:SetDamageResistance(want) end) then e.resistanceSet = want end
                end
            end
        end
    end
    cleanupWrecks(player)
end

local function safeTick()
    local ok, err = pcall(tick)
    if not ok then log("ERRO no tick: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- Liga/desliga e API
---------------------------------------------------------------------------
local function restoreResistance()
    for a, e in pairs(S.cars) do
        if e.resistanceSet and e.resistanceSet ~= 0 then
            local v = live[a]
            if v and alive(v) and nameOf(v) == e.name then pcall(function() v:SetDamageResistance(0) end) end
            e.resistanceSet = 0
        end
    end
end

local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        -- Carros em chamas apagam (voltam a fumaça forte), resistência volta ao padrão.
        for a, e in pairs(S.cars) do
            if e.stage == "burning" then
                local car = live[a]
                if car and alive(car) and nameOf(car) == e.name then setRatio(car, e, 0.15) end
                e.stage = "ok"
            end
        end
        restoreResistance()
    end
    log(S.enabled and "ligado" or "desligado")
end

M.Config, M.State = CONFIG, S
M.SetEnabled = setEnabled
M.Tick = safeTick
-- Para teste e para outros módulos: dano (0..1) num carro, ou fogo direto.
-- Trava de teste (incidente de 21:15, jogador morto numa cadeia): recusa carro a menos de
-- ScriptMinPlayerDistance do jogador, ou com outro carro (de outro agente) no raio da cadeia.
-- force = true ignora (só com a trava bridge\player.lock).
local function scriptGuard(v, force)
    if force then return nil end
    local player = playerOf()
    if not player then return "sem jogador" end
    local ok, l = pcall(function() return v:K2_GetActorLocation() end)
    if not ok then return "sem posição" end
    local okP, pl = pcall(function() return player:K2_GetActorLocation() end)
    if okP and dist(l, pl) < CONFIG.ScriptMinPlayerDistance then return "jogador perto demais" end
    for _, o in ipairs(actorsOf(P.vehicle)) do
        if addrOf(o) ~= addrOf(v) and not hasTag(o, "MafiaVehicleDamage") then
            local okO, ol = pcall(function() return o:K2_GetActorLocation() end)
            if okO and dist(l, ol) < CONFIG.ChainDamageRadius * 2 then return "outro carro perto: " .. nameOf(o) end
        end
    end
    return nil
end

function M.Damage(v, amount, cause, force, byPlayer)
    if not alive(v) then return false end
    local why = scriptGuard(v, force)
    if why then log("Damage recusado: " .. why); return false, why end
    local e = entryFor(v)
    if not e then return false end
    live[e.addr] = v
    if not refreshEligibility(e, v, S.missionNow == true, now()) then return false, e.whyNot end
    -- Auditoria 2026-11-27: force = true também fura a política de batida de IA; sem force,
    -- cause "collision" em carro de tráfego segue a mesma regra do tick nativo (não incendeia).
    applyDamage(v, e, amount, cause or "script", now(), false, byPlayer == true, false, force == true)
    return true
end
function M.Ignite(v, cause, force, byPlayer)
    if not alive(v) then return false end
    local why = scriptGuard(v, force)
    if why then log("Ignite recusado: " .. why); return false, why end
    local e = entryFor(v)
    if not e then return false end
    live[e.addr] = v
    if not refreshEligibility(e, v, S.missionNow == true, now()) then return false, e.whyNot end
    ignite(v, e, now(), cause or "script", false, byPlayer == true)
    return true
end
-- Estado do carro mudou por fora (garagem aplicou um estado salvo, loja reparou): só atualiza a
-- linha de base, sem dano nem fogo. Carro marcado em chamas cuja saúde voltou acima de FireAt
-- deixa de queimar (o timer de explosão some); carcaça reparada (queima <= 0,3) volta a "ok".
function M.Rebaseline(v)
    if not alive(v) then return false end
    local e = entryFor(v)
    if not e then return false end
    local r = ratioOf(v)
    if e.stage == "burning" and r and r > CONFIG.FireAt then
        e.stage, e.explodeAt, e.nextResidual, e.fireAt = "ok", nil, nil, nil
    elseif e.stage == "wreck" then
        local burnt = true
        pcall(function() burnt = v:GetVehicleBurn() > 0.3 end)
        if not burnt and r and r > CONFIG.FireAt then e.stage = "ok" end
    end
    e.observed, e.lastRatio, e.lastHf = true, r, healthFraction(v)
    e.cause, e.byPlayer = nil, nil
    dlog(string.format("linha de base de %s: %.2f (%s)", e.name, r or -1, e.stage))
    return true
end

-- Para a polícia: civil morto pelo mod nos últimos 15 s -> { byPlayer, cause }, senão nil.
function M.KillInfo(victim)
    local a = addrOf(victim)
    local info = a and S.victims[a] or nil
    if not info then return nil end
    if os.time() - info.at > 15 then S.victims[a] = nil; return nil end
    if valid(victim) and nameOf(victim) ~= info.name then return nil end
    return { byPlayer = info.byPlayer, cause = "vehicle_explosion" }
end

function M.StageOf(v)
    local e = alive(v) and S.cars[addrOf(v)] or nil
    return e and e.stage or nil
end
_G.MafiaVehicleDamage = M

-- Garagem (vehicle_state_applied {vehicle, record}) e loja (vehicle_repaired {vehicle}) mudam a
-- saúde por fora: rebaseia para não ler como dano. Uma inscrição por dono (recarga substitui).
do
    local b = bus()
    if b and type(b.on) == "function" then
        local function rebase(data)
            local api = rawget(_G, "MafiaVehicleDamage")
            if type(data) == "table" and api and api.Rebaseline then api.Rebaseline(data.vehicle) end
        end
        b.on("vehicle_state_applied", "MafiaVehicleDamage", rebase)
        b.on("vehicle_repaired", "MafiaVehicleDamage", rebase)
    end
end

-- Despacho por tabela global: recarregar troca a implementação sem registrar o hook de novo.
_G.MVD_DISPATCH = _G.MVD_DISPATCH or {}
_G.MVD_DISPATCH.aggregate = function(ctx)
    local ok, err = pcall(onAggregateHits, ctx)
    if not ok then log("ERRO no hook de tiro: " .. tostring(err)) end
end

if not rawget(_G, "MVD_TEST_MODE") then
    if not _G.MVD_hookAggregate then
        local ok, pre, post = pcall(RegisterHook, "/Script/Nero.NeroGAFireWeapon:AggregateHits",
            function(ctx) local f = _G.MVD_DISPATCH.aggregate; if f then f(ctx) end end)
        if ok then _G.MVD_hookAggregate = { pre, post }; log("hook de tiro registrado")
        else log("falha no hook AggregateHits: " .. tostring(pre)) end
    end

    if _G.MVD_loop then pcall(CancelDelayedAction, _G.MVD_loop) end
    local gen = {}
    _G.MVD_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.TickMs, function()
        if _G.MVD_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.MVD_loop = handle

    local b = bus()
    if b and type(b.registerModule) == "function" then
        b.registerModule({
            id = CONFIG.ModuleId,
            name = T("Dano e explosão de veículos", "Vehicle damage and explosions"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                    get = function() return CONFIG.ActiveInMissions == true end,
                    set = function(v) CONFIG.ActiveInMissions = v == true end,
                },
                {
                    -- Auditoria 2026-11-27: desligado, batida entre carros de IA não acende
                    -- carro do tráfego (o dano continua). O id é a chave no config.ini.
                    id = CONFIG.TrafficFireMenuId, name = CONFIG.TrafficFireMenuName, kind = "bool",
                    get = function() return CONFIG.TrafficCollisionFire == true end,
                    set = function(v) CONFIG.TrafficCollisionFire = v == true end,
                },
                {
                    id = "resistance", name = T("Resistência dos carros", "Car toughness"), kind = "choice",
                    values = { "baixa", "normal", "alta" },
                    labels = { baixa = T("baixa (x1,6 dano)", "low (x1.6 damage)"), normal = "normal", alta = T("alta (x0,5 dano)", "high (x0.5 damage)") },
                    get = function() return CONFIG.Resistance end,
                    set = function(v)
                        if not CONFIG.ResistanceMult[v] then error("resistência inválida: " .. tostring(v)) end
                        CONFIG.Resistance = v
                    end,
                },
            },
        })
        log("registrado no menu F12")
    end
end

log(string.format("carregado (%s, resistência %s, missões %s, fogo por batida de trânsito %s)",
    S.enabled and "ligado" or "desligado", CONFIG.Resistance, tostring(CONFIG.ActiveInMissions),
    CONFIG.TrafficCollisionFire and "ligado" or "desligado"))
