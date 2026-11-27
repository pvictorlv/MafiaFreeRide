local S=_G.MafiaPolice.State; local ch=S.cops[1] and S.cops[1].char; if not valid(ch) then print('sem cop') return end
local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local p=UEHelpers.GetGameplayStatics():GetPlayerPawn(w,0)
local st = StaticFindObject("/Script/NeroAI.Default__NeroAIGameplayTagSettings")
print('settings', path(st))
local tag = st.AIStimulusForceHostileTag
print('tag', tag and tag.TagName and tag.TagName:ToString())
local c=ch.Controller; local ac=c:GetComponentByClass(StaticFindObject('/Script/H13AIPerceptionAndAwareness.H13AIAwarenessComponent'))
local sight = StaticFindObject("/Script/AIModule.AISense_Sight")
print('sight', path(sight))
local ok, err = pcall(function() ac:ManuallyAddStimulus(p, sight, tag, false) end)
print('stim', ok, err)
print('aware', ac:GetCharacterAwareness(p), ac:GetHighestAwarenessScore())
