-- Lê o resultado de tests/shot_wiso_aggregate.lua, restaura a câmera/controller e o dispatch do mod.
-- Rodar ~2 s depois do tiro, ainda com a trava do jogador.
local S = rawget(_G, 'MCC_SHOT')
local p = UEHelpers.GetPlayer()
local D = rawget(_G, 'MCC_DISPATCH')
if not S then print('sem MCC_SHOT (rode shot_wiso_aggregate primeiro)') return end
print('alvo=' .. tostring(S.target))
if S.draw then print('draw=' .. tostring(S.draw.ok) .. ' why=' .. tostring(S.draw.why)) end
print('fire1=' .. tostring(S.fire1) .. ' fire2=' .. tostring(S.fire2))
print('fired=' .. tostring(S.fired) .. ' hits=' .. #S.hits)
for i, h in ipairs(S.hits) do print('  hit ' .. i .. ' ' .. h) end
local hitTarget = false
for _, h in ipairs(S.hits) do
    if h == S.target then hitTarget = true end
end
print('alvo em HitActors=' .. tostring(hitTarget))
-- estado do alvo, se ainda existir
if valid(p) then
    local w = UEHelpers.GetWorld()
    local gs = UEHelpers.GetGameplayStatics()
    local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
    local arr = {}
    gs:GetAllActorsOfClass(w, civCls, arr)
    for _, e in ipairs(arr) do
        local c = e
        if type(e) == 'userdata' and e.get then local ok, v = pcall(function() return e:get() end); c = ok and v or nil end
        if valid(c) and path(c) == S.target then
            local par = nil
            pcall(function() par = c:GetAttachParentActor() end)
            print(string.format('alvo estado ragdoll=%s attach=%s dead=%s',
                tostring(c:IsRagdollActivated()), valid(par) and path(par) or 'nil',
                tostring(_G.MCC and _G.MCC.dead and _G.MCC.dead[(S.target:gsub('^%S+ ', ''))] ~= nil)))
        end
    end
    if D and S.oldDispatch then D.aggregate = S.oldDispatch end
    if valid(p.Controller) and S.rot then pcall(function() p.Controller:SetControlRotation(S.rot) end) end
end
_G.MCC_SHOT = nil
print('restaurado')
