-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaWorld/Scripts/main.lua. Não editar.
-- MafiaWorld: tempo e clima dinâmicos no Free Ride.
--
-- Como funciona (detalhes, offsets e evidências ao vivo em notes/world-time-weather.md):
--   * O céu do jogo é o ator BP_TOD_C (ANeroTimeOfDay), pego por
--     UNeroTimeOfDaySubsystem:GetTODActor(). Ele não tem relógio: só presets
--     (UNeroTimeOfDayPreset, struct FNeroTimeOfDayParameters de 0x300 bytes) e uma transição
--     nativa TransitionTOD(alvo, anterior, "segundos") que interpola tudo (sol, céu, névoa,
--     câmera, clima) quadro a quadro e troca a textura HDR do céu do jeito do jogo.
--     As missões usam o mesmo caminho (DT_TOD_*: Preset, PresetInitial, TransitionType="60").
--   * O mod gera, a cada SEGMENT_S segundos, um conjunto de parâmetros para a hora seguinte
--     (mistura dos presets do Free Ride: Night/Sunrise/Day/Sunset + Storm/Fog para o clima,
--     com curva própria do sol) e manda o jogo transicionar até ele em ~SEGMENT_S segundos.
--     Resultado: o sol anda sem parar e o céu passa por amanhecer, dia, entardecer e noite.
--   * TransitionTOD só aceita TSoftObjectPtr. Regra do crash das 20:46: nenhum soft ptr é
--     montado em Lua; os dois usados são as chaves do mapa FreeRideTimeOfDayLookup do próprio
--     BP_TOD_C (presets TODP_Freeride_Ash e TODP_Freeride_Fog). Esses dois presets servem de
--     "slots": o mod escreve neles (Ash = alvo, Fog = origem copiada de ParametersCurrent).
--     Os originais ficam em cópias transientes no RootSet e voltam quando o mod solta o céu.
--   * Chuva: sistema Niagara do jogo NS_Rain preso ao jogador. Escondido em interiores
--     (UNeroTimeOfDaySubsystem:IsIndoor) e sob teto/toldo (5 traces verticais acima da cabeça;
--     sem oclusão no Niagara, esconder o sistema é o único jeito de a chuva não atravessar o teto).
--   * Molhado: MPC_GlobalParameterCollection.WetnessAmount (via KismetMaterialLibrary) segue o
--     peso da chuva; carros próximos usam H13Vehicle:SetVehicleWetness e secam quando a chuva passa.
--     Tempestade: céu do preset Storm com relâmpagos de fundo (BackgroundLightnings) + raios locais
--     do jogo (BP_Lightning_Local_C:LightningStrike) e trovão Wwise (MS_Thunder_Roll_*) atrasado
--     pela distância do raio (o Ak Event do BP de raio vem vazio; o mod posta o evento).
--   * Em missões (fora do Free Ride ou com job ativo) o mod não mexe em nada (opção "Em missões",
--     padrão desligado): horário e clima de missão são roteirizados.
--
-- Liga/desliga e opções: menu F12 do MafiaFreeRide (config.ini, seção "world"). Sem teclas.
-- API: _G.MafiaWorld (Status, SetHour, SetWeather, Shutdown, State, Config).

local UEHelpers = require("UEHelpers")

-- Idioma dos textos para o jogador: segue o idioma do jogo (pt* = português, outro = inglês).
-- No bundle usa _G.MFR.text, que grava o par para trocar os textos já montados quando o jogo
-- aplica o idioma dele (isso acontece depois do carregamento dos mods). Sozinho, relê o idioma
-- do motor a cada 10 s. Logs ficam em português.
local T
do
    local cached, checkedAt = nil, -math.huge
    local function engineLang()
        local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
        if not lib or not lib:IsValid() then return nil end
        local ok, v = pcall(function() return lib:GetCurrentLanguage():ToString() end)
        if not ok or type(v) ~= "string" or v == "" then return nil end
        return v:lower():match("^pt") and "pt" or "en"
    end
    --- Escolhe o texto do idioma atual do jogo.
    ---@param pt string texto em português
    ---@param en string texto em inglês
    ---@return string
    T = function(pt, en)
        local mfr = rawget(_G, "MFR")
        if type(mfr) == "table" and type(mfr.text) == "function" then return mfr.text(pt, en) end
        local now = os.clock()
        if cached == nil or now - checkedAt >= 10 then
            checkedAt = now
            cached = engineLang() or cached
        end
        return cached == "pt" and pt or en
    end
end

local CONFIG = {
    MODULE_ID = "world",
    TICK_MS = 1000,               -- loop (>= 1 s)
    SEGMENT_S = 15,               -- a cada quantos segundos reais o mod pede uma nova transição
    TRANSITION_FILL = 0.95,       -- fração do segmento ocupada pela transição (o resto: checagem)
    DAY_MINUTES = 48,             -- minutos reais por dia de jogo (menu: 24/48/96)
    WEATHER_ENABLED = true,
    RAIN_MORE = false,            -- "chuva mais frequente"
    MISSIONS_ENABLED = false,     -- missões têm horário/clima roteirizados
    GROUND_WET_ENABLED = true,    -- chão molhado: MPC_GlobalParameterCollection.WetnessAmount
    VEHICLE_WET_ENABLED = true,   -- carros próximos molhados (H13Vehicle:SetVehicleWetness)
    COVER_ENABLED = true,         -- esconde a chuva sob teto/toldo (traces verticais)
    THUNDER_ENABLED = true,       -- trovão Wwise atrasado pela distância do raio
    FREE_RIDE_TAG = "FreeRide",   -- Progression.Mode.FreeRide (verificado ao vivo)
    -- Presets-chave do horário (sem clima). Hora -> preset do Free Ride.
    KEYFRAMES = {
        { 0.0, "Night" }, { 4.5, "Night" }, { 6.5, "Sunrise" }, { 9.5, "Day" },
        { 16.5, "Day" }, { 19.5, "Sunset" }, { 21.0, "Night" }, { 24.0, "Night" },
    },
    -- Curva do sol {hora, azimute, altitude} (graus). Fora do intervalo vale o preset (noite).
    SUN = {
        { 4.5, 60, -2 }, { 6.5, 70, 5 }, { 9.5, 115, 26 }, { 13.0, 180, 38 },
        { 16.5, 245, 26 }, { 19.5, 297, 9.5 }, { 21.0, 310, -2 },
    },
    -- Hora assumida quando o céu muda por fora (relógio de sol do Free Ride, início do mod).
    PRESET_HOURS = { Sunrise = 6.5, Day = 13.0, Sunset = 19.5, Night = 1.0, Storm = 14.0, Fog = 7.5, Ash = 13.0 },
    WEATHER_FADE_S = 60,          -- segundos reais para um peso de clima ir de 0 a 1
    WEATHER_DURATION = {          -- duração (s reais) de cada estado: {min, max}
        clear = { 300, 900 }, cloudy = { 180, 420 }, rain = { 150, 360 },
        storm = { 120, 300 }, fog = { 90, 180 },
    },
    FOG_HOURS = { 4.5, 9.5 },     -- neblina só de madrugada/manhã
    -- Bug relatado (26/11): o preset Fog tem HeightFogDensity=0.3 e SecondFogDensity=0.3
    -- (10x o Storm); misturado com chuva/tempestade/noite deixava o jogo injogável.
    -- Teto jogável, aplicado no slot antes do TransitionTOD. "leve" = metade.
    FOG_MODE = "normal",          -- "off" | "leve" | "normal" (menu F12)
    FOG_STORM_CUTOFF = 0.05,      -- com QUALQUER tempestade não aplica névoa nenhuma
    AIR_FOG_MULTIPLY_MAX = 0.5,   -- teto do brilho da névoa (o preset Day usa 3.0: véu forte)
    FOG_LIMITS = {
        leve = { strength = 0.15, height = 0.03, second = 0.0025, night = 0.02, extinction = 1.1 },
        normal = { strength = 0.30, height = 0.06, second = 0.005, night = 0.04, extinction = 1.2 },
    },
    RAIN_MIN = 0.35,              -- peso de chuva a partir do qual a chuva Niagara aparece
    STORM_DIM = 0.65,             -- quanto o sol escurece com céu fechado (0..1)
    NIGHT_LIGHTNING_INT = 2.0,    -- intensidade dos relâmpagos de fundo à noite
    STRIKE_MIN = 0.6,             -- peso de tempestade a partir do qual caem raios
    STRIKE_EVERY = { 8, 25 },     -- intervalo entre raios (s)
    STRIKE_DIST = { 6000, 15000 },-- distância horizontal do raio (cm)
    STRIKE_HEIGHT = { 3000, 6000 },
    -- Chão/carros molhados
    VEHICLE_WET_RADIUS = 8000,    -- cm ao redor do jogador
    VEHICLE_WET_EVERY = 8,        -- s (tempo de jogo) entre varreduras de veículos
    VEHICLE_WET_MAX = 60,         -- veículos molhados por varredura
    VEHICLE_WET_TRACK_MAX = 120,  -- veículos lembrados para secar quando a chuva passa
    -- Cobertura (teto/toldo): 5 traces verticais; 3+ acertos = coberto.
    COVER_HEIGHT = 1000,          -- cm acima do jogador (teto a < 10 m)
    COVER_SAMPLES = { { 0, 0 }, { 120, 0 }, { -120, 0 }, { 0, 120 }, { 0, -120 } },
    COVER_MIN_HITS = 3,
    -- Trovão: som a 343 m/s; raios a 60-150 m => 0,17-0,44 s; limites 0,15-0,6 s.
    THUNDER_SPEED_CM_S = 34300,
    THUNDER_DELAY = { 0.15, 0.6 },
    -- Luzes da cidade à noite (pedido 2026-11-27). Os BP_Light_* (postes, paredes, teto, óleo,
    -- velas) ficam sempre nos valores de dia; o mod realça intensidade/glow/emissivo no fim da
    -- tarde/noite e em chuva/tempestade/neblina, e restaura de dia. Tudo em pcall e reafirmado
    -- periodicamente. Só luzes de fora (2026-11-27): os BP_LocationState_Lights (casas/interiores)
    -- ficam com o jogo e com o MafiaInteriors. Chamar StartState em todos os 29 incluía estados
    -- que APAGAM tudo (Galante_CH07 apaga as 35 luzes do bar e da rua; Vineyard_InteriorOff,
    -- Ext_Mainoff, Escape), e eles brigavam com os que acendem (notes/interiors.md).
    CITY_LIGHTS_ENABLED = true,          -- menu F12 "Luzes da cidade à noite" (ini city_lights)
    CITY_LOCATION_STATES = false,        -- true = comportamento antigo (StartState nos 29 estados)
    CITY_LIGHT_SKIP = { "Interior", "Desk" }, -- classes BP_Light_* de dentro: não realça
    CITY_LIGHTS_FROM_HOUR = 18.5,        -- h: entardecer/noite
    CITY_LIGHTS_UNTIL_HOUR = 6.5,        -- h: madrugada
    CITY_LIGHTS_BAD_WEATHER = true,      -- chuva/tempestade/neblina também liga
    CITY_LIGHTS_INTERVAL = 10,           -- s: reafirma intensidade/glow
    CITY_LIGHTS_RESCAN = 15,             -- s: relê os BP_Light_* carregados (World Partition)
    CITY_LIGHT_INTENSITY_MULT = 4.0,     -- multiplicador da intensidade do componente
    CITY_LIGHT_INTENSITY_MIN = 0.8,      -- piso para luzes fracas (template 0,05)
    CITY_GLOW_MULT = 2.0,
    CITY_GLOW_MIN = 1.0,
    CITY_EMISSIVE_MULT = 1.8,
    CITY_EMISSIVE_MIN = 1.0,
    CITY_LAMP_MULT = 1.5,                -- LampMultiplier do vidro/objeto da lâmpada
}

