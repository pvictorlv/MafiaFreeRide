-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaPolice/Scripts/main.lua. Não editar.
-- MafiaPolice: nível de procurado (0..3) e perseguição pelos Carabinieri.
--
-- Como funciona (evidências, offsets e o que é suposição em notes/police.md):
--   * Crimes chegam pelo barramento _G.MFR (civilian_killed, shots_fired, car_stolen) e por
--     mortes dos próprios policiais do mod (cop_killed). `civilian_threatened` (arma apontada)
--     deixou de contar como crime: o evento continua existindo para medo/voz, mas não sobe o
--     procurado.
--     Cada crime soma "calor" (heat) só se tiver testemunha: civil vivo no raio do crime
--     ou policial do mod vendo o jogador (este pesa o dobro). Sem testemunha, não conta.
--   * Nível = maior degrau de CONFIG.LevelThresholds que o calor alcança (0..3).
--   * Visão: percepção da IA do jogo (AIPerceptionComponent:GetCurrentlyPerceivedActors com
--     AISense_Sight) de cada policial do mod, a pé ou na viatura, mais contato a curta distância;
--     quem viu há menos de SeenMemorySec mantém o "visto".
--   * Fuga: ao perder contato, um círculo de busca em volta da última posição conhecida (raio pelo
--     nível). Os policiais vão até lá e procuram. Dentro do círculo o nível não cai; fora dele e
--     sem ser visto por EscapeSeconds[nível], cai um degrau. Ser visto recentraliza o círculo.
--   * Resposta: Carabinieri a pé nascem fora da vista, atrás do jogador (no rastro que ele
--     deixou), pelos spawners do jogo (BP_Spawner_Char_Guarda_*), recebem a facção Carabinieri
--     e ficam cientes do jogador (UNeroAIFunctionLibrary.SetFactionOfAgent /
--     SetAgentToFullyAwareForTarget). Daí em diante quem luta é a IA de combate do jogo.
--   * Viaturas (nível 2+): BP_Spawner_Vehicle_DufortCamionette_Police com 2 policiais sentados.
--     O jogo não tem "seguir ator" para carros (só FollowSplinePath / FollowRoadmap). Fallback:
--     o mod mantém um USplineComponent próprio (num ator vazio na origem) com o RASTRO do
--     jogador (pontos por onde ele passou, logo dirigíveis) + a posição prevista dele, e
--     refaz o FollowSplinePath a cada CONFIG.CarRepathSec. Perto do jogador a pé, a viatura
--     para e a equipe desce e vira policial a pé.
--   * Nível 0 (fuga, morte do jogador, desligar): os policiais param (brain pause) e são
--     destruídos fora da vista. Desligar ou sair do modo permitido remove tudo na hora.
--   * Todo ator do mod tem a tag de ator "MafiaPolice". Recarga num estado Lua novo (o UE4SS
--     recarrega o MafiaFreeRide inteiro a cada build): no 1º tick com mundo, GetAllActorsWithTag
--     acha os órfãos da carga anterior e os destrói. Recarga por dofile no mesmo estado herda o
--     estado (nada fica órfão).
--   * Objetos guardados só são tocados se o endereço está no conjunto vivo do tick
--     (GetAllActorsWithTag, sem FindAllOf) e o nome bate.
--   * Missões: CONFIG.ActiveInMissions = false por padrão (ver notes/police.md).
--   * O indicador persistente é UMG. Com o MafiaUI, o TrespassHUDWindow nativo (banner de
--     evento, fade em 4,5 s) alerta quando nível/estado muda; sem ele, nada muda.
--
-- Liga/desliga e opções: menu F12 do MafiaFreeRide (config.ini, seção police: enabled, missions,
-- hud, native_alert).
-- Teste pela ponte: _G.POLICE_TEST_MODE = true antes do dofile (sem tecla nem loop; Tick()
-- roda um passo; logs também em _G.POLICE_logbuf). API em _G.MafiaPolice.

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

-- Acesso ao mundo/jogador sem varredura de objetos. O UEHelpers original faz
-- FindAllOf("PlayerController") a cada GetPlayer/GetWorld (crash 18:46); o MafiaFreeRide corrige a
-- tabela, mas o módulo também roda em outros estados (ponte a..h, mod avulso). Mesmo caminho do
-- MafiaFreeRide (verificado lá): GameEngine.GameViewport.World + GameplayStatics(world, 0).
-- UEHelpers.GetEngine só usa FindFirstOf("Engine") quando o cache dele está inválido.
local function okObj(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end
local function safeWorld()
    local engine = UEHelpers.GetEngine()
    if not okObj(engine) then return nil end
    local vp = engine.GameViewport
    if not okObj(vp) then return nil end
    local w = vp.World
    if okObj(w) then return w end
    return nil
end
local GS = {
    GetGameplayStatics = function() return UEHelpers.GetGameplayStatics() end,
    GetWorld = function() return safeWorld() end,
    GetPlayerController = function()
        local w = safeWorld(); if not w then return nil end
        local pc = UEHelpers.GetGameplayStatics():GetPlayerController(w, 0)
        if okObj(pc) then return pc end
        return nil
    end,
    GetPlayer = function()
        local w = safeWorld(); if not w then return nil end
        local p = UEHelpers.GetGameplayStatics():GetPlayerPawn(w, 0)
        if okObj(p) then return p end
        return nil
    end,
}

local CONFIG = {
    ModuleId = "police",              -- seção do config.ini (menu F12); os valores daqui são o padrão
    StartEnabled = true,

    -- Onde vale. Modo lido de UH13MissionSubsystem:GetProgressionMode() (só leitura).
    ActiveInFreeRide = true,
    ActiveInMissions = false,           -- polícia hostil em missão pode quebrar sequências roteirizadas
    FreeRideTagMatch = "freeride",

    UpdateIntervalMs = 500,

    -- Nível de procurado.
    MaxLevel = 3,
    LevelThresholds = { 10, 50, 110 },  -- calor mínimo dos níveis 1, 2, 3
    MaxHeat = 160,
    -- Denúncia com atraso (estilo GTA): o crime soma calor na hora, mas a polícia só é avisada
    -- depois. Com testemunha civil, a denúncia amadurece em ReportDelaySec; um policial do mod
    -- que viu o crime avisa pelo rádio em CopReportDelaySec. Sem testemunha mas com calor
    -- (cop_killed/vehicle_exploded), a denúncia é anônima e também atrasa. Ao amadurecer, a
    -- LKP é o local do crime; os primeiros carros só saem depois de DispatchDelaySec.
    ReportDelaySec = 5,
    CopReportDelaySec = 0.5,
    DispatchDelaySec = 1.5,
    MaxPendingReports = 8,             -- teto da fila; a denúncia mais antiga sai
    DispatchToast = T("CENTRAL: Carabinieri a caminho", "DISPATCH: Carabinieri en route"),
    -- Despacho (menu F12): preset dos dois atrasos. report_delay/dispatch_delay do config.ini
    -- vencem o preset (ajuste fino sem F12).
    DispatchSpeed = "normal",
    DispatchSpeedPresets = {
        rapido = { report = 3, dispatch = 1 },
        normal = { report = 5, dispatch = 1.5 },
        lento  = { report = 7, dispatch = 3 },
    },
    -- Crimes: heat = calor com testemunha civil; unwitnessed = fator sem testemunha (0 = não conta);
    -- radius = raio (cm) em que um civil vivo conta como testemunha; cooldown = s entre dois do mesmo tipo.
    Crimes = {
        civilian_killed     = { heat = 45, unwitnessed = 0,   radius = 4000, cooldown = 0 },
        -- Tiro do jogador é ouvido mesmo sem civil por perto (denúncia anônima): sem isto, um
        -- tiroteio sem testemunhas somava +0 e o nível não subia (ver log de 11:23-11:25).
        shots_fired         = { heat = 12, unwitnessed = 0.5, radius = 3500, cooldown = 3 },
        car_stolen          = { heat = 20, unwitnessed = 0,   radius = 3000, cooldown = 2 },
        -- civilian_threatened NÃO é mais crime (decisão do usuário, 2026-11-27): apontar a arma
        -- não chama a polícia. O evento continua no barramento para medo/voz do MCC.
        cop_killed          = { heat = 50, unwitnessed = 0.5, radius = 4000, cooldown = 0 },
        -- MafiaVehicleDamage: só com byPlayer == true (ver reportCrime). Cooldown curto: uma cadeia
        -- de explosões conta como um crime só.
        vehicle_exploded    = { heat = 35, unwitnessed = 0.3, radius = 4000, cooldown = 8 },
        -- MafiaEconomy, venda suspeita no desmanche: crime leve, só com policial por perto (x2) ou
        -- denúncia (FenceTipChance, x1). Venda legal não conta (ver reportCrime).
        vehicle_sold        = { heat = 8,  unwitnessed = 0,   radius = 5000, cooldown = 30 },
        -- MafiaJobs (contrato Fatia A, notes/jobs.md): carga ilegal vista. Só conta com policial do
        -- mod vendo o jogador ou a menos de radius do local (sem policial: nada). Calor = um degrau
        -- de nível (I->II: limiares 10/50), sem o multiplicador de testemunha policial.
        contraband_seen     = { heat = 40, unwitnessed = 0,   radius = 4000, cooldown = 20, copOnly = true },
        -- MafiaJobs: passageiro/carga é um foragido. Sempre conta (denúncia anônima se ninguém
        -- viu) e leva ao nível I (limiar 10).
        harboring_fugitive  = { heat = 10, unwitnessed = 1,   radius = 3000, cooldown = 30 },
        -- MafiaJobs: denúncia de contrabando a caminho (sorteio do próprio Jobs, uma vez por carga).
        -- Sempre conta como denúncia e leva ao nível I; com policiais em cena, contraband_seen
        -- passa a valer. Sem isto o contrabando nunca tinha risco no nível 0.
        contraband_tip      = { heat = 10, unwitnessed = 1,   radius = 3000, cooldown = 60 },
        -- MafiaEvents: o jogador entrou no assalto (caminho "Later"). Só conta com testemunha.
        robbery             = { heat = 15, unwitnessed = 0,   radius = 4000, cooldown = 10 },
    },
    FenceTipChance = 0.15,
    -- Policial do mod que vê o jogador conta como testemunha e multiplica o calor.
    CopWitnessMultiplier = 2,
    -- Dificuldade (menu F12): multiplicador do calor de cada crime.
    Difficulty = "normal",
    DifficultyHeat = { baixa = 0.6, normal = 1.0, alta = 1.6 },

    -- Visão. "Visto" = algum policial do mod percebe o jogador agora ou percebeu há menos de
    -- SeenMemorySec. Percepção = a da IA do jogo (AIPerceptionComponent, sentido de visão:
    -- GetCurrentlyPerceivedActors), mais contato (policial vivo colado no jogador) e, como reserva,
    -- linha de visão geométrica só a curta distância.
    SightCheckSec = 1.0,
    SeenMemorySec = 3,
    SeenEventMinSec = 5,               -- intervalo mínimo entre dois player_seen_by_police
    ContactDistance = 800,              -- cm: policial ativo mais perto que isto = visto
    SightFallbackDistance = 2500,       -- cm: LineOfSightTo geométrico só até aqui
    CopSightDistance = 6000,            -- cm: teto da visão de policial a pé
    CarSightDistance = 9000,            -- cm: teto da visão da equipe dentro da viatura
    RadioSec = 6,                       -- com o jogador visto, os outros policiais recebem a posição

    -- Área de busca. Ao perder contato, um círculo em volta da última posição conhecida (LKP).
    -- Dentro dele os policiais procuram e o nível não cai. Fora dele e sem ser visto por
    -- EscapeSeconds[nível], cai um nível. Ser visto de novo recentraliza o círculo.
    SearchRadius = { 6000, 9000, 13000 },  -- cm, por nível
    SearchGrowPerSec = 60,              -- cm/s: o círculo cresce devagar sem contato...
    SearchMaxGrow = 1.5,                -- ...até esta fração do raio do nível
    EscapeSeconds = { 10, 15, 20 },     -- fora do círculo e sem ser visto (nível 1, 2, 3)
    SearchRetargetSec = 12,             -- policial a pé sem ver o jogador: novo ponto de busca
    SearchPointSpread = 0.6,            -- pontos de busca a até esta fração do raio, em volta da LKP
    InvestigateRadius = 2500,           -- cm: nível 1 investiga só em volta da cena (LKP)
    EscalateDelaySec = 2,               -- nível 1 que vê o jogador: sobe para 2 depois disto
    VehicleSwitchShrink = 0.3,          -- troca de veículo sem ser visto: raio de busca -30% (1x)

    -- Resposta por nível (máximos simultâneos).
    Response = {
        -- Nível 1 investiga (não persegue): chega à LKP de viatura e a pé, sem hostilidade.
        [1] = { foot = 3, cars = 1 },
        [2] = { foot = 4, cars = 2 },
        [3] = { foot = 6, cars = 3 },
    },
    MaxCops = 14,                       -- teto total, inclui a equipe das viaturas
    MaxCars = 4,                        -- teto de viaturas ativas (o bloqueio conta)
    CrewPerCar = 2,
    SpawnCooldownSec = 2,
    SpawnTimeoutSec = 14,
    -- Presença (menu F12): preset de resposta/tetos/cadência. config.ini pode ajustar cada
    -- número por cima (foot_l1..3, cars_l1..3, max_cops, max_cars, spawn_cooldown).
    Presence = "normal",
    PresencePresets = {
        leve = {
            Response = { [1] = { foot = 2, cars = 1 }, [2] = { foot = 2, cars = 1 }, [3] = { foot = 4, cars = 2 } },
            MaxCops = 8, MaxCars = 3, SpawnCooldownSec = 4,
        },
        normal = {
            Response = { [1] = { foot = 3, cars = 1 }, [2] = { foot = 4, cars = 2 }, [3] = { foot = 6, cars = 3 } },
            MaxCops = 14, MaxCars = 4, SpawnCooldownSec = 2,
        },
        alta = {
            Response = { [1] = { foot = 4, cars = 2 }, [2] = { foot = 6, cars = 3 }, [3] = { foot = 8, cars = 4 } },
            MaxCops = 20, MaxCars = 5, SpawnCooldownSec = 1.5,
        },
    },
    -- Patrulhas ambientais (nível 0, só em free ride): presença sem hostilidade, com teto e
    -- tempo de vida. Ao subir o nível elas entram na resposta como policiais normais.
    Ambient = true,
    AmbientFoot = 3,
    AmbientIntervalSec = 10,
    AmbientLifetimeSec = 120,
    AmbientDespawnDistance = 12000,     -- cm: some fora da vista além disto e depois do tempo

    -- Distâncias (cm, horizontais). spawn_distance (F12) multiplica os quatro raios.
    FootSpawnMin = 3500, FootSpawnMax = 7000,
    CarSpawnMin = 9000, CarSpawnMax = 18000,
    SpawnDistance = "normal",
    SpawnDistanceScale = { perto = 0.75, normal = 1, longo = 1.35 },
    ViewConeCos = 0.35,                 -- dot(câmera, direção) acima disso = na vista
    InViewMinDistance = 16000,          -- na vista, só nasce além disto
    FootRelocateDistance = 20000,       -- policial a pé mais longe que isto, fora da vista, é trocado
    CarRelocateDistance = 30000,
    LeaveDespawnDistance = 2500,        -- ao fim da perseguição: some fora da vista além disto
    LeaveMaxSec = 60,                   -- ou fora da vista depois disto, a qualquer distância
    DeadBodyDespawnDistance = 4000,
    -- Viatura abandonada (equipe morta / sem motorista vivo): fica como cenário do crime, não
    -- some no tick seguinte. Só é removida se o jogador estiver fora, longe e depois do tempo.
    AbandonedCarDespawnDistance = 15000, -- cm (150 m): some só fora da vista além disto
    AbandonedCarDespawnSec = 300,        -- s (5 min) abandonada antes de poder sumir
    PlayerVehicleProtectSec = 600,       -- s de proteção no MafiaTraffic quando o jogador toma a viatura

    -- Rastro do jogador (base dos pontos de spawn e do caminho das viaturas).
    CrumbStep = 800,
    MaxCrumbs = 300,
    CopSpawnZOffset = 20,               -- em relação ao ponto do rastro (centro do capsule do jogador)
    CarSpawnZOffset = 0,

    -- Viaturas.
    CarAIStyle = 1,                     -- EVehicleAIStyle: 0 Casual, 1 Racing
    CarSpeedLimit = { [1] = 1800, [2] = 2200, [3] = 2800 }, -- cm/s por nível
    CarRepathSec = 1.5,
    CarPathMaxPoints = 60,
    CarPredictSec = 1.5,                -- ponto final = jogador + velocidade * isto
    CarArriveDistance = 2200,           -- jogador a pé mais perto que isto: equipe desce
    CarStuckSec = 8,
    CarDismountMaxSpeed = 150,          -- cm/s: a equipe só desce com a viatura quase parada
    CrewDismountTimeoutSec = 4,         -- saída animada; depois disso, ejeta quem ficou
    CarAvoidObstacles = true,
    CarCanHitObstacles = true,

    -- IA dos policiais a pé.
    CopFaction = 4,                     -- ENeroFaction: 4 Carabinieri (5 Bandits é a alternativa)
    CopKilledMaxDistance = 8000,        -- morte de policial só conta como crime com o jogador até aqui
    CopKilledIgnoreAfterDismountSec = 5,                 -- re-avisa a IA da posição do jogador (rádio) se não o vê
    CopChaseAcceptance = 400,
    BrainPauseTag = "MafiaPolice_Stand",

    -- Suborno (tecla B): só com policial do mod a até Radius, nível 1-2, sem o jogador visto.
    -- Custos e chances por nível; sucesso zera nível/calor e entra em cooldown; recusa dá calor
    -- e deixa o policial hostil. Nível 3 nunca aceita. O dinheiro sai do MafiaEconomy
    -- (GetMoney/TrySpend) ou do BPFL_Economy nativo, com leitura antes/depois e um débito só.
    Bribe = {
        Key = "B",
        Costs = { [1] = 50, [2] = 150 },
        Chances = { [1] = 0.85, [2] = 0.55 },
        MaxLevel = 2,
        Radius = 400,                  -- cm
        CooldownSec = 120,
        RefusalHeat = 15,
        PressCooldownSec = 1,
    },
    -- Bloqueio de rua (nível 3): viatura atravessada em ponto de rua 120-220 m à frente do
    -- jogador, fora da vista. Só uma por vez, cooldown 25 s, no máximo 2 viaturas no total.
    Blockade = {
        Level = 3,
        CooldownSec = 25,
        MinDistance = 12000,
        MaxDistance = 22000,
        AheadCos = 0.25,               -- ponto no cone à frente (dot com a direção de marcha)
        Toast = T("CERCO: bloqueio à frente", "CORDON: roadblock ahead"),
    },
    -- Interrogatório proxy (nível 1): o policial mais perto de uma testemunha viva caminha até
    -- ela, encara e toca uma animação curta; o MafiaUI mostra a fala por DurationSec. Sem WISO.
    Question = {
        CooldownSec = 20,
        WitnessRadius = 4000,          -- cm em volta da LKP para achar testemunha viva
        MaxWalk = 6000,                -- cm: só manda policial que está a até isto da testemunha
        TalkDistance = 250,            -- cm: chegou, para e encara
        DurationSec = 4,
        PanicChance = 0.5,             -- a testemunha pode entrar em pânico (MCC_API)
        Line = T("CARABINIERE: Diga o que viu.", "CARABINIERE: Tell me what you saw."),
        AnimAssets = {
            "/Game/Nero/Anims/Script/World/Montages/SharedMontages/Stand/PoliceObstruct/AM_Male_PoliceStandObstruct01Fidget.AM_Male_PoliceStandObstruct01Fidget",
            "/Game/Nero/Anims/Script/World/Montages/SharedMontages/Special/PacePolice/AM_Male_PacePolice_Pacing_male.AM_Male_PacePolice_Pacing_male",
        },
    },

    -- Atores.
    ActorTag = "MafiaPolice",
    PlayerVehicleTag = "MafiaPlayerVehicle", -- tag persistente: carro tomado pelo jogador
    CopSpawners = {
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Pistolero.BP_Spawner_Char_Guarda_Pistolero_C",
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Pistolero.BP_Spawner_Char_Guarda_Pistolero_C",
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Longgunner.BP_Spawner_Char_Guarda_Longgunner_C",
        "/Game/Nero/Core/Spawners/Characters/Guarda/BP_Spawner_Char_Guarda_Shotgunner.BP_Spawner_Char_Guarda_Shotgunner_C",
    },
    CarSpawners = {
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_DufortCamionette_Police.BP_Spawner_Vehicle_DufortCamionette_Police_C",
    },
    CivilianClass = "/Script/Nero.NeroCivilianCharacter",
    MissionSubsystemClass = "/Script/H13MissionSystem.H13MissionSubsystem",

    -- Indicador na tela (UMG montado em código), em duas camadas como a UI nativa: título
    -- branco 20px + nível na cor do estado, status 18px em cinza médio (hint). Fica acima
    -- dos avisos: o toast do MafiaUI entra em Y=200 e este bloco termina por volta de Y=167.
    -- Fonte/cores nativas via MafiaUI quando presente; sem ele, paleta nativa abaixo e a
    -- fonte padrão do TextBlock.
    Hud = true,
    HudTitle = T("PROCURADO", "WANTED"),
    HudUseStars = false,                -- true = ★/☆ antigos; false = I/II/III (fonte nativa tem)
    HudLevelText = { "", "I", "II", "III" },
    HudStarOn = "\u{2605}",             -- ★ (mantido para compatibilidade; ver HudUseStars)
    HudStarOff = "\u{2606}",            -- ☆
    HudSeen = T("VISTO: Carabinieri", "SPOTTED: Carabinieri"),
    HudPending = T("DENÚNCIA: aguardando Central", "REPORTED: awaiting Dispatch"),
    HudDispatched = T("A CAMINHO: Carabinieri", "EN ROUTE: Carabinieri"),
    HudInvestigating = T("INVESTIGANDO: Carabinieri no local", "INVESTIGATING: Carabinieri on scene"),
    HudSearching = T("BUSCANDO: saia da área (%d m)", "SEARCHING: leave the area (%d m)"),
    HudEscaping = T("ESCAPANDO: %d s", "ESCAPING: %d s"),
    HudBlink = true,                    -- (só com HudUseStars) estrelas piscam sem ser visto
    HudPosition = { X = -60, Y = 118 }, -- a partir do canto superior direito
    HudScale = 1.0,                     -- sem ampliação: o texto no tamanho nativo
    HudColor = { R = 0.910, G = 0.910, B = 0.910, A = 1.0 }, -- Brand_White #E8E8E8 (título)
    HudStatusColor = { R = 0.627, G = 0.627, B = 0.627, A = 1.0 }, -- Brand_GreyMedium (status)
    -- Cores nativas por estado (awareness: branco = notado, vermelho = hostil/caçando).
    HudColors = {
        seen = { R = 0.969, G = 0.314, B = 0.314, A = 1.0 },    -- Brand_Red #F75050
        pending = { R = 0.941, G = 0.847, B = 0.349, A = 1.0 }, -- Brand_Yellow #F0D859
        dispatched = { R = 0.941, G = 0.847, B = 0.349, A = 1.0 }, -- Brand_Yellow #F0D859
        search = { R = 0.941, G = 0.847, B = 0.349, A = 1.0 },  -- Brand_Yellow #F0D859
        escape = { R = 0.941, G = 0.847, B = 0.349, A = 1.0 },
        none = { R = 0.910, G = 0.910, B = 0.910, A = 1.0 },
        idle = { R = 0.910, G = 0.910, B = 0.910, A = 1.0 },
    },
    -- Banner nativo (experimental): o TrespassHUDWindow é um ALERTA transitório (fade ~4,5 s),
    -- não um medidor. O HUD UMG acima continua sendo o indicador persistente; o banner só é
    -- disparado quando nível/estado muda. Sem MafiaUI/UI nativa, nada muda.
    -- DESLIGADO por padrão (hotfix 27/11): o widget Noesis no viewport esteve no crash
    -- EXCEPTION_ACCESS_VIOLATION do message pump (RIP MafiaTheOldCountry+0x2bfebc8 lendo
    -- 0xffffffffffffffff). O F12 religa depois que a view for corrigida.
    NativeAlert = false,

    Debug = false,
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, nil)
    end
end

local MOD = "[MafiaPolice] "
local function log(msg)
    print(MOD .. tostring(msg) .. "\n")
    if _G.POLICE_TEST_MODE then
        _G.POLICE_logbuf = _G.POLICE_logbuf or {}
        table.insert(_G.POLICE_logbuf, tostring(msg))
    end
end
local function dbg(msg) if CONFIG.Debug then log(msg) end end

-- MafiaUI opcional: fonte/cores nativas. Sem ele, o HUD continua com a fonte padrão.
local function mafiaUI()
    local m = rawget(_G, "MafiaUI")
    if type(m) == "table" and type(m.StyleText) == "function" then return m end
    return nil
end

-- O build copia MafiaUI para ui.lua ao lado deste módulo. Carrega uma vez no mesmo estado Lua
-- (pcall); sem ele o HUD segue com a paleta nativa e a fonte padrão do TextBlock.
local function ensureMafiaUI()
    if mafiaUI() then return end
    local src = debug.getinfo(1, "S").source
    local dir = type(src) == "string" and src:match("^@(.*[/\\])") or nil
    if not dir then return end
    local ok, err = pcall(dofile, dir .. "ui.lua")
    if not ok then log("MafiaUI não carregou (opcional): " .. tostring(err)) end
end

-- Avisos e prompt pelo MafiaUI (opcional). Sem ele nada quebra: o aviso vira log e o prompt
-- simplesmente não aparece. Textos curtos, no estilo do jogo (sem gíria).
local function uiToast(text, seconds, kind)
    local m = mafiaUI()
    if not m or type(m.Toast) ~= "function" then
        dbg("aviso: " .. tostring(text))
        return false
    end
    local ok, r = pcall(m.Toast, text, seconds, kind)
    return ok and r == true
end

local function uiPrompt(text, key)
    local m = mafiaUI()
    if not m or type(m.Prompt) ~= "function" then return false end
    local ok, r = pcall(m.Prompt, text, key)
    return ok and r == true
end

-- Banner nativo de EVENTO (transitório). Não substitui o HUD UMG persistente: devolve true
-- só quando o MafiaUI aceitou; false mantém o HUD UMG como está.
local function uiNativeAlert(level, status, text)
    if CONFIG.NativeAlert ~= true then return false end
    local m = mafiaUI()
    if not m or type(m.NativeAlert) ~= "function" then return false end
    local ok, r = pcall(m.NativeAlert, level, status, text)
    return ok and r == true
end

-- Textos curtos do banner (o XAML é uma linha à direita, 24 px, com fade).
local function nativeAlertText(levelText, status, level)
    local suffix
    if status == "pending" then
        suffix = T("DENÚNCIA", "REPORTED")
    elseif status == "dispatched" then
        suffix = T("A CAMINHO", "EN ROUTE")
    elseif status == "escape" then
        suffix = T("ESCAPANDO", "ESCAPING")
    elseif status == "search" then
        suffix = (level == 1) and T("INVESTIGANDO", "INVESTIGATING") or T("BUSCANDO", "SEARCHING")
    else
        suffix = T("VISTO", "SPOTTED")
    end
    local title = T("PROCURADO", "WANTED")
    local base = (levelText ~= "" and (title .. " " .. levelText)) or title
    return base .. " - " .. suffix
end

---------------------------------------------------------------------------
-- Estado (herdado numa recarga por dofile no mesmo estado Lua)
---------------------------------------------------------------------------
local STATE_VERSION = 3
local prevApi = rawget(_G, "MafiaPolice")
local prevState = type(prevApi) == "table" and type(prevApi.State) == "table" and prevApi.State or nil
local S
if prevState and prevState.version == STATE_VERSION and not _G.POLICE_TEST_MODE then
    S = prevState
else
    S = {
        version = STATE_VERSION,
        enabled = CONFIG.StartEnabled,
        active = false,          -- enabled + modo permitido + jogador vivo
        heat = 0, level = 0,
        levelSince = 0, seen = false, lastSightAt = -math.huge,
        status = "none",         -- "none" | "dispatched" | "seen" | "search" | "escape"
        lkp = nil, searchR = 0, lastSeenAt = -math.huge, escapeFor = 0, blink = false,
        cops = {},               -- { spawner, char, phase, car, role, t0, ... }
        cars = {},               -- { spawner, vehicle, holder, spline, crew, phase, role, ... }
        crumbs = {},
        lastCrime = {},
        lastSpawnAt = -math.huge,
        swept = false,           -- órfãos de uma carga anterior já procurados neste mundo
        classCache = {},
        worldName = nil, worldAddr = nil, playerAddr = nil,
        live = nil,
        hud = {},
        lastT = nil,
        -- Denúncia com atraso: fila de { kind, loc, due, heat, witnessAddr, witnessName,
        -- copSaw, anonymous, radius }. Só endereços/nomes, nunca UObject.
        reports = {}, lastReportAt = -math.huge,
        dispatchAt = nil, lastSeenStatus = nil,
        escalateAt = nil,
        lastBlockadeAt = -math.huge,
        lastQuestionAt = -math.huge, questionAnim = nil, questionAnimFailAt = nil,
        bribeCooldownUntil = 0, bribePressedAt = 0, promptShown = false,
        searchShrink = 1, vehicleShrinkUsed = false, playerVehicleAddr = nil,
        gameCache = {}, gameFailedAt = {},
    }
end

-- Recarga por dofile herda a tabela: garante os campos desta versão sem perder o que existe.
do
    S.reports = S.reports or {}
    S.gameCache = S.gameCache or {}
    S.gameFailedAt = S.gameFailedAt or {}
    S.searchShrink = S.searchShrink or 1
    S.vehicleShrinkUsed = S.vehicleShrinkUsed == true
    S.bribeCooldownUntil = S.bribeCooldownUntil or 0
    S.bribePressedAt = S.bribePressedAt or 0
    S.lastReportAt, S.lastBlockadeAt, S.lastQuestionAt =
        S.lastReportAt or -math.huge, S.lastBlockadeAt or -math.huge, S.lastQuestionAt or -math.huge
end

-- Presets do menu F12. Escrevem os números do CONFIG; o config.ini pode ajustar por cima.
local function applyPresence(name)
    local p = CONFIG.PresencePresets[name]
    if type(p) ~= "table" then return false end
    CONFIG.Presence = name
    for lv, r in pairs(p.Response) do
        CONFIG.Response[lv] = { foot = r.foot, cars = r.cars }
    end
    CONFIG.MaxCops = p.MaxCops
    CONFIG.MaxCars = p.MaxCars
    CONFIG.SpawnCooldownSec = p.SpawnCooldownSec
    return true
end

local function applyDispatchSpeed(name)
    local p = CONFIG.DispatchSpeedPresets[name]
    if type(p) ~= "table" then return false end
    CONFIG.DispatchSpeed = name
    CONFIG.ReportDelaySec = p.report
    CONFIG.DispatchDelaySec = p.dispatch
    return true
end

-- Estado inicial e opções do config.ini (menu F12). Lido a cada carga: o ini é a fonte da verdade.
do
    local bus = rawget(_G, "MFR")
    local function setting(key, default)
        if type(bus) == "table" and type(bus.getSetting) == "function" then
            local ok, v = pcall(bus.getSetting, CONFIG.ModuleId, key, default)
            if ok and type(v) == type(default) then return v end
        end
        return default
    end
    local function numeric(key, default)
        local v = setting(key, default)
        if type(v) == "number" and v >= 0 then return v end
        return default
    end
    S.enabled = setting("enabled", CONFIG.StartEnabled)
    CONFIG.ActiveInMissions = setting("missions", CONFIG.ActiveInMissions)
    CONFIG.Hud = setting("hud", CONFIG.Hud)
    CONFIG.NativeAlert = setting("native_alert", CONFIG.NativeAlert)
    local diff = setting("difficulty", CONFIG.Difficulty)
    if CONFIG.DifficultyHeat[diff] then CONFIG.Difficulty = diff end

    -- Presença: o preset escreve Response/MaxCops/MaxCars/SpawnCooldownSec; os números
    -- explícitos do config.ini vêm depois e vencem o preset.
    applyPresence(setting("presence", CONFIG.Presence))
    for lv = 1, CONFIG.MaxLevel do
        local r = CONFIG.Response[lv]
        r.foot = numeric("foot_l" .. lv, r.foot)
        r.cars = numeric("cars_l" .. lv, r.cars)
    end
    CONFIG.MaxCops = numeric("max_cops", CONFIG.MaxCops)
    CONFIG.MaxCars = numeric("max_cars", CONFIG.MaxCars)
    CONFIG.SpawnCooldownSec = numeric("spawn_cooldown", CONFIG.SpawnCooldownSec)

    -- Despacho: preset de atraso; report_delay/dispatch_delay numéricos vencem o preset.
    applyDispatchSpeed(setting("dispatch_speed", CONFIG.DispatchSpeed))
    CONFIG.ReportDelaySec = numeric("report_delay", CONFIG.ReportDelaySec)
    CONFIG.DispatchDelaySec = numeric("dispatch_delay", CONFIG.DispatchDelaySec)

    -- Distância de spawn: preset multiplica os quatro raios; números vencem o preset.
    CONFIG.SpawnDistance = setting("spawn_distance", CONFIG.SpawnDistance)
    if not CONFIG.SpawnDistanceScale[CONFIG.SpawnDistance] then CONFIG.SpawnDistance = "normal" end
    CONFIG.FootSpawnMin = numeric("foot_spawn_min", CONFIG.FootSpawnMin)
    CONFIG.FootSpawnMax = numeric("foot_spawn_max", CONFIG.FootSpawnMax)
    CONFIG.CarSpawnMin = numeric("car_spawn_min", CONFIG.CarSpawnMin)
    CONFIG.CarSpawnMax = numeric("car_spawn_max", CONFIG.CarSpawnMax)

    -- Patrulhas ambientais.
    CONFIG.Ambient = setting("ambient", CONFIG.Ambient)
    CONFIG.AmbientFoot = numeric("ambient_foot", CONFIG.AmbientFoot)
    CONFIG.AmbientIntervalSec = numeric("ambient_interval", CONFIG.AmbientIntervalSec)
end

---------------------------------------------------------------------------
-- Utilitários (pcall NÃO pega access violation: confira antes de tocar)
---------------------------------------------------------------------------
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function alive(a)
    if not valid(a) then return false end
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(0x10000000) end)   -- Unreachable
    if not okU or unreach then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

