-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaTraffic/Scripts/main.lua. Não editar.
-- MafiaTraffic: tráfego de veículos com motorista NPC no Free Ride.
--
-- Como funciona (detalhes, offsets e evidências ao vivo em notes/traffic.md):
--   * Rua = spline de veículo do "Living World" do jogo (BP_LivingWorldSpline_C, só os que têm
--     peso Car/Truck > 0) e, se estiverem carregadas, ruas da roadmap nativa (AH13RoadmapRoad).
--   * Carro e motorista são criados pelos spawners do próprio jogo (BP_Spawner_Vehicle_*_C e
--     BP_Spawner_Char_Civ_*_C, bAutoSpawn=true): AH13Vehicle (BP_BaseCar_C) e NPC civil normal
--     (BP_CivilianMale_C com BP_CivilianController_C).
--   * O motorista entra no banco 0 (IsDriverSeat) com UH13SeatComponent:EnterSeat, igual ao
--     BPFL_Vehicle.VehicleEnterLeave do jogo.
--   * A direção é a IA nativa do AH13Vehicle: FollowSplinePath / FollowRoadmap, com
--     SetAISpeedLimit (cm/s) e SetPathTargetOffset (faixa da direita).
--   * Carro de tráfego: tag de ator "MafiaTraffic". Motorista: tag "MafiaTrafficDriver".
--   * Objetos guardados entre ticks só são tocados se o endereço deles aparece no
--     GetAllActorsOfClass do tick (GetAddress não lê a memória do objeto; IsValid num ator
--     já liberado pode ler memória solta). Troca de mundo (nome ou endereço) esvazia tudo
--     sem tocar nos objetos, com uma exceção: carro protegido (API ProtectVehicle) ou com o
--     jogador dentro é guardado como retrato Lua (nome, classe, posição, rotação) e
--     readotado/recriado no mundo novo (ver checkWorld/tryRespawnProtected).
--   * API entre mods no mesmo estado Lua (MafiaFreeRide): _G.MafiaTraffic.ReleaseVehicle(v)
--     solta o carro do controle do tráfego (usado pelo MafiaCarTheft no início do roubo).
--
-- Liga/desliga, densidade e missões: menu F12 do MafiaFreeRide (config.ini, seção "traffic").
-- Teste pela ponte: _G.TRAFFIC_TEST_MODE = true antes do dofile (sem teclas nem loop;
-- _G.MafiaTraffic.Tick() roda um passo; logs também em _G.TRAFFIC_logbuf).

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
    -- Liga/desliga, densidade e missões vêm do menu F12 (MafiaFreeRide/config.ini, seção
    -- "traffic": enabled, density, missions). Sem teclas próprias (Shift+F9/Shift+F11 saíram).
    MenuId = "traffic",
    MenuName = T("Tráfego", "Traffic"),

    -- Máximo de carros de tráfego vivos, por nível de densidade. O menu grava o valor do
    -- Free Ride (3/6/10/14); em missão vale o mesmo nível em MissionDensityLevels.
    DensityLevels = { 3, 6, 10, 14 },
    DefaultDensityIndex = 2,

    -- Liga sozinho no Free Ride e, se EnableInMissions, também nas missões (com densidade
    -- menor). Verificado ao vivo: no Free Ride a tag de progressão é "Progression.Mode.FreeRide";
    -- qualquer outra tag válida conta como missão.
    AutoByGameMode = true,
    FreeRideTagMatch = "freeride",       -- trecho (minúsculo) procurado no nome da tag
    EnableInMissions = true,             -- política de missões do coordenador (padrão ligado)
    MissionDensityLevels = { 1, 2, 4, 6 }, -- máximo em missão, por nível de densidade

    -- Salvaguardas (Free Ride e missões): sem spawn, e carros fora da vista removidos,
    -- durante cinemáticas, com o input do jogador bloqueado pelo jogo, e (em missão) com
    -- um veículo roteirizado da missão por perto.
    SuspendInCinematics = true,
    ScriptedVehicleRadius = 25000,       -- cm: veículo de IA seguindo spline que não é do tráfego
    ObjectiveClearRadius = 12000,        -- cm: não nasce carro perto de marcador de objetivo
    ObjectiveIconClass = "/Script/H13MissionSystem.H13ObjectiveIconActor",
    CinematicSubsystemClass = "/Script/H13Cinematic.H13CinematicSubsystem",
    CinematicTriggerClass = "/Script/H13Cinematic.H13CinematicTrigger",

    UpdateIntervalMs = 1000,
    RoadRefreshSec = 6,                  -- releitura das ruas carregadas (World Partition)
    MaxSpawnsPerUpdate = 1,
    SpawnTimeoutSec = 12,                -- desiste de um spawn que não completou

    -- Distâncias em cm (horizontal).
    SpawnMinDistance = 9000,
    SpawnMaxDistance = 22000,
    DespawnDistance = 30000,
    ViewConeCos = 0.35,                  -- dot(câmera, direção) acima disso = "na vista"
    -- Nunca nasce no cone da câmera (bug: carro parado aparecendo na frente do jogador que
    -- dirigia rápido). Com o jogador em movimento:
    SpawnLeadTime = 7,                   -- s: distância mínima = velocidade do jogador * isto
    SpawnRingWidth = 13000,              -- cm: anel de spawn = [mínimo, mínimo + isto] (ou o Max)
    SpawnAheadCos = 0.5,                 -- movendo: nada a menos de 60° da direção de marcha
    SpawnAheadMinSpeed = 300,            -- cm/s: abaixo disto o jogador conta como parado
    FreshStuckSec = 3,                   -- recém-solto parado por isto (fora da vista): remove
    FreshWindowSec = 15,                 -- "recém-solto" = até isto depois de começar a andar
    MinGapBetweenCars = 3000,
    -- Rua que passa a menos disto do jogador: o carro nasce indo na direção dele (ver
    -- findSpawnPoint) e essas ruas têm esta chance de serem escolhidas primeiro.
    PassByDistance = 6000,
    PassByPreference = 0.75,
    PassByMaxNear = 3,                   -- com isso de carros a <1,5*PassByDistance, sem preferência
    JamHiddenSec = 20,                   -- parado (qualquer motivo) e fora da vista: remove
    -- Parado na vista: NUNCA Destroy (auditoria P0-5). Aos 45 s tenta ré/reroute de novo; se
    -- seguir sem saída por mais JamVisibleGiveUpSec, releaseCar (vira carro abandonado).
    -- (2026-11-28) Na vista o carro também NUNCA é abandonado: aos JamAnySec tenta ré/reroute;
    -- JamVisibleGiveUpSec depois, "segue a vida" (moveOn: outra rota ou retoma a própria, com
    -- licença para contornar pela esquerda) e o ciclo recomeça.
    JamAnySec = 20,
    JamVisibleGiveUpSec = 15,            -- s depois da nova tentativa na vista até moveOn
    GoAroundSec = 12,                    -- s com licença para contornar pela esquerda após moveOn
    ReadoptAfterSec = 5,                 -- s: carro abandonado por engarrafamento volta a dirigir
    MoveOnMinGapSec = 10,                -- s mínimos entre dois moveOn do mesmo carro
    PedStepAsideAfterSec = 2.5,          -- s parado diante de um civil na pista: ele sai da frente
    PedStepAsideRepeatSec = 4,           -- s entre pedidos ao mesmo carro
    PedStepAsideDist = 350,              -- cm para o lado
    PerfFrozenTag = "H13.Perf.Frozen",   -- tag do LOD de IA nativo: NPC não anda
    PedNudgeMinPlayerDist = 4000,        -- cm: teleporte curto de NPC congelado só longe do jogador

    -- Trechos estreitos (medidos por amostra do spline): corredores em volta de uma linha de
    -- pontos no mundo. Em San Celeste a rua da praça é um corredor de ~120 m entre prédios, de
    -- via única na prática; dois sentidos ali se travavam (medido ao vivo em 26/11 22:49: 12
    -- de 14 carros parados no mesmo spline, fila de ~60 m). Regras:
    --  * nada nasce dentro do corredor nem a menos de NarrowSpawnBuffer da borda;
    --  * passagem alternada: um sentido por vez, prioridade para quem espera há mais tempo;
    --    no máximo NarrowMaxInside carros do sentido ativo dentro do trecho;
    --  * dentro do trecho a velocidade cai para o limite da zona;
    --  * parado dentro do trecho e fora da vista por NarrowJamHiddenSec: removido.
    -- O corredor é avaliado nos pontos amostrados do spline (spawn) e na posição de cada carro.
    NarrowZones = {
        {
            name = "SanCeleste_praca",
            -- Centro da rua tirado dos samples ao vivo do LivingWorldSpline que passa a 14 m da
            -- praça (BP_LivingWorldSpline_...1327808636, d≈495000..513000). Cobre as posições
            -- dos 12 carros parados no engarrafamento (46 a 243 cm do eixo).
            points = {
                { X = 551, Y = -41687, Z = 15228 },
                { X = 558, Y = -44676, Z = 15458 },
                { X = 250, Y = -46134, Z = 15477 },
                { X = -1086, Y = -48819, Z = 15471 },
                { X = -2892, Y = -51197, Z = 15519 },
                { X = -3902, Y = -52309, Z = 15499 },
            },
            radius = 900,        -- cm: meia-largura do corredor (rua + calçada)
            zTolerance = 2500,   -- cm: outro nível (ponte/viaduto) não conta
            maxInside = 2,       -- carros do mesmo sentido dentro do trecho
            speed = 650,         -- cm/s (~23 km/h) dentro do trecho
        },
    },
    NarrowSpawnBuffer = 1200,   -- cm: também não nasce perto da boca do trecho
    NarrowHoldDistance = 2500,  -- cm antes do trecho em que o carro sem preferência espera
    NarrowReleaseSec = 2.5,     -- trecho sem carro do sentido ativo por isto: libera o outro
    -- Tempo máximo de verde por sentido + detecção de falta de progresso (auditoria P0-3:
    -- o lock não tinha prazo e o carro do sentido oposto ficava a limite 1 no meio do corredor).
    NarrowMaxGreenSec = 20,     -- s: libera o sentido (dá preferência ao outro que espera)
    NarrowStallSec = 6,         -- s sem o carro da frente avançar NarrowStallMove
    NarrowStallMove = 300,      -- cm
    NarrowFrontStopSec = 3,     -- s com o carro da frente parado dentro: não entra outro
    NarrowExitProbe = 800,      -- cm além da boca oposta: saída bloqueada se houver carro parado
    NarrowWaitMaxSec = 25,      -- esperando fora do trecho, fora da vista: remove
    NarrowJamHiddenSec = 12,    -- parado dentro do trecho, fora da vista: remove
    NarrowZoneZTolerance = 2500,
    NarrowDefaultSpeed = 650,
    NarrowDefaultMaxInside = 2,

    -- Rotas novas (splines de cenário/carroça): a primeira que recebe carro fica em prova e
    -- precisa andar RouteProbationMove cm em RouteProbationSec, com velocidade média mínima
    -- RouteProbationSpeed (auditoria P1-7: 10 m em 8 s aprovava até um carro arrastado).
    RouteProbationSec = 10,
    RouteProbationMove = 1500,
    RouteProbationSpeed = 150,           -- cm/s de velocidade média mínima na prova

    -- Política de sentido das rotas (auditoria P0-2/P1-7). A largura vem de
    -- UH13VehicleSplinePath.RightClearance/LeftClearance quando o componente expõe os arrays
    -- (FH13VehiclePathClearanceCurveKey {Distance, Clearance}, SDK H13Vehicles.hpp). Largura
    -- desconhecida = mão única no sentido natural da spline: nunca sorteia contramão às cegas.
    AllowTwoWay = true,                  -- menu F12 "Mão dupla em rua larga" (ini two_way)
    TwoWayMinWidth = 700,                -- cm: largura mínima (minRight + minLeft) para dois sentidos
    VehicleSplinePathClass = "/Script/H13Vehicles.H13VehicleSplinePath",
    PedPredictSec = 0.5,                 -- s: pedestre/jogador a pé é previsto por isto (vLead = 0)

    SampleStep = 1500,                   -- passo ao varrer cada spline
    SpawnHeightOffset = 60,
    DriverSpawnSideOffset = 300,         -- o NPC nasce ao lado do carro e é sentado em seguida

    -- Fontes de rua.
    -- Caminhos completos das classes: a busca é por GetAllActorsOfClass (nunca FindAllOf no
    -- loop: FindAllOf varre o GUObjectArray e crashou o jogo durante spawns assíncronos).
    UseRoadmap = false,                  -- FollowRoadmap nunca foi testado (0 ruas carregadas)
    RoadmapClass = "/Script/H13Vehicles.H13RoadmapRoad",
    -- Classes do "conjunto vivo" de cada tick (verificadas ao vivo: 1 veículo, 14 Character,
    -- 5 spawners e 12 splines no NeroWorld).
    VehicleClass = "/Script/H13Vehicles.H13Vehicle",
    CharacterClass = "/Script/Engine.Character",
    SpawnerClass = "/Script/Nero.NeroActorSpawner",
    SplineActorClasses = { "/Game/Nero/Blueprints/Developer/WorldUtilities/BP_LivingWorldSpline.BP_LivingWorldSpline_C" },
    -- Os 12 LivingWorldSplines estão todos numa célula só (campo); a NeroWorld não tem nenhum
    -- AH13RoadmapRoad (varredura das 30.696 células geradas). Na cidade, as trilhas possíveis são
    -- os splines de cena de veículo (BP_Vehicle_Spline_C e o filho _LW_C, que seguem as ruas) e
    -- as rotas de carroça (BP_Horse_Spline_C / _LW_C), que também são caminhos de rua. Usados só
    -- como geometria (o mod nunca chama nada neles), só no Free Ride (em missão podem ser da
    -- missão), e ignorados se estiverem ativos agora (Started == true).
    -- BP_HorsePathInstanceComponent_C é um componente (não aparece no GetAllActorsOfClass); o
    -- spline dele fica nos atores BP_Horse_Spline_LW_C, que já estão na lista.
    ExtraSplineSources = {
        { class = "/Game/Nero/Core/Vehicles/BP_Vehicle_Spline.BP_Vehicle_Spline_C", freeRideOnly = true, minLength = 15000 },
        { class = "/Game/Nero/Core/Vehicles/BP_Vehicle_Spline_LW.BP_Vehicle_Spline_LW_C", freeRideOnly = true, minLength = 15000 },
        -- Rotas de carroça: o carro segue a IA de spline nativa. Não validadas ao vivo (a cidade
        -- não estava mensurável na sessão); a primeira rota que receber carro fica em prova
        -- (RouteProbationSec/RouteProbationMove) e é descartada se o carro não andar.
        -- Auditoria P1-7: carroça pode ser estreita demais para um carro; só entram com a opção
        -- F12 "Rotas de carroça" (ini cart_routes) ligada, e a regra de largura ainda vale.
        { class = "/Game/Nero/Horses/Core/BP_Horse_Spline.BP_Horse_Spline_C", freeRideOnly = true, minLength = 8000, probation = true, cart = true },
        { class = "/Game/Nero/Horses/Core/BP_Horse_Spline_LW.BP_Horse_Spline_LW_C", freeRideOnly = true, minLength = 8000, probation = true, cart = true },
    },
    AllowCartRoutes = true,              -- menu F12 "Rotas de carroça" (ini cart_routes); padrão ligado (pedido 28/11)
    -- Rotas próprias (kind="custom"): pontos no leito da rua (navmesh ou medidos à mão), sem
    -- depender de spline do jogo. Cada rota vira um ator vazio com USplineComponent (padrão do
    -- MafiaPolice) guardado no estado do mod. Vazio por padrão: a rota medida para San Celeste
    -- entra por _G.MafiaTraffic.AddCustomRoute (seção 12 das notas). Sentido único (rua estreita).
    UseCustomRoutes = true,
    CustomRoutes = {},
    CustomRouteTag = "MafiaTrafficRoute",
    CustomRouteSpeed = 650,              -- cm/s padrão de rota custom (~23 km/h)
    CustomRouteMinPoints = 2,
    CustomRouteMaxPoints = 64,
    CustomRouteMinLength = 8000,         -- cm
    CustomRouteMaxLength = 50000,        -- cm (200–500 m)
    CustomRouteMaxSlope = 0.33,          -- |dz| / distância horizontal entre pontos
    CustomRouteMaxZJump = 200,           -- cm entre pontos consecutivos
    CustomRouteMaxTotalRise = 1000,      -- cm de subida/descida acumulada
    CustomRouteLengthTolerance = 0.10,   -- spline vs polilinha

    ExtraSplineMinLength = 15000,        -- cm: trilhas curtas (manobras de cena) não servem
    SplineComponentClass = "/Script/Engine.SplineComponent",
    MissionSubsystemClass = "/Script/H13MissionSystem.H13MissionSubsystem",
    -- Só usa splines cujo mapa Probabilities tenha peso > 0 numa destas chaves
    -- (as outras chaves são Horse, Cart, Pedestrian).
    SplineVehicleKeys = { "Car", "Truck" },
    -- Trilhas de cavalo: LivingWorldSplines com Car/Truck/Cart = 0 e Horse > 0 (3 na NeroWorld,
    -- medido ao vivo em 28/11). O jogo só põe cavalo nelas; com a opção F12 "Trilhas de cavalo"
    -- (ini horse_trails) ligada, entram como rua de carro em prova (RouteProbation*). Uma delas,
    -- ..._1893539470 (2,4 km, perto de -8800,-78000), foi aprovada ao vivo pelo usuário.
    AllowHorseTrails = true,             -- padrão ligado (pedido 28/11); ainda passa pela prova
    HorseTrailKeys = { "Horse" },
    BothDirections = true,               -- legado: a política agora é route.twoWay/route.oneWay
    MovementEndType = 1,                 -- EVehicleMovementEndType no fim: 0 Continue, 1 Stop
    RerouteMaxDistance = 3000,           -- no fim do caminho, procura outro spline até aqui

    AIStyle = 0,                         -- EVehicleAIStyle: 0 Casual, 1 Racing
    AISpeedLimit = 1100,                 -- cm/s (1100 = ~40 km/h, verificado). 0 = sem limite
    -- Fallback de faixa SÓ para rota twoWay com largura desconhecida (rota custom antiga).
    -- Em rota oneWay o carro anda no eixo da spline (laneOffset 0): auditoria P0-2.
    LaneOffset = 180,
    AvoidObstacles = true,
    CanHitObstacles = false,

    -- Faróis (pedido 2026-11-27): no fim da tarde/noite e em chuva/tempestade/neblina, o carro
    -- do tráfego liga farol baixo + luz de posição pela API nativa do AH13Vehicle
    -- SetLightState(EVehicleLightType, EVehicleLightState): LowBeam=2, Running=4,
    -- Automatic=0, ForceOn=1. De dia volta a Automatic; o estado é reafirmado a cada
    -- HeadlightReassertSec porque a IA/o jogo pode resetar.
    HeadlightsEnabled = true,            -- menu F12 "Faróis à noite" (ini headlights)
    HeadlightsFromHour = 18.5,           -- h: entardecer/noite
    HeadlightsUntilHour = 6.5,           -- h: madrugada
    HeadlightsInBadWeather = true,       -- chuva/tempestade/neblina também
    HeadlightReassertSec = 30,           -- s: reafirma o estado
    LowBeamLightType = 2,                -- EVehicleLightType.LowBeam
    RunningLightType = 4,                -- EVehicleLightType.Running (posição)
    LightStateAutomatic = 0,             -- EVehicleLightState.Automatic
    LightStateOn = 1,                    -- EVehicleLightState.ForceOn

    -- Reação a obstáculos (bug: o jogador parado na frente e o carro "continuava tentando ir"; a
    -- IA nativa não reage a pawns). Loop próprio a cada ObstacleIntervalMs: corredor à frente do
    -- carro (largura 2*ObstacleHalfWidth, alcance proporcional à velocidade) contra jogador,
    -- Characters (NPCs) e veículos, pelas posições dos atores (sem trace: nenhum FHitResult).
    -- Frear = baixar o SetAISpeedLimit (verificado: 1 para o carro de 922 cm/s em ~3 s e a IA
    -- continua seguindo a rota; restaurar o limite retoma sozinho).
    ObstacleIntervalMs = 250,
    ObstacleHalfWidth = 200,             -- cm de cada lado do eixo do carro (mesma faixa)
    OncomingHalfWidth = 120,             -- cm: veículo na contramão só conta se estiver tão centrado
    ObstacleMinLook = 1200,              -- cm à frente, mínimo
    ObstacleLookTime = 2.2,              -- s: alcance = velocidade * isto
    ObstacleMaxDz = 300,                 -- cm: obstáculo em outro nível (ponte, viaduto) não conta
    CarFrontOffset = 250,                -- cm do centro do carro ao para-choque
    CarRearOffset = 250,                 -- cm do centro do carro ao para-choque traseiro
    ObstacleHalfLength = 250,            -- cm: meia-extensão assumida de um veículo (diagnóstico)
    ObstacleStopGap = 400,               -- cm de folga entre o para-choque e o obstáculo
    -- Frenagem física REAL medida ao vivo na fila de San Celeste: ~300 cm/s², não 600
    -- (auditoria P0-1: o alvo a 600 parava longe demais e a fila que anda levava freada fantasma).
    ObstacleDecelReal = 300,             -- cm/s² usado no hardCap (car-following)
    ObstacleDecel = 600,                 -- legado; não usado no cálculo novo
    -- O limite de velocidade comandado só cai até isto por segundo: nada de parada instantânea.
    -- Continua valendo como limite de VARIAÇÃO do comando, não como desaceleração física.
    ObstacleMaxDecel = 600,
    -- Car-following (auditoria P0-1): distância de segurança em tempo = 1,2 s e posição do
    -- obstáculo prevista por 0,35 s, para reagir a onde ele estará, não a onde estava.
    ObstacleTimeHeadway = 1.2,           -- s
    -- Folga de seguimento proporcional à velocidade (evita tailgating a 4 m a 40 km/h):
    -- sDesired = ObstacleStopGap + spd * ObstacleFollowTime para líder em movimento.
    ObstacleFollowTime = 0.8,            -- s
    ObstaclePredictSec = 0.35,           -- s
    -- Mortos/ragdoll (e carcaças com Health <= 0) não contam como obstáculo (auditoria P1-5).
    -- O jogador nunca é filtrado.
    IgnoreDead = true,
    -- Sonda opcional da IA nativa (medida ao vivo: input handler do carro expõe
    -- ObstaclesDetectionMinLookAheadDistance=2500 cm). Desligada por padrão: escrita no
    -- componente não foi validada ao vivo; ligar só com teste.
    NativeLookAheadEnabled = false,
    NativeLookAheadDistance = 3500,      -- cm

    -- Recuperação de batida ("ré"): um carro que bate e fica preso não anda nem empurra; a IA
    -- nativa não liga sozinha a recuperação nos carros que o mod cria. Detecção por velocidade
    -- real (GetVelocity) + deslocamento entre amostras do loop de 250 ms, fora de paradas
    -- intencionais (espera do trecho estreito, fila com folga). Recuperação pela própria IA do
    -- jogo: FollowSplinePath com bReverseDriving=true por StuckReverseSec, faixa deslocada para
    -- um lado (alterna a cada tentativa), freia e retoma a rota. A traseira é conferida antes e
    -- durante a ré pela lista de obstáculos do passo (posição e velocidade, inclusive o jogador):
    -- nada de ré em cima de ninguém. Tentativas limitadas; se não sair, a política atual de
    -- engarrafamento remove (fora da vista, ou JamAnySec na vista, exceto com o jogador na frente).
    StuckEnabled = true,                 -- menu F12 ("Ré quando preso"); desliga só a recuperação
    StuckSpeed = 25,                     -- cm/s: abaixo disto conta como parado...
    StuckMoveEps = 8,                    -- cm por amostra (250 ms): ...e a posição quase não muda
    StuckMoveTotal = 120,                -- cm no total durante StuckSec: deslocar mais que isto = creep
    StuckSec = 3,                        -- s parado (fora de parada intencional) para engatar a ré
    StuckMinDriveSec = 3,                -- s em "driving" antes de poder engatar (não pega o spawn)
    -- Folga entre para-choques para considerar contato (auditoria P0-4). O brief pediu 150 cm,
    -- que é exatamente a folga de repouso (ObstacleStopGap 400 - CarRearOffset 250); a fila
    -- encosta e afasta alguns cm e o critério de aceite exige dist 700 (gap 200) disparando,
    -- então 200 é o menor valor que cobre o contato real sem pegar carro a 5 m.
    StuckContactGap = 200,               -- cm entre para-choques (dist - CarFrontOffset - carRear)
    StuckContactDist = 560,              -- legado (não usado; o critério novo é por para-choque)
    StuckReverseSec = 1.6,               -- s de ré
    StuckReverseSpeed = 350,             -- cm/s de limite durante a ré (~12,6 km/h)
    StuckReverseMinMove = 100,           -- cm de recuo para considerar que saiu
    StuckReverseClear = 300,             -- cm livres atrás do para-choque para começar a ré
    StuckReverseAbort = 200,             -- cm: aborta a ré se algo aparecer atrás
    StuckReverseCarGap = 250,            -- legado; a folga traseira agora usa CarRearOffset
    -- Recuperação pós-ré: offset lateral temporário (lado oposto ao obstáculo) e limite reduzido
    -- até o obstáculo sair do corredor (auditoria P0-6/P1-1: voltar à mesma faixa batia de novo).
    StuckRecoverOffsetSec = 4,           -- s
    -- Ré direta (agora modo PRINCIPAL): engata, confirma e esterça para o lado oposto ao obstáculo.
    StuckDirectReverse = true,           -- menu F12 "Ré inteligente" (ini direct_reverse)
    StuckDirectPower = 0.55,             -- potência (0-1) aplicada na ré direta
    DirectEngageSec = 0.3,               -- s de espera depois de SetGear(-1), antes da potência
    DirectConfirmSec = 1.2,              -- s para confirmar deslocamento/velocidade de ré
    DirectConfirmMove = 30,              -- cm de deslocamento mínimo na confirmação
    DirectSteerAmount = 0.4,             -- fração de esterço durante a ré
    DirectSteerSign = 1,                 -- sinal de SetSteering; ajustar ao vivo se esterçar ao contrário
    DirectKickSec = 0.5,                 -- s de SetPower(-0.4)/SetForwardVelocity(-200) se não engatar
    StuckReverseSideOffset = 200,        -- cm somados à faixa durante a ré (alterna o lado)
    StuckReverseClosingSpeed = 120,      -- cm/s: veículo atrás vindo mais rápido que isto impede a ré
    StuckSettleSec = 0.4,                -- s freando (limite 1) antes de retomar a rota
    StuckCooldownSec = 4,                -- s entre tentativas do mesmo carro
    StuckMaxTries = 3,                   -- tentativas antes de desistir (remoção pela política atual)
    StuckResetMove = 1500,               -- cm andados de novo para zerar as tentativas
    StuckReverseInNarrow = false,        -- ré dentro de trecho estreito: desligado (passagem alternada)
    -- (StuckDirectReverse/StuckDirectPower ficam no bloco acima: a ré direta virou o padrão.)

    -- Atropelamento do jogador a pé por qualquer veículo que não seja o dele (do tráfego ou não).
    -- Detecção por posição/velocidade no loop de obstáculos (varredura do trecho percorrido no
    -- passo, para carro rápido não "pular" o jogador). Dano pelo atributo Health do GAS
    -- (UH13HealthAttributeSet, nunca abaixo de 1: não mata) + regeneração do jogo avisada como
    -- num dano comum; queda = LaunchCharacter + montage de hit pesado. Evento player_hit_by_vehicle.
    RunOverEnabled = true,
    RunOverMinKmh = 15,
    -- Decisão de design (coordenador): como no GTA, atropelamento em alta velocidade pode matar.
    -- Dano = vida máxima * ((km/h - 15) / (FullKmh - 15))^2. Abaixo de LethalKmh nunca mata (fica
    -- com 1); a partir dela, se o dano alcança a vida atual, morte real pelo GAS (GE_Kill_Generic,
    -- modificador direto de Health, sem execução: a morte do jogo dispara normalmente).
    RunOverFullKmh = 65,
    RunOverMaxDamageFraction = 1.0,
    RunOverLethalKmh = 65,
    RunOverKillEffect = "/Game/Nero/Core/Abilities/GameplayEffects/GE_Kill_Generic.GE_Kill_Generic_C",
    AbilityLibrary = "/Script/GameplayAbilities.Default__AbilitySystemBlueprintLibrary",
    RunOverHalfWidth = 130,              -- cm: metade do carro + raio do jogador
    RunOverMaxDz = 200,
    RunOverCooldownSec = 2,
    RunOverLaunchScale = 0.5,            -- empurrão lateral = 350 + velocidade do carro * isto
    RunOverLaunchMax = 1400,             -- cm/s: limite do empurrão lateral
    RunOverSameVehicleSec = 6,           -- o mesmo carro não atropela de novo antes disto
    RunOverLaunchUp = 220,               -- cm/s para cima (baixo: alto demais caía no capô)
    RunOverMontage = "/Game/Nero/Anims/Game/Male/Shared/HitReacts/AM_shared_1h_alert_hit_heavy_f_chest_01.AM_shared_1h_alert_hit_heavy_f_chest_01",
    RegenComponentClass = "/Script/Nero.NeroHealthRegenerationComponent",
    RunOverLeadSec = 0.15,               -- trata o contato que vai acontecer neste tempo (antes da física)

    -- Rede de segurança do jogador (bug: atropelado pela física nativa, foi parar embaixo do
    -- terreno com MovementMode None). Sem trace: chão pela posição e pelo MovementMode.
    SafetyNetEnabled = true,
    SafeSampleSec = 1,                   -- grava a última posição segura (a pé, Walking) a cada isto
    StuckNoneSec = 2,                    -- MovementMode None por mais disto (a pé, fora de cinemática)
    -- Preso por attach (entrada/saída de veículo) não isenta para sempre: depois desta carência a
    -- detecção de MovementMode None volta a valer (uma entrada travada é exatamente o bug).
    SafetyNetAttachGraceSec = 4,
    -- Input bloqueado (não cinemática de verdade) usa este teto em vez de isentar para sempre.
    -- A pose quebrada (saque do MCC + E nativo) pode segurar MovementMode None; 8 s é o resgate.
    SafetyNetHardNoneSec = 8,
    -- Teleportar para a última posição segura; false = só limpar a pose e voltar Walking no lugar.
    SafetyNetTeleport = true,
    FallingTooLongSec = 4,               -- caindo por mais disto...
    FallingBelowSafe = 2000,             -- ...e mais de 20 m abaixo da última posição segura
    HornAfterSec = 1.5,                  -- sameDirection parado: bloqueio só começa depois disto
    HornPedAfterSec = 1.2,               -- jogador/pedestre parado à frente: buzina depois disto
    HornVehicleAfterSec = 2.0,           -- veículo parado à frente: buzina depois disto
    HornRepeatSec = 5,
    HornDurationSec = 0.75,
    SwerveAfterSec = 6,                  -- bloqueado por mais que isto: desvia pela lateral
    SwerveOffset = 320,                  -- cm somados à faixa DA ROTA no desvio (alterna o lado)
    SwerveSpeed = 300,                   -- cm/s durante o desvio
    SwerveDurationSec = 5,
    SwerveMaxTries = 3,
    -- Desvio com espaço comprovado (auditoria P1-3): sonda 700 cm à frente, deslocada para o
    -- lado; nada de ator vivo a menos de SwerveClearance e o ponto não pode sair da rota.
    SwerveProbeAhead = 700,              -- cm
    SwerveProbeSide = 400,               -- cm (= ObstacleHalfWidth + 200)
    SwerveClearance = 250,               -- cm de ator mais próximo tolerado
    SwerveResetSec = 10,                 -- s sem bloqueio (ou obstáculo novo) zera swerveTries
    StuckDespawnSec = 30,                -- parado fora da vista por isto = remove
    -- Fuga (FleeVehicle, chamado pelo combate a civis quando o jogador aponta a arma para o
    -- motorista): limite de velocidade maior, estilo Racing, o jogador não conta como obstáculo.
    FleeDurationSec = 25,
    FleeSpeedLimit = 2200,               -- cm/s (o dobro do normal); a física e a frenagem continuam valendo
    FleeAIStyle = 1,                     -- EVehicleAIStyle Racing                -- parado e fora da vista por mais que isso = remove
    -- Carro liberado (roubado e abandonado, motorista morto ou fugido) e o motorista dele:
    -- destruídos quando estão além disto, fora da vista e não são o carro do jogador.
    OrphanDespawnDistance = 30000,
    ReleasedGraceSec = 60,               -- carro recém-liberado nunca é destruído antes disto

    -- Proteção de veículo usado pelo jogador (registro por endereço, ver ProtectVehicle na API).
    -- Enquanto vale, o tráfego não destrói o carro, não religa a rota e não o devolve ao trânsito.
    -- O jogador dentro renova o prazo a cada tick; ao sair, o carro continua protegido até vencer.
    -- Motivo: carro roubado (MafiaCarTheft) liberado ao tráfego sumia durante um saque do MCC
    -- porque o job vencia e o carro perdia a proteção (notes/car-theft.md, 27/11).
    PlayerVehicleProtectSec = 600,       -- s: proteção longa padrão (~10 min)
    -- Persistência na troca de mundo (mapa recarregado: a engine destrói os atores do mundo
    -- anterior). O que dá para guardar com segurança são só dados Lua: um retrato do carro
    -- protegido (nome, caminho da classe, posição, rotação). No mundo novo o mod primeiro tenta
    -- readotar o ator que sobreviveu (endereço + nome); se ele não existir, recria o veículo
    -- pela própria classe (LoadAsset + World:SpawnActor, sem asset cooked e sem spawner).
    -- Só carro protegido/do jogador entra; carro de garagem fica de fora (a garagem tem a
    -- própria persistência) e carcaça queimada não volta. Tudo em pcall e validado; desligar
    -- aqui volta ao comportamento antigo (esquecer sem tocar).
    RespawnProtectedOnWorldChange = true,
    WorldRespawnDelaySec = 10,           -- s: espera o mundo novo assentar (player válido) antes de recriar
    WorldRespawnGiveUpSec = 120,         -- s após a troca: desiste de recriar (só registra no log)
    RespawnMatchRadius = 500,            -- cm: procura ator já recriado pelo jogo perto do ponto
    RespawnMinPlayerDistance = 5000,     -- cm: não materializa o carro a menos disto do jogador
    ProtectSnapshotKeepSec = 60,         -- s: mantém o retrato de um carro que sumiu do iterador no tick
    -- Componente nativo do Living World que destrói o ator quando o spline/região desativa
    -- (BP_LifetimeComponent_LivingWorldSpline; classe achada em extracted/filelists/ALL_assets.txt).
    -- BEST EFFORT/EXPERIMENTAL: a semântica ao vivo não foi testada. Padrão desligado; quando
    -- ligado, o componente é desativado/destruído em pcall após o jogador entrar no carro
    -- roubado. Teste ao vivo necessário (ver detachNativeLifetime).
    DetachNativeLifetime = false,
    LifetimeComponentClass = "/Game/Nero/Core/Game/BP_LifetimeComponent/BP_LifetimeComponent_LivingWorldSpline.BP_LifetimeComponent_LivingWorldSpline_C",

    -- Táxis raros (contrato Fatia A, notes/jobs.md): a cada carro gerado, esta chance de nascer
    -- um BP_ShubertSixTaxi_C no lugar do spawner sorteado. O táxi não tem spawner no jogo:
    -- World:SpawnActor da classe (receita verificada em notes/garage.md:66-70). A classe é
    -- carregada uma vez (LoadAsset, ao ligar o tráfego) e fixada no RootSet como os spawners;
    -- o motorista segue o mesmo caminho dos outros carros (spawner de NPC + EnterSeat).
    -- config.ini [traffic] taxi_chance (0..1; 0 desliga).
    TaxiChance = 0.03,
    TaxiClass = "/Game/Nero/Vehicles/ShubertSix/BP_ShubertSixTaxi.BP_ShubertSixTaxi_C",
    TaxiTag = "MafiaTrafficTaxi",

    VehicleTag = "MafiaTraffic",
    DriverTag = "MafiaTrafficDriver",
    SpawnerTag = "MafiaTrafficSpawner",
    -- Carro da garagem (fase 2): o tráfego nunca destrói, dirige, adota ou remove (órfão,
    -- desligar, recarga, fuga) um veículo com esta tag.
    GarageTag = "MafiaGarageVehicle",  -- nos spawners que o mod cria (limpeza após recarga)

    VehicleSpawners = {
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_Dufort30.BP_Spawner_Vehicle_Dufort30_C",
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_BoltModel1.BP_Spawner_Vehicle_BoltModel1_C",
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_Beneventi24Hp.BP_Spawner_Vehicle_Beneventi24Hp_C",
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_CelesteMark2.BP_Spawner_Vehicle_CelesteMark2_C",
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_EckhartSolitaire.BP_Spawner_Vehicle_EckhartSolitaire_C",
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_DufortCamionette.BP_Spawner_Vehicle_DufortCamionette_C",
    },
    DriverSpawners = {
        "/Game/Nero/Core/Spawners/Characters/Civilian/Paesants/BP_Spawner_Char_Civ_Paesant_Generic_Male.BP_Spawner_Char_Civ_Paesant_Generic_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Male.BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Rich_Male.BP_Spawner_Char_Civ_Townsfolk_Rich_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Merchant_Male.BP_Spawner_Char_Civ_Townsfolk_Merchant_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Paesants/BP_Spawner_Char_Civ_Paesant_Farmer_Male.BP_Spawner_Char_Civ_Paesant_Farmer_Male_C",
    },

    Debug = false,
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, nil)
    end
