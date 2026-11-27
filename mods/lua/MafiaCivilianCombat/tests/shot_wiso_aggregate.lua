-- Teste: tiro simulado num civil em WorldInteraction e leitura de HitActors pelo dispatch do mod.
-- REQUER a trava bridge/player.lock (muda a câmera do jogador). Não monta FHitResult nem structs
-- complexas: usa MCC_API.drawWeaponAndAim (FRotator do Kismet, abilities nativas) e o hook
-- AggregateHits já registrado pelo mod.
-- Uso em 2 comandos: rode este; ~3 s depois rode tests/shot_wiso_read.lua para ler/restaurar.
local p = UEHelpers.GetPlayer()
local pc = p and p.Controller
local w = UEHelpers.GetWorld()
local gs = UEHelpers.GetGameplayStatics()
local D = rawget(_G, 'MCC_DISPATCH')
local M = rawget(_G, 'MCC_API')
if not (valid(p) and valid(pc) and valid(w) and valid(gs) and D and M) then print('sem player/controller/dispatch/API') return end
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
local pl = p:K2_GetActorLocation()
local target, td = nil, nil
for _, e in ipairs(arr) do
    local c = unwrap(e)
    if valid(c) and ambient(c) and (_G.MCC == nil or _G.MCC.dead == nil or not _G.MCC.dead[(path(c):gsub('^%S+ ', ''))]) then
        local wi = nil
        if lib then pcall(function() wi = lib:GetWorldInteractionFromParticipant(c) end) end
        if valid(wi) then
            local l = c:K2_GetActorLocation()
            local d = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2 + (l.Z - pl.Z) ^ 2)
            local los = false
            pcall(function() los = pc:LineOfSightTo(c, { X = 0, Y = 0, Z = 0 }, false) end)
            if d > 250 and d < 6000 and los and (not td or d < td) then target, td = c, d end
        end
    end
end
if not target then print('nenhum civil ambiental em WISO entre 15 e 60 m') return end
local tp = path(target)
local tl = target:K2_GetActorLocation()
_G.MCC_SHOT = { phase = 'aiming', target = tp, hits = {}, fired = false,
    rot = pc:GetControlRotation(), oldDispatch = D.aggregate, untilT = os.clock() + 20 }
local drew, drawWhy = M.drawWeaponAndAim(p, target)
_G.MCC_SHOT.draw = { ok = drew, why = drawWhy }

local old = D.aggregate
D.aggregate = function(ctx)
    local ab = ctx:get()
    if valid(ab) and ab.bFiredByPlayer then
        _G.MCC_SHOT.fired = true
        _G.MCC_SHOT.phase = 'firing'
        ab.HitActors:ForEach(function(_, e)
            local a = e:get()
            if valid(a) then _G.MCC_SHOT.hits[#_G.MCC_SHOT.hits + 1] = path(a) end
        end)
    end
    return old(ctx)
end
local ga = LoadAsset('/Game/Nero/Abilities/Weapons/GA_FireWeapon.GA_FireWeapon_C')
local asc = p.AbilitySystemComponent
if not (valid(ga) and valid(asc)) then
    D.aggregate = old
    pc:SetControlRotation(_G.MCC_SHOT.rot)
    _G.MCC_SHOT = nil
    print('sem GA_FireWeapon/ASC')
    return
end
local pok, r1 = pcall(function() return asc:TryActivateAbilityByClass(ga, true) end)
_G.MCC_SHOT.fire1 = pok and r1
if _G.MCC_SHOT.fire1 ~= true then
    -- a arma pode estar saindo do coldre: tenta de novo depois da animação de unholster
    ExecuteInGameThreadWithDelay(1600, function()
        local S = rawget(_G, 'MCC_SHOT')
        local pl = UEHelpers.GetPlayer()
        if not S or not alive(pl) then return end
        local ga2 = LoadAsset('/Game/Nero/Abilities/Weapons/GA_FireWeapon.GA_FireWeapon_C')
        local asc2 = pl.AbilitySystemComponent
        if valid(ga2) and valid(asc2) then
            local ok2, r2 = pcall(function() return asc2:TryActivateAbilityByClass(ga2, true) end)
            S.fire2 = ok2 and r2
        end
    end)
end
print(string.format('alvo d=%.0fm %s | draw=%s/%s fire1=%s | rode shot_wiso_read em ~3 s',
    td / 100, tp, tostring(drew), tostring(drawWhy), tostring(_G.MCC_SHOT.fire1)))
