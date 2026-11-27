-- Teste do roubo pela ponte, em etapas (o mesmo roteiro usado na verificação ao vivo).
--   python scripts\bridge.py -c d "_G.CT_STEP='load'"  e depois  -f este arquivo
-- Etapas (_G.CT_STEP):
--   load     : carrega o mod em modo de teste (sem teclas, sem loop; tick manual)
--   seat_npc : monta (sem animação) o civil mais próximo (< 30 m) no motorista do carro mais próximo
--   steal    : chama onStealKey() como se a tecla fosse apertada
--   tick     : um passo da máquina de estados (rode a cada ~1 s até "fim")
--   status   : quem está no banco do motorista e se o jogador está no carro
--   cleanup  : apaga as globais de teste
-- Tudo checa valid() antes de usar UObject. Struct: só FGameplayTag lida do jogo.
local function ok(o) return o ~= nil and o:IsValid() end
local step = _G.CT_STEP or "status"
if step == "load" then
    _G.CARTHEFT_TEST_MODE = true
    _G.CARTHEFT_logbuf = {}
    dofile("E:/MafiaTOC-Modding/mods/lua/MafiaCarTheft/Scripts/main.lua")
    print("modo do jogo: " .. tostring(_G.CARTHEFT and _G.CARTHEFT.progressionModeName()))
    return
end
if step == "cleanup" then
    _G.CT_npc, _G.CARTHEFT, _G.CARTHEFT_job, _G.CARTHEFT_TEST_MODE, _G.CARTHEFT_logbuf = nil, nil, nil, nil, nil
    print("limpo")
    return
end
local CT = _G.CARTHEFT
if not CT then print("rode a etapa load antes"); return end
local p = UEHelpers.GetPlayer()
if not ok(p) then print("sem jogador"); return end
CT.CONFIG.MAX_DISTANCE_CM = 1200
local v = CT.findNearestVehicle(p)
if not ok(v) then print("sem carro a 12 m"); return end
local seats = CT.getSeatsComponent(v)
if not seats then print("sem bancos"); return end
local seat, seatId = CT.getDriverSeat(seats)
if not seat then print("sem banco de motorista"); return end
_G.CARTHEFT_logbuf = {}

if step == "seat_npc" then
    if CT.seatedCharacter(seat) then print("banco já ocupado"); return end
    local pp, best, bd = p:K2_GetActorLocation(), nil, 3000
    for _, c in ipairs(FindAllOf("NeroCivilianCharacter") or {}) do
        if ok(c) then
            local l = c:K2_GetActorLocation()
            local d = math.sqrt((l.X - pp.X) ^ 2 + (l.Y - pp.Y) ^ 2)
            if d < bd then best, bd = c, d end
        end
    end
    if not best then print("sem civil a 30 m"); return end
    _G.CT_npc = best
    print("civil " .. best:GetFName():ToString() .. " -> " .. tostring(CT.mountCharacter(best, v, seatId, false)))
elseif step == "steal" then
    CT.onStealKey()
    print("job: " .. tostring(_G.CARTHEFT_job and _G.CARTHEFT_job.phase))
elseif step == "tick" then
    if _G.CARTHEFT_job then CT.tick() end
    print("job: " .. tostring(_G.CARTHEFT_job and _G.CARTHEFT_job.phase or "fim"))
end
local ch = CT.seatedCharacter(seat)
print("motorista: " .. (ch and ch:GetFName():ToString() or "nenhum") .. " | jogador no carro: " .. tostring(v:IsPlayerInVehicle()))
if #_G.CARTHEFT_logbuf > 0 then print("log: " .. table.concat(_G.CARTHEFT_logbuf, " | ")) end
