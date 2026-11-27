local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local gs=UEHelpers.GetGameplayStatics(); local p=gs:GetPlayerPawn(w,0)
local pl=p:K2_GetActorLocation()
-- civil mais próximo do jogador
local out={}; gs:GetAllActorsOfClass(w, StaticFindObject('/Script/Nero.NeroCivilianCharacter'), out)
local best, bd
for _,a in ipairs(out) do local c=a:get(); local l=c:K2_GetActorLocation(); local d=math.sqrt((l.X-pl.X)^2+(l.Y-pl.Y)^2); if not bd or d<bd then best,bd=c,d end end
print('civis', #out, 'mais perto', bd and math.floor(bd/100) or -1)
_G.MFR.emit('shots_fired', { location = {X=pl.X,Y=pl.Y,Z=pl.Z} })
_G.MFR.emit('civilian_threatened', { victim = best, location = {X=pl.X,Y=pl.Y,Z=pl.Z} })
if best then local l=best:K2_GetActorLocation(); _G.MFR.emit('civilian_killed', { victim = nil, cause='test', location = {X=l.X,Y=l.Y,Z=l.Z} }) end
for _,l in ipairs(_G.POLICE_logbuf) do print(l) end _G.POLICE_logbuf={}
print('nivel', _G.MafiaPolice.State.level, 'calor', _G.MafiaPolice.State.heat)