end

local MOD = "[MafiaTraffic] "
local function log(msg)
    print(MOD .. tostring(msg) .. "\n")
    if _G.TRAFFIC_TEST_MODE then -- a ponte lê este buffer
        _G.TRAFFIC_logbuf = _G.TRAFFIC_logbuf or {}
        table.insert(_G.TRAFFIC_logbuf, tostring(msg))
    end
end
local function dbg(msg) if CONFIG.Debug then log(msg) end end

-- Estado do mod. Ao recarregar o arquivo no mesmo estado Lua, herda o estado anterior se o
-- formato for o mesmo: os carros já criados continuam sob controle (nada fica órfão).
local STATE_VERSION = 2
local prevApi = rawget(_G, "MafiaTraffic")
local prevState = type(prevApi) == "table" and type(prevApi.State) == "table" and prevApi.State or nil
local S
if prevState and prevState.version == STATE_VERSION and not _G.TRAFFIC_TEST_MODE then
    S = prevState
    S.swept = true -- os carros já estão em S.cars: varrer de novo duplicaria a adoção
    S.menuRegistered = false -- registra de novo: o menu passa a chamar as funções deste carregamento
else
    S = {
        version = STATE_VERSION,
        cars = {},            -- { vehSpawner, drvSpawner, vehicle, driver, route, phase, t0, ... }
        enabled = false,
        userEnabled = true,   -- interruptor do menu; ligado = decide pelo modo de jogo
        densityIndex = CONFIG.DefaultDensityIndex,
        roads = {},
        roadsAt = -math.huge,
        worldName = nil,
        worldAddr = nil,
        live = nil,           -- conjuntos de endereços do tick atual (ver snapshot)
        splineKinds = {},     -- nome do ator do spline -> "car"|"horse"|"none" (pesos), cache por mapa
        samples = {},         -- nome do ator da rua -> pontos amostrados, cache por mapa
    }
end

-- Campos novos, inicializados também em estado herdado (versão de estado continua 2).
S.loadedAt = os.time()        -- só diagnóstico: separa carros novos dos herdados na recarga
S.narrowLocks = {}            -- passagem alternada: transitório, não sobrevive à recarga
S.badRoutes = S.badRoutes or {}      -- nome da rua -> true (rota nova reprovada na sessão)
S.routeTested = S.routeTested or {}  -- nome da rua -> true (rota nova já aprovada)
S.testingRoutes = S.testingRoutes or {} -- nome da rua -> true (carro de prova em andamento)
S.routeHolders = S.routeHolders or {}   -- id custom -> { holder, holderName, spline, worldAddr }
S.runtimeRoutes = S.runtimeRoutes or {} -- rotas custom de AddCustomRoute (herdam na recarga)
if S.customEnabled == nil then S.customEnabled = true end
-- Proteção de veículos usados pelo jogador (API ProtectVehicle): endereço -> { name, expiresAt }.
-- Herdada na recarga de propósito: um carro protegido antes do dofile continua protegido.
S.protected = S.protected or {}
-- Endereços cujo componente de lifetime nativo já foi tratado (não procura de novo).
S.lifetimeDone = S.lifetimeDone or {}
-- Retrato dos veículos protegidos para a troca de mundo: endereço -> { addr, name, classPath,
-- loc, rot, expiresAt, seenAt }. Só dados Lua (nenhum UObject), montado enquanto o ator está
-- vivo (refreshProtectSnapshot) e herdado na recarga como S.protected.
S.protectSnap = S.protectSnap or {}
-- Carros protegidos que estavam vivos antes de uma troca de mundo, à espera de readoção ou
-- recriação no mundo novo (tryRespawnProtected). Também só dados Lua.
S.pendingRespawn = S.pendingRespawn or {}

-- Relógio de parede em segundos. os.clock() mede CPU do processo (todas as threads) e corre
-- várias vezes mais rápido que o tempo real dentro do jogo.
local function now() return os.time() end

-- pcall NÃO pega access violation: todo UObject guardado é conferido aqui antes de ser tocado.
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local RF_INTERNAL_UNREACHABLE = 0x10000000

-- Ator vivo: válido, não condenado pelo GC (flag Unreachable: IsValid pode dar true para objeto
-- já condenado) e não marcado para destruição. (Ao vivo, IsActorBeingDestroyed() pela Lua
-- devolveu false para atores já destruídos; o campo bActorIsBeingDestroyed é confiável.)
local function alive(a)
    if not valid(a) then return false end
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    if not okU or unreach then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

