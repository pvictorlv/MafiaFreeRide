-- Leva o jogador (com a trava player.lock) para o chão de navmesh a ~3 m de um civil WISO vivo,
-- para o teste de tiro ter linha de visão/alvo perto. Salva origem/rotação em _G.MCC_GOTO.
-- NÃO restaura sozinho: rode goto_wiso_read.lua no fim.
local p = UEHelpers.GetPlayer()
local pc = p and p.Controller
local S = rawget(_G, 'MCC')
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
if not (valid(p) and valid(pc) and valid(w) and valid(gs)) then print('sem player/controller') return end
if not (S and S.active) then print('mod inativo; abortando') return end
local par = nil
pcall(function() par = p:GetAttachParentActor() end)
if valid(par) then print('jogador preso a ' .. path(par) .. '; abortando') return end
local navCls = LoadAsset('/Script/NavigationSystem.NavigationSystemV1')
local nav = navCls and navCls:GetCDO()
local wiCls = LoadAsset('/Script/H13WorldInteractions.H13WorldInteractionBlueprintFunctionLibrary')
local lib = wiCls and wiCls:GetCDO()
if not (valid(nav) and valid(lib)) then print('sem nav/WI lib') return end
local pl = p:K2_GetActorLocation()
local civCls = StaticFindObject('/Script/Nero.NeroCivilianCharacter')
local arr = {}
gs:GetAllActorsOfClass(w, civCls, arr)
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
local best, bd, bproj, bcl = nil, nil, nil, nil
for _, e in ipairs(arr) do
    local c = unwrap(e)
    if valid(c) and ambient(c) and (not S.dead or not S.dead[(path(c):gsub('^%S+ ', ''))]) then
        local l = c:K2_GetActorLocation()
        local d = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2 + (l.Z - pl.Z) ^ 2)
        if d > 800 and d < 8000 then
            local wi = nil
            pcall(function() wi = lib:GetWorldInteractionFromParticipant(c) end)
            if valid(wi) then
                local proj = {}
                local ok, r = pcall(function()
                    return nav:K2_ProjectPointToNavigation(w, { X = l.X, Y = l.Y, Z = l.Z }, proj, nil, nil,
                        { X = 500, Y = 500, Z = 1000 })
                end)
                if ok and r == true and type(proj) == 'table' and proj.X then
                    local dh = math.sqrt((proj.X - l.X) ^ 2 + (proj.Y - l.Y) ^ 2)
                    if dh < 200 and math.abs(proj.Z - l.Z) < 300 and (not bd or d < bd) then
                        best, bd, bproj, bcl = c, d, proj, l
                    end
                end
            end
        end
    end
end
if not best then print('nenhum civil WISO com projeção de navmesh') return end
local half = 90
pcall(function() half = p.CapsuleComponent:GetScaledCapsuleHalfHeight() end)
local dx, dy = pl.X - bcl.X, pl.Y - bcl.Y
local len = math.sqrt(dx * dx + dy * dy)
if len < 1 then dx, dy, len = 1, 0, 1 end
local raw = { X = bproj.X + (dx / len) * 300, Y = bproj.Y + (dy / len) * 300, Z = bproj.Z }
local destProj = {}
local okd, rd = pcall(function()
    return nav:K2_ProjectPointToNavigation(w, raw, destProj, nil, nil, { X = 300, Y = 300, Z = 500 })
end)
local dest
if okd and rd == true and type(destProj) == 'table' and destProj.X then
    dest = { X = destProj.X, Y = destProj.Y, Z = destProj.Z + half }
else
    dest = { X = raw.X, Y = raw.Y, Z = raw.Z + half }
end
local origin = p:K2_GetActorLocation()
local rot = pc:GetControlRotation()
_G.MCC_GOTO = { origin = origin, rot = rot, target = path(best), dest = dest }
local moved = p:K2_TeleportTo(dest, rot)
print(string.format('alvo=%s civ %.0f %.0f %.0f | dest %.0f %.0f %.0f | teleporte=%s',
    path(best):gsub('^%S+ ', ''), bcl.X, bcl.Y, bcl.Z, dest.X, dest.Y, dest.Z, tostring(moved)))
print('rode shot_wiso_aggregate.lua e no fim goto_wiso_read.lua')
