-- Lê o estado do civil do último teste de morte (tests/kill_wiso_test.lua) ~2 s depois.
-- Somente leitura. Usa o caminho guardado em _G.MCC_LAST_TEST.
local T = rawget(_G, 'MCC_LAST_TEST')
if not T or not T.target then print('sem MCC_LAST_TEST (rode kill_wiso_test primeiro)') return end
local p = UEHelpers.GetPlayer()
if not valid(p) then print('sem player') return end
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
local arr = {}
gs:GetAllActorsOfClass(w, civCls, arr)
local key = T.key or (T.target:gsub('^%S+ ', ''))
local found = nil
for _, e in ipairs(arr) do
    local c = e
    if type(e) == 'userdata' and e.get then local ok, v = pcall(function() return e:get() end); c = ok and v or nil end
    if valid(c) and path(c) == T.target then found = c end
end
if not found then
    local d = _G.MCC and _G.MCC.dead and _G.MCC.dead[key]
    print('alvo nao existe mais; dead=' .. tostring(d ~= nil))
    return
end
local c = found
local par = nil
pcall(function() par = c:GetAttachParentActor() end)
local d = _G.MCC and _G.MCC.dead and _G.MCC.dead[key]
local mesh = c.Mesh
local mont = 'semai'
if valid(mesh) then
    local ai = mesh:GetAnimInstance()
    if valid(ai) then
        local m = ai:GetCurrentActiveMontage()
        mont = valid(m) and m:GetFName():ToString() or 'nenhuma'
    end
end
print('alvo=' .. T.target)
print(string.format('dead=%s inVehicle=%s ragdoll=%s attach=%s animMode=%s montage=%s',
    tostring(d ~= nil), tostring(d and d.inVehicle), tostring(c:IsRagdollActivated()),
    valid(par) and path(par) or 'nil', tostring(mesh and mesh:GetAnimationMode()), mont))
local wiCls = LoadAsset('/Script/H13WorldInteractions.H13WorldInteractionBlueprintFunctionLibrary')
local lib = wiCls and wiCls:GetCDO()
if valid(lib) then
    local wi = nil
    pcall(function() wi = lib:GetWorldInteractionFromParticipant(c) end)
    print('wi=' .. (valid(wi) and (path(wi) .. ' state=' .. tostring(wi.WorldInteractionAnimationState)) or 'nil'))
end
