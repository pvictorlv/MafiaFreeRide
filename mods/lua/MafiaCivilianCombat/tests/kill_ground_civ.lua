-- Mata um civil ambiental (de preferência NÃO-WISO) perto do jogador e no mesmo nível, para
-- testar o saque num corpo que fica no chão. Somente 1 alvo; usa MCC_API.killCivilian.
-- Rode read_last_test.lua ~2 s depois para ver ragdoll/Z (precisa do Z estável para o loot_teleport).
local p = UEHelpers.GetPlayer()
local M = rawget(_G, 'MCC_API')
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
if not (valid(p) and type(M) == 'table' and valid(w) and valid(gs)) then print('sem player/MCC_API') return end
local pl = p:K2_GetActorLocation()
local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
local arr = {}
gs:GetAllActorsOfClass(w, civCls, arr)
local wiCls = LoadAsset('/Script/H13WorldInteractions.H13WorldInteractionBlueprintFunctionLibrary')
local lib = wiCls and wiCls:GetCDO()
local function unwrap(e)
    if type(e) == 'userdata' and e.get then local ok, v = pcall(function() return e:get() end); return ok and v or nil end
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
local best, bd, bw = nil, nil, nil
local fallback, fd = nil, nil
for _, e in ipairs(arr) do
    local c = unwrap(e)
    if valid(c) and ambient(c) and (not _G.MCC or not _G.MCC.dead or not _G.MCC.dead[(path(c):gsub('^%S+ ', ''))]) then
        local l = c:K2_GetActorLocation()
        local d = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2 + (l.Z - pl.Z) ^ 2)
        if d > 1200 and d < 4000 and math.abs(l.Z - pl.Z) < 600 then
            local wi = inWI(c)
            if not wi and (not bd or d < bd) then best, bd = c, d end
            if not fd or d < fd then fallback, fd = c, d end
        end
    end
end
local target, td = best, bd
local kind = 'sem WISO'
if not target then target, td = fallback, fd; kind = 'WISO (fallback)' end
if not target then print('nenhum civil ambiental a 12-40 m no mesmo nível') return end
local key = path(target):gsub('^%S+ ', '')
_G.MCC_LAST_TEST = { target = path(target), key = key }
local def = nil
pcall(function() def = target.NPCSpawnDefinition end)
print(string.format('alvo %s d=%.0fm def=%s tipo=%s', path(target):gsub('^%S+ ', ''), td / 100,
    valid(def) and def:GetFName():ToString() or 'nil', kind))
M.killCivilian(target, pl, false, nil, 'teste saque')
local d = _G.MCC and _G.MCC.dead and _G.MCC.dead[key]
print('dead marcado=' .. tostring(d ~= nil))
