local api = _G.MafiaPolice; if not api then print('sem api') return end
local S = api.State
local pl = S.playerLoc
local function d(l) if pl and l then return math.floor(math.sqrt((l.X-pl.X)^2+(l.Y-pl.Y)^2)/100) end return -1 end
local cs = {}
for _, c in ipairs(S.cops) do cs[#cs+1] = c.phase .. ' ' .. d(c.lastLoc) .. 'm' .. (c.seesPlayer and (' VE:' .. tostring(c.seenBy)) or '') end
local vs = {}
for _, v in ipairs(S.cars) do vs[#vs+1] = v.phase .. ' ' .. d(v.lastLoc) .. 'm' end
print(string.format('lvl=%d st=%s esc=%.1f R=%.0fm lkpDist=%s heat=%.0f | cops: %s | cars: %s', S.level, tostring(S.status), S.escapeFor or -1, (S.searchR or 0)/100, S.lkp and d(S.lkp) or '-', S.heat, table.concat(cs, ', '), table.concat(vs, ', ')))
print('  hud:', S.hud and S.hud.last and S.hud.last:gsub('\n',' / ') or '-')
