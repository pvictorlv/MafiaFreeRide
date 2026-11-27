-- Teste do saque num corpo real de WISO, com teleporte para o ponto de NAVMESH sob o civil
-- (K2_ProjectPointToNavigation): o jogador fica em chão válido ao lado do corpo e chama
-- MCC_API.lootLookedAtBody imediatamente, antes de o ragdoll cair. REQUER a trava player.lock.
-- NÃO restaura sozinho: rode loot_teleport_read.lua em ~1,5 s.
local p = UEHelpers.GetPlayer()
local pc = p and p.Controller
local M = rawget(_G, 'MCC_API')
local S = rawget(_G, 'MCC')
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
if not (valid(p) and valid(pc) and type(M) == 'table' and valid(w) and valid(gs)) then print('sem player/controller/MCC_API') return end
if not (S and S.active) then print('mod inativo; abortando') return end
local navCls = LoadAsset('/Script/NavigationSystem.NavigationSystemV1')
local nav = navCls and navCls:GetCDO()
if not valid(nav) then print('sem NavigationSystem') return end
local par = nil
pcall(function() par = p:GetAttachParentActor() end)
if valid(par) then print('jogador preso a ' .. path(par) .. '; abortando') return end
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
local target, td, tproj, tcl = nil, nil, nil, nil
for _, e in ipairs(arr) do
    local c = unwrap(e)
    if valid(c) and ambient(c) and (not S.dead or not S.dead[(path(c):gsub('^%S+ ', ''))]) then
        local l = c:K2_GetActorLocation()
        local d = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2 + (l.Z - pl.Z) ^ 2)
        if d > 800 and d < 6000 and inWI(c) then
            local proj = {}
            local ok, r = pcall(function()
                return nav:K2_ProjectPointToNavigation(w, { X = l.X, Y = l.Y, Z = l.Z }, proj, nil, nil,
                    { X = 400, Y = 400, Z = 1000 })
            end)
            if ok and r == true and type(proj) == 'table' and proj.X then
                local dh = math.sqrt((proj.X - l.X) ^ 2 + (proj.Y - l.Y) ^ 2)
                if dh < 200 and math.abs(proj.Z - l.Z) < 300 and (not td or d < td) then
                    target, td, tproj, tcl = c, d, proj, l
                end
            end
        end
    end
end
if not target then print('nenhum civil WISO com projeção de navmesh a 8-60 m') return end
local cp = path(target)
local key = cp:gsub('^%S+ ', '')
local half = 90
pcall(function() half = p.CapsuleComponent:GetScaledCapsuleHalfHeight() end)
local origin = p:K2_GetActorLocation()
local rot = pc:GetControlRotation()
local dx, dy = origin.X - tcl.X, origin.Y - tcl.Y
local len = math.sqrt(dx * dx + dy * dy)
if len < 1 then dx, dy, len = 1, 0, 1 end
local dest = { X = tproj.X + (dx / len) * 80, Y = tproj.Y + (dy / len) * 80, Z = tproj.Z + half }
_G.MCC_LOOT_TP = { origin = origin, rot = rot, target = cp, key = key, dest = dest, half = half, proj = tproj }
local ecoCls = LoadAsset('/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C')
local eco = ecoCls and ecoCls:GetCDO()
local function dinari()
    if not valid(eco) then return -1 end
    local o = {}
    local ok = pcall(function() eco:GetDinari(p, o) end)
    return ok and tonumber(o.Dinari) or -1
end
_G.MCC_LOOT_TP.dinariBefore = dinari()
print(string.format('alvo d=%.0fm %s', td / 100, key))
print(string.format('civ %.0f %.0f %.0f | proj %.0f %.0f %.0f | dest %.0f %.0f %.0f', tcl.X, tcl.Y, tcl.Z,
    tproj.X, tproj.Y, tproj.Z, dest.X, dest.Y, dest.Z))
M.killCivilian(target, pl, false, nil, 'teste saque')
print('kill chamado; ragdoll=' .. tostring(valid(target) and target:IsRagdollActivated()))
local moved = p:K2_TeleportTo(dest, rot)
print('teleporte=' .. tostring(moved))
-- mira no corpo (dentro do cone do saque)
local kmlCls = LoadAsset('/Script/Engine.KismetMathLibrary')
local kml = kmlCls and kmlCls:GetCDO()
if valid(kml) then
    local cam = nil
    pcall(function() cam = pc.PlayerCameraManager:GetCameraLocation() end)
    if cam then
        local look = kml:FindLookAtRotation(cam, { X = tcl.X, Y = tcl.Y, Z = tcl.Z + 40 })
        pcall(function() pc:SetControlRotation(look) end)
    end
end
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
