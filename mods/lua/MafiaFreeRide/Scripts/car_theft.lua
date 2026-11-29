-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaCarTheft/Scripts/main.lua. Não editar.
-- MafiaCarTheft: entrar em qualquer carro e roubar carros com motorista NPC (Free Ride).
--
-- Fluxo ao apertar a tecla de interação perto de um carro (AH13Vehicle) com a câmera mirando nele:
--   1. Carro sem motorista (vazio): o mod NÃO faz nada e NÃO cria job. Entrada, saída e prompt
--      são do jogo nativo, inclusive quando o jogador já está dentro e aperta E para sair.
--      Nesse caso o mod não destrava, não solta do tráfego, não protege e não dispara entrada.
--   2. Carro com motorista NPC: freia, tira o NPC com UNeroVehicleDismountAsyncAction
--      (fallback: UH13SeatsComponent:ExitSeatAndTeleportOut), põe o NPC em pânico,
--      destrava e libera o carro para o E do jogador.
--   3. Motorista morto no banco: o dismount nativo não tira o corpo (verificado ao vivo) e o
--      teleporte seco parece o corpo "deslizando" para fora. O mod toca a animação nativa mais
--      próxima de puxar no jogador, solta o corpo do banco depois dela e zera a velocidade
--      horizontal do ragdoll na porta (CONFIG.DEAD_DRIVER_*).
--   O mod NUNCA monta o jogador com MountCharacterOnVehicle (deixa-o caído, sem saída).
--   No início do roubo o carro é solto do MafiaTraffic (_G.MafiaTraffic.ReleaseVehicle), e ao
--   fim, com o jogador ao volante, freio e freio de mão são soltos.
-- Verificado ao vivo e limitações: notes/car-theft.md (no repositório)
--
-- Regra deste código: todo UObject é checado com isValid() antes de qualquer uso
-- (pcall não pega access violation), e nenhum struct é montado à mão: a FGameplayTag
-- vazia vem de uma propriedade do próprio jogo.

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
    -- Tecla de roubo/entrada. O UE4SS não consome a tecla: o jogo também a recebe.
    -- Com E (interação padrão), carros que o jogo já deixa usar são ignorados pelo mod.
    STEAL_KEY = Key.E,
    STEAL_MODIFIERS = {},
    -- Liga/desliga, modo e missões ficam no menu F12 do MafiaFreeRide (config.ini, seção
    -- car_theft: enabled, mode, missions). Os valores abaixo são só o padrão.
    MODULE_ID = "car_theft",
    START_ENABLED = true,

    -- "auto": Free Ride + missões (se MISSIONS_ENABLED) com as salvaguardas abaixo.
    -- "always": ignora o contexto de jogo (só para teste). "off": desligado.
    START_MODE = "auto",

    -- Política de missões (AGENT_BRIEF): fora do Free Ride, ou com uma atividade/job ativo,
    -- só carros comuns do mundo vivo (tag LivingWorld ou MafiaTraffic) e sem sinal de missão.
    MISSIONS_ENABLED = true,
    -- Tags de ator que marcam carro comum do mundo vivo (lista branca em missão).
    WORLD_VEHICLE_TAGS = { "LivingWorld", "MafiaTraffic" },
    -- No Free Ride sem job ativo, carros sem tag nenhuma também valem (ex.: BP_BoltModel1
    -- estacionado, roubado pelo usuário). Em missão nunca.
    FREE_RIDE_ALLOW_UNTAGGED = true,
    -- Qualquer tag de ator contendo um destes textos (sem diferenciar maiúsculas) => nunca agir.
    MISSION_TAG_SUBSTRINGS = { "mission", "quest", "objective", "story", "cine", "scripted",
        "job", "activity", "chase", "plot", "checkpoint", "nocarjack", "player" },
    -- Free Ride = tag de UH13MissionSubsystem:GetProgressionMode() contém este texto
    -- (ao vivo no Free Ride: "Progression.Mode.FreeRide"). Só leitura.
    FREE_RIDE_TAG_SUBSTRING = "FreeRide",
    FREE_RIDE_CACHE_S = 3,

    MAX_DISTANCE_CM = 450,          -- distância máxima do jogador ao carro
    -- O E só vira roubo se a câmera aponta para o carro: cosseno (no plano horizontal) entre a
    -- direção da câmera e o vetor câmera->carro. 0,7 = até ~45 graus. Evita sequestrar o E de
    -- outras interações (porta, NPC, item) com um carro qualquer por perto.
    LOOK_AT_MIN_COS = 0.7,
    MAX_STEAL_SPEED_CMS = 350,      -- acima disso (~12 km/h) não rouba
    SKIP_IF_GAME_HANDLES = true,    -- não interfere quando a interação nativa está disponível
    UNLOCK_VEHICLE_FLAGS = true,    -- BlockAllPlayerInteractions(false) antes de entrar
    -- Carro estacionado (sem motorista) com a entrada travada pelo jogo: o E destranca e o
    -- jogador aperta E de novo para a entrada nativa.
    UNLOCK_PARKED_CARS = true,
    -- true: dispara a interação nativa do prompt (mesma entrada do E). false: só libera o carro.
    AUTO_TRIGGER_NATIVE_ENTRY = true,
    -- Depois de tirar o motorista (assalto pelo E): NÃO entrar sozinho. O carro é liberado e o
    -- jogador aperta E na porta (decisão do usuário, 27/11).
    AUTO_ENTER_AFTER_ASSAULT = false,
    -- Auto-entrada de carro sem motorista só dentro da zona da porta (PlayerInInteractZone);
    -- sem a propriedade, usa a distância até InteractionVolumeEnterDriver.
    AUTO_TRIGGER_REQUIRE_DOOR_ZONE = true,
    AUTO_TRIGGER_MAX_DOOR_DISTANCE_CM = 120,
    ENTRY_READY_TIMEOUT_TICKS = 16, -- ~4 s esperando o prompt ficar disponível (jogador longe)
    -- E conflitante (E nativo Interactable_Enter + saque do MCC + roubo): depois de o prompt
    -- ficar pronto, espera esta carência antes de disparar a entrada, para o E segurado do jogo
    -- vencer (1 tick = 250 ms). Se o jogador sentar nesse meio, finishWithPlayerDriving assume.
    ENTRY_READY_GRACE_TICKS = 2,
    -- Sem entrada: o prazo é curto quando o jogador está longe, mas longo (>= 45 s) quando ele
    -- está a até ENTRY_NEAR_DISTANCE_CM do carro ou saqueando (_G.MCC_API.isLooting). Sempre
    -- limitado: o job não pode ficar preso para sempre.
    ENTRY_READY_TIMEOUT_NEAR_TICKS = 180, -- ~45 s
    ENTRY_NEAR_DISTANCE_CM = 1000,        -- ~10 m: "jogador perto" para não restaurar/devolver
    -- Proteção do carro no MafiaTraffic (registro por endereço; ver ProtectVehicle lá).
    PROTECT_JOB_SEC = 600,     -- roubo em andamento (não pode expirar no meio de um saque)
    PROTECT_PLAYER_SEC = 600,  -- jogador ao volante (prazo longo)
    PROTECT_GRACE_SEC = 60,    -- restauração/timeout: carência curta para o tráfego não levar já
    PLAY_DISMOUNT_ANIMATION = true, -- false = motorista teleporta para fora na hora
    -- Motorista morto no banco: o dismount nativo não tira o corpo (verificado ao vivo) e o
    -- teleporte seco parece o corpo "deslizando" para fora. Sequência nova: animação nativa mais
    -- próxima de puxar (saquear corpo; ver notes/animations.md), saída do banco depois dela e
    -- velocidade horizontal do ragdoll zerada na porta. A extração NUNCA depende da animação:
    -- asset ausente/falha cai na saída por tempo, sempre com deadline.
    DEAD_DRIVER_PULL_OUT = true,       -- false = comportamento antigo (ExitSeatAndTeleportOut na hora)
    DEAD_DRIVER_PULL_ANIMATION = true, -- toca a montage de saquear corpo no jogador durante o puxão
    DEAD_DRIVER_PULL_MIN_TICKS = 2,    -- ~0,5 s antes de soltar o corpo se a animação não tocar
    DEAD_DRIVER_PULL_ANIM_MAX_SECONDS = 0.8, -- teto do gesto (a montage tem 8,81 s; usamos o começo)
    DEAD_DRIVER_VELOCITY_ZERO_DELAY_MS = 700, -- 2ª tentativa: o ragdoll do MCC liga em ~0,5 s
    -- Opcional: apontar a arma para o motorista faz ele sair (o fluxo pedido é o E, abaixo).
    -- Padrão DESLIGADO para a mira normal (atirar num motorista) não virar roubo sozinha.
    AIM_STEAL = false,
    AIM_MAX_DISTANCE_CM = 1500,     -- 15 m: alcance do "arma apontada" (o E continua a 4,5 m)
    AIM_MAX_SPEED_CMS = 1500,       -- ~54 km/h: o motorista freia e sai; acima disso não dá
    AIM_LOOK_MIN_COS = 0.85,        -- ~32 graus: a mira precisa estar no carro
    AIM_COOLDOWN_S = 5,             -- por carro, entre duas tentativas
    AIM_LOOP_MS = 500,
    -- Arma apontada: espera o carro frear antes de disparar a saída nativa (a animação não
    -- completa com o carro andando). 150 cm/s ~ 5,4 km/h; timeout de 6 s.
    AIM_EXIT_MAX_SPEED_CMS = 150,
    AIM_STOP_TIMEOUT_TICKS = 24,
    -- No E de carro com motorista, saca a arma e mira no motorista antes de ele sair
    -- (sequência de assalto). Usa _G.MCC_API.drawWeaponAndAim quando o combate a civis está carregado.
    DRAW_WEAPON_ON_THEFT = true,
    -- Beat da arma/mira antes de parar o carro e tirar o motorista (1 tick = 250 ms; teto 6).
    -- O jogador nunca fica com input bloqueado: o timeout garante que uma ability que falhou
    -- não trava o roubo.
    AIM_MIN_BEAT_TICKS = 1,
    AIM_READY_TIMEOUT_TICKS = 6,
    POLL_MS = 250,
    DRIVER_EXIT_TIMEOUT_TICKS = 14, -- ~3,5 s; depois força ExitSeatAndTeleportOut
    DRIVER_EXIT_SETTLE_TICKS = 2,   -- ~0,5 s de acomodação depois de o banco esvaziar (teto +6)
    MOUNT_TIMEOUT_TICKS = 24,       -- ~6 s até IsPlayerInVehicle depois de disparar a entrada
    PANIC_RUN_AWAY = true,
    PANIC_DESPAWN_OUT_OF_SIGHT = true,
}

local TAG = "[MafiaCarTheft] "
local MOUNT_ACTION_CDO = "/Script/Nero.Default__NeroVehicleMountAsyncAction"
local DISMOUNT_ACTION_CDO = "/Script/Nero.Default__NeroVehicleDismountAsyncAction"
local INTERACTABLE_IN_RANGE = 3   -- EInteractableComponentState::InRange
local INTERACTABLE_BEST = 4       -- EInteractableComponentState::BestTarget

local function log(msg)
    print(TAG .. tostring(msg) .. "\n")
    if _G.CARTHEFT_TEST_MODE then -- a ponte lê este buffer
        _G.CARTHEFT_logbuf = _G.CARTHEFT_logbuf or {}
        table.insert(_G.CARTHEFT_logbuf, tostring(msg))
    end
end

-- Propriedade inexistente devolve um "TrivialObject" (userdata), não nil: só confie em
-- userdata que responde IsValid() == true.
local function isValid(obj)
    if type(obj) ~= "userdata" then return false end
    local ok, res = pcall(function() return obj:IsValid() end)
    return ok and res == true
