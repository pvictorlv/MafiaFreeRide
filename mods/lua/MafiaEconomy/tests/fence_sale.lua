-- Teste ao vivo do desmanche do Pasquali (MafiaEconomy, canal w).
-- Pré-requisitos: jogador A PÉ no pátio do FenceGalante, a até 9 m do ponto do desmanche
-- (-102381, 81582, 3604), com a trava bridge/player.lock do agente. O jogo no Free Ride.
--
-- Uso:
--   python scripts/bridge.py -c w -f "E:/MafiaTOC-Modding/mods/lua/MafiaEconomy/tests/fence_sale.lua"
-- Depois de alguns segundos, leia o resultado:
--   python scripts/bridge.py -c w "print(_G.ECO_TEST_RESULT or 'ainda rodando')"
--
-- O que faz, sem deixar carro de teste:
--   1) recarrega o módulo (dofile do fonte) e confere que _G.MafiaGarage está ausente;
--   2) anota o saldo; spawna um Dufort 30 de teste (spawner do jogo) a ~5,7 m do ponto;
--   3) marca como último carro e inicia a venda direta (M.Sell), sem painel;
--   4) amostra as fases da inspeção a cada 500 ms;
--   5) ao terminar, confere o saldo e o carro, destrói sobras/spawner e RESTAURA o saldo;
--   6) grava o relatório em _G.ECO_TEST_RESULT.
-- O NPC do Pasquale NÃO é removido: ele é o recurso do mod (a limpeza por recarga o recria).

local TAG = "[ECO-TESTE] "
local function out(msg) print(TAG .. tostring(msg) .. "\n") end

local MOD = "E:/MafiaTOC-Modding/mods/lua/MafiaEconomy/Scripts/main.lua"
local SPOT = { X = -102381, Y = 81582, Z = 3604 }
local SPAWNER = "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_Dufort30.BP_Spawner_Vehicle_Dufort30_C"

local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function addrOf(o)
    if not valid(o) then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local function unwrap(e)
    local a = e
    if type(e) == "userdata" and e.get then pcall(function() a = e:get() end) end
    if valid(a) then return a end
    return nil
end

if _G.ECO_TEST and _G.ECO_TEST.running then
    out("já existe um teste rodando; apague _G.ECO_TEST e tente de novo")
    return
end

out("recarregando o módulo")
dofile(MOD)
local M = rawget(_G, "MafiaEconomy")
if type(M) ~= "table" or type(M.Sell) ~= "function" or type(M.Debug) ~= "table"
    or type(M.Debug.Sale) ~= "function" then
    out("ERRO: módulo novo não carregou")
    return
end

local H = require("UEHelpers")
local pawn = H.GetPlayer()
if not valid(pawn) then out("ERRO: sem jogador"); return end
local function ploc()
    local ok, l = pcall(function() return pawn:K2_GetActorLocation() end)
    return ok and l or nil
end
local p0 = ploc()
local dx, dy = p0.X - SPOT.X, p0.Y - SPOT.Y
local dist = math.sqrt(dx * dx + dy * dy)
out(string.format("jogador em %.0f %.0f %.0f (%.1f m do ponto)", p0.X, p0.Y, p0.Z, dist / 100))
if dist > 900 then out("ERRO: jogador longe do ponto (máx 9 m)"); return end
if M.Debug.PlayerVehicle() then out("ERRO: saia do carro antes do teste"); return end

local T = {
    running = true, startedAt = os.clock(), stage = "car",
    garageAbsent = (rawget(_G, "MafiaGarage") == nil),
    balance0 = M.GetMoney(), phases = {}, report = {}, carAddr = nil, spawnerAddr = nil,
    offer = nil, saleSeen = false, timeoutAt = os.clock() + 60,
}
_G.ECO_TEST = T

