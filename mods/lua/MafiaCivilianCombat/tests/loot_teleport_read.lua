-- Lê o resultado de tests/loot_teleport.lua ou tests/loot_wiso_instant.lua, restaura o jogador à
-- origem/rotação salva e limpa o estado de teste. Rodar ~1,5 s depois.
local T = rawget(_G, 'MCC_LOOT_TP')
local p = UEHelpers.GetPlayer()
local S = rawget(_G, 'MCC')
if not T then print('sem MCC_LOOT_TP (rode loot_teleport/loot_wiso_instant primeiro)') return end
if not valid(p) then print('sem player') return end
local function dinari()
    local ecoCls = LoadAsset('/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C')
    local eco = ecoCls and ecoCls:GetCDO()
    if not valid(eco) then return -1 end
    local o = {}
    local ok = pcall(function() eco:GetDinari(p, o) end)
    return ok and tonumber(o.Dinari) or -1
end
print('alvo=' .. tostring(T.target))
print('loot retornou=' .. tostring(T.got) .. ' animMode=' .. tostring(T.animMode) .. ' montage=' .. tostring(T.montage))
print('lootAnimUntil=' .. tostring(T.lootAnimUntil) .. ' agora=' .. string.format('%.2f', os.clock()))
print('dinari antes=' .. tostring(T.dinariBefore) .. ' agora=' .. tostring(dinari()))
if T.key and S and S.dead and S.dead[T.key] then
    print('looted=' .. tostring(S.dead[T.key].looted))
end
local l = p:K2_GetActorLocation()
print(string.format('player atual %.0f %.0f %.0f | origem %.0f %.0f %.0f', l.X, l.Y, l.Z, T.origin.X, T.origin.Y, T.origin.Z))
if valid(p) and T.origin then
    local ok = pcall(function() return p:K2_TeleportTo(T.origin, T.rot) end)
    print('restaurado=' .. tostring(ok))
end
_G.MCC_LOOT_TP = nil
print('fim')
