-- Teste somente-leitura das luzes da cidade do MafiaWorld (2026-11-27).
-- Rodar pela ponte no estado Lua do MafiaFreeRide, com o módulo carregado:
--   python scripts/bridge.py -c u -t 60 -f tests/world_lights_test.lua
-- Não cria, move nem destrói nada; só lê o estado e as funções puras.

local mw = rawget(_G, "MafiaWorld")
if type(mw) ~= "table" or type(mw.Internals) ~= "table"
    or type(mw.Internals.cityLightsWanted) ~= "function" then
    print("FALHOU: MafiaWorld novo não está carregado (dofile do main.lua primeiro)")
    return false
end

local W = mw.Internals.cityLightsWanted
local cfg = mw.Config
local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then
        pass = pass + 1
        print(string.format("PASS %s%s", name, detail and (" (" .. tostring(detail) .. ")") or ""))
    else
        fail = fail + 1
        print(string.format("FAIL %s%s", name, detail and (" (" .. tostring(detail) .. ")") or ""))
    end
end

local saved = cfg.CITY_LIGHTS_ENABLED
cfg.CITY_LIGHTS_ENABLED = true
check("23h liga", W(23, "clear") == true)
check("19h liga", W(19, "clear") == true)
check("5h liga", W(5, "clear") == true)
check("12h desliga", W(12, "clear") == false)
check("7h desliga", W(7, "clear") == false)
check("12h chuva liga", W(12, "rain") == true)
check("12h tempestade liga", W(12, "storm") == true)
check("12h neblina liga", W(12, "fog") == true)
check("sem hora desliga", W(nil, "clear") == false)
cfg.CITY_LIGHTS_ENABLED = false
check("desligado desliga", W(23, "clear") == false)
cfg.CITY_LIGHTS_ENABLED = saved

local info = mw.CityLightsInfo and mw.CityLightsInfo() or nil
check("CityLightsInfo", type(info) == "table" and type(info.lights) == "number",
    info and ("lights=" .. tostring(info.lights) .. " locations=" .. tostring(info.locations)) or "nil")

print(string.format("RESULTADO %d PASS, %d FAIL", pass, fail))
return fail == 0
