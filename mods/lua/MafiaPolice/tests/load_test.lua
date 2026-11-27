-- Carrega o MafiaPolice em modo de teste (sem tecla/loop) no estado da ponte. --menu-ok
local old = rawget(_G, "MafiaPolice")
if old and old.Shutdown then old.Shutdown() end
_G.POLICE_TEST_MODE = true
_G.POLICE_logbuf = {}
dofile("E:/MafiaTOC-Modding/mods/lua/MafiaPolice/Scripts/main.lua")
local C = _G.MafiaPolice.Config
C.Debug = true
C.Response = { [1] = { foot = 1, cars = 0 }, [2] = { foot = 0, cars = 1 }, [3] = { foot = 1, cars = 1 } }
for _, l in ipairs(_G.POLICE_logbuf) do print(l) end
_G.POLICE_logbuf = {}