end

-- Lê uma propriedade booleana; devolve nil se não existir ou não for booleana.
local function readBool(obj, prop)
    local ok, v = pcall(function() return obj[prop] end)
    if ok and type(v) == "boolean" then return v end
    return nil
end

local function try(context, fn, ...)
    local ok, res = pcall(fn, ...)
    if not ok then
        log("ERRO em " .. context .. ": " .. tostring(res))
    end
    return ok, res
end

-- Aviso nativo na tela (MafiaUI) quando disponível; a UI nunca faz o roubo falhar.
local function uiToast(msg, kind)
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Toast) == "function" then
        pcall(ui.Toast, msg, 3, kind or "info")
    end
end

-- Recusas comuns (carro rápido, carro protegido, input bloqueado) com cooldown: o E pode ser
-- apertado várias vezes e o UE4SS não consome a tecla. Sempre loga (em português); o aviso
-- na tela segue o idioma do jogo.
local feedbackAt = {}
local function feedback(kind, pt, en, cooldownS)
    local t = os.time()
    if feedbackAt[kind] and t - feedbackAt[kind] < (cooldownS or 5) then return end
    feedbackAt[kind] = t
    log(pt)
    uiToast(T(pt, en), "warn")
end

-- Mesmo conflito de E pode ser avaliado a cada 250 ms (e a tecla E chega repetida; o UE4SS não a
-- consome). Loga uma vez por motivo a cada cooldown, sem toast.
local conflictLogAt = {}
local function logOnce(kind, msg, cooldownS)
    local t = os.time()
    if conflictLogAt[kind] and t - conflictLogAt[kind] < (cooldownS or 5) then return end
    conflictLogAt[kind] = t
    log(msg)
end

local function name(obj)
    if not isValid(obj) then return "<inválido>" end
    local ok, n = pcall(function() return obj:GetFName():ToString() end)
    return ok and n or "<?>"
end

