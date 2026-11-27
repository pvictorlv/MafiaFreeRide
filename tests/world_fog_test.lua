-- Teste dos piores casos da neblina do MafiaWorld.
-- Uso: python scripts/bridge.py -c v -f tests/world_fog_test.lua
-- Depois de ~6 s, leia os resultados:
--   python scripts/bridge.py -c v "for i,r in ipairs(_G.MW_FOG_RT.results) do ... end"
-- Aplica transições curtas (0.2 s) e lê ParametersCurrent (a tela), não só o slot.
-- Congela os pesos do clima durante o teste (WEATHER_FADE_S enorme) e desliga
-- chuva/carros/chão/trovão temporariamente para não interferirem.
local I = _G.MafiaWorld.Internals
local S = _G.MafiaWorld.State
local C = _G.MafiaWorld.Config
I.refreshWorldCache()
local a = I.todActor()
if not valid(a) then print("fogtest: sem TOD") return end
local gs, w = UEHelpers.GetGameplayStatics(), UEHelpers.GetWorld()
local t = gs:GetTimeSeconds(w)
local save = {
    hour = S.hour, weather = S.weather, weatherUntil = S.weatherUntil,
    nextSegmentAt = S.nextSegmentAt, nextStrikeAt = S.nextStrikeAt,
    fade = C.WEATHER_FADE_S, rainMin = C.RAIN_MIN, groundWet = C.GROUND_WET_ENABLED,
    w = { cloud = S.w.cloud, rain = S.w.rain, storm = S.w.storm, fog = S.w.fog },
}
_G.MW_FOG_RT = { save = save, results = {} }
C.WEATHER_FADE_S = 1e9
C.RAIN_MIN = 2
C.GROUND_WET_ENABLED = false
S.nextSegmentAt = t + 600
S.nextStrikeAt = t + 600
local cases = {
    { name = "fog puro dia", h = 7.0, w = { cloud = 0, rain = 0, storm = 0, fog = 1 } },
    { name = "fog+rain dia", h = 13.0, w = { cloud = 1, rain = 1, storm = 0, fog = 1 } },
    { name = "fog+storm dia", h = 13.0, w = { cloud = 1, rain = 1, storm = 1, fog = 1 } },
    { name = "fog noite", h = 1.0, w = { cloud = 0, rain = 0, storm = 0, fog = 1 } },
    { name = "fog+storm noite", h = 1.0, w = { cloud = 1, rain = 1, storm = 1, fog = 1 } },
}
local gen = {}
_G.MW_FOG_RTGEN = gen
local function finish()
    if _G.MW_FOG_RTGEN ~= gen then return end
    _G.MW_FOG_RTGEN = nil
    C.WEATHER_FADE_S = save.fade
    C.RAIN_MIN = save.rainMin
    C.GROUND_WET_ENABLED = save.groundWet
    S.w = { cloud = save.w.cloud, rain = save.w.rain, storm = save.w.storm, fog = save.w.fog }
    S.hour = save.hour
    S.nextStrikeAt = save.nextStrikeAt
    _G.MafiaWorld.SetWeather("clear")
    S.nextSegmentAt = 0
    print("fogtest: fim, estado restaurado")
end
local function step(i)
    if _G.MW_FOG_RTGEN ~= gen then return end
    local c = cases[i]
    if not c then finish(); return end
    S.w = { cloud = c.w.cloud, rain = c.w.rain, storm = c.w.storm, fog = c.w.fog }
    S.hour = c.h
    S.weather = (c.w.storm > 0) and "storm" or ((c.w.rain > 0) and "rain" or "fog")
    S.weatherUntil = t + 600
    local ok = I.applySegment(a, c.h, 0.2)
    local r = { name = c.name, h = c.h, ok = ok }
    _G.MW_FOG_RT.results[#_G.MW_FOG_RT.results + 1] = r
    ExecuteInGameThreadWithDelay(900, function()
        if _G.MW_FOG_RTGEN ~= gen then return end
        local p = a.ParametersCurrent
        r.screenH = p.Atmosphere.HeightFogDensity
        r.screenS = p.Atmosphere.SecondFogDensity
        r.screenExt = p.Atmosphere.VolumetricExtinctionScale
        r.screenOff = p.Atmosphere.SecondFogOffset
        r.screenAerial = p.Atmosphere.AerialPerspective
        step(i + 1)
    end)
end
step(1)
print("fogtest: agendado (5 casos, ~5 s)")