local function report(msg)
    T.report[#T.report + 1] = tostring(msg)
    out(msg)
end

-- spawna o carro de teste
local w = H.GetWorld()
local gs = H.GetGameplayStatics()
local cls = LoadAsset(SPAWNER)
if not valid(cls) then
    T.running = false; report("ERRO: spawner do carro não carregou"); _G.ECO_TEST_RESULT = table.concat(T.report, "\n"); return
end
local loc = { X = SPOT.X + 900, Y = SPOT.Y - 760, Z = SPOT.Z + 80 }
local okSp, sp = pcall(function() return w:SpawnActor(cls, loc, { Pitch = 0, Yaw = -48, Roll = 0 }) end)
if not okSp or not valid(sp) then
    T.running = false; report("ERRO: spawner do carro não criado"); _G.ECO_TEST_RESULT = table.concat(T.report, "\n"); return
end
T.spawnerAddr = addrOf(sp)
report("carro de teste: spawner criado")

local function destroyCar(c)
    if valid(c) then pcall(function() c:K2_DestroyActor() end) end
end
local function destroySpawnerInstance(keepCar)
    if not (sp and valid(sp) and addrOf(sp) == T.spawnerAddr) then return end
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if valid(comp) then
        local inst = nil
        pcall(function() inst = comp:GetSpawnedActorInstance() end)
        if valid(inst) then
            if keepCar then
                pcall(function() comp:RemoveSpawnedActorInstance(inst) end)
            else
                destroyCar(inst)
            end
        end
    end
    pcall(function() sp:K2_DestroyActor() end)
end

local function restoreBalance()
    local now = M.GetMoney()
    if not (now and T.balance0) then return end
    local delta = now - T.balance0
    if delta > 0 then M.TrySpend(delta)
    elseif delta < 0 then M.AddMoney(-delta) end
    report(string.format("saldo %s -> %s (restaurado para %s)", tostring(T.balance0), tostring(now), tostring(M.GetMoney())))
end

local gen = {}
_G.ECO_TEST_GEN = gen
local handle

local function finish(msg)
    if msg then report(msg) end
    T.running = false
    T.finishedAt = os.clock()
    if T.carValid then destroyCar(T.carValid) end
    destroySpawnerInstance(false)
    restoreBalance()
    T.carValid = nil
    T.done = true
    _G.ECO_TEST_RESULT = table.concat(T.report, "\n")
    if handle then pcall(CancelDelayedAction, handle) end
    return true
end

local function step()
    if _G.ECO_TEST_GEN ~= gen then
        if handle then pcall(CancelDelayedAction, handle) end
        return true
    end
    if not T.running then return true end
    local now = os.clock()
    if now > T.timeoutAt then return finish("TIMEOUT") end

    if T.stage == "car" then
        local comp = nil
        pcall(function() comp = sp.ActorSpawner end)
        local inst = nil
        if valid(comp) then pcall(function() inst = comp:GetSpawnedActorInstance() end) end
        if valid(inst) then
            T.carValid = inst
            T.carAddr = addrOf(inst)
            pcall(function() comp:RemoveSpawnedActorInstance(inst) end)
            pcall(function() sp:K2_DestroyActor() end)
            local l = nil
            pcall(function() l = inst:K2_GetActorLocation() end)
            report(string.format("carro nasceu em %.0f %.0f %.0f", l and l.X or 0, l and l.Y or 0, l and l.Z or 0))
            M.Debug.SetLastVehicle(inst)
            T.carAt = os.clock()
            T.stage = "waitnpc"
        end
        return false
    end

    if T.stage == "waitnpc" then
        local n = M.Debug.Npc()
        if valid(n) then
            report("MeshInfo=" .. tostring(M.Debug.MeshInfo()))
            T.stage = "sell"
        elseif os.clock() - (T.carAt or T.startedAt) > 20 then
            report("NPC não apareceu em 20 s; vendendo sem inspeção (fallback)")
            T.stage = "sell"
        end
        return false
    end

    if T.stage == "sell" then
        local offer, why, info = M.FenceOffer(T.carValid)
        T.offer = offer
        report("oferta=" .. tostring(offer) .. " (" .. tostring(info and (info.origin .. ", procurado " .. tostring(info.wanted)) or why) .. ")")
        if not offer then return finish("recusado: " .. tostring(why)) end
        local ok, err = M.Sell(T.carValid, "fence_pasquali")
        report("Sell=" .. tostring(ok) .. (err and (" " .. tostring(err)) or ""))
        if not ok then return finish("venda não iniciou") end
        T.saleSeen = true
        T.stage = "watch"
        return false
    end

    if T.stage == "watch" then
        local s = M.Debug.Sale()
        if s then
            local last = T.phases[#T.phases]
            if last ~= s.phase then
                T.phases[#T.phases + 1] = s.phase
                report("inspeção: fase " .. tostring(s.phase) .. " (" .. string.format("%.1f s", s.elapsed) ..
                    ") anim=" .. tostring(M.Debug.MeshInfo()))
            end
        else
            -- venda terminou: confere
            local m = M.GetMoney()
            local nav = T.carValid and valid(T.carValid) and addrOf(T.carValid) == T.carAddr
            report(string.format("fim da venda: carro %s, saldo %s (antes %s, oferta %s), fases=%s",
                nav and "AINDA EXISTE" or "destruído", tostring(m), tostring(T.balance0), tostring(T.offer),
                table.concat(T.phases, ">") or "-"))
            return finish(nil)
        end
        return false
    end
    return finish("estado de teste inesperado")
end

handle = LoopInGameThreadWithDelay(500, function()
    local ok, err = pcall(step)
    if not ok then
        T.running = false
        T.report[#T.report + 1] = "ERRO no passo: " .. tostring(err)
        _G.ECO_TEST_RESULT = table.concat(T.report, "\n")
        if handle then pcall(CancelDelayedAction, handle) end
        return true
    end
    return _G.ECO_TEST_GEN ~= gen
end)

out("teste iniciado (resultado em _G.ECO_TEST_RESULT)")
