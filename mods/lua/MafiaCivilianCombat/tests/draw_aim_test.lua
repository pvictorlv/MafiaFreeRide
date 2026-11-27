-- Teste de MCC_API.drawWeaponAndAim(pawn, target). REQUER a trava bridge/player.lock (muda a câmera).
-- Escolhe um civil vivo perto, chama a API e guarda o estado pós ~1,5 s em _G.MCC_DRAW_TEST.
-- Rode tests/draw_aim_read.lua depois para ler e restaurar a câmera.
local p = UEHelpers.GetPlayer()
local pc = p and p.Controller
local M = rawget(_G, 'MCC_API')
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
if not (valid(p) and valid(pc) and valid(w) and valid(gs) and M) then print('sem player/controller/MCC_API') return end
local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
local arr = {}
gs:GetAllActorsOfClass(w, civCls, arr)
local pl = p:K2_GetActorLocation()
local target, td = nil, nil
for _, e in ipairs(arr) do
    local c = e
    if type(e) == 'userdata' and e.get then local ok, v = pcall(function() return e:get() end); c = ok and v or nil end
    if valid(c) then
        local l = c:K2_GetActorLocation()
        local d = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2 + (l.Z - pl.Z) ^ 2)
        if d > 300 and d < 5000 and (not td or d < td) then target, td = c, d end
    end
end
local rot = pc:GetControlRotation()
_G.MCC_DRAW_TEST = { target = valid(target) and path(target) or nil, rot = rot, d = td }
local toks = {}
local function tagsOf(o)
    local t = {}
    local out = {}
    pcall(function() o:GetOwnedGameplayTags(t) end)
    for _, x in ipairs(t.GameplayTags or {}) do
        local s = x:get().TagName:ToString()
        if s:find('Weapon') or s:find('Aiming') or s:find('Holster') or s:find('Switch') then out[#out + 1] = s end
    end
    return out
end
toks = tagsOf(p)
print('target=' .. tostring(_G.MCC_DRAW_TEST.target) .. (td and string.format(' d=%.0fm', td / 100) or ''))
print('tags antes=' .. table.concat(toks, '|'))
local ok, why = M.drawWeaponAndAim(p, target)
_G.MCC_DRAW_TEST.ret, _G.MCC_DRAW_TEST.why = ok, why
print('drawWeaponAndAim ret=' .. tostring(ok) .. ' why=' .. tostring(why))
print('tags depois=' .. table.concat(tagsOf(p), '|'))
ExecuteInGameThreadWithDelay(1500, function()
    if not alive(p) then return end
    local mesh = p.Mesh
    local mont = 'semai'
    if valid(mesh) then
        local ai = mesh:GetAnimInstance()
        if valid(ai) then
            local m = ai:GetCurrentActiveMontage()
            mont = valid(m) and m:GetFName():ToString() or 'nenhuma'
        end
    end
    local S = rawget(_G, 'MCC_DRAW_TEST')
    if not S then return end
    S.post = { tags = tagsOf(p), montage = mont,
        animMode = valid(mesh) and mesh:GetAnimationMode() or -1, t = os.clock() }
end)
