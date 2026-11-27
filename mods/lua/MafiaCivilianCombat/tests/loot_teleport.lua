-- Sequência de teste do saque com animação: usa o civil morto de tests/kill_wiso_test.lua
-- (_G.MCC_LAST_TEST.target), teleporta o jogador para 1 m do corpo e chama MCC_API.lootLookedAtBody.
-- REQUER a trava bridge/player.lock (move o jogador). NÃO restaura sozinho: rode loot_teleport_read.lua
-- em ~1,5 s para ler o resultado (Dinari/anim) e devolver o jogador à origem.
local p = UEHelpers.GetPlayer()
local pc = p and p.Controller
local M = rawget(_G, 'MCC_API')
local S = rawget(_G, 'MCC')
local T = rawget(_G, 'MCC_LAST_TEST')
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
if not (valid(p) and valid(pc) and type(M) == 'table' and valid(w) and valid(gs)) then print('sem player/controller/MCC_API') return end
if not (T and T.target) then print('sem MCC_LAST_TEST (rode kill_wiso_test primeiro)') return end
local par = nil
pcall(function() par = p:GetAttachParentActor() end)
if valid(par) then print('jogador preso a ' .. path(par) .. ' (saque exige a pé); abortando') return end
local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
local arr = {}
gs:GetAllActorsOfClass(w, civCls, arr)
local corpse = nil
for _, e in ipairs(arr) do
    local c = e
    if type(e) == 'userdata' and e.get then local ok, v = pcall(function() return e:get() end); c = ok and v or nil end
    if valid(c) and path(c) == T.target then corpse = c end
end
if not valid(corpse) then print('corpo não existe mais: ' .. T.target) return end
local key = (T.target:gsub('^%S+ ', ''))
local dead = S and S.dead and S.dead[key]
if not dead then print('corpo não está marcado como morto pelo mod; abortando') return end
local origin = p:K2_GetActorLocation()
local rot = pc:GetControlRotation()
local cl = corpse:K2_GetActorLocation()
local pl = origin
local dx, dy = pl.X - cl.X, pl.Y - cl.Y
local len = math.sqrt(dx * dx + dy * dy)
if len < 1 then dx, dy, len = 1, 0, 1 end
local dest = { X = cl.X + (dx / len) * 100, Y = cl.Y + (dy / len) * 100, Z = cl.Z }
local moved = p:K2_TeleportTo(dest, rot)
_G.MCC_LOOT_TP = { origin = origin, rot = rot, target = T.target }
print(string.format('teleporte=%s destino=%.0f %.0f %.0f corpo=%s', tostring(moved), dest.X, dest.Y, dest.Z, T.target))
local ecoCls = LoadAsset('/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C')
local eco = ecoCls and ecoCls:GetCDO()
local function dinari()
    if not valid(eco) then return -1 end
    local o = {}
    local ok = pcall(function() eco:GetDinari(p, o) end)
    return ok and tonumber(o.Dinari) or -1
end
_G.MCC_LOOT_TP.dinariBefore = dinari()
local got = M.lootLookedAtBody()
_G.MCC_LOOT_TP.got = got
local mesh = p.Mesh
local mont = 'semai'
if valid(mesh) then
    local ai = mesh:GetAnimInstance()
    if valid(ai) then
        local m = ai:GetCurrentActiveMontage()
        mont = valid(m) and m:GetFName():ToString() or 'nenhuma'
    end
end
_G.MCC_LOOT_TP.animMode = valid(mesh) and mesh:GetAnimationMode() or -1
_G.MCC_LOOT_TP.montage = mont
_G.MCC_LOOT_TP.lootAnimUntil = S and S.lootAnimUntil
print('loot retornou=' .. tostring(got) .. ' animMode=' .. tostring(_G.MCC_LOOT_TP.animMode) .. ' montage=' .. mont)
print('rode loot_teleport_read em ~1,5 s')
