-- Teste do saque com animação: o jogador precisa estar a <= LOOT_RADIUS (3,5 m) de um civil morto.
-- Chama MCC_API.lootLookedAtBody() (o mesmo caminho da tecla E) e lê o estado da animação.
-- O pagamento é adiado para LOOT_ANIM_PAY_FRACTION da animação; rode de novo após ~2 s para ver o Dinari.
local p = UEHelpers.GetPlayer()
local M = rawget(_G, 'MCC_API')
if not (valid(p) and M) then print('sem player/MCC_API') return end
local ecoCls = LoadAsset('/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C')
local eco = ecoCls and ecoCls:GetCDO()
local function dinari()
    if not valid(eco) then return '?' end
    local o = {}
    local ok = pcall(function() eco:GetDinari(p, o) end)
    return ok and tostring(o.Dinari) or '?'
end
print('dinari antes=' .. dinari())
local n = M.lootLookedAtBody()
print('loot retornou=' .. tostring(n))
local mesh = p.Mesh
if valid(mesh) then
    local ai = mesh:GetAnimInstance()
    local mont = 'semai'
    if valid(ai) then
        local m = ai:GetCurrentActiveMontage()
        mont = valid(m) and m:GetFName():ToString() or 'nenhuma'
    end
    print(string.format('animMode=%s montage=%s lootAnimUntil=%s',
        tostring(mesh:GetAnimationMode()), mont, tostring(_G.MCC and _G.MCC.lootAnimUntil)))
end
print('dinari agora=' .. dinari() .. ' (pagamento pode vir depois)')
