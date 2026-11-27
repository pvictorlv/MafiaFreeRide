local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local gs=UEHelpers.GetGameplayStatics(); local p=gs:GetPlayerPawn(w,0)
local pl=p:K2_GetActorLocation()
local cls=StaticFindObject("/Game/Nero/Blueprints/Developer/WorldUtilities/BP_LivingWorldSpline.BP_LivingWorldSpline_C")
if not valid(cls) then print('sem classe') return end
local out={}; gs:GetAllActorsOfClass(w, cls, out)
local best, bd, bk, bs
for _, a in ipairs(out) do local x=a:get(); local sp=x.Spline
  if valid(sp) then local key=sp:FindInputKeyClosestToWorldLocation(pl); local q=sp:GetLocationAtSplineInputKey(key,1); local d=math.sqrt((q.X-pl.X)^2+(q.Y-pl.Y)^2)
    local car=false; pcall(function() x.Probabilities:ForEach(function(k,v) local n=k:get(); n=type(n)=='string' and n or n:ToString(); if (n=='Car' or n=='Truck') and v:get()>0 then car=true end end) end)
    print(path(x):match('[^.]+$'), math.floor(d/100)..'m', 'car', car)
    if car and (not bd or d<bd) then best,bd,bk,bs=x,d,key,sp end end end
if not best then return end
local dist=bs:GetDistanceAlongSplineAtSplineInputKey(bk); local len=bs:GetSplineLength()
print('best', math.floor(bd/100), 'at', math.floor(dist/100), 'of', math.floor(len/100))
_G.POL_road={sp=bs, d=dist, len=len}
