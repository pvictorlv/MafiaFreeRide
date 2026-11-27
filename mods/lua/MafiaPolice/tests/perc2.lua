local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local gs=UEHelpers.GetGameplayStatics(); local p=gs:GetPlayerPawn(w,0)
if not valid(p) then print('sem player') return end
local out={}; gs:GetAllActorsWithTag(w, FName('MafiaPolice'), out)
local sight = _G.POL_sight or StaticFindObject("/Script/AIModule.AISense_Sight"); _G.POL_sight = sight
local pl=p:K2_GetActorLocation(); local pa=p:GetAddress()
local lines={}
for _,a in ipairs(out) do local ch=a:get()
  local ok,c=pcall(function() return ch.Controller end)
  if valid(ch) and ok and valid(c) then
    local pc=c:GetAIPerceptionComponent()
    local l=ch:K2_GetActorLocation(); local d=math.floor(math.sqrt((l.X-pl.X)^2+(l.Y-pl.Y)^2)/100)
    local cur={}; pc:GetCurrentlyPerceivedActors(sight, cur); local seen=false; for _,x in ipairs(cur) do local y=x:get(); if valid(y) and y:GetAddress()==pa then seen=true end end
    local kn={}; pc:GetKnownPerceivedActors(sight, kn); local known=false; for _,x in ipairs(kn) do local y=x:get(); if valid(y) and y:GetAddress()==pa then known=true end end
    local info={}; pc:GetActorsPerception(p, info)
    local st=''
    pcall(function() local arr=info.LastSensedStimuli; for i=1,#arr do local s=arr[i]; st=st..string.format('[age=%.1f ok=%s]', s.Age, tostring(s.bSuccessfullySensed)) end end)
    lines[#lines+1]=string.format('%dm cur=%s known=%s los=%s %s', d, tostring(seen), tostring(known), tostring(c:LineOfSightTo(p,{X=0,Y=0,Z=0},false)), st)
  end
end
print(table.concat(lines,' | '))
