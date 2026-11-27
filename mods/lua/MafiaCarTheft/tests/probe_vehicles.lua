-- Probe somente leitura: carros perto do jogador e o que os distingue (usável x bloqueado).
-- python E:\MafiaTOC-Modding\scripts\bridge.py -c d -f E:\MafiaTOC-Modding\mods\lua\MafiaCarTheft\tests\probe_vehicles.lua
-- Tudo checa IsValid antes de chamar métodos: chamar método em objeto inválido derruba o jogo.
local function ok(o) return o ~= nil and o:IsValid() end
local function g(f) local s, r = pcall(f); if s then return r end; return "ERR" end
local w = UEHelpers.GetWorld()
if not ok(w) then print("sem mundo"); return end
print("mundo: " .. w:GetFullName())
local p = UEHelpers.GetPlayer()
if not ok(p) then print("sem jogador"); return end
local pp = p:K2_GetActorLocation()
local list = {}
for _, v in ipairs(FindAllOf("H13Vehicle") or {}) do
    if ok(v) then
        local l = v:K2_GetActorLocation()
        local d = math.sqrt((l.X - pp.X) ^ 2 + (l.Y - pp.Y) ^ 2 + (l.Z - pp.Z) ^ 2)
        list[#list + 1] = { v = v, d = d }
    end
end
table.sort(list, function(a, b) return a.d < b.d end)
print("veículos: " .. #list)
for i = 1, math.min(6, #list) do
    local v = list[i].v
    local line = string.format("%.0fcm %s [%s]", list[i].d, v:GetFName():ToString(), v:GetClass():GetFName():ToString())
    line = line .. " entBlocked=" .. tostring(g(function() return v:IsPlayerEnteringBlocked() end))
    line = line .. " entAllowed=" .. tostring(g(function() return v:IsPlayerEnteringAllowed() end))
    line = line .. " override=" .. tostring(g(function() return v.EnterDisableOverride end))
    line = line .. " interactAvail=" .. tostring(g(function() return v.InteractAvailable end))
    local ie = g(function() return v.Interactable_Enter end)
    if type(ie) == "userdata" and ok(ie) then
        line = line .. " enterState=" .. tostring(ie.InteractableState) .. " ui=" .. tostring(g(function() return ie.InteractionUIState.ComponentUIState end))
    end
    local seats = g(function() return v:GetVehicleSeatsComponent() end)
    if type(seats) == "userdata" and ok(seats) then
        local n = g(function() return seats:GetSeatsCount() end)
        line = line .. " seats=" .. tostring(n)
        for s = 0, (tonumber(n) or 1) - 1 do
            local seat = g(function() return seats:GetSeat(s) end)
            if type(seat) == "userdata" and ok(seat) then
                local ch = seat.SeatedCharacter
                line = line .. string.format(" [%d id=%s drv=%s occ=%s]", s, tostring(seat.SeatID), tostring(g(function() return seat.bDriverSeat end)),
                    (ch and ch:IsValid()) and ch:GetFName():ToString() or "-")
            end
        end
    end
    print(line)
end
