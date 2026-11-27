local S=_G.MafiaPolice.State; local ch=S.cops[1].char; local c=ch.Controller
local ac=c:GetComponentByClass(StaticFindObject('/Script/H13AIPerceptionAndAwareness.H13AIAwarenessComponent'))
local btl = StaticFindObject("/Script/GameplayTags.Default__BlueprintGameplayTagLibrary")
print('blocked', btl:GetDebugStringFromGameplayTagContainer(ac.AwarenessBlockedTags):ToString())
local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local p=UEHelpers.GetGameplayStatics():GetPlayerPawn(w,0)
local asc = p.AbilitySystemComponent
if not valid(asc) then pcall(function() asc = p:GetComponentByClass(StaticFindObject('/Script/GameplayAbilities.AbilitySystemComponent')) end) end
print('asc', path(asc))
local ok, owned = pcall(function() local t = {}; asc:GetOwnedGameplayTags(t); return t end)
local ok2, s = pcall(function() local r = asc:GetOwnedGameplayTags({}); return btl:GetDebugStringFromGameplayTagContainer(r):ToString() end)
print('player tags', ok2, s)
local ok3, s3 = pcall(function() local r = ch.AbilitySystemComponent:GetOwnedGameplayTags({}); return btl:GetDebugStringFromGameplayTagContainer(r):ToString() end)
print('cop tags', ok3, s3)
