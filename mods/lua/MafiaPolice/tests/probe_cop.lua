local S = _G.MafiaPolice.State
local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local p=UEHelpers.GetGameplayStatics():GetPlayerPawn(w,0)
for _, cop in ipairs(S.cops) do
  local ch = cop.char
  if ch and valid(ch) then
    local c = ch.Controller
    local ac = valid(c) and c:GetComponentByClass(StaticFindObject("/Script/H13AIPerceptionAndAwareness.H13AIAwarenessComponent")) or nil
    local aw = valid(ac) and ac:GetCharacterAwareness(p)
    local hi = valid(ac) and ac:GetHighestAwarenessScore()
    local v = ch:GetVelocity()
    print(cop.phase, path(ch):match('[^.]+$'), 'aware', aw, 'hi', hi, 'vel', math.floor(math.sqrt(v.X^2+v.Y^2)), 'move', valid(c) and c:GetMoveStatus(), 'LOS', valid(c) and c:LineOfSightTo(p,{X=0,Y=0,Z=0},false))
  end
end
