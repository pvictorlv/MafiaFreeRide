-- Regressão: nublado não pode virar céu de tempestade nem somar névoa de câmera.
-- Uso: python scripts/bridge.py -c z -f tests/world_cloudy_test.lua
-- Depois de ~6 s, leia os resultados:
--   python scripts/bridge.py -c z "for i,r in ipairs(_G.MW_CLOUDY_RT.results) do print(r.name, r.pass, r.screenH, r.screenFOp, r.stormImage) end"
-- Aplica transições curtas (0.2 s) e lê ParametersCurrent (o que está renderizado), não o slot.
-- Congela o clima durante o teste e restaura hora/pesos no fim.
local I = _G.MafiaWorld.Internals
local S = _G.MafiaWorld.State
local C = _G.MafiaWorld.Config
I.refreshWorldCache()
local a = I.todActor()
if not valid(a) then print("cloudytest: sem TOD") return end
local gs, w = UEHelpers.GetGameplayStatics(), UEHelpers.GetWorld()
local t = gs:GetTimeSeconds(w)
local save = {
    hour = S.hour, weather = S.weather, weatherUntil = S.weatherUntil,
    nextSegmentAt = S.nextSegmentAt, nextStrikeAt = S.nextStrikeAt,
    fade = C.WEATHER_FADE_S, rainMin = C.RAIN_MIN, groundWet = C.GROUND_WET_ENABLED,
    w = { cloud = S.w.cloud, rain = S.w.rain, storm = S.w.storm, fog = S.w.fog },
}
_G.MW_CLOUDY_RT = { save = save, results = {} }
C.WEATHER_FADE_S = 1e9
C.RAIN_MIN = 2
C.GROUND_WET_ENABLED = false
S.nextSegmentAt = t + 600
S.nextStrikeAt = t + 600
-- expectStorm: a HDR do Storm tem que aparecer na tela? maxH/maxFOp: teto do que é jogável.
local cases = {
    { name = "nublado dia", h = 13.0, w = { cloud = 1, rain = 0, storm = 0, fog = 0 },
        expectStorm = false, maxH = 0.030, maxFOp = 0.090 },
    { name = "nublado noite", h = 1.0, w = { cloud = 1, rain = 0, storm = 0, fog = 0 },
        expectStorm = false, maxH = 0.060, maxFOp = 0.090 },
    { name = "chuva dia", h = 13.0, w = { cloud = 1, rain = 1, storm = 0, fog = 0 },
        expectStorm = true },
    { name = "tempestade dia", h = 13.0, w = { cloud = 1, rain = 1, storm = 1, fog = 0 },
        expectStorm = true },
    { name = "limpo dia", h = 13.0, w = { cloud = 0, rain = 0, storm = 0, fog = 0 },
        expectStorm = false, maxH = 0.030, maxFOp = 0.090 },
}
local gen = {}
_G.MW_CLOUDY_RTGEN = gen
local function finish()
    if _G.MW_CLOUDY_RTGEN ~= gen then return end
    _G.MW_CLOUDY_RTGEN = nil
    C.WEATHER_FADE_S = save.fade
    C.RAIN_MIN = save.rainMin
    C.GROUND_WET_ENABLED = save.groundWet
    S.w = { cloud = save.w.cloud, rain = save.w.rain, storm = save.w.storm, fog = save.w.fog }
    S.hour = save.hour
    S.weather, S.weatherUntil = save.weather, save.weatherUntil
    S.nextStrikeAt = save.nextStrikeAt
    S.nextSegmentAt = 0 -- o tick recompõe para a hora/clima reais
    print("cloudytest: fim, estado restaurado")
end
local function stormAddr()
    local sp = I.asset("Storm")
    if not sp then return nil end
    local ok, addr = pcall(function() return sp.Parameters.Atmosphere.Image:GetAddress() end)
    return ok and addr or nil
end
local function step(i)
    if _G.MW_CLOUDY_RTGEN ~= gen then return end
    local c = cases[i]
    if not c then finish(); return end
    S.w = { cloud = c.w.cloud, rain = c.w.rain, storm = c.w.storm, fog = c.w.fog }
    S.hour = c.h
    S.weather = c.name:find("tempestade") and "storm" or (c.name:find("chuva") and "rain" or "clear")
    S.weatherUntil = t + 600
    local ok = I.applySegment(a, c.h, 0.2)
    local r = { name = c.name, h = c.h, ok = ok }
    _G.MW_CLOUDY_RT.results[#_G.MW_CLOUDY_RT.results + 1] = r
    ExecuteInGameThreadWithDelay(900, function()
        if _G.MW_CLOUDY_RTGEN ~= gen then return end
        local p = a.ParametersCurrent
        r.screenH = p.Atmosphere.HeightFogDensity
        r.screenS = p.Atmosphere.SecondFogDensity
        r.screenFOp = p.Weather.ForegroundOpacity
        local sa, pa = stormAddr(), nil
        pcall(function() pa = p.Atmosphere.Image:GetAddress() end)
        r.stormImage = (sa ~= nil and pa == sa)
        r.passImage = (r.stormImage == c.expectStorm)
        r.passH = (c.maxH == nil) or (r.screenH <= c.maxH)
        r.passFOp = (c.maxFOp == nil) or (r.screenFOp <= c.maxFOp)
        r.pass = (ok == true) and r.passImage and r.passH and r.passFOp
        step(i + 1)
    end)
end
step(1)
print("cloudytest: agendado (5 casos, ~5 s)")