local LOG_PREFIX = "[MafiaWorld] "
local function log(msg) print(LOG_PREFIX .. tostring(msg) .. "\n") end

---------------------------------------------------------------------------
-- Básico: validade, tempo, estado persistente entre recargas (dofile)
---------------------------------------------------------------------------
-- pcall NÃO pega access violation: todo UObject é conferido antes de ser tocado.
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function alive(a)
    if not valid(a) then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

local function addrOf(o)
    if o == nil then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local function nameOf(o)
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    return ok and n or "?"
end

local function try(label, fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return nil end
    return a, b, c
end

-- Tempo de jogo em segundos (para na pausa). Cai para os.time() sem mundo.
local function now()
    local gs, w = UEHelpers.GetGameplayStatics(), UEHelpers.GetWorld()
    if valid(gs) and valid(w) then
        local ok, t = pcall(function() return gs:GetTimeSeconds(w) end)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end
local function lerp(a, b, t) return a + (b - a) * t end
local function rand(a, b) return a + math.random() * (b - a) end

local S = rawget(_G, "MafiaWorld_S")
if type(S) ~= "table" then
    S = {
        enabled = true,
        hour = nil,            -- hora do jogo (0..24), nil = ainda não sincronizada
        weather = "clear",     -- estado atual do clima
        weatherUntil = 0,      -- fim do estado (tempo de jogo)
        w = { cloud = 0, rain = 0, storm = 0, fog = 0 }, -- pesos atuais (suavizados)
        lastT = nil,           -- último tick (tempo de jogo)
        nextSegmentAt = 0,
        ourEndAt = 0,          -- quando termina a transição que o mod pediu
        applied = false,       -- o mod já transicionou o céu neste mundo
        worldAddr = nil,
        rainComp = nil,
        lightning = nil,
        nextStrikeAt = 0,
        holding = false,       -- slots (Ash/Fog) alterados
        pausedReason = nil,
        lastStatusLog = 0,
        groundWet = nil,       -- último WetnessAmount escrito (nil = ainda não escreveu)
        mpcOriginal = nil,     -- valor original do MPC (restaurado quando o mod solta o céu)
        nextVehicleAt = 0,     -- próxima varredura de veículos
        wetVehicles = {},      -- { {obj=UObject, addr=n}, ... } carros que o mod molhou
        wetSet = {},           -- addr -> true
        covered = false,       -- sob teto/toldo (traces)
        coverHits = 0,
        indoor = false,
        lastThunder = nil,     -- {t, dist, indoor, ok, id, delay}
        lastStrikeDist = nil,
        -- Soft ptrs dos slots Ash/Fog lidos do FreeRideTimeOfDayLookup: cache por ator do céu
        -- (o TMap tem 7 entradas e NÃO é iterado a cada segmento; ver slotSofts).
        slotSoftAddr = nil,
        slotSoftTarget = nil,
        slotSoftSource = nil,
        -- Luzes da cidade (2026-11-27): registros por endereço dos BP_Light_* e
        -- BP_LocationState_Lights, com os valores originais para restaurar de dia.
        cityLightRecs = {},     -- addr -> { a, name, comps, glow, emissive, lamp }
        cityLocRecs = {},       -- addr -> { a, name, lastOn, at }
        cityLightsOn = nil,     -- último estado aplicado (nil = ainda não)
        cityLightsAt = 0,       -- último apply/reassert
        cityRescanAt = 0,       -- última varredura de atores
    }
    _G.MafiaWorld_S = S
end
-- Campos novos em estado antigo (recarga do módulo sem reiniciar o jogo).
S.wetVehicles = S.wetVehicles or {}
S.wetSet = S.wetSet or {}
if S.covered == nil then S.covered = false end
if S.coverHits == nil then S.coverHits = 0 end
S.cityLightRecs = S.cityLightRecs or {}
S.cityLocRecs = S.cityLocRecs or {}

---------------------------------------------------------------------------
-- Objetos nativos (/Script): StaticFindObject uma vez por caminho, cache permanente.
-- Assets /Game: LoadAsset uma vez e fixados num UObjectLibrary no RootSet (regra do GC).
---------------------------------------------------------------------------
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

_G.MafiaWorld_static = rawget(_G, "MafiaWorld_static") or {}
local staticCache = _G.MafiaWorld_static
local function findStatic(pathName)
    if pathName:sub(1, 8) ~= "/Script/" then return nil end -- só nativos
    local c = staticCache[pathName]
    if c ~= nil then
        if c ~= false and valid(c) then return c end
        if c == false then return nil end
    end
    local ok, o = pcall(StaticFindObject, pathName)
    if ok and valid(o) then staticCache[pathName] = o; return o end
    staticCache[pathName] = false
    return nil
end

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

local function transientPackage()
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    return pkg
end

-- Objeto de fixação: um por processo, em _G (sobrevive a dofile).
local function pinLibrary()
    local lib = rawget(_G, "MAFIAWORLD_PIN")
    if valid(lib) then return lib end
    local libCls, pkg = findStatic("/Script/Engine.ObjectLibrary"), transientPackage()
    if not (libCls and pkg) then return nil end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName("MafiaWorld_Pin"), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIAWORLD_PIN = created
    return created
end

local function pinObject(o)
    local lib = pinLibrary()
    if not lib then return false end
    local ok, done = pcall(function()
        local arr = lib.Objects
        local a = o:GetAddress()
        for i = 1, #arr do
            local e = arr[i]
            if e ~= nil and e:GetAddress() == a then return true end
        end
        arr[#arr + 1] = o
        local arr2 = lib.Objects
        local last = arr2[#arr2]
        return last ~= nil and last:GetAddress() == a
    end)
    return ok and done == true
end

-- Assets fixados: nome -> objeto. Em _G: fixados no RootSet, vivem o processo inteiro.
_G.MafiaWorld_assets = rawget(_G, "MafiaWorld_assets") or {}
local assets = _G.MafiaWorld_assets
local ASSET_PATHS = {
    Night = "/Game/Nero/Lighting/PresetAssets/TODP_Freeride_Night.TODP_Freeride_Night",
    Sunrise = "/Game/Nero/Lighting/PresetAssets/TODP_Freeride_Sunrise.TODP_Freeride_Sunrise",
    Day = "/Game/Nero/Lighting/PresetAssets/TODP_Freeride_Day.TODP_Freeride_Day",
    Sunset = "/Game/Nero/Lighting/PresetAssets/TODP_Freeride_Sunset.TODP_Freeride_Sunset",
    Storm = "/Game/Nero/Lighting/PresetAssets/TODP_Freeride_Storm.TODP_Freeride_Storm",
    Fog = "/Game/Nero/Lighting/PresetAssets/TODP_Freeride_Fog.TODP_Freeride_Fog",
    Ash = "/Game/Nero/Lighting/PresetAssets/TODP_Freeride_Ash.TODP_Freeride_Ash",
    Rain = "/Game/Nero/Effects/ParticleSystems/Environment/Water/NS_Rain.NS_Rain",
    Lightning = "/Game/Nero/Lighting/BP/BP_Lightning_Local.BP_Lightning_Local_C",
    GroundMPC = "/Game/Nero/Materials/ParameterCollections/MPC_GlobalParameterCollection.MPC_GlobalParameterCollection",
    ThunderOutdoor = "/Game/Nero/WwiseAudio/Events/Mission_Specific/Mission_CH13_Opera/CH13_Opera/MS_Thunder_Roll_Outdoor_01.MS_Thunder_Roll_Outdoor_01",
    ThunderIndoor = "/Game/Nero/WwiseAudio/Events/Mission_Specific/Mission_CH13_Opera/CH13_Opera/MS_Thunder_Roll_Indoor_01.MS_Thunder_Roll_Indoor_01",
}
local SLOT_TARGET, SLOT_SOURCE = "Ash", "Fog"
local SLOT_TARGET_PATH = ASSET_PATHS.Ash

local function asset(name)
    local o = assets[name]
    if o ~= nil and valid(o) and not condemned(o) then return o end
    assets[name] = nil
    local ok, loaded = pcall(LoadAsset, ASSET_PATHS[name])
    if not ok or not valid(loaded) or condemned(loaded) then return nil end
    if not pinObject(loaded) then return nil end
    assets[name] = loaded
    return loaded
end

-- Cópias transientes dos slots originais (criadas UMA vez por processo, antes de qualquer
-- escrita nos slots; em _G para sobreviver a dofile sem copiar um slot já alterado).
_G.MafiaWorld_backup = rawget(_G, "MafiaWorld_backup") or {}
local backup = _G.MafiaWorld_backup
local function backupOf(name)
    local b = backup[name]
    if valid(b) then return b end
    local src = asset(name)
    local cls, pkg = findStatic("/Script/Nero.NeroTimeOfDayPreset"), transientPackage()
    if not (src and cls and pkg) then return nil end
    local ok, created = pcall(StaticConstructObject, cls, pkg, FName("MafiaWorld_Backup_" .. name), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: sem cópia de " .. name); return nil end
    local okc = pcall(function() created.Parameters = src.Parameters end)
    if not okc then log("ERRO: cópia de " .. name .. " falhou"); return nil end
    backup[name] = created
    return created
end

-- Preset usado como fonte de valores (o Fog original está na cópia: o slot é sobrescrito).
local function sourcePreset(name)
    if name == SLOT_SOURCE or name == SLOT_TARGET then return backupOf(name) end
    return asset(name)
end

-- Camada Foreground nos presets ORIGINAIS do Free Ride (bug relatado em 28/11: "nuvem marrom"
-- cobrindo a tela depois de um teleporte pelo mapa). Storm (0.20, HDR_240216_03_M_Storm_FG),
-- Night (0.05, HDR_Storm_Foreground) e Sunset (0.10) trazem uma textura desenhada na frente da
-- câmera. O compose() zera isso no slot, mas uma transição feita pelo próprio jogo (teleporte,
-- respawn) usa os presets originais e o mod só espera ela acabar (tick: "Transição que não é do
-- mod"). Enquanto o mod segura o céu, a opacidade desses presets fica em 0; volta no release.
-- Só a opacidade: anular a textura (ImageForeground) soltaria a referência e o GC poderia
-- coletá-la, e restaurar um ponteiro morto derruba o jogo.
local FOREGROUND_PRESETS = { "Night", "Sunrise", "Day", "Sunset", "Storm" }
-- Originais em _G: capturados UMA vez por processo, antes da primeira escrita (sobrevivem a dofile).
_G.MafiaWorld_fgOrig = rawget(_G, "MafiaWorld_fgOrig") or {}
local fgOrig = _G.MafiaWorld_fgOrig

local function neutralizeForeground()
    for _, name in ipairs(FOREGROUND_PRESETS) do
        local p = asset(name)
        if p then
            local ok, cur = pcall(function() return p.Parameters.Weather.ForegroundOpacity end)
            if ok and type(cur) == "number" then
                if fgOrig[name] == nil then fgOrig[name] = cur end
                if cur ~= 0 then
                    local okW = pcall(function() p.Parameters.Weather.ForegroundOpacity = 0 end)
                    if not okW then log("ERRO zerando Foreground de " .. name) end
                end
            end
        end
    end
end

local function restoreForeground()
    for _, name in ipairs(FOREGROUND_PRESETS) do
        local orig, p = fgOrig[name], assets[name]
        if orig ~= nil and orig ~= 0 and valid(p) then
            pcall(function() p.Parameters.Weather.ForegroundOpacity = orig end)
        end
    end
end

---------------------------------------------------------------------------
-- Campos numéricos de FNeroTimeOfDayParameters (gerado do SDK, Nero.hpp; f=float, i=int32).
-- Booleanos e texturas vêm por cópia de struct do preset dominante.
---------------------------------------------------------------------------
local FIELD_SPECS = {
    "Light.DirectionalLightAzimuth:f", "Light.DirectionalLightAltitude:f", "Light.DirectionalLightIntensity:f",
    "Light.DirectionalLightTemperature:i", "Light.DirectionalLightSpecularScale:f", "Light.FakeCloudsShadowOpacity:f",
    "Light.FakeCloudsShadowScale:f", "Light.FakeCloudsShadowOffset.X:f", "Light.FakeCloudsShadowOffset.Y:f",
    "Light.FakeCloudsShadowSpeed.X:f", "Light.FakeCloudsShadowSpeed.Y:f", "Light.FakeCloudsShadowContrast:f",
    "Light.FakeCloudsShadowMaskOpacity:f", "Light.FakeCloudsShadowMaskScale:f", "Light.FakeCloudsShadowMaskScale2D.X:f",
    "Light.FakeCloudsShadowMaskScale2D.Y:f", "Light.FakeCloudsShadowMaskOffset.X:f", "Light.FakeCloudsShadowMaskOffset.Y:f",
    "Light.FakeCloudsShadowMaskCenter.X:f", "Light.FakeCloudsShadowMaskCenter.Y:f", "Light.FakeCloudsShadowDistanceMin:f",
    "Light.FakeCloudsShadowDistanceMax:f", "Light.MoonAzimuth:f", "Light.MoonAltitude:f",
    "Light.PlayerFaceLight.Intensity:f", "Light.PlayerFaceLight.Temperature:f", "Light.PlayerFaceLight.Tint:f",
    "Light.PlayerBackLight.Intensity:f", "Light.PlayerBackLight.Temperature:f", "Light.PlayerBackLight.Tint:f",
    "Light.CharacterLights_Outdoor.KeyLight.Intensity:f", "Light.CharacterLights_Outdoor.KeyLight.Temperature:f", "Light.CharacterLights_Outdoor.KeyLight.Tint:f",
    "Light.CharacterLights_Outdoor.FillLight.Intensity:f", "Light.CharacterLights_Outdoor.FillLight.Temperature:f", "Light.CharacterLights_Outdoor.FillLight.Tint:f",
    "Light.CharacterLights_Outdoor.BackLight.Intensity:f", "Light.CharacterLights_Outdoor.BackLight.Temperature:f", "Light.CharacterLights_Outdoor.BackLight.Tint:f",
    "Light.PlayerFaceLight_Indoor.Intensity:f", "Light.PlayerFaceLight_Indoor.Temperature:f", "Light.PlayerFaceLight_Indoor.Tint:f",
    "Light.PlayerBackLight_Indoor.Intensity:f", "Light.PlayerBackLight_Indoor.Temperature:f", "Light.PlayerBackLight_Indoor.Tint:f",
    "Light.CharacterLights_Indoor.KeyLight.Intensity:f", "Light.CharacterLights_Indoor.KeyLight.Temperature:f", "Light.CharacterLights_Indoor.KeyLight.Tint:f",
    "Light.CharacterLights_Indoor.FillLight.Intensity:f", "Light.CharacterLights_Indoor.FillLight.Temperature:f", "Light.CharacterLights_Indoor.FillLight.Tint:f",
    "Light.CharacterLights_Indoor.BackLight.Intensity:f", "Light.CharacterLights_Indoor.BackLight.Temperature:f", "Light.CharacterLights_Indoor.BackLight.Tint:f",
    "Light.Horse.HorseBreathIntensity:f", "Camera.CameraExposureCompensation:f", "Camera.CameraExposureMinEV100:f",
    "Camera.FilmTemperature:i", "Camera.FilmTint:f", "Camera.FilmHighlights:f",
    "Camera.FilmShadows:f", "Camera.FilmBlacks:f", "Camera.FilmGamma:f",
    "Camera.FilmColorheadAlpha:f", "Camera.LensVignette:f", "Camera.LensFlaresIntensity:f",
    "Camera.LensClarity:f", "Camera.InteractionPPIntensity:f", "Atmosphere.ImageIntensity:f",
    "Atmosphere.ImageSaturation:f", "Atmosphere.ImageTint:f", "Atmosphere.ImageTemperature:i",
    "Atmosphere.SkyBlend:f", "Atmosphere.SkyBlendRadius:f", "Atmosphere.SkyBlendSunlightRadius:f",
    "Atmosphere.SkyBlendSunlightSaturation:f", "Atmosphere.SkySunDiskIntensity:f", "Atmosphere.SkyCloudsSunColorization:f",
    "Atmosphere.SkySunGlowColor.R:f", "Atmosphere.SkySunGlowColor.G:f", "Atmosphere.SkySunGlowColor.B:f",
    "Atmosphere.SkySunGlowColor.A:f", "Atmosphere.SkySunGlowExponent:f", "Atmosphere.FakeSkyLightIntensity:f",
    "Atmosphere.FakeSkyLightColor.R:f", "Atmosphere.FakeSkyLightColor.G:f", "Atmosphere.FakeSkyLightColor.B:f",
    "Atmosphere.FakeSkyLightColor.A:f", "Atmosphere.SkyMoonDiskIntensity:f", "Atmosphere.SkyMoonDiskPhase:f",
    "Atmosphere.AtmosphereTint.R:f", "Atmosphere.AtmosphereTint.G:f", "Atmosphere.AtmosphereTint.B:f",
    "Atmosphere.AtmosphereTint.A:f", "Atmosphere.AtmosphereMieColor.R:f", "Atmosphere.AtmosphereMieColor.G:f",
    "Atmosphere.AtmosphereMieColor.B:f", "Atmosphere.AtmosphereMieColor.A:f", "Atmosphere.AtmosphereMieScale:f",
    "Atmosphere.HeightFogDensity:f", "Atmosphere.HeightFogColorAdd.R:f", "Atmosphere.HeightFogColorAdd.G:f",
    "Atmosphere.HeightFogColorAdd.B:f", "Atmosphere.HeightFogColorAdd.A:f", "Atmosphere.HeightFogInscatteringColorAdd.R:f",
    "Atmosphere.HeightFogInscatteringColorAdd.G:f", "Atmosphere.HeightFogInscatteringColorAdd.B:f", "Atmosphere.HeightFogInscatteringColorAdd.A:f",
    "Atmosphere.HeightFogMaxOpacity:f", "Atmosphere.SecondFogDensity:f", "Atmosphere.SecondFogFalloff:f",
    "Atmosphere.SecondFogOffset:f", "Atmosphere.HeightFogColorMultiply:f", "Atmosphere.AerialPerspective:f",
    "Atmosphere.AerialPerspectiveStart:f", "Atmosphere.VolumetricScatteringDistribution:f", "Atmosphere.VolumetricAlbedo.R:f",
    "Atmosphere.VolumetricAlbedo.G:f", "Atmosphere.VolumetricAlbedo.B:f", "Atmosphere.VolumetricAlbedo.A:f",
    "Atmosphere.VolumetricExtinctionScale:f", "Atmosphere.VolumetricViewDistance:f", "Atmosphere.AtmosphereSkyLightLeak:f",
    "Atmosphere.AtmosphereSkyLightBottomColor.R:f", "Atmosphere.AtmosphereSkyLightBottomColor.G:f", "Atmosphere.AtmosphereSkyLightBottomColor.B:f",
    "Atmosphere.AtmosphereSkyLightBottomColor.A:f", "Atmosphere.AtmosphereLightDiffusion:f", "Weather.ForegroundOpacity:f",
    "Weather.ForegroundRotationSpeed:f", "Weather.LightningsIntensity:f", "Weather.LightningsSpeed:f",
    "Weather.HighCloudsOpacity:f", "Weather.HighCloudsSpeed.X:f", "Weather.HighCloudsSpeed.Y:f",
    "Weather.WindDirection:f", "Weather.WindIntensity:f", "Weather.Sweatiness:f",
    "Weather.SnowAmount:f", "Weather.EffectsChannels.R:f", "Weather.EffectsChannels.G:f",
    "Weather.EffectsChannels.B:f", "Weather.EffectsChannels.A:f",
}
local FIELDS = {}
for _, spec in ipairs(FIELD_SPECS) do
    local p, kind = spec:match("^(.-):(%a)$")
    local parts = {}
    for part in p:gmatch("[^%.]+") do parts[#parts + 1] = part end
    FIELDS[#FIELDS + 1] = { key = p, parts = parts, int = kind == "i", group = parts[1] }
end

local function readField(st, parts)
    local v = st
    for i = 1, #parts do v = v[parts[i]] end
    return v
end
local function writeField(st, parts, val)
    local v = st
    for i = 1, #parts - 1 do v = v[parts[i]] end
    v[parts[#parts]] = val
end

-- Valores numéricos dos presets-fonte (imutáveis): lidos uma vez, guardados como números Lua.
_G.MafiaWorld_values = rawget(_G, "MafiaWorld_values") or {}
local valueCache = _G.MafiaWorld_values
local function presetValues(name)
    local c = valueCache[name]
    if c then return c end
    local pr = sourcePreset(name)
    if not pr then return nil end
    local ok, vals = pcall(function()
        local params = pr.Parameters
        local t = {}
        for _, f in ipairs(FIELDS) do t[f.key] = readField(params, f.parts) end
        return t
    end)
    if not ok then log("ERRO lendo " .. name .. ": " .. tostring(vals)); return nil end
    valueCache[name] = vals
    return vals
end

---------------------------------------------------------------------------
-- Mundo: subsistemas e ator do céu (cache por endereço do mundo)
---------------------------------------------------------------------------
local cache = { world = nil, tod = nil, mission = nil }
local function worldSubsystem(classPath)
    local player = UEHelpers.GetPlayer()
    if not valid(player) then return nil end
    local lib, cls = findStatic("/Script/Engine.Default__SubsystemBlueprintLibrary"), findStatic(classPath)
    if not (lib and cls) then return nil end
    local ok, ss = pcall(function() return lib:GetWorldSubsystem(player, cls) end)
    if ok and valid(ss) then return ss end
    return nil
end

local function refreshWorldCache()
    local world = UEHelpers.GetWorld()
    if not valid(world) then cache.world = nil; return false end
    local waddr = addrOf(world)
    if cache.world ~= waddr then
        cache.world, cache.tod, cache.mission = waddr, nil, nil
    end
    if not valid(cache.tod) then cache.tod = worldSubsystem("/Script/Nero.NeroTimeOfDaySubsystem") end
    if not valid(cache.mission) then cache.mission = worldSubsystem("/Script/H13MissionSystem.H13MissionSubsystem") end
    return true
end

local function todActor()
    if not valid(cache.tod) then return nil end
    local ok, a = pcall(function() return cache.tod:GetTODActor() end)
    if ok and alive(a) then return a end
    return nil
end

local function kismet()
    local k = UEHelpers.GetKismetSystemLibrary()
    if valid(k) then return k end
    return findStatic("/Script/Engine.Default__KismetSystemLibrary")
end

-- Caminho de um soft ptr LIDO DO JOGO (nunca montado em Lua; crash das 20:46).
local function softPath(sp)
    local k = kismet()
    if not k or sp == nil then return nil end
    local ok, s = pcall(function() return k:Conv_SoftObjectReferenceToString(sp):ToString() end)
    return ok and s or nil
end

local function currentPresetPath(a)
    local ok, sp = pcall(function() return a.CurrentPreset end)
    if not ok then return nil end
    return softPath(sp)
end

local function presetNameFromPath(p)
    return p and p:match("TODP_Freeride_(%w+)$") or nil
end

---------------------------------------------------------------------------
-- Contexto: Free Ride x missão
---------------------------------------------------------------------------
local function isFreeRide()
    local ms = cache.mission
    if not valid(ms) then return false end
    local ok, name = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
    return ok and type(name) == "string" and name:find(CONFIG.FREE_RIDE_TAG, 1, true) ~= nil
end

local function isJobActive()
    local ms = cache.mission
    if not valid(ms) then return false end
    local ok, active = pcall(function() return ms:IsActiveJobActivity() end)
    return ok and active == true
end

local function inMission()
    return (not isFreeRide()) or isJobActive()
end

---------------------------------------------------------------------------
-- Composição: hora + clima -> parâmetros
---------------------------------------------------------------------------
local function keyframeBlend(h)
    local K = CONFIG.KEYFRAMES
    for i = 1, #K - 1 do
        local a, b = K[i], K[i + 1]
        if h >= a[1] and h <= b[1] then
            local span = b[1] - a[1]
            return a[2], b[2], span > 0 and (h - a[1]) / span or 0
        end
    end
    return K[1][2], K[1][2], 0
end

local function sunAt(h)
    local C = CONFIG.SUN
    if h < C[1][1] or h > C[#C][1] then return nil end
    for i = 1, #C - 1 do
        local a, b = C[i], C[i + 1]
        if h >= a[1] and h <= b[1] then
            local t = (h - a[1]) / (b[1] - a[1])
            return lerp(a[2], b[2], t), lerp(a[3], b[3], t)
        end
    end
    return nil
end

local function phaseName(h)
    if h >= 5 and h < 8 then return "amanhecer" end
    if h >= 8 and h < 17.5 then return "dia" end
    if h >= 17.5 and h < 20.5 then return "entardecer" end
    return "noite"
end

local function fmtHour(h)
    local hh = math.floor(h)
    local mm = math.floor((h - hh) * 60)
    return string.format("%02d:%02d", hh, mm)
end

-- Monta os parâmetros da hora h com o clima atual no slot-alvo. Devolve true se escreveu.
local function compose(h)
    local nameA, nameB, t = keyframeBlend(h)
    local vA, vB = presetValues(nameA), presetValues(nameB)
    local vStorm, vFog = presetValues("Storm"), presetValues("Fog")
    local dominant = sourcePreset(t < 0.5 and nameA or nameB)
    local storm, fogSrc = sourcePreset("Storm"), sourcePreset("Fog")
    local slot = asset(SLOT_TARGET)
    if not (vA and vB and vStorm and vFog and dominant and storm and fogSrc and slot) then return false end
    backupOf(SLOT_TARGET); backupOf(SLOT_SOURCE) -- garante as cópias antes da 1ª escrita
    neutralizeForeground() -- transições do próprio jogo também sem a camada na câmera

    local vals = {}
    for _, f in ipairs(FIELDS) do vals[f.key] = lerp(vA[f.key], vB[f.key], t) end

    local az, alt = sunAt(h)
    if az then
        vals["Light.DirectionalLightAzimuth"] = az
        vals["Light.DirectionalLightAltitude"] = alt
    end
    alt = vals["Light.DirectionalLightAltitude"]
    local day = clamp((alt + 3) / 10, 0, 1)

    local W = S.w
    -- Nublado sozinho fica abaixo de 0,5: só chuva/tempestade trocam a imagem e o Weather do
    -- Storm. Com 0,55, "cloudy" virava céu de tempestade (HDR + ForegroundOpacity = névoa na
    -- câmera) e o usuário não tinha opção no menu que desligasse isso.
    local ws = math.max(W.cloud * 0.30, W.rain * 0.85, W.storm)
    local k = ws * day
    if k > 0 then
        for _, f in ipairs(FIELDS) do
            if f.group ~= "Light" then vals[f.key] = lerp(vals[f.key], vStorm[f.key], k) end
        end
    end
    vals["Light.DirectionalLightIntensity"] = vals["Light.DirectionalLightIntensity"] * (1 - CONFIG.STORM_DIM * ws)
    vals["Weather.WindIntensity"] = lerp(vals["Weather.WindIntensity"], math.max(vals["Weather.WindIntensity"], 4), ws)
    -- ForegroundOpacity é a camada de névoa na câmera: só chuva/tempestade. Nublado não soma.
    local wr = math.max(W.rain * 0.85, W.storm)
    vals["Weather.ForegroundOpacity"] = lerp(vals["Weather.ForegroundOpacity"], math.max(vals["Weather.ForegroundOpacity"], 0.2), wr)
    local stormy = W.storm >= 0.5
    if stormy and day < 0.5 then
        vals["Weather.LightningsIntensity"] = CONFIG.NIGHT_LIGHTNING_INT
        vals["Weather.LightningsSpeed"] = vStorm["Weather.LightningsSpeed"]
    end
    local lim = CONFIG.FOG_LIMITS[CONFIG.FOG_MODE] or CONFIG.FOG_LIMITS.normal
    local fogAllowed = CONFIG.FOG_MODE ~= "off" and W.storm < CONFIG.FOG_STORM_CUTOFF
    if W.fog > 0 and fogAllowed then
        local kf = W.fog * day * lim.strength
        if kf > 0 then
            for _, f in ipairs(FIELDS) do
                if f.group == "Atmosphere" then vals[f.key] = lerp(vals[f.key], vFog[f.key], kf) end
            end
        end
        if day < 1 then -- à noite o dia=0 zera o blend principal; névoa baixa separada
            local d = vals["Atmosphere.HeightFogDensity"]
            vals["Atmosphere.HeightFogDensity"] = lerp(d, math.max(d, lim.night), W.fog * (1 - day))
        end
    end
    -- Teto jogável SEMPRE (fog puro, fog+rain, noite). Com tempestade a névoa é desligada
    -- acima e o HeightFogDensity do Storm (0.045) já fica abaixo do teto.
    if vals["Atmosphere.HeightFogDensity"] > lim.height then
        vals["Atmosphere.HeightFogDensity"] = lim.height
    end
    if vals["Atmosphere.SecondFogDensity"] > lim.second then
        vals["Atmosphere.SecondFogDensity"] = lim.second
    end
    if vals["Atmosphere.VolumetricExtinctionScale"] > lim.extinction then
        vals["Atmosphere.VolumetricExtinctionScale"] = lim.extinction
    end
    -- Brilho da névoa: o preset Day traz HeightFogColorMultiply=3.0 e, com o sol baixo,
    -- isso vira um véu claro na tela inteira. Teto global (pedido do usuário: mais suave).
    if vals["Atmosphere.HeightFogColorMultiply"] > CONFIG.AIR_FOG_MULTIPLY_MAX then
        vals["Atmosphere.HeightFogColorMultiply"] = CONFIG.AIR_FOG_MULTIPLY_MAX
    end

    local ok, err = pcall(function()
        -- Texturas e booleanos: preset dominante (cópia de struct inteira, memória do jogo).
        slot.Parameters = dominant.Parameters
        local dst = slot.Parameters
        if k >= 0.5 then
            dst.Weather = storm.Parameters.Weather
            local img = storm.Parameters.Atmosphere.Image
            if valid(img) then dst.Atmosphere.Image = img end
        elseif W.fog * day >= 0.5 then
            local img = fogSrc.Parameters.Atmosphere.Image
            if valid(img) then dst.Atmosphere.Image = img end
        end
        for _, f in ipairs(FIELDS) do
            local v = vals[f.key]
            if f.int then v = math.floor(v + 0.5) end
            writeField(dst, f.parts, v)
        end
        -- Camada Foreground: nuvem/tempestade desenhada na frente da câmera (textura dos
        -- presets Storm/Night). A cópia de struct não limpa texturas, então ela ficava presa
        -- no slot e cobria a tela inteira, variando com a opacidade da hora/clima. O mod não
        -- usa essa camada: zera sempre, depois dos FIELDS (que incluem a opacidade/rotação).
        dst.Weather.ForegroundOpacity = 0
        dst.Weather.ForegroundRotationSpeed = 0
        pcall(function() dst.Weather.ImageForeground = nil end)
        dst.Weather.BackgroundLightnings = stormy
        local hh = math.floor(h) % 24
        local mm = math.floor((h - math.floor(h)) * 60)
        dst.ClockTime.Hours = hh
        dst.ClockTime.Minutes = mm
        dst.ClockTime.Seconds = 0
        dst.ClockTime.Frames = 0
    end)
    if not ok then log("ERRO ao compor: " .. tostring(err)); return false end
    S.holding = true
    return true
end

-- Soft ptrs dos dois slots, lidos do mapa FreeRideTimeOfDayLookup do BP_TOD_C.
-- O ForEach do TMap é pesado e já foi causa de crash fora do cache: roda UMA vez por ator
-- de céu (endereço) e o resultado fica em S até o mundo trocar (invalidateSlotSofts).
-- Não iterar TMap em loop e não usar FindAllOf.
local function invalidateSlotSofts()
    S.slotSoftAddr, S.slotSoftTarget, S.slotSoftSource = nil, nil, nil
end

local function slotSofts(a)
    local addr = addrOf(a)
    if addr and S.slotSoftAddr == addr and S.slotSoftTarget ~= nil and S.slotSoftSource ~= nil then
        return S.slotSoftTarget, S.slotSoftSource
    end
    S.slotSoftAddr, S.slotSoftTarget, S.slotSoftSource = nil, nil, nil
    local target, source
    local ok, err = pcall(function()
        a.FreeRideTimeOfDayLookup:ForEach(function(key)
            local sp = key:get()
            local p = softPath(sp)
            local n = presetNameFromPath(p)
            if n == SLOT_TARGET then target = sp elseif n == SLOT_SOURCE then source = sp end
        end)
    end)
    if not ok then log("ERRO lendo FreeRideTimeOfDayLookup: " .. tostring(err)) end
    -- Só cacheia quando os dois foram achados; senão tenta de novo no próximo segmento.
    if target ~= nil and source ~= nil then
        S.slotSoftAddr, S.slotSoftTarget, S.slotSoftSource = addr, target, source
    end
    return target, source
end

-- Pede ao jogo a transição do céu atual até a hora h em dur segundos.
local function applySegment(a, h, dur)
    local sourceSlot = asset(SLOT_SOURCE)
    if not sourceSlot then return false end
    local target, source = slotSofts(a)
    if target == nil or source == nil then log("slots Ash/Fog não encontrados no BP_TOD"); return false end
    if not compose(h) then return false end
    -- Origem = estado exato da tela agora (sem salto se uma transição for interrompida).
    local ok = pcall(function() sourceSlot.Parameters = a.ParametersCurrent end)
    if not ok then log("ERRO copiando ParametersCurrent"); return false end
    local okT, err = pcall(function() a:TransitionTOD(target, source, string.format("%.1f", dur)) end)
    if not okT then log("ERRO em TransitionTOD: " .. tostring(err)); return false end
    return true
end

-- Devolve os slots ao original (o céu na tela não muda; só os presets do relógio de sol).
local function restoreSlots()
    restoreForeground() -- missões voltam a ter a camada Foreground original
    if not S.holding then return end
    for _, name in ipairs({ SLOT_TARGET, SLOT_SOURCE }) do
        local b, slot = backup[name], assets[name]
        if valid(b) and valid(slot) then
            pcall(function() slot.Parameters = b.Parameters end)
        end
    end
    S.holding = false
end

---------------------------------------------------------------------------
-- Chão molhado (MPC global) e carros molhados (H13Vehicle)
---------------------------------------------------------------------------
local function materialLibrary()
    return findStatic("/Script/Engine.Default__KismetMaterialLibrary")
end

-- MPC_GlobalParameterCollection.WetnessAmount é o único parâmetro global de chão molhado
-- que existe no jogo (verificado ao vivo). Segue o peso da chuva; o valor original volta
-- quando o mod solta o céu.
local function setGroundWetness(v, force)
    local target = clamp(tonumber(v) or 0, 0, 1)
    if not force and S.groundWet ~= nil and math.abs(target - S.groundWet) < 0.01 then return end
    local mpc, lib, world = asset("GroundMPC"), materialLibrary(), UEHelpers.GetWorld()
    if not (valid(mpc) and valid(lib) and valid(world)) then return end
    if S.mpcOriginal == nil then
        local ok0, orig = pcall(function() return lib:GetScalarParameterValue(world, mpc, FName("WetnessAmount")) end)
        if ok0 and type(orig) == "number" then S.mpcOriginal = orig end
    end
    local ok = pcall(function() lib:SetScalarParameterValue(world, mpc, FName("WetnessAmount"), target) end)
    if ok then S.groundWet = target end
end

local function restoreGroundWetness()
    if S.groundWet == nil then return end
    local v = S.mpcOriginal or 0
    setGroundWetness(v, true)
    if S.groundWet == v then S.groundWet, S.mpcOriginal = nil, nil end -- falhou? tenta de novo
end

local function updateGroundWetness()
    if not CONFIG.GROUND_WET_ENABLED then restoreGroundWetness(); return end
    -- Sem chuva e sem nada escrito ainda: não cria a instância do MPC à toa.
    if S.groundWet == nil and S.w.rain < 0.02 then return end
    setGroundWetness(S.w.rain)
end

local function vehicleClass()
    return findStatic("/Script/H13Vehicles.H13Vehicle")
end

local function pruneWetVehicles()
    local keep, set = {}, {}
    for i = 1, #S.wetVehicles do
        local e = S.wetVehicles[i]
        local v = e and e.obj
        if alive(v) then
            keep[#keep + 1] = e
            set[e.addr] = true
        end
    end
    S.wetVehicles, S.wetSet = keep, set
end

local function rememberWetVehicle(v)
    local a = addrOf(v)
    if not a or S.wetSet[a] then return end
    if #S.wetVehicles >= CONFIG.VEHICLE_WET_TRACK_MAX then
        local old = table.remove(S.wetVehicles, 1)
        if old then S.wetSet[old.addr] = nil end
    end
    S.wetVehicles[#S.wetVehicles + 1] = { obj = v, addr = a }
    S.wetSet[a] = true
end

local function dryVehicles()
    local n = 0
    for i = 1, #S.wetVehicles do
        local v = S.wetVehicles[i].obj
        if alive(v) then
            if pcall(function() v:SetVehicleWetness(0, true) end) then n = n + 1 end
        end
    end
    S.wetVehicles, S.wetSet, S.vehiclesWetLogged = {}, {}, nil
    return n
end

local function updateVehicleWetness(player, t)
    local target = clamp(S.w.rain, 0, 1)
    if not CONFIG.VEHICLE_WET_ENABLED or target < CONFIG.RAIN_MIN then
        if #S.wetVehicles > 0 then
            local n = dryVehicles()
            if n > 0 then log("carros secos: " .. n) end
        end
        return
    end
    if t < S.nextVehicleAt then return end
    S.nextVehicleAt = t + CONFIG.VEHICLE_WET_EVERY
    local cls, world, gs = vehicleClass(), UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    if not (valid(cls) and valid(world) and valid(gs)) then return end
    local out = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, out) end) then return end
    local l = nil
    pcall(function() l = player:K2_GetActorLocation() end)
    if not l then return end
    pruneWetVehicles()
    local r2 = CONFIG.VEHICLE_WET_RADIUS * CONFIG.VEHICLE_WET_RADIUS
    local done = 0
    for i = 1, #out do
        if done >= CONFIG.VEHICLE_WET_MAX then break end
        local okGet, v = pcall(function() return out[i]:get() end)
        if okGet and alive(v) then
            local okL, vl = pcall(function() return v:K2_GetActorLocation() end)
            if okL then
                local dx, dy, dz = vl.X - l.X, vl.Y - l.Y, vl.Z - l.Z
                if dx * dx + dy * dy + dz * dz <= r2 then
                    if pcall(function() v:SetVehicleWetness(target, true) end) then
                        done = done + 1
                        rememberWetVehicle(v)
                    end
                end
            end
        end
    end
    if done > 0 and not S.vehiclesWetLogged then
        S.vehiclesWetLogged = true
        log(string.format("carros molhados: %d (%.2f)", done, target))
    end
end

---------------------------------------------------------------------------
-- Clima: máquina de estados
---------------------------------------------------------------------------
local WEATHER_TARGET = {
    clear = { cloud = 0, rain = 0, storm = 0, fog = 0 },
    cloudy = { cloud = 1, rain = 0, storm = 0, fog = 0 },
    rain = { cloud = 1, rain = 1, storm = 0, fog = 0 },
    storm = { cloud = 1, rain = 1, storm = 1, fog = 0 },
    fog = { cloud = 0, rain = 0, storm = 0, fog = 1 },
}

local function inFogHours(h) return h >= CONFIG.FOG_HOURS[1] and h < CONFIG.FOG_HOURS[2] end

local function nextWeather(cur, h)
    local hourF = 1.0
    if h >= 13 and h < 19 then hourF = 1.4 elseif h < 5 then hourF = 0.8 end
    local rainF = (CONFIG.RAIN_MORE and 2.0 or 1.0) * hourF
    local fogP = 0
    if CONFIG.FOG_MODE ~= "off" and inFogHours(h) then
        fogP = (CONFIG.FOG_MODE == "leve") and 0.12 or 0.2
    end
    local opts
    if cur == "clear" then
        -- Com "chuva mais frequente", céu limpo encurta e puxa nublado (a chuva vem do nublado).
        opts = { cloudy = CONFIG.RAIN_MORE and 0.70 or 0.55,
                 clear = CONFIG.RAIN_MORE and 0.30 or 0.45, fog = fogP }
    elseif cur == "cloudy" then
        opts = { rain = 0.35 * rainF, clear = 0.45, cloudy = 0.2 }
    elseif cur == "rain" then
        opts = { storm = 0.3 * rainF, cloudy = 0.5, rain = 0.2 }
    elseif cur == "storm" then
        opts = { rain = 1 }
    else -- fog
        opts = { clear = 0.7, cloudy = 0.3 }
    end
    local total = 0
    for _, wgt in pairs(opts) do total = total + wgt end
    local r = math.random() * total
    for _, name in ipairs({ "clear", "cloudy", "rain", "storm", "fog" }) do
        local wgt = opts[name] or 0
        if r < wgt then return name end
        r = r - wgt
    end
    return "clear"
end

-- Duração do estado; com "chuva mais frequente" clear/nublado encurtam para a chuva chegar antes.
local function weatherDuration(name)
    local d = CONFIG.WEATHER_DURATION[name]
    if CONFIG.RAIN_MORE and (name == "clear" or name == "cloudy") then
        return { d[1] * 0.4, d[2] * 0.5 }
    end
    return d
end

local function setWeatherState(name, t)
    if not WEATHER_TARGET[name] then return false end
    if name == "fog" and CONFIG.FOG_MODE == "off" then return false end
    local d = weatherDuration(name)
    S.weather = name
    S.weatherUntil = t + rand(d[1], d[2])
    log(string.format("clima -> %s (%s)", name, fmtHour(S.hour or 0)))
    return true
end

local function updateWeather(t, dt)
    if not CONFIG.WEATHER_ENABLED then
        if S.weather ~= "clear" then S.weather = "clear" end
    else
        if t >= S.weatherUntil or (S.weather == "fog" and (not inFogHours(S.hour) or CONFIG.FOG_MODE == "off")) then
            setWeatherState(nextWeather(S.weather, S.hour), t)
        end
    end
    local target = WEATHER_TARGET[S.weather] or WEATHER_TARGET.clear
    local step = dt / CONFIG.WEATHER_FADE_S
    for key in pairs(WEATHER_TARGET.clear) do
        local goal = target[key] or 0
        if key == "fog" and CONFIG.FOG_MODE == "off" then goal = 0 end
        S.w[key] = S.w[key] + clamp(goal - S.w[key], -step, step)
    end
end

---------------------------------------------------------------------------
-- Cobertura (teto/toldo) acima do jogador
---------------------------------------------------------------------------
-- O Niagara do jogo não tem oclusão: sem esconder o sistema, a chuva atravessa o teto.
-- 5 traces verticais até 10 m acima da cabeça; 3+ acertos = coberto (histerese em 2).
local function updateCover(player, l)
    if not CONFIG.COVER_ENABLED then
        S.covered, S.coverHits = false, 0
        return false
    end
    local lib = kismet()
    if not valid(lib) then return S.covered end
    -- Ao vivo o K2_GetActorLocation fica ~90 cm acima do chão (medido). Começar 1 m acima
    -- do ator deixa o trace acima da cabeça e abaixo de toldos baixos (~2,5 m do chão).
    local startZ, endZ = l.Z + 100, l.Z + CONFIG.COVER_HEIGHT
    local hits = 0
    for i = 1, #CONFIG.COVER_SAMPLES do
        local s = CONFIG.COVER_SAMPLES[i]
        local hit = {}
        local ok, res = pcall(function()
            return lib:LineTraceSingle(player,
                { X = l.X + s[1], Y = l.Y + s[2], Z = startZ },
                { X = l.X + s[1], Y = l.Y + s[2], Z = endZ },
                0, false, { player }, 0, hit, true,
                { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
        end)
        if ok and res then hits = hits + 1 end
    end
    S.coverHits = hits
    if hits >= CONFIG.COVER_MIN_HITS then
        S.covered = true
    elseif hits <= 1 then
        S.covered = false
    end
    return S.covered
end

---------------------------------------------------------------------------
-- Chuva (Niagara do jogo) e raios (BP_Lightning_Local_C)
---------------------------------------------------------------------------
local function destroyRain()
    local c = S.rainComp
    S.rainComp = nil
    S.covered, S.coverHits, S.indoor = false, 0, false
    if valid(c) then pcall(function() c:K2_DestroyComponent(c) end) end
end

local function updateRain(player)
    local want = S.w.rain >= CONFIG.RAIN_MIN
    local c = S.rainComp
    if not want then
        if c ~= nil then destroyRain() end
        return
    end
    -- Componente de outro pawn (troca de personagem/mundo): recria.
    if c ~= nil then
        local okOwner, owner = pcall(function() return valid(c) and c:GetOwner() or nil end)
        if not (okOwner and valid(owner) and addrOf(owner) == addrOf(player)) then destroyRain(); c = nil end
    end
    if c == nil then
        local ns = asset("Rain")
        local fl = findStatic("/Script/Niagara.Default__NiagaraFunctionLibrary")
        local root = nil
        pcall(function() root = player.RootComponent end)
        if not (ns and fl and valid(root)) then return end
        local ok, comp = pcall(function()
            return fl:SpawnSystemAttached(ns, root, FName("None"), { X = 0, Y = 0, Z = 0 },
                { Pitch = 0, Yaw = 0, Roll = 0 }, 0, false, true, 0, false)
        end)
        if ok and valid(comp) then
            S.rainComp = comp
            c = comp
            log("chuva ligada")
        else
            return
        end
    end
    -- Interiores e teto/toldo: esconde. O subsistema do céu cobre interiores fechados;
    -- os traces cobrem marquises/varandas abertas que IsIndoor não conhece.
    local indoor, covered = false, false
    pcall(function()
        local l = player:K2_GetActorLocation()
        indoor = cache.tod:IsIndoor({ X = l.X, Y = l.Y, Z = l.Z }) == true
        if indoor then
            S.covered, S.coverHits = false, 0
        else
            covered = updateCover(player, l)
        end
    end)
    S.indoor = indoor
    pcall(function() if valid(c) then c:SetVisibility(not (indoor or covered), false) end end)
end

local LIGHTNING_TAG = "MafiaWorld"
local function destroyLightning()
    local l = S.lightning
    S.lightning = nil
    if alive(l) then pcall(function() l:K2_DestroyActor() end) end
end

-- Raios deixados por uma carga anterior (por tag, uma vez por mundo).
local function cleanupLeftovers(world)
    local cls = assets.Lightning
    local gs = UEHelpers.GetGameplayStatics()
    if not (valid(cls) and valid(gs) and valid(world)) then return end
    local out = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, out) end) then return end
    local keep = addrOf(S.lightning)
    for i = 1, #out do
        local okGet, act = pcall(function() return out[i]:get() end)
        if okGet and alive(act) and addrOf(act) ~= keep then
            local okTag, has = pcall(function() return act:ActorHasTag(FName(LIGHTNING_TAG)) end)
            if okTag and has then pcall(function() act:K2_DestroyActor() end) end
        end
    end
end

---------------------------------------------------------------------------
-- Trovão (Wwise). O Ak Event do BP_Lightning_Local_C vem vazio: o mod posta o evento.
-- Eventos reais do jogo: MS_Thunder_Roll_Outdoor_01 / MS_Thunder_Roll_Indoor_01.
---------------------------------------------------------------------------
local function akLibrary()
    return findStatic("/Script/AkAudio.Default__AkGameplayStatics")
end

local function postThunder(loc, dist, indoor, delay)
    if not CONFIG.THUNDER_ENABLED then return false end
    local lib, world = akLibrary(), UEHelpers.GetWorld()
    local ev = asset(indoor and "ThunderIndoor" or "ThunderOutdoor")
    if not (valid(lib) and valid(world) and valid(ev)) then
        S.lastThunder = { t = now(), dist = dist, indoor = indoor, delay = delay, ok = false }
        return false
    end
    local rot = { Pitch = 0, Yaw = 0, Roll = 0 }
    local at = { X = loc.X, Y = loc.Y, Z = loc.Z }
    local method = "PostEventAtLocation"
    local ok, id = pcall(function() return lib:PostEventAtLocation(ev, at, rot, world) end)
    if not ok then
        method = "SpawnAkComponentAtLocation"
        ok, id = pcall(function() return lib:SpawnAkComponentAtLocation(world, ev, at, rot, true, "", true) end)
    end
    S.lastThunder = { t = now(), dist = dist, indoor = indoor, delay = delay, method = method,
        ok = ok == true, id = (ok and type(id) == "number" and id > 0) and id or nil }
    return ok == true
end

-- Cancela trovões agendados. LoopInGameThreadWithDelay é repetitivo (precisa de
-- CancelDelayedAction); usamos ExecuteInGameThreadWithDelay (one-shot) e guardamos os handles.
local function cancelPendingThunders()
    _G.MafiaWorld_thunderGen = {}
    local hs = rawget(_G, "MafiaWorld_thunderHandles")
    if type(hs) == "table" then
        for i = 1, #hs do pcall(CancelDelayedAction, hs[i]) end
    end
    _G.MafiaWorld_thunderHandles = {}
end

-- Agenda o trovão com atraso = distância / 343 m/s (0,15-0,6 s). Geração invalida
-- callbacks pendentes quando o mod solta o céu/desliga.
local function scheduleThunder(loc, dist, indoor)
    if not (CONFIG.THUNDER_ENABLED and S.enabled) then return nil end
    local delay = clamp(dist / CONFIG.THUNDER_SPEED_CM_S, CONFIG.THUNDER_DELAY[1], CONFIG.THUNDER_DELAY[2])
    local gen = rawget(_G, "MafiaWorld_thunderGen")
    if type(gen) ~= "table" then gen = {}; _G.MafiaWorld_thunderGen = gen end
    local hs = rawget(_G, "MafiaWorld_thunderHandles")
    if type(hs) ~= "table" then hs = {}; _G.MafiaWorld_thunderHandles = hs end
    -- pods os handles já disparados (evita lista crescendo a cada raio)
    local active = {}
    for i = 1, #hs do
        local okA, on = pcall(IsDelayedActionActive, hs[i])
        if okA and on then active[#active + 1] = hs[i] end
    end
    hs = active
    _G.MafiaWorld_thunderHandles = hs
    local at = { X = loc.X, Y = loc.Y, Z = loc.Z }
    local ok = pcall(function()
        local h = ExecuteInGameThreadWithDelay(math.floor(delay * 1000), function()
            if rawget(_G, "MafiaWorld_thunderGen") ~= gen then return end
            if S.enabled then postThunder(at, dist, indoor, delay) end
        end)
        if h ~= nil then hs[#hs + 1] = h end
    end)
    if not ok then postThunder(at, dist, indoor, delay) end
    return delay
end

local function strike(player, t)
    destroyLightning()
    local cls = asset("Lightning")
    local world = UEHelpers.GetWorld()
    if not (cls and valid(world)) then return end
    local okL, l = pcall(function() return player:K2_GetActorLocation() end)
    if not okL then return end
    local ang = math.random() * 2 * math.pi
    local dist = rand(CONFIG.STRIKE_DIST[1], CONFIG.STRIKE_DIST[2])
    local loc = { X = l.X + math.cos(ang) * dist, Y = l.Y + math.sin(ang) * dist,
        Z = l.Z + rand(CONFIG.STRIKE_HEIGHT[1], CONFIG.STRIKE_HEIGHT[2]) }
    local ok, act = pcall(function() return world:SpawnActor(cls, loc, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
    if not (ok and alive(act)) then return end
    pcall(function() local tags = act.Tags; tags[#tags + 1] = FName(LIGHTNING_TAG) end)
    S.lightning = act
    try("LightningStrike", function() act:LightningStrike() end)
    -- Trovão depois do clarão: som percorre a distância real (horizontal + altura).
    local dz = loc.Z - l.Z
    local dist3 = math.sqrt(dist * dist + dz * dz)
    local indoor = false
    pcall(function()
        local pl = player:K2_GetActorLocation()
        indoor = cache.tod:IsIndoor({ X = pl.X, Y = pl.Y, Z = pl.Z }) == true
    end)
    S.lastStrikeDist = dist3
    scheduleThunder(loc, dist3, indoor)
end

local function updateLightning(player, t)
    if S.w.storm < CONFIG.STRIKE_MIN then
        if S.lightning ~= nil and t >= S.nextStrikeAt then destroyLightning() end
        return
    end
    if t >= S.nextStrikeAt then
        strike(player, t)
        S.nextStrikeAt = t + rand(CONFIG.STRIKE_EVERY[1], CONFIG.STRIKE_EVERY[2])
    end
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
---------------------------------------------------------------------------
-- Luzes da cidade à noite (pedido 2026-11-27)
---------------------------------------------------------------------------
-- Os BP_Light_* (postes, paredes, teto, óleo, velas) são Blueprint com componentes
-- PointLight/SpotLight e propriedades GlowIntensity/EmissiveMultiplier. O jogo os deixa nos
-- mesmos valores de dia; o mod realça no fim da tarde/noite e em mau tempo, e restaura de dia.
-- Os BP_LocationState_Lights (casas/interiores) expõem StartState/StopState e um mapa
-- LightStates com os estados 1/0. Nada de FindAllOf: GetAllActorsOfClass(Actor) uma vez por
-- CITY_LIGHTS_RESCAN.
local function cityLightsWanted(hour, weather)
    if CONFIG.CITY_LIGHTS_ENABLED ~= true then return false end
    local h = tonumber(hour)
    if not h then return false end
    if h >= CONFIG.CITY_LIGHTS_FROM_HOUR or h < CONFIG.CITY_LIGHTS_UNTIL_HOUR then return true end
    if CONFIG.CITY_LIGHTS_BAD_WEATHER
        and (weather == "rain" or weather == "storm" or weather == "fog") then
        return true
    end
    return false
end

local function readNum(o, field)
    local ok, v = pcall(function() return o[field] end)
    if ok and type(v) == "number" then return v end
    return nil
end

local function lightComponents(a)
    local list, seen = {}, {}
    local function add(o)
        if valid(o) then
            local ad = addrOf(o)
            if ad and not seen[ad] then
                seen[ad] = true
                local i = readNum(o, "Intensity")
                if i ~= nil then list[#list + 1] = { o = o, i = i } end
            end
        end
    end
    pcall(function() add(a.PointLightKeyComponent) end)
    pcall(function() add(a.SpotLightKeyComponent) end)
    pcall(function() add(a.PointLightCoreComponent) end)
    pcall(function() add(a.SpotLightCoreComponent) end)
    for _, path in ipairs({
        "/Script/Engine.PointLightComponent",
        "/Script/Engine.SpotLightComponent",
        "/Script/Engine.RectLightComponent",
    }) do
        local cls = findStatic(path)
        if cls then
            local ok, c = pcall(function() return a:GetComponentByClass(cls) end)
            if ok then add(c) end
        end
    end
    return list
end

local function scanCityLights()
    local world = UEHelpers.GetWorld()
    local gs = UEHelpers.GetGameplayStatics()
    local actorCls = findStatic("/Script/Engine.Actor")
    if not (valid(world) and valid(gs) and actorCls) then return end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsOfClass(world, actorCls, out) end)
    if not ok then return end
    local lightKeep, locKeep = {}, {}
    for _, e in ipairs(out) do
        local a = (type(e) == "userdata" and e.get) and e:get() or e
        if alive(a) then
            local cn = "?"
            pcall(function() cn = a:GetClass():GetFName():ToString() end)
            local ad = addrOf(a)
            if ad then
                local inside = false
                for _, pat in ipairs(CONFIG.CITY_LIGHT_SKIP) do
                    if cn:find(pat, 1, true) then inside = true break end
                end
                if inside then
                    -- luz de interior: fica com o jogo/MafiaInteriors
                elseif cn:find("BP_Light_", 1, true) == 1
                    or cn:find("BP_StandingLamp_", 1, true) == 1
                    or cn:find("BP_StreetLamp", 1, true) == 1 then
                    local nm = nameOf(a)
                    local rec = S.cityLightRecs[ad]
                    if rec == nil or rec.name ~= nm then
                        rec = { a = a, name = nm, comps = lightComponents(a),
                            glow = readNum(a, "GlowIntensity"),
                            emissive = readNum(a, "EmissiveMultiplier"),
                            lamp = readNum(a, "LampMultiplier") }
                        S.cityLightRecs[ad] = rec
                    else
                        rec.a = a -- mesmo endereço e nome: relê o objeto
                    end
                    lightKeep[ad] = true
                elseif cn == "BP_LocationState_Lights_C" and CONFIG.CITY_LOCATION_STATES == true then
                    local nm = nameOf(a)
                    local rec = S.cityLocRecs[ad]
                    if rec == nil or rec.name ~= nm then
                        rec = { a = a, name = nm, lastOn = nil, at = 0 }
                        S.cityLocRecs[ad] = rec
                    else
                        rec.a = a
                    end
                    locKeep[ad] = true
                end
            end
        end
    end
    for ad in pairs(S.cityLightRecs) do if not lightKeep[ad] then S.cityLightRecs[ad] = nil end end
    for ad in pairs(S.cityLocRecs) do if not locKeep[ad] then S.cityLocRecs[ad] = nil end end
end

local function restoreCityLights()
    for _, rec in pairs(S.cityLightRecs) do
        if alive(rec.a) then
            for _, c in ipairs(rec.comps) do
                if valid(c.o) then pcall(function() c.o.Intensity = c.i end) end
            end
            if rec.glow ~= nil then pcall(function() rec.a.GlowIntensity = rec.glow end) end
            if rec.emissive ~= nil then pcall(function() rec.a.EmissiveMultiplier = rec.emissive end) end
            if rec.lamp ~= nil then pcall(function() rec.a.LampMultiplier = rec.lamp end) end
        end
    end
    for _, rec in pairs(S.cityLocRecs) do
        -- Só para o estado que o mod iniciou: não desliga um estado que já era do jogo.
        if rec.lastOn == true and alive(rec.a) then pcall(function() rec.a:StopState() end) end
        rec.lastOn, rec.at = false, now()
    end
    S.cityLightsOn, S.cityLightsAt = false, now()
end

local function applyCityLights(on, t)
    if not on then
        restoreCityLights()
        return
    end
    local nLights, nLocs = 0, 0
    for _, rec in pairs(S.cityLightRecs) do
        if alive(rec.a) then
            nLights = nLights + 1
            for _, c in ipairs(rec.comps) do
                if valid(c.o) and c.i > 0.001 then
                    local ni = c.i * CONFIG.CITY_LIGHT_INTENSITY_MULT
                    if ni < CONFIG.CITY_LIGHT_INTENSITY_MIN then ni = CONFIG.CITY_LIGHT_INTENSITY_MIN end
                    pcall(function() c.o.Intensity = ni end)
                    pcall(function() c.o.bAffectsWorld = true end)
                    pcall(function() c.o:SetVisibility(true, true) end)
                end
            end
            if rec.glow ~= nil then
                local g = rec.glow * CONFIG.CITY_GLOW_MULT
                if g < CONFIG.CITY_GLOW_MIN then g = CONFIG.CITY_GLOW_MIN end
                pcall(function() rec.a.GlowIntensity = g end)
            end
            if rec.emissive ~= nil then
                local em = rec.emissive * CONFIG.CITY_EMISSIVE_MULT
                if em < CONFIG.CITY_EMISSIVE_MIN then em = CONFIG.CITY_EMISSIVE_MIN end
                pcall(function() rec.a.EmissiveMultiplier = em end)
            end
            if rec.lamp ~= nil then
                pcall(function() rec.a.LampMultiplier = rec.lamp * CONFIG.CITY_LAMP_MULT end)
            end
        end
    end
    for _, rec in pairs(S.cityLocRecs) do
        if alive(rec.a) then
            nLocs = nLocs + 1
            if rec.lastOn ~= true or (t - (rec.at or 0)) >= 60 then
                pcall(function() rec.a:StartState() end)
                rec.lastOn, rec.at = true, t
            end
        end
    end
    local changed = S.cityLightsOn ~= true
    S.cityLightsOn, S.cityLightsAt = true, t
    if changed then
        log(string.format("luzes da cidade ligadas (%d luzes, %d locais)", nLights, nLocs))
    end
end

local function updateCityLights(t)
    if CONFIG.CITY_LIGHTS_ENABLED ~= true and S.cityLightsOn ~= true then return end
    if inMission() then
        if S.cityLightsOn == true then restoreCityLights() end
        return
    end
    local want = cityLightsWanted(S.hour, S.weather)
    if want then
        -- Varredura só quando há luz para acender: GetAllActorsOfClass(Actor) custa ~60 ms
        -- no mundo carregado; de dia/limpo não há por que pagar isso a cada 15 s.
        if (t - (S.cityRescanAt or 0)) >= CONFIG.CITY_LIGHTS_RESCAN then
            S.cityRescanAt = t
            scanCityLights()
        end
        if S.cityLightsOn ~= true or (t - (S.cityLightsAt or 0)) >= CONFIG.CITY_LIGHTS_INTERVAL then
            applyCityLights(true, t)
        end
    elseif S.cityLightsOn == true then
        applyCityLights(false, t)
    end
end

local function release(reason)
    if S.cityLightsOn == true then restoreCityLights() end
    destroyRain()
    destroyLightning()
    cancelPendingThunders()
    restoreGroundWetness()
    local dried = dryVehicles()
    if dried > 0 then log("carros secos: " .. dried) end
    restoreSlots()
    S.applied = false
    S.pausedReason = reason
end

-- Hora e clima a partir do céu atual (início, ou mudança feita pelo relógio de sol do jogo).
local function syncFromSky(a, curPath)
    local n = presetNameFromPath(curPath)
    local h = n and CONFIG.PRESET_HOURS[n] or nil
    if not h or (n == SLOT_TARGET and S.hour) then
        local ok, c = pcall(function() local ct = a.ParametersCurrent.ClockTime; return ct.Hours + ct.Minutes / 60 end)
        h = (ok and type(c) == "number") and c or 13
    end
    S.hour = h % 24
    if n == "Storm" then
        S.weather = "storm"; S.w = { cloud = 1, rain = 1, storm = 1, fog = 0 }
    elseif n == "Fog" then
        S.weather = "fog"; S.w = { cloud = 0, rain = 0, storm = 0, fog = 1 }
    end
    local d = weatherDuration(S.weather) or CONFIG.WEATHER_DURATION.clear
    S.weatherUntil = now() + rand(d[1], d[2])
    log(string.format("sincronizado com o céu (%s): %s, clima %s", tostring(n or curPath), fmtHour(S.hour), S.weather))
end

local function tick()
    local t = now()
    local dt = S.lastT and (t - S.lastT) or 0
    S.lastT = t
    if dt < 0 or dt > 5 then dt = 0 end -- troca de mapa, carregamento

    if not S.enabled then return end
    local player = UEHelpers.GetPlayer()
    if not valid(player) then return end
    local prevWorld = cache.world
    if not refreshWorldCache() then return end
    if cache.world ~= prevWorld then
        -- Mundo novo: tudo que era do mundo anterior é esquecido sem ser tocado.
        S.rainComp, S.lightning, S.applied, S.worldAddr = nil, nil, false, cache.world
        S.nextSegmentAt = t + 3
        S.wetVehicles, S.wetSet, S.nextVehicleAt = {}, {}, 0
        S.groundWet, S.mpcOriginal = nil, nil
        S.covered, S.coverHits, S.indoor = false, 0, false
        S.vehiclesWetLogged = nil
        -- Luzes da cidade: os atores do mundo anterior foram destruídos; esquece sem tocar.
        S.cityLightRecs, S.cityLocRecs = {}, {}
        S.cityLightsOn, S.cityLightsAt, S.cityRescanAt = nil, 0, 0
        invalidateSlotSofts() -- soft ptrs eram do BP_TOD do mundo anterior
        cancelPendingThunders()
        cleanupLeftovers(UEHelpers.GetWorld())
    end
    -- Pawn novo (morte/respawn recarrega o céu padrão do Free Ride): o relógio do mod continua,
    -- sem adotar o preset de respawn como "mudança feita pelo jogador".
    local paddr = addrOf(player)
    if S.pawnAddr ~= paddr then
        S.pawnAddr = paddr
        S.applied = false
        S.rainComp = nil -- o componente morreu com o pawn antigo; não é tocado
        S.nextSegmentAt = math.min(S.nextSegmentAt, t + 2)
    end
    local a = todActor()
    if not a then return end

    if inMission() and not CONFIG.MISSIONS_ENABLED then
        if S.pausedReason ~= "missão" then release("missão"); log("pausado: missão/job ativo") end
        return
    end
    if S.pausedReason then log("retomado (" .. S.pausedReason .. " terminou)"); S.pausedReason = nil end

    if S.hour == nil then syncFromSky(a, currentPresetPath(a)) end

    -- Relógio
    local daySeconds = math.max(60, CONFIG.DAY_MINUTES * 60)
    S.hour = (S.hour + dt * 24 / daySeconds) % 24
    updateWeather(t, dt)
    updateRain(player)
    updateGroundWetness()
    updateVehicleWetness(player, t)
    updateLightning(player, t)
    updateCityLights(t)

    if t < S.nextSegmentAt then return end
    -- Transição que não é do mod em andamento (relógio de sol, script do jogo): espera.
    local okP, playing = pcall(function()
        local tl = a.TimelineTransition
        return valid(tl) and tl:IsPlaying()
    end)
    if okP and playing and t > S.ourEndAt + 0.5 then
        -- Uma linha por transição externa: qual preset o jogo pôs e se a camada Foreground
        -- (a "nuvem" na câmera) está na tela. Evidência para o bug do teleporte pelo mapa.
        if not S.extTransitionLogged then
            S.extTransitionLogged = true
            local fgOp, fgImg = "?", "?"
            pcall(function()
                local w = a.ParametersCurrent.Weather
                fgOp = string.format("%.2f", w.ForegroundOpacity)
                local img = w.ImageForeground
                fgImg = valid(img) and img:GetFName():ToString() or "nil"
            end)
            log(string.format("transição do jogo em andamento: preset %s, Foreground %s (%s); aguardando",
                tostring(presetNameFromPath(currentPresetPath(a))), fgOp, fgImg))
        end
        S.nextSegmentAt = t + 1
        return
    end
    S.extTransitionLogged = nil
    local curPath = currentPresetPath(a)
    if S.applied and curPath and curPath ~= SLOT_TARGET_PATH then
        syncFromSky(a, curPath) -- alguém trocou o céu: o relógio segue da hora escolhida
    end
    local seg = CONFIG.SEGMENT_S
    local dur = seg * CONFIG.TRANSITION_FILL
    local hTarget = (S.hour + dur * 24 / daySeconds) % 24
    if applySegment(a, hTarget, dur) then
        S.applied = true
        S.ourEndAt = t + dur
    end
    S.nextSegmentAt = t + seg
end

local function safeTick()
    local ok, err = pcall(tick)
    if not ok then log("ERRO no tick: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- API, configuração e menu
---------------------------------------------------------------------------
local function status()
    local a = todActor()
    local sky = "?"
    if a then
        pcall(function()
            local pc = a.ParametersCurrent
            sky = string.format("céu %02d:%02d sol alt %.1f az %.0f int %.2f névoa %.4f relâmpagos %s preset %s",
                pc.ClockTime.Hours, pc.ClockTime.Minutes, pc.Light.DirectionalLightAltitude,
                pc.Light.DirectionalLightAzimuth, pc.Light.DirectionalLightIntensity,
                pc.Atmosphere.HeightFogDensity, tostring(pc.Weather.BackgroundLightnings),
                tostring(presetNameFromPath(currentPresetPath(a))))
        end)
    end
    local wetN = 0
    for i = 1, #S.wetVehicles do
        if valid(S.wetVehicles[i].obj) then wetN = wetN + 1 end
    end
    local th = S.lastThunder
    local thStr = "-"
    if type(th) == "table" then
        thStr = string.format("%s%s %.2fs", th.ok and "ok" or "erro", th.indoor and "/in" or "/out", th.delay or 0)
        if th.id then thStr = thStr .. "#" .. tostring(th.id) end
    end
    local rainVis = "?"
    if valid(S.rainComp) then
        local okv, vv = pcall(function() return S.rainComp:IsVisible() end)
        if okv then rainVis = tostring(vv) end
    end
    return string.format("hora %s (%s) clima %s [nuvem %.2f chuva %.2f tempestade %.2f névoa %.2f] chuvaFX %s vis %s toldo %s(%d)/%s chão %.2f carros %d trovão %s raio %s | %s%s",
        S.hour and fmtHour(S.hour) or "--:--", S.hour and phaseName(S.hour) or "?", S.weather,
        S.w.cloud, S.w.rain, S.w.storm, S.w.fog, tostring(valid(S.rainComp)), rainVis,
        tostring(S.covered), S.coverHits or 0, tostring(S.indoor),
        S.groundWet or 0, wetN, thStr, tostring(alive(S.lightning)),
        sky, S.pausedReason and (" | pausado: " .. S.pausedReason) or "")
end

local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then release("desligado") else S.pausedReason = nil; S.nextSegmentAt = 0 end
end

-- Lê o estado inicial do config.ini (MafiaFreeRide), se existir.
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local id = CONFIG.MODULE_ID
        S.enabled = bus.getSetting(id, "enabled", true) == true
        CONFIG.DAY_MINUTES = bus.getSetting(id, "day_minutes", CONFIG.DAY_MINUTES)
        CONFIG.WEATHER_ENABLED = bus.getSetting(id, "weather", CONFIG.WEATHER_ENABLED) == true
        CONFIG.RAIN_MORE = bus.getSetting(id, "rain_more", CONFIG.RAIN_MORE) == true
        CONFIG.MISSIONS_ENABLED = bus.getSetting(id, "missions", CONFIG.MISSIONS_ENABLED) == true
        CONFIG.GROUND_WET_ENABLED = bus.getSetting(id, "ground_wet", CONFIG.GROUND_WET_ENABLED) == true
        CONFIG.VEHICLE_WET_ENABLED = bus.getSetting(id, "vehicle_wet", CONFIG.VEHICLE_WET_ENABLED) == true
        CONFIG.COVER_ENABLED = bus.getSetting(id, "cover", CONFIG.COVER_ENABLED) == true
        CONFIG.THUNDER_ENABLED = bus.getSetting(id, "thunder", CONFIG.THUNDER_ENABLED) == true
        CONFIG.CITY_LIGHTS_ENABLED = bus.getSetting(id, "city_lights", CONFIG.CITY_LIGHTS_ENABLED) == true
        local fm = bus.getSetting(id, "fog_mode", CONFIG.FOG_MODE)
        if fm == "off" or fm == "leve" or fm == "normal" then CONFIG.FOG_MODE = fm end
    end
end

_G.MafiaWorld = {
    State = S,
    Config = CONFIG,
    Status = status,
    Tick = safeTick,
    SetEnabled = setEnabled,
    -- Só para teste pela ponte (não mexem no céu da tela).
    Internals = { compose = compose, presetValues = presetValues, asset = asset, backupOf = backupOf,
        restoreSlots = restoreSlots, refreshWorldCache = refreshWorldCache, todActor = todActor,
        setGroundWetness = setGroundWetness, restoreGroundWetness = restoreGroundWetness,
        updateGroundWetness = updateGroundWetness, updateVehicleWetness = updateVehicleWetness,
        dryVehicles = dryVehicles, updateCover = updateCover, applySegment = applySegment,
        postThunder = postThunder, scheduleThunder = scheduleThunder,
        cancelPendingThunders = cancelPendingThunders,
        cityLightsWanted = cityLightsWanted, scanCityLights = scanCityLights,
        applyCityLights = applyCityLights, restoreCityLights = restoreCityLights },
    -- Pula para a hora h (0..24) na próxima transição.
    -- applied=false: a próxima transição não confunde a hora pedida com "o céu mudou por fora".
    SetHour = function(h) S.hour = (tonumber(h) or 12) % 24; S.applied = false; S.nextSegmentAt = 0 end,
    -- Força um estado de clima ("clear", "cloudy", "rain", "storm", "fog"); os pesos fazem fade.
    SetWeather = function(name) local ok = setWeatherState(name, now()); S.nextSegmentAt = 0; return ok end,
    -- Diagnóstico (somente leitura): estado das luzes da cidade.
    CityLightsInfo = function()
        local nL, nLoc = 0, 0
        for _, rec in pairs(S.cityLightRecs) do if alive(rec.a) then nL = nL + 1 end end
        for _, rec in pairs(S.cityLocRecs) do if alive(rec.a) then nLoc = nLoc + 1 end end
        return { enabled = CONFIG.CITY_LIGHTS_ENABLED == true, on = S.cityLightsOn == true,
            lights = nL, locations = nLoc, hour = S.hour, weather = S.weather }
    end,
    Shutdown = function()
        _G.MafiaWorld_loopGen = {}
        if _G.MafiaWorld_loop then pcall(CancelDelayedAction, _G.MafiaWorld_loop) end
        _G.MafiaWorld_loop = nil
        release("desligado")
        log("encerrado")
    end,
}

do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function" then
        bus.registerModule({
            id = CONFIG.MODULE_ID,
            name = T("Tempo e clima", "Time and weather"),
            isEnabled = function() return S.enabled end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "day_minutes", name = T("Duração do dia", "Day length"), kind = "choice", values = { 24, 48, 96 },
                    labels = { [24] = "24 min", [48] = "48 min", [96] = "96 min" },
                    get = function() return CONFIG.DAY_MINUTES end,
                    set = function(v)
                        local n = tonumber(v)
                        if not n or n < 1 then error("duração inválida: " .. tostring(v)) end
                        CONFIG.DAY_MINUTES = n
                    end,
                },
                {
                    id = "weather", name = T("Clima dinâmico", "Dynamic weather"), kind = "bool",
                    get = function() return CONFIG.WEATHER_ENABLED end,
                    set = function(v)
                        CONFIG.WEATHER_ENABLED = v == true
                        if not CONFIG.WEATHER_ENABLED then
                            -- Desligou: solta o clima na hora (o TransitionTOD suaviza na tela).
                            S.weather = "clear"
                            S.w = { cloud = 0, rain = 0, storm = 0, fog = 0 }
                        end
                        S.nextSegmentAt = 0 -- aplica no próximo tick, sem esperar o segmento
                    end,
                },
                {
                    id = "rain_more", name = T("Chuva mais frequente", "More frequent rain"), kind = "bool",
                    get = function() return CONFIG.RAIN_MORE end,
                    set = function(v) CONFIG.RAIN_MORE = v == true end,
                },
                {
                    id = "fog_mode", name = T("Neblina", "Fog"), kind = "choice",
                    values = { "off", "leve", "normal" },
                    labels = { off = T("desligada", "off"), leve = T("leve", "light"), normal = T("normal", "normal") },
                    get = function() return CONFIG.FOG_MODE end,
                    set = function(v)
                        if v ~= "off" and v ~= "leve" and v ~= "normal" then return end
                        CONFIG.FOG_MODE = v
                        if v == "off" then
                            S.w.fog = 0
                            if S.weather == "fog" then setWeatherState("clear", now()) end
                        end
                        S.nextSegmentAt = 0 -- aplica no próximo tick, sem esperar o segmento
                    end,
                },
                {
                    id = "city_lights", name = T("Luzes da cidade à noite", "City lights at night"), kind = "bool",
                    get = function() return CONFIG.CITY_LIGHTS_ENABLED == true end,
                    set = function(v)
                        CONFIG.CITY_LIGHTS_ENABLED = v == true
                        S.cityLightsOn, S.cityRescanAt = nil, 0
                        if not CONFIG.CITY_LIGHTS_ENABLED then restoreCityLights() end
                    end,
                },
                {
                    id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                    get = function() return CONFIG.MISSIONS_ENABLED end,
                    set = function(v) CONFIG.MISSIONS_ENABLED = v == true end,
                },
                {
                    id = "ground_wet", name = T("Chão molhado", "Wet ground"), kind = "bool",
                    get = function() return CONFIG.GROUND_WET_ENABLED end,
                    set = function(v) CONFIG.GROUND_WET_ENABLED = v == true; S.nextSegmentAt = 0 end,
                },
                {
                    id = "vehicle_wet", name = T("Carros molhados", "Wet cars"), kind = "bool",
                    get = function() return CONFIG.VEHICLE_WET_ENABLED end,
                    set = function(v) CONFIG.VEHICLE_WET_ENABLED = v == true end,
                },
                {
                    id = "cover", name = T("Chuva sob toldos", "Rain under awnings"), kind = "bool",
                    get = function() return CONFIG.COVER_ENABLED end,
                    set = function(v) CONFIG.COVER_ENABLED = v == true; S.nextSegmentAt = 0 end,
                },
                {
                    id = "thunder", name = T("Trovão", "Thunder"), kind = "bool",
                    get = function() return CONFIG.THUNDER_ENABLED end,
                    set = function(v) CONFIG.THUNDER_ENABLED = v == true end,
                },
            },
        })
    end
end

-- Um loop só: cancela o da carga anterior (recarga segura).
if not _G.MafiaWorld_TEST_MODE then
    if _G.MafiaWorld_loop then pcall(CancelDelayedAction, _G.MafiaWorld_loop) end
    local gen = {}
    _G.MafiaWorld_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(math.max(1000, CONFIG.TICK_MS), function()
        if _G.MafiaWorld_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.MafiaWorld_loop = handle
end

log(string.format("carregado: %s, dia de %d min, clima %s (menu F12)",
    S.enabled and "ligado" or "desligado", CONFIG.DAY_MINUTES, CONFIG.WEATHER_ENABLED and "dinâmico" or "fixo"))
