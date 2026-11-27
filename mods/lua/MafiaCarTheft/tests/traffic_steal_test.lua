-- Teste ponta a ponta do roubo de carro do tráfego com motorista, no estado real (canal z).
--   python scripts\bridge.py -c z "_G.CT_STEP='find'"  e depois  -f este arquivo
-- Etapas (_G.CT_STEP):
--   find    : lista carros com tag MafiaTraffic, motorista e distância (só leitura)
--   bring   : leva o carro de tráfego com motorista mais próximo para ~3,5 m à frente da câmera,
--             parado (só se nenhum estiver a menos de 6 m; teleporte de 1 carro)
--   steal   : inscreve um ouvinte temporário de car_stolen e chama _G.CARTHEFT.onStealKey()
--             (o loop real do mod roda o job)
--   status  : fase do job, motorista no banco, jogador no carro, evento recebido
--   cleanup : remove o ouvinte e as globais de teste
-- Tudo checa valid(); sem FindAllOf (GetAllActorsOfClass).
local function ok(o) return o ~= nil and o:IsValid() end
local step = _G.CT_STEP or "status"
local CT = rawget(_G, "CARTHEFT")
if not CT then print("sem _G.CARTHEFT (MafiaFreeRide carregado?)") return end
local p = UEHelpers.GetPlayer()
if not ok(p) then print("sem jogador") return end

local function vehicles()
    -- Pelo mod: GetAllActorsOfClass com a classe em cache (sem StaticFindObject a cada comando).
    return CT.getAllVehicles()
end
local function hasTag(v, t)
    local tags = CT.actorTags(v)
    for _, x in ipairs(tags) do if x == t then return true end end
    return false
end
local function driverOf(v)
    local seats = CT.getSeatsComponent(v); if not seats then return nil end
    local seat = CT.getDriverSeat(seats); return seat and CT.seatedCharacter(seat), seat
end
local pp = p:K2_GetActorLocation()
local function d2(v) local l = v:K2_GetActorLocation(); return math.sqrt((l.X - pp.X) ^ 2 + (l.Y - pp.Y) ^ 2) end

if step == "find" then
    for _, v in ipairs(vehicles()) do
        if hasTag(v, "MafiaTraffic") then
            local drv = driverOf(v)
            print(string.format("%s %.0fm motorista=%s vel=%.0f", v:GetFName():ToString(), d2(v) / 100,
                drv and drv:GetFName():ToString() or "-", CT.CONFIG and 0 or 0))
        end
    end
    print("modo=" .. tostring(_G.CARTHEFT_mode) .. " missao=" .. tostring(CT.inMissionContext()) .. " job=" .. tostring(CT.isJobActive()))
elseif step == "bring" then
    local best, bd = nil, 1e12
    for _, v in ipairs(vehicles()) do
        if hasTag(v, "MafiaTraffic") and driverOf(v) and not v:IsPlayerInVehicle() then
            local d = d2(v); if d < bd then best, bd = v, d end
        end
    end
    if not best then print("nenhum carro de tráfego com motorista") return end
    if bd < 600 then print("já perto: " .. best:GetFName():ToString()) _G.CT_car = best return end
    local pc = UEHelpers.GetPlayerController(); if not ok(pc) then return end
    local cm = pc.PlayerCameraManager; if not ok(cm) then return end
    local rot = cm:GetCameraRotation(); local yaw = math.rad(rot.Yaw)
    local dest = { X = pp.X + math.cos(yaw) * 380, Y = pp.Y + math.sin(yaw) * 380, Z = pp.Z + 50 }
    -- Solta do tráfego antes: senão o MafiaTraffic remove o carro teleportado (visto ao vivo).
    CT.releaseFromTraffic(best)
    CT.stopVehicle(best)
    best:K2_TeleportTo(dest, { Pitch = 0, Yaw = rot.Yaw + 90, Roll = 0 })
    CT.stopVehicle(best) -- de novo depois do teleporte (no 1º teste o carro andou 13 m)
    _G.CT_car = best
    print("trazido " .. best:GetFName():ToString() .. string.format(" de %.0fm", bd / 100))
elseif step == "steal" then
    _G.CT_event = nil
    local bus = rawget(_G, "MFR")
    if bus then bus.on("car_stolen", "cartheft_test", function(e)
        _G.CT_event = string.format("vehicle=%s driver=%s loc=%s",
            ok(e.vehicle) and e.vehicle:GetFName():ToString() or "-", ok(e.driver) and e.driver:GetFName():ToString() or "nil",
            e.location and string.format("%.0f,%.0f", e.location.X, e.location.Y) or "nil")
    end) end
    print("look=" .. tostring(ok(_G.CT_car) and CT.isLookingAt(_G.CT_car)))
    CT.onStealKey()
    print("job: " .. tostring(_G.CARTHEFT_job and _G.CARTHEFT_job.phase))
elseif step == "status" then
    local v = _G.CT_car
    if not ok(v) then print("sem carro de teste") return end
    local drv = driverOf(v)
    print(string.format("job=%s motorista=%s jogadorNoCarro=%s motor=%s dist=%.0fcm evento=%s",
        tostring(_G.CARTHEFT_job and _G.CARTHEFT_job.phase or "fim"), drv and drv:GetFName():ToString() or "-",
        tostring(v:IsPlayerInVehicle()), tostring(v:IsEngineRunning()), d2(v), tostring(_G.CT_event)))
elseif step == "cleanup" then
    local bus = rawget(_G, "MFR"); if bus then bus.on("car_stolen", "cartheft_test", nil) end
    _G.CT_car, _G.CT_event = nil, nil
    print("limpo")
end
