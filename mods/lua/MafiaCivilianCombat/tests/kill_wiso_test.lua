-- Teste destrutivo (1 civil ambiental EM WorldInteraction): chama MCC_API.killCivilian e imprime
-- o estado antes/depois. Escolhe um alvo entre 8 m e 80 m do jogador para o corpo não ficar perto.
-- Rodar só com o jogo em Free Ride e o mod ativo. Não usa FindAllOf/structs montadas à mão.
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
local p = UEHelpers.GetPlayer()
local M = rawget(_G, 'MCC_API')
if not (valid(w) and valid(gs) and valid(p) and M) then print('sem mundo/player/MCC_API') return end
local pl = p:K2_GetActorLocation()
local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
local arr = {}
gs:GetAllActorsOfClass(w, civCls, arr)
local wiCls = LoadAsset('/Script/H13WorldInteractions.H13WorldInteractionBlueprintFunctionLibrary')
local lib = wiCls and wiCls:GetCDO()

local function unwrap(e)
    if type(e) == 'userdata' and e.get then
        local ok, v = pcall(function() return e:get() end)
        return ok and v or nil
    end
    return e
end
local EXCL = { 'nopanic', 'noreact', '_ch0', '_ch1', 'mission', 'story', 'cine' }
local function ambient(c)
    local d = nil
    pcall(function() d = c.NPCSpawnDefinition end)
    if not valid(d) then return false end
    local n = d:GetFName():ToString()
    if n:sub(1, 20) ~= 'DA_Spawner_Char_Civ_' then return false end
    local l = n:lower()
    for _, bad in ipairs(EXCL) do if l:find(bad, 1, true) then return false end end
    return true
end
local function inWI(c)
    if not lib then return nil end
    local wi = nil
    pcall(function() wi = lib:GetWorldInteractionFromParticipant(c) end)
    return valid(wi) and wi or nil
end

local function keyOf(c) return (path(c):gsub('^%S+ ', '')) end
local target, td = nil, nil
for _, e in ipairs(arr) do
    local c = unwrap(e)
    if valid(c) and ambient(c) and (_G.MCC == nil or _G.MCC.dead == nil or not _G.MCC.dead[keyOf(c)]) then
        local l = c:K2_GetActorLocation()
        local d = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2 + (l.Z - pl.Z) ^ 2)
        if d > 800 and d < 8000 and math.abs(l.Z - pl.Z) < 500 and inWI(c) then
            if not td or d < td then target, td = c, d end
        end
    end
end
if not target then print('nenhum civil ambiental em WISO entre 8 e 80 m') return end
local cp = path(target)
local key = keyOf(target)
_G.MCC_LAST_TEST = { target = cp, key = key }
local wi = inWI(target)
print(string.format('alvo d=%.0fm %s', td / 100, cp))
print('  wi=' .. (valid(wi) and (path(wi) .. ' state=' .. tostring(wi.WorldInteractionAnimationState)) or 'nil'))
local cap, mesh = target.CapsuleComponent, target.Mesh
if valid(cap) then print(string.format('  antes cap resp14=%s', tostring(cap:GetCollisionResponseToChannel(14)))) end
if valid(mesh) then print(string.format('  antes mesh resp14=%s ragdoll=%s', tostring(mesh:GetCollisionResponseToChannel(14)), tostring(target:IsRagdollActivated()))) end
M.killCivilian(target, pl, false, nil, 'teste')
print('  chamou killCivilian')
local d = _G.MCC and _G.MCC.dead and _G.MCC.dead[key]
print('  dead marcado=' .. tostring(d ~= nil) .. (d and d.inVehicle and ' inVehicle=true' or ''))
