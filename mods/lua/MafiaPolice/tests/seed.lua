local r=_G.POL_road; local S=_G.MafiaPolice.State
if not (r and valid(r.sp)) then print('sem rua') return end
S.crumbs = {}
local d = math.max(0, r.d - 22000)
while d <= r.d do
  local q = r.sp:GetLocationAtDistanceAlongSpline(d, 1)
  S.crumbs[#S.crumbs+1] = { X=q.X, Y=q.Y, Z=q.Z+90, t=0 }
  d = d + 800
end
print('crumbs', #S.crumbs)
