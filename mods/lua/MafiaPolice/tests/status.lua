local api = _G.MafiaPolice; if not api then print('sem api') return end
api.Tick()
local S = api.State
local function st(c)
  local ch = c.char; local s = c.phase
  if ch and valid(ch) then local l = ch:K2_GetActorLocation(); local pl = S.prevPlayer
    if pl then s = s .. string.format(' %.0fm', math.sqrt((l.X-pl.X)^2+(l.Y-pl.Y)^2)/100) end end
  return s .. (c.seesPlayer and ' VE' or '')
end
local cs = {}; for _, c in ipairs(S.cops) do cs[#cs+1] = st(c) end
local vs = {}; for _, v in ipairs(S.cars) do
  local s = v.phase
  if v.vehicle and valid(v.vehicle) then s = s .. string.format(' %.0fkmh follow=%s', v.vehicle:GetSpeedometerVelocity()*0.036, tostring(v.vehicle:IsFollowingSpline())) end
  vs[#vs+1] = s end
print(string.format('lvl=%d heat=%.0f seen=%s unseen=%.1f active=%s | cops: %s | cars: %s', S.level, S.heat, tostring(S.seen), S.unseenFor, tostring(S.active), table.concat(cs, ', '), table.concat(vs, ', ')))
for _, l in ipairs(_G.POLICE_logbuf or {}) do print('  ' .. l) end
_G.POLICE_logbuf = {}