local function try(label, fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return nil end
    return a, b, c
end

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

local function nameOf(o)
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    if ok then return n end
    return nil
end

local function dist2(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

-- Raio de spawn efetivo: o preset spawn_distance (F12) multiplica os raios do CONFIG.
local function spawnRadius(v)
    return v * (CONFIG.SpawnDistanceScale[CONFIG.SpawnDistance] or 1)
end

local function pick(list) return list[math.random(1, #list)] end

local function vec(x, y, z) return { X = x, Y = y, Z = z } end

-- Tempo de jogo (para na pausa, recomeça a cada mapa). os.clock() é tempo de CPU e corre rápido.
local function now()
    local gs, w = GS.GetGameplayStatics(), GS.GetWorld()
    if valid(gs) and valid(w) then
        local ok, t = pcall(function() return gs:GetTimeSeconds(w) end)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

-- Classes e CDOs nativos (/Script/...): nunca são liberados, cache permanente. StaticFindObject
-- neste jogo varre o GUObjectArray inteiro (crash das 19:56 num loop Lua): cada caminho é
-- procurado no máximo uma vez por carga do módulo, e uma falha também fica guardada.
local MISSING = {}
local function cdo(path)
    local c = S.classCache[path]
    if c ~= nil then return c end
    if MISSING[path] then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    c = (ok and valid(loaded)) and loaded or nil
    if not c then c = StaticFindObject(path) end -- uma vez só por caminho (falha fica em MISSING)
    if valid(c) then S.classCache[path] = c; return c end
    MISSING[path] = true
    log("não encontrado: " .. path)
    return nil
end

-- Classes Blueprint (spawners): fixadas num UObjectLibrary no RootSet enquanto o mod está ativo.
-- Lição do crash das 19:35 (MafiaTraffic): UClass guardada sem referência foi descarregada, um
-- spawner nasceu com ela e o GC seguinte percorreu memória liberada. Classe Unreachable
-- (condenada) nunca é usada: o spawn espera o próximo tick. Mesmo esquema do MafiaTraffic,
-- com objeto de fixação próprio. S.classCache só guarda classes nativas (/Script/, nunca liberadas)
-- e CDOs nativos; S.bpClassCache só guarda classes fixadas.
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

-- Objeto de fixação: um por estado Lua, guardado em _G (sobrevive a dofile). Nome automático
-- (0 = NAME_None único): um estado Lua novo cria outro sem colidir com o anterior, que fica
-- com as classes dele fixadas (vazamento pequeno, inofensivo). Pacote transiente achado por
-- GameInstance -> GameEngine -> Package /Engine/Transient (StaticFindObject("/Engine/Transient")
-- falha: "Name wasn't long"). O UE4SS não expõe RemoveFromRoot: soltar = esvaziar o array.
local function pinLibrary()
    local lib = rawget(_G, "MAFIAPOLICE_PIN")
    if valid(lib) then return lib end
    local libCls = cdo("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = GS.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    if not (libCls and valid(pkg)) then log("ERRO: sem pacote transiente para fixar classes"); return nil end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, 0, 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação de classes"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIAPOLICE_PIN = created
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

local function unpinAll()
    local lib = rawget(_G, "MAFIAPOLICE_PIN")
    if valid(lib) then pcall(function() lib.Objects:Empty() end) end
    S.bpClassCache = {}
    S.preloadAt = nil
    S.gameCache, S.gameFailedAt = {}, {}
    S.questionAnim, S.questionAnimFailAt = nil, nil
end

-- Só lê o cache: a busca/carga (StaticFindObject/LoadAsset) acontece em preloadClasses(), uma vez
-- ao ativar o mod (e no máximo a cada PreloadRetrySec se algo faltou), nunca no tick.
local function getClass(fullPath)
    local c = S.bpClassCache and S.bpClassCache[fullPath]
    if c ~= nil and valid(c) and not condemned(c) then return c end
    return nil
end

local function loadAndPin(fullPath)
    -- LoadAsset devolve a classe já carregada ou carrega (busca por caminho, sem varredura).
    local ok, c = pcall(LoadAsset, fullPath)
    if not ok or not valid(c) or condemned(c) then return nil end
    if not pinObject(c) then return nil end -- sem fixação, sem uso
    return c
end

-- Asset /Game por caminho completo (montagem do interrogatório, CDO do BPFL_Economy). Fica
-- fixado no RootSet, como manda a lição do GC (asset solto é descarregado); a falha é guardada
-- por GAME_ASSET_RETRY_SEC. Só chamado em ações pontuais (interrogatório/suborno), nunca no loop.
local GAME_ASSET_RETRY_SEC = 60
local function gameAsset(path)
    local c = S.gameCache[path]
    if c ~= nil then
        if valid(c) and not condemned(c) then return c end
        S.gameCache[path] = nil
    end
    local failAt = S.gameFailedAt[path]
    if failAt and os.time() - failAt < GAME_ASSET_RETRY_SEC then return nil end
    local ok, obj = pcall(LoadAsset, path)
    if not ok or not valid(obj) or condemned(obj) then
        S.gameFailedAt[path] = os.time()
        log("asset indisponível: " .. path)
        return nil
    end
    if not pinObject(obj) then
        S.gameFailedAt[path] = os.time()
        log("asset não fixado: " .. path)
        return nil
    end
    S.gameCache[path] = obj
    return obj
end

-- Animação do interrogatório: carrega e fixa uma vez, valida a classe (UAnimMontage). Se
-- falhar, o policial só encara; a falha espera GAME_ASSET_RETRY_SEC antes de tentar de novo.
local function ensureQuestionAnim()
    if valid(S.questionAnim) and not condemned(S.questionAnim) then return S.questionAnim end
    S.questionAnim = nil
    local failAt = S.questionAnimFailAt
    if failAt and os.time() - failAt < GAME_ASSET_RETRY_SEC then return nil end
    local montageCls = cdo("/Script/Engine.AnimMontage")
    if not montageCls then S.questionAnimFailAt = os.time(); return nil end
    for _, path in ipairs(CONFIG.Question.AnimAssets) do
        local obj = gameAsset(path)
        if obj then
            local ok, isMontage = pcall(function() return obj:IsA(montageCls) end)
            if ok and isMontage == true then
                S.questionAnim = obj
                return obj
            end
            log("animação de interrogatório não é montage: " .. path)
        end
    end
    S.questionAnimFailAt = os.time()
    log("animação de interrogatório indisponível: só encara")
    return nil
end

-- Carrega e fixa todas as classes de spawner. Devolve true se todas estão prontas.
local PRELOAD_RETRY_SEC = 30
local function preloadClasses(t)
    S.bpClassCache = S.bpClassCache or {}
    local missing = 0
    local all = {}
    for _, p in ipairs(CONFIG.CopSpawners) do all[p] = true end
    for _, p in ipairs(CONFIG.CarSpawners) do all[p] = true end
    for p in pairs(all) do
        if not getClass(p) then
            if S.preloadAt and t - S.preloadAt < PRELOAD_RETRY_SEC then
                missing = missing + 1
            else
                local c = loadAndPin(p)
                if c then S.bpClassCache[p] = c else missing = missing + 1; log("classe indisponível: " .. p) end
            end
        end
    end
    if missing > 0 and not (S.preloadAt and t - S.preloadAt < PRELOAD_RETRY_SEC) then S.preloadAt = t end
    return missing == 0
end

local function outActors(out)
    local list = {}
    for _, a in ipairs(out) do
        local actor = (type(a) == "userdata" and a.get) and a:get() or a
        if alive(actor) then list[#list + 1] = actor end
    end
    return list
end

local function actorsWithTag(tag)
    local gs, world = GS.GetGameplayStatics(), GS.GetWorld()
    if not valid(gs) or not valid(world) then return {} end
    local out = {}
    gs:GetAllActorsWithTag(world, FName(tag), out)
    return outActors(out)
end

local function actorsOfClass(classPath)
    local cls = cdo(classPath)
    if not cls then return {} end
    local gs, world = GS.GetGameplayStatics(), GS.GetWorld()
    if not valid(gs) or not valid(world) then return {} end
    local out = {}
    gs:GetAllActorsOfClass(world, cls, out)
    return outActors(out)
end

local function addTag(actor, tag)
    if not alive(actor) then return end
    -- Criado/tagueado neste tick: entra já no conjunto vivo (o snapshot foi tirado antes).
    if S.live then local a = addrOf(actor); if a then S.live[a] = true end end
    pcall(function()
        local name = FName(tag)
        if actor:ActorHasTag(name) then return end
        local tags = actor.Tags
        tags[#tags + 1] = name
    end)
end

-- Carro da garagem do jogador (tag MafiaGarageVehicle, ex.: viatura roubada e guardada) nunca é
-- removido pelo mod, em nenhum caminho de limpeza.
local GARAGE_TAG = "MafiaGarageVehicle"
local function destroyActor(a)
    if not alive(a) then return end
    local okT, garage = pcall(function() return a:ActorHasTag(FName(GARAGE_TAG)) end)
    if okT and garage then return end
    pcall(function() a:K2_DestroyActor() end)
end

---------------------------------------------------------------------------
-- Conjunto vivo: endereços dos atores com a tag do mod neste tick
---------------------------------------------------------------------------
local function snapshot()
    local set = {}
    for _, a in ipairs(actorsWithTag(CONFIG.ActorTag)) do
        local ad = addrOf(a)
        if ad then set[ad] = true end
    end
    S.live = set
end

local function isLive(o, expectedName)
    if not S.live or o == nil then return false end
    local a = addrOf(o)
    if not a or not S.live[a] then return false end
    if expectedName ~= nil and nameOf(o) ~= expectedName then return false end
    return true
end

local function track(rec, field, obj)
    rec[field] = obj
    rec[field .. "Name"] = obj ~= nil and nameOf(obj) or nil
end

-- Solta (sem tocar) as referências que não estão no conjunto vivo.
local function verifyRefs(rec, fields)
    for _, f in ipairs(fields) do
        local o = rec[f]
        if o ~= nil and not isLive(o, rec[f .. "Name"]) then
            rec[f], rec[f .. "Lost"] = nil, true
        end
    end
end
local COP_REFS = { "spawner", "char" }
local CAR_REFS = { "spawner", "vehicle", "holder" }

---------------------------------------------------------------------------
-- Jogo: modo, jogador, câmera
---------------------------------------------------------------------------
local function missionSubsystem()
    if valid(S.missionSubsystem) then return S.missionSubsystem end
    local lib = cdo("/Script/Engine.Default__SubsystemBlueprintLibrary")
    local cls = cdo(CONFIG.MissionSubsystemClass)
    local world = GS.GetWorld()
    if not (lib and cls and valid(world)) then return nil end
    local ss = lib:GetWorldSubsystem(world, cls)
    if valid(ss) then S.missionSubsystem = ss; return ss end
    return nil
end

local function isFreeRide()
    local ms = missionSubsystem()
    if not valid(ms) then return nil end
    local ok, name = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
    if not ok or not name or name == "None" or name == "" then return nil end
    return name:lower():find(CONFIG.FreeRideTagMatch, 1, true) ~= nil
end

local function playerAlive(player)
    local ok, hc = pcall(function() return player.NeroHealthComponent end)
    if not ok or not valid(hc) then return true end -- sem componente: não dá para saber
    local ok2, isAlive = pcall(function() return hc:IsAlive() end)
    if ok2 and isAlive == false then return false end
    return true
end

-- Cinemática / input bloqueado pelo jogo: o mod não spawna nem conta tempo de fuga.
local function playerBlocked(pc)
    if not valid(pc) then return true end
    local ok, cine = pcall(function() return pc.bCinematicMode end)
    return ok and cine == true
end

local function camera()
    local pc = GS.GetPlayerController()
    if not valid(pc) then return nil end
    local cm = pc.PlayerCameraManager
    if not valid(cm) then return nil end
    local loc = cm:GetCameraLocation()
    local rot = cm:GetCameraRotation()
    local yaw, pitch = math.rad(rot.Yaw), math.rad(rot.Pitch)
    return loc, vec(math.cos(pitch) * math.cos(yaw), math.cos(pitch) * math.sin(yaw), math.sin(pitch))
end

local function inView(camLoc, camFwd, p)
    if not camLoc then return false end
    local dx, dy, dz = p.X - camLoc.X, p.Y - camLoc.Y, p.Z - camLoc.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1 then return true end
    return (dx * camFwd.X + dy * camFwd.Y + dz * camFwd.Z) / len > CONFIG.ViewConeCos
end

local function hiddenAndFar(loc, ctx, distance)
    return dist2(loc, ctx.playerLoc) > distance and not inView(ctx.camLoc, ctx.camFwd, loc)
end

---------------------------------------------------------------------------
-- Rastro do jogador
---------------------------------------------------------------------------
local function recordCrumb(loc, t)
    local last = S.crumbs[#S.crumbs]
    if last and dist2(last, loc) < CONFIG.CrumbStep then return end
    S.crumbs[#S.crumbs + 1] = { X = loc.X, Y = loc.Y, Z = loc.Z, t = t }
    if #S.crumbs > CONFIG.MaxCrumbs then table.remove(S.crumbs, 1) end
end

-- Velocidade horizontal do jogador estimada pelas amostras do próprio mod (cm/s).
local function updatePlayerVelocity(loc, t)
    local p = S.prevPlayer
    if p and t > p.t then
        local dt = t - p.t
        S.playerVel = vec((loc.X - p.X) / dt, (loc.Y - p.Y) / dt, 0)
    end
    S.prevPlayer = { X = loc.X, Y = loc.Y, Z = loc.Z, t = t }
end

-- Ponto do rastro, do mais novo para o mais velho, no anel [minD, maxD] e fora da vista.
-- center (opcional): anel em volta deste ponto (a LKP, durante a busca) em vez do jogador; o
-- ponto continua fora da vista e a pelo menos minD do jogador.
local function crumbSpawnPoint(ctx, minD, maxD, center)
    center = center or ctx.playerLoc
    for i = #S.crumbs, 1, -1 do
        local c = S.crumbs[i]
        local d = dist2(c, center)
        local dp = dist2(c, ctx.playerLoc)
        if d >= minD and d <= maxD and dp >= minD
            and (dp >= CONFIG.InViewMinDistance or not inView(ctx.camLoc, ctx.camFwd, c)) then
            return c, i
        end
    end
    return nil
end

-- Sem rastro útil (jogador parado): ponto no anel, fora da vista, com caminho pelo navmesh.
-- center (opcional): anel em volta da LKP (níveis investigativos), não do jogador.
local function navSpawnPoint(ctx, minD, maxD, center)
    local nav, world = cdo("/Script/NavigationSystem.Default__NavigationSystemV1"), GS.GetWorld()
    if not nav or not valid(world) then return nil end
    center = center or ctx.playerLoc
    local camYaw = ctx.camFwd and math.atan(ctx.camFwd.Y, ctx.camFwd.X) or 0
    for _ = 1, 8 do
        local a = camYaw + math.pi + (math.random() - 0.5) * math.pi -- semicírculo de trás
        local d = minD + math.random() * (maxD - minD)
        local p = vec(center.X + math.cos(a) * d, center.Y + math.sin(a) * d, center.Z)
        if not inView(ctx.camLoc, ctx.camFwd, p) and dist2(p, ctx.playerLoc) >= 1000 then
            local ok, good = pcall(function()
                local path = nav:FindPathToLocationSynchronously(world, p, center, nil, nil)
                return valid(path) and path:IsValid() and not path:IsPartial()
            end)
            if ok and good then return p end
        end
    end
    return nil
end

---------------------------------------------------------------------------
-- Spawners do jogo
---------------------------------------------------------------------------
local function spawnSpawner(classPath, loc, rot)
    local cls = getClass(classPath)
    if not cls then log("classe não encontrada: " .. classPath); return nil end
    local world = GS.GetWorld()
    if not valid(world) then return nil end
    local actor = world:SpawnActor(cls, loc, rot)
    if not alive(actor) then return nil end
    addTag(actor, CONFIG.ActorTag)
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

-- Solta a instância (o ator continua no mundo) e destrói o spawner. Destruir um spawner com
-- bAutoDestroy sem soltar destruiria a instância junto (verificado no MafiaTraffic).
local function detachAndDestroySpawner(spawner, instance)
    if not alive(spawner) then return end
    local comp = spawner.ActorSpawner
    if valid(comp) then
        try("CancelSpawn", function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
        if instance ~= nil and alive(instance) then
            pcall(function() comp:RemoveSpawnedActorInstance(instance) end)
        end
    end
    destroyActor(spawner)
end

---------------------------------------------------------------------------
-- IA dos policiais
---------------------------------------------------------------------------
local function aiLib() return cdo("/Script/NeroAI.Default__NeroAIFunctionLibrary") end

local function controllerOf(ch)
    if not alive(ch) then return nil end
    local ok, c = pcall(function() return ch.Controller end)
    if ok and alive(c) then return c end
    return nil
end

local function charAlive(ch, checkRagdoll)
    if not alive(ch) then return false end
    local ok, hc = pcall(function() return ch.NeroHealthComponent end)
    if ok and valid(hc) then
        local ok2, a = pcall(function() return hc:IsAlive() end)
        if ok2 and a == false then return false end
    end
    if checkRagdoll then -- civis (sem componente de vida): morto = ragdoll ligado
        local ok3, rag = pcall(function() return ch:IsRagdollActivated() end)
        if ok3 and rag == true then return false end
    end
    return true
end

-- Facção Carabinieri e, com aware ~= false, ciência total do jogador (a IA de combate do jogo faz o
-- resto). Sem contato (área de busca), o policial novo só recebe a facção: ele procura, não "sabe".
local function makeHostile(ch, player, aware)
    local lib = aiLib()
    if not lib or not alive(ch) or not alive(player) then return false end
    local ok1, e1 = pcall(function() lib:SetFactionOfAgent(ch, CONFIG.CopFaction) end)
    if not ok1 then log("SetFactionOfAgent falhou: " .. tostring(e1)) end
    if aware == false then return ok1 end
    local ok2, e2 = pcall(function() lib:SetAgentToFullyAwareForTarget(ch, player, {}, false, false) end)
    if not ok2 then log("SetAgentToFullyAwareForTarget falhou: " .. tostring(e2)) end
    return ok1 or ok2
end

-- Nível 1 investiga sem hostilidade (decisão do usuário): a facção e a ciência total do alvo só
-- são aplicadas do nível 2 em diante. A recusa de suborno é a única exceção explícita.
local function armCop(ch, player, aware)
    if S.level < 2 then return false end
    return makeHostile(ch, player, aware)
end

-- Escalada 1 -> 2: o policial viu o jogador; todos os policiais do mod passam a hostis.
local function escalateCops(ctx)
    for _, cop in ipairs(S.cops) do
        if alive(cop.char) and (cop.phase == "active" or cop.phase == "seated" or cop.phase == "arming") then
            pcall(armCop, cop.char, ctx.player, true)
        end
    end
    log("escalada: policiais hostis")
end

local function pauseBrain(ch, paused)
    local c = controllerOf(ch)
    if not c then return end
    pcall(function()
        if paused then
            c:AddBrainPauseTag(FName(CONFIG.BrainPauseTag), ch, true)
            c:StopMovement()
        else
            c:RemoveBrainPauseTag(FName(CONFIG.BrainPauseTag))
        end
    end)
end

-- O policial percebe o jogador agora? Ordem: contato (colado), percepção nativa de visão,
-- linha de visão geométrica a curta distância (reserva). maxDist corta tudo além dele.
-- targets = endereços aceitos como "o jogador" (o pawn e, se ele estiver dirigindo, o carro).
local function perceives(ch, ctx, maxDist)
    if not charAlive(ch) then return false end
    local c = controllerOf(ch)
    if not c then return false end
    local l = ch:K2_GetActorLocation()
    local d = dist2(l, ctx.playerLoc)
    if d > maxDist then return false end
    if d <= CONFIG.ContactDistance and math.abs(l.Z - ctx.playerLoc.Z) < 400 then return true, "contato" end
    local sight = cdo("/Script/AIModule.AISense_Sight")
    if sight then
        local seen = false
        pcall(function()
            local pc = c:GetAIPerceptionComponent()
            if not valid(pc) then return end
            local out = {}
            pc:GetCurrentlyPerceivedActors(sight, out)
            for _, e in ipairs(out) do
                local a = (type(e) == "userdata" and e.get) and e:get() or e
                local ad = valid(a) and addrOf(a) or nil
                if ad and ctx.targets[ad] then seen = true; break end
            end
        end)
        if seen then return true, "percepção" end
    end
    if d <= CONFIG.SightFallbackDistance then
        local ok, r = pcall(function() return c:LineOfSightTo(ctx.player, vec(0, 0, 0), false) end)
        if ok and r == true then return true, "linha de visão" end
    end
    return false
end

---------------------------------------------------------------------------
-- Veículos
---------------------------------------------------------------------------
local function seatsOf(vehicle)
    if not alive(vehicle) then return nil end
    local s = vehicle:GetVehicleSeatsComponent()
    if valid(s) then return s end
    return nil
end

local function seatAt(vehicle, i)
    local seats = seatsOf(vehicle)
    if not seats then return nil end
    local s = seats:GetSeat(i)
    if valid(s) then return s end
    return nil
end

local function isVehicle(a)
    local cls = cdo("/Script/H13Vehicles.H13Vehicle")
    if not cls or not alive(a) then return false end
    local ok, r = pcall(function() return a:IsA(cls) end)
    return ok and r == true
end

local function isPlayerVehicle(vehicle)
    if not isVehicle(vehicle) then return false end
    local ok, r = pcall(function() return vehicle:IsPlayerInVehicle() end)
    if ok and r == true then return true end
    local seats = seatsOf(vehicle)
    if seats then
        local ok2, s = pcall(function() return seats:GetSeatedPlayerCharacter() end)
        if ok2 and alive(s) then return true end
    end
    return false
end

-- Proteção de veículo: API opcional do MafiaTraffic (IsProtectedVehicle) + o jogador dentro.
-- Chamada por rawget + type-check para funcionar quando o MafiaTraffic não está carregado
-- (cai no comportamento antigo, isPlayerVehicle).
local function isProtectedByTraffic(vehicle)
    if not alive(vehicle) then return false end
    -- Tag persistente: carro tomado pelo jogador não pode ser varrido como órfão numa carga
    -- nova do mod (o registro em memória do MafiaTraffic não sobrevive a um estado Lua novo).
    local taken = false
    pcall(function() taken = vehicle:ActorHasTag(FName(CONFIG.PlayerVehicleTag)) == true end)
    if taken then return true end
    local tr = rawget(_G, "MafiaTraffic")
    if type(tr) == "table" and type(tr.IsProtectedVehicle) == "function" then
        local ok, r = pcall(tr.IsProtectedVehicle, vehicle)
        if ok and r == true then return true end
    end
    return isPlayerVehicle(vehicle)
end

-- Ator vazio na origem com um USplineComponent como raiz: as coordenadas locais são as do mundo.
local function makePathHolder()
    local world = GS.GetWorld()
    local actorCls, splineCls = cdo("/Script/Engine.Actor"), cdo("/Script/Engine.SplineComponent")
    local kml = cdo("/Script/Engine.Default__KismetMathLibrary")
    if not (valid(world) and actorCls and splineCls and kml) then return nil end
    local holder = world:SpawnActor(actorCls, vec(0, 0, 0), { Pitch = 0, Yaw = 0, Roll = 0 })
    if not alive(holder) then return nil end
    addTag(holder, CONFIG.ActorTag)
    local xf = kml:MakeTransform(vec(0, 0, 0), { Pitch = 0, Yaw = 0, Roll = 0 }, vec(1, 1, 1))
    local comp = holder:AddComponentByClass(splineCls, false, xf, false)
    if not valid(comp) then destroyActor(holder); return nil end
    return holder, comp
end

-- Alvo da viatura: com o jogador visto, a posição prevista dele; sem contato, a última posição
-- conhecida (centro da área de busca). Devolve o ponto e se é a LKP.
local function carTarget(ctx)
    if S.status ~= "seen" and S.lkp then return vec(S.lkp.X, S.lkp.Y, S.lkp.Z), true end
    local v = S.playerVel or vec(0, 0, 0)
    local pl = ctx.playerLoc
    return vec(pl.X + v.X * CONFIG.CarPredictSec, pl.Y + v.Y * CONFIG.CarPredictSec, pl.Z), false
end

local function nearestCrumb(p)
    local bestI, bestD = nil, math.huge
    for i = 1, #S.crumbs do
        local d = dist2(S.crumbs[i], p)
        if d < bestD then bestI, bestD = i, d end
    end
    return bestI
end

-- Caminho da viatura: carro -> rastro do jogador (a partir do ponto mais perto do carro; até o
-- ponto mais perto da LKP quando o alvo é a LKP) -> alvo. O rastro é por onde o jogador passou.
local function carPathPoints(carLoc, ctx)
    local target, toLkp = carTarget(ctx)
    local pts = { vec(carLoc.X, carLoc.Y, carLoc.Z) }
    local first = nearestCrumb(carLoc)
    if first then
        local last = #S.crumbs
        if toLkp then last = nearestCrumb(target) or last end
        if last - first + 1 > CONFIG.CarPathMaxPoints then first = last - CONFIG.CarPathMaxPoints + 1 end
        for i = first, last do
            local c = S.crumbs[i]
            if dist2(c, pts[#pts]) > 300 then pts[#pts + 1] = vec(c.X, c.Y, c.Z) end
        end
    end
    if dist2(target, pts[#pts]) > 300 then pts[#pts + 1] = target end
    if #pts < 2 then pts[#pts + 1] = vec(ctx.playerLoc.X, ctx.playerLoc.Y, ctx.playerLoc.Z) end
    return pts
end

local function driveCar(car, ctx)
    local v, sp = car.vehicle, car.spline
    if not alive(v) or not valid(sp) or not alive(car.holder) then return false end
    local pts = carPathPoints(v:K2_GetActorLocation(), ctx)
    sp:SetSplinePoints(pts, 1, true) -- ESplineCoordinateSpace::World
    v:StartEngine(true)
    v:SetAIStyle(CONFIG.CarAIStyle)
    v:SetAISpeedLimit(CONFIG.CarSpeedLimit[math.max(1, S.level)] or 2200)
    v:SetBrake(0); v:SetHandbrake(0)
    v:FollowSplinePath(sp, 1, CONFIG.CarAvoidObstacles, CONFIG.CarCanHitObstacles, false, false)
    car.repathAt = ctx.t
    return true
end

local function stopCar(car)
    local v = car.vehicle
    if not alive(v) then return end
    pcall(function()
        if v:IsFollowingSpline() then v:StopFollowingSplinePath() end
        v:SetBrake(1); v:SetHandbrake(1)
    end)
end

---------------------------------------------------------------------------
-- Registros: criação e remoção
---------------------------------------------------------------------------
local function destroyCop(cop, why)
    if why then dbg("remove policial (" .. why .. ")") end
    detachAndDestroySpawner(cop.spawner, nil)
    local p = GS.GetPlayer()
    if alive(cop.char) and not sameObj(cop.char, p) then destroyActor(cop.char) end
    cop.spawner, cop.char, cop.phase = nil, nil, "gone"
end

-- O carro em que o jogador está nunca é destruído: o mod só o esquece (vira carro comum).
local function destroyCar(car, why)
    if why then dbg("remove viatura (" .. why .. ")") end
    for _, cop in ipairs(car.crew or {}) do
        if cop.phase == "seated" or cop.phase == "spawning" or cop.phase == "boarding" then destroyCop(cop) end
    end
    detachAndDestroySpawner(car.spawner, car.vehicle)
    -- Nunca destrói o carro do jogador nem um veículo protegido pelo MafiaTraffic (o mesmo
    -- carro pode ser reivindicado por outro mod depois de o MafiaPolice o esquecer).
    if alive(car.vehicle) and not isProtectedByTraffic(car.vehicle) then destroyActor(car.vehicle) end
    destroyActor(car.holder)
    car.spawner, car.vehicle, car.holder, car.spline, car.phase = nil, nil, nil, nil, "gone"
end

local function clearAll(reason)
    local nc, nv = 0, 0
    for _, car in ipairs(S.cars) do nv = nv + 1; try("destroyCar", destroyCar, car) end
    for _, cop in ipairs(S.cops) do
        if cop.phase ~= "gone" then nc = nc + 1; try("destroyCop", destroyCop, cop) end
    end
    S.cops, S.cars = {}, {}
    if nc + nv > 0 then log(string.format("removidos %d policiais e %d viaturas (%s)", nc, nv, reason)) end
end

-- Órfãos de uma carga anterior do mod (estado Lua novo): tudo com a tag e fora dos registros.
local function sweepOrphans()
    S.swept = true
    local known = {}
    for _, cop in ipairs(S.cops) do
        for _, f in ipairs(COP_REFS) do local a = addrOf(cop[f]); if a then known[a] = true end end
    end
    for _, car in ipairs(S.cars) do
        for _, f in ipairs(CAR_REFS) do local a = addrOf(car[f]); if a then known[a] = true end end
    end
    local n = 0
    for _, a in ipairs(actorsWithTag(CONFIG.ActorTag)) do
        local ad = addrOf(a)
        if ad and not known[ad] then
            local ok = pcall(function()
                local comp = a.ActorSpawner -- spawner: cancela spawn pendente antes
                if valid(comp) and comp:HasPendingSpawnRequest() then comp:CancelSpawn() end
            end)
            if not isProtectedByTraffic(a) then destroyActor(a); n = n + 1 end
        end
    end
    if n > 0 then log("órfãos de uma carga anterior destruídos: " .. n) end
end

local function newCop(spawner, t, car)
    local cop = { phase = "spawning", t0 = t, spawnedAt = t, car = car }
    track(cop, "spawner", spawner)
    S.cops[#S.cops + 1] = cop
    return cop
end

local function trySpawnFootCop(ctx, ambient)
    -- Sem contato, reforço chega perto da área de busca (LKP), não do jogador. Nível 1 fica
    -- na cena do crime; ali ele investiga a pé (InvestigateRadius).
    local center = (S.status ~= "seen" and S.lkp) or nil
    local minD, maxD = spawnRadius(CONFIG.FootSpawnMin), spawnRadius(CONFIG.FootSpawnMax)
    local p = crumbSpawnPoint(ctx, minD, maxD, center)
        or (center and crumbSpawnPoint(ctx, minD, maxD))
        or navSpawnPoint(ctx, minD * 0.8, maxD * 0.6, center)
    if not p then dbg("sem ponto para policial a pé"); return false end
    local yaw = math.deg(math.atan(ctx.playerLoc.Y - p.Y, ctx.playerLoc.X - p.X))
    local sp = spawnSpawner(pick(CONFIG.CopSpawners), vec(p.X, p.Y, p.Z + CONFIG.CopSpawnZOffset), { Pitch = 0, Yaw = yaw, Roll = 0 })
    if not sp then return false end
    local cop = newCop(sp, ctx.t, nil)
    cop.role = ambient and "ambient" or "support"
    if ambient then cop.ambient = true end
    dbg(string.format("%s a %.0f m", ambient and "patrulha a pé" or "policial a pé", dist2(p, ctx.playerLoc) / 100))
    return true
end

-- Sem rastro longo (jogador parado): ponto de rua amostrado pelo MafiaTraffic, se ele estiver no
-- mesmo estado Lua. Só lê tabelas Lua de coordenadas (State.samples), nenhum UObject. center
-- (opcional) é a LKP: o anel e a distância de visão são medidos a partir dela.
local function trafficRoadPoint(ctx, minD, maxD, center)
    local tr = rawget(_G, "MafiaTraffic")
    local samples = type(tr) == "table" and type(tr.State) == "table" and tr.State.samples or nil
    if type(samples) ~= "table" then return nil end
    center = center or ctx.playerLoc
    local cands = {}
    for _, pts in pairs(samples) do
        if type(pts) == "table" then
            for _, q in ipairs(pts) do
                local d = dist2(q, center)
                local dp = dist2(q, ctx.playerLoc)
                if d >= minD and d <= maxD
                    and (dp >= CONFIG.InViewMinDistance or not inView(ctx.camLoc, ctx.camFwd, q)) then
                    cands[#cands + 1] = q
                end
            end
        end
    end
    if #cands == 0 then return nil end
    local q = cands[math.random(1, #cands)]
    return vec(q.X, q.Y, q.Z + 60)
end

local function trySpawnCar(ctx)
    -- Sem contato, a viatura chega à área de busca (LKP), não ao jogador; nível 1 investiga.
    local center = (S.status ~= "seen" and S.lkp) or nil
    local minD, maxD = spawnRadius(CONFIG.CarSpawnMin), spawnRadius(CONFIG.CarSpawnMax)
    local p, idx = crumbSpawnPoint(ctx, minD, maxD, center)
    local yaw
    if p then
        if center then
            yaw = math.deg(math.atan(center.Y - p.Y, center.X - p.X))
        else
            -- De frente para o próximo ponto do rastro (o sentido em que o jogador foi).
            local nxt = S.crumbs[math.min(#S.crumbs, idx + 1)]
            yaw = math.deg(math.atan(nxt.Y - p.Y, nxt.X - p.X))
        end
    else
        p = trafficRoadPoint(ctx, minD, maxD, center)
        if not p then dbg("sem ponto para viatura (rastro curto e sem rua do tráfego)"); return false end
        local face = center or ctx.playerLoc
        yaw = math.deg(math.atan(face.Y - p.Y, face.X - p.X))
    end
    local sp = spawnSpawner(pick(CONFIG.CarSpawners), vec(p.X, p.Y, p.Z + CONFIG.CarSpawnZOffset), { Pitch = 0, Yaw = yaw, Roll = 0 })
    if not sp then return false end
    local car = { phase = "spawning", t0 = ctx.t, crew = {}, role = "lead" }
    track(car, "spawner", sp)
    S.cars[#S.cars + 1] = car
    dbg(string.format("viatura a %.0f m", dist2(p, ctx.playerLoc) / 100))
    return true
end

---------------------------------------------------------------------------
-- Ciclo de cada policial
---------------------------------------------------------------------------
-- Preenchidos depois (dependem da leitura de civis): interrogatório proxy e posição do bloqueio.
local questionStep, holdStep

local function leaving() return S.level == 0 end

-- Devolve false para remover.
local function updateCop(cop, ctx)
    verifyRefs(cop, COP_REFS)
    if cop.phase == "gone" then return false end

    if cop.phase == "spawning" then
        if cop.spawnerLost or (cop.charLost) then return false end
        local ch = spawnedInstance(cop.spawner)
        if ch then
            track(cop, "char", ch)
            addTag(ch, CONFIG.ActorTag)
            cop.phase, cop.t0 = (cop.car and "boarding" or "arming"), ctx.t
        elseif ctx.t - cop.t0 > CONFIG.SpawnTimeoutSec then
            destroyCop(cop, "timeout de spawn"); return false
        end
        return true
    end

    if not cop.char then dbg("policial sumiu do conjunto vivo"); return false end -- sumiu do mundo (GC, streaming)

    if cop.phase == "boarding" or cop.phase == "seated" then
        return true -- controlado pela viatura
    end

    if cop.phase == "arming" then
        if controllerOf(cop.char) then
            -- Sai do spawner: o policial vira ator independente (destruído pelo mod).
            detachAndDestroySpawner(cop.spawner, cop.char); cop.spawner = nil
            if not leaving() then armCop(cop.char, ctx.player, S.status == "seen") end
            cop.phase, cop.t0, cop.orderAt, cop.radioAt = "active", ctx.t, ctx.t, ctx.t
        elseif ctx.t - cop.t0 > CONFIG.SpawnTimeoutSec then
            destroyCop(cop, "sem controller"); return false
        end
        return true
    end

    -- Corpo (fase dead) usa a última posição conhecida: ator destruído não pode ser lido
    -- (getter de struct em referência liberada derruba o UE4SS; crash 15:41:38).
    local loc = cop.lastLoc
    if cop.phase ~= "dead" then
        loc = cop.char:K2_GetActorLocation()
        cop.lastLoc = loc
    end
    if not loc then return true end

    if cop.phase ~= "dead" and not charAlive(cop.char) then
        cop.phase, cop.t0 = "dead", ctx.t
        -- Sem instigador à mão: só conta como crime do jogador se ele estava perto e a morte não
        -- foi logo depois de descer da viatura (acidente com a própria viatura).
        local recentDismount = cop.dismountedAt and ctx.t - cop.dismountedAt < CONFIG.CopKilledIgnoreAfterDismountSec
        local near = dist2(loc, ctx.playerLoc) <= CONFIG.CopKilledMaxDistance
        log("policial abatido" .. ((near and not recentDismount) and "" or " (não atribuído ao jogador)"))
        if near and not recentDismount then
            local api = rawget(_G, "MafiaPolice")
            if api and api.ReportCrime then api.ReportCrime("cop_killed", { location = loc }) end
        end
        return true
    end

    if cop.phase == "dead" then
        if hiddenAndFar(loc, ctx, CONFIG.DeadBodyDespawnDistance) then destroyCop(cop, "corpo fora da vista"); return false end
        return true
    end

    if cop.ambient then
        if S.level > 0 then
            -- A caçada começou: a patrulha entra na resposta como policial normal.
            cop.ambient = nil
            if S.status == "seen" then armCop(cop.char, ctx.player) end
        else
            -- Nível 0: presença sem hostilidade. Não pausa o cérebro (IA nativa segue), e só
            -- remove depois do tempo de vida, longe da vista.
            local age = ctx.t - (cop.spawnedAt or cop.t0)
            if age > CONFIG.AmbientLifetimeSec and hiddenAndFar(loc, ctx, CONFIG.AmbientDespawnDistance) then
                destroyCop(cop, "fim da patrulha"); return false
            end
            return true
        end
    end

    if leaving() then
        if cop.phase ~= "leaving" then
            cop.phase, cop.t0 = "leaving", ctx.t
            pauseBrain(cop.char, true)
        end
        local hidden = not inView(ctx.camLoc, ctx.camFwd, loc)
        if hidden and (dist2(loc, ctx.playerLoc) > CONFIG.LeaveDespawnDistance or ctx.t - cop.t0 > CONFIG.LeaveMaxSec) then
            destroyCop(cop, "fim da perseguição"); return false
        end
        return true
    end

    if cop.phase == "leaving" then -- o nível voltou a subir
        pauseBrain(cop.char, false)
        if S.status == "seen" then armCop(cop.char, ctx.player) end
        cop.phase, cop.orderAt, cop.radioAt = "active", ctx.t, ctx.t
    end

    -- active
    if hiddenAndFar(loc, ctx, CONFIG.FootRelocateDistance) then destroyCop(cop, "longe"); return false end
    -- Interrogatório proxy (nível 1) e posição do bloqueio (nível 3) vêm antes da busca normal.
    if questionStep and questionStep(cop, ctx) then return true end
    if holdStep and holdStep(cop, ctx) then return true end
    if S.status == "seen" then
        -- Rádio: quem não está vendo recebe a posição de quem vê (a IA de combate vai atrás).
        if not cop.seesPlayer and ctx.t - (cop.radioAt or -math.huge) > CONFIG.RadioSec then
            cop.radioAt = ctx.t
            armCop(cop.char, ctx.player)
        end
        cop.searchDest = nil
    elseif S.lkp then
        -- Sem contato: vai até a área de busca e procura (pontos sorteados em volta da LKP).
        -- Só manda andar quando a IA está parada ou a ordem anterior ficou velha.
        local c = controllerOf(cop.char)
        if c then
            local idle = false
            pcall(function() idle = c:GetMoveStatus() == 0 end)
            local since = ctx.t - (cop.searchAt or -math.huge)
            if (idle and since > 3) or since > CONFIG.SearchRetargetSec then
                cop.searchAt = ctx.t
                -- Nível 1 investiga a cena: pontos só em volta da LKP, num raio menor. Do nível 2
                -- em diante é a área de busca de fuga.
                local radius = (S.level == 1) and CONFIG.InvestigateRadius
                    or (S.searchR * CONFIG.SearchPointSpread)
                local r = math.random() * radius
                local a = math.random() * 2 * math.pi
                local dest = vec(S.lkp.X + math.cos(a) * r, S.lkp.Y + math.sin(a) * r, S.lkp.Z)
                if not cop.searchDest then dest = vec(S.lkp.X, S.lkp.Y, S.lkp.Z) end -- primeiro, a própria LKP
                cop.searchDest = dest
                pcall(function() c:MoveToLocation(dest, CONFIG.CopChaseAcceptance, false, true, true, false, nil, true) end)
            end
        end
    end
    return true
end

---------------------------------------------------------------------------
-- Ciclo de cada viatura
---------------------------------------------------------------------------
-- O policial ainda está no banco dele? (UH13SeatComponent.SeatedCharacter, verificado no MafiaTraffic)
local function inSeat(car, cop)
    if not alive(cop.char) then return false end
    local seat = seatAt(car.vehicle, cop.seatIndex or 0)
    if not seat then return false end
    local ok, sc = pcall(function() return seat.SeatedCharacter end)
    return ok and valid(sc) and sameObj(sc, cop.char)
end

-- Saída animada do jogo (UNeroVehicleDismountAsyncAction, verificada em NPC no MafiaCarTheft).
-- Ao vivo, com EjectAllCharacters direto, um policial ejetado às vezes morria na hora ou ficava sem
-- controller. A equipe sai pela animação; quem ainda estiver sentado depois de
-- CrewDismountTimeoutSec é ejetado.
local function crewStartDismount(car)
    local act = cdo("/Script/Nero.Default__NeroVehicleDismountAsyncAction")
    if not act then return false end
    local any = false
    for _, cop in ipairs(car.crew) do
        if cop.phase == "seated" and charAlive(cop.char) then
            local ok = pcall(function()
                local a = act:DismountCharacterFromVehicle(cop.char, cop.char, true, true)
                if valid(a) then a:Activate() end
            end)
            any = any or ok
        end
    end
    return any
end

local function crewDismount(car, ctx)
    local seats = seatsOf(car.vehicle)
    local stillSeated = false
    for _, cop in ipairs(car.crew) do
        if cop.phase == "seated" and inSeat(car, cop) then stillSeated = true end
    end
    if seats and stillSeated then pcall(function() seats:EjectAllCharacters() end) end
    local holdIndex = 0
    for _, cop in ipairs(car.crew) do
        if cop.phase == "seated" or cop.phase == "boarding" then
            holdIndex = holdIndex + 1
            if car.block then
                local hp = car.blockHold and car.blockHold[holdIndex]
                if hp then
                    cop.holdPos, cop.holdYaw, cop.role = hp, car.blockFaceYaw, "blocker"
                end
            end
            cop.car = nil
            cop.phase, cop.t0, cop.orderAt = "arming", ctx.t, ctx.t
            cop.dismountedAt = ctx.t
        end
    end
    car.crew = {}
end

local function updateCar(car, ctx)
    verifyRefs(car, CAR_REFS)
    if car.phase == "gone" then return false end

    if car.phase == "spawning" then
        if car.spawnerLost then destroyCar(car, "spawner sumiu"); return false end
        local v = spawnedInstance(car.spawner)
        if v then
            track(car, "vehicle", v)
            addTag(v, CONFIG.ActorTag)
            local vl, vr = v:K2_GetActorLocation(), v:K2_GetActorRotation()
            if car.block then
                -- Posições atrás da viatura atravessada, no referencial da direção de marcha do
                -- jogador (a viatura nasce perpendicular a ela).
                local m = car.blockMoveYaw or 0
                local fx, fy = math.cos(m), math.sin(m)
                local rx, ry = -fy, fx
                car.blockHold = {
                    vec(vl.X - fx * 250 - rx * 150, vl.Y - fy * 250 - ry * 150, vl.Z + 20),
                    vec(vl.X - fx * 250 + rx * 150, vl.Y - fy * 250 + ry * 150, vl.Z + 20),
                }
                car.blockFaceYaw = math.deg(m) + 180
            end
            -- Equipe: spawners de policial ao lado do carro; senta no tick seguinte.
            for i = 1, CONFIG.CrewPerCar do
                local side = math.rad(vr.Yaw + (i % 2 == 1 and 90 or -90))
                local sp = spawnSpawner(pick(CONFIG.CopSpawners), vec(vl.X + math.cos(side) * 300, vl.Y + math.sin(side) * 300, vl.Z + 100), vr)
                if sp then
                    local cop = newCop(sp, ctx.t, car)
                    cop.seatIndex = i - 1
                    cop.role = car.role or "lead"
                    car.crew[#car.crew + 1] = cop
                end
            end
            car.phase, car.t0 = "crew", ctx.t
        elseif ctx.t - car.t0 > CONFIG.SpawnTimeoutSec then
            destroyCar(car, "timeout de spawn"); return false
        end
        return true
    end

    if not alive(car.vehicle) then destroyCar(car, "veículo inválido"); return false end
    local vl = car.vehicle:K2_GetActorLocation()
    car.lastLoc = vl

    if isPlayerVehicle(car.vehicle) then
        -- O jogador tomou a viatura: o mod a esquece (sem destruir).
        crewDismount(car, ctx)
        detachAndDestroySpawner(car.spawner, car.vehicle); car.spawner = nil
        destroyActor(car.holder)
        -- MafiaTraffic (se presente): protege a viatura tomada pelo jogador para o mod dele não
        -- destruí-la/reciclar como tráfego. API opcional, chamada por rawget + type-check.
        local tr = rawget(_G, "MafiaTraffic")
        if type(tr) == "table" and type(tr.ProtectVehicle) == "function" then
            pcall(tr.ProtectVehicle, car.vehicle, CONFIG.PlayerVehicleProtectSec or 600)
        end
        addTag(car.vehicle, CONFIG.PlayerVehicleTag)
        log("viatura tomada pelo jogador")
        return false
    end

    if car.phase == "crew" then
        local ready = true
        for _, cop in ipairs(car.crew) do
            if cop.phase == "boarding" and alive(cop.char) then
                local seat = seatAt(car.vehicle, cop.seatIndex or 0)
                if seat then
                    seat:EnterSeat(cop.char)
                    cop.phase = "seated"
                    detachAndDestroySpawner(cop.spawner, cop.char); cop.spawner = nil
                end
            elseif cop.phase == "spawning" then
                ready = false
            end
        end
        if ctx.t - car.t0 > CONFIG.SpawnTimeoutSec then ready = true end
        local hasDriver = false
        for _, cop in ipairs(car.crew) do
            -- Motorista VIVO: um policial sentado já morto não pode levar a viatura (antes o
            -- carro partia e só era parado no ramo "chasing"; agora já nasce abandonado).
            if cop.phase == "seated" and cop.seatIndex == 0 and charAlive(cop.char) then hasDriver = true end
        end
        if ready then
            if not hasDriver then
                -- Sem motorista vivo: NÃO destrói na hora. Solta o spawner, freia e deixa a
                -- viatura como carro abandonado/cenário do crime (a equipe morta continua
                -- sendo tratada pelo updateCop normal, ainda sentada).
                detachAndDestroySpawner(car.spawner, car.vehicle); car.spawner = nil
                stopCar(car)
                car.phase, car.t0, car.movedAt, car.abandonedAt = "parked", ctx.t, ctx.t, ctx.t
                log("viatura abandonada (sem motorista vivo)")
                return true
            end
            -- O carro fica com o spawner solto: vira ator independente.
            detachAndDestroySpawner(car.spawner, car.vehicle); car.spawner = nil
            for _, cop in ipairs(car.crew) do
                if cop.phase == "seated" and not leaving() then armCop(cop.char, ctx.player, S.status == "seen") end
            end
            if car.block then
                -- Bloqueio: a viatura já está atravessada e parada; a equipe desce e se posiciona.
                stopCar(car)
                car.phase, car.t0, car.movedAt = "stopping", ctx.t, ctx.t
                log("bloqueio de rua posicionado")
                return true
            end
            local holder, spline = makePathHolder()
            if not holder then log("sem spline para a viatura"); destroyCar(car, "sem spline"); return false end
            track(car, "holder", holder); car.spline = spline
            car.phase, car.t0, car.movedAt = "chasing", ctx.t, ctx.t
            driveCar(car, ctx)
        end
        return true
    end

    -- Motorista morreu ou saiu: a equipe que sobrou desce.
    local driverOk = false
    for _, cop in ipairs(car.crew) do
        if cop.phase == "seated" and cop.seatIndex == 0 and charAlive(cop.char) then driverOk = true end
    end

    if leaving() then
        if car.phase ~= "leaving" then car.phase, car.t0 = "leaving", ctx.t; stopCar(car) end
        local hidden = not inView(ctx.camLoc, ctx.camFwd, vl)
        if hidden and (dist2(vl, ctx.playerLoc) > CONFIG.LeaveDespawnDistance or ctx.t - car.t0 > CONFIG.LeaveMaxSec) then
            destroyCar(car, "fim da perseguição"); return false
        end
        return true
    end

    if car.phase == "leaving" then car.phase = (#car.crew > 0) and "chasing" or "parked"; car.movedAt = ctx.t end

    if car.phase == "chasing" then
        if not driverOk then
            stopCar(car)
            car.phase, car.t0 = "stopping", ctx.t
            car.abandonedAt = car.abandonedAt or ctx.t   -- motorista morreu/saiu: vira cenário
            return true
        end
        local d = dist2(vl, ctx.playerLoc)
        if hiddenAndFar(vl, ctx, CONFIG.CarRelocateDistance) then destroyCar(car, "longe"); return false end
        if car.prevLoc and dist2(car.prevLoc, vl) > 150 then car.movedAt = ctx.t end
        car.prevLoc = vl
        if d < CONFIG.CarArriveDistance and not ctx.playerInVehicle then
            stopCar(car); car.phase, car.t0 = "stopping", ctx.t
            dbg("viatura chegou: freando")
            return true
        end
        -- Sem contato: chegou à área de busca, a equipe desce e procura a pé.
        if S.status ~= "seen" and S.lkp and dist2(vl, S.lkp) < CONFIG.CarArriveDistance then
            stopCar(car); car.phase, car.t0 = "stopping", ctx.t
            dbg("viatura na área de busca: equipe desce")
            return true
        end
        if ctx.t - car.movedAt > CONFIG.CarStuckSec then
            stopCar(car); car.phase, car.t0 = "stopping", ctx.t
            dbg("viatura presa: freando")
            return true
        end
        if ctx.t - (car.repathAt or 0) > CONFIG.CarRepathSec or car.lastStatus ~= S.status then
            car.lastStatus = S.status
            try("driveCar", driveCar, car, ctx)
        end
        return true
    end

    -- stopping: freia e só tira a equipe parada. Ao vivo, a equipe ejetada com a viatura ainda a
    -- 24 km/h teve um policial morto na hora (atropelado pela própria viatura, provavelmente).
    if car.phase == "stopping" then
        local speed = 0
        pcall(function() speed = math.abs(car.vehicle:GetSpeedometerVelocity()) end)
        if speed < CONFIG.CarDismountMaxSpeed or ctx.t - car.t0 > 4 then
            if crewStartDismount(car) then
                car.phase, car.t0 = "dismounting", ctx.t
                dbg("equipe saindo (animação)")
            else
                crewDismount(car, ctx); car.phase = "parked"
                dbg("equipe ejetada")
            end
        end
        return true
    end
    if car.phase == "dismounting" then
        local seated = 0
        for _, cop in ipairs(car.crew) do
            if cop.phase == "seated" and inSeat(car, cop) then seated = seated + 1 end
        end
        if seated == 0 or ctx.t - car.t0 > CONFIG.CrewDismountTimeoutSec then
            crewDismount(car, ctx); car.phase = "parked"
            dbg("equipe desceu" .. (seated > 0 and " (ejetados " .. seated .. ")" or ""))
        end
        return true
    end

    -- parked: carro vazio. Viatura largada pela equipe (equipe viva desceu para procurar) usa a
    -- regra antiga: some fora da vista e a LeaveDespawnDistance*2. Viatura ABANDONADA (equipe
    -- morta / sem motorista) fica como cenário do crime: só some se TODAS valerem — jogador
    -- fora, veículo válido e não protegido (inclusive pelo MafiaTraffic), fora da vista além de
    -- AbandonedCarDespawnDistance e abandonada há mais de AbandonedCarDespawnSec.
    if car.abandonedAt ~= nil then
        if isProtectedByTraffic(car.vehicle) then return true end
        local age = ctx.t - (car.abandonedAt or car.t0 or ctx.t)
        if hiddenAndFar(vl, ctx, CONFIG.AbandonedCarDespawnDistance)
            and age > (CONFIG.AbandonedCarDespawnSec or 300) then
            destroyCar(car, "abandonada fora da vista"); return false
        end
        return true
    end
    if hiddenAndFar(vl, ctx, CONFIG.LeaveDespawnDistance * 2) then destroyCar(car, "vazia fora da vista"); return false end
    return true
end

---------------------------------------------------------------------------
-- Visão: algum policial do mod vê o jogador?
---------------------------------------------------------------------------
-- Atualiza cop.seesPlayer (agora) e cop.lastSawAt. Devolve true se algum policial viu o jogador
-- há menos de SeenMemorySec (memória curta: um frame sem linha de visão não "perde" o jogador).
local function anyCopSees(ctx)
    local recent = false
    for _, cop in ipairs(S.cops) do
        cop.seesPlayer = false
        if cop.char and (cop.phase == "active" or cop.phase == "seated") then
            local maxD = cop.phase == "seated" and CONFIG.CarSightDistance or CONFIG.CopSightDistance
            local saw, how = perceives(cop.char, ctx, maxD)
            if saw then cop.seesPlayer, cop.seenBy, cop.lastSawAt = true, how, ctx.t end
            if cop.lastSawAt and ctx.t - cop.lastSawAt <= CONFIG.SeenMemorySec then recent = true end
        end
    end
    return recent
end

---------------------------------------------------------------------------
-- Nível de procurado
---------------------------------------------------------------------------
local function levelForHeat(h)
    local lv = 0
    for i, th in ipairs(CONFIG.LevelThresholds) do if h >= th and i <= CONFIG.MaxLevel then lv = i end end
    return lv
end

local hudRefresh -- declarado adiante

local function setLevel(lv, reason)
    lv = math.max(0, math.min(CONFIG.MaxLevel, lv))
    if lv == S.level then return end
    local up = lv > S.level
    S.level = lv
    S.escapeFor = 0
    S.levelSince = now()
    if lv == 0 then
        S.lkp, S.status = nil, "none"
        S.reports = {}                  -- denúncias pendentes não ressuscitam a caçada
        S.escalateAt, S.dispatchAt = nil, nil
        S.searchShrink, S.vehicleShrinkUsed = 1, false
        S.question = nil
    end
    if lv == 0 then S.heat = 0 elseif not up then S.heat = CONFIG.LevelThresholds[lv] end
    log(string.format("nível %d (%s)", lv, reason))
    if hudRefresh then pcall(hudRefresh, true) end
end

-- Contato: o jogador foi visto (por policial ou por testemunha de crime) em loc agora.
local function markSeen(loc, t)
    S.lkp = vec(loc.X, loc.Y, loc.Z)
    S.lastSeenAt = t
    S.escapeFor = 0
    S.status = "seen"
end

local function addHeat(amount, reason, loc)
    if amount <= 0 then return end
    S.heat = math.min(CONFIG.MaxHeat, S.heat + amount)
    local lv = levelForHeat(S.heat)
    if lv > S.level then setLevel(lv, reason) end
    -- A LKP não vem mais daqui: a denúncia amadurece depois (ver reportCrime/updateReports).
    dbg(string.format("calor %.0f (+%.0f, %s)", S.heat, amount, reason))
end

-- Civis vivos perto do crime. Só devolve dados simples (endereço, nome, posição); nenhum
-- UObject é guardado — a revalidação e o interrogatório reencontram o ator pelo endereço/nome.
local function civilianList()
    local list = {}
    for _, civ in ipairs(actorsOfClass(CONFIG.CivilianClass)) do
        if alive(civ) then
            local ok, l = pcall(function() return civ:K2_GetActorLocation() end)
            if ok and l and type(l.X) == "number" then
                list[#list + 1] = {
                    obj = civ, addr = addrOf(civ), name = nameOf(civ),
                    loc = vec(l.X, l.Y, l.Z), alive = charAlive(civ, true),
                }
            end
        end
    end
    return list
end

local function findCivilian(snap, addr, name)
    if not addr then return nil end
    for _, w in ipairs(snap) do
        if w.addr == addr and (name == nil or w.name == name) then return w end
    end
    return nil
end

local function infoOf(actor)
    if not alive(actor) then return nil end
    local ok, l = pcall(function() return actor:K2_GetActorLocation() end)
    if not ok or not l or type(l.X) ~= "number" then return nil end
    return { addr = addrOf(actor), name = nameOf(actor), loc = vec(l.X, l.Y, l.Z), alive = charAlive(actor, true) }
end

-- Testemunhas civis vivas no raio do crime (o próprio alvo não conta). Devolve a contagem e a
-- testemunha viva mais perto (para a denúncia e para o interrogatório).
local function civilianWitnesses(loc, radius, exceptAddr)
    local n, nearest, bestD = 0, nil, math.huge
    for _, w in ipairs(civilianList()) do
        if w.alive and w.addr ~= exceptAddr then
            local d = dist2(w.loc, loc)
            if d <= radius then
                n = n + 1
                if d <= bestD then nearest, bestD = w, d end
            end
        end
    end
    return n, nearest
end

local function locOf(data, player)
    local l = type(data) == "table" and data.location or nil
    if type(l) == "table" and type(l.X) == "number" then return l end
    if type(l) == "userdata" then
        local ok, t = pcall(function() return vec(l.X, l.Y, l.Z) end)
        if ok and type(t.X) == "number" then return t end
    end
    if alive(player) then return player:K2_GetActorLocation() end
    return nil
end

-- Crime vindo do barramento ou do próprio mod. Roda dentro do emit (game thread).
-- O calor sobe na hora; a LKP não. A denúncia entra numa fila e só amadurece depois:
--   * policial do mod viu o crime -> rádio imediato (CopReportDelaySec);
--   * testemunha civil -> ReportDelaySec (a testemunha é revalidada antes de cancelar);
--   * sem testemunha, mas com calor (cop_killed/vehicle_exploded) -> denúncia anônima atrasada.
local queueReport -- declarado adiante; reportCrime enfileira a denúncia
local emitPolice  -- declarado adiante (barramento)
local function reportCrime(kind, data)
    if not S.active then return end
    local rule = CONFIG.Crimes[kind]
    if not rule then return end
    -- Atribuição (MafiaVehicleDamage): explosão ou morte que não veio do jogador não é crime dele.
    -- civilian_killed do MafiaCivilianCombat não traz byPlayer; a vítima de explosão é consultada
    -- no MafiaVehicleDamage (KillInfo), que marca quem ele matou e se o jogador causou.
    if type(data) == "table" then
        local byPlayer = data.byPlayer
        if byPlayer == nil and kind == "civilian_killed" then
            local vd = rawget(_G, "MafiaVehicleDamage")
            if type(vd) == "table" and type(vd.KillInfo) == "function" then
                local okK, info = pcall(vd.KillInfo, data.victim)
                if okK and type(info) == "table" then byPlayer = info.byPlayer end
            end
        end
        if kind == "shots_fired" and byPlayer == false then
            -- Fogo cruzado de NPC (o MCC emite para todo atirador): nunca sobe o procurado.
            -- Log throttled: uma rajada não pode encher o UE4SS.log.
            local tn = now()
            if not S.lastNpcShotLogAt or tn - S.lastNpcShotLogAt >= 5 then
                S.lastNpcShotLogAt = tn
                log("tiro de NPC ignorado (não foi o jogador)")
            end
            return
        end
        -- MafiaEvents: legítima defesa durante um evento de rua (hostil do evento engajado ou
        -- fugindo, ou logo depois). Módulo ausente ou com erro -> o tiro conta como sempre.
        if kind == "shots_fired" then
            local ME = rawget(_G, "MafiaEvents")
            if type(ME) == "table" and type(ME.SelfDefenseActive) == "function" then
                local okSD, sd = pcall(ME.SelfDefenseActive)
                if okSD and sd == true then
                    local tn = now()
                    if not S.lastSelfDefenseLogAt or tn - S.lastSelfDefenseLogAt >= 5 then
                        S.lastSelfDefenseLogAt = tn
                        log("tiro ignorado (legítima defesa em evento)")
                    end
                    return
                end
            end
        end
        if byPlayer == false then
            log(string.format("%s ignorado (não foi o jogador)", kind))
            return
        end
        if kind == "vehicle_exploded" and byPlayer ~= true then return end
        -- MafiaEconomy: só a venda suspeita (carro roubado com procurado) de carro não comprado.
        if kind == "vehicle_sold" and (data.suspicious ~= true or data.origin == "bought") then return end
    end
    local t = now()
    if rule.cooldown > 0 and S.lastCrime[kind] and t - S.lastCrime[kind] < rule.cooldown then return end
    local player = GS.GetPlayer()
    if not alive(player) then return end
    local playerLoc = player:K2_GetActorLocation()
    local loc = locOf(data, player)
    if not loc then return end
    local victimAddr = type(data) == "table" and addrOf(data.victim) or nil
    if kind == "car_stolen" and type(data) == "table" and alive(data.driver) then victimAddr = nil end -- o motorista viu
    local civs, witness = civilianWitnesses(loc, rule.radius, victimAddr)
    if kind == "car_stolen" and type(data) == "table" and alive(data.driver) then
        civs = civs + 1
        witness = witness or infoOf(data.driver)
    end
    if kind == "civilian_threatened" and type(data) == "table" and alive(data.victim) then
        civs = civs + 1
        witness = witness or infoOf(data.victim)
    end
    local copSaw = false
    for _, cop in ipairs(S.cops) do if cop.seesPlayer then copSaw = true; break end end
    local factor
    if rule.copOnly then
        -- contraband_seen: igual ao desmanche, mas sem denúncia anônima e sem multiplicador.
        local copNear = copSaw
        if not copNear then
            for _, cop in ipairs(S.cops) do
                if alive(cop.char) then
                    local okL, l = pcall(function() return cop.char:K2_GetActorLocation() end)
                    if okL and l and dist2(l, loc) <= rule.radius then copNear = true; break end
                end
            end
        end
        if not copNear then
            dbg(kind .. " sem policial por perto: não conta")
            return
        end
        factor = 1
        copSaw = true -- rádio do policial (CopReportDelaySec)
        civs, witness = 0, nil
    elseif kind == "vehicle_sold" then
        -- Desmanche (MafiaEconomy): civis não denunciam. Conta só com policial do mod vendo o
        -- jogador ou a menos de rule.radius do local, ou com a chance de denúncia anônima.
        local copNear = copSaw
        if not copNear then
            for _, cop in ipairs(S.cops) do
                if alive(cop.char) then
                    local okL, l = pcall(function() return cop.char:K2_GetActorLocation() end)
                    if okL and l and dist2(l, loc) <= rule.radius then copNear = true; break end
                end
            end
        end
        local roll = rawget(_G, "POLICE_SOLD_ROLL") or math.random() -- teste: força o sorteio
        if copNear then factor = CONFIG.CopWitnessMultiplier
        elseif roll < CONFIG.FenceTipChance then factor = 1
        else
            log("venda suspeita no desmanche sem policial por perto: sem denúncia")
            return
        end
        civs, witness = 0, nil -- denúncia do desmanche é anônima (ou rádio do policial)
    elseif copSaw then factor = CONFIG.CopWitnessMultiplier
    elseif civs > 0 then factor = 1
    else factor = rule.unwitnessed end
    factor = factor * (CONFIG.DifficultyHeat[CONFIG.Difficulty] or 1)
    S.lastCrime[kind] = t
    log(string.format("crime %s: %d testemunhas civis%s -> +%.0f", kind, civs, copSaw and ", policial viu" or "", rule.heat * factor))
    addHeat(rule.heat * factor, kind, playerLoc)
    if factor <= 0 then return end
    local rep = {
        kind = kind, loc = vec(loc.X, loc.Y, loc.Z), at = t, heat = rule.heat * factor,
        radius = rule.radius,
    }
    if copSaw then
        rep.copSaw = true
        rep.due = t + CONFIG.CopReportDelaySec
    elseif witness and witness.alive then
        rep.witnessAddr, rep.witnessName = witness.addr, witness.name
        rep.due = t + CONFIG.ReportDelaySec
    else
        rep.anonymous = true
        rep.due = t + CONFIG.ReportDelaySec
    end
    queueReport(rep)
end

-- Fila de denúncias (teto MaxPendingReports; a mais antiga sai). Só dados simples.
queueReport = function(rep)
    if #S.reports >= CONFIG.MaxPendingReports then
        local dropped = table.remove(S.reports, 1)
        log("fila de denúncias cheia: descartada " .. tostring(dropped and dropped.kind))
    end
    S.reports[#S.reports + 1] = rep
    S.lastReportAt = rep.at
    local who = rep.copSaw and "policial viu"
        or (rep.witnessName and ("testemunha " .. tostring(rep.witnessName)) or "anônima")
    log(string.format("denúncia %s (%s): amadurece em %.1f s", rep.kind, who, rep.due - rep.at))
end

-- Testemunha viva? Reencontra pelo endereço/nome (nunca guarda UObject). Se a original morreu,
-- outra testemunha viva no raio do crime mantém a denúncia.
local function witnessStillValid(rep, snap)
    if rep.anonymous or rep.copSaw then return true end
    local w = findCivilian(snap, rep.witnessAddr, rep.witnessName)
    if w and w.alive then return true end
    for _, other in ipairs(snap) do
        if other.alive and other.addr ~= rep.witnessAddr and dist2(other.loc, rep.loc) <= rep.radius then
            rep.witnessAddr, rep.witnessName = other.addr, other.name
            log("denúncia " .. rep.kind .. ": testemunha original sumiu; outra viva assume")
            return true
        end
    end
    return false
end

-- Denúncia madura: LKP = local do crime, estado "dispatched", primeiros carros após
-- DispatchDelaySec. Se o jogador já está visível, a LKP atual (mais nova) vence.
local function dispatchReport(rep, t)
    if S.level <= 0 then
        log("denúncia " .. rep.kind .. " chegou tarde (nível 0): descartada")
        return
    end
    if S.status == "seen" then
        log("denúncia " .. rep.kind .. " com o jogador visível: LKP mantida na posição atual")
        return
    end
    local was = S.status == "dispatched"
    S.lkp = vec(rep.loc.X, rep.loc.Y, rep.loc.Z)
    S.status = "dispatched"
    S.escapeFor = 0
    if not was then
        S.dispatchAt = t
        S.lastSeenAt = t
        S.searchR = (CONFIG.SearchRadius[S.level] or 9000) * (S.searchShrink or 1)
        uiToast(CONFIG.DispatchToast, 3, "warn")
        log(string.format("despacho: %s em %.0f,%.0f (CENTRAL avisada)", rep.kind, rep.loc.X, rep.loc.Y))
    else
        -- Várias denúncias no mesmo tick: a última LKP vence, sem reiniciar o prazo do despacho.
        log("denúncia " .. rep.kind .. ": LKP atualizada para o local mais recente")
    end
end

-- Roda no tick. Em ordem de criação: a denúncia mais nova despachada por último vence a LKP.
-- Evento no barramento _G.MFR (resolvido na hora). Ouvintes rodam em pcall no próprio emit.
emitPolice = function(event, data)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then pcall(bus.emit, event, data) end
end

local function updateReports(t)
    if #S.reports == 0 then return end
    local snap = nil
    local keep = {}
    for _, rep in ipairs(S.reports) do
        if rep.due > t then
            keep[#keep + 1] = rep
        elseif S.level <= 0 then
            log("denúncia " .. rep.kind .. " cancelada (nível 0)")
        else
            local ok = true
            if not (rep.anonymous or rep.copSaw) then
                snap = snap or civilianList()
                ok = witnessStillValid(rep, snap)
                if not ok then log("denúncia " .. rep.kind .. " cancelada (testemunha morta)") end
            end
            if ok then
                -- Contrato Fatia A: só números/strings/booleanos no evento (nada de UObject).
                emitPolice("crime_reported", {
                    kind = tostring(rep.kind), level = tonumber(S.level) or 0,
                    witness = (rep.witnessAddr ~= nil) or rep.copSaw == true,
                    anonymous = rep.anonymous == true,
                })
                dispatchReport(rep, t)
            end
        end
    end
    S.reports = keep
end

---------------------------------------------------------------------------
-- Interrogatório proxy (nível 1) e posição do bloqueio
---------------------------------------------------------------------------
-- Ameaçar a testemunha é opcional (MCC_API): ela pode ficar parada ou entrar em pânico.
-- Não mexe no calor; só no comportamento do civil.
local function threatWitness(civ, fromLoc)
    local mcc = rawget(_G, "MCC_API")
    if type(mcc) == "table" and type(mcc.threatenCivilian) == "function" then
        pcall(mcc.threatenCivilian, civ, fromLoc)
    end
end

-- Encerra o interrogatório. keepBrainPause=true quando o chamador já controla a pausa
-- (ex.: o policial está "leaving" no nível 0).
local function clearQuestion(cop, keepBrainPause)
    if not cop.questionPhase then return end
    cop.questionPhase, cop.questionUntil, cop.questionMoveAt = nil, nil, nil
    cop.questionWitness, cop.questionWitnessAddr, cop.questionWitnessName = nil, nil, nil
    if not keepBrainPause and not leaving() and alive(cop.char) then
        pcall(pauseBrain, cop.char, false)
    end
end

-- Passo do interrogatório: "walking" (vai até a testemunha) e "talking" (encara, anima, fala).
-- Retorna true enquanto o policial está ocupado (a busca normal não manda ele embora).
questionStep = function(cop, ctx)
    if not cop.questionPhase then return false end
    if S.level ~= 1 or not alive(cop.char) or not charAlive(cop.char) then
        clearQuestion(cop)
        return false
    end
    local c = controllerOf(cop.char)
    if cop.questionPhase == "walking" then
        local w = cop.questionWitness
        if not w then clearQuestion(cop); return false end
        local okL, l = pcall(function() return cop.char:K2_GetActorLocation() end)
        if not okL or not l then clearQuestion(cop); return false end
        if dist2(l, w.loc) <= CONFIG.Question.TalkDistance then
            -- Revalida a testemunha pelo endereço/nome antes de encarar (nunca UObject guardado).
            local snap = civilianList()
            local civ = findCivilian(snap, cop.questionWitnessAddr, cop.questionWitnessName)
            if not (civ and civ.alive) then
                log("interrogatório cancelado (testemunha sumiu)")
                clearQuestion(cop)
                return false
            end
            if c then pcall(function() c:StopMovement() end) end
            pcall(pauseBrain, cop.char, true)
            local look = civ.loc
            if c then
                pcall(function()
                    c:SetControlRotation({ Pitch = 0, Yaw = math.deg(math.atan(look.Y - l.Y, look.X - l.X)), Roll = 0 })
                end)
            end
            local anim = ensureQuestionAnim()
            if anim and alive(cop.char) then
                pcall(function() cop.char:PlayAnimMontage(anim, 1.0, FName("None")) end)
            end
            uiToast(CONFIG.Question.Line, CONFIG.Question.DurationSec, "info")
            if math.random() < CONFIG.Question.PanicChance then
                threatWitness(civ.obj, vec(l.X, l.Y, l.Z))
            end
            cop.questionPhase = "talking"
            cop.questionUntil = ctx.t + CONFIG.Question.DurationSec
            log("interrogatório: policial encarando a testemunha")
        elseif not cop.questionMoveAt or ctx.t - cop.questionMoveAt > 2 then
            cop.questionMoveAt = ctx.t
            if c then
                pcall(function()
                    c:MoveToLocation(vec(w.loc.X, w.loc.Y, w.loc.Z), 150, false, true, true, false, nil, true)
                end)
            end
        end
        return true
    end
    if cop.questionPhase == "talking" then
        if ctx.t >= (cop.questionUntil or 0) then
            clearQuestion(cop)
            return false
        end
        return true
    end
    clearQuestion(cop)
    return false
end

-- Bloqueio: a equipe desce e fica ao lado/atrás da viatura atravessada até o jogador se
-- aproximar; depois a IA de combate do jogo assume. Só vale para a equipe do bloqueador.
holdStep = function(cop, ctx)
    if not cop.holdPos or cop.holdDone then return false end
    local okL, l = pcall(function() return cop.char:K2_GetActorLocation() end)
    if not okL or not l then cop.holdDone = true; return false end
    if dist2(l, cop.holdPos) <= 250 then
        cop.holdDone = true
        local c = controllerOf(cop.char)
        if c then
            pcall(function()
                c:StopMovement()
                if cop.holdYaw then
                    c:SetControlRotation({ Pitch = 0, Yaw = cop.holdYaw, Roll = 0 })
                end
            end)
        end
        return false
    end
    if not cop.holdMoveAt or ctx.t - cop.holdMoveAt > 2 then
        cop.holdMoveAt = ctx.t
        local c = controllerOf(cop.char)
        if c then
            pcall(function()
                c:MoveToLocation(vec(cop.holdPos.X, cop.holdPos.Y, cop.holdPos.Z), 150, false, true, true, false, nil, true)
            end)
        end
    end
    return true
end

---------------------------------------------------------------------------
-- Indicador na tela (UserWidget + WidgetTree + CanvasPanel + VerticalBox em código)
--   Duas camadas, como a UI nativa: título branco 20px, nível na cor do estado e status
--   18px em cinza médio (Brand_GreyMedium). Sem painel; fonte/sombra vêm do MafiaUI.
---------------------------------------------------------------------------
local function hudText(tree, kind)
    local tbCls, borderCls = cdo("/Script/UMG.TextBlock"), cdo("/Script/UMG.Border")
    if not (tbCls and borderCls) then error("TextBlock/Border ausentes") end
    local text = StaticConstructObject(tbCls, tree, 0)
    local box = StaticConstructObject(borderCls, tree, 0)
    if not (valid(text) and valid(box)) then error("texto do HUD não construído") end
    text:SetJustification(2) -- ETextJustify::Right
    box:SetBrushColor({ R = 0, G = 0, B = 0, A = 0 }) -- sem fundo: só o texto aparece
    box:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
    box:SetContent(text)
    local m = mafiaUI()
    -- true = só fonte/tamanho/sombra; a cor entra pela Border (FLinearColor direto).
    if m then pcall(m.StyleText, text, kind, true) end
    return text, box
end

local function hudDestroy()
    local h = S.hud
    if valid(h.widget) then pcall(function() h.widget:RemoveFromParent() end) end
    S.hud = {}
    S.nativeAlertKey = nil
    local m = mafiaUI()
    if m and type(m.NativeRelease) == "function" then pcall(m.NativeRelease, "wanted") end
end

local function hudEnsure()
    local h = S.hud
    if valid(h.widget) and valid(h.title) and valid(h.level) and valid(h.status) then return true end
    if h.failedAt and (S.t or 0) - h.failedAt < 30 then return false end
    local ok, err = pcall(function()
        local gs, world = GS.GetGameplayStatics(), GS.GetWorld()
        local gi = gs:GetGameInstance(world)
        if not valid(gi) then error("sem GameInstance") end
        local uw, wt = cdo("/Script/UMG.UserWidget"), cdo("/Script/UMG.WidgetTree")
        local cp = cdo("/Script/UMG.CanvasPanel")
        local vb, hb = cdo("/Script/UMG.VerticalBox"), cdo("/Script/UMG.HorizontalBox")
        if not (uw and wt and cp and vb and hb) then error("classes UMG ausentes") end
        local w = StaticConstructObject(uw, gi, 0)
        if not valid(w) then error("UserWidget não construído") end
        local tree = StaticConstructObject(wt, w, 0)
        if not valid(tree) then error("WidgetTree não construída") end
        w.WidgetTree = tree
        local canvas = StaticConstructObject(cp, tree, 0)
        tree.RootWidget = canvas
        local vbox = StaticConstructObject(vb, tree, 0)
        local row = StaticConstructObject(hb, tree, 0)
        if not (valid(canvas) and valid(vbox) and valid(row)) then error("Canvas/Box não construídos") end
        local slot = canvas:AddChildToCanvas(vbox)
        if valid(slot) then
            slot:SetAnchors({ Minimum = { X = 1, Y = 0 }, Maximum = { X = 1, Y = 0 } })
            slot:SetAlignment({ X = 1, Y = 0 })
            slot:SetAutoSize(true)
            slot:SetPosition(CONFIG.HudPosition)
        end
        vbox:SetRenderScale({ X = CONFIG.HudScale, Y = CONFIG.HudScale })
        vbox:SetRenderTransformPivot({ X = 1, Y = 0 }) -- escala a partir do canto superior direito
        -- Linha 1: PROCURADO (branco) + nível (cor do estado). Linha 2: status (cinza médio).
        local title, titleBox = hudText(tree, "body")
        local level, levelBox = hudText(tree, "body")
        local status, statusBox = hudText(tree, "hint")
        local rs = vbox:AddChildToVerticalBox(row)
        if valid(rs) then
            rs:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 2 })
            pcall(function() rs:SetHorizontalAlignment(3) end) -- HAlign_Right: linha 1 na direita
        end
        local ts = row:AddChildToHorizontalBox(titleBox)
        if valid(ts) then ts:SetPadding({ Left = 0, Top = 0, Right = 8, Bottom = 0 }) end
        row:AddChildToHorizontalBox(levelBox)
        local ss = vbox:AddChildToVerticalBox(statusBox)
        if valid(ss) then pcall(function() ss:SetHorizontalAlignment(3) end) end -- idem, linha 2
        title:SetText(FText(CONFIG.HudTitle))
        titleBox:SetContentColorAndOpacity(CONFIG.HudColor)
        levelBox:SetContentColorAndOpacity(CONFIG.HudColors.idle)
        statusBox:SetContentColorAndOpacity(CONFIG.HudStatusColor)
        w:AddToViewport(50)
        w:SetVisibility(1) -- Collapsed até ter nível
        S.hud = { widget = w, title = title, titleBox = titleBox,
                  level = level, levelBox = levelBox, status = status, statusBox = statusBox,
                  lastLevel = "", lastStatus = "", levelColor = nil, shown = false }
    end)
    if not ok then
        log("indicador na tela indisponível: " .. tostring(err))
        S.hud = { failedAt = S.t or 0 }
        return false
    end
    return true
end

hudRefresh = function(force)
    if not CONFIG.Hud then S.nativeAlertKey = nil; return end
    -- O MissionHUD nativo mostra o procurado; esconde a HUD antiga enquanto ele manda.
    local mhShows = rawget(_G, "MAFIAUI_MH_SHOWS")
    if type(mhShows) == "table" and mhShows.police == true then
        local h = S.hud
        if valid(h.widget) and h.shown then
            pcall(function() h.widget:SetVisibility(1) end)
            h.shown = false
            h.lastLevel, h.lastStatus = "", ""
        end
        S.nativeAlertKey = nil
        return
    end
    if S.level <= 0 then
        local h = S.hud
        if valid(h.widget) and h.shown then pcall(function() h.widget:SetVisibility(1) end); h.shown = false; h.lastLevel, h.lastStatus = "", "" end
        S.nativeAlertKey = nil
        return
    end
    if not hudEnsure() then return end
    local h = S.hud
    -- Nível: I/II/III (fonte nativa) ou as estrelas antigas, se HudUseStars.
    local levelText
    if CONFIG.HudUseStars then
        local on = CONFIG.HudStarOn
        -- Estrelas piscam (cheias/vazias a cada tick) quando o jogador não está sendo visto.
        if S.status ~= "seen" and CONFIG.HudBlink and S.blink then on = CONFIG.HudStarOff end
        levelText = string.rep(on, S.level) .. string.rep(CONFIG.HudStarOff, CONFIG.MaxLevel - S.level)
    else
        levelText = CONFIG.HudLevelText[S.level] or tostring(S.level)
    end
    local status
    if S.status == "pending" then
        status = CONFIG.HudPending
    elseif S.status == "dispatched" then
        status = CONFIG.HudDispatched
    elseif S.status == "escape" then
        local left = math.max(0, (CONFIG.EscapeSeconds[S.level] or 15) - S.escapeFor)
        status = string.format(CONFIG.HudEscaping, math.ceil(left))
    elseif S.status == "search" and S.lkp and S.playerLoc then
        if S.level == 1 then
            status = CONFIG.HudInvestigating
        else
            local out = math.max(0, S.searchR - dist2(S.playerLoc, S.lkp))
            status = string.format(CONFIG.HudSearching, math.ceil(out / 100))
        end
    else
        status = CONFIG.HudSeen
    end
    -- Banner nativo de EVENTO (transitório): dispara só quando nível|estado muda. O HUD UMG
    -- acima continua sendo o medidor persistente; "none" (denúncia ainda não madura) não alerta.
    if S.status ~= "none" then
        local alertKey = tostring(S.level) .. "|" .. tostring(S.status)
        if alertKey ~= S.nativeAlertKey then
            S.nativeAlertKey = alertKey
            if not uiNativeAlert(S.level, S.status, nativeAlertText(levelText, S.status, S.level)) then
                dbg("banner nativo indisponível; HUD UMG segue")
            end
        end
    else
        S.nativeAlertKey = nil
    end
    if force or levelText ~= h.lastLevel then
        h.lastLevel = levelText
        pcall(function() h.level:SetText(FText(levelText)) end)
    end
    if force or status ~= h.lastStatus then
        h.lastStatus = status
        pcall(function() h.status:SetText(FText(status)) end)
    end
    -- Nível na cor do estado, no vocabulário nativo (vermelho hostil, amarelo busca/fuga,
    -- branco à vista). Título branco e status cinza: duas camadas, sem gritar.
    local color = CONFIG.HudColors[S.status] or CONFIG.HudColors.idle
    if h.levelColor ~= color and valid(h.levelBox) then
        h.levelColor = color
        pcall(function() h.levelBox:SetContentColorAndOpacity(color) end)
    end
    if not h.shown then pcall(function() h.widget:SetVisibility(3) end); h.shown = true end -- HitTestInvisible
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function checkWorld(world)
    local wname, waddr = world:GetFullName(), addrOf(world)
    if S.worldName == wname and S.worldAddr == waddr then return end
    if #S.cops + #S.cars > 0 then log("troca de mundo: esquecendo policiais e viaturas sem tocar neles") end
    S.cops, S.cars, S.crumbs, S.live = {}, {}, {}, nil
    S.missionSubsystem, S.prevPlayer, S.playerVel, S.lastT = nil, nil, nil, nil
    S.hud = {} -- o viewport do mapa anterior já foi desmontado
    S.heat, S.level, S.escapeFor, S.lastSpawnAt, S.lastSightAt = 0, 0, 0, -math.huge, -math.huge
    S.lkp, S.status, S.lastSeenAt, S.seen = nil, "none", -math.huge, false
    S.reports, S.lastReportAt = {}, -math.huge
    S.dispatchAt, S.escalateAt, S.lastSeenStatus = nil, nil, nil
    S.lastBlockadeAt, S.lastQuestionAt = -math.huge, -math.huge
    S.searchShrink, S.vehicleShrinkUsed, S.playerVehicleAddr = 1, false, nil
    S.promptShown = false
    S.nativeAlertKey = nil
    -- Widgets Noesis não pertencem ao mundo Lua: remove do viewport antes de recriar.
    local ui = mafiaUI()
    if ui and type(ui.NativeRelease) == "function" then pcall(ui.NativeRelease) end
    S.bribeCooldownUntil = 0 -- cooldown do suborno é por sessão/mundo
    -- gameCache/questionAnim ficam: assets fixados no processo, ainda válidos.
    S.swept = false
    S.worldName, S.worldAddr = wname, waddr
end

local function prepare()
    local world = GS.GetWorld()
    if not valid(world) then return false end
    checkWorld(world)
    snapshot()
    if not S.swept then sweepOrphans(); snapshot() end
    return true
end

local function countForce()
    local foot, cars, total = 0, 0, 0
    for _, cop in ipairs(S.cops) do
        if cop.phase ~= "dead" and cop.phase ~= "leaving" and cop.phase ~= "gone" then
            total = total + 1
            if cop.car == nil then foot = foot + 1 end
        end
    end
    for _, car in ipairs(S.cars) do
        -- A viatura parada (equipe desceu) ainda conta: nova viatura só depois que ela sumir.
        -- Viatura abandonada (equipe morta) é cenário e não pode segurar a resposta: sem isto,
        -- 2-3 viaturas abandonadas bloqueiam novas viaturas por AbandonedCarDespawnSec (300 s).
        if car.phase ~= "leaving" and car.phase ~= "gone" and car.abandonedAt == nil then
            cars = cars + 1
        end
    end
    return foot, cars, total
end

---------------------------------------------------------------------------
-- Perseguição coordenada: bloqueio de rua (nível 3)
---------------------------------------------------------------------------
-- Trecho estreito do Traffic: se o módulo estiver no mesmo estado Lua, NarrowAt devolve a zona.
-- Sem ele, o bloqueio não filtra rua estreita (degrada; log no primeiro uso).
local function inNarrowZone(p)
    local tr = rawget(_G, "MafiaTraffic")
    if type(tr) == "table" and type(tr.NarrowAt) == "function" then
        local ok, z = pcall(tr.NarrowAt, p)
        return ok and z ~= nil
    end
    return false
end

-- Ponto de rua 120-220 m à frente do jogador (cone da direção de marcha), fora da vista e
-- fora de NarrowZones. Preferência: amostras de rua do MafiaTraffic. Sem elas, um ponto
-- geométrico à frente validado pelo navmesh (pedestre: verificar ao vivo).
local function blockadePoint(ctx)
    local v = S.playerVel or vec(0, 0, 0)
    local speed = math.sqrt(v.X * v.X + v.Y * v.Y)
    local yaw = (speed > 300) and math.atan(v.Y, v.X)
        or (ctx.camFwd and math.atan(ctx.camFwd.Y, ctx.camFwd.X)) or 0
    local fx, fy = math.cos(yaw), math.sin(yaw)
    local pl = ctx.playerLoc
    local tr = rawget(_G, "MafiaTraffic")
    local samples = type(tr) == "table" and type(tr.State) == "table" and tr.State.samples or nil
    local best, bestScore = nil, math.huge
    if type(samples) == "table" then
        local mid = (CONFIG.Blockade.MinDistance + CONFIG.Blockade.MaxDistance) / 2
        for _, pts in pairs(samples) do -- tabela Lua do módulo, não TMap do jogo
            if type(pts) == "table" then
                for _, q in ipairs(pts) do
                    local dx, dy = q.X - pl.X, q.Y - pl.Y
                    local d = math.sqrt(dx * dx + dy * dy)
                    if d >= CONFIG.Blockade.MinDistance and d <= CONFIG.Blockade.MaxDistance then
                        local dot = (dx * fx + dy * fy) / math.max(1, d)
                        if dot >= CONFIG.Blockade.AheadCos
                            and not inView(ctx.camLoc, ctx.camFwd, q)
                            and not inNarrowZone(q) then
                            local score = math.abs(d - mid)
                            if score < bestScore then best, bestScore = q, score end
                        end
                    end
                end
            end
        end
    end
    if best then return vec(best.X, best.Y, best.Z), yaw end
    local d = (CONFIG.Blockade.MinDistance + CONFIG.Blockade.MaxDistance) / 2
    local p = vec(pl.X + fx * d, pl.Y + fy * d, pl.Z)
    if inView(ctx.camLoc, ctx.camFwd, p) or inNarrowZone(p) then return nil end
    local nav, world = cdo("/Script/NavigationSystem.Default__NavigationSystemV1"), GS.GetWorld()
    if not (nav and valid(world)) then
        dbg("bloqueio: sem rua do tráfego e sem navmesh")
        return nil
    end
    local ok, good = pcall(function()
        local path = nav:FindPathToLocationSynchronously(world, p, pl, nil, nil)
        return valid(path) and path:IsValid() and not path:IsPartial()
    end)
    if ok and good then return p, yaw end
    dbg("bloqueio: nenhum ponto de rua à frente")
    return nil
end

-- Uma viatura atravessada por vez, cooldown 25 s, no máximo 2 viaturas (o bloqueador é uma
-- delas). A equipe desce e se posiciona; o papel fica no registro para a API de teste.
local function tryBlockade(ctx)
    if ctx.t - S.lastBlockadeAt < CONFIG.Blockade.CooldownSec then return end
    -- Só durante uma caçada de verdade (não na denúncia pendente/despacho).
    if S.status ~= "seen" and S.status ~= "search" and S.status ~= "escape" then return end
    if not S.lkp then return end
    if not ctx.playerInVehicle then return end
    local v = S.playerVel
    if not v or math.sqrt(v.X * v.X + v.Y * v.Y) < 300 then return end
    local cars, total = 0, 0
    for _, car in ipairs(S.cars) do
        if car.phase ~= "leaving" and car.phase ~= "gone" and car.abandonedAt == nil then
            cars = cars + 1
            if car.role == "blocker" then return end -- já há um bloqueador ativo
        end
    end
    for _, cop in ipairs(S.cops) do
        if cop.phase ~= "dead" and cop.phase ~= "leaving" and cop.phase ~= "gone" then total = total + 1 end
    end
    if cars >= 2 or total + CONFIG.CrewPerCar > CONFIG.MaxCops then return end
    local p, moveYaw = blockadePoint(ctx)
    if not p then return end
    local yaw = math.deg(moveYaw) + 90 -- viatura atravessada na via
    local sp = spawnSpawner(pick(CONFIG.CarSpawners),
        vec(p.X, p.Y, p.Z + CONFIG.CarSpawnZOffset), { Pitch = 0, Yaw = yaw, Roll = 0 })
    if not sp then return end
    local car = { phase = "spawning", t0 = ctx.t, crew = {}, role = "blocker", block = true,
        blockMoveYaw = moveYaw, blockYaw = yaw }
    track(car, "spawner", sp)
    S.cars[#S.cars + 1] = car
    S.lastBlockadeAt = ctx.t
    uiToast(CONFIG.Blockade.Toast, 3, "warn")
    log(string.format("bloqueio: viatura a %.0f m à frente", dist2(p, ctx.playerLoc) / 100))
end

---------------------------------------------------------------------------
-- Suborno (tecla B)
---------------------------------------------------------------------------
-- Dinheiro: MafiaEconomy do mesmo estado Lua (GetMoney/TrySpend). Sem ele, o caminho nativo
-- do BPFL_Economy (GetDinari/RemoveDinari) com leitura antes/depois. Um débito só.
local ECONOMY_PATH = "/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C"

local function nativeEconomy()
    local cls = gameAsset(ECONOMY_PATH)
    if not cls then return nil end
    local ok, d = pcall(function() return cls:GetCDO() end)
    if ok and valid(d) then return d end
    return nil
end

local function moneyOf(player)
    local eco = rawget(_G, "MafiaEconomy")
    if type(eco) == "table" and type(eco.GetMoney) == "function" then
        local ok, m = pcall(eco.GetMoney)
        if ok and type(m) == "number" then return m, "mafia_economy" end
    end
    local lib = nativeEconomy()
    if not lib then return nil, "sem economia" end
    local out = {}
    local ok = pcall(function() lib:GetDinari(player, out) end)
    if ok and type(out.Dinari) == "number" then return out.Dinari, "native" end
    return nil, "saldo ilegível"
end

local function spendMoney(player, amount)
    local eco = rawget(_G, "MafiaEconomy")
    if type(eco) == "table" and type(eco.TrySpend) == "function" then
        local ok, spent, why = pcall(eco.TrySpend, amount)
        if ok then return spent == true, why end
        return false, "falha no MafiaEconomy"
    end
    local lib = nativeEconomy()
    if not lib then return false, "economia indisponível" end
    local before = moneyOf(player)
    if not before then return false, "saldo ilegível" end
    if before < amount then return false, "saldo insuficiente" end
    local out = {}
    local ok = pcall(function() lib:RemoveDinari(amount, player, out) end)
    if not ok then return false, "falha ao debitar" end
    local after = moneyOf(player)
    log(string.format("suborno: -%d Dinari (%s -> %s)", amount, tostring(before), tostring(after)))
    if after ~= before - amount then
        log(string.format("AVISO: débito de %d deu %s -> %s", amount, tostring(before), tostring(after)))
    end
    return true
end

-- Policial do mod vivo a até 4 m, nível 1-2, sem o jogador visível e sem o policial vendo.
-- "Combate" é aproximado por "visto": não há leitura barata do estado de combate da IA.
local function findBribeCop()
    if S.level < 1 or S.level > CONFIG.Bribe.MaxLevel then return nil end
    if S.status == "seen" or S.seen then return nil end
    local player = GS.GetPlayer()
    if not alive(player) then return nil end
    local pl = player:K2_GetActorLocation()
    local best, bestD = nil, CONFIG.Bribe.Radius
    for _, cop in ipairs(S.cops) do
        if cop.phase == "active" and alive(cop.char) and charAlive(cop.char) and not cop.seesPlayer then
            local ok, l = pcall(function() return cop.char:K2_GetActorLocation() end)
            if ok and l then
                local d = dist2(l, pl)
                if d <= bestD then best, bestD = cop, d end
            end
        end
    end
    return best, bestD
end

-- Prompt do suborno (tecla B + custo do nível). Só aparece com um policial elegível.
local function updateBribePrompt(forceHide)
    local cop = nil
    if not forceHide and S.active and S.level >= 1 and S.level <= CONFIG.Bribe.MaxLevel then
        cop = findBribeCop()
    end
    if cop then
        local cost = CONFIG.Bribe.Costs[S.level] or 50
        if uiPrompt(string.format(T("Subornar (%s D)", "Bribe (%s D)"), cost), CONFIG.Bribe.Key) then S.promptShown = true end
    elseif S.promptShown then
        S.promptShown = false
        uiPrompt(nil)
    end
end

-- Tecla B / API. Recusa não cobra; sucesso cobra uma vez e zera nível/calor.
local function tryBribe()
    local ok, err = pcall(function()
        if not prepare() then return false end
        if not S.active then log("suborno: módulo inativo"); return false end
        -- Menu F12 aberto ou cinemática: não abre o prompt nem cobra.
        if playerBlocked(GS.GetPlayerController()) then return false end
        local menu = rawget(_G, "MafiaMenu")
        if type(menu) == "table" and type(menu.IsOpen) == "function" then
            local okM, open = pcall(menu.IsOpen)
            if okM and open == true then return false end
        end
        local t = now()
        if t - (S.bribePressedAt or 0) < CONFIG.Bribe.PressCooldownSec then return false end
        S.bribePressedAt = t
        if S.level < 1 then return false end
        if S.level > CONFIG.Bribe.MaxLevel then
            log("suborno: nível 3 recusa sempre")
            uiToast(T("SUBORNO: recusado", "BRIBE: refused"), 3, "warn")
            return false
        end
        if t < (S.bribeCooldownUntil or 0) then
            log(string.format("suborno em cooldown (%.0f s)", S.bribeCooldownUntil - t))
            return false
        end
        local cop = findBribeCop()
        if not cop then return false end -- longe, visto ou em combate: sem prompt, sem ação
        local cost = CONFIG.Bribe.Costs[S.level]
        local chance = CONFIG.Bribe.Chances[S.level]
        local player = GS.GetPlayer()
        if not alive(player) then return false end
        local have, source = moneyOf(player)
        if not have then
            uiToast(T("SUBORNO: economia indisponível", "BRIBE: economy unavailable"), 3, "warn")
            log("suborno: " .. tostring(source))
            return false
        end
        if have < cost then
            uiToast(T("SUBORNO: Dinari insuficientes", "BRIBE: not enough Dinari"), 3, "warn")
            log(string.format("suborno: saldo %s < %d", tostring(have), cost))
            return false
        end
        log(string.format("suborno oferecido: nível %d, %d D, chance %.0f%%", S.level, cost, chance * 100))
        if math.random() >= chance then
            -- Recusa: não cobra; o policial fica hostil e o calor sobe.
            addHeat(CONFIG.Bribe.RefusalHeat, "suborno recusado")
            pcall(makeHostile, cop.char, player)
            pcall(markSeen, player:K2_GetActorLocation(), t)
            uiToast(T("SUBORNO: recusado", "BRIBE: refused"), 3, "warn")
            log("suborno recusado: policial hostil, +" .. CONFIG.Bribe.RefusalHeat .. " de calor")
            return false
        end
        local paid, why = spendMoney(player, cost)
        if not paid then
            uiToast(T("SUBORNO: falha no pagamento", "BRIBE: payment failed"), 3, "warn")
            log("suborno: pagamento falhou (" .. tostring(why) .. ")")
            return false
        end
        S.bribeCooldownUntil = t + CONFIG.Bribe.CooldownSec
        setLevel(0, "suborno aceito")
        S.heat = 0
        uiToast(T("SUBORNO: aceito", "BRIBE: accepted"), 3, "success")
        log(string.format("suborno aceito: -%d D, procurado zerado, cooldown %d s", cost, CONFIG.Bribe.CooldownSec))
        return true
    end)
    if not ok then log("ERRO no suborno: " .. tostring(err)) end
    return false
end

---------------------------------------------------------------------------
-- Interrogatório: escolha da testemunha e do policial (cooldown global)
---------------------------------------------------------------------------
local function startInterrogation(ctx)
    if S.status ~= "search" and S.status ~= "dispatched" then return end
    if not S.lkp then return end
    if ctx.t - S.lastQuestionAt < CONFIG.Question.CooldownSec then return end
    for _, cop in ipairs(S.cops) do if cop.questionPhase then return end end -- um por vez
    local snap = civilianList()
    local witness, bestWD = nil, CONFIG.Question.WitnessRadius
    for _, w in ipairs(snap) do
        if w.alive then
            local d = dist2(w.loc, S.lkp)
            if d <= bestWD then witness, bestWD = w, d end
        end
    end
    if not witness then return end
    local cop, bestCD = nil, CONFIG.Question.MaxWalk
    for _, c in ipairs(S.cops) do
        if c.phase == "active" and alive(c.char) and charAlive(c.char) and not c.questionPhase then
            local ok, l = pcall(function() return c.char:K2_GetActorLocation() end)
            if ok and l then
                local d = dist2(l, witness.loc)
                if d <= bestCD then cop, bestCD = c, d end
            end
        end
    end
    if not cop then return end
    S.lastQuestionAt = ctx.t
    cop.questionPhase, cop.questionAt = "walking", ctx.t
    cop.questionWitness = { loc = vec(witness.loc.X, witness.loc.Y, witness.loc.Z) }
    cop.questionWitnessAddr, cop.questionWitnessName = witness.addr, witness.name
    log("interrogatório: policial a caminho da testemunha")
end

local function spawnResponse(ctx)
    if S.level <= 0 or ctx.t - S.lastSpawnAt < CONFIG.SpawnCooldownSec then return end
    -- Sem LKP (denúncia ainda não amadureceu) não há para onde mandar ninguém.
    if not S.lkp then return end
    -- Despacho: a CENTRAL avisa primeiro; as primeiras viaturas só saem após DispatchDelaySec.
    if S.status == "dispatched" and ctx.t - (S.dispatchAt or 0) < CONFIG.DispatchDelaySec then return end
    local want = CONFIG.Response[S.level]
    if not want then return end
    -- Throttle da TENTATIVA: antes S.lastSpawnAt só era gravado no sucesso; sem ponto de spawn,
    -- a busca de navmesh/rua repetia a cada 500 ms em vez de respeitar SpawnCooldownSec.
    S.lastSpawnAt = ctx.t
    local wantCars = want.cars
    -- Nível 3 com o jogador em veículo: reserva uma das 2 viaturas para o bloqueio de rua,
    -- que é uma viatura atravessada e não uma perseguidora.
    if S.level >= CONFIG.Blockade.Level and ctx.playerInVehicle then
        local hasBlocker = false
        for _, car in ipairs(S.cars) do
            if car.role == "blocker" and car.phase ~= "gone" then hasBlocker = true; break end
        end
        if not hasBlocker then wantCars = math.min(wantCars, 1) end
    end
    local foot, cars, total = countForce()
    if cars < wantCars and cars < CONFIG.MaxCars and total + CONFIG.CrewPerCar <= CONFIG.MaxCops then
        if trySpawnCar(ctx) then S.lastSpawnAt = ctx.t; return end
    end
    if foot < want.foot and total < CONFIG.MaxCops then
        if trySpawnFootCop(ctx) then S.lastSpawnAt = ctx.t end
    end
end

-- Patrulhas ambientais (nível 0): presença visível sem hostilidade. Teto AmbientFoot, uma
-- tentativa a cada AmbientIntervalSec, só em free ride e só com o jogador livre.
local function ambientCount()
    local n = 0
    for _, cop in ipairs(S.cops) do
        if cop.ambient and cop.phase ~= "dead" and cop.phase ~= "leaving" and cop.phase ~= "gone" then
            n = n + 1
        end
    end
    return n
end

local function spawnAmbient(ctx)
    if not CONFIG.Ambient or S.level > 0 or ctx.freeRide ~= true then return end
    if ctx.t - (S.lastAmbientAt or -math.huge) < CONFIG.AmbientIntervalSec then return end
    if ambientCount() >= CONFIG.AmbientFoot then return end
    S.lastAmbientAt = ctx.t
    trySpawnFootCop(ctx, true)
end

local function tick()
    local world = GS.GetWorld()
    if not valid(world) then return end
    checkWorld(world)
    local player = GS.GetPlayer()
    if not alive(player) then return end
    local gs = GS.GetGameplayStatics()
    if valid(gs) and gs:IsGamePaused(world) then return end

    if not prepare() then return end
    local t = now()
    local dt = S.lastT and math.max(0, math.min(2, t - S.lastT)) or 0
    S.lastT, S.t = t, t

    -- Novo pawn (morte/respawn) ou jogador morto: o nível zera.
    local paddr = addrOf(player)
    if S.playerAddr and S.playerAddr ~= paddr and S.level > 0 then setLevel(0, "novo pawn do jogador") end
    S.playerAddr = paddr
    local isAlive = playerAlive(player)
    if not isAlive and S.level > 0 then setLevel(0, "jogador morreu") end

    local fr = isFreeRide()
    local allowed = (fr == true and CONFIG.ActiveInFreeRide) or (fr == false and CONFIG.ActiveInMissions)
    local want = S.enabled and allowed == true
    if want ~= S.active then
        S.active = want
        log(want and "ativo" or "inativo")
        if not want then setLevel(0, "inativo"); clearAll("inativo"); hudDestroy(); unpinAll() end
    end
    if not S.active then return end
    -- Classes de spawner carregadas e fixadas uma vez (sem busca no tick depois disso).
    preloadClasses(t)

    local pc = GS.GetPlayerController()
    local blocked = playerBlocked(pc)
    local playerLoc = player:K2_GetActorLocation()
    local camLoc, camFwd = camera()
    local playerInVehicle = false
    local playerVehicleAddr = nil
    pcall(function()
        local v = player:GetAttachParentActor()
        if valid(v) and v:IsA(cdo("/Script/H13Vehicles.H13Vehicle")) then
            playerInVehicle = true
            playerVehicleAddr = addrOf(v)
        end
    end)
    if isAlive then recordCrumb(playerLoc, t) end
    updatePlayerVelocity(playerLoc, t)
    -- Reserva: mais rápido que uma corrida a pé (~6 m/s) = está num veículo (não verificado se o
    -- pawn fica preso ao carro por attach).
    local v = S.playerVel
    if v and math.sqrt(v.X * v.X + v.Y * v.Y) > 1000 then playerInVehicle = true end
    local targets = {}
    if paddr then targets[paddr] = true end
    pcall(function()
        local pv = player:GetAttachParentActor()
        local a = valid(pv) and addrOf(pv) or nil
        if a then targets[a] = true end
    end)
    local ctx = { t = t, player = player, playerLoc = playerLoc, camLoc = camLoc, camFwd = camFwd,
        playerInVehicle = playerInVehicle, targets = targets, freeRide = fr }

    -- Policiais e viaturas.
    local keep = {}
    for _, car in ipairs(S.cars) do
        local ok, k = pcall(updateCar, car, ctx)
        if not ok then log("ERRO na viatura: " .. tostring(k)); try("destroyCar", destroyCar, car)
        elseif k then keep[#keep + 1] = car end
    end
    S.cars = keep
    keep = {}
    for _, cop in ipairs(S.cops) do
        local ok, k = pcall(updateCop, cop, ctx)
        if not ok then log("ERRO no policial: " .. tostring(k)); try("destroyCop", destroyCop, cop)
        elseif k then keep[#keep + 1] = cop end
    end
    S.cops = keep

    -- Visão, área de busca e fuga. Com cinemática ou o menu F12 aberto (jogador travado), o
    -- relógio de fuga não anda.
    local menu = rawget(_G, "MafiaMenu")
    local menuOpen = false
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, r = pcall(menu.IsOpen); menuOpen = ok and r == true
    end
    S.playerLoc = playerLoc
    S.blink = not S.blink
    if S.level > 0 and not blocked and not menuOpen then
        -- Denúncias atrasadas amadurecem antes da visão: a que despacha por último vence a LKP.
        updateReports(t)
        if t - S.lastSightAt >= CONFIG.SightCheckSec then
            S.lastSightAt = t
            local wasSeeing = S.copSeeing == true
            S.seen = anyCopSees(ctx)
            local nowSeeing = false
            for _, cop in ipairs(S.cops) do if cop.seesPlayer then nowSeeing = true; break end end
            S.copSeeing = nowSeeing
            -- Contrato Fatia A: um policial PASSOU a ver o jogador; no máximo 1 a cada
            -- SeenEventMinSec. Só o nível vai no evento.
            if nowSeeing and not wasSeeing
                and t - (S.seenEventAt or -math.huge) >= CONFIG.SeenEventMinSec then
                S.seenEventAt = t
                emitPolice("player_seen_by_police", { level = tonumber(S.level) or 0 })
            end
        end
        if S.seen then
            markSeen(playerLoc, t)
        elseif not S.lkp then
            -- Calor subiu, mas nenhuma denúncia amadureceu: a CENTRAL ainda não sabe onde é.
            -- Nada de marcar a posição atual (era o furo que anulava o atraso da denúncia).
            S.status, S.escapeFor, S.searchR = "pending", 0, 0
        elseif S.status == "dispatched" then
            -- Aviso da CENTRAL antes de sair: só vira busca depois de DispatchDelaySec.
            if t - (S.dispatchAt or 0) >= CONFIG.DispatchDelaySec then
                S.status = "search"
                S.escapeFor = 0
                S.searchR = (CONFIG.SearchRadius[S.level] or 9000) * (S.searchShrink or 1)
            end
        elseif t - S.lastSeenAt <= CONFIG.SeenMemorySec then
            S.status = "seen" -- contato recente (policial): ainda "visto"
        else
            local base = (CONFIG.SearchRadius[S.level] or 9000) * (S.searchShrink or 1)
            S.searchR = math.min(base * CONFIG.SearchMaxGrow, base + (t - S.lastSeenAt) * CONFIG.SearchGrowPerSec)
            if dist2(playerLoc, S.lkp) <= S.searchR then
                S.status, S.escapeFor = "search", 0
            else
                S.status = "escape"
                S.escapeFor = S.escapeFor + dt
                if S.escapeFor >= (CONFIG.EscapeSeconds[S.level] or 15) then
                    local lkp, lastSeen = S.lkp, S.lastSeenAt
                    setLevel(S.level - 1, "escapou da área de busca")
                    -- Nível menor: a busca continua em volta da mesma LKP, com o raio do novo nível.
                    if S.level > 0 then S.lkp, S.lastSeenAt, S.status = lkp, lastSeen, "escape" end
                end
            end
        end
        if S.status == "seen" then
            S.searchR = (CONFIG.SearchRadius[S.level] or 9000) * (S.searchShrink or 1)
        end
        -- Despiste: troca de veículo sem ser visto reduz o raio de busca, uma vez por caçada.
        if S.status ~= "seen" and not S.seen and playerVehicleAddr
            and S.playerVehicleAddr and playerVehicleAddr ~= S.playerVehicleAddr
            and not S.vehicleShrinkUsed then
            S.vehicleShrinkUsed = true
            S.searchShrink = 1 - CONFIG.VehicleSwitchShrink
            S.searchR = S.searchR * S.searchShrink
            log("troca de veículo sem ser visto: raio de busca -30%")
            uiToast(T("DISPISTE: busca reduzida", "SHAKEN OFF: search narrowed"), 3, "success")
        end
        S.playerVehicleAddr = playerVehicleAddr
        -- Escalada do nível 1: só quando um policial vê o jogador. Até lá, investigar.
        if S.level == 1 then
            if S.seen then
                if not S.escalateAt then
                    S.escalateAt = t
                    dbg("policial viu o jogador: escalada em " .. CONFIG.EscalateDelaySec .. " s")
                elseif t - S.escalateAt >= CONFIG.EscalateDelaySec then
                    S.escalateAt = nil
                    setLevel(2, "policial viu o jogador")
                    escalateCops(ctx)
                end
            else
                S.escalateAt = nil
            end
        else
            S.escalateAt = nil
        end
        -- Perseguição coordenada: bloqueio de rua (nível 3) e interrogatório (nível 1).
        if S.level >= CONFIG.Blockade.Level then tryBlockade(ctx) end
        if S.level == 1 then startInterrogation(ctx) end
        if S.status ~= S.lastLoggedStatus then
            dbg("estado: " .. S.status); S.lastLoggedStatus = S.status
        end
        spawnResponse(ctx)
    end
    if not blocked and not menuOpen then spawnAmbient(ctx) end
    updateBribePrompt(blocked or menuOpen)
    hudRefresh(false)
end

local function safeTick()
    local ok, err = pcall(tick)
    if not ok then log("ERRO no tick: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- Barramento, API, tecla e loop
---------------------------------------------------------------------------
-- Barramento compatível com o do MafiaFreeRide, se este módulo rodar sozinho.
if not rawget(_G, "MFR") then
    _G.MFR = { listeners = {} }
    function _G.MFR.on(event, owner, fn)
        local list = _G.MFR.listeners[event] or {}
        _G.MFR.listeners[event] = list
        list[owner] = fn
    end
    function _G.MFR.emit(event, data)
        for owner, fn in pairs(_G.MFR.listeners[event] or {}) do
            local ok, err = pcall(fn, data)
            if not ok then print(string.format("[MFR] ouvinte %s de %s falhou: %s\n", owner, event, tostring(err))) end
        end
    end
end

local function guardedReport(kind, data)
    local ok, err = pcall(function()
        if not prepare() then return end
        reportCrime(kind, data)
    end)
    if not ok then log("ERRO em ReportCrime(" .. tostring(kind) .. "): " .. tostring(err)) end
end

for kind in pairs(CONFIG.Crimes) do
    if kind ~= "cop_killed" then
        _G.MFR.on(kind, "MafiaPolice", function(data)
            local api = rawget(_G, "MafiaPolice")
            if api and api.ReportCrime then api.ReportCrime(kind, data) end
        end)
    end
end

-- Liga/desliga (menu F12). Desligar remove policiais, viaturas e indicador na hora.
local function setEnabled(v)
    S.enabled = v == true
    log(S.enabled and "ligado" or "desligado")
    if not S.enabled then
        pcall(function()
            if prepare() then setLevel(0, "desligado"); clearAll("desligado") end
            hudDestroy(); unpinAll()
        end)
        S.active = false
    end
end

_G.MafiaPolice = {
    State = S,
    Config = CONFIG,
    Tick = safeTick,
    ReportCrime = guardedReport,
    -- Suborno pela API (mesma função da tecla B). Devolve true só quando aceito e pago.
    TryBribe = function()
        local ok, r = pcall(tryBribe)
        if not ok then log("ERRO em TryBribe: " .. tostring(r)) end
        return ok and r == true
    end,
    -- Leituras para o teste ao vivo (sem painel de debug).
    ReportQueue = function()
        local out, t = {}, now()
        for i, r in ipairs(S.reports) do
            out[i] = {
                kind = r.kind, dueIn = math.max(0, r.due - t), heat = r.heat,
                copSaw = r.copSaw == true, anonymous = r.anonymous == true,
                witness = r.witnessName, loc = r.loc and vec(r.loc.X, r.loc.Y, r.loc.Z) or nil,
            }
        end
        return out
    end,
    Status = function()
        local t = now()
        local dispatchIn = 0
        if S.status == "dispatched" then
            dispatchIn = math.max(0, CONFIG.DispatchDelaySec - (t - (S.dispatchAt or 0)))
        end
        return {
            level = S.level, heat = S.heat, status = S.status,
            lkp = S.lkp and vec(S.lkp.X, S.lkp.Y, S.lkp.Z) or nil,
            reports = #S.reports, dispatchAt = S.dispatchAt, dispatchIn = dispatchIn,
            escalateIn = S.escalateAt and math.max(0, CONFIG.EscalateDelaySec - (t - S.escalateAt)) or nil,
            bribeCooldown = math.max(0, (S.bribeCooldownUntil or 0) - t),
            searchShrink = S.searchShrink, vehicleShrinkUsed = S.vehicleShrinkUsed == true,
        }
    end,
    Roles = function()
        local out = { lead = 0, blocker = 0, support = 0, ambient = 0 }
        for _, car in ipairs(S.cars) do
            local role = car.role or "lead"
            if out[role] then out[role] = out[role] + 1 end
        end
        for _, cop in ipairs(S.cops) do
            local role = cop.role or "support"
            if out[role] then out[role] = out[role] + 1 end
        end
        return out
    end,
    BribeCooldown = function() return math.max(0, (S.bribeCooldownUntil or 0) - now()) end,
    Question = function()
        for _, cop in ipairs(S.cops) do
            if cop.questionPhase then
                return { phase = cop.questionPhase, witness = cop.questionWitnessName,
                    untilT = cop.questionUntil, at = cop.questionAt }
            end
        end
        return nil
    end,
    SetLevel = function(lv)
        local ok, err = pcall(function()
            if not prepare() then return end
            S.heat = lv > 0 and CONFIG.LevelThresholds[lv] or 0
            setLevel(lv, "API")
            -- API de teste: sem denúncia pendente, dá à polícia a posição atual e dispara o
            -- despacho na hora. O caminho de crime (ReportCrime) continua com o atraso.
            if lv > 0 and not S.lkp then
                local p = GS.GetPlayer()
                if alive(p) then
                    local l = p:K2_GetActorLocation()
                    S.lkp = vec(l.X, l.Y, l.Z)
                    S.status, S.dispatchAt, S.lastSeenAt = "dispatched", now(), now()
                    S.escapeFor = 0
                    S.searchR = (CONFIG.SearchRadius[lv] or 9000) * (S.searchShrink or 1)
                end
            end
        end)
        if not ok then log("ERRO em SetLevel: " .. tostring(err)) end
    end,
    GetLevel = function() return S.level end,
    ClearAll = function()
        local ok, err = pcall(function() if prepare() then setLevel(0, "API"); clearAll("API") end end)
        if not ok then log("ERRO em ClearAll: " .. tostring(err)) end
    end,
    SetEnabled = setEnabled,
    -- OnToggleKey saiu (Ctrl+F12 virou menu F12): o keybind antigo de um estado já carregado
    -- despacha por aqui e, sem a função, não faz nada.
    -- Remove tudo (policiais, viaturas, indicador) e solta as classes. Para recarga/teste.
    Shutdown = function()
        local ok, err = pcall(function()
            if prepare() then setLevel(0, "shutdown"); clearAll("shutdown") end
            hudDestroy(); unpinAll()
            S.active = false
        end)
        if not ok then log("ERRO em Shutdown: " .. tostring(err)) end
    end,
}

-- Tecla B (suborno): padrão de despacho do projeto — a tecla é registrada uma vez e o handler
-- atual é lido de _G, então recarregar o módulo por dofile não duplica o bind. B não é usada
-- por nenhum outro mod (E, G, H, J, K, L, F12, setas, Ctrl+F5..F8); o binding do jogo em si
-- não dá para conferir estaticamente (verificar ao vivo).
_G.MAFIAPOLICE_DISPATCH = _G.MAFIAPOLICE_DISPATCH or {}
_G.MAFIAPOLICE_DISPATCH.bribe = function()
    local ok, err = pcall(tryBribe)
    if not ok then log("ERRO na tecla B: " .. tostring(err)) end
end

if not _G.POLICE_TEST_MODE and not _G.MAFIAPOLICE_keysRegistered then
    _G.MAFIAPOLICE_keysRegistered = true
    -- Key pode ser tabela ou enum userdata no UE4SS: lê o campo dentro de pcall em vez de
    -- testar o tipo (os outros mods usam Key.E direto).
    local key = nil
    pcall(function() key = Key.B end)
    if key then
        local ok, err = pcall(RegisterKeyBind, key, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIAPOLICE_DISPATCH")
                if type(d) == "table" and type(d.bribe) == "function" then d.bribe() end
            end)
        end)
        if not ok then log("ERRO ao registrar a tecla B: " .. tostring(err)) end
    else
        log("tecla B indisponível neste build; suborno só pela API")
    end
end

if not _G.POLICE_TEST_MODE then
    if _G.POLICE_loop then pcall(CancelDelayedAction, _G.POLICE_loop) end
    local gen = {}
    _G.POLICE_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.POLICE_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.POLICE_loop = handle
end

-- Menu F12 (MafiaFreeRide). Missões e indicador valem a partir do próximo tick (<= UpdateIntervalMs).
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function" and not _G.POLICE_TEST_MODE then
        bus.registerModule({
            id = CONFIG.ModuleId,
            name = T("Polícia (procurado)", "Police (wanted)"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                    get = function() return CONFIG.ActiveInMissions == true end,
                    set = function(v) CONFIG.ActiveInMissions = v == true end,
                },
                {
                    id = "difficulty", name = T("Dificuldade (calor dos crimes)", "Difficulty (crime heat)"), kind = "choice",
                    values = { "baixa", "normal", "alta" },
                    labels = { baixa = T("baixa (x0,6)", "low (x0.6)"), normal = "normal (x1)", alta = T("alta (x1,6)", "high (x1.6)") },
                    get = function() return CONFIG.Difficulty end,
                    set = function(v)
                        if not CONFIG.DifficultyHeat[v] then error("dificuldade inválida: " .. tostring(v)) end
                        CONFIG.Difficulty = v
                    end,
                },
                {
                    id = "presence", name = T("Presença (resposta)", "Presence (response)"), kind = "choice",
                    values = { "leve", "normal", "alta" },
                    labels = { leve = T("leve (menos policiais)", "light (fewer officers)"), normal = "normal", alta = T("alta (muitos)", "heavy (many)") },
                    get = function() return CONFIG.Presence end,
                    set = function(v) applyPresence(v) end,
                },
                {
                    id = "dispatch_speed", name = T("Despacho (atraso)", "Dispatch (delay)"), kind = "choice",
                    values = { "rapido", "normal", "lento" },
                    labels = { rapido = T("rápido (3 s + 1 s)", "fast (3 s + 1 s)"), normal = T("normal (5 s + 1,5 s)", "normal (5 s + 1.5 s)"), lento = T("lento (7 s + 3 s)", "slow (7 s + 3 s)") },
                    get = function() return CONFIG.DispatchSpeed end,
                    set = function(v) applyDispatchSpeed(v) end,
                },
                {
                    id = "ambient", name = T("Patrulhas ambientais", "Ambient patrols"), kind = "bool",
                    get = function() return CONFIG.Ambient == true end,
                    set = function(v) CONFIG.Ambient = v == true end,
                },
                {
                    id = "spawn_distance", name = T("Distância de spawn", "Spawn distance"), kind = "choice",
                    values = { "perto", "normal", "longo" },
                    labels = { perto = T("perto (x0,75)", "near (x0.75)"), normal = "normal (x1)", longo = T("longe (x1,35)", "far (x1.35)") },
                    get = function() return CONFIG.SpawnDistance end,
                    set = function(v)
                        if not CONFIG.SpawnDistanceScale[v] then error("distância inválida: " .. tostring(v)) end
                        CONFIG.SpawnDistance = v
                    end,
                },
                {
                    id = "hud", name = T("Indicador na tela", "On-screen indicator"), kind = "bool",
                    get = function() return CONFIG.Hud == true end,
                    set = function(v)
                        CONFIG.Hud = v == true
                        if CONFIG.Hud then pcall(hudRefresh, true) else hudDestroy() end
                    end,
                },
            },
        })
    end
end

try("ensureMafiaUI", ensureMafiaUI)

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; menu F12)" .. (_G.POLICE_TEST_MODE and " (modo de teste: sem loop)" or ""))
