local S=_G.MafiaPolice.State; local ch=S.cops[1].char; local c=ch.Controller
local ac=c:GetComponentByClass(StaticFindObject('/Script/H13AIPerceptionAndAwareness.H13AIAwarenessComponent'))
local cont = ac.AwarenessBlockedTags
local arr = cont.GameplayTags
print('n', #arr)
local asc = ch.AbilitySystemComponent; print('cop asc', path(asc))
for i = 1, #arr do local t = arr[i]; local ok, r = pcall(function() return asc:HasMatchingGameplayTag(t) end); print(t.TagName:ToString(), ok, r) end
-- arma
for _, n in ipairs({'NeroInventoryComponent','InventoryComponent','WeaponComponent','ShootingComponent'}) do local ok, x = pcall(function() return ch[n] end); if ok and valid(x) then print(n, path(x)) end end