local function dist(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Endereço guardado no userdata: não lê a memória do objeto (serve para objetos que podem já
-- ter sido liberados, como os guardados no job entre ticks).
local function addrOf(obj)
    if obj == nil then return nil end
    local ok, a = pcall(function() return obj:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

-- Estado global (sobrevive a recarga do script). Recarregar no mesmo estado Lua cancela o
-- loop do job anterior antes de esquecê-lo (senão ficariam dois loops vivos).
-- Estado inicial do config.ini (menu F12): enabled=false => "off"; senão mode (auto|always).
local function setting(key, default)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local ok, v = pcall(bus.getSetting, CONFIG.MODULE_ID, key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end
do
    local mode = setting("mode", CONFIG.START_MODE)
    if mode ~= "auto" and mode ~= "always" then mode = "auto" end
    _G.CARTHEFT_activeMode = mode -- modo usado quando ligado
    _G.CARTHEFT_mode = setting("enabled", CONFIG.START_ENABLED) and mode or "off"
    CONFIG.MISSIONS_ENABLED = setting("missions", CONFIG.MISSIONS_ENABLED)
    CONFIG.AIM_STEAL = setting("aim_steal", CONFIG.AIM_STEAL)   -- opção do F12 (config.ini)
end
do
    local old = rawget(_G, "CARTHEFT_job")
    if type(old) == "table" and old.loop then pcall(CancelDelayedAction, old.loop) end
    _G.CARTHEFT_job = nil
end
local freeRideCache = { at = -math.huge, value = false }

---------------------------------------------------------------------------
-- Detecção de Free Ride (verificado ao vivo: "Progression.Mode.FreeRide")
---------------------------------------------------------------------------
-- Sem FindFirstOf/FindAllOf em código repetido (crash de 18:46 dentro do FindAllOf).
-- Classes e CDOs nativos (/Script/...): StaticFindObject UMA vez por caminho e cache para sempre.
-- Crash de 19:56: StaticFindObject do UE4SS cai no ObjectSearcherSlowInternal (ForEachUObject,
-- varre todos os objetos, como o FindAllOf) e leu um objeto meio destruído dentro de um loop.
-- Classes e CDOs nativos vivem o processo inteiro, então o cache é seguro e o código repetido
-- (tecla, tick do job) nunca mais chama StaticFindObject depois da 1ª vez.
local SUBSYSTEM_LIB_CDO = "/Script/Engine.Default__SubsystemBlueprintLibrary"
local MISSION_SUBSYSTEM_CLASS = "/Script/H13MissionSystem.H13MissionSubsystem"
local VEHICLE_CLASS = "/Script/H13Vehicles.H13Vehicle"
local CHARACTER_CLASS = "/Script/Engine.Character"

_G.CARTHEFT_staticCache = rawget(_G, "CARTHEFT_staticCache") or {}
local staticCache = _G.CARTHEFT_staticCache
local function findStatic(pathName)
    -- Só /Script (nativos, nunca coletados). Objetos de mundo ou assets /Game não entram no cache.
    if string.sub(pathName, 1, 8) ~= "/Script/" then
        local obj = StaticFindObject(pathName)
        if isValid(obj) then return obj end
        return nil
    end
    local cached = staticCache[pathName]
    if cached ~= nil then
        if cached ~= false and isValid(cached) then return cached end
        if cached == false then return nil end -- já procurado e não existe: não varre de novo
    end
    local obj = StaticFindObject(pathName)
    if isValid(obj) then
        staticCache[pathName] = obj
        return obj
    end
    staticCache[pathName] = false
    return nil
end

-- Referência cacheada por mundo. Se o mundo mudou (endereço), o cache é descartado sem ser
-- tocado e o subsistema é pedido de novo ao GetWorldSubsystem: o antigo morreu com o mundo.
local missionSubsystem, missionSubsystemWorld = nil, nil
local function getMissionSubsystem()
    local world = UEHelpers.GetWorld()
    if not isValid(world) then return nil end
    local waddr = addrOf(world)
    if missionSubsystem and missionSubsystemWorld == waddr and isValid(missionSubsystem) then
        return missionSubsystem
    end
    missionSubsystem, missionSubsystemWorld = nil, nil
    local player = UEHelpers.GetPlayer()
    if not isValid(player) then return nil end
    local lib, cls = findStatic(SUBSYSTEM_LIB_CDO), findStatic(MISSION_SUBSYSTEM_CLASS)
    if not (lib and cls) then return nil end
    local ok, ms = pcall(function() return lib:GetWorldSubsystem(player, cls) end)
    if ok and isValid(ms) then missionSubsystem, missionSubsystemWorld = ms, waddr end
    return missionSubsystem
end

local function progressionModeName()
    local ms = getMissionSubsystem()
    if not ms then return nil end
    local ok, tagName = pcall(function()
        local tag = ms:GetProgressionMode()
        return tag.TagName:ToString()
    end)
    if ok then return tagName end
    return nil
end

local function isFreeRide()
    local t = os.time()
    if t - freeRideCache.at < CONFIG.FREE_RIDE_CACHE_S then
        return freeRideCache.value
    end
    local mode = progressionModeName()
    local found = mode ~= nil and string.find(mode, CONFIG.FREE_RIDE_TAG_SUBSTRING, 1, true) ~= nil
    freeRideCache.at, freeRideCache.value = t, found
    return found
end

-- Job/atividade de Free Ride ativo (entregas, reboque...) conta como missão. Só leitura.
local function isJobActive()
    local ms = getMissionSubsystem()
    if not ms then return false end
    local ok, active = pcall(function() return ms:IsActiveJobActivity() end)
    return ok and active == true
end

-- Contexto de missão: fora do Free Ride, ou Free Ride com job ativo.
local function inMissionContext()
    return not isFreeRide() or isJobActive()
end

-- "auto" age no Free Ride e, com MISSIONS_ENABLED, também em missão (com lista branca de carros).
local function isActive()
    local mode = _G.CARTHEFT_mode
    if mode == "always" then return true end
    if mode ~= "auto" then return false end
    if inMissionContext() then return CONFIG.MISSIONS_ENABLED end
    return true
end

---------------------------------------------------------------------------
-- Salvaguardas: cinemática, input bloqueado, teleporte
---------------------------------------------------------------------------
local CINEMATIC_SUBSYSTEM_CLASS = "/Script/H13Cinematic.H13CinematicSubsystem"

local function isCinematicPlaying(player)
    local lib, cls = findStatic(SUBSYSTEM_LIB_CDO), findStatic(CINEMATIC_SUBSYSTEM_CLASS)
    if not (lib and cls) then return false end
    local ok, sub = pcall(function() return lib:GetGameInstanceSubsystem(player, cls) end)
    if not ok or not isValid(sub) then return false end
    local seqActor = sub.PrimaryLevelSequenceActor
    if not isValid(seqActor) then return false end
    local seqPlayer = seqActor.SequencePlayer
    if not isValid(seqPlayer) then return false end
    local okP, playing = pcall(function() return seqPlayer:IsPlaying() end)
    return okP and playing == true
end

-- Devolve nil se é seguro agir, ou o motivo para não agir.
local function unsafeContextReason(player)
    local pc = UEHelpers.GetPlayerController()
    if not isValid(pc) then return "sem PlayerController" end
    if readBool(pc, "bCinematicMode") then return "modo cinemático" end
    local okM, moveIgnored = pcall(function() return pc:IsMoveInputIgnored() end)
    if okM and moveIgnored then return "input de movimento bloqueado" end
    local okL, lookIgnored = pcall(function() return pc:IsLookInputIgnored() end)
    if okL and lookIgnored then return "input de câmera bloqueado" end
    if isCinematicPlaying(player) then return "cinemática tocando" end
    local ms = getMissionSubsystem()
    if ms then
        local okT, tele = pcall(function() return ms:GetIsTeleporting() end)
        if okT and tele then return "teleporte do jogo" end
    end
    return nil
end

---------------------------------------------------------------------------
-- Veículo, assentos, ocupantes
---------------------------------------------------------------------------
local function getPlayer()
    local p = UEHelpers.GetPlayer()
    if isValid(p) then return p end
    return nil
end

-- Todos os AH13Vehicle do mundo via GameplayStatics:GetAllActorsOfClass (iteração da engine).
-- Verificado ao vivo: o parâmetro de saída vira uma tabela Lua de RemoteUnrealParam; o ator
-- sai com :get().
local function getAllActors(classPath)
    local world, gs, cls = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics(), findStatic(classPath)
    if not (isValid(world) and isValid(gs) and cls) then return {} end
    local out = {}
    local ok = try("GetAllActorsOfClass", function() gs:GetAllActorsOfClass(world, cls, out) end)
    if not ok then return {} end
    local actors = {}
    for i = 1, #out do
        local okGet, actor = pcall(function() return out[i]:get() end)
        if okGet and isValid(actor) then actors[#actors + 1] = actor end
    end
    return actors
end

local function getAllVehicles() return getAllActors(VEHICLE_CLASS) end

-- Endereços dos atores vivos de uma classe neste instante.
local function liveAddresses(classPath)
    local set = {}
    for _, a in ipairs(getAllActors(classPath)) do
        local ad = addrOf(a)
        if ad then set[ad] = true end
    end
    return set
end

local function playerIsInVehicle(vehicle)
    local ok, inVeh = pcall(function() return vehicle:IsPlayerInVehicle() end)
    return ok and inVeh == true
end

-- A câmera aponta para o carro? Plano horizontal (a câmera em 3ª pessoa fica inclinada).
local function isLookingAt(vehicle, minCos)
    local pc = UEHelpers.GetPlayerController()
    if not isValid(pc) then return false end
    local cm = pc.PlayerCameraManager
    if not isValid(cm) then return false end
    local loc, rot = cm:GetCameraLocation(), cm:GetCameraRotation()
    local vl = vehicle:K2_GetActorLocation()
    local dx, dy = vl.X - loc.X, vl.Y - loc.Y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1 then return true end
    local yaw = math.rad(rot.Yaw)
    return (dx * math.cos(yaw) + dy * math.sin(yaw)) / len >= (minCos or CONFIG.LOOK_AT_MIN_COS)
end

-- Tags de gameplay do pawn (Character.Aiming + Character.WeaponUnholstered = arma apontada).
-- Mesma leitura usada pelo MafiaCivilianCombat (GetOwnedGameplayTags, só leitura).
local function gameplayTagNames(actor)
    local names = {}
    if not isValid(actor) then return names end
    pcall(function()
        local t = {}
        actor:GetOwnedGameplayTags(t)
        for _, x in ipairs(t.GameplayTags or {}) do
            names[x:get().TagName:ToString()] = true
        end
    end)
    return names
end
local function playerIsAiming(pawn)
    local t = gameplayTagNames(pawn)
    return t["Character.Aiming"] == true and t["Character.WeaponUnholstered"] == true
end

-- O jogador está na zona de entrada do carro? Usa a propriedade nativa PlayerInInteractZone
-- (BP_BaseCar_C); se ela não existir, cai na distância até InteractionVolumeEnterDriver.
local function playerInEntryZone(vehicle, player)
    if not (isValid(vehicle) and isValid(player)) then return false end
    local inZone = readBool(vehicle, "PlayerInInteractZone")
    if inZone ~= nil then return inZone end
    local vol = nil
    pcall(function() vol = vehicle.InteractionVolumeEnterDriver end)
    if not isValid(vol) then return false end
    local okV, vl = pcall(function() return vol:K2_GetComponentLocation() end)
    local okP, pl = pcall(function() return player:K2_GetActorLocation() end)
    if not (okV and okP and type(vl) == "table" and type(pl) == "table"
        and type(vl.X) == "number" and type(pl.X) == "number") then return false end
    return dist(vl, pl) <= CONFIG.AUTO_TRIGGER_MAX_DOOR_DISTANCE_CM
end

-- Carro mais próximo ao alcance. Com requireLook, só os que a câmera está mirando.
-- Se o jogador já está num carro ao alcance, não devolve nada (o E é a saída do jogo).
local function findNearestVehicle(player, requireLook)
    local playerPos = player:K2_GetActorLocation()
    local best, bestDist = nil, CONFIG.MAX_DISTANCE_CM
    for _, v in ipairs(getAllVehicles()) do
        if isValid(v) then
            local d = dist(playerPos, v:K2_GetActorLocation())
            if d < CONFIG.MAX_DISTANCE_CM and playerIsInVehicle(v) then return nil end
            if d < bestDist and (not requireLook or isLookingAt(v)) then
                best, bestDist = v, d
            end
        end
    end
    return best, bestDist
end

local function getSeatsComponent(vehicle)
    local ok, seats = pcall(function() return vehicle:GetVehicleSeatsComponent() end)
    if ok and isValid(seats) then return seats end
    return nil
end

local function seatedCharacter(seat)
    if not isValid(seat) then return nil end
    local ch = seat.SeatedCharacter
    if isValid(ch) then return ch end
    return nil
end

-- Banco do motorista (UH13VehicleSeat.bDriverSeat) e seu SeatID.
local function getDriverSeat(seats)
    local count = 0
    pcall(function() count = seats:GetSeatsCount() or 0 end)
    for i = 0, count - 1 do
        local seat = seats:GetSeat(i)
        if isValid(seat) and readBool(seat, "bDriverSeat") then
            return seat, seat.SeatID
        end
    end
    return nil, nil
end

-- Nomes das tags de ator (AActor.Tags, TArray<FName>), só leitura.
local function actorTags(actor)
    local names = {}
    pcall(function()
        local tags = actor.Tags
        for i = 1, #tags do names[#names + 1] = tags[i]:ToString() end
    end)
    return names
end

-- Política de missões: devolve nil se o mod pode agir neste carro, ou o motivo para não agir.
-- Na dúvida, não age (falso negativo é aceitável; quebrar missão não é).
local function vehicleIneligibleReason(vehicle, missionContext)
    local tags = actorTags(vehicle)
    local isWorldVehicle = false
    for _, t in ipairs(tags) do
        local lower = string.lower(t)
        for _, bad in ipairs(CONFIG.MISSION_TAG_SUBSTRINGS) do
            if string.find(lower, bad, 1, true) then return "tag de missão: " .. t end
        end
        for _, good in ipairs(CONFIG.WORLD_VEHICLE_TAGS) do
            if t == good then isWorldVehicle = true end
        end
    end
    if not isWorldVehicle then
        if missionContext then return "em missão só carros LivingWorld/MafiaTraffic" end
        if not CONFIG.FREE_RIDE_ALLOW_UNTAGGED or #tags > 0 then
            return "carro fora do mundo vivo (tags: " .. table.concat(tags, ",") .. ")"
        end
    end
    -- Não serve de sinal: H13Objective.AttachmentData é BPDA_ObjectiveAttachment_Vehicles em todo
    -- carro, inclusive LivingWorld e MafiaTraffic (ao vivo, 19:55). É só a configuração do marcador.
    return nil
end

local function vehicleSpeedCms(vehicle)
    local vel = vehicle:GetVelocity()
    return math.sqrt(vel.X * vel.X + vel.Y * vel.Y + vel.Z * vel.Z)
end

-- Componente de interação de entrada (BP_BaseCar_C.Interactable_Enter), se existir.
local function enterInteractable(vehicle)
    local ok, comp = pcall(function() return vehicle.Interactable_Enter end)
    if ok and isValid(comp) then return comp end
    return nil
end

-- true quando o jogo já oferece a entrada nativa (prompt) neste carro. NÃO é chamada no fluxo do
-- roubo: carro vazio é inteiramente nativo (tryStartTheft retorna antes) e carro com motorista é
-- roubo do mod. Fica exposta para diagnóstico/teste da ponte.
local function gameHandlesEntry(vehicle)
    if not CONFIG.SKIP_IF_GAME_HANDLES then return false end
    if vehicle:IsPlayerEnteringBlocked() then return false end
    local comp = enterInteractable(vehicle)
    if not comp then return false end
    local state = comp.InteractableState
    return state == INTERACTABLE_IN_RANGE or state == INTERACTABLE_BEST
end

-- Verificado ao vivo: carro LivingWorld com entBlocked=true/misc=true passa a
-- entBlocked=false e Interactable_Enter.InteractableState 0 -> 2 (OutOfRange) depois disto.
-- Carros LivingWorld e do MafiaTraffic têm bStartEngineOnEntry=false: sem isto a entrada
-- nativa deixa o motor desligado.
local function unlockVehicle(vehicle)
    if not CONFIG.UNLOCK_VEHICLE_FLAGS then return end
    try("BlockAllPlayerInteractions(false)", function() vehicle:BlockAllPlayerInteractions(false) end)
    if vehicle:IsPlayerEnteringBlocked() then
        try("BlockPlayerEntering(false)", function() vehicle:BlockPlayerEntering(false) end)
    end
    pcall(function()
        if type(vehicle.bStartEngineOnEntry) == "boolean" and not vehicle.bStartEngineOnEntry then
            vehicle.bStartEngineOnEntry = true
        end
    end)
end

-- Interação primária do Interactable_Enter quando está pronta para uso:
-- componente InRange/BestTarget e UH13Interaction.CurrentInteractState == Available (2).
-- Com NPC no banco o jogo deixa o componente em 0 e a interação em Paused (0) (ao vivo).
local INTERACTION_AVAILABLE = 2 -- EInteractionState::Available
local function readyEnterInteraction(vehicle)
    -- IsPlayerEnteringBlocked é campo documentado; leitura protegida (campo ausente não pode
    -- bloquear o jogo normal: conta como não bloqueado).
    local blocked = false
    pcall(function() blocked = vehicle:IsPlayerEnteringBlocked() == true end)
    if blocked then return nil end
    local comp = enterInteractable(vehicle)
    if not comp then return nil end
    local state = comp.InteractableState
    if state ~= INTERACTABLE_IN_RANGE and state ~= INTERACTABLE_BEST then return nil end
    local interaction = comp.PrimaryInteraction
    if not isValid(interaction) then return nil end
    if interaction.CurrentInteractState ~= INTERACTION_AVAILABLE then return nil end
    return interaction
end

-- --- E conflitante (E nativo Interactable_Enter + saque do MCC + roubo) ---
-- O MafiaCivilianCombat vai expor _G.MCC_API.isLooting; resolvido por rawget + type-check na
-- hora. Ausente, erro ou false = não saqueando (o jogo normal segue).
local function mccIsLooting()
    local api = rawget(_G, "MCC_API")
    if type(api) ~= "table" or type(api.isLooting) ~= "function" then return false end
    local ok, res = pcall(api.isLooting)
    return ok and res == true
end

-- Entrada nativa já em andamento: Interactable_Enter.PrimaryInteraction.InteractingPawn válido.
-- Campo não verificado ao vivo; pcall + isValid: ausente conta como "não ativo".
local function entryInteractionInFlight(vehicle)
    local comp = enterInteractable(vehicle)
    if not comp then return false end
    local okI, interaction = pcall(function() return comp.PrimaryInteraction end)
    if not okI or not isValid(interaction) then return false end
    local okP, pawn = pcall(function() return interaction.InteractingPawn end)
    return okP and isValid(pawn)
end

-- Motivo para NÃO iniciar o roubo nem disparar a entrada nativa agora (nil = livre). Os três
-- disputam a mesma tecla E; disparar por cima do saque deixa o jogador em T-pose.
-- MafiaEvents.ClaimsInteract: true com o aviso de um evento de rua na tela (o E é do evento).
-- Ausente, erro ou false = livre.
local function eventsClaimsInteract()
    local api = rawget(_G, "MafiaEvents")
    if type(api) ~= "table" or type(api.ClaimsInteract) ~= "function" then return false end
    local ok, res = pcall(api.ClaimsInteract)
    return ok and res == true
end

local function entryConflictReason(vehicle, player)
    if mccIsLooting() then return "saque em andamento" end
    if eventsClaimsInteract() then return "E do evento de rua" end
    local attach = nil
    pcall(function() attach = player and player:GetAttachParentActor() end)
    if isValid(attach) then return "jogador em entrada/saída" end
    if entryInteractionInFlight(vehicle) then return "entrada nativa já em andamento" end
    return nil
end

-- O jogador está a até radius cm do carro (3D; ~10 m por padrão). Usado para não restaurar nem
-- devolver o carro ao trânsito com o jogador por perto.
local function playerNearVehicle(vehicle, radius)
    local player = getPlayer()
    if not (player and isValid(vehicle)) then return false end
    local okP, pl = pcall(function() return player:K2_GetActorLocation() end)
    local okV, vl = pcall(function() return vehicle:K2_GetActorLocation() end)
    if not (okP and okV and type(pl) == "table" and type(vl) == "table"
        and type(pl.X) == "number" and type(vl.X) == "number") then return false end
    return dist(pl, vl) <= (radius or CONFIG.ENTRY_NEAR_DISTANCE_CM)
end

-- Dispara a mesma interação que o prompt E completa (evento Ability.Vehicle.Enter no jogador).
-- Ao vivo: senta no banco 0, liga o motor (com bStartEngineOnEntry) e o Interactable_Exit
-- fica BestTarget, e a saída nativa funciona. NUNCA usar MountCharacterOnVehicle no jogador:
-- deixa-o caído no chão do carro, sem motor e sem conseguir sair.
-- Devolve true, ou false + motivo: "conflict" (saque/entrada em andamento: NÃO é falha, só
-- espera), "notready" (prompt sumiu entre o teste e o disparo: espera) ou "failed" (erro real).
local function triggerNativeEntry(vehicle, player)
    local conflict = entryConflictReason(vehicle, player)
    if conflict then
        logOnce("entry-conflict:" .. conflict, "entrada nativa adiada: " .. conflict)
        return false, "conflict"
    end
    local interaction = readyEnterInteraction(vehicle)
    if not interaction then return false, "notready" end
    local ok = try("TriggerAndCompleteInteraction", function()
        interaction:TriggerAndCompleteInteraction(player)
    end)
    if not ok then return false, "failed" end
    return true
end

local function stopVehicle(vehicle)
    pcall(function() vehicle:StopFollowingSplinePath() end)
    pcall(function() vehicle:SetBrake(1.0) end)
    pcall(function() vehicle:SetHandbrake(1.0) end)
end

-- O jogador assumiu: solta o freio e o freio de mão que stopVehicle puxou.
local function releaseBrakes(vehicle)
    try("SetBrake(0)", function() vehicle:SetBrake(0.0) end)
    try("SetHandbrake(0)", function() vehicle:SetHandbrake(0.0) end)
end

-- Solta o carro do MafiaTraffic (mesmo estado Lua, MafiaFreeRide), para o tráfego não religar a
-- rota nem destruir o carro durante o roubo. Resolvida na hora: o tráfego pode carregar depois.
local function releaseFromTraffic(vehicle)
    local traffic = rawget(_G, "MafiaTraffic")
    if type(traffic) ~= "table" or type(traffic.ReleaseVehicle) ~= "function" then return end
    local ok, res = pcall(traffic.ReleaseVehicle, vehicle)
    if not ok then
        log("ERRO em MafiaTraffic.ReleaseVehicle: " .. tostring(res))
    elseif res then
        log("carro solto do MafiaTraffic: " .. name(vehicle))
    end
end

-- Proteção no MafiaTraffic (mesmo estado Lua). Resolvida na hora: o tráfego pode carregar depois
-- ou nem estar presente (mods separados). Segura o carro contra o cleanup/rota/órfão do tráfego
-- e contra o lifetime nativo do LivingWorld. A proteção é reforço: se a API não existir, o roubo
-- continua (só não fica protegido).
local function protectFromTraffic(vehicle, seconds)
    local traffic = rawget(_G, "MafiaTraffic")
    if type(traffic) ~= "table" or type(traffic.ProtectVehicle) ~= "function" then return false end
    if not isValid(vehicle) then return false end
    local ok, res = pcall(traffic.ProtectVehicle, vehicle, seconds)
    if not ok then
        log("ERRO em MafiaTraffic.ProtectVehicle: " .. tostring(res))
        return false
    end
    return res == true
end

-- Best effort: desliga o BP_LifetimeComponent_LivingWorldSpline do carro roubado (o nativo
-- destrói o ator quando o spline/região do LivingWorld desativa). A decisão (CONFIG.
-- DetachNativeLifetime, padrão false) é do MafiaTraffic; aqui só chamamos se a API existir.
local function detachNativeLifetime(vehicle)
    local traffic = rawget(_G, "MafiaTraffic")
    if type(traffic) ~= "table" or type(traffic.DetachNativeLifetime) ~= "function" then return end
    if not isValid(vehicle) then return end
    local ok, err = pcall(traffic.DetachNativeLifetime, vehicle)
    if not ok then log("ERRO em MafiaTraffic.DetachNativeLifetime: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- Ações do jogo (BlueprintAsyncAction estáticas chamadas no CDO; verificado ao vivo)
---------------------------------------------------------------------------
-- FGameplayTag vazia lida do jogo (ItemTag do Interactable_Enter é "None" nos carros).
-- Não montar struct em tabela Lua (causa de crash na sessão de 18:30).
local function emptyGameplayTag(vehicle)
    local comp = enterInteractable(vehicle)
    if not comp then return nil end
    local ok, tag = pcall(function() return comp.ItemTag end)
    if not ok or type(tag) ~= "userdata" then return nil end
    local okN, tagName = pcall(function() return tag.TagName:ToString() end)
    if okN and tagName == "None" then return tag end
    return nil
end

-- Só para NPC (teste: sentar um civil no motorista). Nunca no jogador, ver triggerNativeEntry.
local function mountCharacter(character, vehicle, seatId, playAnimation)
    local cdo = findStatic(MOUNT_ACTION_CDO)
    if not cdo then
        log("NeroVehicleMountAsyncAction não encontrado")
        return false
    end
    local tag = emptyGameplayTag(vehicle)
    if not tag then
        log("sem FGameplayTag vazia em " .. name(vehicle) .. "; não monta")
        return false
    end
    local ok, action = try("MountCharacterOnVehicle", function()
        return cdo:MountCharacterOnVehicle(character, seatId or 0, character, vehicle,
            playAnimation, tag, true, false)
    end)
    if not ok or not isValid(action) then return false end
    return (try("MountAction:Activate", function() action:Activate() end))
end

local function dismountCharacter(character, playAnimation)
    -- Nunca passar nil para a UFunction (o NPC pode ter sumido entre ticks).
    if not isValid(character) then return false end
    local cdo = findStatic(DISMOUNT_ACTION_CDO)
    if not cdo then return false end
    local ok, action = try("DismountCharacterFromVehicle", function()
        return cdo:DismountCharacterFromVehicle(character, character, playAnimation, true)
    end)
    if not ok or not isValid(action) then return false end
    return (try("DismountAction:Activate", function() action:Activate() end))
end

local function forceExitCharacter(seats, character)
    if not (isValid(seats) and isValid(character)) then return false end
    return (try("ExitSeatAndTeleportOut", function() seats:ExitSeatAndTeleportOut(character) end))
end

--- Puxar corpo do banco (motorista morto) ---------------------------------
-- Não existe animação de arrancar o motorista do carro (notes/animations.md). A mais próxima é
-- a montage nativa de saquear um corpo — Am_hero_alert_idle_loot_body2, UAnimMontage confirmada
-- ao vivo pelo MafiaCivilianCombat (notes/civilian-combat.md) —, tocada no jogador como gesto de
-- puxão. A montage inteira tem 8,81 s: usamos só o começo e paramos com StopAnimMontage depois de
-- DEAD_DRIVER_PULL_ANIM_MAX_SECONDS. A sequência AS_hero_nw_loot_body NÃO é usada: tocar
-- sequência no mesh (single node) mexe no ABP e é o caminho mais arriscado; sem montage, o puxão
-- é só a saída por tempo. O sistema nativo de arrastar/carregar corpo (CarryBodyAbilityTag/
-- DraggingBodyTag em H13CapsuleChar.hpp) existe, mas não há caminho verificado para ativá-lo num
-- corpo sentado; não é usado aqui.
local PULL_ANIM_ASSETS = {
    "/Game/Nero/Anims/Game/Male/Hero/NW/Am_hero_alert_idle_loot_body2.Am_hero_alert_idle_loot_body2",
}
local PULL_ANIM_MONTAGE_CLASS = "/Script/Engine.AnimMontage"
local KISMET_MATH_CDO = "/Script/Engine.Default__KismetMathLibrary"
local pullAnimCache = nil

-- Asset resolvido com LoadAsset (mesmo caminho do MafiaCivilianCombat). StaticFindObject de asset
-- /Game repete a varredura de todos os objetos (crash de 19:56); o resultado bom fica em cache.
-- Falha não é cacheada: só motorista morto chega aqui e uma nova tentativa é barata.
local function resolvePullAnimation()
    if isValid(pullAnimCache) then return pullAnimCache end
    if type(LoadAsset) ~= "function" then return nil end
    for _, path in ipairs(PULL_ANIM_ASSETS) do
        local ok, anim = pcall(LoadAsset, path)
        if ok and isValid(anim) then
            pullAnimCache = anim
            return anim
        end
    end
    return nil
end

-- FVector pronto do jogo (MakeVector do UKismetMathLibrary): não montar struct em tabela Lua
-- (causa de crash na sessão de 18:30).
local function makeVector(x, y, z)
    local cdo = findStatic(KISMET_MATH_CDO)
    if not cdo then return nil end
    local ok, v = pcall(function() return cdo:MakeVector(x, y, z) end)
    if ok and type(v) == "table" and type(v.X) == "number" then return v end
    return nil
end

-- Corpo ragdoll (morto) com física ativa? IsRagdollActivated é do ANeroCivilianCharacter;
-- ausente em outro tipo = false (pcall).
local function isDeadBody(character)
    if not isValid(character) then return false end
    local ok, rag = pcall(function() return character:IsRagdollActivated() end)
    return ok and rag == true
end

-- Morto no banco: isDeadInVehicle do MCC é a fonte (true enquanto o corpo está preso ao assento;
-- depois de sair devolve false). Ragdoll é o fallback para quem morre durante a saída.
local function isDeadDriverNow(character)
    if not isValid(character) then return false end
    local mcc = rawget(_G, "MCC_API")
    if type(mcc) == "table" and type(mcc.isDeadInVehicle) == "function" then
        local ok, res = pcall(mcc.isDeadInVehicle, character)
        if ok and res == true then return true end
    end
    -- NPC com componente de vida (Carabinieri/Bandit): morte nativa sentado pode não ativar
    -- ragdoll na hora; consulta o estado de vida antes de tratá-lo como vivo.
    local okH, hc = pcall(function() return character.NeroHealthComponent end)
    if okH and isValid(hc) then
        local okA, aliveNow = pcall(function() return hc:IsAlive() end)
        if okA and aliveNow == false then return true end
    end
    return isDeadBody(character)
end

-- Zera a velocidade horizontal do ragdoll na porta (mantém a queda em Z). Só age quando a malha
-- já está simulando física (o MafiaCivilianCombat liga o ragdoll em até ~0,5 s depois de o corpo
-- sair do banco). Devolve true quando aplicou.
local function zeroDeadBodyVelocity(character)
    if not isValid(character) then return false end
    local applied = false
    pcall(function()
        local mesh = character.Mesh
        if not isValid(mesh) then return end
        local bone = FName("pelvis")
        if mesh:IsSimulatingPhysics(bone) ~= true then return end
        local vel = mesh:GetPhysicsLinearVelocity(bone)
        local z = 0
        -- vel.Z == vel.Z: descarta NaN (ragdoll em estado ruim) em vez de propagar para a física.
        if type(vel) == "table" and type(vel.Z) == "number" and vel.Z == vel.Z then z = vel.Z end
        local v = makeVector(0, 0, z)
        if not v then return end
        mesh:SetAllPhysicsLinearVelocity(v, false)
        applied = true
    end)
    if applied then log("corpo sem velocidade horizontal na porta") end
    return applied
end

-- Tenta agora e de novo depois que o ragdoll do MCC liga (tick único fora do job: o corpo pode
-- terminar o job antes da física ativar).
local function scheduleDeadBodyVelocityZero(character)
    if not isValid(character) then return end
    zeroDeadBodyVelocity(character)
    if type(ExecuteInGameThreadWithDelay) ~= "function" then return end
    pcall(ExecuteInGameThreadWithDelay, CONFIG.DEAD_DRIVER_VELOCITY_ZERO_DELAY_MS, function()
        zeroDeadBodyVelocity(character)
    end)
end

-- Para quem morre DURANTE a saída (o ragdoll do MCC só liga ~0,5 s depois do corpo sair): depois
-- do job, confere se virou ragdoll e só então zera a velocidade. Para NPC vivo é só leitura.
local function scheduleDeadBodyCheck(character)
    if not isValid(character) then return end
    if type(ExecuteInGameThreadWithDelay) ~= "function" then return end
    local function check()
        if isDeadBody(character) then zeroDeadBodyVelocity(character) end
    end
    pcall(ExecuteInGameThreadWithDelay, CONFIG.DEAD_DRIVER_VELOCITY_ZERO_DELAY_MS, check)
    pcall(ExecuteInGameThreadWithDelay, CONFIG.DEAD_DRIVER_VELOCITY_ZERO_DELAY_MS * 2, check)
end

-- Toca a montage de puxar no jogador; devolve a duração do gesto em segundos (0 = não tocou).
-- Só montage: PlayAnimMontage roda no slot de montage (o ABP continua por baixo) e é interrompida
-- em DEAD_DRIVER_PULL_ANIM_MAX_SECONDS com StopAnimMontage. Se o asset não for montage, não toca
-- nada (nem single-node): a extração segue só pelo tempo e o ABP nunca é tocado.
local function playPullOutAnimation(player)
    if CONFIG.DEAD_DRIVER_PULL_ANIMATION ~= true then return 0 end
    if not isValid(player) then return 0 end
    local anim = resolvePullAnimation()
    if not anim then
        log("animação de puxar não encontrada; corpo sai só pelo tempo")
        return 0
    end
    local montageCls = findStatic(PULL_ANIM_MONTAGE_CLASS)
    local isMontage = false
    pcall(function() isMontage = montageCls ~= nil and anim:IsA(montageCls) == true end)
    if not isMontage then
        log("animação de puxar não é montage; não toca (extração segue por tempo)")
        return 0
    end
    local ok, r = pcall(function() return player:PlayAnimMontage(anim, 1.0, FName("None")) end)
    local dur = 0
    if ok and type(r) == "number" and r > 0 then dur = r end
    if dur <= 0 then return 0 end
    local gesture = math.min(dur, CONFIG.DEAD_DRIVER_PULL_ANIM_MAX_SECONDS)
    if type(ExecuteInGameThreadWithDelay) == "function" then
        local ms = math.floor(gesture * 1000) + 80
        pcall(ExecuteInGameThreadWithDelay, ms, function()
            pcall(function()
                if isValid(player) then player:StopAnimMontage(anim) end
            end)
        end)
    end
    log(string.format("animação de puxar: gesto de %.2fs (montage %.2fs)", gesture, dur))
    return gesture
end

-- Preferência: _G.MCC_API.fleeFrom do MafiaCivilianCombat (resolve o "anda 6 m e congela":
-- suspende o freeze de significância H13.CivFreeze.* e foge em pernas curtas validadas no
-- navmesh; ver notes/civilian-combat.md). Atenção: cada mod do UE4SS tem o próprio estado Lua,
-- então _G.MCC_API só é visível aqui se os dois rodarem no mesmo estado; senão cai no fallback.
local function fleeViaCivilianCombat(npc, player)
    local api = rawget(_G, "MCC_API")
    if type(api) ~= "table" or type(api.fleeFrom) ~= "function" then return nil end
    if not isValid(player) then return nil end
    local ok, res = pcall(api.fleeFrom, npc, player:K2_GetActorLocation())
    if not ok or res == false then
        log("MCC_API.fleeFrom " .. (ok and "devolveu false" or ("ERRO: " .. tostring(res)))
            .. "; só pânico nativo (sem MoveTo reto)")
        return nil
    end
    log("fuga via MCC_API.fleeFrom: " .. name(npc) .. " -> " .. tostring(res))
    return true -- fleeFrom já aplicou o pânico; não repetir
end

local function makeNpcFlee(npc, player)
    if not isValid(npc) then return false end
    if fleeViaCivilianCombat(npc, player) then return true end
    local ctrl = npc:GetController()
    if not isValid(ctrl) then
        log("NPC sem controlador; não foge: " .. name(npc))
        return false
    end
    local ok = pcall(function()
        ctrl:ForceToPanic(CONFIG.PANIC_RUN_AWAY, CONFIG.PANIC_DESPAWN_OUT_OF_SIGHT)
    end)
    if ok then
        log("NPC em pânico (nativo): " .. name(npc))
    else
        log("controlador sem ForceToPanic (" .. name(ctrl) .. ")")
    end
    -- Sem MCC_API: só o pânico nativo. NÃO pedir MoveToLocation reto de 3000 cm (era a mesma
    -- "esteira" contra a cerca: bAllowPartialPath=true e sem validação de navmesh).
    return ok
end

---------------------------------------------------------------------------
-- Máquina de estados do roubo (um job por vez)
---------------------------------------------------------------------------
---------------------------------------------------------------------------
-- Restauração do carro. O mod destrava o carro e liga bStartEngineOnEntry. Se o roubo não
-- termina com o jogador ao volante, volta como estava. Como o UE4SS recarrega o MafiaFreeRide
-- (estado Lua novo, _G perdido) a cada build, o estado original também vai para um arquivo e é
-- restaurado no carregamento seguinte.
---------------------------------------------------------------------------
local PENDING_FILE = (os.getenv("TEMP") or ".") .. "\\MafiaCarTheft_pending.txt"

local function savePending(rec)
    local f = io.open(PENDING_FILE, "w")
    if not f then return end
    f:write(string.format("%s|%d|%s\n", rec.vehicleName, rec.wasBlocked and 1 or 0,
        rec.origStartOnEntry == nil and "-" or (rec.origStartOnEntry and "1" or "0")))
    f:close()
end

local function clearPending()
    os.remove(PENDING_FILE)
end

local function readPending()
    local f = io.open(PENDING_FILE, "r")
    if not f then return nil end
    local line = f:read("*l")
    f:close()
    if not line then return nil end
    local vname, blocked, start = line:match("^([^|]+)|(%d)|([01%-])$")
    if not vname then return nil end
    local orig = nil
    if start == "1" then orig = true elseif start == "0" then orig = false end
    return { vehicleName = vname, wasBlocked = blocked == "1", origStartOnEntry = orig }
end

-- vehicle já validado pelo chamador. Não restaura (nem devolve ao tráfego) com o jogador dentro,
-- a até ~10 m ou saqueando (MCC): nesses casos só renova a carência no tráfego e espera.
local function restoreVehicle(vehicle, rec)
    if playerIsInVehicle(vehicle) then return false end
    if mccIsLooting() or playerNearVehicle(vehicle, CONFIG.ENTRY_NEAR_DISTANCE_CM) then
        protectFromTraffic(vehicle, CONFIG.PROTECT_GRACE_SEC)
        log("restauração adiada: jogador perto ou saqueando; carro fica como está")
        return false
    end
    if rec.wasBlocked then
        try("BlockAllPlayerInteractions(true)", function() vehicle:BlockAllPlayerInteractions(true) end)
    end
    if rec.origStartOnEntry ~= nil then
        pcall(function()
            if type(vehicle.bStartEngineOnEntry) == "boolean" then
                vehicle.bStartEngineOnEntry = rec.origStartOnEntry
            end
        end)
    end
    -- Carência curta no tráfego: o carro restaurado não pode ser removido no segundo seguinte
    -- por um cleanup que já estava no caminho.
    protectFromTraffic(vehicle, CONFIG.PROTECT_GRACE_SEC)
    log("carro restaurado: " .. name(vehicle))
    return true
end

-- outcome: "stolen" (jogador ao volante), "abort" (objetos do job válidos: restaura),
-- "released" (carro fica livre para o jogador, sem restaurar), "lost" (objetos do job não
-- confiáveis: não toca em nada).
local function finishJob(reason, outcome)
    local job = _G.CARTHEFT_job
    if job and job.loop then pcall(CancelDelayedAction, job.loop) end
    _G.CARTHEFT_job = nil
    if job and job.vehicle ~= nil and isValid(job.vehicle) then
        if outcome == "abort" and job.restore then
            -- Não restaura (nem devolve ao tráfego) com o jogador perto ou saqueando: era
            -- exatamente o caminho do incidente (job vencia durante o saque, o carro era
            -- restaurado e o cleanup do tráfego o removia).
            if mccIsLooting() or playerNearVehicle(job.vehicle, CONFIG.ENTRY_NEAR_DISTANCE_CM) then
                protectFromTraffic(job.vehicle, CONFIG.PROTECT_GRACE_SEC)
                log("não restaura: jogador perto ou saqueando; carro fica livre e protegido")
            else
                protectFromTraffic(job.vehicle, CONFIG.PROTECT_GRACE_SEC)
                restoreVehicle(job.vehicle, job.restore)
            end
        elseif outcome == "released" then
            -- Carro liberado com o jogador: carência curta para o tráfego/lifetime não levarem.
            protectFromTraffic(job.vehicle, CONFIG.PROTECT_GRACE_SEC)
        elseif outcome == "stolen" then
            -- Reforço do caminho normal (finishWithPlayerDriving já protege e solta a pose).
            protectFromTraffic(job.vehicle, CONFIG.PROTECT_PLAYER_SEC)
            detachNativeLifetime(job.vehicle)
        end
    end
    clearPending()
    log("fim: " .. reason)
end

-- Evento para outros mods (ex.: polícia). Só leitura dos objetos; os ouvintes revalidam.
local function emitCarStolen(job)
    local bus = rawget(_G, "MFR")
    if type(bus) ~= "table" or type(bus.emit) ~= "function" then return end
    local okL, loc = pcall(function() return job.vehicle:K2_GetActorLocation() end)
    local driver = isValid(job.npc) and job.npc or nil
    local ok, err = pcall(bus.emit, "car_stolen", {
        vehicle = job.vehicle, driver = driver, location = okL and loc or nil,
    })
    if not ok then log("ERRO ao emitir car_stolen: " .. tostring(err)) end
end

-- Fim com o jogador ao volante: solta os freios que stopVehicle puxou (job já revalidado).
-- Protege o carro pelo prazo longo e tenta desligar o lifetime nativo do LivingWorld: a partir
-- daqui o carro é do jogador e não pode sumir nem no cleanup do tráfego nem no spline.
local function finishWithPlayerDriving(job, reason)
    protectFromTraffic(job.vehicle, CONFIG.PROTECT_PLAYER_SEC)
    detachNativeLifetime(job.vehicle)
    releaseBrakes(job.vehicle)
    emitCarStolen(job)
    finishJob(reason, "stolen")
end

-- Os objetos do job foram guardados em ticks anteriores. Só são tocados se continuam no
-- mesmo mundo (endereço) e no conjunto de atores vivos (GetAllActorsOfClass, por endereço e
-- nome). Bancos são componentes do carro: relidos do carro a cada tick.
local function revalidateJob(job)
    local world = UEHelpers.GetWorld()
    if not isValid(world) or addrOf(world) ~= job.worldAddr then return false, "mundo mudou" end
    local player = getPlayer()
    if not player or addrOf(player) ~= job.playerAddr then return false, "jogador mudou" end
    job.player = player
    local vehicles = liveAddresses(VEHICLE_CLASS)
    if not vehicles[addrOf(job.vehicle) or 0] or name(job.vehicle) ~= job.vehicleName then
        return false, "veículo sumiu"
    end
    local seats = getSeatsComponent(job.vehicle)
    local seat = seats and getDriverSeat(seats)
    if not seat then return false, "banco do motorista sumiu" end
    job.seats, job.seat = seats, seat
    if job.npc ~= nil then
        local chars = liveAddresses(CHARACTER_CLASS)
        if not chars[addrOf(job.npc) or 0] or name(job.npc) ~= job.npcName then job.npc = nil end
    end
    return true
end

-- O NPC ainda está a menos de 'radius' cm da porta do motorista (posição do assento)? Usado pela
-- acomodação da saída para não liberar/entrar em cima dele.
local function npcNearDriverDoor(job, radius)
    if not isValid(job.npc) then return false end
    local okN, np = pcall(function() return job.npc:K2_GetActorLocation() end)
    local okS, sp = pcall(function() return job.seat:K2_GetComponentLocation() end)
    if not (okN and okS and type(np) == "table" and type(sp) == "table"
        and type(np.X) == "number" and type(sp.X) == "number") then return false end
    return dist(np, sp) <= (radius or 150)
end

-- Um passo. Devolve true quando o job terminou.
local function tickJob()
    local job = _G.CARTHEFT_job
    if not job then return true end
    job.ticks = job.ticks + 1
    local ok, why = revalidateJob(job)
    if not ok then
        finishJob(why, "lost") -- não toca em nenhum objeto do job
        return true
    end

    -- Assalto pelo E: o carro só para e o motorista só sai depois do beat da arma/mira.
    -- (a) a ability recusou, (b) arma na mão + mirando depois de AIM_MIN_BEAT_TICKS,
    -- (c) estourou AIM_READY_TIMEOUT_TICKS (nunca trava o jogador), (d) o banco esvaziou.
    if job.phase == "waitAim" then
        local elapsed = job.ticks - (job.aimStartTick or 0)
        local seatEmpty = seatedCharacter(job.seat) == nil
        local ready = seatEmpty
        if not ready then
            if job.aimAccepted == false then
                ready = true
            elseif elapsed >= CONFIG.AIM_READY_TIMEOUT_TICKS then
                ready = true
            elseif elapsed >= CONFIG.AIM_MIN_BEAT_TICKS and playerIsAiming(job.player) then
                ready = true
            end
        end
        if ready then
            stopVehicle(job.vehicle)
            if not seatEmpty then
                -- job.npc pode ter sido zerado pelo revalidateJob: relê do assento antes de
                -- chamar a UFunction (nunca passar nil).
                local drv = seatedCharacter(job.seat)
                if isValid(drv) then job.npc = drv end
                -- Recheca a morte ANTES de qualquer dismount/teleporte: corpo morto não usa o
                -- dismount nativo (não tira) nem pânico; teleporte único.
                if isDeadDriverNow(job.npc) then
                    job.deadDriver = true
                    log("motorista morreu antes da saída: teleporte único")
                    forceExitCharacter(job.seats, job.npc)
                    job.forced = true
                elseif not dismountCharacter(job.npc, CONFIG.PLAY_DISMOUNT_ANIMATION) then
                    forceExitCharacter(job.seats, job.npc)
                    job.forced = true
                end
                job.exitDeadline = job.ticks + CONFIG.DRIVER_EXIT_TIMEOUT_TICKS
            end
            job.phase = "waitDriverExit"
        end
    end

    if job.phase == "waitStop" then
        local sp = vehicleSpeedCms(job.vehicle)
        if seatedCharacter(job.seat) == nil then
            job.phase = "waitDriverExit"      -- banco já vazio: não há o que tirar
        elseif sp <= CONFIG.AIM_EXIT_MAX_SPEED_CMS or job.ticks - (job.stopTick or 0) > CONFIG.AIM_STOP_TIMEOUT_TICKS then
            if isDeadDriverNow(job.npc) then
                job.deadDriver = true
                log("motorista morreu antes da saída: teleporte único")
                forceExitCharacter(job.seats, job.npc)
                job.forced = true
            elseif not dismountCharacter(job.npc, CONFIG.PLAY_DISMOUNT_ANIMATION) then
                forceExitCharacter(job.seats, job.npc)
                job.forced = true
            end
            -- Deadline relativa ao dismount (não ao início do job): o waitStop pode levar 6 s.
            job.exitDeadline = job.ticks + CONFIG.AIM_STOP_TIMEOUT_TICKS
            job.phase = "waitDriverExit"
        end
    end

    -- Motorista morto: a saída do banco espera o gesto de puxar (ou o beat mínimo). O corpo sai
    -- pelo ExitSeatAndTeleportOut nativo, que o coloca na porta; a velocidade é zerada depois.
    if job.phase == "deadPull" then
        if seatedCharacter(job.seat) == nil then
            job.phase = "waitDriverExit" -- corpo já saiu (jogo/outro sistema)
        elseif job.ticks - (job.pullStartTick or job.ticks) >= (job.pullDelayTicks or 1) then
            local drv = seatedCharacter(job.seat)
            if isValid(drv) then
                job.npc = drv
                forceExitCharacter(job.seats, drv) -- teleporte ÚNICO do corpo morto
            end
            -- Morto: nunca re-teleporta (era o que fazia o corpo "deslizar"). Se o teleporte
            -- falhar, o job aborta no deadline em vez de repetir.
            job.forced = true
            job.exitDeadline = job.ticks + CONFIG.DRIVER_EXIT_TIMEOUT_TICKS
            job.phase = "waitDriverExit"
            log("corpo puxado do banco; ragdoll solto na porta")
        end
    end

    if job.phase == "waitDriverExit" then
        local deadline = job.exitDeadline or (job.ticks + CONFIG.DRIVER_EXIT_TIMEOUT_TICKS)
        -- Morreu com o corpo ainda no banco (durante o beat da arma ou a saída nativa): teleporte
        -- ÚNICO, sem fuga/pânico; job.forced impede qualquer re-teleporte depois. Corpo já fora
        -- (assento vazio) nunca entra aqui.
        if not job.deadDriver and seatedCharacter(job.seat) ~= nil and isDeadDriverNow(job.npc) then
            job.deadDriver = true
            log("motorista morreu no banco: teleporte único")
            forceExitCharacter(job.seats, job.npc)
            job.forced = true
        end
        if seatedCharacter(job.seat) == nil then
            -- Morto não foge nem entra em pânico (o MafiaCivilianCombat liga o ragdoll do corpo).
            -- Cobre também o motorista morto DURANTE a saída (o ragdoll é do MCC).
            if not job.deadDriver and isDeadBody(job.npc) then
                job.deadDriver = true
                log("motorista morto durante a saída: sem fuga/pânico")
            end
            if not job.deadDriver then makeNpcFlee(job.npc, job.player) end
            if job.deadDriver then scheduleDeadBodyVelocityZero(job.npc) end
            -- Morto durante a saída: confere o ragdoll depois do job (só zera se virou corpo).
            scheduleDeadBodyCheck(job.npc)
            unlockVehicle(job.vehicle) -- de novo: o jogo pode reavaliar ao liberar o banco
            -- Banco vazio: renova a proteção do job (o carro agora está livre para a entrada).
            protectFromTraffic(job.vehicle, CONFIG.PROTECT_JOB_SEC)
            -- Acomodação: espera o NPC sair de perto da porta antes de liberar/entrar.
            job.phase = "exitSettle"
            job.settleTick = job.ticks
            job.settleCeiling = job.ticks + CONFIG.DRIVER_EXIT_SETTLE_TICKS + 6
        elseif job.ticks > deadline and not job.forced then
            log("motorista não saiu a tempo; forçando ExitSeatAndTeleportOut")
            forceExitCharacter(job.seats, job.npc)
            job.forced = true
        elseif job.ticks > deadline + 6 then
            finishJob("motorista não saiu nem com teleporte", "abort")
            return true
        end
    end

    -- Banco vazio: 2 ticks (500 ms) de acomodação; estende até +6 ticks enquanto o NPC ainda
    -- estiver a <150 cm da porta do motorista (para não liberar/entrar em cima dele).
    if job.phase == "exitSettle" then
        -- Corpo morto: detecta a morte mesmo que o ragdoll só ligue agora e zera a velocidade
        -- horizontal (o "deslizar" para o lado) antes de liberar o carro. O zero também é
        -- reagendado depois do job, quando a física do MCC já estiver ativa.
        if not job.deadDriver and isDeadBody(job.npc) then
            job.deadDriver = true
            log("motorista morto no banco: ragdoll, sem fuga/pânico")
            scheduleDeadBodyVelocityZero(job.npc)
        elseif job.deadDriver and not job.velocityZeroed then
            job.velocityZeroed = zeroDeadBodyVelocity(job.npc)
        end
        local elapsed = job.ticks - (job.settleTick or job.ticks)
        local nearDoor = npcNearDriverDoor(job, 150)
        if (elapsed >= CONFIG.DRIVER_EXIT_SETTLE_TICKS and not nearDoor)
            or job.ticks >= (job.settleCeiling or 0) then
            if job.aimMode then
                -- Veio da arma apontada: o motorista saiu e fugiu; não dispara a entrada nativa,
                -- o jogador decide se entra (E) ou continua apontando/atirando.
                releaseBrakes(job.vehicle)
                finishJob("motorista saiu com a arma apontada; carro livre, E para entrar", "released")
                return true
            end
            if job.aimAssault and not CONFIG.AUTO_ENTER_AFTER_ASSAULT then
                -- Assalto pelo E: carro liberado; o jogador aperta E na porta (entrada nativa).
                releaseBrakes(job.vehicle)
                uiToast(T("Carro livre — E para entrar", "Car is free — E to get in"))
                finishJob("motorista fora; carro livre, aperte E para entrar", "released")
                return true
            end
            job.phase = "waitEntryReady"
            job.readyTick = job.ticks
        end
    end

    -- Espera o prompt nativo ficar disponível; então o dispara (ou deixa para o E do jogador).
    -- E conflitante: a entrada só é disparada depois de ENTRY_READY_GRACE_TICKS com o prompt
    -- pronto, para o E segurado do jogo vencer (o saque do MCC e a entrada nativa dividem a
    -- tecla). Saque/entrada em andamento ou jogador preso: espera, sem disparar por cima.
    if job.phase == "waitEntryReady" then
        if playerIsInVehicle(job.vehicle) then
            finishWithPlayerDriving(job, "jogador entrou pelo prompt em " .. name(job.vehicle))
            return true
        end
        local interaction = readyEnterInteraction(job.vehicle)
        if interaction then
            job.entryReadyTick = job.entryReadyTick or job.ticks
            local assaultRelease = job.aimAssault and not CONFIG.AUTO_ENTER_AFTER_ASSAULT
            if assaultRelease or not CONFIG.AUTO_TRIGGER_NATIVE_ENTRY then
                releaseBrakes(job.vehicle)
                uiToast(T("Carro livre — E para entrar", "Car is free — E to get in"))
                finishJob("carro liberado; aperte E para entrar", "released")
                return true
            end
            -- Carro sem motorista: auto-entrada só dentro da zona da porta; senão libera.
            if CONFIG.AUTO_TRIGGER_REQUIRE_DOOR_ZONE and not playerInEntryZone(job.vehicle, job.player) then
                releaseBrakes(job.vehicle)
                uiToast(T("Chegue à porta do motorista e aperte E.", "Go to the driver's door and press E."))
                finishJob("fora da zona da porta; carro liberado, aperte E na porta", "released")
                return true
            end
            if job.ticks - job.entryReadyTick >= CONFIG.ENTRY_READY_GRACE_TICKS then
                local triggered, why = triggerNativeEntry(job.vehicle, job.player)
                if triggered then
                    job.phase = "waitMounted"
                    job.mountTick = job.ticks
                elseif why == "failed" then
                    finishJob("falha ao disparar a entrada nativa; aperte E", "abort")
                    return true
                end
                -- "conflict"/"notready": o jogo pode estar concluindo o E ou o saque; espera
                -- dentro do prazo (curto longe, longo/45 s perto ou saqueando).
            end
        else
            job.entryReadyTick = nil -- prompt sumiu: a carência recomeça quando ele voltar
        end
        -- Prazo da espera: longo enquanto o jogador está perto ou saqueando (não pode desistir no
        -- meio do saque e restaurar o carro); curto quando ele está longe. Sempre limitado.
        local keepForPlayer = mccIsLooting() or playerNearVehicle(job.vehicle, CONFIG.ENTRY_NEAR_DISTANCE_CM)
        local timeout = keepForPlayer and CONFIG.ENTRY_READY_TIMEOUT_NEAR_TICKS or CONFIG.ENTRY_READY_TIMEOUT_TICKS
        if job.phase == "waitEntryReady" and job.ticks - job.readyTick > timeout then
            -- Plano B: nunca monta o jogador à força. Se o motorista já saiu, deixa o carro
            -- destravado (motor na entrada ligado) para o E nativo quando o prompt aparecer
            -- (perto da porta do motorista); sem motorista tirado, restaura o carro.
            uiToast(T("Chegue à porta do motorista e aperte E.", "Go to the driver's door and press E."), "info")
            if keepForPlayer then
                -- Não restaura nem devolve ao tráfego com o jogador perto/saqueando.
                protectFromTraffic(job.vehicle, CONFIG.PROTECT_GRACE_SEC)
                finishJob("tempo esgotado com o jogador perto ou saqueando; carro deixado como está", "released")
            elseif job.npc ~= nil or job.npcName ~= nil then
                finishJob("prompt de entrada não ficou disponível; carro liberado, chegue à porta do motorista e aperte E", "released")
            else
                finishJob("prompt de entrada não ficou disponível (chegue mais perto da porta e aperte E)", "abort")
            end
            return true
        end
        if not interaction and not job.nudged and job.ticks - job.readyTick > CONFIG.ENTRY_READY_TIMEOUT_TICKS / 2 then
            -- Pede ao BP do carro para reavaliar ocupação e interações (BP_BaseCar_C; ignora se faltar).
            job.nudged = true
            pcall(function() job.vehicle:CheckSeatOccupancy() end)
            pcall(function() job.vehicle:UpdateInteractions() end)
            pcall(function() job.vehicle:EnableEnterInteraction() end)
            log("prompt ainda indisponível; pedindo ao carro para reavaliar as interações")
        end
    elseif job.phase == "waitMounted" then
        if playerIsInVehicle(job.vehicle) then
            finishWithPlayerDriving(job, "jogador ao volante de " .. name(job.vehicle))
            return true
        elseif job.ticks - job.mountTick > CONFIG.MOUNT_TIMEOUT_TICKS then
            finishJob("jogador não entrou a tempo", "abort")
            return true
        end
    end
    return false
end

-- Jogo pausado ou menu de mods aberto: o LoopInGameThreadWithDelay continua rodando durante a
-- pausa; sem este guarda, o job venceria e teleportaria/restauraria o carro atrás do menu.
local function pausedOrMenu()
    local w = UEHelpers.GetWorld()
    local gs = UEHelpers.GetGameplayStatics()
    if isValid(w) and isValid(gs) then
        local ok, paused = pcall(function() return gs:IsGamePaused(w) end)
        if ok and paused == true then return true end
    end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        if ok and open == true then return true end
    end
    return false
end

local function startJob(job)
    local prev = _G.CARTHEFT_job
    if type(prev) == "table" and prev.loop then pcall(CancelDelayedAction, prev.loop) end
    job.ticks = 0
    _G.CARTHEFT_job = job
    if _G.CARTHEFT_TEST_MODE then return end -- teste pela ponte: tick manual
    job.loop = LoopInGameThreadWithDelay(CONFIG.POLL_MS, function()
        -- Este loop pertence a este job: se outro job (ou nenhum) tomou o lugar, se cancela.
        if _G.CARTHEFT_job ~= job then
            if job.loop then pcall(CancelDelayedAction, job.loop) end
            return true
        end
        -- Pausa/menu: não avança ticks (dismount/timeout não podem rodar atrás do menu).
        if pausedOrMenu() then return false end
        local ok, done = pcall(tickJob)
        if not ok then
            log("ERRO no tick: " .. tostring(done))
            finishJob("erro", "lost")
            return true
        end
        return done
    end)
end

---------------------------------------------------------------------------
-- Entrada principal (tecla)
---------------------------------------------------------------------------
-- Inicia o roubo de um carro já escolhido. aimMode = true quando veio da arma apontada:
-- nesse caso o job termina quando o motorista sai (carro livre), sem disparar a entrada nativa.
local function tryStartTheft(player, vehicle, d, aimMode)
    if _G.CARTHEFT_job then return end
    if not isActive() then return end
    if not (isValid(player) and isValid(vehicle)) then return end
    if playerIsInVehicle(vehicle) then return end

    local seats = getSeatsComponent(vehicle)
    if not seats then
        log("sem UH13SeatsComponent: " .. name(vehicle))
        return
    end
    local seat, seatId = getDriverSeat(seats)
    if not seat then
        log("sem banco de motorista: " .. name(vehicle))
        return
    end

    -- Carro vazio: NÃO é roubo. Entrada, saída e prompt são do jogo nativo (inclusive o E de
    -- quem já está dentro); sem job, sem soltar do tráfego, sem destravar e sem proteger.
    local npc = seatedCharacter(seat)
    if npc == nil then
        -- Carro estacionado de cenário (LivingWorld) nasce com a entrada travada pelo jogo
        -- (IsPlayerEnteringBlocked / IsMiscPlayerInteractionsBlocked = true): o E nativo não faz
        -- nada e antes o mod também não (bug 2026-11-28, "carro de cenário que não consigo
        -- roubar"). Destranca com o mesmo unlockVehicle verificado ao vivo e o jogador aperta E
        -- de novo na porta. Mesmas salvaguardas de missão/contexto do roubo com motorista.
        local entBlocked, miscBlocked = false, false
        pcall(function() entBlocked = vehicle:IsPlayerEnteringBlocked() == true end)
        pcall(function() miscBlocked = vehicle:IsMiscPlayerInteractionsBlocked() == true end)
        if CONFIG.UNLOCK_PARKED_CARS and (entBlocked or miscBlocked) then
            local unsafe = unsafeContextReason(player)
            local missionCtx = _G.CARTHEFT_mode ~= "always" and inMissionContext()
            local ineligible = (not unsafe) and vehicleIneligibleReason(vehicle, missionCtx) or nil
            if unsafe or ineligible then
                log("carro estacionado travado, não destranca: " .. tostring(unsafe or ineligible))
                feedback("protected", "Este carro não pode ser roubado aqui.", "This car can't be stolen here.", 8)
                return
            end
            unlockVehicle(vehicle)
            log(string.format("carro estacionado destrancado: %s (entrada %s, interações %s)",
                name(vehicle), tostring(entBlocked), tostring(miscBlocked)))
            feedback("unlocked", "Carro destrancado. Aperte E para entrar.", "Car unlocked. Press E to get in.", 3)
            return
        end
        logOnce("empty-car", "carro sem motorista: o jogo cuida da entrada/saída (nenhum job)", 10)
        return
    end

    -- E conflitante (saque do MCC, jogador preso a um veículo ou entrada nativa em andamento):
    -- só importa quando o mod realmente vai tirar um motorista. Carro vazio já retornou acima.
    local conflict = entryConflictReason(vehicle, player)
    if conflict then
        logOnce("entry-conflict:" .. conflict, "não inicia o roubo: " .. conflict)
        return
    end

    -- Salvaguardas da política de missões (antes de tocar em qualquer coisa do carro).
    local unsafe = unsafeContextReason(player)
    if unsafe then
        log("não age: " .. unsafe)
        feedback("unsafe", "Não dá para roubar agora.", "Can't steal right now.", 5)
        return
    end
    local missionContext = _G.CARTHEFT_mode ~= "always" and inMissionContext()
    local ineligible = vehicleIneligibleReason(vehicle, missionContext)
    if ineligible then
        log("não age em " .. name(vehicle) .. ": " .. ineligible)
        feedback("protected", "Este carro não pode ser roubado aqui.", "This car can't be stolen here.", 8)
        return
    end

    local speed = vehicleSpeedCms(vehicle)
    local maxSpeed = aimMode and CONFIG.AIM_MAX_SPEED_CMS or CONFIG.MAX_STEAL_SPEED_CMS
    if speed > maxSpeed then
        log(string.format("carro rápido demais (%.0f cm/s)", speed))
        feedback("fast", "Carro rápido demais para roubar.", "Car is moving too fast to steal.", 5)
        return
    end

    log(string.format("alvo %s a %.0f cm, banco %s, motorista %s",
        name(vehicle), d, tostring(seatId), npc and name(npc) or "nenhum"))
    -- Estado original, para restaurar se o roubo não terminar (também em arquivo: recarga).
    local okB, wasBlocked = pcall(function() return vehicle:IsPlayerEnteringBlocked() end)
    local restore = {
        vehicleName = name(vehicle),
        wasBlocked = okB and wasBlocked == true,
        origStartOnEntry = readBool(vehicle, "bStartEngineOnEntry"),
    }
    savePending(restore)

    -- Antes de frear: o tráfego para de dirigir, de trocar rota e de remover este carro.
    releaseFromTraffic(vehicle)
    -- Proteção desde o início do job: se ele vencer durante um saque, o tráfego não pode remover
    -- o carro nem religá-lo à rota (incidente de 27/11).
    protectFromTraffic(vehicle, CONFIG.PROTECT_JOB_SEC)
    unlockVehicle(vehicle)

    local world = UEHelpers.GetWorld()
    local job = {
        player = player, vehicle = vehicle, seats = seats, seat = seat, seatId = seatId, npc = npc,
        worldAddr = addrOf(world), playerAddr = addrOf(player),
        vehicleName = name(vehicle), npcName = npc and name(npc) or nil,
        restore = restore, aimMode = aimMode == true, ticks = 0,
    }
    if npc then
        -- Morto sentado (pose de morte sobre o volante, do MafiaCivilianCombat): o dismount
        -- nativo não o tira do assento (verificado ao vivo); ExitSeatAndTeleportOut tira, e o
        -- combate liga o ragdoll do corpo em até 0,5 s. Verificar ANTES de sacar a arma.
        local mcc = rawget(_G, "MCC_API")
        -- Fonte: isDeadInVehicle (MCC); ragdoll como fallback. Verificar ANTES de qualquer saída.
        local deadDriver = isDeadDriverNow(npc)
        -- Houve motorista e não veio do modo "arma apontada" (nesse o jogador já está mirando):
        -- ao fim o carro é liberado e o jogador aperta E na porta (decisão do usuário).
        job.aimAssault = not aimMode
        job.deadDriver = deadDriver
        if deadDriver then
            stopVehicle(vehicle)
            if CONFIG.DEAD_DRIVER_PULL_OUT then
                -- Puxão: gesto de montage no jogador + saída do banco depois de um beat curto.
                -- A extração não depende da animação (se ela não tocar, o beat continua); o
                -- forceExit acontece no tick seguinte ao prazo e o job tem deadline.
                job.pullStartTick = job.ticks
                playPullOutAnimation(player)
                job.pullDelayTicks = math.max(1, CONFIG.DEAD_DRIVER_PULL_MIN_TICKS)
                job.phase = "deadPull"
                log(string.format("motorista morto: puxando o corpo (saída em %d ticks)",
                    job.pullDelayTicks))
            else
                log("motorista morto: tirando o corpo com ExitSeatAndTeleportOut")
                forceExitCharacter(seats, npc)
                job.forced = true
                job.exitDeadline = job.ticks + CONFIG.DRIVER_EXIT_TIMEOUT_TICKS
                job.phase = "waitDriverExit"
                scheduleDeadBodyVelocityZero(npc)
            end
        elseif aimMode then
            -- Arma apontada: o carro pode estar andando. Freia e espera baixar a velocidade
            -- antes de tocar a saída nativa (a animação não completa com o carro em movimento).
            stopVehicle(vehicle)
            job.phase = "waitStop"
            job.stopTick = job.ticks
        elseif CONFIG.DRAW_WEAPON_ON_THEFT ~= false and type(mcc) == "table"
            and type(mcc.drawWeaponAndAim) == "function" then
            -- Assalto pelo E: saca a arma e mira no motorista; o carro só é parado e o motorista
            -- só sai depois do beat (waitAim). O jogador nunca fica com input bloqueado.
            local ok, res = pcall(mcc.drawWeaponAndAim, player, npc)
            job.aimAccepted = ok and res == true
            job.aimStartTick = job.ticks
            job.phase = "waitAim"
            log("assalto: sacando a arma/mirando no motorista antes da saída")
        else
            stopVehicle(vehicle)
            -- Recheca a morte imediatamente antes do dismount (corrida com o combate).
            if isDeadDriverNow(npc) then
                job.deadDriver = true
                log("motorista morreu antes da saída: teleporte único")
                forceExitCharacter(seats, npc)
                job.forced = true
            elseif not dismountCharacter(npc, CONFIG.PLAY_DISMOUNT_ANIMATION) then
                forceExitCharacter(seats, npc)
                job.forced = true
            end
            job.exitDeadline = job.ticks + CONFIG.DRIVER_EXIT_TIMEOUT_TICKS
            job.phase = "waitDriverExit"
        end
    else
        job.phase = "waitEntryReady"
        job.readyTick = 0
    end
    startJob(job)
end

-- E perto do carro (o fluxo antigo): só o carro que a câmera está mirando, a até 4,5 m.
local function onStealKey()
    if _G.CARTHEFT_job then return end
    if not isActive() then return end
    local player = getPlayer()
    if not player then return end
    local vehicle, d = findNearestVehicle(player, true)
    if not vehicle then return end
    tryStartTheft(player, vehicle, d, false)
end

-- Arma apontada para o motorista: ele para o carro, sai pela animação nativa e foge; o carro
-- fica livre (sem disparar a entrada). Mesma detecção de "arma apontada" do combate a civis.
local aimCooldown = {}
local function aimTick()
    if CONFIG.AIM_STEAL ~= true then return end
    if _G.CARTHEFT_job or not isActive() then return end
    local player = getPlayer()
    if not player then return end
    -- A pé: se o pawn está preso a um ator (banco de carro), não é um roubo a pé.
    local attach = nil
    pcall(function() attach = player:GetAttachParentActor() end)
    if isValid(attach) then return end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local okOpen, open = pcall(menu.IsOpen)
        if okOpen and open then return end
    end
    if not playerIsAiming(player) then return end
    local ppos = player:K2_GetActorLocation()
    local best, bestD = nil, CONFIG.AIM_MAX_DISTANCE_CM
    for _, v in ipairs(getAllVehicles()) do
        local d = dist(ppos, v:K2_GetActorLocation())
        if d < bestD and isLookingAt(v, CONFIG.AIM_LOOK_MIN_COS) then
            local seats = getSeatsComponent(v)
            local seat = seats and getDriverSeat(seats)
            if seat and seatedCharacter(seat) then best, bestD = v, d end
        end
    end
    if not best then return end
    local key = addrOf(best)
    if not key then return end
    local nowS = os.time()
    if aimCooldown[key] and nowS - aimCooldown[key] < CONFIG.AIM_COOLDOWN_S then return end
    aimCooldown[key] = nowS
    log(string.format("arma apontada para o motorista de %s a %.0f cm: mandando sair", name(best), bestD))
    tryStartTheft(player, best, bestD, true)
end

-- Aplica o modo (menu F12). Um roubo em andamento termina normalmente (ele mesmo restaura o carro);
-- desligado, o E deixa de iniciar roubos.
local function setMode(mode)
    if mode ~= "auto" and mode ~= "always" and mode ~= "off" then mode = "auto" end
    _G.CARTHEFT_mode = mode
    freeRideCache.at = -math.huge
    local suffix = ""
    if _G.CARTHEFT_mode == "auto" then
        suffix = " (modo do jogo: " .. tostring(progressionModeName()) .. ")"
    end
    log("modo: " .. _G.CARTHEFT_mode .. suffix)
end

local function inGameThread(label, fn)
    return function()
        ExecuteInGameThread(function()
            local ok, err = pcall(fn)
            if not ok then log("ERRO em " .. label .. ": " .. tostring(err)) end
        end)
    end
end

-- Carregamento: se o estado Lua anterior morreu no meio de um roubo (recarga do MafiaFreeRide),
-- restaura o carro que ficou destravado. Espera o mundo e uns segundos (o jogador pode estar
-- no meio da animação de entrada), tenta por até ~2 min e desiste limpando o arquivo.
local RESTORE_POLL_MS, RESTORE_MIN_TRIES, RESTORE_MAX_TRIES = 2000, 4, 60
local function startPendingRestore()
    if rawget(_G, "CARTHEFT_restoreLoop") then pcall(CancelDelayedAction, _G.CARTHEFT_restoreLoop) end
    _G.CARTHEFT_restoreLoop = nil
    if not readPending() then return end
    local tries = 0
    local handle
    handle = LoopInGameThreadWithDelay(RESTORE_POLL_MS, function()
        if pausedOrMenu() then return end
        tries = tries + 1
        local done = false
        local ok, err = pcall(function()
            local rec = readPending()
            if not rec or _G.CARTHEFT_job then done = true return end
            if tries < RESTORE_MIN_TRIES or not getPlayer() then
                if tries >= RESTORE_MAX_TRIES then clearPending() done = true end
                return
            end
            for _, v in ipairs(getAllVehicles()) do
                if isValid(v) and name(v) == rec.vehicleName then
                    restoreVehicle(v, rec)
                    break
                end
            end
            clearPending()
            done = true
        end)
        if not ok then
            log("ERRO na restauração pendente: " .. tostring(err))
            done = true
        end
        if done then
            pcall(CancelDelayedAction, handle)
            _G.CARTHEFT_restoreLoop = nil
        end
        return done
    end)
    _G.CARTHEFT_restoreLoop = handle
end
if not _G.CARTHEFT_TEST_MODE then startPendingRestore() end

-- Loop da arma apontada (500 ms). Fica sempre ativo e aimTick checa CONFIG.AIM_STEAL: ligar a
-- opção no F12 passa a funcionar na hora (antes o loop só existia se a opção já estivesse ligada
-- no carregamento). Recarregar cancela o anterior; a geração evita dois loops vivos.
if not _G.CARTHEFT_TEST_MODE then
    if rawget(_G, "CARTHEFT_AIM_LOOP") then pcall(CancelDelayedAction, _G.CARTHEFT_AIM_LOOP) end
    local gen = {}
    _G.CARTHEFT_AIM_GEN = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.AIM_LOOP_MS, function()
        if rawget(_G, "CARTHEFT_AIM_GEN") ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        local ok, err = pcall(aimTick)
        if not ok then log("ERRO arma apontada: " .. tostring(err)) end
        return false
    end)
    _G.CARTHEFT_AIM_LOOP = handle
end

if not _G.CARTHEFT_TEST_MODE and not _G.CARTHEFT_keysRegistered then
    _G.CARTHEFT_keysRegistered = true
    -- Despacho via _G.CARTHEFT: recarregar o arquivo troca a implementação sem registrar
    -- as teclas de novo (o UE4SS não tem como remover um keybind).
    RegisterKeyBind(CONFIG.STEAL_KEY, CONFIG.STEAL_MODIFIERS,
        inGameThread("roubo", function() _G.CARTHEFT.onStealKey() end))
end

-- Exposto para teste pela ponte (_G.CARTHEFT_TEST_MODE = true antes do dofile).
_G.CARTHEFT = {
    CONFIG = CONFIG,
    onStealKey = onStealKey,
    tryStartTheft = tryStartTheft,
    aimTick = aimTick,
    playerIsAiming = playerIsAiming,
    tick = tickJob,
    setMode = setMode,
    cycleMode = function() end, -- Ctrl+F9 saiu (menu F12); keybind antigo de um estado já carregado vira no-op
    isFreeRide = isFreeRide,
    progressionModeName = progressionModeName,
    findNearestVehicle = findNearestVehicle,
    isLookingAt = isLookingAt,
    releaseFromTraffic = releaseFromTraffic,
    releaseBrakes = releaseBrakes,
    stopVehicle = stopVehicle,
    getSeatsComponent = getSeatsComponent,
    getDriverSeat = getDriverSeat,
    seatedCharacter = seatedCharacter,
    gameHandlesEntry = gameHandlesEntry,
    unlockVehicle = unlockVehicle,
    mountCharacter = mountCharacter, -- só NPC
    readyEnterInteraction = readyEnterInteraction,
    triggerNativeEntry = triggerNativeEntry,
    dismountCharacter = dismountCharacter,
    forceExitCharacter = forceExitCharacter,
    playPullOutAnimation = playPullOutAnimation,
    zeroDeadBodyVelocity = zeroDeadBodyVelocity,
    isDeadBody = isDeadBody,
    isDeadDriverNow = isDeadDriverNow,
    scheduleDeadBodyVelocityZero = scheduleDeadBodyVelocityZero,
    scheduleDeadBodyCheck = scheduleDeadBodyCheck,
    makeNpcFlee = makeNpcFlee,
    inMissionContext = inMissionContext,
    findStatic = findStatic,
    getAllVehicles = getAllVehicles,
    isJobActive = isJobActive,
    unsafeContextReason = unsafeContextReason,
    vehicleIneligibleReason = vehicleIneligibleReason,
    actorTags = actorTags,
    readPending = readPending,
    restoreVehicle = restoreVehicle,
}

-- Menu F12 (MafiaFreeRide)
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function" then
        bus.registerModule({
            id = CONFIG.MODULE_ID,
            name = T("Roubo de carros", "Car theft"),
            isEnabled = function() return _G.CARTHEFT_mode ~= "off" end,
            setEnabled = function(v) setMode(v and (_G.CARTHEFT_activeMode or "auto") or "off") end,
            options = {
                {
                    id = "mode", name = T("Modo", "Mode"), kind = "choice", values = { "auto", "always" },
                    labels = { auto = T("auto (salvaguardas)", "auto (safeguards)"), always = T("sempre (teste)", "always (testing)") },
                    get = function() return _G.CARTHEFT_activeMode or "auto" end,
                    set = function(v)
                        if v ~= "auto" and v ~= "always" then error("modo inválido: " .. tostring(v)) end
                        _G.CARTHEFT_activeMode = v
                        if _G.CARTHEFT_mode ~= "off" then setMode(v) end
                    end,
                },
                {
                    id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                    get = function() return CONFIG.MISSIONS_ENABLED == true end,
                    set = function(v) CONFIG.MISSIONS_ENABLED = v == true; freeRideCache.at = -math.huge end,
                },
                {
                    id = "aim_steal", name = T("Arma apontada tira o motorista", "Aiming a gun pulls the driver out"), kind = "bool",
                    get = function() return CONFIG.AIM_STEAL == true end,
                    set = function(v)
                        CONFIG.AIM_STEAL = v == true
                        -- o loop já está ativo; a flag é lida a cada passo (e o menu persiste)
                        log("arma apontada tira o motorista: " .. (CONFIG.AIM_STEAL and "ligada" or "desligada"))
                    end,
                },
            },
        })
    end
end

log("carregado. E perto de um carro = entrar/roubar | modo " .. _G.CARTHEFT_mode .. " (menu F12)")
