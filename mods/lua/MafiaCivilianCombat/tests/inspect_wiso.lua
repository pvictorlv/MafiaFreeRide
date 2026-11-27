-- Somente leitura: civis em WorldInteraction perto do jogador e estado de colisão/interação.
-- Seguro para rodar pela ponte (canal u): uma chamada GetAllActorsOfClass de NeroCivilianCharacter,
-- sem FindAllOf, sem blackboard, sem trace/FHitResult montado à mão, sem carregar assets em massa.
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
local p = UEHelpers.GetPlayer()
if not (valid(w) and valid(gs) and valid(p)) then print('sem mundo/player') return end
local pl = p:K2_GetActorLocation()
local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
if not valid(civCls) then print('sem classe civil') return end
local arr = {}
gs:GetAllActorsOfClass(w, civCls, arr)

local wiCls = LoadAsset('/Script/H13WorldInteractions.H13WorldInteractionBlueprintFunctionLibrary')
local lib = wiCls and wiCls:GetCDO()
print('civis=' .. #arr .. ' wiLib=' .. tostring(valid(lib)))

local TAG = 'WorldInteraction.Character.InWorldInteraction'
local function hasTag(a, tag)
    local t = {}
    local ok, res = pcall(function()
        a:GetOwnedGameplayTags(t)
        for _, x in ipairs(t.GameplayTags or {}) do
            if x:get().TagName:ToString() == tag then return true end
        end
        return false
    end)
    return ok and res == true
end
local function defName(c)
    local d = nil
    pcall(function() d = c.NPCSpawnDefinition end)
    return valid(d) and d:GetFName():ToString() or 'semdef'
end
local function unwrap(e)
    if type(e) == 'userdata' and e.get then
        local ok, v = pcall(function() return e:get() end)
        return ok and v or nil
    end
    return e
end
local function tail(s) return (s or ''):gsub('^%S+ ', '') end

local found = 0
for _, e in ipairs(arr) do
    local c = unwrap(e)
    if valid(c) then
        local l = c:K2_GetActorLocation()
        local d = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2 + (l.Z - pl.Z) ^ 2)
        if d < 9000 and (hasTag(c, TAG) or (lib and valid(lib:GetWorldInteractionFromParticipant(c)))) then
            found = found + 1
            local cp = path(c)
            local par = nil
            pcall(function() par = c:GetAttachParentActor() end)
            local wi = nil
            if lib then pcall(function() wi = lib:GetWorldInteractionFromParticipant(c) end) end
            local cap, mesh = c.CapsuleComponent, c.Mesh
            local sm = _G.MCC and _G.MCC.dead and _G.MCC.dead[(cp:gsub('^%S+ ', ''))]
            print(string.format('WISO %d d=%.0fm %s', found, d / 100, tail(cp)))
            print(string.format('  def=%s attach=%s dead=%s', defName(c), valid(par) and tail(path(par)) or 'nil', tostring(sm ~= nil)))
            if valid(cap) then
                print(string.format('  cap col=%s resp14=%s', tostring(cap:GetCollisionEnabled()), tostring(cap:GetCollisionResponseToChannel(14))))
            end
            if valid(mesh) then
                print(string.format('  mesh col=%s resp14=%s animMode=%s ragdoll=%s',
                    tostring(mesh:GetCollisionEnabled()), tostring(mesh:GetCollisionResponseToChannel(14)),
                    tostring(mesh:GetAnimationMode()), tostring(c:IsRagdollActivated())))
            end
            print('  wi=' .. (valid(wi) and (tail(path(wi)) .. ' state=' .. tostring(wi.WorldInteractionAnimationState)) or 'nil'))
            if found >= 8 then break end
        end
    end
end
print('wisos perto=' .. found)