local function try(label, fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return nil end
    return a, b, c
end

local function dist2(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

-- Endereço do UObject guardado no userdata. Não lê a memória do objeto, então serve para
-- checar objetos que podem já ter sido liberados.
local function addrOf(o)
    if o == nil then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function sameObj(a, b)
    local x, y = addrOf(a), addrOf(b)
    return x ~= nil and x == y
end

-- Nome do objeto (só chamar em objeto já confirmado vivo). Guardado junto do endereço para
-- detectar endereço reaproveitado por outro ator.
local function nameOf(o)
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    if ok then return n end
    return nil
end

-- Tripwire (só com CONFIG.Debug): nomeia o módulo, o ator e o endereço imediatamente antes de
-- uma leitura que devolve struct. O pcall não pega access violation; se o dump acontecer, esta
-- linha é a última do log e aponta o chamador. Chamar depois de alive/isLive, nunca antes.
local function tripwire(site, o)
    if not CONFIG.Debug then return end
    local cls = "?"
    pcall(function() cls = o:GetClass():GetFName():ToString() end)
    log(string.format("tripwire %s: %s %s @ %s", site, tostring(cls),
        tostring(nameOf(o)), tostring(addrOf(o))))
end

-- Caminho completo da classe do ator, no formato que o resolve/LoadAsset aceita
-- ("/Game/.../BP_X.BP_X_C"). Só chamar em ator já confirmado vivo. Usado para recriar o
-- veículo protegido no mundo novo.
local function classPathOf(o)
    if o == nil then return nil end
    local ok, p = pcall(function() return o:GetClass():GetPathName() end)
    if ok and type(p) == "string" and p ~= "" then return p end
    return nil
end

local function pick(list) return list[math.random(1, #list)] end

---------------------------------------------------------------------------
-- Resolução e fixação de classes
---------------------------------------------------------------------------
-- Dois crashes moldam este bloco:
--  * 19:35:27 (GC percorrendo um spawner do tráfego cuja UClass já tinha sido liberada): o cache
--    guardava ponteiros crus de UClass que nada mantinha vivos. Ao destruir os últimos spawners
--    de uma classe ela era coletada, valid() ainda dava true antes da liberação e o mod criava
--    um spawner com a classe condenada.
--  * 19:56:05 (access violation dentro do StaticFindObject do UE4SS, caminho lento
--    ObjectSearcherSlowInternal -> ForEachUObject, chamado de um loop Lua): neste UE4SS o
--    StaticFindObject pode varrer o GUObjectArray inteiro, com o mesmo risco do FindAllOf.
-- Regras daqui:
--  * nenhum StaticFindObject/FindAllOf/FindFirstOf: todo objeto por caminho vem de LoadAsset
--    (carregador da engine), uma vez, e fica guardado;
--  * classe Blueprint usada (spawners, BP_LivingWorldSpline_C) fica referenciada por um
--    UObjectLibrary no RootSet (Objects: TArray<UObject*>) enquanto o tráfego está ligado;
--  * objeto marcado Unreachable (condenado pelo GC) nunca é usado nem fixado: espera e tenta de novo.
local RF_INTERNAL_ROOTSET = 0x40000000
-- RF_INTERNAL_UNREACHABLE já declarado no bloco de alive() (topo do arquivo).
local PIN_NAME = "MafiaTraffic_Pin"
local RESOLVE_RETRY_SEC = 20

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

S.resolved = S.resolved or {}       -- caminho -> objeto (nativos para sempre; Blueprint só fixado)
S.resolveFailAt = S.resolveFailAt or {}

-- Objeto por caminho completo ("/Script/Mod.Classe", "/Script/Mod.Default__X",
-- "/Game/.../Pacote.Objeto_C"). Falha fica em espera por RESOLVE_RETRY_SEC.
local pinObject -- definido abaixo (resolve precisa dele para classes Blueprint)
local function resolve(path)
    local o = S.resolved[path]
    if o ~= nil then
        if valid(o) and not condemned(o) then return o end
        S.resolved[path] = nil
    end
    local failAt = S.resolveFailAt[path]
    if failAt and now() - failAt < RESOLVE_RETRY_SEC then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    if not ok or not valid(loaded) or condemned(loaded) then
        S.resolveFailAt[path] = now()
        return nil
    end
    if path:sub(1, 8) ~= "/Script/" and not pinObject(loaded) then
        S.resolveFailAt[path] = now()
        return nil -- sem fixação, uma classe Blueprint não é usada
    end
    S.resolveFailAt[path] = nil
    S.resolved[path] = loaded
    return loaded
end

-- Objeto de fixação: um por processo do jogo. Guardado em _G (sobrevive a dofile do módulo).
-- O UE4SS não expõe RemoveFromRoot: soltar = esvaziar o array.
local function pinLibrary()
    local lib = rawget(_G, "MAFIATRAFFIC_PIN")
    if valid(lib) then return lib end
    local libCls = resolve("/Script/Engine.ObjectLibrary")
    -- Pacote transiente: GameInstance -> GameEngine -> Package /Engine/Transient (verificado).
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    if not (valid(libCls) and valid(pkg)) then return nil end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName(PIN_NAME), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação de classes"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIATRAFFIC_PIN = created
    return created
end

pinObject = function(o)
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

-- Solta as classes Blueprint (tráfego desligado): esvazia o array e esquece os ponteiros
-- delas; os nativos continuam resolvidos.
local function unpinAll()
    local lib = rawget(_G, "MAFIATRAFFIC_PIN")
    if valid(lib) then pcall(function() lib.Objects:Empty() end) end
    for path in pairs(S.resolved) do
        if path:sub(1, 8) ~= "/Script/" then S.resolved[path] = nil end
    end
end

local function getClass(fullPath) return resolve(fullPath) end

---------------------------------------------------------------------------
-- Proteção de veículos usados pelo jogador (registro por endereço)
---------------------------------------------------------------------------
-- API entre mods no mesmo estado Lua (MafiaFreeRide):
--   _G.MafiaTraffic.ProtectVehicle(vehicle, seconds)  -> true se registrou
--   _G.MafiaTraffic.IsProtectedVehicle(vehicle)       -> true enquanto o prazo vale
-- Idempotente: cada chamada renova o prazo (padrão CONFIG.PlayerVehicleProtectSec). Seguro em
-- nil/inválido. O registro guarda endereço + nome e NUNCA segura o UObject: toda consulta
-- revalida o ator (alive) e o nome, então endereço reaproveitado por outro ator não herda a
-- proteção. Entradas vencidas são podadas aqui e no tick. Carro protegido nunca é destruído,
-- religado à rota nem devolvido ao trânsito pelo tráfego (ver isPlayerVehicle/updateCar/
-- updateReleased/destroyCar). Motivo: carro roubado liberado ao tráfego sumia durante um saque
-- do MCC, depois de o job vencer e restaurar o carro (notes/car-theft.md, incidente de 27/11).
local function pruneProtected()
    local t = now()
    for a, rec in pairs(S.protected) do
        if type(rec) ~= "table" or type(rec.expiresAt) ~= "number" or t >= rec.expiresAt then
            S.protected[a] = nil
        end
    end
end

local function protectVehicle(vehicle, seconds)
    if not alive(vehicle) then return false end
    local a = addrOf(vehicle)
    if not a then return false end
    local sec = tonumber(seconds)
    if not sec or sec <= 0 then sec = CONFIG.PlayerVehicleProtectSec end
    local n = nameOf(vehicle)
    if n == nil then return false end -- sem identidade legível não protege: evita herdar endereço reciclado
    local fresh = S.protected[a] == nil
    S.protected[a] = { name = n, expiresAt = now() + sec }
    if fresh then
        log(string.format("veículo protegido: %s por %.0f s", tostring(n or "?"), sec))
    end
    return true
end

local function isProtectedVehicle(vehicle)
    if not alive(vehicle) then return false end
    local a = addrOf(vehicle)
    if not a then return false end
    local rec = S.protected[a]
    if type(rec) ~= "table" then return false end
    if type(rec.expiresAt) ~= "number" or now() >= rec.expiresAt then
        S.protected[a] = nil
        return false
    end
    if rec.name ~= nil then
        local n = nameOf(vehicle)
        if n ~= rec.name then
            S.protected[a] = nil -- endereço reaproveitado: não herda a proteção
            return false
        end
    end
    return true
end

-- Componente nativo do Living World que destrói o ator quando o spline/região desativa
-- (BP_LifetimeComponent_LivingWorldSpline). Best effort e EXPERIMENTAL: a semântica ao vivo não
-- foi verificada, então fica atrás de CONFIG.DetachNativeLifetime (padrão false) e tudo roda em
-- pcall. Se a classe não carregar ou o componente não existir, não faz nada. Teste ao vivo
-- necessário: roubar um carro LivingWorld, afastar-se até a região/spline desativar e conferir se
-- o carro continua no mundo, sem erro no UE4SS.log. Não chamar em loop: S.lifetimeDone evita
-- repetir a busca por carro.
local function detachNativeLifetime(vehicle)
    if not CONFIG.DetachNativeLifetime then return false end
    if not alive(vehicle) then return false end
    local a = addrOf(vehicle)
    if not a then return false end
    if S.lifetimeDone[a] then return true end
    local cls = resolve(CONFIG.LifetimeComponentClass)
    if not cls then return false end -- classe ainda não carregou: tenta no próximo tick
    local okC, comp = pcall(function() return vehicle:GetComponentByClass(cls) end)
    if not okC then return false end
    if not valid(comp) then
        S.lifetimeDone[a] = true -- este carro não tem o componente
        dbg("sem componente de lifetime nativo: " .. tostring(nameOf(vehicle)))
        return false
    end
    local okD = pcall(function() comp:Deactivate() end)
    local okX = pcall(function() comp:DestroyComponent() end)
    if okD or okX then
        S.lifetimeDone[a] = true
        log("lifetime nativo do LivingWorld desligado (experimental): " .. tostring(nameOf(vehicle)))
        return true
    end
    log("não conseguiu desligar o lifetime nativo: " .. tostring(nameOf(vehicle)))
    return false
end

---------------------------------------------------------------------------
-- Atores por classe
---------------------------------------------------------------------------
-- Atores de uma classe pelo iterador de atores da engine (UGameplayStatics), sem varrer o
-- GUObjectArray. A classe vem de resolve() (nativa guardada; Blueprint fixada).
local function actorsOfClass(classPath)
    local cls = resolve(classPath)
    if not cls then return {} end
    local gs, world = UEHelpers.GetGameplayStatics(), UEHelpers.GetWorld()
    if not valid(gs) or not valid(world) then return {} end
    local out = {}
    gs:GetAllActorsOfClass(world, cls, out)
    local list = {}
    for _, a in ipairs(out) do
        local actor = (type(a) == "userdata" and a.get) and a:get() or a
        if alive(actor) then list[#list + 1] = actor end
    end
    return list
end

---------------------------------------------------------------------------
-- Conjunto vivo: endereços dos atores que existem neste tick
---------------------------------------------------------------------------
local function addressSet(classPath, into)
    local set = into or {}
    for _, a in ipairs(actorsOfClass(classPath)) do
        local ad = addrOf(a)
        if ad then set[ad] = true end
    end
    return set
end

-- Fontes extras de trilha valem só no modo certo (as de cena de veículo: só no Free Ride).
-- Rotas de carroça (BP_Horse_Spline*) só entram com CONFIG.AllowCartRoutes (menu F12),
-- auditoria P1-7: uma carroça pode ser estreita demais para um carro.
local function activeExtraSources()
    local list = {}
    for _, src in ipairs(CONFIG.ExtraSplineSources or {}) do
        if not src.freeRideOnly or S.mode == "freeride" then
            local isCart = (src.cart == true) or tostring(src.class or ""):find("BP_Horse_Spline", 1, true) ~= nil
            if CONFIG.AllowCartRoutes == true or not isCart then list[#list + 1] = src end
        end
    end
    return list
end

-- Tirado no começo de cada tick (e antes de cada chamada de API). Um objeto guardado só é
-- tocado se o endereço dele está aqui; dentro do mesmo tick o GC não roda.
local function snapshot()
    local roads = {}
    for _, cpath in ipairs(CONFIG.SplineActorClasses) do addressSet(cpath, roads) end
    for _, src in ipairs(activeExtraSources()) do addressSet(src.class, roads) end
    if CONFIG.UseRoadmap then addressSet(CONFIG.RoadmapClass, roads) end
    -- Veículos e Characters também como listas (posições para a reação a obstáculos).
    local vehList, charList = actorsOfClass(CONFIG.VehicleClass), actorsOfClass(CONFIG.CharacterClass)
    local veh, chars = {}, {}
    for _, a in ipairs(vehList) do local ad = addrOf(a); if ad then veh[ad] = true end end
    for _, a in ipairs(charList) do local ad = addrOf(a); if ad then chars[ad] = true end end
    -- Rotas custom: o holder é do mod; entra no conjunto vivo pelo endereço, sem varredura.
    for _, rec in pairs(S.routeHolders or {}) do
        local a = addrOf(rec.holder)
        if a then roads[a] = true end
    end
    S.live = {
        veh = veh,
        chars = chars,
        spawners = addressSet(CONFIG.SpawnerClass),
        roads = roads,
    }
    S.liveList = { veh = vehList, chars = charList }
end

-- Vivo = endereço no conjunto do tick e, se o nome foi guardado, mesmo nome.
local function isLive(o, setName, expectedName)
    local live = S.live
    if not live then return false end
    local a = addrOf(o)
    if not a or not live[setName][a] then return false end
    if expectedName ~= nil and nameOf(o) ~= expectedName then return false end
    return true
end

-- Campos de ator de cada carro e o conjunto que os confirma.
local CAR_REFS = { vehicle = "veh", driver = "chars", vehSpawner = "spawners", drvSpawner = "spawners" }

local function track(car, field, obj)
    car[field] = obj
    car[field .. "Name"] = obj ~= nil and nameOf(obj) or nil
end

-- Solta (sem tocar) as referências que não estão no conjunto vivo. "<campo>Lost" marca que o
-- ator existia e sumiu, para o ciclo do carro decidir o que fazer.
local function verifyCar(car)
    for field, setName in pairs(CAR_REFS) do
        local o = car[field]
        if o ~= nil and not isLive(o, setName, car[field .. "Name"]) then
            car[field], car[field .. "Lost"] = nil, true
        end
    end
end

local function missionSubsystem()
    if valid(S.missionSubsystem) then return S.missionSubsystem end
    local lib = resolve("/Script/Engine.Default__SubsystemBlueprintLibrary")
    local cls = resolve(CONFIG.MissionSubsystemClass)
    local world = UEHelpers.GetWorld()
    if not (valid(lib) and valid(cls) and valid(world)) then return nil end
    local ss = lib:GetWorldSubsystem(world, cls)
    if valid(ss) then S.missionSubsystem = ss; return ss end
    return nil
end

-- "freeride", "mission" ou nil (sem subsistema ou tag ainda vazia, ex.: carregando).
local function gameMode()
    local ms = missionSubsystem()
    if not valid(ms) then return nil end
    local ok, name = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
    if not ok or not name or name == "None" or name == "" then return nil end
    S.modeTag = name
    if name:lower():find(CONFIG.FreeRideTagMatch, 1, true) then return "freeride" end
    return "mission"
end

---------------------------------------------------------------------------
-- Salvaguardas: cinemáticas, input bloqueado, veículos roteirizados, objetivos
---------------------------------------------------------------------------
local function gameInstanceSubsystem(cachedKey, classPath)
    if valid(S[cachedKey]) then return S[cachedKey] end
    local lib = resolve("/Script/Engine.Default__SubsystemBlueprintLibrary")
    local cls = resolve(classPath)
    local world = UEHelpers.GetWorld()
    if not (valid(lib) and valid(cls) and valid(world)) then return nil end
    local ok, ss = pcall(function() return lib:GetGameInstanceSubsystem(world, cls) end)
    if ok and valid(ss) then S[cachedKey] = ss; return ss end
    return nil
end

-- Cinemática de verdade (trigger H13 ou LevelSequence), separada do input bloqueado. A rede de
-- segurança isenta esta para sempre, mas "input bloqueado" só ganha um teto
-- (CONFIG.SafetyNetHardNoneSec): uma entrada travada (E nativo + saque do MCC) também bloqueia
-- input e deve ser resgatada. Só leituras.
local function realCinematicReason()
    -- Cinemática da H13: algum AH13CinematicTrigger em EnteringCinematic/Playing/ExitingCinematic.
    for _, trig in ipairs(actorsOfClass(CONFIG.CinematicTriggerClass)) do
        local ok, st = pcall(function() return trig.CinematicState end)
        if ok and (st == 3 or st == 4 or st == 5) then return "cinemática" end
    end
    local cs = gameInstanceSubsystem("cineSubsystem", CONFIG.CinematicSubsystemClass)
    if valid(cs) then
        local ok, playing = pcall(function()
            local lsa = cs.PrimaryLevelSequenceActor
            if not valid(lsa) then return false end
            local player = lsa.SequencePlayer
            return valid(player) and player:IsPlaying() == true
        end)
        if ok and playing then return "sequência tocando" end
    end
    return nil
end

-- Motivo da suspensão (string) ou nil. Só leituras.
local function cinematicReason()
    local pc = UEHelpers.GetPlayerController()
    if valid(pc) then
        -- pc.bCinematicMode é bitfield e volta como TrivialObject pelo UE4SS (verificado): não
        -- serve. SetCinematicMode(..., bAffectsMovement) liga o IgnoreMoveInput, lido abaixo.
        -- Menu F12 aberto trava o movimento (SetIgnoreMoveInput): não é cinemática.
        local menu = rawget(_G, "MafiaMenu")
        local menuOpen = false
        if type(menu) == "table" and type(menu.IsOpen) == "function" then
            local okM, open = pcall(menu.IsOpen)
            menuOpen = okM and open == true
        end
        local ok2, ignored = pcall(function() return (not menuOpen) and pc:IsMoveInputIgnored() end)
        if ok2 and ignored == true then return "input bloqueado" end
        local ok3, enabled = pcall(function() return pc:IsInputEnabled() end)
        if ok3 and enabled == false and not menuOpen then return "input desligado" end
    end
    return realCinematicReason()
end

-- Veículo de IA que não é do tráfego, seguindo spline perto do jogador: em missão é uma
-- sequência roteirizada (perseguição, escolta, carona). Só leitura.
local function scriptedVehicleNear(playerLoc)
    for _, v in ipairs(actorsOfClass(CONFIG.VehicleClass)) do
        local ok, scripted = pcall(function()
            if v:ActorHasTag(FName(CONFIG.VehicleTag)) then return false end
            -- Carro de escolta da gangue (MafiaAllies) segue spline atrás do jogador: não é missão.
            if v:ActorHasTag(FName("MafiaAlliesEscort")) then return false end
            if not v:IsFollowingSpline() then return false end
            return dist2(v:K2_GetActorLocation(), playerLoc) < CONFIG.ScriptedVehicleRadius
        end)
        if ok and scripted then return true end
    end
    return false
end

-- Locais dos marcadores de objetivo ativos (atualizados uma vez por tick).
local function objectiveLocations()
    local list = {}
    for _, a in ipairs(actorsOfClass(CONFIG.ObjectiveIconClass)) do
        local ok, l = pcall(function() return a:K2_GetActorLocation() end)
        if ok and l then list[#list + 1] = { X = l.X, Y = l.Y, Z = l.Z } end
    end
    return list
end

local function nearObjective(p)
    for _, o in ipairs(S.objectives or {}) do
        if dist2(o, p) < CONFIG.ObjectiveClearRadius then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Ruas
---------------------------------------------------------------------------
--- Classifica um LivingWorldSpline pelos pesos de Probabilities, com cache por nome no mapa.
---@return string "car" (Car/Truck > 0), "horse" (só Horse > 0, trilha de cavalo) ou "none"
local function splineKind(actor)
    local key = actor:GetFName():ToString()
    S.splineKinds = S.splineKinds or {}
    local cached = S.splineKinds[key]
    if cached ~= nil then return cached end
    local car, horse = false, false
    local ok = pcall(function()
        actor.Probabilities:ForEach(function(k, v)
            local name, weight = k:get(), v:get()
            name = type(name) == "string" and name or (name and name.ToString and name:ToString()) or tostring(name)
            local w = tonumber(weight)
            if w and w > 0 then
                for _, want in ipairs(CONFIG.SplineVehicleKeys) do
                    if name == want then car = true end
                end
                for _, want in ipairs(CONFIG.HorseTrailKeys) do
                    if name == want then horse = true end
                end
            end
        end)
    end)
    local kind = (not ok) and "none" or (car and "car") or (horse and "horse") or "none"
    S.splineKinds[key] = kind
    return kind
end

--- O spline entra como rua de carro? Trilha de cavalo só com CONFIG.AllowHorseTrails.
---@return boolean allowed, boolean horseTrail
local function splineAllowsCars(actor)
    local kind = splineKind(actor)
    if kind == "car" then return true, false end
    -- Só no Free Ride, como as outras fontes extras (em missão a trilha pode ser da missão).
    if kind == "horse" and CONFIG.AllowHorseTrails == true and S.mode == "freeride" then
        return true, true
    end
    return false, false
end

---------------------------------------------------------------------------
-- Largura e sentido da rota (auditoria P0-2/P1-7)
---------------------------------------------------------------------------
-- A spline do LivingWorld é USplineComponent pura (medido ao vivo: isH13=false), sem
-- RightClearance/LeftClearance. Só UH13VehicleSplinePath expõe os arrays de folga
-- (TArray<FH13VehiclePathClearanceCurveKey> {Distance, Clearance}, SDK H13Vehicles.hpp).
-- Leitura defensiva: TArray userdata -> GetArrayNum (fallback #), elemento por índice e
-- struct por campo (fallback :get()); nunca monta struct nenhum.
local function arrayNum(arr)
    if arr == nil then return nil end
    local ok, n = pcall(function() return arr:GetArrayNum() end)
    if ok and type(n) == "number" then return n end
    local ok2, n2 = pcall(function() return #arr end)
    if ok2 and type(n2) == "number" then return n2 end
    return nil
end

-- Menor Clearance de um TArray<FH13VehiclePathClearanceCurveKey>, ou nil se ilegível.
local function minClearance(arr)
    local n = arrayNum(arr)
    if not n or n <= 0 then return nil end
    local best
    for i = 1, n do
        local k
        local ok = pcall(function() k = arr[i] end)
        if ok and k ~= nil then
            local c
            local okC = pcall(function() c = k.Clearance end)
            if not (okC and type(c) == "number") then
                local okG, g = pcall(function() return k:get() end)
                if okG and type(g) == "table" then c = g.Clearance end
            end
            if type(c) == "number" then
                if not best or c < best then best = c end
            end
        end
    end
    return best
end

-- (minRight, minLeft) do componente, se ele for UH13VehicleSplinePath e os arrays forem
-- legíveis. Propriedade ausente vira nil sem erro (busca por nome do UE4SS).
local function clearanceOfComponent(comp)
    if not valid(comp) then return nil, nil end
    local okR, rArr = pcall(function() return comp.RightClearance end)
    local okL, lArr = pcall(function() return comp.LeftClearance end)
    if not (okR and okL) then return nil, nil end
    return minClearance(rArr), minClearance(lArr)
end

-- Largura de uma rota: tenta o próprio spline (caso ele seja UH13VehicleSplinePath) e, se
-- não for, o componente dessa classe no ator (auditoria manda obter por GetComponentByClass).
local function routeClearance(actor, sp)
    local mr, ml = clearanceOfComponent(sp)
    if mr ~= nil and ml ~= nil then return mr, ml end
    local cls = resolve(CONFIG.VehicleSplinePathClass)
    if cls and alive(actor) then
        local comp
        pcall(function() comp = actor:GetComponentByClass(cls) end)
        if valid(comp) and not sameObj(comp, sp) then
            local r2, l2 = clearanceOfComponent(comp)
            if r2 ~= nil and l2 ~= nil then return r2, l2 end
        end
    end
    return nil, nil
end

-- Pura (testável): largura desconhecida = mão única; dois sentidos só com largura conhecida
-- >= TwoWayMinWidth e AllowTwoWay ligado. Nunca sorteia contramão em rota de mão única.
local function routeDirection(width, clearanceKnown, allowTwoWay, minWidth)
    if clearanceKnown ~= true or type(width) ~= "number" then return "oneWay" end
    if allowTwoWay ~= false and width >= (minWidth or CONFIG.TwoWayMinWidth or 700) then return "twoWay" end
    return "oneWay"
end

-- Política da rota a partir do spline/ator. Lane offset:
--  * twoWay com folga conhecida: centro da faixa da direita em relação ao eixo,
--    clamp((3*minRight - minLeft)/4, -width*0.35, width*0.35) (aprovado no changeset);
--  * twoWay sem folga: CONFIG.LaneOffset (legado);
--  * oneWay: 0 — a própria spline é a linha de marcha (não usar 180 cm global).
local function routePolicy(actor, sp, laneOverride)
    local minR, minL = routeClearance(actor, sp)
    local known = minR ~= nil and minL ~= nil
    local width = known and (minR + minL) or nil
    local twoWay = routeDirection(width, known, CONFIG.AllowTwoWay, CONFIG.TwoWayMinWidth) == "twoWay"
    local lane = laneOverride
    if lane == nil then
        if twoWay then
            if known then
                lane = (3 * minR - minL) / 4
                local cap = width * 0.35
                if lane > cap then lane = cap elseif lane < -cap then lane = -cap end
            else
                lane = CONFIG.LaneOffset or 0
            end
        else
            lane = 0
        end
    end
    return {
        width = width, clearanceKnown = known, minRight = minR, minLeft = minL,
        twoWay = twoWay, oneWay = not twoWay, laneOffset = lane,
        clearanceChecked = true,
    }
end

-- Duas fontes: kind "roadmap" (AH13RoadmapRoad.SplinePath, FollowRoadmap) e kind "spline"
-- (BP_LivingWorldSpline_C.Spline, FollowSplinePath). Rotas custom entram por customSources
-- (atribuído depois de addTag/destroyActor, usados pelo holder).
local customSources
local function refreshRoads()
    S.roadsAt = now()
    local list, nRoad, nSpline = {}, 0, 0
    if CONFIG.UseRoadmap then
        for _, r in ipairs(actorsOfClass(CONFIG.RoadmapClass)) do
            if alive(r) then
                local sp = r.SplinePath
                if valid(sp) then
                    local e = { kind = "roadmap", road = r, roadName = nameOf(r), spline = sp }
                    for k, v in pairs(routePolicy(r, sp)) do e[k] = v end
                    list[#list + 1] = e
                    nRoad = nRoad + 1
                end
            end
        end
    end
    for _, cpath in ipairs(CONFIG.SplineActorClasses) do
        for _, a in ipairs(actorsOfClass(cpath)) do
            local allowed, horseTrail = false, false
            if alive(a) then allowed, horseTrail = splineAllowsCars(a) end
            local rname = allowed and nameOf(a) or nil
            -- Trilha de cavalo reprovada na sessão (carro não andou) não volta.
            if allowed and horseTrail and rname and S.badRoutes[rname] then allowed = false end
            if allowed then
                local sp = a.Spline
                if valid(sp) then
                    local e = { kind = "spline", road = a, roadName = rname, spline = sp,
                        probation = horseTrail and rname ~= nil and not S.routeTested[rname] or false }
                    for k, v in pairs(routePolicy(a, sp)) do e[k] = v end
                    list[#list + 1] = e
                    nSpline = nSpline + 1
                end
            end
        end
    end
    -- Trilhas de cena de veículo e rotas de carroça (cidade). Componente spline achado pela
    -- classe; trilha em uso agora (Started), curta ou reprovada na sessão é ignorada.
    local nExtra = 0
    local splineCls = resolve(CONFIG.SplineComponentClass)
    for _, src in ipairs(splineCls and activeExtraSources() or {}) do
        local minLen = src.minLength or CONFIG.ExtraSplineMinLength
        for _, a in ipairs(actorsOfClass(src.class)) do
            local rname = nameOf(a)
            local ok, sp = pcall(function()
                if rname and S.badRoutes[rname] then return nil end
                if a.Started == true then return nil end
                local c = a:GetComponentByClass(splineCls)
                if not valid(c) then return nil end
                if c:GetSplineLength() < minLen then return nil end
                return c
            end)
            if ok and valid(sp) then
                local e = { kind = "vspline", road = a, roadName = rname, spline = sp,
                    speed = src.speed,
                    probation = (src.probation == true and rname ~= nil) and not S.routeTested[rname] or false }
                -- A política de largura manda também nas trilhas de cenário/carroça: sem
                -- clearance legível, mão única no sentido natural da spline (nunca contramão).
                for k, v in pairs(routePolicy(a, sp)) do e[k] = v end
                list[#list + 1] = e
                nExtra = nExtra + 1
            end
        end
    end
    local nCustom = 0
    if CONFIG.UseCustomRoutes and S.customEnabled ~= false and customSources ~= nil then
        nCustom = customSources(list)
    end
    S.roads = list
    -- Contagem por fonte e largura das rotas (medição ao vivo pedida; auditoria P1-7).
    local minW, maxW, nTwo = nil, nil, 0
    for _, e in ipairs(list) do
        if e.clearanceKnown and type(e.width) == "number" then
            if not minW or e.width < minW then minW = e.width end
            if not maxW or e.width > maxW then maxW = e.width end
        end
        if e.twoWay then nTwo = nTwo + 1 end
    end
    local widthText = minW and string.format("%.0f..%.0f", minW, maxW) or "?"
    local sig = nRoad .. "/" .. nSpline .. "/" .. nExtra .. "/" .. nCustom .. "/" .. widthText .. "/" .. nTwo
    if S.roadsSig ~= sig then
        S.roadsSig = sig
        log("ruas: roadmap=" .. nRoad .. " livingworld=" .. nSpline .. " cena/carroça=" .. nExtra
            .. " custom=" .. nCustom .. " (total " .. #list .. ")"
            .. " largura=" .. widthText .. " twoWay=" .. nTwo)
    end
end

-- Rua viva no tick: o ator está no conjunto vivo (mesmo nome); o componente spline é relido
-- do ator a cada uso, então o spline guardado nunca é tocado depois de a rua sumir.
local function routeValid(r)
    if r == nil then return false end
    if r.roadName and S.badRoutes[r.roadName] then return false end
    -- Custom: o nome do ator do holder não é o roadName ("custom:<id>"); o branch abaixo
    -- confere o holder pelo holderName guardado.
    if r.kind ~= "custom" and not isLive(r.road, "roads", r.roadName) then return false end
    local ok, sp = pcall(function()
        if r.kind == "custom" then
            local rec = S.routeHolders[r.customId]
            if not rec or not isLive(rec.holder, "roads", rec.holderName) then return nil end
            local cls = resolve(CONFIG.SplineComponentClass)
            return cls and rec.holder:GetComponentByClass(cls) or nil
        end
        if r.kind == "roadmap" then return r.road.SplinePath end
        if r.kind == "vspline" then
            if r.road.Started == true then return nil end -- a cena começou: a trilha é dela
            local cls = resolve(CONFIG.SplineComponentClass)
            return cls and r.road:GetComponentByClass(cls) or nil
        end
        return r.road.Spline
    end)
    if not ok or not valid(sp) then return false end
    r.spline = sp
    -- Estado herdado/rota antiga sem política: calcula uma vez (refreshRoads já faz nas novas).
    -- A largura/faixa/sentido viajam com a rota para spawn, reroute e SetPathTargetOffset.
    if r.clearanceChecked ~= true and r.kind ~= "custom" then
        for k, v in pairs(routePolicy(r.road, sp)) do r[k] = v end
    end
    return true
end

local function camera()
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) then return nil end
    local cm = pc.PlayerCameraManager
    if not valid(cm) then return nil end
    local loc = cm:GetCameraLocation()
    local rot = cm:GetCameraRotation()
    local yaw, pitch = math.rad(rot.Yaw), math.rad(rot.Pitch)
    return loc, { X = math.cos(pitch) * math.cos(yaw), Y = math.cos(pitch) * math.sin(yaw), Z = math.sin(pitch) }
end

local function inView(camLoc, camFwd, p)
    if not camLoc then return false end
    local dx, dy, dz = p.X - camLoc.X, p.Y - camLoc.Y, p.Z - camLoc.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1 then return true end
    return (dx * camFwd.X + dy * camFwd.Y + dz * camFwd.Z) / len > CONFIG.ViewConeCos
end

---------------------------------------------------------------------------
-- Trechos estreitos: corredores, passagem alternada e prioridade
---------------------------------------------------------------------------
-- Cada zona é uma linha de pontos (centro da rua) com raio de meia-largura. O trecho é
-- "estreito" para um ponto quando a distância horizontal até o eixo é <= raio (com uma folga
-- opcional) e o Z está dentro da tolerância do Z interpolado do eixo. Tudo calculado sobre os
-- pontos amostrados do spline (spawn) e a posição real dos carros (tick), sem trace.
local function segInfo(p, a, b)
    local vx, vy = b.X - a.X, b.Y - a.Y
    local wx, wy = p.X - a.X, p.Y - a.Y
    local l2 = vx * vx + vy * vy
    local k = 0
    if l2 > 0 then
        k = (wx * vx + wy * vy) / l2
        if k < 0 then k = 0 elseif k > 1 then k = 1 end
    end
    local nx, ny = a.X + vx * k, a.Y + vy * k
    local dx, dy = p.X - nx, p.Y - ny
    local az, bz = a.Z or 0, b.Z or a.Z or 0
    return math.sqrt(dx * dx + dy * dy), k, nx, ny, az + (bz - az) * k
end

-- Compila as zonas uma vez por carregamento (os pontos do CONFIG não mudam).
local function compileZones()
    local list = {}
    for _, z in ipairs(CONFIG.NarrowZones or {}) do
        local pts = z.points or {}
        local segs, acc = {}, 0
        for i = 1, #pts - 1 do
            local a, b = pts[i], pts[i + 1]
            local dx, dy = b.X - a.X, b.Y - a.Y
            local len = math.sqrt(dx * dx + dy * dy)
            segs[#segs + 1] = { a = a, b = b, len = len, acc = acc }
            acc = acc + len
        end
        local axis = nil
        if #pts >= 2 then
            local ax, ay = pts[#pts].X - pts[1].X, pts[#pts].Y - pts[1].Y
            local n = math.sqrt(ax * ax + ay * ay)
            if n > 0 then axis = { X = ax / n, Y = ay / n } end
        end
        list[#list + 1] = {
            name = z.name or ("trecho" .. (#list + 1)), pts = pts, segs = segs, length = acc,
            radius = z.radius or 800, zTolerance = z.zTolerance or CONFIG.NarrowZoneZTolerance or 2500,
            maxInside = z.maxInside or CONFIG.NarrowDefaultMaxInside or 2,
            speed = z.speed or CONFIG.NarrowDefaultSpeed or 650, axis = axis,
        }
    end
    return list
end
S.narrowZones = compileZones()

-- Ponto mais próximo do eixo da zona: distância horizontal, distância ao longo e o ponto.
local function zoneClosest(z, p)
    local bestD, bestS, bestX, bestY, bestZ = math.huge, 0, nil, nil, nil
    for _, s in ipairs(z.segs) do
        local d, k, nx, ny, nz = segInfo(p, s.a, s.b)
        if d < bestD then
            bestD, bestS, bestX, bestY, bestZ = d, s.acc + s.len * k, nx, ny, nz
        end
    end
    return bestD, bestS, bestX, bestY, bestZ
end

-- Zona que contém o ponto (com "extra" de folga no raio), ou nil.
local function narrowZoneAt(p, extra)
    if p == nil or #S.narrowZones == 0 then return nil end
    local ex = extra or 0
    for _, z in ipairs(S.narrowZones) do
        local d, _, _, _, nz = zoneClosest(z, p)
        if d <= z.radius + ex and math.abs((p.Z or nz) - nz) <= z.zTolerance then return z end
    end
    return nil
end

-- Sentido do carro (+1/-1) em relação ao eixo da zona (do primeiro ponto para o último).
local function zoneSign(z, fx, fy)
    if not z.axis then return 1 end
    return ((fx * z.axis.X + fy * z.axis.Y) >= 0) and 1 or -1
end

-- Vetor de marcha horizontal do carro (velocidade se estiver andando; senão a frente).
local function headingOf(v)
    local vel = v:GetVelocity()
    local spd = math.sqrt(vel.X * vel.X + vel.Y * vel.Y)
    if spd > 100 then return vel.X / spd, vel.Y / spd, spd end
    local f = v:GetActorForwardVector()
    local n = math.sqrt(f.X * f.X + f.Y * f.Y)
    if n < 0.01 then return nil, nil, spd end
    return f.X / n, f.Y / n, spd
end

-- O carro está indo na direção do ponto mais próximo do trecho? (diferencia quem se aproxima
-- de quem acabou de sair do outro lado; o eixo aponta do início para o fim da zona).
local function headingTowardZone(z, loc, fx, fy)
    local _, _, nx, ny = zoneClosest(z, loc)
    if nx == nil then return false end
    local vx, vy = nx - loc.X, ny - loc.Y
    local n = math.sqrt(vx * vx + vy * vy)
    if n < 1 then return true end
    return (vx * fx + vy * fy) / n > 0.2
end

local function farFromOtherCars(p)
    for _, c in ipairs(S.cars) do
        local ref = c.lastLoc or c.spawnLoc
        if ref and dist2(ref, p) < CONFIG.MinGapBetweenCars then return false end
    end
    return true
end

-- Ponto sobre uma rua carregada no anel [Min, Max] em volta do jogador, fora da vista.
-- Pontos amostrados de cada spline, calculados uma vez por mapa (os splines são estáticos).
-- Evita milhares de chamadas UFunction a cada tentativa de spawn.
local function splineSamples(e)
    local key = e.roadName or nameOf(e.road)  -- nome UAID: único e estável (endereço pode ser reusado)
    local pts = S.samples[key]
    if pts then return pts end
    pts = {}
    local len = e.spline:GetSplineLength()
    local d = 0
    while len and d < len do
        local p = e.spline:GetLocationAtDistanceAlongSpline(d, 1)
        pts[#pts + 1] = { d = d, X = p.X, Y = p.Y, Z = p.Z }
        d = d + CONFIG.SampleStep
    end
    S.samples[key] = pts
    return pts
end

-- Verificado ao vivo em San Celeste (a cidade no alto do morro, em volta do início do Free Ride):
-- um LivingWorldSpline passa a 16 m da praça, mas os pontos dele no anel de spawn ficam no pé
-- do morro. Com sentido sorteado, metade dos carros se afastava e nenhum cruzava a cidade.
-- Agora: em rua que passa perto do jogador (PassByDistance), o carro nasce indo NA DIREÇÃO
-- do ponto mais próximo do jogador e esses pontos têm preferência (PassByPreference).
-- Velocidade do jogador: a do veículo em que ele está preso (dirigindo/passageiro) ou a do pawn.
local function playerVelocity(player)
    if not alive(player) then return nil end
    local ok, vel = pcall(function()
        local par = player:GetAttachParentActor()
        if alive(par) then return par:GetVelocity() end
        return player:GetVelocity()
    end)
    return ok and vel or nil
end

local function findSpawnPoint(playerLoc, camLoc, camFwd, playerVel)
    local candidates = {}
    -- Pass-by separado por política (coordenador, 27/11): em twoWay o carro pode nascer no
    -- sentido contrário ao da spline e vir de frente para o jogador (PassByPreference); em
    -- oneWay ele nunca inverte — nasce ATRÁS do jogador no sentido natural e simplesmente
    -- passa por ele. PassByPreference só é consultado para rotas twoWay.
    local passByTwo, passByOne = {}, {}
    -- Jogador em movimento (a pé ou no carro): anel empurrado para longe e frente proibida.
    local pvx, pvy = playerVel and playerVel.X or 0, playerVel and playerVel.Y or 0
    local pspd = math.sqrt(pvx * pvx + pvy * pvy)
    local minD = math.max(CONFIG.SpawnMinDistance, pspd * CONFIG.SpawnLeadTime)
    local maxD = math.max(CONFIG.SpawnMaxDistance, minD + CONFIG.SpawnRingWidth)
    local moving = pspd >= CONFIG.SpawnAheadMinSpeed
    local dirX, dirY = 0, 0
    if moving then dirX, dirY = pvx / pspd, pvy / pspd end
    -- Jogador dentro de um trecho estreito: sem preferência pass-by (senão todos os carros
    -- nascem convergindo para a mesma boca e viram fila).
    local playerNarrow = narrowZoneAt(playerLoc, 0) ~= nil
    for _, e in ipairs(S.roads) do
        if routeValid(e) and not (e.roadName and S.testingRoutes[e.roadName]) then
            local pts = splineSamples(e)
            -- Ponto da rua mais perto do jogador (distância ao longo do spline).
            local nearestD, nearestH, nearestPt = nil, math.huge, nil
            for _, p in ipairs(pts) do
                local h = dist2(p, playerLoc)
                if h < nearestH then nearestD, nearestH, nearestPt = p.d, h, p end
            end
            local passes = nearestH <= CONFIG.PassByDistance and not playerNarrow
                and not narrowZoneAt(nearestPt, 0)
            for _, p in ipairs(pts) do
                local h = dist2(p, playerLoc)
                local ahead = moving and h > 0 and ((p.X - playerLoc.X) * dirX + (p.Y - playerLoc.Y) * dirY) / h > CONFIG.SpawnAheadCos
                if h >= minD and h <= maxD and not ahead and not inView(camLoc, camFwd, p)
                    and farFromOtherCars(p) and not nearObjective(p)
                    and not narrowZoneAt(p, CONFIG.NarrowSpawnBuffer) then
                    local cand = { e = e, d = p.d, p = p }
                    if passes then
                        -- Andar para frente aumenta d: o jogador está à frente se nearestD > d.
                        if e.twoWay then
                            cand.towardPlayer = true
                            cand.opposite = nearestD < p.d
                            passByTwo[#passByTwo + 1] = cand
                        elseif nearestD > p.d then
                            -- Mão única: só é pass-by se a marcha NATURAL (d crescente) leva
                            -- do ponto de spawn até o ponto mais próximo do jogador.
                            cand.towardPlayer = true
                            cand.opposite = false
                            passByOne[#passByOne + 1] = cand
                        end
                    end
                    candidates[#candidates + 1] = cand
                end
            end
        end
    end
    if #candidates == 0 then return nil end
    local near = 0
    for _, car in ipairs(S.cars) do
        local l = car.lastLoc or car.spawnLoc
        if car.phase ~= "released" and l and dist2(l, playerLoc) < CONFIG.PassByDistance * 1.5 then near = near + 1 end
    end
    local nearOk = near < CONFIG.PassByMaxNear
    -- twoWay: a preferência aleatória antiga; oneWay: usar os pontos atrás do jogador sempre
    -- (é o pass-by natural e não há risco de contramão).
    local useTwo = #passByTwo > 0 and nearOk and math.random() < CONFIG.PassByPreference
    local pool = candidates
    if useTwo then
        pool = passByTwo
    elseif nearOk and #passByOne > 0 then
        pool = passByOne
    end
    local c = pool[math.random(1, #pool)]
    if not routeValid(c.e) then return nil end
    local rot = c.e.spline:GetRotationAtDistanceAlongSpline(c.d, 1)
    -- Contramão só existe em rota twoWay; em oneWay o sentido é sempre o natural da spline.
    local opposite = false
    if c.e.twoWay then
        if c.towardPlayer then
            opposite = c.opposite == true
        else
            opposite = math.random() < 0.5
        end
    end
    local yaw = rot.Yaw + (opposite and 180 or 0)
    -- Nasce na faixa calculada da ROTA (twoWay) ou no eixo da spline (oneWay).
    local right = math.rad(yaw + 90)
    local off = c.e.laneOffset
    if off == nil then off = c.e.twoWay and (CONFIG.LaneOffset or 0) or 0 end
    local loc = { X = c.p.X + math.cos(right) * off, Y = c.p.Y + math.sin(right) * off, Z = c.p.Z + CONFIG.SpawnHeightOffset }
    return { kind = c.e.kind, road = c.e.road, roadName = c.e.roadName, spline = c.e.spline,
        speed = c.e.speed, laneOffset = off,
        width = c.e.width, clearanceKnown = c.e.clearanceKnown,
        minRight = c.e.minRight, minLeft = c.e.minLeft,
        twoWay = c.e.twoWay == true, oneWay = c.e.twoWay ~= true,
        avoidObstacles = c.e.avoidObstacles, canHitObstacles = c.e.canHitObstacles,
        opposite = opposite, probation = c.e.probation == true }, loc,
        { Pitch = 0, Yaw = yaw, Roll = 0 }
end

-- Rota mais próxima para continuar depois do fim do caminho, no sentido do carro.
local function nearestRoute(p, carYaw, exceptSpline)
    local best, bestD, bestOpp = nil, CONFIG.RerouteMaxDistance, false
    for _, e in ipairs(S.roads) do
        -- Rota nova só depois de aprovada (não manda carro que já está andando para uma
        -- trilha de carroça desconhecida).
        if routeValid(e) and not sameObj(e.spline, exceptSpline)
            and not (e.probation and (not e.roadName or not S.routeTested[e.roadName])) then
            local ok, q, rot = pcall(function()
                local key = e.spline:FindInputKeyClosestToWorldLocation(p)
                local dd = e.spline:GetDistanceAlongSplineAtSplineInputKey(key)
                return e.spline:GetLocationAtDistanceAlongSpline(dd, 1), e.spline:GetRotationAtDistanceAlongSpline(dd, 1)
            end)
            if ok and q then
                local d = dist2(q, p)
                if d < bestD then
                    local diff = math.abs(((rot.Yaw - carYaw + 180) % 360) - 180)
                    best, bestD, bestOpp = e, d, diff > 90
                end
            end
        end
    end
    if not best then return nil end
    -- Sentido contrário só em rota de mão dupla; em mão única segue o sentido natural.
    if not best.twoWay then bestOpp = false end
    return { kind = best.kind, road = best.road, roadName = best.roadName, spline = best.spline,
        speed = best.speed, laneOffset = best.laneOffset,
        width = best.width, clearanceKnown = best.clearanceKnown,
        minRight = best.minRight, minLeft = best.minLeft,
        twoWay = best.twoWay == true, oneWay = best.twoWay ~= true,
        avoidObstacles = best.avoidObstacles, canHitObstacles = best.canHitObstacles,
        opposite = bestOpp }
end

---------------------------------------------------------------------------
-- Spawn com os spawners do jogo
---------------------------------------------------------------------------
-- Acrescenta uma tag de ator (TArray<FName>; append por índice Num+1, verificado ao vivo).
local function addTag(actor, tag)
    if not alive(actor) then return end
    pcall(function()
        local name = FName(tag)
        if actor:ActorHasTag(name) then return end
        local tags = actor.Tags
        tags[#tags + 1] = name
    end)
end

local isGarageVehicle -- definido logo abaixo (usa hasTag)
local function hasTag(actor, tag)
    if not alive(actor) then return false end
    local ok, r = pcall(function() return actor:ActorHasTag(FName(tag)) end)
    return ok and r == true
end

isGarageVehicle = function(v) return v ~= nil and hasTag(v, CONFIG.GarageTag) end

local function spawnSpawner(classPath, loc, rot)
    local cls = getClass(classPath)
    if not cls then log("classe não encontrada: " .. classPath); return nil end
    local world = UEHelpers.GetWorld()
    if not valid(world) then return nil end
    local actor = world:SpawnActor(cls, loc, rot)
    if not alive(actor) then return nil end
    addTag(actor, CONFIG.SpawnerTag)
    -- Os BP_Spawner_* têm bAutoSpawn=true (verificado). Se algum não tiver, pede o spawn.
    local comp = actor.ActorSpawner
    if valid(comp) and not comp.bAutoSpawn then pcall(function() comp:SpawnAsynchronous() end) end
    return actor
end

local function spawnedInstance(spawnerActor)
    if not alive(spawnerActor) then return nil end
    local comp = spawnerActor.ActorSpawner
    if not valid(comp) then return nil end
    local inst = comp:GetSpawnedActorInstance()
    if alive(inst) then return inst end
    return nil
end

local function driverSeat(vehicle)
    if not alive(vehicle) then return nil end
    local seats = vehicle:GetVehicleSeatsComponent()
    if not valid(seats) then return nil end
    local n = seats:GetSeatsCount() or 1
    for i = 0, n - 1 do
        local s = seats:GetSeat(i)
        if valid(s) and s:IsDriverSeat() then return s end
    end
    local s0 = seats:GetSeat(0)
    return valid(s0) and s0 or nil
end

local function seatedDriver(vehicle)
    local seat = driverSeat(vehicle)
    if not seat then return nil end
    local c = seat.SeatedCharacter
    if alive(c) then return c end
    return nil
end

-- O jogador está DENTRO do carro agora (sem contar o registro de proteção): dirigindo, no banco
-- do motorista, sentado em qualquer banco (GetSeatedPlayerCharacter) ou com IsPlayerInVehicle.
-- Usado para renovar a proteção só quando ele está de fato no carro (um carro só protegido não
-- renova o prazo sozinho).
local function playerInsideVehicle(vehicle)
    if not alive(vehicle) then return false end
    local okD, driving = pcall(function() return vehicle:IsPlayerDriving() end)
    if okD and driving == true then return true end
    local p = UEHelpers.GetPlayer()
    if sameObj(seatedDriver(vehicle), p) then return true end
    local seats = vehicle:GetVehicleSeatsComponent()
    if valid(seats) then
        local ok, s = pcall(function() return seats:GetSeatedPlayerCharacter() end)
        if ok and alive(s) then return true end
    end
    -- IsPlayerInVehicle é o agregado do jogo (verificado ao vivo); reforço para a regra
    -- "nunca destruir um carro com o jogador dentro".
    local okI, inVeh = pcall(function() return vehicle:IsPlayerInVehicle() end)
    return okI and inVeh == true
end

-- "Carro do jogador": protegido pelo registro ou com o jogador dentro. O tráfego não destrói,
-- não religa a rota e não devolve ao trânsito nenhum carro que responda true aqui.
local function isPlayerVehicle(vehicle)
    if not alive(vehicle) then return false end
    if isProtectedVehicle(vehicle) then return true end
    return playerInsideVehicle(vehicle)
end

-- Velocidade de cruzeiro da rota: a da fonte/rota custom (calçada, carroça) ou a global.
-- A reação a obstáculos e o trecho estreito continuam baixando este limite quando preciso.
local function routeSpeed(r)
    local s = r and r.speed
    if s and s > 0 then return s end
    return (CONFIG.AISpeedLimit and CONFIG.AISpeedLimit > 0) and CONFIG.AISpeedLimit or 100000
end

-- Faixa da rota. Em rota oneWay o valor é 0 (a spline é a linha de marcha); CONFIG.LaneOffset
-- só cobre rota herdada sem política. Usado por startDriving, clearObstacle, desvio, narrowApply
-- e releaseCar para sempre voltar à faixa DA ROTA (auditoria P0-2/P1-4).
local function laneOf(r)
    if r and r.laneOffset ~= nil then return r.laneOffset end
    -- Rota herdada de um carregamento anterior sem laneOffset: se já é oneWay, a spline é a
    -- linha de marcha (0), não o LaneOffset global de 180 (revisão 2026-11-27, baixo).
    if r and (r.oneWay == true or r.twoWay == false) then return 0 end
    return CONFIG.LaneOffset or 0
end

---------------------------------------------------------------------------
-- Faróis (noite / mau tempo)
---------------------------------------------------------------------------
-- Relógio e clima do MafiaWorld (mesmo estado Lua do MafiaFreeRide). Sem ele, não mexe nos
-- faróis: a hora do jogo é a única fonte confiável de "noite" no estado Lua.
local function worldHourWeather()
    local mw = rawget(_G, "MafiaWorld")
    local st = type(mw) == "table" and mw.State or nil
    if type(st) ~= "table" then return nil, nil end
    return tonumber(st.hour), st.weather
end

-- Pura (testável): faróis ligados nesta hora/clima? Fim da tarde/noite, madrugada e
-- chuva/tempestade/neblina. De dia e com tempo limpo, desligados.
local function headlightsWanted(hour, weather)
    if CONFIG.HeadlightsEnabled ~= true then return false end
    local h = tonumber(hour)
    if not h then return false end
    if h >= (CONFIG.HeadlightsFromHour or 18.5) or h < (CONFIG.HeadlightsUntilHour or 6.5) then
        return true
    end
    if CONFIG.HeadlightsInBadWeather
        and (weather == "rain" or weather == "storm" or weather == "fog") then
        return true
    end
    return false
end

local function applyHeadlights(car, v, on)
    if not alive(v) then return false end
    local state = on and (CONFIG.LightStateOn or 1) or (CONFIG.LightStateAutomatic or 0)
    local ok = pcall(function()
        v:SetLightState(CONFIG.LowBeamLightType or 2, state)
        v:SetLightState(CONFIG.RunningLightType or 4, state)
    end)
    if ok then car.headlightsOn, car.headlightsAt = on, now() end
    return ok
end

-- Reafirma a cada HeadlightReassertSec: a IA/o jogo pode resetar o SetLightState.
local function updateHeadlights(car, v)
    if not alive(v) then return end
    local hour, weather = worldHourWeather()
    local want = headlightsWanted(hour, weather)
    local t = now()
    if car.headlightsOn == want and car.headlightsAt
        and (t - car.headlightsAt) < (CONFIG.HeadlightReassertSec or 30) then
        return
    end
    applyHeadlights(car, v, want)
end

-- Sonda opcional (desligada por padrão): aumenta o lookahead da IA nativa uma vez por carro.
-- Medido ao vivo: UH13VehicleInputHandlerCar.ObstaclesDetectionMinLookAheadDistance = 2500 cm,
-- legível; a escrita no componente NÃO foi validada, por isso fica atrás de config e pcall,
-- com leitura de volta no log. Nada aqui bloqueia a direção se falhar.
local function tuneNativeLookahead(car, v)
    if CONFIG.NativeLookAheadEnabled ~= true or car.nativeLookDone then return end
    car.nativeLookDone = true
    local okC, comp = pcall(function() return v:GetInputHandlerComponent() end)
    if not (okC and valid(comp)) then
        dbg("IA nativa: input handler indisponível para " .. tostring(car.vehicleName))
        return
    end
    local okW = pcall(function()
        comp.ObstaclesDetectionMinLookAheadDistance = CONFIG.NativeLookAheadDistance
    end)
    local okR, val = pcall(function() return comp.ObstaclesDetectionMinLookAheadDistance end)
    if okW and okR and type(val) == "number" then
        log(string.format("IA nativa: lookahead de %s = %.0f cm", tostring(car.vehicleName), val))
    else
        log("IA nativa: não consegui ajustar o lookahead (segue o padrão)")
    end
end

local function startDriving(car)
    local v, r = car.vehicle, car.route
    if not alive(v) or not routeValid(r) then return false end
    v:StartEngine(true)
    -- Freio/freio de mão de uma recuperação cancelada não podem segurar a retomada (auditoria
    -- da revisão 2026-11-27: endReverse de rota inválida armava o freio de mão e o reroute
    -- reemitia a rota sem soltá-lo).
    pcall(function() v:SetBrake(0); v:SetHandbrake(0) end)
    v:SetAIStyle(CONFIG.AIStyle)
    v:SetAISpeedLimit(routeSpeed(r))
    v:SetPathTargetOffset(laneOf(r))
    local avoid = (r.avoidObstacles ~= nil) and r.avoidObstacles or CONFIG.AvoidObstacles
    local canHit = (r.canHitObstacles ~= nil) and r.canHitObstacles or CONFIG.CanHitObstacles
    if r.kind == "roadmap" then
        v:FollowRoadmap(r.road, avoid, canHit)
    else
        v:FollowSplinePath(r.spline, CONFIG.MovementEndType, avoid, canHit, false, r.opposite == true)
    end
    try("lookahead nativo", tuneNativeLookahead, car, v)
    try("faróis", updateHeadlights, car, v)
    return true
end

local function destroyActor(a)
    if alive(a) then pcall(function() a:K2_DestroyActor() end) end
end

---------------------------------------------------------------------------
-- Rotas custom ("kind=custom"): ator vazio + USplineComponent
---------------------------------------------------------------------------
-- Pontos no leito da rua, validados antes de virar rota. O holder é criado uma vez por mundo e
-- guardado no estado (herda na recarga). Nada de StaticFindObject/FindAllOf: as classes /Script
-- vêm do resolve (cache permanente). O componente é relido do ator a cada uso (routeValid).
local ROUTE_EPS = 50 -- cm: pontos mais perto que isto contam como duplicados (ruído do navmesh)

-- Valida a polilinha sem tocar em UObject. Devolve comprimento (cm) ou nil + motivo.
local function validateRoutePoints(pts)
    if type(pts) ~= "table" then return nil, "sem pontos" end
    local n = #pts
    if n < CONFIG.CustomRouteMinPoints then return nil, "pontos insuficientes" end
    if n > CONFIG.CustomRouteMaxPoints then return nil, "pontos demais" end
    local total, rise = 0, 0
    for i = 1, n do
        local p = pts[i]
        if type(p) ~= "table" or tonumber(p.X) == nil or tonumber(p.Y) == nil or tonumber(p.Z) == nil then
            return nil, "ponto inválido em " .. i
        end
        if i > 1 then
            local a = pts[i - 1]
            local dx, dy, dz = p.X - a.X, p.Y - a.Y, p.Z - a.Z
            local h = math.sqrt(dx * dx + dy * dy)
            if h < ROUTE_EPS then return nil, "pontos coincidentes em " .. i end
            local slope = math.abs(dz) / h
            if slope > CONFIG.CustomRouteMaxSlope then
                return nil, string.format("slope %.2f no segmento %d", slope, i - 1)
            end
            if math.abs(dz) > CONFIG.CustomRouteMaxZJump then
                return nil, string.format("degrau de %.0f cm no segmento %d", math.abs(dz), i - 1)
            end
            total = total + math.sqrt(h * h + dz * dz)
            rise = rise + math.abs(dz)
        end
    end
    if total < CONFIG.CustomRouteMinLength then
        return nil, string.format("curta demais (%.0f m)", total / 100)
    end
    if total > CONFIG.CustomRouteMaxLength then
        return nil, string.format("longa demais (%.0f m)", total / 100)
    end
    if rise > CONFIG.CustomRouteMaxTotalRise then
        return nil, string.format("subida acumulada %.0f cm", rise)
    end
    return total
end

local function copyPoints(pts)
    local out = {}
    for i = 1, #pts do
        local p = pts[i]
        out[i] = { X = tonumber(p.X), Y = tonumber(p.Y), Z = tonumber(p.Z) }
    end
    return out
end

-- Definições válidas (CONFIG.CustomRoutes + runtime), com pontos copiados e comprimento.
-- Rota reprovada (validação ou prova) fica em S.badRoutes e não volta nesta sessão;
-- AddCustomRoute limpa a marca para uma nova tentativa.
local function routeDefs()
    local out = {}
    local function add(def)
        if type(def) ~= "table" or type(def.id) ~= "string" or def.id == "" then return end
        if def.enabled == false then return end
        local roadName = "custom:" .. def.id
        if S.badRoutes[roadName] then return end
        local length, why = validateRoutePoints(def.points)
        if not length then
            S.badRoutes[roadName] = true
            log("rota custom " .. def.id .. " rejeitada: " .. tostring(why))
            return
        end
        -- Atenção ao idiom: `(cond and false) or nil` vira nil. Booleano falso é válido aqui.
        local avoid = def.avoidObstacles
        if type(avoid) ~= "boolean" then avoid = nil end
        local canHit = def.canHitObstacles
        if type(canHit) ~= "boolean" then canHit = nil end
        out[#out + 1] = {
            id = def.id, points = copyPoints(def.points), length = length,
            speed = tonumber(def.speed) or CONFIG.CustomRouteSpeed,
            laneOffset = tonumber(def.laneOffset),
            -- Política de sentido da custom (P0-2): oneWay por padrão; twoWay=true só vale com
            -- largura declarada (width, cm) >= TwoWayMinWidth. Sem largura, nunca dois sentidos.
            width = tonumber(def.width),
            twoWay = def.twoWay == true,
            avoidObstacles = avoid, canHitObstacles = canHit,
            probation = def.probation == true,
        }
    end
    for _, def in ipairs(CONFIG.CustomRoutes or {}) do add(def) end
    for _, def in ipairs(S.runtimeRoutes or {}) do add(def) end
    return out
end

-- Cria/reusa o ator vazio com o USplineComponent da rota (pontos em coordenadas de mundo; o
-- ator fica na origem). Mundo trocado: solta a referência sem tocar no ator do mundo anterior.
local function ensureCustomHolder(def)
    local world = UEHelpers.GetWorld()
    if not valid(world) then return nil end
    local waddr = addrOf(world)
    local rec = S.routeHolders[def.id]
    if rec and rec.worldAddr == waddr and valid(rec.holder) and valid(rec.spline) then return rec end
    if rec and rec.worldAddr ~= waddr then S.routeHolders[def.id] = nil end
    local actorCls = resolve("/Script/Engine.Actor")
    local splineCls = resolve(CONFIG.SplineComponentClass)
    local kml = resolve("/Script/Engine.Default__KismetMathLibrary")
    if not (valid(actorCls) and valid(splineCls) and valid(kml) and waddr) then return nil end
    local holder = try("SpawnActor rota", function()
        return world:SpawnActor(actorCls, { X = 0, Y = 0, Z = 0 }, { Pitch = 0, Yaw = 0, Roll = 0 })
    end)
    if not alive(holder) then return nil end
    addTag(holder, CONFIG.CustomRouteTag)
    local comp = try("AddComponentByClass", function()
        local xf = kml:MakeTransform({ X = 0, Y = 0, Z = 0 }, { Pitch = 0, Yaw = 0, Roll = 0 },
            { X = 1, Y = 1, Z = 1 })
        return holder:AddComponentByClass(splineCls, false, xf, false)
    end)
    if not valid(comp) then destroyActor(holder); return nil end
    local setOk = pcall(function() comp:SetSplinePoints(def.points, 1, true) end) -- 1 = World
    if not setOk then
        destroyActor(holder)
        log("ERRO: SetSplinePoints na rota " .. def.id)
        return nil
    end
    local len = tonumber(try("GetSplineLength", function() return comp:GetSplineLength() end))
    if not len or len <= 0 then destroyActor(holder); return nil end
    local tol = CONFIG.CustomRouteLengthTolerance or 0.10
    if math.abs(len - def.length) > def.length * tol then
        log(string.format("rota custom %s: spline %.0f m difere da polilinha %.0f m",
            def.id, len / 100, def.length / 100))
        destroyActor(holder)
        return nil
    end
    rec = { holder = holder, holderName = nameOf(holder), spline = comp, worldAddr = waddr, length = len }
    S.routeHolders[def.id] = rec
    if S.live and S.live.roads then
        local a = addrOf(holder)
        if a then S.live.roads[a] = true end
    end
    log(string.format("rota custom %s: holder criado (%.0f m, %d pontos)", def.id, len / 100, #def.points))
    return rec
end

-- Fontes custom para o refreshRoads. Devolve quantas entraram.
customSources = function(list)
    local n = 0
    for _, def in ipairs(routeDefs()) do
        local rec = ensureCustomHolder(def)
        if rec then
            local roadName = "custom:" .. def.id
            -- Rota custom: mão única por padrão (o USplineComponent não tem clearance). Dois
            -- sentidos só se a def declarar twoWay=true E uma largura conhecida >= mínimo.
            local cwidth = tonumber(def.width)
            local cknown = cwidth ~= nil
            local ctwo = def.twoWay == true and cknown
                and routeDirection(cwidth, true, CONFIG.AllowTwoWay, CONFIG.TwoWayMinWidth) == "twoWay"
            local lane = tonumber(def.laneOffset)
            if lane == nil then lane = ctwo and (CONFIG.LaneOffset or 0) or 0 end
            list[#list + 1] = {
                kind = "custom", customId = def.id, road = rec.holder, roadName = roadName,
                spline = rec.spline, speed = def.speed, laneOffset = lane,
                width = cwidth, clearanceKnown = cknown,
                twoWay = ctwo, oneWay = not ctwo,
                avoidObstacles = def.avoidObstacles, canHitObstacles = def.canHitObstacles,
                probation = def.probation and not S.routeTested[roadName],
            }
            n = n + 1
        end
    end
    return n
end

-- Path do navmesh entre dois pontos (diagnóstico; só leitura). UNavigationPath.PathPoints é um
-- TArray userdata: GetArrayNum() e [i].X/Y/Z (não existe #arr no UE4SS).
local function navPathPoints(a, b)
    local world = UEHelpers.GetWorld()
    local nav = resolve("/Script/NavigationSystem.Default__NavigationSystemV1")
    if not (valid(world) and valid(nav)) then return nil, "sem NavigationSystemV1" end
    local ok, path = pcall(function()
        return nav:FindPathToLocationSynchronously(world, a, b, nil, nil)
    end)
    if not ok or not valid(path) then
        return nil, "FindPathToLocationSynchronously falhou: " .. tostring(path)
    end
    local okv, isvalid = pcall(function() return path:IsValid() end)
    if not (okv and isvalid) then return nil, "path inválido" end
    local okp, partial = pcall(function() return path:IsPartial() end)
    local arr = path.PathPoints
    local okn, count = pcall(function() return arr:GetArrayNum() end)
    if not okn or not count then return nil, "sem PathPoints" end
    local pts = {}
    for i = 1, count do
        local q = arr[i]
        if q then pts[#pts + 1] = { X = q.X, Y = q.Y, Z = q.Z } end
    end
    local okl, len = pcall(function() return path:GetPathLength() end)
    return { points = pts, length = tonumber(len) or 0, partial = (okp and partial) == true }
end

-- Solta a instância do spawner e destrói o spawner. Verificado ao vivo: os BP_Spawner_* têm
-- bAutoDestroy=true, então destruir o spawner DESTRÓI junto o ator que ele criou, a não ser
-- que antes se chame RemoveSpawnedActorInstance (aí o ator fica no mundo, normal).
-- Spawn ainda pendente: cancelado antes, para não completar depois sem dono.
-- Instâncias que o spawner ainda considera dele (SpawnedActorInstances, TArray<AActor*>).
local function spawnerInstances(comp)
    local list = {}
    pcall(function()
        local arr = comp.SpawnedActorInstances
        for i = 1, #arr do
            local e = arr[i]
            if e ~= nil and alive(e) then list[#list + 1] = e end
        end
    end)
    return list
end

-- Bug (roubo): um carro abandonado sumiu porque destruir o spawner leva junto o que ainda está
-- ligado a ele (bAutoDestroy) quando a referência guardada estava nil ou o Remove não pegou.
-- Agora: solta TODA instância que o próprio spawner lista, confere lendo de novo e, se ainda
-- sobrar alguma ligada, NÃO destrói o spawner (fica no mundo, inofensivo, com a tag; a varredura
-- da próxima carga tenta de novo). keepInstances = true: as instâncias devem continuar vivas.
local function detachAndDestroySpawner(spawner, instance, keepInstances)
    if not alive(spawner) then return end
    local comp = spawner.ActorSpawner
    if valid(comp) then
        try("CancelSpawn", function()
            if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end
        end)
        local insts = spawnerInstances(comp)
        if instance ~= nil and alive(instance) then insts[#insts + 1] = instance end
        for _, inst in ipairs(insts) do
            pcall(function() comp:RemoveSpawnedActorInstance(inst) end)
        end
        local left = spawnerInstances(comp)
        if #left > 0 then
            if keepInstances ~= false then
                log("spawner ainda com " .. #left .. " instância(s) ligada(s): mantido para não levar o carro junto")
                return
            end
        end
    end
    destroyActor(spawner)
end

-- O roubo de carros (MafiaCarTheft, mesmo estado Lua) marca o carro que está roubando em
-- _G.CARTHEFT_job.vehicle. Só compara endereços: não toca no objeto do job.
local function claimedByTheft(car)
    local job = rawget(_G, "CARTHEFT_job")
    if type(job) ~= "table" or job.vehicle == nil or car.vehicle == nil then return false end
    return sameObj(job.vehicle, car.vehicle)
end

-- O carro deixa de ser do mod (jogador entrou / motorista saiu / roubo): carro e NPC viram
-- atores comuns do mundo, sem vínculo com spawner nenhum. O mod para de dirigir o carro e só
-- volta a mexer nele para destruí-lo quando ficar abandonado (ver fase "released").
local function releaseCar(car, reason)
    if car.phase == "released" then return end
    -- Carro ainda escondido (spawn em andamento): volta a aparecer, vira carro comum.
    if car.hidden and alive(car.vehicle) then
        local v = car.vehicle
        pcall(function() v:SetActorHiddenInGame(false) end)
        car.hidden = nil
    end
    -- Handoff (auditoria P1-6): carro liberado por QUALQUER motivo que não seja o jogador
    -- entrando não pode sair andando sozinho. Para a IA e segura o carro (freio + freio de mão).
    -- "Jogador entrou": o jogo assume o carro e o mod não toca em nada — EXCETO se a entrada
    -- aconteceu no meio da ré direta, quando potência/marcha de ré ficariam presas no carro dele.
    local wasReversing = car.reversing == true
    if alive(car.vehicle) and (reason ~= "jogador entrou" or wasReversing) then
        local v = car.vehicle
        pcall(function() v:SetPathTargetOffset(laneOf(car.route)) end) -- faixa DA ROTA
        pcall(function() v:StopFollowingSplinePath() end)
        pcall(function() v:SetPower(0) end)
        if reason == "jogador entrou" then
            pcall(function() v:SetBrake(0); v:SetHandbrake(0); v:SetGear(1) end)
        else
            pcall(function() v:SetBrake(1); v:SetHandbrake(1); v:SetGear(1) end)
        end
    end
    if alive(car.vehicle) and car.hornOn then pcall(function() car.vehicle:DeactivateHorn() end) end
    car.obsLimit, car.hornOn, car.swerveUntil, car.blockedSince = nil, nil, nil, nil
    car.swerveObs, car.swerveTries, car.stopSince, car.leaderStopSince = nil, nil, nil, nil
    car.freeSince, car.jamRetryAt, car.swerveDeniedAt = nil, nil, nil
    car.reversing, car.reversePhase = nil, nil
    car.reverseUntil, car.reverseSettleUntil, car.reverseStartLoc = nil, nil, nil
    car.reverseEndLoc, car.reverseMoved, car.reverseSide, car.reverseAvoidSide = nil, nil, nil, nil
    car.reverseEngageUntil, car.reverseKickAt, car.reverseKickDone, car.reverseSteerLogged = nil, nil, nil, nil
    car.recoverUntil, car.recoverSide, car.recoverObsAddr = nil, nil, nil
    car.stuckSince, car.stuckGaveUp, car.stuckAtLoc = nil, nil, nil
    car.narrowHold, car.narrowLimit, car.narrowZone = nil, nil, nil
    car.narrowWaitSince, car.narrowSince = nil, nil
    -- Rota nova em prova que foi liberada (roubo/jogador): libera a rota para outro teste.
    if car.route and car.route.probation and car.route.roadName then
        S.testingRoutes[car.route.roadName] = nil
    end
    -- Carro liberado não fica mais com farol forçado pelo tráfego: volta a Automatic (o jogo
    -- controla o carro do jogador/mundo). Só toca se ainda estiver vivo.
    if alive(car.vehicle) then
        pcall(function()
            car.vehicle:SetLightState(CONFIG.LowBeamLightType or 2, CONFIG.LightStateAutomatic or 0)
            car.vehicle:SetLightState(CONFIG.RunningLightType or 4, CONFIG.LightStateAutomatic or 0)
        end)
    end
    car.headlightsOn, car.headlightsAt = nil, nil
    detachAndDestroySpawner(car.vehSpawner, car.vehicle, true)
    detachAndDestroySpawner(car.drvSpawner, car.driver, true)
    car.vehSpawner, car.drvSpawner = nil, nil
    car.phase = "released"
    car.releasedAt = now()
    car.releaseReason = reason
    log("carro liberado: " .. tostring(car.vehicleName) .. " (" .. tostring(reason) .. ")")
end

-- Motorista morto / fora do banco: a IA de direção do AH13Vehicle NÃO depende do motorista
-- (bug relatado: o motorista morreu e o carro seguiu dirigindo). Para a IA e libera o carro
-- como abandonado (carro comum, roubável pelo E). O handoff (P1-6) agora segura o carro com
-- freio + freio de mão dentro de releaseCar; o motor continua ligado.
local function stopAndAbandon(car, reason)
    local v = car.vehicle
    if alive(v) and not isPlayerVehicle(v) then
        try("StopFollowingSplinePath", function() v:StopFollowingSplinePath() end)
        try("SetPower", function() v:SetPower(0) end)
        car.abandonedAt = now()
    end
    releaseCar(car, reason)
    log("carro parado e abandonado (" .. tostring(reason) .. ")")
end

-- "Seguir a vida" (2026-11-28): motorista vivo e sentado NUNCA é abandonado por engarrafamento.
-- Antes, o carro travado na vista virava carro abandonado (freio de mão, motorista sentado, sem
-- rota) e só sumia a 300 m fora da vista: virava barreira fixa, os de trás travavam, eram
-- abandonados também, e a rua inteira parava (ao vivo em 28/11 21:51: 8 abandonados com
-- motorista sentado na praça de San Celeste). Agora o carro recomeça: zera ré/desvio, tenta
-- outra rota próxima ou retoma a própria a partir de onde está, e ganha GoAroundSec para
-- contornar pela esquerda. Repete a cada ciclo de engarrafamento; fora da vista a remoção
-- normal (JamHiddenSec) continua valendo.
local function moveOn(car, vl, t, why)
    local v = car.vehicle
    if not alive(v) then return false end
    -- t é os.time() (tick principal). Intervalo mínimo: nenhum caminho pode reemitir a rota
    -- a cada tick (visto ao vivo antes da correção do relógio do trecho estreito).
    if car.moveOnAt and t - car.moveOnAt < CONFIG.MoveOnMinGapSec then return false end
    car.moveOnAt = t
    if car.hornOn then pcall(function() v:DeactivateHorn() end) end
    car.obsLimit, car.hornOn, car.swerveUntil, car.blockedSince = nil, nil, nil, nil
    car.swerveObs, car.swerveTries, car.stopSince, car.leaderStopSince = nil, nil, nil, nil
    car.freeSince, car.jamRetryAt, car.swerveDeniedAt = nil, nil, nil
    car.reverseTries, car.stuckGaveUp, car.reverseEndLoc = nil, nil, nil
    car.reverseBlockedBy, car.lastReverseResult, car.stuckSince, car.stuckAtLoc = nil, nil, nil, nil
    car.narrowHold, car.narrowLimit, car.narrowWaitSince = nil, nil, nil
    car.moveOnCount = (car.moveOnCount or 0) + 1
    local yaw = v:K2_GetActorRotation().Yaw
    local cur = routeValid(car.route) and car.route.spline or nil
    -- Alterna: tentativas ímpares procuram OUTRA rota próxima; pares (ou sem alternativa)
    -- retomam a própria rota a partir da posição atual.
    local nr = (car.moveOnCount % 2 == 1) and nearestRoute(vl, yaw, cur) or nil
    local how = "retomando a rota"
    if nr then
        car.route, how = nr, "rota alternativa"
    elseif not routeValid(car.route) then
        car.route = nearestRoute(vl, yaw, nil)
    end
    if not routeValid(car.route) then return false end
    local ok = pcall(startDriving, car)
    car.t0, car.movedAt, car.movedAccum = t, t, 0
    car.goAroundUntil = (S.obsClock or 0) + CONFIG.GoAroundSec
    log(string.format("seguir a vida: %s (%s, %s, vez %d)", tostring(car.vehicleName), tostring(why),
        how, car.moveOnCount))
    return ok
end

-- Motivos de releaseCar que NÃO tiram o carro do tráfego de verdade: carro liberado antes desta
-- versão (motivo desconhecido) ou por engarrafamento. Se o motorista do tráfego continua vivo e
-- sentado, o carro volta a dirigir (updateReleased).
local READOPT_REASONS = {
    ["engarrafado na vista sem saída"] = true,
    ["ré falhou na vista (engarrafado)"] = true,
    ["preso na boca do trecho estreito (na vista)"] = true,
}

---------------------------------------------------------------------------
-- Reação a obstáculos (loop próprio, ObstacleIntervalMs)
---------------------------------------------------------------------------
-- Relógio do loop de obstáculos (os.time tem resolução de 1 s).
S.obsClock = S.obsClock or 0

-- Velocidade de cruzeiro do carro agora (fuga, trecho estreito ou normal).
local function cruiseOf(car)
    -- Espera deliberada na passagem alternada do trecho estreito: parado (e sem desvio/buzina).
    if car.narrowHold then return 1 end
    if car.fleeUntil and (S.obsClock or 0) < car.fleeUntil then return CONFIG.FleeSpeedLimit end
    local cruise = routeSpeed(car.route)
    if car.narrowLimit and car.narrowLimit < cruise then return car.narrowLimit end
    return cruise
end

local function setLimit(car, v, limit)
    if car.obsLimit ~= limit then
        car.obsLimit = limit
        pcall(function() v:SetAISpeedLimit(limit) end)
    end
end

-- Volta ao normal: limite e faixa originais, buzina desligada.
local function clearObstacle(car, v)
    if car.obsLimit ~= nil then
        car.obsLimit = nil
        pcall(function() v:SetAISpeedLimit(cruiseOf(car)) end)
    end
    if car.swerveUntil ~= nil then
        car.swerveUntil = nil
        -- Volta à faixa da ROTA (não ao LaneOffset global; oneWay usa 0).
        pcall(function() v:SetPathTargetOffset(laneOf(car.route)) end)
    end
    if car.hornOn then car.hornOn = nil; pcall(function() v:DeactivateHorn() end) end
    car.blockedSince, car.swerveTries, car.stopSince, car.swerveObs = nil, nil, nil, nil
end

-- Pura (testável): escolha determinística do próximo sentido por tempo de espera; empate
-- desempata por nome. Recebe itens {since, name}.
local function narrowPick(items)
    local best
    for _, it in ipairs(items or {}) do
        if best == nil then
            best = it
        else
            local a, b = tonumber(it.since) or 0, tonumber(best.since) or 0
            if a < b or (a == b and tostring(it.name or "") < tostring(best.name or "")) then best = it end
        end
    end
    return best
end

-- Saída do trecho bloqueada? Aproximação sem trace: carro do MESMO sentido parado a menos de
-- NarrowExitProbe da boca oposta (auditoria P0-3: entrar com a saída travada emperra o corredor).
local function narrowExitBlocked(z, sign)
    local mouth = (sign > 0) and z.pts[#z.pts] or z.pts[1]
    if not mouth then return false end
    for _, c in ipairs(S.cars) do
        if c.phase == "driving" and alive(c.vehicle) and not c.reversing then
            local v = c.vehicle
            local ok, loc = pcall(function() return v:K2_GetActorLocation() end)
            if ok and loc and dist2(loc, mouth) <= CONFIG.NarrowExitProbe then
                local fx, fy, spd = headingOf(v)
                if fx and zoneSign(z, fx, fy) == sign and (spd or 0) < 50 then return true end
            end
        end
    end
    return false
end

-- Passagem alternada nos trechos estreitos, uma decisão a cada ObstacleIntervalMs.
-- Para cada zona: um sentido ativo por vez; entram no máximo z.maxInside carros do sentido;
-- quem está fora e sem preferência espera na boca (limite 1); quem acabou de sair não conta.
-- Prioridade: o carro que espera há mais tempo (narrowWaitSince); em empate, ordem estável.
-- Prazos (auditoria P0-3): verde máximo NarrowMaxGreenSec e stall se o carro da frente não
-- avança NarrowStallMove em NarrowStallSec. Carro JÁ DENTRO do corredor nunca é segurado.
-- Só mexe em carros em "driving" já revalidados por prepare()/verifyCar().
local function narrowPrepare(t)
    if #S.narrowZones == 0 then return end
    local locks = S.narrowLocks
    for _, z in ipairs(S.narrowZones) do
        local st = locks[z.name]
        if not st then st = { dir = nil, since = 0, emptySince = nil }; locks[z.name] = st end
        st.inside = { [1] = 0, [-1] = 0 }
        st.entering = { [1] = 0, [-1] = 0 }
        st.near = { [1] = 0, [-1] = 0 }
        st.waiters = {}
        -- Progresso do carro da frente por sentido (NarrowMaxGreen/NarrowStall).
        st.frontS = { [1] = nil, [-1] = nil }
        st.frontSpeed = { [1] = nil, [-1] = nil }
        st.frontStopSince = st.frontStopSince or { [1] = nil, [-1] = nil }
        st.progressS = st.progressS or { [1] = nil, [-1] = nil }
        st.lastProgressAt = st.lastProgressAt or {}
        st.exitBlocked = { [1] = false, [-1] = false }
        -- Lock herdado de um carregamento anterior sem verde marcado: começa a contar agora.
        if st.dir ~= nil and st.greenSince == nil then st.greenSince = t end
    end
    local recs = {}
    for _, car in ipairs(S.cars) do
        car.narrowHold, car.narrowLimit, car.narrowZone = nil, nil, nil
        -- Carro em recuperação (ré) fica fora da passagem alternada: o sentido dele muda com a
        -- velocidade da ré e ele não deve segurar/liberar o trecho durante a manobra.
        if car.phase == "driving" and alive(car.vehicle) and not isGarageVehicle(car.vehicle)
            and not car.reversing then
            local v = car.vehicle
            local loc = v:K2_GetActorLocation()
            local z, bestD, bestS = nil, math.huge, nil
            for _, zz in ipairs(S.narrowZones) do
                local d, s = zoneClosest(zz, loc)
                if d < bestD then z, bestD, bestS = zz, d, s end
            end
            local fx, fy, vspd = nil, nil, nil
            if z then fx, fy, vspd = headingOf(v) end
            if z and fx and bestD <= z.radius + CONFIG.NarrowHoldDistance then
                local inside = bestD <= z.radius
                local sign = zoneSign(z, fx, fy)
                local toward = inside or headingTowardZone(z, loc, fx, fy)
                local rec = { car = car, z = z, sign = sign, inside = inside, toward = toward,
                    zBestD = bestD, s = bestS, name = tostring(car.vehicleName or "") }
                recs[#recs + 1] = rec
                local st = locks[z.name]
                if inside then
                    st.inside[sign] = st.inside[sign] + 1
                    car.narrowSince = car.narrowSince or t
                    rec.since = car.narrowSince
                    -- Carro da frente do sentido: o eixo da zona vai do primeiro ao último
                    -- ponto, então + anda para bestS maior e - anda para bestS menor.
                    if bestS ~= nil and (st.frontS[sign] == nil
                        or (sign > 0 and bestS > st.frontS[sign])
                        or (sign < 0 and bestS < st.frontS[sign])) then
                        st.frontS[sign], st.frontSpeed[sign] = bestS, vspd or 0
                    end
                elseif toward then
                    st.near[sign] = st.near[sign] + 1
                    car.narrowWaitSince = car.narrowWaitSince or t
                    rec.since = car.narrowWaitSince
                    st.waiters[#st.waiters + 1] = rec
                else
                    rec.since = t
                    car.narrowSince = nil
                end
            else
                car.narrowWaitSince, car.narrowSince = nil, nil
            end
        else
            car.narrowWaitSince, car.narrowSince = nil, nil
        end
    end
    -- Saída bloqueada por sentido (para não entrar e travar o corredor) e carro da frente
    -- parado dentro (NarrowFrontStopSec): usados na decisão de entrada abaixo.
    for _, z in ipairs(S.narrowZones) do
        local st = locks[z.name]
        st.exitBlocked[1] = narrowExitBlocked(z, 1)
        st.exitBlocked[-1] = narrowExitBlocked(z, -1)
        for _, sign in ipairs({ 1, -1 }) do
            if st.inside[sign] > 0 and (st.frontSpeed[sign] or 0) < 50 then
                st.frontStopSince[sign] = st.frontStopSince[sign] or t
            else
                st.frontStopSince[sign] = nil
            end
        end
    end
    -- Libera o sentido ativo quando não há ninguém dele dentro nem se aproximando.
    for _, z in ipairs(S.narrowZones) do
        local st = locks[z.name]
        if st.dir ~= nil then
            if st.inside[st.dir] == 0 and st.near[st.dir] == 0 then
                st.emptySince = st.emptySince or t
                if t - st.emptySince >= CONFIG.NarrowReleaseSec then
                    st.dir, st.emptySince, st.greenSince = nil, nil, nil
                    st.progressS, st.lastProgressAt = { [1] = nil, [-1] = nil }, {}
                    dbg("trecho estreito " .. z.name .. ": livre (alterna o sentido)")
                end
            else
                st.emptySince = nil
            end
        end
    end
    -- Prazo de verde e falta de progresso (auditoria P0-3): o sentido ativo não segura o
    -- trecho para sempre. Se o outro espera, ele ganha a preferência; senão o lock abre.
    for _, z in ipairs(S.narrowZones) do
        local st = locks[z.name]
        if st.dir ~= nil then
            local active = st.dir
            local greenFor = t - (st.greenSince or t)
            local stalled = false
            if st.inside[active] > 0 and st.lastProgressAt[active] ~= nil then
                stalled = (t - st.lastProgressAt[active]) >= CONFIG.NarrowStallSec
            end
            if greenFor >= CONFIG.NarrowMaxGreenSec or stalled then
                -- Revisão 2026-11-27 (ALTO): nunca passa a vez ao outro sentido enquanto um
                -- carro do sentido ativo ainda está DENTRO do corredor. O stall é justamente o
                -- caso em que ele está parado lá dentro; conceder o outro criaria encontro
                -- frontal. Solta o lock (os de dentro seguem andando) e deixa o updateCar/jam
                -- tratar o carro travado; o próximo prepare pode readotar o sentido ativo.
                if (st.inside[active] or 0) > 0 then
                    st.dir, st.greenSince, st.emptySince = nil, nil, nil
                    st.progressS, st.lastProgressAt = { [1] = nil, [-1] = nil }, {}
                    dbg("trecho estreito " .. z.name .. ": sentido " .. (active > 0 and "+" or "-")
                        .. " sem progresso com carro dentro; lock solto sem flip")
                else
                    local other = -active
                    local otherWaits = (st.near[other] or 0) > 0 or (st.inside[other] or 0) > 0
                    st.dir = otherWaits and other or nil
                    st.since = t
                    st.greenSince = otherWaits and t or nil
                    st.emptySince = nil
                    st.progressS, st.lastProgressAt = { [1] = nil, [-1] = nil }, {}
                    dbg("trecho estreito " .. z.name .. ": sentido " .. (active > 0 and "+" or "-")
                        .. (stalled and " sem progresso" or " no tempo máximo de verde")
                        .. (otherWaits and "; passa a vez ao outro" or "; lock liberado"))
                end
            end
        end
    end
    -- Progresso do carro da frente no sentido ativo: atualiza a linha de base quando ele anda
    -- NarrowStallMove; o stall acima dispara se passar NarrowStallSec sem isso.
    for _, z in ipairs(S.narrowZones) do
        local st = locks[z.name]
        local dir = st.dir
        if dir ~= nil and st.inside[dir] > 0 and st.frontS[dir] ~= nil then
            local s = st.frontS[dir]
            local base = st.progressS[dir]
            if base == nil then
                st.progressS[dir], st.lastProgressAt[dir] = s, t
            else
                -- Progresso no sentido do eixo: +1 anda para s maior, -1 para s menor.
                local moved = (dir > 0) and (s - base) or (base - s)
                if moved >= CONFIG.NarrowStallMove then
                    st.progressS[dir], st.lastProgressAt[dir] = s, t
                elseif moved <= -100 then
                    -- A frente saiu/outro carro assumiu: reajusta a base sem contar progresso.
                    st.progressS[dir], st.lastProgressAt[dir] = s, t
                end
            end
        elseif dir ~= nil then
            st.progressS[dir], st.lastProgressAt[dir] = nil, nil
        end
    end
    -- Sem sentido ativo: assume quem está dentro (adoção/recarga) ou quem espera há mais tempo.
    for _, z in ipairs(S.narrowZones) do
        local st = locks[z.name]
        if st.dir == nil then
            local insideItems = {}
            for _, rec in ipairs(recs) do
                if rec.z == z and rec.inside then insideItems[#insideItems + 1] = rec end
            end
            local pickRec = narrowPick(insideItems) or narrowPick(st.waiters)
            if pickRec then
                st.dir, st.since, st.emptySince = pickRec.sign, t, nil
                st.greenSince = t
                st.progressS, st.lastProgressAt = { [1] = nil, [-1] = nil }, {}
                dbg("trecho estreito " .. z.name .. ": sentido " .. (pickRec.sign > 0 and "+" or "-")
                    .. " tem a preferência")
            end
        end
    end
    -- Decide cada carro: dentro do corredor SEMPRE anda (nunca hold, inclusive do sentido
    -- oposto — o lock espera ele sair); quem está na boca entra só com espaço e saída livre.
    for _, rec in ipairs(recs) do
        local car, z = rec.car, rec.z
        local st = locks[z.name]
        car.narrowZone = z.name
        if rec.inside then
            car.narrowLimit = z.speed
        elseif rec.toward then
            local frontBlocked = st.frontStopSince[rec.sign] ~= nil
                and (t - st.frontStopSince[rec.sign]) >= CONFIG.NarrowFrontStopSec
            local room = (st.inside[rec.sign] + st.entering[rec.sign]) < z.maxInside
            if st.dir == rec.sign and room and not frontBlocked and not st.exitBlocked[rec.sign] then
                st.entering[rec.sign] = st.entering[rec.sign] + 1
                car.narrowLimit = z.speed
            else
                car.narrowHold = true
            end
        end
    end
end

-- Aplica o resultado depois da reação a obstáculos: a espera do trecho vence (limite 1) e a
-- velocidade local nunca sobe acima do limite da zona.
local function narrowApply(t)
    for _, car in ipairs(S.cars) do
        if car.phase == "driving" and alive(car.vehicle) and not car.reversing then
            local v = car.vehicle
            if car.narrowHold then
                if car.swerveUntil then
                    car.swerveUntil = nil
                    pcall(function() v:SetPathTargetOffset(laneOf(car.route)) end)
                end
                setLimit(car, v, 1)
            elseif car.narrowLimit and (car.obsLimit == nil or car.obsLimit > car.narrowLimit) then
                setLimit(car, v, car.narrowLimit)
            end
        end
    end
end

---------------------------------------------------------------------------
-- Classificação de obstáculo e car-following (puros, expostos em _test)
---------------------------------------------------------------------------
-- Classificação geométrica (auditoria P0-2: NUNCA classificar contramão por velocidade):
--  * veículo parado: o heading manda — parado na contramão continua contramão;
--  * em movimento: dot do forward dele com o nosso > 0.3 ou vLead > -50 = mesma direção;
--    dot < -0.3 ou vLead < -100 = contramão; o resto = estático/perpendicular;
--  * não-veículo: "static" se parado, "actor" se andando (pedestre/jogador).
local function classifyObstacle(veh, ospeed, dot, vLead)
    local speed = tonumber(ospeed) or 0
    local d = tonumber(dot) or 0
    local vl = tonumber(vLead) or 0
    if not veh then return speed < 50 and "static" or "actor" end
    if speed < 50 then
        if d < -0.3 then return "oncoming" end
        if d > 0.3 then return "sameDirection" end
        return "static"
    end
    if d < -0.3 or vl < -100 then return "oncoming" end
    if d > 0.3 or vl > -50 then return "sameDirection" end
    return "static"
end

-- Pura (testável): velocidade-alvo car-following para o gap entre para-choques.
--   desired = vLead + gap/ObstacleTimeHeadway, limitado ao cruise;
--   hardCap = sqrt(max(vLead,0)^2 + 2*ObstacleDecelReal*gap).
-- Para obstáculo parado (vLead=0) o hardCap é exatamente sqrt(2*DecelReal*gap) como pedido;
-- com o líder andando ele não capa abaixo do cruise — sem isso a fila que anda levaria freada
-- fantasma, que é justamente o P0-1 (a fórmula absoluta a 300 cm/s² dava 774 cm/s a 10 m).
-- Abaixo de 100 cm/s o comando vira 1 (parar de vez). spd fica na assinatura para o teste e
-- para o limite de variação do comando, aplicado fora desta função.
local function desiredSpeedForGap(spd, vLead, gap, cruise)
    -- gap é a folga entre para-choques. A folga desejada de repouso depende da velocidade:
    --   líder em movimento: ObstacleStopGap + spd*ObstacleFollowTime (distância proporcional,
    --     senão a fila estabiliza a 4 m mesmo a 40 km/h = tailgating);
    --   obstáculo parado/contramão: ObstacleStopGap puro.
    -- O hardCap usa sempre max(gap - ObstacleStopGap, 0), que é a distância física de parada.
    local stopGap = CONFIG.ObstacleStopGap or 400
    local rawGap = tonumber(gap) or 0
    local lead = tonumber(vLead) or 0
    local cr = tonumber(cruise) or 0
    local selfSpeed = tonumber(spd) or 0
    local desiredGap = stopGap
    if lead > 0 then
        desiredGap = stopGap + math.max(selfSpeed, 0) * (CONFIG.ObstacleFollowTime or 0.8)
    end
    local g = math.max(rawGap - desiredGap, 0)
    local netStop = math.max(rawGap - stopGap, 0)
    local desired = lead + g / (CONFIG.ObstacleTimeHeadway or 1.2)
    if desired > cr then desired = cr end
    -- HardCap físico relativo ao obstáculo: spd <= vLead + sqrt(2*a*netStop). Com vLead
    -- negativo (contramão) o limite cai; antes o obstáculo em contramão era tratado como
    -- parado e a frenagem chegava tarde num fechamento de ~80 km/h (revisão 2026-11-27).
    local hardCap = lead + math.sqrt(2 * (CONFIG.ObstacleDecelReal or 300) * netStop)
    if hardCap < 0 then hardCap = 0 end
    local limit = math.min(desired, hardCap)
    if limit < 100 then return 1 end
    return math.floor(limit)
end

-- Obstáculo mais próximo no corredor à frente. Devolve obs (tabela) e a velocidade do ego.
-- Campos: along/dist (centro a centro predito), addr, object, player, kind ("player"/"ped"/"veh"),
-- lateral COM SINAL (> 0 = à ESQUERDA do heading, pois right = (-fy, fx)), closing (velocidade
-- relativa ao longo do heading), vLead (componente da velocidade do obstáculo no nosso heading),
-- dot, class, sameDirection/oncoming/static, halfLen.
-- A posição usada é a predita: ox + ovx*ObstaclePredictSec (0.35 s; pedestre/jogador 0.5 s).
-- Mesma faixa = ObstacleHalfWidth; contramão só conta se lateral < OncomingHalfWidth E o
-- heading do outro for oposto (auditoria P0-2).
local function obstacleAhead(car, v, obstacles)
    local loc = v:K2_GetActorLocation()
    local vel = v:GetVelocity()
    local spd = math.sqrt(vel.X * vel.X + vel.Y * vel.Y)
    local fx, fy
    if spd > 100 then
        fx, fy = vel.X / spd, vel.Y / spd
    else
        local f = v:GetActorForwardVector()
        local n = math.sqrt(f.X * f.X + f.Y * f.Y)
        if n < 0.01 then return nil, spd end
        fx, fy = f.X / n, f.Y / n
    end
    local look = math.max(CONFIG.ObstacleMinLook, spd * CONFIG.ObstacleLookTime) + CONFIG.CarFrontOffset
    local selfV, selfD = addrOf(v), addrOf(car.driver)
    local fleeing = car.fleeUntil ~= nil and (S.obsClock or 0) < car.fleeUntil
    local best = nil
    for _, o in ipairs(obstacles) do
        if o.a ~= selfV and o.a ~= selfD and not (o.player and fleeing) then
            local predict = o.veh and (CONFIG.ObstaclePredictSec or 0.35) or (CONFIG.PedPredictSec or 0.5)
            local ox, oy = o.X + (o.vx or 0) * predict, o.Y + (o.vy or 0) * predict
            local dx, dy = ox - loc.X, oy - loc.Y
            local along = dx * fx + dy * fy
            if along > 0 and along < look and math.abs(o.Z - loc.Z) < CONFIG.ObstacleMaxDz then
                local lateral = dx * fy - dy * fx
                local vLead = o.veh and ((o.vx or 0) * fx + (o.vy or 0) * fy) or 0
                local dot = o.veh and ((o.fx or 0) * fx + (o.fy or 0) * fy) or 0
                local ospeed = math.sqrt((o.vx or 0) * (o.vx or 0) + (o.vy or 0) * (o.vy or 0))
                local cls = classifyObstacle(o.veh, ospeed, dot, vLead)
                local half = CONFIG.ObstacleHalfWidth
                if cls == "oncoming" then half = CONFIG.OncomingHalfWidth end
                local counts = math.abs(lateral) < half
                -- Contramão de verdade exige heading oposto; veículo parado na contramão
                -- continua contramão (não vira "mesma faixa").
                if cls == "oncoming" then counts = counts and dot < -0.3 end
                if counts and (best == nil or along < best.along) then
                    best = {
                        along = along, dist = along, addr = o.a, object = o.obj,
                        player = o.player == true,
                        kind = o.veh and "veh" or (o.player and "player" or "ped"),
                        lateral = lateral, closing = vLead - spd, vLead = vLead, dot = dot,
                        class = cls,
                        sameDirection = cls == "sameDirection",
                        oncoming = cls == "oncoming", static = cls == "static",
                        halfLen = o.veh and (CONFIG.ObstacleHalfLength or 250) or 80,
                    }
                end
            end
        end
    end
    return best, spd
end

---------------------------------------------------------------------------
-- Recuperação de batida ("ré")
---------------------------------------------------------------------------
-- Um carro que bate fica parado/empurrando porque a IA nativa não liga sozinha a recuperação nos
-- carros criados pelo mod. O jogo suporta a ré pela mesma IA de rota: FollowSplinePath tem o
-- parâmetro bReverseDriving (FH13VehicleAIState.bReverseDriving @0x0078, SDK H13Vehicles.hpp) e
-- o input handler do carro tem os ajustes de steering para ré (SteeringAssistReverse*,
-- MinSplineLookaheadDistanceReversing). A recuperação usa esse caminho, não throttle manual.
-- Tudo roda no loop de 250 ms: velocidade real (GetVelocity) e deslocamento entre amostras,
-- sem trace e sem varrer objetos (a lista de obstáculos já é a do passo).

-- Folga (cm) entre o para-choque traseiro e o primeiro vizinho no corredor de trás; devolve
-- também o objeto e a velocidade de aproximação (cm/s, > 0 = vindo na direção do carro).
local function rearClearance(car, v, obstacles)
    local loc = v:K2_GetActorLocation()
    local f = v:GetActorForwardVector()
    local n = math.sqrt(f.X * f.X + f.Y * f.Y)
    if n < 0.01 then return 0, nil, 0 end
    local fx, fy = f.X / n, f.Y / n
    local selfV, selfD = addrOf(v), addrOf(car.driver)
    local best, bestObj, bestClosing = math.huge, nil, 0
    for _, o in ipairs(obstacles) do
        if o.a ~= selfV and o.a ~= selfD then
            local dx, dy = o.X - loc.X, o.Y - loc.Y
            local along = dx * fx + dy * fy
            if along < 0 and math.abs(o.Z - loc.Z) < CONFIG.ObstacleMaxDz then
                local lateral = math.abs(dx * fy - dy * fx)
                -- Veículo atrás pode estar com o centro deslocado da faixa; a folga extra cobre.
                local half = o.veh and (CONFIG.ObstacleHalfWidth + 100) or CONFIG.ObstacleHalfWidth
                if lateral < half then
                    -- Folga entre o para-choque TRASEIRO e o centro do obstáculo de trás
                    -- (auditoria P0-4: a folga tinha virado um valor solto; usa CarRearOffset).
                    local clear = -along - CONFIG.CarRearOffset
                    local closing = o.veh and (o.vx * fx + o.vy * fy) or 0
                    if clear < best then best, bestObj, bestClosing = clear, o, closing end
                end
            end
        end
    end
    return best, bestObj, bestClosing
end

local function clearanceText(clear)
    if clear == nil or clear == math.huge then return "livre" end
    return string.format("%.1f m", math.max(clear, 0) / 100)
end

-- Pura (testável): o carro deve tentar a ré? velocidade baixa por StuckSec E (sem obstáculo à
-- frente = parede/estático OU gap entre para-choques <= StuckContactGap). dist = along predito
-- devolvido por obstacleAhead. obs.veh/obs.kind dizem se desconta o para-choque traseiro do
-- outro (auditoria P0-4: o critério era o CENTRO a 560 cm, maior que a distância de parada).
local function reverseTrigger(obs, spd, stuckFor)
    if type(spd) ~= "number" or spd >= CONFIG.StuckSpeed then return false end
    if type(stuckFor) ~= "number" or stuckFor < CONFIG.StuckSec then return false end
    if obs == nil then return true end
    if type(obs) ~= "table" or type(obs.dist) ~= "number" then return true end
    local gap = obs.dist - CONFIG.CarFrontOffset
        - ((obs.veh or obs.kind == "veh") and CONFIG.CarRearOffset or 0)
    return gap <= CONFIG.StuckContactGap
end

-- Engata a ré. Modo principal (StuckDirectReverse=true): solta a spline, SetGear(-1) e potência
-- direta; o lado do esterço é o OPOSTO ao obstáculo (obstacleAhead.lateral > 0 = obstáculo à
-- esquerda -> side +1 = direita). Sem obstáculo, alterna por tentativa. Modo nativo (fallback):
-- bReverseDriving=true + bUseReverseUnblocking=true (struct escribable, medido ao vivo), com a
-- faixa deslocada para o lado. Em nenhum modo a ré começa sem StuckReverseClear atrás.
local function beginReverse(car, v, t, clearance, stuckFor, obs)
    local r = car.route
    if not (r and routeValid(r)) then return false end
    car.reverseTries = (car.reverseTries or 0) + 1
    car.reversing, car.reversePhase = true, "backing"
    car.reverseStartedAt, car.reverseUntil = t, t + CONFIG.StuckReverseSec
    car.reverseEndLogged = nil
    tripwire("beginReverse loc", v)
    car.reverseStartLoc = v:K2_GetActorLocation()
    car.lastReverseAt, car.stuckSince, car.stuckAtLoc, car.stuckGaveUp = t, nil, nil, nil
    car.reverseKickAt, car.reverseKickDone, car.reverseSteerLogged = nil, nil, nil
    -- Lado oposto ao obstáculo (lateral > 0 = à esquerda; desvia para a direita).
    local side
    if obs and type(obs.lateral) == "number" and obs.lateral ~= 0 then
        side = obs.lateral > 0 and 1 or -1
    else
        side = ((car.reverseTries or 1) % 2 == 1) and 1 or -1
    end
    car.reverseSide, car.reverseAvoidSide = side, side
    car.reverseObsAddr = obs and obs.addr or nil
    if car.hornOn then pcall(function() v:DeactivateHorn() end); car.hornOn = nil end
    car.obsLimit, car.blockedSince, car.swerveUntil = nil, nil, nil
    car.recoverUntil, car.recoverSide, car.recoverObsAddr = nil, nil, nil
    if CONFIG.StuckDirectReverse then
        -- Ré direta: solta a IA de rota e prepara a marcha. A potência só entra depois de
        -- DirectEngageSec (updateReverse), dando tempo ao SetGear(-1).
        pcall(function()
            v:StopFollowingSplinePath()
            v:SetBrake(0); v:SetHandbrake(0); v:SetSteering(0); v:SetPower(0)
            v:SetGear(-1)
        end)
        car.reverseEngageUntil = t + CONFIG.DirectEngageSec
        -- A janela da ré direta precisa cobrir engate + confirmação + kick (senão o fim por
        -- tempo mataria a confirmação de DirectConfirmSec).
        car.reverseUntil = t + math.max(CONFIG.StuckReverseSec,
            CONFIG.DirectEngageSec + CONFIG.DirectConfirmSec + CONFIG.DirectKickSec + 0.1)
    else
        -- Fallback nativo: liga o desbloqueio por ré da própria IA (campo do FH13VehicleAIState;
        -- medido ao vivo como legível/escrevível). Se a escrita não pegar, o log avisa e segue.
        local okAI, wrote = pcall(function()
            local st = v.AIState
            if type(st) == "table" then
                st.bUseReverseUnblocking = true
                v.AIState = st
                return st.bUseReverseUnblocking == true
            end
            v.AIState.bUseReverseUnblocking = true
            return v.AIState.bUseReverseUnblocking == true
        end)
        if not (okAI and wrote) then
            dbg("ré nativa: bUseReverseUnblocking não aceitou escrita; seguindo com bReverseDriving")
        end
        pcall(function()
            v:SetBrake(0); v:SetHandbrake(0); v:SetPower(0)
            v:FollowSplinePath(r.spline, CONFIG.MovementEndType, true, false, true, r.opposite == true)
        end)
        setLimit(car, v, CONFIG.StuckReverseSpeed)
        pcall(function() v:SetPathTargetOffset(laneOf(r) + side * CONFIG.StuckReverseSideOffset) end)
    end
    log(string.format("ré: %s preso há %.1f s, engatando %s (tentativa %d/%d, traseira %s, lado %s)",
        tostring(car.vehicleName or "carro"), stuckFor,
        CONFIG.StuckDirectReverse and "direta" or "nativa", car.reverseTries, CONFIG.StuckMaxTries,
        clearanceText(clearance), side > 0 and "direito" or "esquerdo"))
    return true
end

-- Fim da ré: mede o recuo, para a IA/energia e freia por StuckSettleSec. A retomada da rota é
-- feita no fim do settle (updateReverse), quando os freios são soltos ANTES de startDriving
-- (auditoria P1-1: o SetBrake(1) ficava preso e a rota era reemitida no meio da manobra).
local function endReverse(car, v, t, why)
    if not car.reversing then return end
    -- Já está no settle (suspensão/desligamento repetindo o cancelamento a cada 250 ms):
    -- não reescreve o prazo, senão o settle nunca termina.
    if car.reversePhase == "settle" then return end
    -- Sem leitura de struct em ator fora do conjunto vivo: usa a última posição conhecida e
    -- encerra a ré sem tocar no veículo (o ciclo do carro resolve a perda).
    local live = isLive(v, "veh", car.vehicleName)
    local loc = car.lastLoc
    if live then
        tripwire("endReverse loc", v)
        local okL, l = pcall(function() return v:K2_GetActorLocation() end)
        if okL and l then loc = l end
    end
    car.reverseMoved = (car.reverseStartLoc and loc) and dist2(car.reverseStartLoc, loc) or 0
    car.reverseEndLoc = loc and { X = loc.X, Y = loc.Y, Z = loc.Z } or nil
    car.reversePhase, car.reverseSettleUntil = "settle", t + CONFIG.StuckSettleSec
    if live then
        pcall(function()
            v:StopFollowingSplinePath()
            v:SetPower(0)
            v:SetGear(1)
            v:SetBrake(1)
            v:SetHandbrake(0)
            v:SetSteering(0)
        end)
    else
        car.reversing, car.reversePhase, car.obsLimit = nil, nil, nil
    end
    -- Rota inválida: não há o que retomar; solta o carro para o tick decidir (como antes).
    if not (car.route and routeValid(car.route)) then
        car.reversing, car.reversePhase, car.obsLimit = nil, nil, nil
        car.reverseFailedRoute = true
        -- Freio de mão NÃO: o reroute do tick seguinte chama startDriving, que só solta os
        -- freios agora; deixar o de mão armado trava o carro na vista (revisão 2026-11-27).
        if live then
            pcall(function() v:SetPower(0); v:SetBrake(1); v:SetHandbrake(0) end)
        end
    end
    -- Fim da ré sempre no log (uma vez por ré), inclusive "fim" e "rota inválida".
    if not car.reverseEndLogged then
        car.reverseEndLogged = true
        log("ré: " .. tostring(car.vehicleName or "carro") .. ": " .. tostring(why)
            .. (live and "" or " (veículo sumiu)"))
    end
end

-- Máquina de estados da recuperação. Devolve true quando ela está no comando do carro (a reação
-- normal a obstáculos não age neste passo). obs/spd vêm de obstacleAhead.
local function updateReverse(car, v, obstacles, t, obs, spd)
    -- O veículo precisa continuar no conjunto vivo do tick (endereço + nome). Se não estiver,
    -- NENHUMA chamada é feita nele: usa a última posição conhecida e abandona a ré. Devolve true
    -- para a reação normal também não tocar no ator; o ciclo do carro (verifyCar/*Lost) resolve
    -- a perda no próximo tick.
    if not isLive(v, "veh", car.vehicleName) then
        if car.reversing then
            car.reversing, car.reversePhase, car.obsLimit, car.stuckSince = nil, nil, nil, nil
            car.lastReverseResult = "veículo sumiu"
            log("ré: " .. tostring(car.vehicleName or "carro") .. ": veículo sumiu; ré abandonada")
        end
        return true
    end
    tripwire("updateReverse loc", v)
    local loc = v:K2_GetActorLocation()
    local stepMove = car.obsPrevLoc and dist2(car.obsPrevLoc, loc) or 0
    car.obsPrevLoc = { X = loc.X, Y = loc.Y, Z = loc.Z }
    if not car.obsDrivingSince then car.obsDrivingSince = t end
    if not car.stuckSince then car.stuckAtLoc = nil end

    if car.reversing then
        -- Jogador entrou / roubo assumiu / virou carro da garagem: cancela em QUALQUER fase,
        -- inclusive no settle (para não deixar freio/potência/marcha de ré para quem assume).
        if isGarageVehicle(v) or isPlayerVehicle(v) or claimedByTheft(car) then
            pcall(function()
                v:StopFollowingSplinePath()
                v:SetPower(0); v:SetBrake(0); v:SetHandbrake(0); v:SetGear(1)
            end)
            car.reversing, car.reversePhase, car.obsLimit, car.stuckSince = nil, nil, nil, nil
            car.reverseKickDone, car.reverseAvoidSide = nil, nil
            return true
        end
        -- O settle precisa terminar mesmo com a recuperação desligada/suspensa (senão o carro
        -- ficaria freado para sempre); por isso ele vem antes dos cancelamentos.
        if car.reversePhase == "settle" then
            if t >= (car.reverseSettleUntil or 0) then
                local label, moved = tostring(car.vehicleName or "carro"), car.reverseMoved or 0
                car.reversing, car.reversePhase = nil, nil
                car.obsLimit = nil
                car.stillSince, car.blockedSince, car.swerveTries = t, nil, nil
                -- Solta os freios ANTES de reemitir a rota (auditoria P1-1: o SetBrake(1) ficava
                -- preso e o tick de 1 s cancelava/reemitia a direção no meio da manobra).
                pcall(function()
                    v:SetPower(0); v:SetBrake(0); v:SetHandbrake(0); v:SetGear(1); v:SetSteering(0)
                end)
                if startDriving(car) then
                    if CONFIG.StuckEnabled then
                    -- Recuperação (P0-6): offset lateral para o lado oposto ao obstáculo e limite
                    -- reduzido por StuckRecoverOffsetSec. Só é "ok" se o obstáculo sair do
                    -- corredor ao fim do offset; se continuar, conta como tentativa fracassada.
                    local side = car.reverseAvoidSide or car.reverseSide or 1
                    local base = laneOf(car.route)
                    car.recoverUntil = t + CONFIG.StuckRecoverOffsetSec
                    car.recoverSide, car.recoverBaseLane = side, base
                    car.recoverObsAddr = car.reverseObsAddr
                    pcall(function() v:SetPathTargetOffset(base + side * CONFIG.SwerveOffset) end)
                    setLimit(car, v, math.min(routeSpeed(car.route), CONFIG.StuckReverseSpeed))
                    if moved >= CONFIG.StuckReverseMinMove then
                        car.lastReverseResult = "ok"
                        log(string.format("ré: %s recuou %.1f m; retomando com offset por %.0f s",
                            label, moved / 100, CONFIG.StuckRecoverOffsetSec))
                    else
                        car.lastReverseResult = "sem sair"
                        log(string.format("ré: %s sem sair (recuou %.1f m)", label, moved / 100))
                        if (car.reverseTries or 0) >= CONFIG.StuckMaxTries and not car.stuckGaveUp then
                            car.stuckGaveUp = true
                            log("ré: " .. label .. " desistiu após " .. CONFIG.StuckMaxTries
                                .. " tentativas; a remoção/release segue a política de engarrafamento")
                        end
                    end
                    else
                        -- Recuperação desligada no F12: retoma a rota sem offset de recuperação.
                        car.lastReverseResult = "cancelada (recuperação desligada)"
                    end
                else
                    pcall(function() v:StopFollowingSplinePath(); v:SetPower(0) end)
                    car.obsLimit = nil
                    car.reverseFailedRoute = true
                    car.lastReverseResult = "rota inválida"
                    log("ré: " .. label .. ": rota inválida ao retomar")
                end
            end
            return true
        end
        if not CONFIG.StuckEnabled then
            endReverse(car, v, t, "cancelada (recuperação desligada)")
            return true
        end
        if S.suspended then -- cinemática/input bloqueado: não recua no meio da cena
            endReverse(car, v, t, "cancelada (suspenso)")
            return true
        end
        -- backing
        if not routeValid(car.route) then
            endReverse(car, v, t, "cancelada (rota inválida)")
            return true
        end
        local clearance, _, closing = rearClearance(car, v, obstacles)
        local incoming = closing > CONFIG.StuckReverseClosingSpeed and clearance < CONFIG.StuckReverseClear
        if clearance < CONFIG.StuckReverseAbort or incoming then
            endReverse(car, v, t, string.format("abortada (traseira %s%s)",
                clearanceText(clearance), incoming and ", vizinho aproximando" or ""))
            return true
        end
        if t >= (car.reverseUntil or 0) then
            endReverse(car, v, t, "fim")
            return true
        end
        if CONFIG.StuckDirectReverse then
            -- Ré direta: espera DirectEngageSec (SetGear -1 assenta), depois potência e esterço
            -- para o lado oposto ao obstáculo. Steering é recalculado a cada passo.
            local elapsed = t - (car.reverseStartedAt or t)
            local steerSide = car.reverseAvoidSide or car.reverseSide or 1
            local steer = steerSide * CONFIG.DirectSteerAmount * CONFIG.DirectSteerSign
            if t < (car.reverseEngageUntil or 0) then
                pcall(function() v:SetPower(0); v:SetBrake(0); v:SetSteering(0) end)
            else
                if not car.reverseSteerLogged then
                    car.reverseSteerLogged = true
                    dbg(string.format("ré direta: esterço %.2f (lado %s, sinal %.0f)",
                        steer, steerSide > 0 and "direito" or "esquerdo", CONFIG.DirectSteerSign))
                end
                pcall(function()
                    v:SetPower(CONFIG.StuckDirectPower)
                    v:SetBrake(0)
                    v:SetSteering(steer)
                end)
            end
            -- Confirmação (medido ao vivo: GetGear/GetForwardVelocity funcionam): deslocamento
            -- OU velocidade negativa; senão tenta potência negativa/SetForwardVelocity e, se
            -- ainda não sair, aborta com log.
            local moved = car.reverseStartLoc and dist2(car.reverseStartLoc, loc) or 0
            local gear, fwd
            pcall(function() gear = v:GetGear() end)
            pcall(function() fwd = v:GetForwardVelocity() end)
            local engaged = moved >= CONFIG.DirectConfirmMove or (type(fwd) == "number" and fwd < -10)
            if elapsed >= CONFIG.DirectConfirmSec and not engaged then
                if not car.reverseKickDone then
                    car.reverseKickDone, car.reverseKickAt = true, t
                    pcall(function() v:SetPower(-0.4) end)
                    pcall(function() v:SetForwardVelocity(-200) end)
                    dbg(string.format("ré direta: sem engatar em %.1f s (gear=%s, fwd=%s); tentando kick",
                        CONFIG.DirectConfirmSec, tostring(gear), tostring(fwd)))
                elseif t - (car.reverseKickAt or 0) >= CONFIG.DirectKickSec then
                    pcall(function() v:SetPower(0); v:SetBrake(1) end)
                    log("ré direta não engatou: " .. tostring(car.vehicleName or "carro"))
                    endReverse(car, v, t, "ré direta não engatou")
                    return true
                end
            end
        else
            setLimit(car, v, CONFIG.StuckReverseSpeed)
        end
        return true
    end

    -- Cancelamentos ANTES da recuperação pós-ré (revisão 2026-11-27): jogador entrou, roubo
    -- assumiu, garagem, suspenso ou recuperação desligada não podem receber offset/limite da
    -- IA durante a janela de recoverUntil (até 1 s, o tick de 1 s só libera depois).
    if isGarageVehicle(v) or isPlayerVehicle(v) or claimedByTheft(car) then
        car.recoverUntil, car.recoverSide, car.recoverObsAddr, car.recoverBaseLane = nil, nil, nil, nil
        car.stuckSince = nil
        return false
    end
    if S.suspended or not CONFIG.StuckEnabled then
        car.recoverUntil, car.recoverSide, car.recoverObsAddr, car.recoverBaseLane = nil, nil, nil, nil
        car.stuckSince = nil
        return false
    end
    if car.fleeUntil and t < car.fleeUntil then
        car.recoverUntil, car.recoverSide, car.recoverObsAddr, car.recoverBaseLane = nil, nil, nil, nil
        car.stuckSince = nil
        return false
    end
    -- Fora da ré: zera tentativas quando o carro andou de verdade depois da última recuperação.
    if car.reverseEndLoc and spd > 200 and dist2(loc, car.reverseEndLoc) >= CONFIG.StuckResetMove then
        car.reverseTries, car.reverseEndLoc, car.reverseMoved = nil, nil, nil
        car.lastReverseResult, car.stuckGaveUp = nil, nil
        dbg("ré: " .. tostring(car.vehicleName or "carro") .. " andou de novo; tentativas reiniciadas")
    end
    -- Recuperação pós-ré (P0-6): mantém o offset lateral e o limite reduzido até o obstáculo
    -- sair do corredor ou o prazo vencer. Se sair antes, encerra já; se continuar no fim do
    -- prazo, o resultado é falha (dá nova tentativa depois do cooldown).
    if car.recoverUntil then
        local base = car.recoverBaseLane or laneOf(car.route)
        local still = obs ~= nil and car.recoverObsAddr ~= nil and obs.addr == car.recoverObsAddr
        if t < car.recoverUntil and still then
            pcall(function()
                v:SetPathTargetOffset(base + (car.recoverSide or 1) * CONFIG.SwerveOffset)
            end)
            setLimit(car, v, math.min(cruiseOf(car), CONFIG.StuckReverseSpeed))
            return true -- a recuperação está no comando do carro neste passo
        end
        pcall(function() v:SetPathTargetOffset(base) end)
        car.recoverUntil, car.recoverSide, car.recoverObsAddr = nil, nil, nil
        car.lastReverseResult = still and "falhou (obstáculo no corredor)" or "ok"
        log(string.format("ré: %s recuperação %s", tostring(car.vehicleName or "carro"),
            still and "terminou com o obstáculo ainda no corredor" or "ok (corredor livre)"))
    end
    if not CONFIG.StuckEnabled then car.stuckSince = nil; return false end
    if S.suspended then car.stuckSince = nil; return false end
    if isGarageVehicle(v) or isPlayerVehicle(v) or claimedByTheft(car) then
        car.stuckSince = nil; return false
    end
    if car.fleeUntil and t < car.fleeUntil then car.stuckSince = nil; return false end
    -- Paradas intencionais: espera do trecho estreito e o próprio trecho (por padrão).
    if car.narrowHold then car.stuckSince = nil; return false end
    if not CONFIG.StuckReverseInNarrow and narrowZoneAt(loc, 0) then car.stuckSince = nil; return false end
    if not (car.route and routeValid(car.route)) then car.stuckSince = nil; return false end
    if t - car.obsDrivingSince < CONFIG.StuckMinDriveSec then car.stuckSince = nil; return false end
    -- Parado de verdade: velocidade real baixa E posição praticamente parada entre as amostras.
    if not (spd < CONFIG.StuckSpeed and stepMove < CONFIG.StuckMoveEps) then
        car.stuckSince = nil
        return false
    end
    if not car.stuckSince then
        car.stuckSince = t
        car.stuckAtLoc = { X = loc.X, Y = loc.Y, Z = loc.Z }
    end
    -- Deslocamento total da janela: um creep de fila (andando devagar) não é batida.
    if car.stuckAtLoc and dist2(loc, car.stuckAtLoc) >= CONFIG.StuckMoveTotal then
        car.stuckSince, car.stuckAtLoc = t, { X = loc.X, Y = loc.Y, Z = loc.Z }
        return false
    end
    local stuckFor = t - car.stuckSince
    if stuckFor < CONFIG.StuckSec then return false end
    if car.lastReverseAt and t - car.lastReverseAt < CONFIG.StuckCooldownSec then return false end
    if (car.reverseTries or 0) >= CONFIG.StuckMaxTries then
        if not car.stuckGaveUp then
            car.stuckGaveUp = true
            log("ré: " .. tostring(car.vehicleName or "carro") .. " desistiu após "
                .. CONFIG.StuckMaxTries .. " tentativas; a remoção/release segue a política de engarrafamento")
        end
        return false
    end
    -- Disparo por contato REAL entre para-choques ou por obstáculo nil (parede/estático).
    -- obs.dist é o along predito; o gap desconta os offsets dos dois carros (P0-4). Fila com
    -- folga não é batida: o stuckSince reinicia e o carro segue a fila.
    if not reverseTrigger(obs, spd, stuckFor) then
        car.stuckSince = nil
        return false
    end
    local clearance, behind, closing = rearClearance(car, v, obstacles)
    if clearance < CONFIG.StuckReverseClear then
        car.reverseBlockedBy = behind and (behind.player and "jogador"
            or (behind.veh and "veículo" or "ator")) or nil
        return false
    end
    if closing > CONFIG.StuckReverseClosingSpeed then return false end
    return beginReverse(car, v, t, clearance, stuckFor, obs)
end

-- Offset lateral assinado de um ponto em relação ao eixo da rota (positivo = direita do
-- sentido da spline). Sem trace: projeta no spline e usa o forward dele no ponto.
local function routeOffset(r, x, y, z)
    if not (r and valid(r.spline)) then return nil end
    local ok, off = pcall(function()
        -- Z junto do ponto (não 0): a spline tem relevo e o key mais próximo em 3D muda com Z.
        local key = r.spline:FindInputKeyClosestToWorldLocation({ X = x, Y = y, Z = z or 0 })
        local d = r.spline:GetDistanceAlongSplineAtSplineInputKey(key)
        local q = r.spline:GetLocationAtDistanceAlongSpline(d, 1)
        local rot = r.spline:GetRotationAtDistanceAlongSpline(d, 1)
        local yaw = math.rad(rot.Yaw)
        local fx, fy = math.cos(yaw), math.sin(yaw)
        -- right = (-fy, fx): offset = (p - q) . right.
        return (x - q.X) * (-fy) + (y - q.Y) * fx
    end)
    if ok and type(off) == "number" then return off end
    return nil
end

-- Espaço para desviar para um lado (auditoria P1-3). Sonda 700 cm à frente, deslocada para o
-- lado; rejeita se o ponto sair da largura conhecida da rota ou se houver qualquer ator vivo a
-- menos de SwerveClearance. Devolve a folga (cm) do ator mais próximo, ou nil.
-- Regra oneWay (P0-2): sem largura conhecida NUNCA desvia à esquerda do eixo (a spline é a
-- linha de marcha); com largura, os dois lados são permitidos até a folga registrada.
-- allowLeft: em mão única sem largura conhecida, a esquerda só vale para contornar algo PARADO
-- (carro parado/abandonado, pedestre, jogador) — é o que um motorista faz; o tráfego do mod
-- nessa rua corre todo no mesmo sentido, então a esquerda não é contramão de outro carro do mod.
local function sideClear(car, v, obstacles, side, allowLeft)
    local loc = v:K2_GetActorLocation()
    local fx, fy = headingOf(v)
    if not fx then return nil end
    local r = car.route
    local offset = laneOf(r) + side * CONFIG.SwerveOffset
    if r then
        if r.clearanceKnown and type(r.width) == "number" then
            local need = math.abs(offset) + 150
            if offset >= 0 then
                if (r.minRight or 0) < need then return nil end
            else
                if (r.minLeft or 0) < need then return nil end
            end
        elseif not r.twoWay then
            if offset < 0 and not allowLeft then return nil end
        else
            if math.abs(offset) > (CONFIG.TwoWayMinWidth / 2 - 150) then return nil end
        end
    end
    local px = loc.X + fx * CONFIG.SwerveProbeAhead + (-fy) * offset
    local py = loc.Y + fy * CONFIG.SwerveProbeAhead + (fx) * offset
    -- Ponto além da largura conhecida em relação ao eixo: rejeita (aproximação sem trace).
    local lat = routeOffset(r, px, py, loc.Z)
    if lat ~= nil and r and r.clearanceKnown and type(r.width) == "number"
        and math.abs(lat) > r.width / 2 then
        return nil
    end
    local selfV, selfD = addrOf(v), addrOf(car.driver)
    local best = math.huge
    for _, o in ipairs(obstacles) do
        if o.a ~= selfV and o.a ~= selfD then
            local dx, dy = o.X - px, o.Y - py
            local d = math.sqrt(dx * dx + dy * dy)
            if d < best then best = d end
        end
    end
    if best < CONFIG.SwerveClearance then return nil end
    return best
end

-- Lado com mais folga; empate prioriza o lado oposto ao obstáculo e alterna por tentativa.
local function chooseSwerveSide(car, v, obstacles, obs)
    -- Contorna pela esquerda só obstáculo parado que não vem na contramão; ou, sem obstáculo
    -- no corredor, quando o carro está na fase "seguir a vida" (moveOn) depois de travar.
    local stopped = obs ~= nil and not obs.oncoming and (obs.kind ~= "veh" or (obs.vLead or 0) < 50)
    local allowLeft = stopped or (car.goAroundUntil ~= nil and (S.obsClock or 0) < car.goAroundUntil)
    local right = sideClear(car, v, obstacles, 1)
    local left = sideClear(car, v, obstacles, -1, allowLeft)
    if not right and not left then return nil end
    if right and left and math.abs(right - left) < 50 then
        local pref
        if obs and type(obs.lateral) == "number" and obs.lateral ~= 0 then
            pref = obs.lateral > 0 and 1 or -1
        else
            pref = ((car.swerveTries or 0) % 2 == 0) and 1 or -1
        end
        return pref
    end
    if right and (not left or right > left) then return 1 end
    return -1
end

-- Pedestre civil parado na pista depois da buzina: anda PedStepAsideDist para o lado (o da
-- calçada à direita do carro, ou o lado para onde ele já está deslocado). Visto ao vivo em
-- 28/11: um civil parado no eixo da rua segurou um carro por minutos; o desvio lateral não
-- passava porque a IA nativa freia para o pedestre mesmo com offset. Só civis (nome da classe
-- com "Civilian"), nunca o jogador, motorista sentado ou morto (obstacleList já filtra).
local function stepAside(car, v, obs)
    local ped = obs.object
    if not alive(ped) or obs.player then return false end
    local cname = nameOf(ped) or ""
    if not cname:find("Civilian", 1, true) then return false end
    local fx, fy = headingOf(v)
    if not fx then return false end
    -- NPC congelado pelo LOD de IA nativo (tag H13.Perf.Frozen, longe do jogador) não executa
    -- MoveToLocation (ao vivo: MoveStatus 3 e parado). Nesse caso, e só longe do jogador, um
    -- teleporte curto para o lado (K2_TeleportTo devolve bool, sem struct de saída).
    local frozen = hasTag(ped, CONFIG.PerfFrozenTag)
    local how = "andando"
    local ok = pcall(function()
        local pl = ped:K2_GetActorLocation()
        -- lateral > 0 = à esquerda do carro (n = (fy, -fx)); no eixo, vai para a direita.
        local sgn = ((obs.lateral or 0) > 60) and 1 or -1
        local d = CONFIG.PedStepAsideDist
        local dest = { X = pl.X + fy * sgn * d, Y = pl.Y - fx * sgn * d, Z = pl.Z }
        if frozen then
            local player = UEHelpers.GetPlayer()
            if not alive(player) or dist2(player:K2_GetActorLocation(), pl) < CONFIG.PedNudgeMinPlayerDist then
                error("congelado perto do jogador")
            end
            how = "teleporte curto (IA congelada)"
            ped:K2_TeleportTo(dest, ped:K2_GetActorRotation())
        else
            local ctrl = ped.Controller
            if not valid(ctrl) then error("sem controlador") end
            ctrl:MoveToLocation(dest, 60.0, false, true, true, false, nil, false)
        end
    end)
    if ok then
        log("pedestre na pista: " .. cname .. " saindo da frente de " .. tostring(car.vehicleName) .. " (" .. how .. ")")
    end
    return ok
end

-- Uma decisão por carro: car-following, parar, buzinar, desviar com espaço, retomar.
local function reactToObstacle(car, obstacles, t)
    local v = car.vehicle
    if not alive(v) then return end
    if isGarageVehicle(v) then return end -- carro da garagem: o tráfego não mexe (o tick solta)
    if car.fleeUntil and t >= car.fleeUntil then
        car.fleeUntil = nil
        pcall(function() v:SetAIStyle(CONFIG.AIStyle) end)
        pcall(function() v:SetAISpeedLimit(cruiseOf(car)) end)
        -- Volta a rota normal (com o desvio nativo).
        if car.fleeNoAvoid then car.fleeNoAvoid = nil; pcall(startDriving, car) end
        car.obsLimit = nil
        dbg("fuga terminou")
    end
    -- obstacleAhead agora devolve a TABELA do obstáculo (obs) + velocidade do ego.
    local obs, spd = obstacleAhead(car, v, obstacles)
    car.blockedByPlayer = (obs ~= nil and obs.player) or nil
    if car.hornOn and t >= (car.hornOffAt or 0) then car.hornOn = nil; pcall(function() v:DeactivateHorn() end) end
    -- Desvio vencido: volta à faixa da ROTA antes de qualquer nova decisão.
    if car.swerveUntil and t >= car.swerveUntil then
        car.swerveUntil = nil
        pcall(function() v:SetPathTargetOffset(laneOf(car.route)) end)
    end
    -- Recuperação de batida ("ré"): se assumir o carro, a reação normal não age neste passo.
    if updateReverse(car, v, obstacles, t, obs, spd) then return end
    -- Parado há quanto tempo (por qualquer motivo, inclusive a desvio nativo da IA).
    if spd < 50 then car.stillSince = car.stillSince or t else car.stillSince = nil end
    if obs == nil then
        if car.swerveUntil and t < car.swerveUntil then return end -- termina o desvio
        if car.obsLimit ~= nil or car.swerveUntil ~= nil then clearObstacle(car, v) end
        -- Espera deliberada do trecho estreito: nada de desvio nativo nem buzina; o carro fica
        -- parado na boca até o sentido ativo liberar.
        if car.narrowHold then return end
        -- Nada no corredor e mesmo assim parado: a IA nativa travou (verificado ao vivo: carros em
        -- sentidos opostos numa rua estreita se esperavam). Desvio com espaço comprovado.
        if car.stillSince and t - car.stillSince >= CONFIG.SwerveAfterSec
            and (car.swerveTries or 0) < CONFIG.SwerveMaxTries then
            local side = chooseSwerveSide(car, v, obstacles, nil)
            if side then
                car.swerveTries = (car.swerveTries or 0) + 1
                pcall(function()
                    v:SetPathTargetOffset(laneOf(car.route) + side * CONFIG.SwerveOffset)
                end)
                car.swerveUntil = t + CONFIG.SwerveDurationSec
                car.stillSince = t
                dbg("travado sem obstáculo: desviando (tentativa " .. car.swerveTries .. ")")
            end
        end
        return
    end
    -- Gap entre para-choques (o ObstacleStopGap é descontado dentro de desiredSpeedForGap).
    local gap = obs.along - CONFIG.CarFrontOffset
        - ((obs.kind == "veh") and CONFIG.CarRearOffset or 0)
    local cruise = cruiseOf(car)
    if car.swerveUntil and t < car.swerveUntil then
        -- Desviando: devagar, e para de vez só se o para-choque estiver a menos de 1,5 m (ao vivo:
        -- com a folga de parada inteira na conta, o carro parado na folga nunca saía do lugar).
        setLimit(car, v, (obs.along - CONFIG.CarFrontOffset) < 150 and 1 or CONFIG.SwerveSpeed)
        return
    end
    -- Estático e pedestre vLead 0; contramão mantém o vLead negativo para o hardCap físico
    -- (a revisão 2026-11-27 mostrou que zerar o vLead freiava tarde num head-on).
    local vLead = obs.vLead
    if obs.static or obs.kind ~= "veh" then vLead = 0 end
    local limit = desiredSpeedForGap(spd, vLead, gap, cruise)
    -- Variação máxima do comando por passo (não é a desaceleração física: essa é DecelReal).
    local floorByDecel = spd - CONFIG.ObstacleMaxDecel * (CONFIG.ObstacleIntervalMs / 1000)
    if limit < floorByDecel then limit = math.floor(floorByDecel) end
    if limit < 1 then limit = 1 end
    setLimit(car, v, limit)
    -- Fila que anda (P1-2): o líder sameDirection em movimento não bloqueia o seguidor.
    if obs.sameDirection and obs.vLead > 50 then
        car.blockedSince, car.stopSince, car.freeSince = nil, nil, nil
        return
    end
    if limit > 1 or spd > 80 then
        -- Livre de verdade por SwerveResetSec: pode esquecer as tentativas de desvio.
        car.freeSince = car.freeSince or t
        if t - car.freeSince >= CONFIG.SwerveResetSec then car.swerveTries = nil end
        car.blockedSince, car.stopSince = nil, nil
        return
    end
    car.freeSince = nil
    car.stopSince = car.stopSince or t
    local stopFor = t - car.stopSince
    -- Buzina (auditoria P1-2): pedestre/jogador 1.2 s; veículo parado 2.0 s; nada em narrowHold.
    local hornDelay = (obs.kind == "veh") and CONFIG.HornVehicleAfterSec or CONFIG.HornPedAfterSec
    if stopFor >= hornDelay and not car.narrowHold
        and (car.hornAt == nil or t - car.hornAt >= CONFIG.HornRepeatSec) then
        car.hornAt, car.hornOn, car.hornOffAt = t, true, t + CONFIG.HornDurationSec
        pcall(function() v:ActivateHorn() end)
    end
    -- Buzinou e o pedestre continua na frente: pede para ele sair (a cada PedStepAsideRepeatSec).
    if obs.kind == "ped" and stopFor >= CONFIG.PedStepAsideAfterSec
        and (car.stepAsideAt == nil or t - car.stepAsideAt >= CONFIG.PedStepAsideRepeatSec) then
        car.stepAsideAt = t
        stepAside(car, v, obs)
    end
    -- blockedSince só com impedimento real: mesma direção parada conta depois de HornAfterSec.
    if obs.sameDirection and stopFor < CONFIG.HornAfterSec then return end
    car.blockedSince = car.blockedSince or t
    local blocked = t - car.blockedSince
    -- Obstáculo diferente (ou desvio recém-vencido): zera as tentativas de desvio.
    if car.swerveObs ~= obs.addr then
        car.swerveTries, car.swerveObs = nil, obs.addr
    end
    if blocked >= CONFIG.SwerveAfterSec and not car.narrowHold
        and (car.swerveTries or 0) < CONFIG.SwerveMaxTries then
        local side = chooseSwerveSide(car, v, obstacles, obs)
        if side then
            car.swerveTries = (car.swerveTries or 0) + 1
            pcall(function()
                v:SetPathTargetOffset(laneOf(car.route) + side * CONFIG.SwerveOffset)
            end)
            car.swerveUntil = t + CONFIG.SwerveDurationSec
            car.blockedSince = t
            dbg("obstáculo: desviando para " .. (side > 0 and "a direita" or "a esquerda")
                .. " (tentativa " .. car.swerveTries .. ")")
        else
            -- Sem espaço: não insiste a cada 250 ms (log e reavaliação espaçados).
            if not car.swerveDeniedAt or t - car.swerveDeniedAt >= 2 then
                car.swerveDeniedAt = t
                dbg("obstáculo: sem espaço lateral comprovado; não desvia")
            end
        end
    end
end

-- Posições dos obstáculos (Characters e veículos vivos neste passo).
-- Campos novos (auditoria P0-2/P1-5): fx/fy = forward normalizado do VEÍCULO (base da
-- classificação geométrica mesma direção x contramão), velocidade para TODOS (pedestre previsto
-- em PedPredictSec) e filtro de morto/ragdoll por NeroHealthComponent/GetHealth (IgnoreDead).
-- O jogador nunca é filtrado; personagem com attach (sentado) continua fora.
local function obstacleList()
    local list = {}
    local pa = addrOf(UEHelpers.GetPlayer())
    for kind, arr in pairs({ chars = S.liveList and S.liveList.chars or {}, veh = S.liveList and S.liveList.veh or {} }) do
        for _, a in ipairs(arr) do
            local ad = addrOf(a)
            local isPlayer = ad ~= nil and ad == pa
            local ok, l, vel, fw, pv = pcall(function()
                -- O ator pode ter morrido entre o snapshot e este passo: nenhuma leitura nele.
                if not alive(a) then return nil end
                -- Personagem sentado num veículo (motorista/passageiro, preso por attach) não
                -- conta: o veículo já é o obstáculo (verificado ao vivo).
                if kind == "chars" and valid(a:GetAttachParentActor()) then return nil end
                -- Morto/ragdoll não para o tráfego para sempre (P1-5). Só leitura, com pcall.
                if CONFIG.IgnoreDead and not isPlayer then
                    local hc = a.NeroHealthComponent
                    if valid(hc) then
                        local okH, h = pcall(function() return hc:GetHealth() end)
                        if okH and type(h) == "number" and h <= 0 then return nil end
                    end
                end
                local f = nil
                local pv = false
                if kind == "veh" then
                    local okF, ff = pcall(function() return a:GetActorForwardVector() end)
                    if okF then f = ff end
                    -- Carro com o jogador dentro é o "carro do jogador" para a política de
                    -- engarrafamento (não pode ser removido com ele na frente/atrás).
                    local okP, inV = pcall(function() return a:IsPlayerInVehicle() == true end)
                    pv = okP and inV == true
                end
                tripwire("obstacleList " .. kind, a)
                return a:K2_GetActorLocation(), a:GetVelocity(), f, pv
            end)
            if ok and l then
                local ffx, ffy
                if fw then
                    local n = math.sqrt(fw.X * fw.X + fw.Y * fw.Y)
                    if n > 0.01 then ffx, ffy = fw.X / n, fw.Y / n end
                end
                list[#list + 1] = { a = ad, obj = a, X = l.X, Y = l.Y, Z = l.Z,
                    veh = kind == "veh", player = isPlayer or pv == true,
                    vx = (vel and vel.X) or 0, vy = (vel and vel.Y) or 0,
                    fx = ffx, fy = ffy }
            end
        end
    end
    return list
end

-- Motorista morto: referência perdida, ator inválido/sendo destruído, sem controller, marcado
-- morto pelo combate a civis (_G.MCC.dead[caminho]) ou avisado pelo evento civilian_killed.
local function driverDead(car)
    if car.driverLost then return true end
    local d = car.driver
    if d == nil then return false end
    if not alive(d) then return true end
    local a = addrOf(d)
    if a and S.killedDrivers and S.killedDrivers[a] then return true end
    local okC, ctrl = pcall(function() return d.Controller end)
    if okC and not valid(ctrl) then return true end
    local mcc = rawget(_G, "MCC")
    if type(mcc) == "table" and type(mcc.dead) == "table" then
        local okP, full = pcall(function() return d:GetFullName() end)
        if okP and full and mcc.dead[(full:gsub("^%S+ ", ""))] then return true end
    end
    return false
end

-- Remove o que o mod criou. Destruir o carro solta o motorista no chão, então o motorista é
-- destruído explicitamente. O carro em que o jogador está nunca é destruído, nem o jogador,
-- nem um carro já liberado, nem o carro que está sendo roubado.
local function destroyCar(car, reason)
    dbg("removendo carro (" .. tostring(reason) .. ")")
    -- Carro de prova removido antes de aprovar: libera a rota para uma nova tentativa.
    if car.route and car.route.probation and car.route.roadName then
        S.testingRoutes[car.route.roadName] = nil
    end
    if car.phase == "released" then return end -- spawners já soltos e destruídos
    -- Protegido (roubo/jogador) ou com o jogador dentro: nunca destrói; solta e volta.
    if alive(car.vehicle) and (isProtectedVehicle(car.vehicle) or playerInsideVehicle(car.vehicle)) then
        releaseCar(car, reason); return
    end
    if claimedByTheft(car) or (alive(car.vehicle) and (isPlayerVehicle(car.vehicle) or isGarageVehicle(car.vehicle))) then
        releaseCar(car, reason); return
    end
    local player = UEHelpers.GetPlayer()
    detachAndDestroySpawner(car.vehSpawner, car.vehicle)
    detachAndDestroySpawner(car.drvSpawner, car.driver)
    if alive(car.driver) and not sameObj(car.driver, player) then destroyActor(car.driver) end
    destroyActor(car.vehicle)
end

-- Precisa de S.live atual (snapshot + verifyCar) antes: só toca objetos confirmados.
local function clearAll(reason)
    local n = #S.cars
    for _, car in ipairs(S.cars) do try("destroyCar", destroyCar, car, reason) end
    S.cars = {}
    if n > 0 then log("removidos " .. n .. " carros (" .. reason .. ")") end
end

-- Longe, fora da vista: pode sumir sem o jogador ver.
local function hiddenAndFar(loc, playerLoc, camLoc, camFwd, distance)
    return dist2(loc, playerLoc) > distance and not inView(camLoc, camFwd, loc)
end

---------------------------------------------------------------------------
-- Ciclo de vida de cada carro
---------------------------------------------------------------------------
-- Carro liberado: o mod não dirige mais. Carro e motorista (tag MafiaTrafficDriver) são
-- destruídos, cada um, quando ficam abandonados: longe, fora da vista, e o carro não é o do
-- jogador nem o que está sendo roubado. Some da lista quando os dois se foram.
-- Carro liberado que pode voltar ao tráfego: motivo de engarrafamento (ou desconhecido, de
-- versão anterior), passado ReadoptAfterSec, tráfego ativo, motorista do tráfego vivo e sentado,
-- e o carro não é do jogador. Chamar só com car.vehicle vivo, depois dos testes de
-- jogador/proteção/roubo/garagem de updateReleased.
local function readoptable(car)
    if not S.enabled or S.suspended then return false end
    if car.releaseReason ~= nil and not READOPT_REASONS[car.releaseReason] then return false end
    if car.releasedAt and now() - car.releasedAt < CONFIG.ReadoptAfterSec then return false end
    if isPlayerVehicle(car.vehicle) then return false end
    local drv = seatedDriver(car.vehicle)
    if not drv or not hasTag(drv, CONFIG.DriverTag) then return false end
    local okD, dead = pcall(function()
        car.driver = drv
        return driverDead(car)
    end)
    if not okD or dead then return false end
    return true
end

local function updateReleased(car, playerLoc, camLoc, camFwd)
    local keepIt = false
    local player = UEHelpers.GetPlayer()
    if car.vehicle then
        if not alive(car.vehicle) then
            car.vehicle = nil
        elseif isGarageVehicle(car.vehicle) then
            car.vehicle = nil -- da garagem: sai da lista do tráfego sem ser tocado
        elseif playerInsideVehicle(car.vehicle) then
            -- Jogador dentro/entrando: renova a proteção longa e tenta desligar o lifetime
            -- nativo do LivingWorld (experimental, CONFIG.DetachNativeLifetime).
            protectVehicle(car.vehicle, CONFIG.PlayerVehicleProtectSec)
            try("DetachNativeLifetime", detachNativeLifetime, car.vehicle)
            keepIt = true
        elseif isProtectedVehicle(car.vehicle) or claimedByTheft(car) then
            keepIt = true
        elseif readoptable(car) then
            -- Motorista do tráfego vivo e sentado num carro liberado por engarrafamento (ou
            -- liberado antes desta versão): volta a dirigir em vez de virar barreira.
            local drv = seatedDriver(car.vehicle)
            local vl = car.vehicle:K2_GetActorLocation()
            track(car, "driver", drv)
            car.driverLost = nil
            car.phase, car.releasedAt, car.releaseReason = "driving", nil, nil
            local t = now()
            car.drivingAt, car.lastLoc, car.prevLoc = t, vl, vl
            car.moveOnAt = nil -- a retomada não pode ser barrada pelo intervalo mínimo
            if moveOn(car, vl, t, "retomado após abandono") then return true end
            car.phase, car.releasedAt, car.releaseReason = "released", t, "sem rota para retomar"
            keepIt = true
        elseif car.releasedAt and now() - car.releasedAt < CONFIG.ReleasedGraceSec then
            keepIt = true -- recém-liberado (abandonado/roubo começando): nunca some logo
        elseif hiddenAndFar(car.vehicle:K2_GetActorLocation(), playerLoc, camLoc, camFwd, CONFIG.OrphanDespawnDistance) then
            dbg("órfão: destruindo carro liberado")
            destroyActor(car.vehicle)
            car.vehicle = nil
        else
            keepIt = true
        end
    end
    if car.driver then
        if not alive(car.driver) or sameObj(car.driver, player) or not hasTag(car.driver, CONFIG.DriverTag) then
            car.driver = nil
        elseif hiddenAndFar(car.driver:K2_GetActorLocation(), playerLoc, camLoc, camFwd, CONFIG.OrphanDespawnDistance) then
            dbg("órfão: destruindo motorista liberado")
            destroyActor(car.driver)
            car.driver = nil
        else
            keepIt = true
        end
    end
    if not keepIt then return false, "liberado e removido" end
    return true
end

-- phase: "spawning" -> "seating" -> "driving"; "released" = jogador/roubo assumiu, o mod solta.
-- Devolve true para manter, false + motivo para remover.
-- Antes de chamar: verifyCar(car) (campos de ator que sumiram já estão nil e marcados *Lost).
local function updateCar(car, playerLoc, camLoc, camFwd)
    local t = now()

    if car.phase == "released" then return updateReleased(car, playerLoc, camLoc, camFwd) end

    -- Roubo em andamento neste carro: solta antes de qualquer decisão de rota ou remoção.
    if claimedByTheft(car) then
        releaseCar(car, "roubo em andamento")
        return true
    end

    if car.phase == "spawning" then
        if car.vehicleLost or car.driverLost or car.vehSpawnerLost or car.drvSpawnerLost then
            return false, "ator do spawn sumiu"
        end
        if not car.vehicle then
            local v = spawnedInstance(car.vehSpawner)
            if v then
                track(car, "vehicle", v); addTag(v, CONFIG.VehicleTag)
                -- Escondido até a rota estar ativa: nada de carro parado visível na pista.
                -- (Colisão fica ligada: sem ela a física do carro atravessa o chão.)
                pcall(function() v:SetActorHiddenInGame(true) end)
                car.hidden = true
            end
        end
        if car.vehicle and not car.drvSpawner then
            if not alive(car.vehicle) then return false, "veículo sumiu" end
            local vl, vr = car.vehicle:K2_GetActorLocation(), car.vehicle:K2_GetActorRotation()
            local side = math.rad(vr.Yaw + 90)
            local off = CONFIG.DriverSpawnSideOffset
            local sp = spawnSpawner(pick(CONFIG.DriverSpawners),
                { X = vl.X + math.cos(side) * off, Y = vl.Y + math.sin(side) * off, Z = vl.Z + 100 }, vr)
            if sp then track(car, "drvSpawner", sp) end
        end
        if car.drvSpawner and not car.driver then
            local d = spawnedInstance(car.drvSpawner)
            if d then track(car, "driver", d); addTag(d, CONFIG.DriverTag) end
        end
        if car.vehicle and car.driver then
            if not alive(car.vehicle) or not alive(car.driver) then return false, "spawn inválido" end
            local seat = driverSeat(car.vehicle)
            if not seat then return false, "sem banco do motorista" end
            seat:EnterSeat(car.driver)
            car.phase, car.t0 = "seating", t
        elseif t - car.t0 > CONFIG.SpawnTimeoutSec then
            return false, "timeout de spawn"
        end
        return true
    end

    if not alive(car.vehicle) then return false, "veículo inválido" end
    local vl = car.vehicle:K2_GetActorLocation()
    car.lastLoc = vl
    -- Faróis no fim da tarde/noite e no mau tempo (reafirma a cada HeadlightReassertSec; a
    -- função sai barato quando o estado já está certo).
    try("faróis", updateHeadlights, car, car.vehicle)

    if car.phase == "seating" then
        if car.driverLost then return false, "motorista sumiu" end
        if driverDead(car) then stopAndAbandon(car, "motorista morto ao sentar"); return true end
        if seatedDriver(car.vehicle) then
            if not startDriving(car) then return false, "rota inválida" end
            car.phase, car.t0, car.movedAt, car.drivingAt = "driving", t, t, t
            if car.hidden then pcall(function() car.vehicle:SetActorHiddenInGame(false) end); car.hidden = nil end
        elseif t - car.t0 > CONFIG.SpawnTimeoutSec then
            return false, "motorista não sentou"
        end
        return true
    end

    -- driving
    -- Virou carro da garagem: solta já (sem parar, sem rota, sem remover).
    if isGarageVehicle(car.vehicle) then
        releaseCar(car, "carro da garagem")
        car.vehicle = nil
        return true
    end
    -- Jogador entrou, ou o motorista saiu/morreu/foi arrancado: o carro deixa de ser tráfego.
    -- Jogador entrou: ele assume o carro (sem parar nada). Motorista morto ou fora do banco:
    -- o carro para e fica abandonado.
    if playerInsideVehicle(car.vehicle) then
        -- O tráfego vê o jogador entrar: protege pelo prazo longo ANTES de soltar o carro, para
        -- o cleanup e o lifetime nativo não o levarem depois. Proteção de carro roubado que foi
        -- solto ao tráfego e ficou sem dono era o buraco do incidente de 27/11.
        protectVehicle(car.vehicle, CONFIG.PlayerVehicleProtectSec)
        try("DetachNativeLifetime", detachNativeLifetime, car.vehicle)
        releaseCar(car, "jogador entrou")
        return true
    end
    if isProtectedVehicle(car.vehicle) then
        -- Protegido por outro módulo (ex.: roubo em andamento) sem o jogador dentro: solta o
        -- carro (sem dirigi-lo nem removê-lo), mas não o destrói nem religa a rota.
        releaseCar(car, "carro protegido")
        return true
    end
    if driverDead(car) then stopAndAbandon(car, "motorista morto"); return true end
    if not seatedDriver(car.vehicle) then stopAndAbandon(car, "motorista saiu do banco"); return true end
    local d = dist2(vl, playerLoc)
    local visible = inView(camLoc, camFwd, vl)
    if d > CONFIG.DespawnDistance and not (visible and d < CONFIG.DespawnDistance * 1.3) then
        return false, "longe"
    end
    -- Deslocamento ACUMULADO (auditoria P0-5): "50 cm por tick de 1 s" removia carro a 40 cm/s
    -- (fila andando) aos 45 s. Soma a distância a cada tick e zera o relógio de parado a cada
    -- 100 cm percorridos — devagar mas andando nunca conta como engarrafado.
    if car.prevLoc then
        car.movedAccum = (car.movedAccum or 0) + dist2(car.prevLoc, vl)
    end
    car.prevLoc = vl
    if (car.movedAccum or 0) >= 100 then
        car.movedAt, car.movedAccum = t, 0
    end
    if t - car.movedAt > CONFIG.StuckDespawnSec and not visible then return false, "parado" end
    -- Engarrafamento: parado há muito tempo (o loop de obstáculos marca stillSince no relógio
    -- dele; aqui usa o movedAt do tick principal, em segundos).
    local stillFor = t - car.movedAt
    -- Trecho estreito: parado por NarrowJamHiddenSec fora da vista sai antes do timeout geral;
    -- carro esperando a vez na boca do trecho também não pode virar fila (idem, fora da vista).
    local nz = narrowZoneAt(vl, 0)
    car.inNarrow = nz ~= nil
    if nz and stillFor >= CONFIG.NarrowJamHiddenSec and not visible then
        return false, "parado no trecho estreito"
    end
    -- narrowWaitSince é gravado por narrowPrepare no relógio do loop de obstáculos (S.obsClock),
    -- não em os.time(): misturar os dois dava uma espera de ~1,7e9 s, e todo carro na boca do
    -- trecho era tratado como esperando "demais" no primeiro tick (bug achado em 28/11).
    local waited = car.narrowWaitSince and ((S.obsClock or 0) - car.narrowWaitSince) or 0
    if car.narrowHold and car.narrowWaitSince and waited >= CONFIG.NarrowWaitMaxSec
        and not visible then
        return false, "esperando no trecho estreito"
    end
    -- NA VISTA o trecho estreito não pode esconder/segurar a fila (P0-3/P0-5): depois de
    -- NarrowMaxGreenSec libera o lock para o carro seguir; se ninguém se moveu até
    -- NarrowWaitMaxSec, o carro "segue a vida" (moveOn) — nunca Destroy nem abandono na vista.
    if visible then
        if (nz and stillFor >= CONFIG.NarrowMaxGreenSec)
            or (car.narrowHold and waited >= CONFIG.NarrowMaxGreenSec) then
            local zname = (nz and nz.name) or car.narrowZone
            local st = zname and S.narrowLocks[zname] or nil
            if st then
                -- Loga só quando havia sentido ativo: o lock é refeito a cada passo e o log
                -- repetia a cada segundo (72 linhas em 28/11 21:50).
                local had = st.dir ~= nil
                st.dir, st.emptySince, st.greenSince = nil, nil, nil
                st.progressS, st.lastProgressAt = { [1] = nil, [-1] = nil }, {}
                if had and (not st.unlockLogAt or t - st.unlockLogAt >= 10) then
                    st.unlockLogAt = t
                    log("trecho estreito " .. tostring(zname) .. ": lock liberado (carro parado na vista)")
                end
            end
            if car.narrowHold and waited >= CONFIG.NarrowWaitMaxSec then
                moveOn(car, vl, t, "preso na boca do trecho estreito")
                return true
            end
        end
    end
    -- Rota nova reprovada por outro carro: sai fora da vista.
    if car.route and car.route.roadName and S.badRoutes[car.route.roadName] and not visible then
        return false, "rota nova reprovada"
    end
    -- Engarrafamento (auditoria P0-5): fora da vista remove; NA VISTA nunca Destroy. Aos
    -- JamAnySec tenta ré/reroute de novo; se continuar sem saída por JamVisibleGiveUpSec,
    -- releaseCar (carro abandonado) e a remoção por distância cuida do resto.
    if stillFor >= CONFIG.JamHiddenSec and not visible then
        return false, "engarrafado"
    end
    -- Nunca reroteia/libera no meio de ré ou settle (o P1-1 vale também por este caminho,
    -- não só pelo "fim do caminho" do tick): a ré direta soltou a spline e IsFollowingSpline()
    -- é falso, então o retry de jam reemitiria a rota no meio da manobra.
    if stillFor >= CONFIG.JamAnySec and visible and not car.reversing and car.reversePhase ~= "settle" then
        if car.stuckGaveUp then
            moveOn(car, vl, t, "ré falhou")
            return true
        end
        if not car.jamRetryAt then
            car.jamRetryAt = t
            car.reverseTries, car.stuckGaveUp, car.reverseEndLoc = nil, nil, nil
            car.reverseBlockedBy, car.lastReverseResult = nil, nil
            log(string.format("engarrafado há %ds na vista: nova tentativa de ré/reroute", math.floor(stillFor)))
            -- Não está seguindo spline nenhuma (ex.: desvio nativo a soltou): tenta outra rota.
            local okF, following = pcall(function() return car.vehicle:IsFollowingSpline() end)
            if okF and not following then
                local yaw = car.vehicle:K2_GetActorRotation().Yaw
                local cur = routeValid(car.route) and car.route.spline or nil
                local nr = nearestRoute(vl, yaw, cur)
                if nr then
                    car.route = nr
                    startDriving(car)
                    car.t0 = t
                end
            end
        elseif t - car.jamRetryAt >= CONFIG.JamVisibleGiveUpSec then
            moveOn(car, vl, t, "engarrafado na vista")
            return true
        end
    else
        car.jamRetryAt = nil
    end
    -- Recém-solto que não arrancou: fora da vista, sai já.
    if car.drivingAt and t - car.drivingAt <= CONFIG.FreshWindowSec and t - car.movedAt >= CONFIG.FreshStuckSec
        and not visible and car.obsLimit == nil then
        return false, "recém-solto parado"
    end
    -- Rota nova em prova: precisa andar RouteProbationMove cm em RouteProbationSec COM
    -- velocidade média >= RouteProbationSpeed; senão é descartada (P1-7: 10 m em 8 s aprovava
    -- até carro arrastado). Acumula a velocidade real (GetVelocity; fallback speedometer).
    -- Recuo da recuperação não aprova rota.
    if car.route and car.route.probation and car.route.roadName and not car.reversing then
        local okV, vel = pcall(function() return car.vehicle:GetVelocity() end)
        if okV and vel then
            local sv = math.sqrt(vel.X * vel.X + vel.Y * vel.Y)
            car.probationSpeedSum = (car.probationSpeedSum or 0) + sv
            car.probationSpeedN = (car.probationSpeedN or 0) + 1
        else
            local okS, sv = pcall(function() return car.vehicle:GetSpeedometerVelocity() end)
            if okS and type(sv) == "number" then
                car.probationSpeedSum = (car.probationSpeedSum or 0) + math.abs(sv)
                car.probationSpeedN = (car.probationSpeedN or 0) + 1
            end
        end
    end
    if car.route and car.route.probation and car.route.roadName then
        local moved = car.spawnLoc and dist2(vl, car.spawnLoc) or 0
        local elapsed = car.drivingAt and (t - car.drivingAt) or 0
        local avg
        if car.probationSpeedN and car.probationSpeedN > 0 then
            avg = car.probationSpeedSum / car.probationSpeedN
        else
            avg = (elapsed > 0) and (moved / elapsed) or 0
        end
        if moved >= CONFIG.RouteProbationMove and avg >= CONFIG.RouteProbationSpeed and not car.reversing then
            S.routeTested[car.route.roadName] = true
            S.testingRoutes[car.route.roadName] = nil
            car.route.probation = nil
            log("rota nova aprovada: " .. tostring(car.route.roadName))
        elseif car.drivingAt and t - car.drivingAt >= CONFIG.RouteProbationSec
            and not visible and not car.blockedByPlayer and car.obsLimit == nil then
            local another = false
            for _, o in ipairs(S.cars) do
                if o ~= car and o.phase == "driving" and o.route and o.route.roadName == car.route.roadName then
                    local ol = o.lastLoc
                    if ol and dist2(ol, vl) < 6000 then another = true end
                end
            end
            if not another then
                S.badRoutes[car.route.roadName] = true
                return false, "rota nova reprovada"
            end
        end
    end
    -- Fim do caminho: continua na rota mais próxima no mesmo sentido, ou some fora da vista.
    -- Nunca durante a ré/settle (auditoria P1-1: o tick de 1 s cancelava a ré direta e reemitia
    -- a rota porque StopFollowingSplinePath deixa IsFollowingSpline() falso).
    if not car.vehicle:IsFollowingSpline() and t - car.t0 > 3
        and not car.reversing and car.reversePhase ~= "settle" then
        car.t0 = t
        local yaw = car.vehicle:K2_GetActorRotation().Yaw
        local cur = routeValid(car.route) and car.route.spline or nil
        local nr = nearestRoute(vl, yaw, cur)
        if nr then
            car.route = nr
            startDriving(car)
        elseif not visible then
            return false, "fim do caminho"
        end
    end
    return true
end

local function maxCars()
    local levels = (S.mode == "mission") and CONFIG.MissionDensityLevels or CONFIG.DensityLevels
    local n = levels[S.densityIndex] or levels[#levels] or 3
    -- Carro de prova da rota custom: ocupa uma vaga extra (não disputa com o tráfego normal).
    for _, c in ipairs(S.cars) do
        if c.testRoute then return n + 1 end
    end
    return n
end

local function managedCount()
    local n = 0
    for _, c in ipairs(S.cars) do if c.phase ~= "released" then n = n + 1 end end
    return n
end

-- Pura (testável): sorteia se o próximo carro é táxi. chance fora de 0..1 é cortada.
local function rollTaxi(chance, r)
    local c = tonumber(chance) or 0
    if c <= 0 then return false end
    if c > 1 then c = 1 end
    return (r or math.random()) < c
end

-- Carrega e fixa a classe do táxi UMA vez por ligamento do tráfego (chamado na transição para
-- ligado, não a cada spawn). Falha fica registrada até o próximo ligamento: sem LoadAsset
-- repetido no tick. unpinAll() (tráfego desligado) esquece a classe junto com as outras.
local function preloadTaxi()
    S.taxiFailed = nil
    if not rollTaxi(CONFIG.TaxiChance, 0) then return end -- chance 0: nem carrega
    if resolve(CONFIG.TaxiClass) then
        log("táxi: classe carregada e fixada (chance " .. tostring(CONFIG.TaxiChance) .. ")")
    else
        S.taxiFailed = true
        log("táxi: classe não carregou; táxis desligados até o tráfego religar")
    end
end

-- Classe já resolvida e fixada (nunca carrega aqui). nil = sem táxi neste spawn.
local function taxiClass()
    if S.taxiFailed then return nil end
    local cls = S.resolved[CONFIG.TaxiClass]
    if cls ~= nil and valid(cls) and not condemned(cls) then return cls end
    return nil
end

-- Táxi direto pela classe. Entra no ciclo normal já com o veículo (fase "spawning" sem
-- vehSpawner): o motorista vem do spawner de NPC e senta pelo mesmo EnterSeat.
local function spawnTaxi(cls, loc, rot)
    local world = UEHelpers.GetWorld()
    if not valid(world) then return nil end
    local ok, v = pcall(function() return world:SpawnActor(cls, loc, rot) end)
    if not ok or not alive(v) then log("táxi: SpawnActor falhou"); return nil end
    addTag(v, CONFIG.VehicleTag)
    addTag(v, CONFIG.TaxiTag)
    -- Escondido até a rota estar ativa, como os carros de spawner.
    pcall(function() v:SetActorHiddenInGame(true) end)
    -- Mesmo ajuste do respawnProtected: sem isto a entrada nativa deixa o motor desligado
    -- se o jogador tomar o táxi.
    pcall(function()
        if type(v.bStartEngineOnEntry) == "boolean" and not v.bStartEngineOnEntry then
            v.bStartEngineOnEntry = true
        end
    end)
    return v
end

local function trySpawnOne(playerLoc, camLoc, camFwd, playerVel)
    local route, loc, rot = findSpawnPoint(playerLoc, camLoc, camFwd, playerVel)
    if not route then return end
    local taxiCls = rollTaxi(CONFIG.TaxiChance) and taxiClass() or nil
    if taxiCls then
        local v = spawnTaxi(taxiCls, loc, rot)
        if v then
            local car = { route = route, phase = "spawning", t0 = now(), spawnLoc = loc,
                createdAt = now(), taxi = true, hidden = true }
            if route.probation and route.roadName and S.routeTested[route.roadName] then
                route.probation = nil
            end
            if route.probation and route.roadName then S.testingRoutes[route.roadName] = true end
            track(car, "vehicle", v)
            S.cars[#S.cars + 1] = car
            dbg(string.format("táxi em %.0f %.0f %.0f", loc.X, loc.Y, loc.Z))
            return
        end
        -- SpawnActor falhou: segue com um carro comum neste mesmo ponto.
    end
    local sp = spawnSpawner(pick(CONFIG.VehicleSpawners), loc, rot)
    if not sp then return end
    local car = { route = route, phase = "spawning", t0 = now(), spawnLoc = loc, createdAt = now() }
    if route.probation and route.roadName and S.routeTested[route.roadName] then
        route.probation = nil -- aprovada entre o refresh das ruas e este spawn
    end
    if route.probation and route.roadName then
        S.testingRoutes[route.roadName] = true -- um carro de prova por rota nova
        log("rota nova em prova: " .. tostring(route.roadName))
    end
    track(car, "vehSpawner", sp)
    S.cars[#S.cars + 1] = car
    dbg(string.format("spawn em %.0f %.0f %.0f (%s%s)", loc.X, loc.Y, loc.Z, route.kind, route.opposite and ", contramão" or ""))
end

---------------------------------------------------------------------------
-- Persistência na troca de mundo (carro protegido / do jogador)
---------------------------------------------------------------------------
-- A troca de mundo (UWorld novo: nome ou endereço) destrói os atores do mundo anterior, então
-- o carro roubado não pode ser "segurado" por referência. O que dá para salvar com segurança
-- são só dados Lua: um retrato por endereço, atualizado no máximo uma vez por segundo, de cada
-- veículo protegido que está no conjunto vivo do tick. No checkWorld o retrato vira
-- S.pendingRespawn; no mundo novo o carro é readotado (endereço + nome, se o ator sobreviveu)
-- ou recriado pela classe. Nada aqui toca objeto de outro mundo: o retrato é montado enquanto
-- o ator está vivo e todo UObject vai em pcall.
local function refreshProtectSnapshot()
    local t = now()
    if S.protectSnapAt == t then return end -- uma vez por segundo (prepare roda no loop de 250 ms)
    S.protectSnapAt = t
    local keep = {}
    -- Retratos recentes que não apareceram no iterador deste tick continuam valendo por
    -- ProtectSnapshotKeepSec (o ator pode sair de uma célula carregada por um instante, e o
    -- carregamento antes da troca de mundo pode parar de rodar ticks).
    for a, r in pairs(S.protectSnap or {}) do
        -- O registro de proteção ainda tem de existir e casar (nome): proteção revogada por
        -- endereço reaproveitado não pode sobreviver no retrato.
        local rec = S.protected[a]
        local recOk = rec ~= nil and type(rec.expiresAt) == "number" and rec.expiresAt > t
            and (rec.name == nil or rec.name == r.name)
        if recOk and type(r) == "table" and type(r.expiresAt) == "number" and r.expiresAt > t
            and type(r.seenAt) == "number" and t - r.seenAt <= CONFIG.ProtectSnapshotKeepSec then
            keep[a] = r
        end
    end
    local player = UEHelpers.GetPlayer()
    local canCheckPlayer = alive(player)
    for _, v in ipairs((S.liveList and S.liveList.veh) or {}) do
        local a = addrOf(v)
        if a and not isGarageVehicle(v) then
            local nm = nameOf(v)
            if nm ~= nil then
                local rec = S.protected[a]
                -- Jogador dentro/entrando: protege já (renova o prazo) antes de qualquer troca.
                local okI, inside = false, false
                if canCheckPlayer then okI, inside = pcall(playerInsideVehicle, v) end
                if okI and inside == true and (not rec or rec.name ~= nm) then
                    protectVehicle(v, CONFIG.PlayerVehicleProtectSec)
                    rec = S.protected[a]
                end
                if rec and type(rec.expiresAt) == "number" and rec.expiresAt > t
                    and (rec.name == nil or rec.name == nm) then
                    local okL, loc = pcall(function() return v:K2_GetActorLocation() end)
                    local okR, rot = pcall(function() return v:K2_GetActorRotation() end)
                    -- Carcaça queimada não entra: recriar uma cópia saudável seria errado.
                    -- (Apaga também o retrato anterior do mesmo endereço: não pode sobrar.)
                    local wreck = hasTag(v, "MafiaVehicleDamageWreck")
                    if wreck then keep[a] = nil end
                    if okL and okR and loc and rot and not wreck then
                        keep[a] = {
                            addr = a, name = rec.name or nm,
                            classPath = (keep[a] and keep[a].classPath) or classPathOf(v),
                            loc = { X = loc.X, Y = loc.Y, Z = loc.Z },
                            rot = { Pitch = rot.Pitch, Yaw = rot.Yaw, Roll = rot.Roll },
                            expiresAt = rec.expiresAt, seenAt = t,
                        }
                    end
                end
            end
        end
    end
    S.protectSnap = keep
end

-- Recria o veículo protegido pela própria classe (LoadAsset, sem asset cooked e sem spawner).
-- Só chamar no mundo novo, com o jogador já válido. Devolve o ator ou nil.
local function respawnProtected(r)
    if type(r) ~= "table" or type(r.classPath) ~= "string" or r.classPath == "" then return nil end
    if type(r.loc) ~= "table" or tonumber(r.loc.X) == nil or tonumber(r.loc.Y) == nil
        or tonumber(r.loc.Z) == nil then
        return nil
    end
    local cls = resolve(r.classPath) -- LoadAsset; falha fica em espera (RESOLVE_RETRY_SEC)
    if not cls then return nil end
    local world = UEHelpers.GetWorld()
    if not valid(world) then return nil end
    local yaw = (type(r.rot) == "table" and tonumber(r.rot.Yaw)) or 0
    local loc = { X = r.loc.X, Y = r.loc.Y, Z = r.loc.Z + CONFIG.SpawnHeightOffset }
    local ok, v = pcall(function()
        return world:SpawnActor(cls, loc, { Pitch = 0, Yaw = yaw, Roll = 0 })
    end)
    if not ok or not alive(v) then return nil end
    -- Mesmo ajuste que o roubo faz nos carros LivingWorld/MafiaTraffic: sem isto a entrada
    -- nativa deixa o motor desligado (bStartEngineOnEntry=false, verificado ao vivo).
    pcall(function()
        if type(v.bStartEngineOnEntry) == "boolean" and not v.bStartEngineOnEntry then
            v.bStartEngineOnEntry = true
        end
    end)
    return v
end

-- Processa S.pendingRespawn no mundo novo: readota quem sobreviveu (endereço + nome) e recria
-- quem sumiu. Só no Free Ride, com o mundo assentado (WorldRespawnDelaySec) e o carro ainda
-- protegido; desiste em WorldRespawnGiveUpSec. Carro de garagem nunca entra (ver snapshot).
local function tryRespawnProtected()
    local list = S.pendingRespawn
    if type(list) ~= "table" or #list == 0 then return end
    local t = now()
    local since = t - (S.worldChangedAt or t)
    if since < CONFIG.WorldRespawnDelaySec then return end
    if S.mode ~= "freeride" then
        log("troca de mundo: " .. #list .. " carro(s) protegido(s) descartado(s) fora do Free Ride")
        S.pendingRespawn = {}
        return
    end
    local keep = {}
    for _, r in ipairs(list) do
        if type(r) ~= "table" then
            -- descarta
        elseif type(r.expiresAt) ~= "number" or t >= r.expiresAt then
            -- proteção vencida: não é mais carro do jogador
        elseif r.oldWorld ~= nil and S.worldName ~= nil and r.oldWorld ~= S.worldName then
            log("carro protegido não recriado (mapa diferente): " .. tostring(r.name))
        elseif since > CONFIG.WorldRespawnGiveUpSec then
            log("carro protegido não recriado (desisti após " .. CONFIG.WorldRespawnGiveUpSec ..
                " s): " .. tostring(r.name))
        else
            -- 1) O ator sobreviveu à troca? Mesmo endereço e mesmo nome (guarda contra endereço
            -- reaproveitado por outro ator).
            local found = nil
            for _, v in ipairs((S.liveList and S.liveList.veh) or {}) do
                if r.name ~= nil and nameOf(v) == r.name and addrOf(v) == r.addr then
                    found = v; break
                end
            end
            local v, respawned, drop = found, false, false
            -- 2) O jogo pode ter recriado o ator com outro endereço no mesmo ponto: procura por
            -- classe + nome num raio curto antes de criar uma segunda cópia.
            if not v and r.name ~= nil and type(r.classPath) == "string"
                and type(r.loc) == "table" and tonumber(r.loc.X) ~= nil then
                local cls = resolve(r.classPath)
                local world = UEHelpers.GetWorld()
                local gs = UEHelpers.GetGameplayStatics()
                if cls and valid(world) and valid(gs) then
                    local out = {}
                    local okScan = pcall(function() gs:GetAllActorsOfClass(world, cls, out) end)
                    if okScan then
                        for _, e in ipairs(out) do
                            local a = (type(e) == "userdata" and e.get) and e:get() or e
                            if alive(a) and nameOf(a) == r.name then
                                local okL, l = pcall(function() return a:K2_GetActorLocation() end)
                                if okL and l and dist2(l, r.loc) <= CONFIG.RespawnMatchRadius then
                                    v = a; break
                                end
                            end
                        end
                    end
                end
            end
            -- 3) Não materializar na frente/em cima do jogador: espera ficar longe e tenta de novo.
            local nearPlayer = false
            if not v then
                local player = UEHelpers.GetPlayer()
                if alive(player) and type(r.loc) == "table" and tonumber(r.loc.X) ~= nil then
                    local okL, pl = pcall(function() return player:K2_GetActorLocation() end)
                    if okL and pl then nearPlayer = dist2(pl, r.loc) < CONFIG.RespawnMinPlayerDistance end
                end
                if not nearPlayer and CONFIG.RespawnProtectedOnWorldChange then
                    v = respawnProtected(r)
                    respawned = v ~= nil
                elseif not nearPlayer then
                    -- Recurso desligado: comportamento antigo, registra uma vez e descarta
                    -- (sem laço de novas tentativas).
                    log("carro protegido perdido na troca de mundo (recriação desligada): " .. tostring(r.name))
                    drop = true
                end
            end
            if not v and not drop then
                r.tries = (r.tries or 0) + 1
                if r.tries == 1 then
                    log("não consegui recriar o carro protegido " .. tostring(r.name) .. "; tentando de novo")
                end
                keep[#keep + 1] = r
            elseif v then
                if respawned then
                    log(string.format("carro protegido recriado após a troca de mundo: %s em %.0f, %.0f, %.0f",
                        tostring(r.name), r.loc.X, r.loc.Y, r.loc.Z))
                    S.protected[r.addr] = nil -- registro do ator do mundo anterior
                else
                    log("carro protegido sobreviveu à troca de mundo e foi readotado: " .. tostring(r.name))
                end
                local remaining = r.expiresAt - t
                if remaining > 0.5 then protectVehicle(v, remaining) end
                -- Entra como carro liberado (o tráfego não dirige nem destrói enquanto a
                -- proteção vale; se o jogador entrar, updateReleased renova o prazo).
                local car = { phase = "released", t0 = t, releasedAt = t }
                track(car, "vehicle", v)
                S.cars[#S.cars + 1] = car
            end
        end
    end
    S.pendingRespawn = keep
end

-- Troca de mundo (nome OU endereço): a engine já destruiu os atores do mapa anterior. Esvazia
-- as listas sem tocar em nenhum objeto guardado. O retrato dos carros protegidos
-- (S.protectSnap, tirado no último tick do mundo anterior) vira S.pendingRespawn para
-- readoção/recriação no mundo novo. Só dados Lua atravessam daqui.
local function checkWorld(world)
    local wname, waddr = world:GetFullName(), addrOf(world)
    if S.worldName == wname and S.worldAddr == waddr then return end
    -- Deduplica por endereço: pendências de uma troca anterior (ainda não recriadas) + retrato
    -- novo; o retrato do mundo que acabou vence se o mesmo endereço aparecer nos dois.
    local t = now()
    local byAddr = {}
    for _, r in ipairs(S.pendingRespawn or {}) do
        local a = type(r) == "table" and r.addr or nil
        if a and type(r.expiresAt) == "number" and r.expiresAt > t then byAddr[a] = r end
    end
    for a, r in pairs(S.protectSnap or {}) do
        if type(r) == "table" and type(r.expiresAt) == "number" and r.expiresAt > t then
            r.addr = r.addr or a
            r.oldWorld = S.worldName -- nil no primeiro mundo: qualquer mapa vale nesse caso
            byAddr[a] = r
        end
    end
    local pending = {}
    for _, r in pairs(byAddr) do pending[#pending + 1] = r end
    S.pendingRespawn, S.worldChangedAt = pending, t
    S.protectSnap, S.protectSnapAt = {}, nil -- retrato do mundo antigo não vale mais
    if #S.cars > 0 then log("troca de mundo: esquecendo " .. #S.cars .. " carros sem tocar neles") end
    if #pending > 0 then
        log("troca de mundo: " .. #pending .. " veículo(s) protegido(s) guardado(s) para readotar/recriar")
    end
    -- S.resolved fica: classes e CDOs não pertencem ao mundo (as Blueprint seguem fixadas).
    -- S.protected também fica de propósito: o registro (endereço -> nome + prazo) é o que
    -- autoriza a readoção/recriação no mundo novo; a guarda de nome continua valendo contra
    -- endereço reaproveitado (isProtectedVehicle).
    S.cars, S.roads, S.roadsAt, S.splineKinds, S.samples = {}, {}, -math.huge, {}, {}
    S.badRoutes, S.routeTested, S.testingRoutes, S.narrowLocks = {}, {}, {}, {}
    S.routeHolders = {} -- holders do mundo anterior: a engine os destruiu; soltar sem tocar
    S.roadsSig, S.missionSubsystem, S.pausedAt, S.live, S.liveList = nil, nil, nil, nil, nil
    S.worldName, S.worldAddr, S.enabled = wname, waddr, false
end

-- Prepara o estado para mexer em objetos: confere o mundo, tira o conjunto vivo e solta as
-- referências que sumiram. Devolve false se não há mundo.
local function prepare()
    local world = UEHelpers.GetWorld()
    if not valid(world) then return false end
    checkWorld(world)
    snapshot()
    for _, car in ipairs(S.cars) do verifyCar(car) end
    try("retrato dos protegidos", refreshProtectSnapshot)
    return true
end

---------------------------------------------------------------------------
-- Menu F12 e config.ini (_G.MFR, resolvido na hora de usar)
---------------------------------------------------------------------------
local function mfr()
    local bus = rawget(_G, "MFR")
    return type(bus) == "table" and bus or nil
end

local function saveSetting(key, value)
    local bus = mfr()
    if bus and type(bus.setSetting) == "function" then
        local ok, err = pcall(bus.setSetting, CONFIG.MenuId, key, value)
        if not ok then log("ERRO ao gravar " .. key .. ": " .. tostring(err)) end
    end
end

local function densityValue() return CONFIG.DensityLevels[S.densityIndex] or CONFIG.DensityLevels[CONFIG.DefaultDensityIndex] end

local function densityIndexOf(n)
    n = tonumber(n)
    for i, v in ipairs(CONFIG.DensityLevels) do if v == n then return i end end
    return nil
end

-- Desligar pelo menu limpa na hora (não espera o tick).
local function setUserEnabled(on)
    on = on == true
    S.userEnabled = on
    saveSetting("enabled", on)
    log("menu: tráfego " .. (on and "ligado" or "desligado"))
    if not on then
        local ok, err = pcall(function()
            if prepare() then clearAll("desligado pelo menu") else S.cars = {} end
            S.enabled = false
            unpinAll()
        end)
        if not ok then log("ERRO ao desligar: " .. tostring(err)) end
    end
end

-- Densidade nova vale no próximo tick: abaixo do atual, os excedentes fora da vista saem.
local function setDensity(n)
    local i = densityIndexOf(n)
    if not i then return end
    S.densityIndex = i
    saveSetting("density", CONFIG.DensityLevels[i])
    log("menu: densidade até " .. CONFIG.DensityLevels[i] .. " carros (missão: " .. (CONFIG.MissionDensityLevels[i] or "?") .. ")")
end

local function setMissions(on)
    CONFIG.EnableInMissions = on == true
    saveSetting("missions", CONFIG.EnableInMissions)
    log("menu: tráfego em missões " .. (CONFIG.EnableInMissions and "ligado" or "desligado"))
end

local function setCustom(on)
    S.customEnabled = on == true
    saveSetting("custom", S.customEnabled)
    log("menu: rotas internas " .. (S.customEnabled and "ligadas" or "desligadas"))
end

-- Recuperação de batida (ré). Desligar não interrompe uma ré em andamento na hora: o loop de
-- 250 ms cancela, freia e retoma a rota no próximo passo.
local function setRecovery(on)
    CONFIG.StuckEnabled = on == true
    saveSetting("recovery", CONFIG.StuckEnabled)
    log("menu: recuperação com ré " .. (CONFIG.StuckEnabled and "ligada" or "desligada"))
end

-- Faróis no fim da tarde/noite e no mau tempo (pedido 2026-11-27).
local function setHeadlights(on)
    CONFIG.HeadlightsEnabled = on == true
    saveSetting("headlights", CONFIG.HeadlightsEnabled)
    log("menu: faróis à noite " .. (CONFIG.HeadlightsEnabled and "ligados" or "desligados"))
end

-- Mão dupla em rua larga (auditoria P0-2): mudar a política exige recalcular as rotas (largura,
-- sentido e faixa) no próximo tick.
local function setTwoWay(on)
    CONFIG.AllowTwoWay = on == true
    saveSetting("two_way", CONFIG.AllowTwoWay)
    S.roadsAt = -math.huge
    log("menu: mão dupla em rua larga " .. (CONFIG.AllowTwoWay and "ligada" or "desligada"))
end

-- Rotas de carroça (P1-7): sem isso os BP_Horse_Spline* não entram como rua; religar relê a malha.
local function setCartRoutes(on)
    CONFIG.AllowCartRoutes = on == true
    saveSetting("cart_routes", CONFIG.AllowCartRoutes)
    S.roadsAt = -math.huge
    log("menu: rotas de carroça " .. (CONFIG.AllowCartRoutes and "ligadas" or "desligadas"))
end

-- Trilhas de cavalo (LivingWorldSpline só com peso Horse): religar relê a malha no próximo tick.
-- Desligar não remove carros já nelas; eles terminam a rota e somem como os outros.
local function setHorseTrails(on)
    CONFIG.AllowHorseTrails = on == true
    saveSetting("horse_trails", CONFIG.AllowHorseTrails)
    S.roadsAt = -math.huge
    log("menu: trilhas de cavalo " .. (CONFIG.AllowHorseTrails and "ligadas" or "desligadas"))
end

-- Estado inicial do ini (uma vez por carregamento; um estado herdado já tem os valores).
local function loadSettings()
    if S.settingsLoaded then return end
    local bus = mfr()
    if not (bus and type(bus.getSetting) == "function") then return end
    local function get(key, default)
        local ok, v = pcall(bus.getSetting, CONFIG.MenuId, key, default)
        if ok and v ~= nil then return v end
        return default
    end
    local function bool(v)
        if type(v) == "string" then return v:lower() == "true" or v == "1" end
        return v == true
    end
    S.userEnabled = bool(get("enabled", true))
    S.densityIndex = densityIndexOf(get("density", densityValue())) or CONFIG.DefaultDensityIndex
    CONFIG.EnableInMissions = bool(get("missions", CONFIG.EnableInMissions))
    CONFIG.StuckEnabled = bool(get("recovery", CONFIG.StuckEnabled))
    CONFIG.StuckDirectReverse = bool(get("direct_reverse", CONFIG.StuckDirectReverse))
    CONFIG.HeadlightsEnabled = bool(get("headlights", CONFIG.HeadlightsEnabled))
    CONFIG.AllowTwoWay = bool(get("two_way", CONFIG.AllowTwoWay))
    CONFIG.AllowCartRoutes = bool(get("cart_routes", CONFIG.AllowCartRoutes))
    CONFIG.AllowHorseTrails = bool(get("horse_trails", CONFIG.AllowHorseTrails))
    S.customEnabled = bool(get("custom", true))
    local tc = tonumber(get("taxi_chance", CONFIG.TaxiChance))
    if tc then CONFIG.TaxiChance = math.max(0, math.min(1, tc)) end
    S.settingsLoaded = true
end

-- Evento civilian_killed do combate a civis ({victim, cause, location[, vehicle, inVehicle]}).
-- Compara só endereços (não toca no victim) e, se for motorista de um carro gerenciado, para o
-- carro na hora depois de revalidar tudo com prepare(). O tick checa de novo (driverDead).
local function onCivilianKilled(data)
    if type(data) ~= "table" then return end
    local a = addrOf(data.victim)
    if not a then return end
    for _, car in ipairs(S.cars) do
        if car.phase ~= "released" and car.driver ~= nil and addrOf(car.driver) == a then
            S.killedDrivers = S.killedDrivers or {}
            S.killedDrivers[a] = now()
            local ok, err = pcall(function()
                if prepare() and car.phase ~= "released" then stopAndAbandon(car, "motorista morto (evento)") end
            end)
            if not ok then log("ERRO em civilian_killed: " .. tostring(err)) end
            return
        end
    end
end

local busSubscribed = false -- por carregamento: o barramento substitui a inscrição do mesmo dono
local function trySubscribeBus()
    if busSubscribed then return end
    local bus = mfr()
    if not (bus and type(bus.on) == "function") then return end
    local ok, err = pcall(bus.on, "civilian_killed", "MafiaTraffic", onCivilianKilled)
    if ok then busSubscribed = true else log("ERRO ao assinar civilian_killed: " .. tostring(err)) end
end

-- Registro no menu. Se a infra ainda não tem registerModule, tenta de novo no próximo tick.
local function tryRegisterMenu()
    trySubscribeBus()
    loadSettings()
    if S.menuRegistered then return end
    local bus = mfr()
    if not (bus and type(bus.registerModule) == "function") then return end
    local labels = {}
    for _, v in ipairs(CONFIG.DensityLevels) do labels[#labels + 1] = v end
    local ok, err = pcall(bus.registerModule, {
        id = CONFIG.MenuId,
        name = CONFIG.MenuName,
        isEnabled = function() return S.userEnabled ~= false end,
        setEnabled = function(on) setUserEnabled(on) end,
        options = {
            { id = "density", name = T("Densidade (carros)", "Density (cars)"), kind = "choice", values = labels,
              get = function() return densityValue() end,
              set = function(v) setDensity(v) end },
            { id = "missions", name = T("Também nas missões", "Also during missions"), kind = "bool",
              get = function() return CONFIG.EnableInMissions == true end,
              set = function(v) setMissions(v) end },
            { id = "headlights", name = T("Faróis à noite", "Headlights at night"), kind = "bool",
              get = function() return CONFIG.HeadlightsEnabled == true end,
              set = function(v) setHeadlights(v) end },
            { id = "recovery", name = T("Ré quando preso", "Reverse when stuck"), kind = "bool",
              get = function() return CONFIG.StuckEnabled == true end,
              set = function(v) setRecovery(v) end },
            { id = "direct_reverse", name = T("Ré inteligente", "Smart reverse"), kind = "bool",
              get = function() return CONFIG.StuckDirectReverse == true end,
              set = function(v)
                  CONFIG.StuckDirectReverse = v == true
                  saveSetting("direct_reverse", CONFIG.StuckDirectReverse)
                  log("menu: ré inteligente " .. (CONFIG.StuckDirectReverse and "ligada" or "desligada"))
              end },
            { id = "two_way", name = T("Mão dupla em rua larga", "Two-way on wide streets"), kind = "bool",
              get = function() return CONFIG.AllowTwoWay == true end,
              set = function(v) setTwoWay(v) end },
            { id = "cart_routes", name = T("Rotas de carroça", "Cart routes"), kind = "bool",
              get = function() return CONFIG.AllowCartRoutes == true end,
              set = function(v) setCartRoutes(v) end },
            { id = "horse_trails", name = T("Trilhas de cavalo", "Horse trails"), kind = "bool",
              get = function() return CONFIG.AllowHorseTrails == true end,
              set = function(v) setHorseTrails(v) end },
            { id = "custom", name = T("Rotas internas", "Custom routes"), kind = "bool",
              get = function() return S.customEnabled ~= false end,
              set = function(v) setCustom(v) end },
        },
    })
    if ok then S.menuRegistered = true; log("registrado no menu F12") else log("ERRO ao registrar no menu: " .. tostring(err)) end
end

-- Recarga do módulo (o UE4SS recria o estado Lua do MafiaFreeRide a cada build): os atores que
-- o estado anterior criou continuam no mundo, com as tags. Uma vez por carregamento:
--   * spawners com SpawnerTag: cancela spawn pendente, solta a instância e destrói o spawner
--     (soltar antes evita que o bAutoDestroy leve junto o carro/NPC);
--   * carro com VehicleTag e motorista com DriverTag sentado: readotado em "driving" (segue
--     andando sem sumir na frente do jogador);
--   * carro com tag sem motorista e motoristas com tag a pé: readotados como "released"
--     (somem quando ficarem longe e fora da vista; o carro do jogador nunca).
-- Precisa de S.live atual (chamado depois de prepare()).
local function sweepPrevious()
    local nSp, nDrive, nRel = 0, 0, 0
    local seatedDrivers = {}
    for _, sp in ipairs(actorsOfClass(CONFIG.SpawnerClass)) do
        if hasTag(sp, CONFIG.SpawnerTag) then
            local inst = nil
            pcall(function()
                local comp = sp.ActorSpawner
                if valid(comp) then inst = comp:GetSpawnedActorInstance() end
            end)
            detachAndDestroySpawner(sp, alive(inst) and inst or nil)
            nSp = nSp + 1
        end
    end
    if now() - S.roadsAt > CONFIG.RoadRefreshSec then refreshRoads() end
    for _, v in ipairs(actorsOfClass(CONFIG.VehicleClass)) do
        if hasTag(v, CONFIG.VehicleTag) and not isGarageVehicle(v) then
            local car = { t0 = now(), movedAt = now() }
            track(car, "vehicle", v)
            local drv = seatedDriver(v)
            if drv and hasTag(drv, CONFIG.DriverTag) and not isPlayerVehicle(v) then
                track(car, "driver", drv)
                seatedDrivers[addrOf(drv)] = true
                local vl = v:K2_GetActorLocation()
                car.route = nearestRoute(vl, v:K2_GetActorRotation().Yaw, nil)
                car.phase, car.lastLoc = "driving", vl
                nDrive = nDrive + 1
            else
                car.phase = "released"
                nRel = nRel + 1
            end
            S.cars[#S.cars + 1] = car
        end
    end
    for _, c in ipairs(actorsOfClass(CONFIG.CharacterClass)) do
        if hasTag(c, CONFIG.DriverTag) and not seatedDrivers[addrOf(c)] then
            local car = { phase = "released", t0 = now() }
            track(car, "driver", c)
            S.cars[#S.cars + 1] = car
            nRel = nRel + 1
        end
    end
    if nSp + nDrive + nRel > 0 then
        log(string.format("recarga: %d spawners antigos removidos, %d carros readotados, %d liberados", nSp, nDrive, nRel))
    end
end

local function tick()
    local world = UEHelpers.GetWorld()
    if not valid(world) then return end
    checkWorld(world)

    local player = UEHelpers.GetPlayer()
    if not alive(player) then return end

    -- Jogo pausado (menu de pausa, mapa): os spawns assíncronos não completam e nada anda.
    -- Verificado ao vivo: com o jogo pausado os spawners ficam "pending" indefinidamente.
    -- Congela os temporizadores dos carros durante a pausa.
    local gs = UEHelpers.GetGameplayStatics()
    if valid(gs) and gs:IsGamePaused(world) then
        S.pausedAt = S.pausedAt or now()
        return
    end
    if S.pausedAt then
        local dt = now() - S.pausedAt
        for _, car in ipairs(S.cars) do
            if car.t0 then car.t0 = car.t0 + dt end
            if car.movedAt then car.movedAt = car.movedAt + dt end
        end
        S.pausedAt = nil
    end

    if not prepare() then return end

    -- Uma vez por carregamento do módulo: adota/limpa o que um estado Lua anterior criou.
    if not S.swept then
        S.swept = true
        try("sweepPrevious", sweepPrevious)
    end

    local mode = gameMode()
    if mode ~= S.mode and mode ~= nil then
        if S.mode ~= nil then log("modo: " .. tostring(S.modeTag)) end
        S.mode = mode
        S.roadsAt = -math.huge -- fontes extras dependem do modo (Free Ride): relê já
    end
    tryRegisterMenu()
    if S.killedDrivers then
        for a, t in pairs(S.killedDrivers) do if now() - t > 120 then S.killedDrivers[a] = nil end end
    end
    pruneProtected() -- registro pequeno; evita acumular prazos vencidos entre ticks
    local want = S.userEnabled ~= false and CONFIG.AutoByGameMode
        and (mode == "freeride" or (mode == "mission" and CONFIG.EnableInMissions)) or false
    if want ~= S.enabled then
        S.enabled = want
        log(want and ("ligado (" .. tostring(S.mode) .. ", até " .. maxCars() .. " carros)") or "desligado")
        if not want then clearAll("desligado"); unpinAll() else try("táxi", preloadTaxi) end
    end
    if not S.enabled then
        if #S.cars > 0 then clearAll("desligado") end -- ex.: readotados com o mod desligado
        return
    end

    if now() - S.roadsAt > CONFIG.RoadRefreshSec then refreshRoads() end

    local playerLoc = player:K2_GetActorLocation()
    local camLoc, camFwd = camera()

    -- Salvaguardas: suspenso não nasce carro e os que estão fora da vista somem.
    local suspend = nil
    if CONFIG.SuspendInCinematics then suspend = cinematicReason() end
    if not suspend and S.mode == "mission" and scriptedVehicleNear(playerLoc) then
        suspend = "veículo roteirizado da missão por perto"
    end
    if suspend ~= S.suspended then
        if suspend then log("suspenso: " .. suspend) elseif S.suspended then log("retomado") end
        S.suspended = suspend
    end
    S.objectives = objectiveLocations()

    local keep = {}
    for _, car in ipairs(S.cars) do
        local ok, keepIt, reason = pcall(updateCar, car, playerLoc, camLoc, camFwd)
        -- Suspenso: carro de tráfego (não liberado) fora da vista sai de cena.
        if ok and keepIt and S.suspended and car.phase ~= "released" then
            local l = car.lastLoc or car.spawnLoc
            if l and not inView(camLoc, camFwd, l) then keepIt, reason = false, "suspenso" end
        end
        if not ok then
            log("ERRO no carro: " .. tostring(keepIt))
            try("destroyCar", destroyCar, car, "erro")
        elseif keepIt then
            keep[#keep + 1] = car
        else
            try("destroyCar", destroyCar, car, reason)
        end
    end
    S.cars = keep

    -- Densidade reduzida pelo menu: os excedentes fora da vista saem já (os mais longe primeiro).
    local excess = managedCount() - maxCars()
    if excess > 0 then
        local hidden = {}
        for i, car in ipairs(S.cars) do
            local l = car.lastLoc or car.spawnLoc
            if car.phase ~= "released" and l and not inView(camLoc, camFwd, l) then
                hidden[#hidden + 1] = { i = i, d = dist2(l, playerLoc) }
            end
        end
        table.sort(hidden, function(a, b) return a.d > b.d end)
        local drop = {}
        for k = 1, math.min(excess, #hidden) do drop[hidden[k].i] = true end
        local keep2 = {}
        for i, car in ipairs(S.cars) do
            if drop[i] then try("destroyCar", destroyCar, car, "densidade reduzida") else keep2[#keep2 + 1] = car end
        end
        S.cars = keep2
    end

    if S.suspended then return end
    -- Mundo novo: readota/recria os carros protegidos que sobreviveram à troca de mundo.
    try("respawnProtected", tryRespawnProtected)
    for _ = 1, CONFIG.MaxSpawnsPerUpdate do
        if managedCount() >= maxCars() then break end
        try("spawn", trySpawnOne, playerLoc, camLoc, camFwd, playerVelocity(player))
    end
end

local function safeTick()
    local ok, err = pcall(tick)
    if not ok then log("ERRO no tick: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- Atropelamento do jogador
---------------------------------------------------------------------------
local function emitBus(event, data)
    local bus = mfr()
    if bus and type(bus.emit) == "function" then pcall(bus.emit, event, data) end
end

-- Dano pelo sistema de vida do jogo: atributo Health (H13HealthAttributeSet) e aviso à
-- regeneração (UNeroHealthRegenerationComponent:OnOwnerHealthChanged), que recupera como num
-- dano comum. Verificado ao vivo: 15 -> 14 lido de volta por GetHealth(); 7,5 s depois a
-- regeneração do jogo devolveu 15. ApplyDamage do GameplayStatics é aceito mas NÃO muda a vida
-- (o H13 não liga AnyDamage ao GAS); GE_Damage usa NeroDamageExecution, que depende de contexto
-- de efeito (handle) e não foi chamado.
-- Morte real (velocidade letal): GE_Kill_Generic pelo ASC do jogador. Contexto vazio ({}): o
-- BP_ApplyGameplayEffectToSelf cria o seu quando o handle é inválido (verificado ao vivo com outro
-- GE no jogador: sem crash, efeito aplicado). Não testado ao vivo com o GE de morte.
local function killPlayer(player)
    local lib, ge = resolve(CONFIG.AbilityLibrary), resolve(CONFIG.RunOverKillEffect)
    if not (lib and ge) then return false end
    local asc = lib:GetAbilitySystemComponent(player)
    if not valid(asc) then return false end
    local ok = pcall(function() asc:BP_ApplyGameplayEffectToSelf(ge, 1.0, {}) end)
    return ok
end

local function damagePlayer(player, amount, instigator, lethal)
    local hc = player.NeroHealthComponent
    if not valid(hc) then return nil end
    local set = hc.HealthAttributeSet
    if not valid(set) then return nil end
    local before = hc:GetHealth()
    if lethal and amount >= before then
        if killPlayer(player) then return before, 0 end
    end
    local after = math.max(before - amount, math.min(before, 1)) -- sem morte fora do caminho letal
    if after >= before then return 0, before end
    local h = set.Health
    h.BaseValue = after
    h.CurrentValue = after
    local rcls = resolve(CONFIG.RegenComponentClass)
    if rcls then
        local regen = player:GetComponentByClass(rcls)
        if valid(regen) then pcall(function() regen:OnOwnerHealthChanged(hc, before, after, instigator) end) end
    end
    return before - after, after
end

-- Detecção: frente do carro passou pela posição do jogador neste passo (varredura do trecho
-- percorrido), acima de RunOverMinKmh, jogador a pé.
-- Jogador em cima de um carro andando (verificado ao vivo duas vezes: depois do atropelamento
-- ele ia parar no teto/capô, 1,7–2,4 m acima, e era levado junto). Roda ANTES das esperas do
-- atropelamento (no 2º teste a espera de 6 s do mesmo carro impedia esta checagem).
local function pushOffRoof(player, p, t)
    if S.roofPushAt and t - S.roofPushAt < 0.5 then return end
    for _, v in ipairs(S.liveList and S.liveList.veh or {}) do
        local ok, done = pcall(function()
            if isPlayerVehicle(v) then return false end
            local vel = v:GetVelocity()
            local s = math.sqrt(vel.X * vel.X + vel.Y * vel.Y)
            if s < 150 then return false end
            local l = v:K2_GetActorLocation()
            local dz = p.Z - l.Z
            local hx, hy = p.X - l.X, p.Y - l.Y
            if dz < 120 or dz > 400 or hx * hx + hy * hy > 260 * 260 then return false end
            local fx, fy = vel.X / s, vel.Y / s
            local sd = ((hx * fy - hy * fx) >= 0) and 1 or -1
            player:LaunchCharacter({ X = fy * sd * 800, Y = -fx * sd * 800, Z = 200 }, true, true)
            return true
        end)
        if ok and done then
            S.roofPushAt = t
            S.safeHoldUntil = t + 3
            log("jogador em cima de um carro andando: empurrado para o lado")
            return
        end
    end
end

local function checkRunOver(t)
    if not CONFIG.RunOverEnabled then return end
    local player = UEHelpers.GetPlayer()
    if not alive(player) or valid(player:GetAttachParentActor()) then return end
    local p = player:K2_GetActorLocation()
    pushOffRoof(player, p, t)
    if S.runOverAt and t - S.runOverAt < CONFIG.RunOverCooldownSec then return end
    local dt = CONFIG.ObstacleIntervalMs / 1000
    S.runOverVeh = S.runOverVeh or {}
    for _, v in ipairs(S.liveList and S.liveList.veh or {}) do
        local ok, hit, spd, dx, dy, side = pcall(function()
            if isPlayerVehicle(v) then return false end
            local va = addrOf(v)
            if va and S.runOverVeh[va] and t - S.runOverVeh[va] < CONFIG.RunOverSameVehicleSec then return false end
            local vel = v:GetVelocity()
            local s = math.sqrt(vel.X * vel.X + vel.Y * vel.Y)
            local l = v:K2_GetActorLocation()
            -- Contato lento (abaixo do limite de atropelamento): o carro empurrava o capsule e a
            -- física o jogava no capô/teto (verificado ao vivo; CanCharacterStepUpOn já é ECB_No).
            -- Empurrão lateral suave, sem dano.
            if s > 60 and s * 0.036 < CONFIG.RunOverMinKmh then
                if math.abs(p.Z - l.Z) < CONFIG.RunOverMaxDz then
                    local fx0, fy0 = vel.X / s, vel.Y / s
                    local rx0, ry0 = p.X - l.X, p.Y - l.Y
                    local along0 = rx0 * fx0 + ry0 * fy0
                    local lat0 = rx0 * fy0 - ry0 * fx0
                    if along0 > 0 and along0 < CONFIG.CarFrontOffset + 120 and math.abs(lat0) < CONFIG.RunOverHalfWidth then
                        local sd = (lat0 >= 0) and 1 or -1
                        player:LaunchCharacter({ X = fy0 * sd * 500, Y = -fx0 * sd * 500, Z = 150 }, true, true)
                        if va then S.runOverVeh[va] = t - CONFIG.RunOverSameVehicleSec + 1 end
                    end
                end
                return false
            end
            if s * 0.036 < CONFIG.RunOverMinKmh then return false end
            if math.abs(p.Z - l.Z) > CONFIG.RunOverMaxDz then return false end
            local fx, fy = vel.X / s, vel.Y / s
            local rx, ry = p.X - l.X, p.Y - l.Y
            local along = rx * fx + ry * fy
            local lateral = math.abs(rx * fy - ry * fx)
            -- Entre a traseira do trecho percorrido no passo e a frente do carro (+folga).
            local hit = lateral < CONFIG.RunOverHalfWidth and along > -s * dt
                and along < CONFIG.CarFrontOffset + 80 + s * CONFIG.RunOverLeadSec
            -- Lado em que o jogador está em relação ao eixo do carro (+1 / -1).
            local sideSign = ((rx * fy - ry * fx) >= 0) and 1 or -1
            return hit, s, fx, fy, sideSign
        end)
        if ok and hit then
            S.runOverAt = t
            local kmh = spd * 0.036
            local k = math.max(0, math.min(1, (kmh - CONFIG.RunOverMinKmh) / (CONFIG.RunOverFullKmh - CONFIG.RunOverMinKmh)))
            local hc = player.NeroHealthComponent
            local maxH = valid(hc) and hc:GetMaxHealth() or 100
            local amount = maxH * CONFIG.RunOverMaxDamageFraction * k * k + 0.5 -- batida leve dói pouco
            local okD, dealt, left = pcall(damagePlayer, player, amount, v, kmh >= CONFIG.RunOverLethalKmh)
            -- Empurrão controlado para o LADO do jogador em relação ao carro (um pouco para frente e
            -- para cima), para o carro passar em vez de levá-lo no capô/teto.
            local va = addrOf(v)
            if va then S.runOverVeh[va] = t end
            local sideX, sideY = dy * side, -dx * side
            local push = math.min(CONFIG.RunOverLaunchMax, 350 + spd * CONFIG.RunOverLaunchScale)
            pcall(function()
                player:LaunchCharacter({ X = sideX * push, Y = sideY * push, Z = CONFIG.RunOverLaunchUp }, true, true)
            end)
            -- Carro do tráfego que atingiu: para (não fica empurrando nem esmagando o capsule).
            for _, car in ipairs(S.cars) do
                if car.phase == "driving" and sameObj(car.vehicle, v) then setLimit(car, v, 1); car.blockedSince = t end
            end
            S.safeHoldUntil = t + 3 -- durante o empurrão a posição não é "segura"
            local m = resolve(CONFIG.RunOverMontage)
            if m then pcall(function() player:PlayAnimMontage(m, 1.0, FName("None")) end) end
            log(string.format("jogador atropelado por %s a %.0f km/h: dano %.1f, vida %s", tostring(nameOf(v)), kmh,
                okD and dealt or -1, tostring(okD and left)))
            emitBus("player_hit_by_vehicle", { vehicle = v, speedKmh = kmh, damage = okD and dealt or 0,
                isTraffic = hasTag(v, CONFIG.VehicleTag), location = { X = p.X, Y = p.Y, Z = p.Z } })
            return
        end
    end
end

---------------------------------------------------------------------------
-- Rede de segurança do jogador
---------------------------------------------------------------------------
-- MovementMode: 0 None, 1 Walking, 2 NavWalking, 3 Falling, 4 Swimming, 5 Flying, 6 Custom.
local function safetyNet(t)
    if not CONFIG.SafetyNetEnabled then return end
    local player = UEHelpers.GetPlayer()
    if not alive(player) then return end
    -- Menu aberto: o jogo ignora input de propósito; não é pose travada.
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local okM, open = pcall(menu.IsOpen)
        if okM and open then
            S.noneSince, S.fallSince, S.attachSince = nil, nil, nil
            return
        end
    end
    -- Morto: o jogo cuida da morte/respawn (UH13HealthComponent:IsAlive; ver dump do jogo).
    local hc = player.NeroHealthComponent
    if valid(hc) then
        local okA, isAlive = pcall(function() return hc:IsAlive() end)
        if okA and isAlive == false then
            S.noneSince, S.fallSince, S.attachSince = nil, nil, nil
            return
        end
    end
    -- Cinemática de verdade isenta; input bloqueado NÃO isenta para sempre (teto duro abaixo).
    local inputReason = cinematicReason()
    if inputReason == "cinemática" or inputReason == "sequência tocando" then
        S.noneSince, S.fallSince, S.attachSince = nil, nil, nil
        return
    end
    -- Sentado de verdade (o jogo confirma o jogador no veículo): isento. Preso por attach sem
    -- essa confirmação = entrada/saída em andamento: carência curta, nunca isenção eterna.
    local attach = nil
    pcall(function() attach = player:GetAttachParentActor() end)
    if valid(attach) then
        local seated = false
        pcall(function() seated = attach:IsPlayerInVehicle() == true end)
        if seated then
            S.noneSince, S.fallSince, S.attachSince = nil, nil, nil
            return
        end
        S.attachSince = S.attachSince or t
        if t - S.attachSince < CONFIG.SafetyNetAttachGraceSec then
            S.noneSince, S.fallSince = nil, nil
            return
        end
    else
        S.attachSince = nil
    end
    local cm = player.CharacterMovement
    if not valid(cm) then return end
    local mode = cm.MovementMode
    local l = player:K2_GetActorLocation()
    if mode == 1 or mode == 2 then
        S.noneSince, S.fallSince = nil, nil
        if (not S.safeHoldUntil or t >= S.safeHoldUntil) and (not S.safeAt or t - S.safeAt >= CONFIG.SafeSampleSec) then
            S.safeLoc, S.safeRot, S.safeAt = { X = l.X, Y = l.Y, Z = l.Z }, player:K2_GetActorRotation(), t
        end
        return
    end
    local why = nil
    if mode == 0 then
        S.noneSince = S.noneSince or t
        -- Input bloqueado (não cinemática) usa o teto duro; sem input bloqueado, o limite normal.
        local limit = inputReason and CONFIG.SafetyNetHardNoneSec or CONFIG.StuckNoneSec
        if t - S.noneSince > limit then why = "MovementMode None" end
    else
        S.noneSince = nil
    end
    if mode == 3 then
        S.fallSince = S.fallSince or t
        if t - S.fallSince > CONFIG.FallingTooLongSec and S.safeLoc and l.Z < S.safeLoc.Z - CONFIG.FallingBelowSafe then
            why = "caindo sem chão"
        end
    else
        S.fallSince = nil
    end
    if why then
        -- Resgate: limpa a pose ANTES de mexer no movimento. O saque do MCC toca uma animação de
        -- nó único que desliga o ABP e deixa o jogador em T-pose; StopAnimMontage + AnimationMode
        -- 0 (AnimationBlueprint) devolvem a pose. Só chama SetAnimationMode se não estiver em 0.
        pcall(function() player:StopAnimMontage(nil) end)
        local mesh = nil
        pcall(function() mesh = player.Mesh end)
        if valid(mesh) then
            local animMode = nil
            pcall(function() animMode = mesh.AnimationMode end)
            if type(animMode) ~= "number" or animMode ~= 0 then
                pcall(function() mesh:SetAnimationMode(0, false) end)
            end
        end
        -- Teleporta só com CONFIG.SafetyNetTeleport e posição segura; sem ela, resgata no lugar.
        local sl = CONFIG.SafetyNetTeleport and S.safeLoc or nil
        if sl then
            pcall(function()
                player:K2_TeleportTo({ X = sl.X, Y = sl.Y, Z = sl.Z + 50 }, S.safeRot or player:K2_GetActorRotation())
            end)
        end
        pcall(function() cm:SetMovementMode(1, 0) end)
        S.noneSince, S.fallSince, S.attachSince = nil, nil, nil
        if sl then
            log(string.format("rede de segurança (%s): pose restaurada, jogador de volta a %.0f %.0f %.0f", why, sl.X, sl.Y, sl.Z))
            emitBus("player_rescued", { reason = why, location = { X = sl.X, Y = sl.Y, Z = sl.Z } })
        else
            log(string.format("rede de segurança (%s): pose restaurada e Walking no lugar", why))
            emitBus("player_rescued", { reason = why })
        end
    end
end

-- Loop de obstáculos: só carros em "driving". Revalida tudo com prepare() a cada passo.
local function obstacleTick()
    local world = UEHelpers.GetWorld()
    if not valid(world) then return end
    local gs = UEHelpers.GetGameplayStatics()
    -- Pausa não avança o relógio do loop (senão ré, buzina e lock do trecho expirariam com o
    -- jogo parado). O tick de 1 s já compensa t0/movedAt da pausa.
    if valid(gs) and gs:IsGamePaused(world) then return end
    if not alive(UEHelpers.GetPlayer()) then return end
    S.obsClock = (S.obsClock or 0) + CONFIG.ObstacleIntervalMs / 1000
    -- A rede de segurança vale sempre, com o tráfego ligado ou não.
    local okN, errN = pcall(safetyNet, S.obsClock)
    if not okN then log("ERRO na rede de segurança: " .. tostring(errN)) end
    if not S.enabled then return end
    if not prepare() then return end
    local t = S.obsClock
    local okR, errR = pcall(checkRunOver, t)
    if not okR then log("ERRO em atropelamento: " .. tostring(errR)) end
    local any = false
    for _, car in ipairs(S.cars) do if car.phase == "driving" then any = true break end end
    if not any then return end
    local obstacles = obstacleList()
    -- Passagem alternada: decide antes de cada carro reagir (o limite de cruzeiro já considera
    -- a espera) e aplica depois (a espera vence a reação a obstáculos).
    local okP, errP = pcall(narrowPrepare, t)
    if not okP then log("ERRO no trecho estreito: " .. tostring(errP)) end
    for _, car in ipairs(S.cars) do
        if car.phase == "driving" and car.vehicle ~= nil then
            local ok, err = pcall(reactToObstacle, car, obstacles, t)
            if not ok then log("ERRO em obstáculo: " .. tostring(err)) end
        end
    end
    local okA, errA = pcall(narrowApply, t)
    if not okA then log("ERRO ao aplicar trecho estreito: " .. tostring(errA)) end
end

local function safeObstacleTick()
    local ok, err = pcall(obstacleTick)
    if not ok then log("ERRO no loop de obstáculos: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- API, teclas e loop
---------------------------------------------------------------------------
-- Solta o carro do controle do tráfego (o mod para de dirigi-lo, de trocar a rota e de
-- destruí-lo enquanto o jogador está nele ou perto). Devolve true se o carro era do tráfego.
-- Chamada pelo MafiaCarTheft no início do roubo, no game thread.
local function releaseVehicle(vehicle)
    local a = addrOf(vehicle)
    if not a then return false end
    local ok, found = pcall(function()
        if not prepare() then return false end
        for _, car in ipairs(S.cars) do
            if car.vehicle ~= nil and addrOf(car.vehicle) == a then
                releaseCar(car, "ReleaseVehicle")
                return true
            end
        end
        return false
    end)
    if not ok then log("ERRO em ReleaseVehicle: " .. tostring(found)); return false end
    return found == true
end

---------------------------------------------------------------------------
-- API de rotas custom: registro, validação e prova de 1 carro
---------------------------------------------------------------------------
local function customRoutesInfo()
    local out = {}
    local function add(def)
        if type(def) ~= "table" or type(def.id) ~= "string" then return end
        local length, why = validateRoutePoints(def.points)
        out[#out + 1] = {
            id = def.id, length = length or 0, reason = why,
            speed = tonumber(def.speed) or CONFIG.CustomRouteSpeed,
            probation = def.probation == true,
            blacklisted = S.badRoutes["custom:" .. def.id] == true,
            holder = S.routeHolders[def.id] ~= nil,
        }
    end
    for _, def in ipairs(CONFIG.CustomRoutes or {}) do add(def) end
    for _, def in ipairs(S.runtimeRoutes or {}) do add(def) end
    return out
end

local function addCustomRoute(def)
    if type(def) ~= "table" or type(def.id) ~= "string" or def.id == "" then
        return false, "definição inválida"
    end
    local length, why = validateRoutePoints(def.points)
    if not length then return false, why end
    def.points, def.length = copyPoints(def.points), length
    S.runtimeRoutes = S.runtimeRoutes or {}
    local replaced = false
    for i, r in ipairs(S.runtimeRoutes) do
        if r.id == def.id then S.runtimeRoutes[i] = def; replaced = true break end
    end
    if not replaced then S.runtimeRoutes[#S.runtimeRoutes + 1] = def end
    local roadName = "custom:" .. def.id
    S.badRoutes[roadName], S.routeTested[roadName], S.testingRoutes[roadName] = nil, nil, nil
    S.samples[roadName] = nil
    -- Carro em cima da rota antiga: para antes de trocar o holder (não fica ponteiro solto).
    for _, car in ipairs(S.cars) do
        if car.route and car.route.customId == def.id and car.phase == "driving" then
            pcall(stopAndAbandon, car, "rota custom alterada")
        end
    end
    local rec = S.routeHolders[def.id]
    if rec and valid(rec.holder) then pcall(function() rec.holder:K2_DestroyActor() end) end
    S.routeHolders[def.id] = nil
    S.roadsAt = -math.huge -- refresh já no próximo tick
    log(string.format("rota custom %s registrada (%.0f m, %d pontos)", def.id, length / 100, #def.points))
    return true, length
end

local function removeCustomRoute(id)
    local removed = false
    for i = #(S.runtimeRoutes or {}), 1, -1 do
        if S.runtimeRoutes[i].id == id then table.remove(S.runtimeRoutes, i); removed = true end
    end
    if not removed then return false, "rota não encontrada" end
    for _, car in ipairs(S.cars) do
        if car.route and car.route.customId == id and car.phase == "driving" then
            pcall(stopAndAbandon, car, "rota custom removida")
        end
    end
    local rec = S.routeHolders[id]
    if rec and valid(rec.holder) then pcall(function() rec.holder:K2_DestroyActor() end) end
    S.routeHolders[id] = nil
    local roadName = "custom:" .. id
    S.badRoutes[roadName], S.routeTested[roadName], S.testingRoutes[roadName] = nil, nil, nil
    S.samples[roadName] = nil
    S.roadsAt = -math.huge
    log("rota custom " .. id .. " removida")
    return true
end

-- Prova com 1 carro: escolhe um sample fora do corredor estreito e da vista, cria o carro
-- escondido (as fases normais do tick sentam o motorista e dirigem) e devolve o estado inicial.
-- index opcional: sample inicial (diagnóstico de trecho bloqueado).
local function testSpawnOnRoute(id, index)
    if not prepare() then return false, "sem mundo" end
    local route
    for _, e in ipairs(S.roads) do
        if e.kind == "custom" and e.customId == id then route = e break end
    end
    if not route then return false, "rota não registrada (refresh ainda não rodou?)" end
    if not routeValid(route) then return false, "rota inválida" end
    local player = UEHelpers.GetPlayer()
    if not alive(player) then return false, "sem jogador" end
    local pl = player:K2_GetActorLocation()
    local camLoc, camFwd = camera()
    local pts = splineSamples(route)
    local function choosePoint(strict)
        -- Teste: começa no primeiro sample da rota (d=0) para percorrer o trecho inteiro. O
        -- carro nasce escondido; câmera e distância do jogador não são critério. Corredor
        -- estreito, outros carros e objetivos continuam valendo (com um relaxamento no fim).
        if index ~= nil then
            local p = pts[index]
            if p and not narrowZoneAt(p, CONFIG.NarrowSpawnBuffer) then return p end
            return nil
        end
        for _, p in ipairs(pts) do
            local ok = not narrowZoneAt(p, CONFIG.NarrowSpawnBuffer)
            if strict then ok = ok and farFromOtherCars(p) and not nearObjective(p) end
            if ok then return p end
        end
        return nil
    end
    local best = choosePoint(true) or choosePoint(false)
    if not best then return false, "sem ponto fora do corredor/da vista" end
    local rot = route.spline:GetRotationAtDistanceAlongSpline(best.d, 1)
    local right = math.rad(rot.Yaw + 90)
    local lane = route.laneOffset or (route.twoWay and (CONFIG.LaneOffset or 0) or 0)
    local loc = {
        X = best.X + math.cos(right) * lane,
        Y = best.Y + math.sin(right) * lane,
        Z = best.Z + CONFIG.SpawnHeightOffset,
    }
    local sp = spawnSpawner(pick(CONFIG.VehicleSpawners), loc, { Pitch = 0, Yaw = rot.Yaw, Roll = 0 })
    if not sp then return false, "spawner falhou" end
    local car = { route = route, phase = "spawning", t0 = now(), spawnLoc = loc, testRoute = id, createdAt = now() }
    if route.probation and route.roadName then S.testingRoutes[route.roadName] = true end
    track(car, "vehSpawner", sp)
    S.cars[#S.cars + 1] = car
    log(string.format("teste de rota %s: carro a %.0f m do jogador", id, dist2(loc, pl) / 100))
    return true, { loc = loc, distanceFromPlayer = dist2(loc, pl) }
end

-- API no estado Lua compartilhado (MafiaFreeRide). Fora dele, use as tags de ator.
-- Cópia dos pontos amostrados das ruas (contrato Fatia A, notes/jobs.md): array de
-- {X=,Y=,Z=} em cm, números puros, nunca UObject. {} se ainda não há amostras (cache por mapa,
-- preenchido pelo spawn; esvaziado na troca de mundo). Seguro em callback do barramento.
local function getRoadSamples()
    local out = {}
    for _, pts in pairs(S.samples or {}) do
        if type(pts) == "table" then
            for _, p in ipairs(pts) do
                local x, y, z = tonumber(p.X), tonumber(p.Y), tonumber(p.Z)
                if x and y and z then out[#out + 1] = { X = x, Y = y, Z = z } end
            end
        end
    end
    return out
end

_G.MafiaTraffic = {
    GetRoadSamples = getRoadSamples,
    TaxiChance = function() return CONFIG.TaxiChance end, -- diagnóstico (número)
    ReleaseVehicle = releaseVehicle,
    -- Proteção de veículo usado pelo jogador (ver bloco "Proteção de veículos"). Idempotente,
    -- renova o prazo; seguro em nil/inválido; sobrevive à recarga no mesmo estado Lua.
    ProtectVehicle = protectVehicle,
    IsProtectedVehicle = isProtectedVehicle,
    -- Diagnóstico (somente leitura, sem tocar em UObject): proteções vigentes e carros
    -- protegidos à espera de readoção/recriação depois de uma troca de mundo.
    ProtectedInfo = function()
        local t = now()
        local out = { protected = {}, pending = {} }
        for _, rec in pairs(S.protected) do
            if type(rec) == "table" and type(rec.expiresAt) == "number" and rec.expiresAt > t then
                out.protected[#out.protected + 1] = { name = rec.name, remaining = rec.expiresAt - t }
            end
        end
        for _, r in ipairs(S.pendingRespawn or {}) do
            out.pending[#out.pending + 1] = {
                name = r.name, remaining = (r.expiresAt or 0) - t,
                loc = r.loc, classPath = r.classPath, tries = r.tries or 0,
            }
        end
        return out
    end,
    -- Best effort/experimental: desliga o BP_LifetimeComponent_LivingWorldSpline do carro
    -- (CONFIG.DetachNativeLifetime, padrão false). Chamado pelo MafiaCarTheft ao entrar.
    DetachNativeLifetime = detachNativeLifetime,
    IsTrafficVehicle = function(a) return hasTag(a, CONFIG.VehicleTag) end,
    IsTrafficDriver = function(a) return hasTag(a, CONFIG.DriverTag) end,
    ClearAll = function()
        local ok, err = pcall(function() if prepare() then clearAll("API") else S.cars = {} end end)
        if not ok then log("ERRO em ClearAll: " .. tostring(err)) end
    end,
    SetEnabled = function(on) setUserEnabled(on) end,
    SetDensity = function(n) setDensity(n) end,
    SetMissions = function(on) setMissions(on) end,
    State = S,
    Config = CONFIG,
    -- Rotas custom (seção 12 das notas): registro em runtime, diagnóstico e prova de 1 carro.
    CustomRoutesInfo = customRoutesInfo,
    AddCustomRoute = addCustomRoute,
    RemoveCustomRoute = removeCustomRoute,
    NavPathPoints = navPathPoints,
    RouteCheck = function(id)
        for _, def in ipairs(routeDefs()) do
            if def.id == id then
                return true, { length = def.length, speed = def.speed, points = #def.points }
            end
        end
        return false, "rota não encontrada ou reprovada"
    end,
    TestSpawnOnRoute = testSpawnOnRoute,
    Tick = safeTick,
    ObstacleTick = safeObstacleTick,
    -- Diagnóstico (somente leitura): zona estreita de um ponto {X,Y,Z} e malha de ruas atual.
    NarrowAt = function(p)
        local z = type(p) == "table" and narrowZoneAt(p, 0) or nil
        return z and z.name or nil
    end,
    NarrowZones = function() return S.narrowZones end,
    NarrowLock = function(name)
        local st = S.narrowLocks[name]
        return st and { dir = st.dir, since = st.since } or nil
    end,
    RoadsInfo = function()
        -- Largura/sentido/faixa por rota (auditoria P1-7): largura nil = sem clearance legível
        -- (rota de mão única por política), twoWay só existe com largura conhecida >= mínimo.
        local out = {}
        for i, e in ipairs(S.roads) do
            out[#out + 1] = { i = i, kind = e.kind, name = e.roadName, probation = e.probation == true,
                width = e.width, clearanceKnown = e.clearanceKnown == true,
                minRight = e.minRight, minLeft = e.minLeft,
                twoWay = e.twoWay == true, oneWay = e.twoWay ~= true,
                laneOffset = e.laneOffset }
        end
        return out
    end,
    -- Diagnóstico da recuperação (somente leitura): por carro em "driving", o tempo parado, a
    -- fase da ré, tentativas, último resultado e velocidade real. prepare() revalida os atores
    -- antes de tocar em qualquer um, como nas outras APIs de teste.
    StuckInfo = function()
        local ok, res = pcall(function()
            if not prepare() then return {} end
            local out, t = {}, S.obsClock or 0
            for _, car in ipairs(S.cars) do
                if car.phase == "driving" then
                    local rec = {
                        vehicle = car.vehicleName,
                        reversing = car.reversing == true,
                        reversePhase = car.reversePhase,
                        tries = car.reverseTries or 0,
                        lastResult = car.lastReverseResult,
                        moved = car.reverseMoved,
                        stuckFor = car.stuckSince and (t - car.stuckSince) or nil,
                        gaveUp = car.stuckGaveUp == true,
                        narrowHold = car.narrowHold == true,
                        inNarrow = car.inNarrow == true,
                        blockedBy = car.reverseBlockedBy,
                    }
                    if alive(car.vehicle) then
                        local okV, vel = pcall(function() return car.vehicle:GetVelocity() end)
                        if okV and vel then
                            rec.speed = math.sqrt(vel.X * vel.X + vel.Y * vel.Y)
                        end
                    end
                    out[#out + 1] = rec
                end
            end
            return out
        end)
        return ok and res or {}
    end,
    -- Fuga: o carro gerenciado com este veículo acelera para longe por FleeDurationSec. Devolve
    -- true se aceitou (carro do tráfego, andando, com motorista vivo).
    FleeVehicle = function(vehicle, threatLocation)
        local a = addrOf(vehicle)
        if not a then return false end
        local ok, res = pcall(function()
            if not prepare() then return false end
            for _, car in ipairs(S.cars) do
                if car.phase == "driving" and car.vehicle ~= nil and addrOf(car.vehicle) == a then
                    if driverDead(car) or not alive(car.vehicle) or isGarageVehicle(car.vehicle) then return false end
                    local v = car.vehicle
                    car.fleeUntil = (S.obsClock or 0) + CONFIG.FleeDurationSec
                    car.fleeFrom = threatLocation
                    -- Fuga desfaz espera/desvio e a ré em andamento (o carro vai embora em vez
                    -- de esperar o jogador; a chamada de FollowSplinePath abaixo já sobrescreve
                    -- a ré, mas o estado da recuperação tem de sair do caminho).
                    car.blockedSince, car.swerveUntil, car.swerveTries = nil, nil, nil
                    car.reversing, car.reversePhase = nil, nil
                    car.reverseUntil, car.reverseSettleUntil = nil, nil
                    car.recoverUntil, car.recoverSide, car.recoverObsAddr = nil, nil, nil
                    car.stuckSince = nil
                    -- A fuga pode assumir no meio da ré direta: solta freio/marcha antes de seguir.
                    pcall(function()
                        v:SetBrake(0); v:SetHandbrake(0); v:SetGear(1); v:SetSteering(0)
                    end)
                    pcall(function() v:SetPathTargetOffset(laneOf(car.route)) end)
                    pcall(function() v:SetAIStyle(CONFIG.FleeAIStyle) end)
                    pcall(function() v:SetAISpeedLimit(CONFIG.FleeSpeedLimit) end)
                    -- Sem o desvio nativo da IA (verificado ao vivo: com bAvoidObstacles o carro
                    -- em fuga contornava o jogador a 1,9 m). Rota de novo, sem desviar e podendo bater.
                    local r = car.route
                    if r and r.kind ~= "roadmap" and routeValid(r) then
                        pcall(function()
                            v:FollowSplinePath(r.spline, CONFIG.MovementEndType, false, true, false, r.opposite == true)
                        end)
                        car.fleeNoAvoid = true
                    end
                    car.obsLimit = nil
                    car.movedAt = now()
                    log("fuga: " .. tostring(car.vehicleName))
                    return true
                end
            end
            return false
        end)
        if not ok then log("ERRO em FleeVehicle: " .. tostring(res)); return false end
        return res == true
    end,
    -- Teste pela ponte: ponto de spawn que seria escolhido para o jogador com esta velocidade
    -- (só leitura: não cria nada). Devolve loc, kind ou nil.
    TestSpawnPoint = function(vel)
        local ok, r1, r2 = pcall(function()
            if not prepare() then return nil end
            local pl = UEHelpers.GetPlayer()
            if not alive(pl) then return nil end
            local camLoc, camFwd = camera()
            local route, loc = findSpawnPoint(pl:K2_GetActorLocation(), camLoc, camFwd, vel)
            return loc, route and route.kind
        end)
        if ok then return r1, r2 end
        return nil
    end,
    -- Funções PURAS (sem UObject) para tests/drive_logic.lua, rodável pela ponte com dofile.
    -- Nenhuma delas toca ator; os testes não devem criar loop (o arquivo roda uma vez).
    _test = {
        desiredSpeedForGap = desiredSpeedForGap,
        classifyObstacle = classifyObstacle,
        reverseTrigger = reverseTrigger,
        routeDirection = routeDirection,
        narrowPick = narrowPick,
        headlightsWanted = headlightsWanted,
    },
}

if not _G.TRAFFIC_TEST_MODE then
    -- Um loop só: cancela o do carregamento anterior. O callback também se cancela se outro
    -- carregamento tomou o lugar dele.
    if _G.TRAFFIC_loop then pcall(CancelDelayedAction, _G.TRAFFIC_loop) end
    local gen = {}
    _G.TRAFFIC_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.TRAFFIC_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.TRAFFIC_loop = handle
    -- Loop de obstáculos, mesma regra de substituição na recarga.
    if _G.TRAFFIC_obsLoop then pcall(CancelDelayedAction, _G.TRAFFIC_obsLoop) end
    local obsHandle
    obsHandle = LoopInGameThreadWithDelay(CONFIG.ObstacleIntervalMs, function()
        if _G.TRAFFIC_loopGen ~= gen then
            if obsHandle then pcall(CancelDelayedAction, obsHandle) end
            return true
        end
        safeObstacleTick()
        return false
    end)
    _G.TRAFFIC_obsLoop = obsHandle
end

log("carregado (liga/desliga e densidade pelo menu F12)" .. (_G.TRAFFIC_TEST_MODE and " (modo de teste: sem teclas nem loop)" or ""))
