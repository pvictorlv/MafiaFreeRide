-- interiors_probe: sonda de interiores exploráveis (diagnóstico; Free Ride, build 24975580).
--
-- Achado ao vivo (2026-11-27, notes/interiors.md): um interior fica trancado no Free Ride
-- por duas travas. (1) Data Layers: *_Locked em Activated (2) e as camadas do interior
-- (BASE_RDL/Unlocked/Interior) em Unloaded (0). (2) Portas BP_Door_C com
-- IsUsableForPlayer=false. Destrancar = trocar as camadas e liberar as portas da área.
-- O apartamento, que abre com E, já vem com as duas destravadas pelo jogo.
--
-- Teclas (só agem quando chamadas):
--   Ctrl+F9   escuta das interações (cada E: interação, dono, posição antes/depois)
--   Ctrl+F10  inventário das interações num raio de 30 m (arquivo em dumps/)
--   Ctrl+F11  destranca o interior conhecido mais próximo e reaplica a cada 5 s
-- Pela ponte: _G.InteriorsProbe.unlock("TownHall"), .relock(name), .goTo(name),
--   .states(name), .inventory(), .list()
--
-- Regras de crash seguidas (notes/AGENT_BRIEF.md): valid() antes de tocar em qualquer
-- UObject; nada de GetSuperStruct em loop, TMap:ForEach ou StaticFindObject de /Game;
-- FindAllOf só sob demanda (tecla/ponte), nunca em loop ou hook.

local UEHelpers = require("UEHelpers")

local STATE_UNLOADED, STATE_ACTIVATED = 0, 2
local REAPPLY_MS = 5000
local INVENTORY_RADIUS_CM = 3000
local DUMP_DIR = "E:/MafiaTOC-Modding/dumps/"

-- Interiores conhecidos.
--   off/on = Data Layers a descarregar/ativar;
--   at     = ponto do teleporte (goTo vai ao PlayerStart mais próximo dele);
--   doors  = área onde as portas BP_Door_C são liberadas ao jogador (centro + raio em cm).
-- O centro das células de uma camada (RuntimeCellData.ContentBounds) NÃO serve como posição:
-- as células são grandes e o centro do TownHall caiu a 500 m do prédio. Use PlayerStarts.
local INTERIORS = {
    TownHall = {   -- verificado ao vivo 2026-11-27: interior carrega, porta da frente abre com E
        off = { "State0_SC_TownHall_Interior_Locked", "State_SC_TownHall_Exterior_Locked" },
        on = { "State0_SC_TownHall_Interior_BASE_RDL", "State0_SC_TownHall_Interior_Unlocked",
            "State0_SC_TownHall_Interior_1F_Unlocked", "State_SC_TownHall_Exterior_BASE_RDL",
            "State_SC_TownHall_Exterior_Unlocked" },
        at = { X = -20831, Y = -47339, Z = 16502 },   -- Challenges.FreeRide.Stealth.Townhall.Launch
        doors = { center = { X = -15500, Y = -47500 }, radius = 6000 },
    },
    Cathedral = {   -- TESTADO: sem interior (porta verde é StaticMeshActor, nenhum BP_Door_C)
        off = { "State_Cathedral_Locked" },
        on = { "State_Cathedral_BASE_RDL" },
        at = { X = -12560, Y = -37484, Z = 18641 },
        doors = { center = { X = -13000, Y = -36700 }, radius = 3500 },
    },
    Brothel = {   -- não testado; posição desconhecida (sem PlayerStart com nome), sem portas
        off = { "State_Brothel_Locked" },
        on = { "State_Brothel_Interior_BASE_RDL" },
        at = { X = 6382, Y = -60470, Z = 23489 },     -- centro das células: NÃO confiável
    },
    GalanteBar = {   -- verificado ao vivo 2026-11-27: porta BP_Door_GalanteBar_01_a_C abre com E
        off = { "State_GalanteBar_Locked" },
        on = { "State_GalanteBar_BASE_RDL", "State_GalanteBar_Interior" },
        at = { X = -46709, Y = 140519, Z = 606 },
        doors = { center = { X = -46369, Y = 142054 }, radius = 3000 },
    },
}

local DOOR_CLASS_PATH = "/Game/Nero/Items/BP_Door.BP_Door_C"

local function log(msg)
    print("[MafiaDevTools/interiors] " .. tostring(msg) .. "\n")
end

local function valid(o)
    if o == nil or type(o) ~= "userdata" or not o.IsValid then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function unwrap(e)
    if type(e) == "userdata" and e.get then
        local ok, v = pcall(function() return e:get() end)
        return ok and v or nil
    end
    return e
end

local function dist(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function nameOf(o)
    if not valid(o) then return "<inválido>" end
    local ok, s = pcall(function() return o:GetFName():ToString() end)
    return ok and s or "<?>"
end

local function classNameOf(o)
    if not valid(o) then return "<inválido>" end
    local ok, c = pcall(function() return o:GetClass() end)
    return (ok and valid(c)) and nameOf(c) or "<?>"
end

---------------------------------------------------------------------------------------
-- Data Layers
---------------------------------------------------------------------------------------
local classCache = {}
local function scriptClass(path)
    local c = classCache[path]
    if valid(c) then return c end
    local ok, loaded = pcall(LoadAsset, path)
    if ok and valid(loaded) then classCache[path] = loaded return loaded end
    return nil
end

local function dataLayerSubsystem()
    local world = UEHelpers.GetWorld()
    local libCls = scriptClass("/Script/Engine.SubsystemBlueprintLibrary")
    local subCls = scriptClass("/Script/Engine.DataLayerSubsystem")
    if not (valid(world) and libCls and subCls) then return nil end
    local ok, sub = pcall(function() return libCls:GetCDO():GetWorldSubsystem(world, subCls) end)
    return (ok and valid(sub)) and sub or nil
end

-- Nome do asset -> UDataLayerAsset. Montado sob demanda (FindAllOf) e revalidado a cada uso.
local layerAssets = {}
local function layerAsset(name)
    local a = layerAssets[name]
    if valid(a) then return a end
    layerAssets = {}
    for _, inst in ipairs(FindAllOf("DataLayerInstanceWithAsset") or {}) do
        if valid(inst) then
            local ok, asset = pcall(function() return inst.DataLayerAsset end)
            if ok and valid(asset) then layerAssets[nameOf(asset)] = asset end
        end
    end
    return layerAssets[name]
end

local function layerState(sub, name)
    local a = layerAsset(name)
    if not a then return nil end
    local ok, st = pcall(function() return sub:GetDataLayerInstanceEffectiveRuntimeState(a) end)
    return ok and st or nil
end

local function setLayer(sub, name, state)
    local a = layerAsset(name)
    if not a then log("camada não encontrada: " .. name) return false end
    local ok, err = pcall(function() sub:SetDataLayerInstanceRuntimeState(a, state, false) end)
    if not ok then log("ERRO ao mudar " .. name .. ": " .. tostring(err)) end
    return ok
end

local function states(name)
    local def, sub = INTERIORS[name], dataLayerSubsystem()
    if not (def and sub) then return nil end
    local parts = {}
    for _, group in ipairs({ def.off, def.on }) do
        for _, layer in ipairs(group) do
            parts[#parts + 1] = string.format("%s=%s", layer, tostring(layerState(sub, layer)))
        end
    end
    local line = name .. ": " .. table.concat(parts, "  ")
    log(line)
    return line
end

-- Aplica o destrancamento. Devolve quantas camadas estavam fora do estado desejado
-- (0 = o jogo não desfez nada desde a última aplicação).
local function apply(name)
    local def, sub = INTERIORS[name], dataLayerSubsystem()
    if not (def and sub) then return -1 end
    local drift = 0
    for _, layer in ipairs(def.off) do
        if layerState(sub, layer) ~= STATE_UNLOADED then
            drift = drift + 1
            setLayer(sub, layer, STATE_UNLOADED)
        end
    end
    for _, layer in ipairs(def.on) do
        if layerState(sub, layer) ~= STATE_ACTIVATED then
            drift = drift + 1
            setLayer(sub, layer, STATE_ACTIVATED)
        end
    end
    return drift
end

---------------------------------------------------------------------------------------
-- Portas: cada BP_Door_C tem flags por instância. No Free Ride as do TownHall vêm com
-- IsUsableForPlayer=false e bIsInteractionAvailable=false (Locked=false). As funções do
-- próprio blueprint, SetDoorUsableForPlayer(bool) e EnableInteraction(), liberam o E nativo
-- (animação, som e navlink da porta). Verificado ao vivo na porta da frente do TownHall.
-- Portas com PermanentlyLocked ou Locked ficam como estão (fechadura/arrombamento é do jogo).
-- Quando o streaming recarrega o prédio a porta volta às flags originais; o vigia reaplica.
---------------------------------------------------------------------------------------
local doorClassCache = nil
local function doorClass()
    if valid(doorClassCache) then return doorClassCache end
    local ok, c = pcall(LoadAsset, DOOR_CLASS_PATH)
    doorClassCache = (ok and valid(c)) and c or nil
    return doorClassCache
end

local releasedDoors = {}   -- nome do interior -> { [caminho da porta] = true }

local function boolField(actor, field)
    local ok, v = pcall(function() return actor[field] end)
    return ok and v == true
end

-- Libera as portas da área do interior. Devolve (liberadas agora, portas na área).
local function releaseDoors(name)
    local def = INTERIORS[name]
    if not (def and def.doors) then return 0, 0 end
    local world, gs, cls = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics(), doorClass()
    if not (valid(world) and valid(gs) and cls) then return 0, 0 end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return 0, 0 end
    local released, inArea = 0, 0
    local set = releasedDoors[name] or {}
    releasedDoors[name] = set
    for _, e in ipairs(arr) do
        local door = unwrap(e)
        if valid(door) then
            local okL, l = pcall(function() return door:K2_GetActorLocation() end)
            if okL and l and dist({ X = l.X, Y = l.Y, Z = 0 }, { X = def.doors.center.X, Y = def.doors.center.Y, Z = 0 }) <= def.doors.radius then
                inArea = inArea + 1
                local blocked = boolField(door, "PermanentlyLocked") or boolField(door, "Locked")
                -- Porta aberta fica com bIsInteractionAvailable=false de propósito
                -- (EnableInteractionAfterClosing=false): conta como liberada.
                local ready = boolField(door, "bIsOpen")
                    or (boolField(door, "IsUsableForPlayer") and boolField(door, "bIsInteractionAvailable"))
                if not blocked and not ready then
                    local ok1 = pcall(function() door:SetDoorUsableForPlayer(true) end)
                    local ok2 = pcall(function() door:EnableInteraction() end)
                    if ok1 and ok2 then
                        released = released + 1
                        local okP, p = pcall(function() return door:GetFullName() end)
                        if okP and p then set[p] = true end
                    end
                end
            end
        end
    end
    return released, inArea
end

local function lockDoorsAgain(name)
    local def, set = INTERIORS[name], releasedDoors[name]
    if not (def and set) then return 0 end
    local world, gs, cls = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics(), doorClass()
    if not (valid(world) and valid(gs) and cls) then return 0 end
    local arr, n = {}, 0
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return 0 end
    for _, e in ipairs(arr) do
        local door = unwrap(e)
        if valid(door) then
            local okP, p = pcall(function() return door:GetFullName() end)
            if okP and set[p] then
                pcall(function() door:SetDoorUsableForPlayer(false) end)
                n = n + 1
            end
        end
    end
    releasedDoors[name] = nil
    return n
end

local unlocked = {}   -- nome -> true enquanto o vigia reaplica
local watching = false

local function watchLoop()
    -- game thread: ExecuteWithDelay roda na thread async e corrompe o heap Lua (crash 28/11 18:22)
    ExecuteInGameThreadWithDelay(REAPPLY_MS, function()
        ExecuteInGameThread(function()
            local any = false
            for name in pairs(unlocked) do
                any = true
                local ok, drift = pcall(apply, name)
                if not ok then
                    log("ERRO no vigia (" .. name .. "): " .. tostring(drift))
                elseif drift > 0 then
                    log(string.format("vigia: o jogo desfez %d camada(s) de %s; reaplicado", drift, name))
                end
                local okD, released = pcall(releaseDoors, name)
                if not okD then
                    log("ERRO no vigia de portas (" .. name .. "): " .. tostring(released))
                elseif released > 0 then
                    log(string.format("vigia: %d porta(s) de %s liberada(s) (recarregadas pelo streaming)", released, name))
                end
            end
            if any then watchLoop() else watching = false end
        end)
    end)
end

local function unlock(name)
    if not INTERIORS[name] then log("interior desconhecido: " .. tostring(name)) return false end
    local drift = apply(name)
    if drift < 0 then log("subsistema de Data Layer indisponível") return false end
    local released, inArea = releaseDoors(name)
    unlocked[name] = true
    log(string.format("%s destrancado: %d camada(s) mudada(s), %d de %d porta(s) liberada(s); vigia a cada %d s",
        name, drift, released, inArea, REAPPLY_MS / 1000))
    if not watching then watching = true watchLoop() end
    return true
end

local function relock(name)
    local def, sub = INTERIORS[name], dataLayerSubsystem()
    if not (def and sub) then return false end
    unlocked[name] = nil
    local doors = lockDoorsAgain(name)
    for _, layer in ipairs(def.on) do setLayer(sub, layer, STATE_UNLOADED) end
    for _, layer in ipairs(def.off) do setLayer(sub, layer, STATE_ACTIVATED) end
    log(string.format("%s trancado de novo (%d porta(s) bloqueada(s); camadas do Free Ride)", name, doors))
    return true
end

---------------------------------------------------------------------------------------
-- Teleporte: PlayerStart mais próximo do interior (sempre carregado e no chão)
---------------------------------------------------------------------------------------
local function playerCharacter()
    local p = UEHelpers.GetPlayer()
    if not valid(p) then return nil end
    local ok, cm = pcall(function() return p.CharacterMovement end)
    if not (ok and valid(cm)) then return nil end
    return p
end

local function nearestPlayerStart(target)
    local world, gs = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    local cls = scriptClass("/Script/Engine.PlayerStart")
    if not (valid(world) and valid(gs) and cls) then return nil end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return nil end
    local best, bestD, bestTag = nil, math.huge, ""
    for _, e in ipairs(arr) do
        local a = unwrap(e)
        if valid(a) then
            local ok, l = pcall(function() return a:K2_GetActorLocation() end)
            if ok and l then
                local d = dist({ X = l.X, Y = l.Y, Z = l.Z }, target)
                if d < bestD then
                    local okT, tag = pcall(function() return a.PlayerStartTag:ToString() end)
                    best, bestD, bestTag = { X = l.X, Y = l.Y, Z = l.Z }, d, okT and tag or ""
                end
            end
        end
    end
    return best, bestD, bestTag
end

local function goTo(name)
    local def = INTERIORS[name]
    if not def then log("interior desconhecido: " .. tostring(name)) return false end
    local p = playerCharacter()
    if not p then log("jogador a pé não encontrado (está num veículo ou menu?)") return false end
    local spot, d, tag = nearestPlayerStart(def.at)
    if not spot then log("nenhum PlayerStart encontrado") return false end
    local ok, moved = pcall(function()
        return p:K2_TeleportTo({ X = spot.X, Y = spot.Y, Z = spot.Z + 50 }, { Pitch = 0, Yaw = 0, Roll = 0 })
    end)
    log(string.format("goTo %s: PlayerStart '%s' a %.0f m do interior -> %s", name, tag, d / 100,
        tostring(ok and moved)))
    return ok and moved == true
end

local function nearestInterior()
    local p = UEHelpers.GetPlayer()
    if not valid(p) then return nil end
    local l = p:K2_GetActorLocation()
    local best, bestD = nil, math.huge
    for name, def in pairs(INTERIORS) do
        local d = dist({ X = l.X, Y = l.Y, Z = l.Z }, def.at)
        if d < bestD then best, bestD = name, d end
    end
    return best, bestD
end

---------------------------------------------------------------------------------------
-- Inventário e escuta das interações
---------------------------------------------------------------------------------------
local function describeComponent(comp, origin)
    local okO, owner = pcall(function() return comp:GetOwner() end)
    if not (okO and valid(owner)) then return nil end
    local okL, l = pcall(function() return owner:K2_GetActorLocation() end)
    if not (okL and l) then return nil end
    local d = dist({ X = l.X, Y = l.Y, Z = l.Z }, origin)
    local function interaction(field)
        local ok, it = pcall(function() return comp[field] end)
        if not (ok and valid(it)) then return "-" end
        local okU, unavailable = pcall(function() return it:GetIsInteractionUnavailable() end)
        local okS, st = pcall(function() return it.CurrentInteractState end)
        return string.format("%s(unavail=%s,state=%s)", classNameOf(it),
            tostring(okU and unavailable), tostring(okS and st))
    end
    local okSt, st = pcall(function() return comp.InteractableState end)
    return d, string.format("%6.1f m  %s  @ %.0f %.0f %.0f  compState=%s  P=%s  S=%s",
        d / 100, classNameOf(owner), l.X, l.Y, l.Z, tostring(okSt and st),
        interaction("PrimaryInteraction"), interaction("SecondaryInteraction"))
end

local function inventory()
    local p = UEHelpers.GetPlayer()
    if not valid(p) then log("jogador não encontrado") return end
    local l = p:K2_GetActorLocation()
    local origin = { X = l.X, Y = l.Y, Z = l.Z }
    local rows = {}
    for _, comp in ipairs(FindAllOf("H13InteractableComponent") or {}) do
        if valid(comp) then
            local d, line = describeComponent(comp, origin)
            if d and d <= INVENTORY_RADIUS_CM then rows[#rows + 1] = { d = d, line = line } end
        end
    end
    table.sort(rows, function(a, b) return a.d < b.d end)
    local lines = {}
    for i, r in ipairs(rows) do
        lines[i] = r.line
        if i <= 15 then log(r.line) end
    end
    local path = DUMP_DIR .. "interactables_" .. os.date("%Y%m%d_%H%M%S") .. ".txt"
    local f = io.open(path, "w")
    if f then f:write(table.concat(lines, "\n"), "\n") f:close() end
    log(string.format("%d interações em %d m (lista em %s)", #rows, INVENTORY_RADIUS_CM / 100, path))
end

local listening, hooked = false, false

local function onInteractionEvent(label, ctx)
    if not listening then return end
    local it = unwrap(ctx)
    if not valid(it) then return end
    local okO, owner = pcall(function() return it.InteractionOwner:Get() end)
    local p = UEHelpers.GetPlayer()
    local before = valid(p) and p:K2_GetActorLocation() or nil
    log(string.format("%s: %s, dono %s", label, classNameOf(it), okO and classNameOf(owner) or "?"))
    if before then
        local b = { X = before.X, Y = before.Y, Z = before.Z }
        ExecuteInGameThreadWithDelay(2000, function()
            ExecuteInGameThread(function()
                local p2 = UEHelpers.GetPlayer()
                if not valid(p2) then return end
                local a = p2:K2_GetActorLocation()
                log(string.format("  posição 2 s depois: deslocou %.1f m", dist({ X = a.X, Y = a.Y, Z = a.Z }, b) / 100))
            end)
        end)
    end
end

local function toggleListener()
    if not hooked then
        local base = "/Script/H13InteractionSystem.H13Interaction:"
        for _, fn in ipairs({ "OnInputStarted", "OnInteractionCompleted" }) do
            local ok, err = pcall(RegisterHook, base .. fn, function(ctx)
                pcall(onInteractionEvent, fn, ctx)
            end)
            log(string.format("hook %s: %s", fn, ok and "ok" or tostring(err)))
        end
        hooked = true
    end
    listening = not listening
    log("escuta de interações " .. (listening and "LIGADA" or "desligada"))
end

local function unlockNearest()
    local name, d = nearestInterior()
    if not name then return end
    log(string.format("interior conhecido mais próximo: %s a %.0f m", name, d / 100))
    unlock(name)
end

local function list()
    local names = {}
    for name in pairs(INTERIORS) do names[#names + 1] = name end
    table.sort(names)
    log("interiores conhecidos: " .. table.concat(names, ", "))
    return names
end

local function safe(label, fn)
    return function()
        ExecuteInGameThread(function()
            local ok, err = pcall(fn)
            if not ok then log("ERRO em " .. label .. ": " .. tostring(err)) end
        end)
    end
end

_G.InteriorsProbe = {
    unlock = unlock, relock = relock, goTo = goTo, states = states,
    inventory = inventory, list = list, INTERIORS = INTERIORS,
}

RegisterKeyBind(Key.F9, { ModifierKey.CONTROL }, safe("listener", toggleListener))
RegisterKeyBind(Key.F10, { ModifierKey.CONTROL }, safe("inventory", inventory))
RegisterKeyBind(Key.F11, { ModifierKey.CONTROL }, safe("unlockNearest", unlockNearest))

log("carregado. Ctrl+F9 escuta | Ctrl+F10 interações 30 m | Ctrl+F11 destranca interior próximo")
