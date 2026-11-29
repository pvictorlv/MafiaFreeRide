-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaBodyshop/Scripts/main.lua. Não editar.
-- MafiaBodyshop: oficina de carroceria visual.
--
-- O jogo NÃO tem tela nativa de customização além da garagem/loja Noesis (XAML) com lista de
-- liveries; ela não é UMG e não dá para inserir abas/categorias por Lua. Este módulo é o bodyshop
-- POR FORA, com aparência de menu do jogo: abas, amostras de cor, prévia ao vivo no próprio carro,
-- preço em Dinari e confirmação.
--
-- OFICINA FÍSICA (decisão do usuário, 2026-11-27): o carro entra numa vaga cadastrada em
-- CONFIG.SHOPS, o jogador desce e o prompt "E — OFICINA" abre o painel. Com o painel aberto, uma
-- câmera cinematográfica orbita o carro (CONFIG.CAMERA) e volta ao jogador ao fechar. O G "em
-- qualquer lugar" continua como "oficina móvel" (opção do F12), desligado quando há oficinas.
-- Abas (ordem fixa; cada uma só aparece se o carro suportar):
--   PINTURA (cores externas + liveries), INTERIOR, ARO e PNEU (SetStaticMesh nos componentes
--   WheelMesh*/Tire*), PEÇAS (esconder/mostrar peças de enfeite do UH13VehicleParts), KIT (troca
--   de mesh das peças por modelo, CONFIG.KITS), ACESSÓRIOS (StaticMeshComponent novo preso ao
--   carro, só encaixes conferidos em CONFIG.ACCESSORIES), MOTOR (potência/torque, estágios),
--   DESEMPENHO (SetUpgradeState: multiplicadores por categoria e nível), PLACA, CAPOTA e
--   CARROS SALVOS. Tudo provado ao vivo em 2026-11-28 (notes/bodyshop.md, "Peças estilo Benny's").
--
-- Persistência (2026-11-28): a aba CARROS SALVOS (agora "GARAGEM") é a MafiaGarage, uma fonte
-- só de carros salvos. O bodyshop fornece CaptureLook/ApplyLook (visual completo) e a garagem
-- guarda os registros. O <MafiaFreeRide>/bodyshop_saved.json antigo (ou
-- _G.MAFIABODYSHOP_SAVE_PATH nos testes) só é lido: a garagem importa os registros uma vez e o
-- arquivo fica como cópia de segurança. NUNCA toca em save/missão/entitlements.
-- StoreInNativeGarage(v) delega para MafiaGarage.Store.
--
-- Integrações (todas opcionais, resolvidas na hora):
--   _G.MafiaEconomy        GetMoney / TrySpend / AddMoney  (sem ele, a cobrança é ignorada)
--   _G.MafiaVehicleDamage  Rebaseline(v)                  (chamado depois de cada compra)
--   _G.MFR                 registerModule + evento vehicle_customized / vehicle_state_applied
--   _G.MafiaMenu           IsOpen() (não abre por cima do menu)
--   _G.MafiaUI             StyleText / Confirm / IsConfirmOpen / CloseConfirm
--
-- API pública em _G.MafiaBodyshop (ver fim do arquivo). Modo de teste:
--   _G.MAFIABODYSHOP_TEST_MODE = true  (G/E não abrem; use MafiaBodyshop.OpenFor(carro))
-- MafiaBodyshop.Shops() alimenta o marcador de cada oficina no mapa (MafiaMapMarkers).
--
-- Seguro para recarga por dofile: estado em _G.MAFIABODYSHOP_S, widget antigo desmontado e prévia
-- pendente restaurada no carregamento; teclas registradas uma vez; loop cancelado/recriado.

local TAG = "[MafiaBodyshop] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

-- No estado real do MafiaFreeRide, UEHelpers é global; no estado MafiaDevTools (teste por dofile)
-- só existe via require. Resolve uma vez, sem tocar em nada do jogo.
local UEHelpers = rawget(_G, "UEHelpers")
if type(UEHelpers) ~= "table" then
    local ok, mod = pcall(require, "UEHelpers")
    if ok and type(mod) == "table" then UEHelpers = mod end
end
if type(UEHelpers) ~= "table" then
    log("UEHelpers indisponível: módulo inativo")
    return
end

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
    -- Tecla de interação (a pé). E já é roubo/saque; F12 é o menu; G estava livre.
    OPEN_KEY = Key.G,
    KEYS = {
        up = Key.UP_ARROW, down = Key.DOWN_ARROW, left = Key.LEFT_ARROW, right = Key.RIGHT_ARROW,
        enter = Key.RETURN, esc = Key.ESCAPE,
    },
    RANGE_M = 6.0,                 -- distância horizontal máxima para abrir (a pé)
    MAX_DZ_M = 3.0,                -- diferença vertical máxima (chão/rampa)
    CLOSE_DISTANCE_M = 16.0,       -- fecha se o jogador se afastar
    WATCH_MS = 500,                -- vigia; só age com o painel aberto, sem varreduras
    BLOCK_MOVE = true,             -- SetIgnoreMoveInput enquanto aberto
    CLOSE_WHEN_PAUSED = true,
    ALLOW_IN_MISSIONS = false,     -- opção "missions" do F12; ver missionContextOk

    -- OFICINAS FÍSICAS (dados). Uma entrada por vaga, medidos ao vivo (notes/bodyshop.md):
    --   { id, name, loc = { X = cm, Y = cm, Z = cm },   -- ponto da vaga (onde o carro para)
    --     radius = 8.0,         -- área do jogador em metros em volta de loc
    --     bayRadius = 4.5,      -- o carro conta como "na vaga" até X metros de loc
    --     spawn = { X=, Y=, Z=, yaw= },  -- opcional: onde "Trazer" carro salvo aparece
    --     markerTitle, markerDesc,       -- marcador no mapa (MafiaMapMarkers)
    --     camAngle = 35 }                -- opcional: ângulo inicial da câmera (graus)
    -- Vazio = modo antigo: G abre em qualquer lugar (enquanto "mobile" estiver ligado).
    SHOPS = {},
    PROMPT_KEY = "E",
    SHOP_RADIUS_M = 8.0,
    SHOP_BAY_RADIUS_M = 4.5,
    SHOP_SCAN_SEC = 2,             -- varredura de carros só dentro de uma oficina
    SHOP_RESCAN_SEC = 10,          -- com um carro já achado na vaga, só reconfere de 10 em 10 s
    SHOP_PARK_MAX_CMS = 150,       -- carro "parado na vaga" (cm/s); acima disso é passagem
    MOBILE = false,                -- "oficina móvel" (G em qualquer lugar); F12. Default em
                                   -- applySettings: ligado enquanto não houver oficinas.

    -- Câmera cinematográfica ao abrir: sai da câmera do jogador, orbita o carro e volta ao fechar.
    CAMERA = true,
    CAMERA_MS = 100,               -- passo da órbita
    CAMERA_BLEND_S = 0.6,
    CAMERA_RADIUS_M = 4.6,
    CAMERA_HEIGHT_M = 1.6,
    CAMERA_LOOK_Z_CM = 80,         -- ponto de mira acima da base do carro
    CAMERA_FOV = 58,
    CAMERA_ORBIT_DEG = 0.8,        -- por passo de 100 ms (~8°/s; volta completa em ~45 s)

    -- Preços em Dinari (x1). Lidos de [bodyshop] do config.ini via MFR.getSetting (ver
    -- applySettings); estes valores são só o padrão. O menu F12 permite trocar cada um e grava.
    PRICES = {
        exterior = 150,
        livery = 300,
        interior = 100,
        plate = 80,
        roof = 80,
        rim = 200,                 -- ARO (cada troca; "De série" é grátis)
        tire = 120,                -- PNEU
        part = 50,                 -- PEÇAS (remover ou recolocar)
        kit = 600,                 -- KIT
        accessory = 180,           -- ACESSÓRIOS (instalar; remover é grátis)
    },
    -- DESEMPENHO: preço por nível (1..3; o nível 0 "Série" é grátis), vezes PERF_PRICE_MULT.
    PERF_PRICES = { 300, 700, 1200 },
    PERF_PRICE_MULT = 1.0,         -- data-driven: [bodyshop] perf_price_mult
    -- Estágios de motor: multiplicador aplicado em PowerMax/TorqueMax/TorqueMin.
    -- O valor 1 é o original; o preço do estágio 1..3 está em ENGINE_PRICES.
    ENGINE_MULTS = { 1.0, 1.12, 1.25, 1.40 },
    ENGINE_PRICES = { 400, 900, 1600 },
    ENGINE_PRICE_MULT = 1.0,       -- data-driven: [bodyshop] engine_price_mult
    ENGINE_NAMES = {
        T("Original de fábrica", "Factory original"), T("Estágio I", "Stage I"),
        T("Estágio II", "Stage II"), T("Estágio III", "Stage III"),
    },
    ENGINE_PROPS = { "PowerMax", "TorqueMax", "TorqueMin" },

    -- Confirmação (MafiaUI.Confirm quando disponível): acima deste valor em D.
    CONFIRM_ABOVE = 300,

    -- Valores oferecidos no menu F12 (kind="choice"). O valor efetivo pode vir do config.ini
    -- fora desta lista (edição manual); o jogo usa o valor lido.
    PRICE_OPTIONS = {
        price_exterior = { 50, 100, 150, 200, 300 },
        price_livery = { 100, 200, 300, 500 },
        price_interior = { 50, 100, 150, 200 },
        price_plate = { 0, 25, 50, 80 },
        price_roof = { 0, 25, 50, 80 },
        price_rim = { 100, 200, 300, 500 },
        price_tire = { 60, 120, 200, 300 },
        price_part = { 0, 25, 50, 100 },
        price_kit = { 300, 600, 1000, 1500 },
        price_accessory = { 100, 180, 300, 500 },
        engine_price_mult = { 0.5, 1.0, 1.5, 2.0 },
        perf_price_mult = { 0.5, 1.0, 1.5, 2.0 },
        confirm_above = { 0, 100, 300, 500, 1000 },
    },

    -- PLACA: a faixa de LetterId não está confirmada (só 1-2-3-4 foi lido do jogo). Por isso só
    -- presets seguros de letras; a cor é um FLinearColor livre e usa a paleta nativa.
    -- name é o id estável (valor da linha e do evento); label é o texto mostrado ao jogador.
    PLATE_PRESETS = {
        { name = "Placa 1-2-3-4", label = T("Placa 1-2-3-4", "Plate 1-2-3-4"), letters = { 1, 2, 3, 4 } },
    },
    PLATE_COLORS = {
        { name = "Branca", label = T("Letras brancas", "White letters"), color = { R = 0.910, G = 0.910, B = 0.910, A = 1 } }, -- Brand_White
        { name = "Amarela", label = T("Letras amarelas", "Yellow letters"), color = { R = 0.941, G = 0.847, B = 0.349, A = 1 } }, -- Brand_Yellow
        { name = "Vermelha", label = T("Letras vermelhas", "Red letters"), color = { R = 0.969, G = 0.314, B = 0.314, A = 1 } }, -- Brand_Red
        { name = "Preta", label = T("Letras pretas", "Black letters"), color = { R = 0.149, G = 0.149, B = 0.149, A = 1 } },   -- Brand_Black
    },

    -- ARO / PNEU (provado ao vivo 2026-11-28): StaticMeshComponent por nome no carro, troca por
    -- SetStaticMesh. Os caminhos respeitam a caixa real do asset (SM_Disc_01 x SM_disc_02).
    -- verify = true: o asset não foi conferido visualmente; a linha só aparece se carregar.
    RIM_COMPONENTS = { "WheelMeshFL", "WheelMeshFR", "WheelMeshBL", "WheelMeshBR" },
    TIRE_COMPONENTS = { "TireFL", "TireFR", "TireBL", "TireBR" },
    RIMS = {
        { id = "SM_Disc_01", label = T("Madeira clássica", "Classic wood"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_Disc_01.SM_Disc_01" },
        { id = "SM_disc_02", label = T("Madeira robusta", "Sturdy wood"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_disc_02.SM_disc_02" },
        { id = "SM_disc_03", label = T("Madeira leve", "Light wood"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_disc_03.SM_disc_03" },
        { id = "SM_disc_04", label = T("Madeira fina", "Slim wood"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_disc_04.SM_disc_04" },
        { id = "SM_disc_05", label = T("Arame", "Wire"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_disc_05.SM_disc_05" },
        { id = "SM_disc_06", label = T("Arame reforçado", "Reinforced wire"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_disc_06.SM_disc_06" },
        { id = "SM_Disc_07", label = T("Disco fechado", "Closed disc"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_Disc_07.SM_Disc_07" },
    },
    TIRES = {
        { id = "SM_Tire_01", label = T("Pneu de rua", "Street tire"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_Tire_01.SM_Tire_01" },
        { id = "SM_tire_offroad", label = T("Pneu de terra", "Dirt tire"),
          mesh = "/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_tire_offroad.SM_tire_offroad" },
        { id = "SM_tire_02", label = T("Pneu largo", "Wide tire"), verify = true,
          mesh = "/Game/Nero/Vehicles/_Universal/parts/Wheels/SM_tire_02.SM_tire_02" },
    },

    -- PEÇAS: peças externas (GetExternalParts) que podem sair. Casamento por substring do nome do
    -- componente em minúsculas; PART_DENY vence PART_ALLOW (faróis/luzes funcionais, portas, escape).
    PART_ALLOW = { "lantern", "mirror", "horn", "windowframe", "crank", "oil_canister",
                   "backupwheel", "spare", "rack", "luggage", "logo" },
    PART_DENY = { "light_", "headlight", "door", "exhaust", "exshaust" },
    -- Nome amigável: primeira entrada cujo padrão aparece no nome (minúsculas). Repetidos ganham " 2".
    PART_LABELS = {
        { "lantern_r", T("Lanterna direita", "Right lantern") },
        { "lantern_l", T("Lanterna esquerda", "Left lantern") },
        { "lantern", T("Lanterna", "Lantern") },
        { "mirrorr", T("Retrovisor direito", "Right mirror") },
        { "mirror_r", T("Retrovisor direito", "Right mirror") },
        { "mirrorl", T("Retrovisor esquerdo", "Left mirror") },
        { "mirror_l", T("Retrovisor esquerdo", "Left mirror") },
        { "mirror", T("Retrovisor", "Mirror") },
        { "windowframe2", T("Para-brisa (peça 2)", "Windshield (part 2)") },
        { "windowframe", T("Para-brisa", "Windshield") },
        { "horn", T("Buzina", "Horn") },
        { "crank", T("Manivela", "Crank") },
        { "oil_canister", T("Galão de óleo", "Oil canister") },
        { "backupwheel", T("Estepe", "Spare wheel") },
        { "spare", T("Estepe", "Spare wheel") },
        { "rack", T("Bagageiro", "Rack") },
        { "luggage", T("Bagagem", "Luggage") },
        { "logo", T("Emblema", "Badge") },
    },

    -- KIT: por chave curta do modelo (modelKeyOf: "BP_CelesteMark2_C" -> "CelesteMark2").
    -- parts = lista { part = nome do componente (FindPartComponentByName), mesh = caminho completo }.
    -- "De série" devolve os meshes originais de todas as peças citadas pelos kits do modelo.
    KITS = {
        CelesteMark2 = {
            { id = "corrida", label = T("Kit Corrida", "Race kit"), parts = {
                { part = "part_backupwheel", mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/bonus/SM_CelesteMark2_bonus_BackupWheel.SM_CelesteMark2_bonus_BackupWheel" },
                { part = "part_Horn", mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/bonus/SM_CelesteMark2_bonus_horn.SM_CelesteMark2_bonus_horn" },
                { part = "part_mirror", mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/bonus/SM_CelesteMark2_bonus_mirror_l.SM_CelesteMark2_bonus_mirror_l" },
                { part = "part_Crank", mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/bonus/SM_Celestemark2_bonus_crank.SM_Celestemark2_bonus_crank" },
                { part = "SM_CelesteMark2_FuelTank", mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/bonus/SM_CelesteMark2_bonus_fuel_tank.SM_CelesteMark2_bonus_fuel_tank" },
                { part = "Part_Light_bl", mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/bonus/SM_CelesteMark2_bonus_light_bl.SM_CelesteMark2_bonus_light_bl" },
                { part = "Part_Light_br", mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/bonus/SM_CelesteMark2_bonus_light_br.SM_CelesteMark2_bonus_light_br" },
            } },
        },
    },

    -- ACESSÓRIOS: mesh de outro carro preso como StaticMeshComponent novo (sem colisão).
    -- fits[modelo] = transform relativo à raiz do carro (cm/graus). SÓ encaixes conferidos ao vivo.
    ACCESSORIES = {
        { id = "estepe_traseiro", label = T("Estepe traseiro", "Rear spare wheel"),
          mesh = "/Game/Nero/Vehicles/CelesteMark2/Parts/SM_CelesteMark2_BackupWheel.SM_CelesteMark2_BackupWheel",
          -- Conferido ao vivo 2026-11-28: Z=80 flutuava acima da carroceria; Z=35 encosta na traseira.
          fits = { Dufort30 = { X = -220, Y = 0, Z = 35, Pitch = 0, Yaw = 90, Roll = 0 } } },
    },
    ACCESSORY_TAG_PREFIX = "MafiaBodyshopAcc:",

    -- DESEMPENHO: FH13VehicleUpgradeState (22 floats). Multiplicadores sobre a base do carro
    -- (1.0 = de série); PERF_ADDITIVE soma sobre 0.0. Sem getter: o módulo guarda os níveis e
    -- sempre manda a struct inteira. Cada categoria: fields[campo] = { nível1, nível2, nível3 }.
    PERF_FIELDS = { "VehicleMass", "VehicleInertia", "VehicleDrag", "AssistStrength", "DriveTorque",
        "DriveRevs", "DriveBrake", "DriveInertia", "ShiftTime", "FinalGear", "SuspLength", "SuspSpring",
        "SuspDamping", "SuspSwayBarAdd", "WheelGrip", "WheelBrake", "SteeringResponse",
        "ControlsResponse", "ImpactThreshold", "ImpactDamage", "WeaponDamage", "ImpactDeform" },
    PERF_ADDITIVE = { SuspSwayBarAdd = true },
    PERF_LEVEL_NAMES = { T("De série", "Stock"), T("Nível I", "Level I"), T("Nível II", "Level II"), T("Nível III", "Level III") },
    PERF_CATEGORIES = {
        { id = "brakes", label = T("Freios", "Brakes"),
          fields = { DriveBrake = { 1.15, 1.30, 1.50 }, WheelBrake = { 1.15, 1.30, 1.50 } } },
        { id = "suspension", label = T("Suspensão", "Suspension"),
          fields = { SuspSpring = { 1.15, 1.30, 1.50 }, SuspDamping = { 1.15, 1.30, 1.50 } } },
        { id = "grip", label = T("Aderência", "Grip"),
          fields = { WheelGrip = { 1.10, 1.20, 1.30 } } },
        { id = "gearbox", label = T("Câmbio", "Gearbox"),
          fields = { ShiftTime = { 0.85, 0.70, 0.55 } } },
        { id = "armor", label = T("Blindagem", "Armor"),
          fields = { ImpactDamage = { 0.80, 0.60, 0.40 }, WeaponDamage = { 0.80, 0.60, 0.40 },
                     ImpactDeform = { 0.80, 0.60, 0.40 } } },
    },

    -- Aparência da UI (UMG montado em código). Tokens da UI nativa (notes/ui-native-impl.md);
    -- com o MafiaUI carregado a fonte/tamanho também são os do jogo.
    SCALE = 0.80,
    -- -70 px: a safezone nativa é 50 px; -42 invadia a margem (higiene de 2026-11-27).
    POSITION = { X = -70, Y = 0 },
    Z_ORDER = 62,
    MAX_VISIBLE_ROWS = 12,
    LABEL_WIDTH = 330,
    PRICE_WIDTH = 100,
    SWATCH = 20,
    TITLE = T("OFICINA", "BODY SHOP"),
    FOOTER = T("Cima/baixo escolher   ·   esq./dir. aba   ·   Enter aplicar   ·   Esc fechar",
        "Up/down select   ·   left/right tab   ·   Enter apply   ·   Esc close"),
    TAB_HINTS = {
        engine = T("Vale nesta sessão. Para guardar o estágio, registre o carro na aba GARAGEM.",
            "Lasts this session. To keep the stage, register the car in the GARAGE tab."),
        plate = T("A placa é aplicada na hora; as cores são da paleta do jogo.",
            "The plate is applied at once; the colors come from the game's palette."),
        roof = T("A capota abre e fecha no próprio carro.", "The roof opens and closes on the car itself."),
        saved = T("Esta aba é a garagem: registrar guarda pintura, peças, placa, capota, motor e desempenho.",
            "This tab is the garage: registering keeps paint, parts, plate, roof, engine and performance."),
        rim = T("\"De série\" volta ao aro com que o carro chegou.", "\"Stock\" goes back to the rims the car came with."),
        tire = T("\"De série\" volta ao pneu com que o carro chegou.", "\"Stock\" goes back to the tires the car came with."),
        parts = T("Tira ou recoloca peças de enfeite. Faróis, portas e escape ficam.",
            "Removes or refits trim parts. Lights, doors and exhaust stay."),
        kit = T("Troca as peças do carro pelas de um kit do próprio modelo.", "Swaps the car's parts for a kit made for this model."),
        acc = T("Peças de outros modelos, só onde o encaixe foi conferido.", "Parts from other models, only where the fit was checked."),
        perf = T("Muda a direção, não o visual. Vale na sessão; salve o carro para guardar.",
            "Changes the handling, not the looks. Lasts this session; save the car to keep it."),
    },
    MAX_VISIBLE_TABS = 5,          -- abas mostradas de uma vez na barra (janela em volta da atual)
    PANEL_WIDTH = 700,             -- painel antigo: largura fixa (não muda de aba para aba)
    TEXT_BOX_H = 46,               -- painel antigo: altura fixa (2 linhas) da dica e do status

    -- Tela nativa (MafiaUI.CarSelector, estilo da garagem do jogo). F12 "Tela nativa"; sem o
    -- componente ou com a opção desligada, o painel antigo acima.
    NATIVE_SCREEN = true,
    NATIVE_LIST_RIGHT = 660,       -- borda direita da lista (px de referência 1920)
    NATIVE_TITLE_MAX = 40, NATIVE_TITLE_MAX_PRICE = 30,
    NATIVE_VALUE_MAX = 24,         -- caracteres de um valor na coluna da direita
    -- C alterna estes enquadramentos da órbita (raio/altura em m acima do centro, fov). O
    -- primeiro do painel antigo é o enquadramento de sempre (CAMERA_RADIUS_M/HEIGHT_M/FOV).
    CAMERA_PRESETS = {
        { radius = 4.6, height = 1.6, fov = 58 },
        { radius = 3.2, height = 0.8, fov = 62 },
        { radius = 6.5, height = 3.4, fov = 50 },
    },
    -- Na tela nativa o carro fica no centro entre as colunas: mais longe (garagem: ~10 m).
    NATIVE_CAMERA = {
        { radius = 8.0, height = 2.0, fov = 50 },
        { radius = 5.5, height = 0.9, fov = 55 },
        { radius = 9.5, height = 4.0, fov = 45 },
    },
    -- Enquadramento pelo tamanho real do carro (GetActorBounds): o raio do preset é o mínimo e a
    -- câmera recua até o carro inteiro caber em FRAME_FRAC da largura da tela (tela nativa: a
    -- coluna do meio, entre a lista e as informações). FIT < 1 aceita que, de lado/3/4, a
    -- largura projetada é menor que a diagonal do carro.
    CAMERA_FRAME_FRAC_NATIVE = 0.40,
    CAMERA_FRAME_FRAC = 0.60,
    CAMERA_FIT = 0.85,
    CAMERA_BOUNDS_PAD_CM = 80, CAMERA_HALF_MIN_CM = 190, CAMERA_HALF_MAX_CM = 320,
    CAMERA_BOUNDS_MAX_OFF_CM = 150,
    -- Tela nativa: centro da coluna do meio em px de referência 1920x1080 (lista termina em
    -- NATIVE_LIST_RIGHT, informações começam em 1422; abas em cima, rodapé embaixo).
    NATIVE_CENTER_PX = { X = 1041, Y = 600 },
    -- Colisão: trace do centro do carro até a câmera (KismetSystemLibrary, canais 0 = Visibility,
    -- caminho do MafiaWorld/MafiaAmbient, e 1 = Camera). Com obstáculo a câmera encosta no ponto
    -- de impacto menos a margem; se isso ficar abaixo de MIN_FRAC da distância de enquadramento,
    -- procura outro ângulo (passos de SEARCH_DEG) e, se preciso, sobe LIFT_CM.
    CAMERA_COLLISION = true,
    CAMERA_TRACE_CHANNELS = { 0, 1 },
    CAMERA_PROBE_CM = 25,
    CAMERA_MARGIN_CM = 45,
    CAMERA_MIN_FRAC = 0.8,
    CAMERA_SEARCH_DEG = 20,
    CAMERA_LIFT_CM = 250,

    SPAWN_DISTANCE_M = 8.0,        -- distância à frente do jogador para trazer um carro salvo

    PANEL_BG = { R = 0.149, G = 0.149, B = 0.149, A = 0.90 },   -- Brand_Black a 90%
    HEADER_BG = { R = 0.149, G = 0.149, B = 0.149, A = 0.96 },
    TAB_BG = { R = 0.149, G = 0.149, B = 0.149, A = 0.50 },
    TAB_ACTIVE_BG = { R = 0.941, G = 0.847, B = 0.349, A = 0.15 }, -- Brand_Yellow_15
    ROW_SEL_BG = { R = 0.941, G = 0.847, B = 0.349, A = 0.15 },
    NO_BG = { R = 0, G = 0, B = 0, A = 0 },
    LINE_COLOR = { R = 0.910, G = 0.910, B = 0.910, A = 0.25 },
    GOLD = { R = 0.941, G = 0.847, B = 0.349, A = 1 },          -- #F0D859
    PARCHMENT = { R = 0.910, G = 0.910, B = 0.910, A = 1 },     -- #E8E8E8
    GREY_LIGHT = { R = 0.729, G = 0.729, B = 0.729, A = 1 },    -- #BABABA
    DIM = { R = 0.329, G = 0.329, B = 0.329, A = 1 },           -- #545454
    GREEN = { R = 0.518, G = 0.863, B = 0.396, A = 1 },         -- #84DC65
    RED = { R = 0.969, G = 0.314, B = 0.314, A = 1 },           -- #F75050
    FOOTER_COLOR = { R = 0.627, G = 0.627, B = 0.627, A = 1 },  -- #A0A0A0
    SHADOW_COLOR = { R = 0, G = 0, B = 0, A = 0.50 },

    MISSION_TAG_SUBSTRINGS = { "mission", "quest", "objective", "story", "cine", "job" },
}
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, { name = true })
    end
end

---------------------------------------------------------------------------
-- Helpers básicos (mesmo padrão do MafiaMenu/MafiaEconomy)
---------------------------------------------------------------------------
local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function try(label, fn, ...)
    local ok, a, b = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return nil end
    return a, b
end

-- MafiaUI opcional: fonte/cores nativas e diálogo de confirmação. Sem ele, paleta nativa e
-- confirmação em linha no próprio painel (mesma linguagem visual).
local function mafiaUI()
    local m = rawget(_G, "MafiaUI")
    if type(m) == "table" and type(m.StyleText) == "function" then return m end
    return nil
end

-- O build copia MafiaUI para ui.lua ao lado deste módulo. Carrega uma vez no mesmo estado Lua
-- (pcall); sem ele o painel segue com a paleta nativa e a fonte padrão do TextBlock.
local function ensureMafiaUI()
    if mafiaUI() then return end
    local src = debug.getinfo(1, "S").source
    local dir = type(src) == "string" and src:match("^@(.*[/\\])") or nil
    if not dir then return end
    local ok, err = pcall(dofile, dir .. "ui.lua")
    if not ok then log("MafiaUI não carregou (opcional): " .. tostring(err)) end
end

local function addrOf(o)
    if not valid(o) then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function nameOf(o)
    if not valid(o) then return nil end
    local ok, n = pcall(function() return o:GetFullName() end)
    return ok and n or nil
end

local function getWorld()
    local w = UEHelpers.GetWorld()
    if valid(w) then return w end
    return nil
end

local function getPlayer()
    local p = UEHelpers.GetPlayer()
    if valid(p) then return p end
    return nil
end

local function getPC()
    local pc = UEHelpers.GetPlayerController()
    if valid(pc) then return pc end
    return nil
end

local function gamePaused()
    local gs, w = UEHelpers.GetGameplayStatics(), getWorld()
    if not (valid(gs) and w) then return false end
    local ok, paused = pcall(function() return gs:IsGamePaused(w) end)
    return ok and paused == true
end

-- Classes /Script: vivem o processo inteiro; cache permanente. StaticFindObject só para o que
-- com certeza existe (nativas/CDOs), nunca como teste de "asset carregado".
local CLASSES = rawget(_G, "MAFIABODYSHOP_classes")
if type(CLASSES) ~= "table" then CLASSES = {}; _G.MAFIABODYSHOP_classes = CLASSES end
local function class(path)
    local c = CLASSES[path]
    if valid(c) then return c end
    if c == false then return nil end
    local ok, found = pcall(StaticFindObject, path)
    if ok and valid(found) then CLASSES[path] = found; return found end
    CLASSES[path] = false
    log("classe não encontrada: " .. tostring(path))
    return nil
end

local P = {
    vehicle = "/Script/H13Vehicles.H13Vehicle",
    staticMesh = "/Script/Engine.StaticMesh",
    staticMeshComp = "/Script/Engine.StaticMeshComponent",
    objectLibrary = "/Script/Engine.ObjectLibrary",
    dtLib = "/Script/Engine.Default__DataTableFunctionLibrary",
    subsysLib = "/Script/Engine.Default__SubsystemBlueprintLibrary",
    missionSubsys = "/Script/H13MissionSystem.H13MissionSubsystem",
    kml = "/Script/Engine.Default__KismetMathLibrary",
}

local function fnameString(x)
    if type(x) == "string" then return x end
    if type(x) == "userdata" then
        local ok, s = pcall(function() return x:ToString() end)
        if ok and s ~= nil then return tostring(s) end
    end
    return tostring(x)
end

-- Getter de FName (cor/livery) normalizado: "None" = padrão do modelo = "Default" nas tabelas.
local function readName(v, getter)
    if not valid(v) then return nil end
    local ok, x = pcall(function() return v[getter](v) end)
    if not ok then return nil end
    local s = fnameString(x)
    if s == "None" then return "Default" end
    return s
end

local function pairName(a, b)
    return a == b or (a == "Default" and b == "Default")
end

local function readFloat(v, getter)
    if not valid(v) then return nil end
    local ok, x = pcall(function() return v[getter](v) end)
    if ok and type(x) == "number" then return x end
    return nil
end

---------------------------------------------------------------------------
-- Configuração persistida ([bodyshop] no config.ini via MFR)
---------------------------------------------------------------------------
local function setting(key, default)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local ok, v = pcall(bus.getSetting, "bodyshop", key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end

local function nonNegative(v, default)
    v = tonumber(v)
    if v == nil or v < 0 then return default end
    return v
end

local function applySettings()
    CONFIG.PRICES.exterior = nonNegative(setting("price_exterior", CONFIG.PRICES.exterior), CONFIG.PRICES.exterior)
    CONFIG.PRICES.livery = nonNegative(setting("price_livery", CONFIG.PRICES.livery), CONFIG.PRICES.livery)
    CONFIG.PRICES.interior = nonNegative(setting("price_interior", CONFIG.PRICES.interior), CONFIG.PRICES.interior)
    CONFIG.PRICES.plate = nonNegative(setting("price_plate", CONFIG.PRICES.plate), CONFIG.PRICES.plate)
    CONFIG.PRICES.roof = nonNegative(setting("price_roof", CONFIG.PRICES.roof), CONFIG.PRICES.roof)
    for _, k in ipairs({ "rim", "tire", "part", "kit", "accessory" }) do
        CONFIG.PRICES[k] = nonNegative(setting("price_" .. k, CONFIG.PRICES[k]), CONFIG.PRICES[k])
    end
    local mult = setting("engine_price_mult", CONFIG.ENGINE_PRICE_MULT)
    if tonumber(mult) and tonumber(mult) > 0 then CONFIG.ENGINE_PRICE_MULT = tonumber(mult) end
    local pmult = setting("perf_price_mult", CONFIG.PERF_PRICE_MULT)
    if tonumber(pmult) and tonumber(pmult) > 0 then CONFIG.PERF_PRICE_MULT = tonumber(pmult) end
    CONFIG.CONFIRM_ABOVE = nonNegative(setting("confirm_above", CONFIG.CONFIRM_ABOVE), CONFIG.CONFIRM_ABOVE)
    -- Sem oficinas cadastradas o G continua sendo o único jeito de abrir (modo antigo).
    CONFIG.MOBILE = setting("mobile", #CONFIG.SHOPS == 0) == true
end
applySettings()

local function engineStagePrice(stage)
    if stage == 0 then return 0 end
    local base = CONFIG.ENGINE_PRICES[stage] or 0
    return math.floor(base * (CONFIG.ENGINE_PRICE_MULT or 1.0) + 0.5)
end

-- Funções novas de 2026-11-28 (peças/desempenho) vivem nesta tabela: o chunk principal já
-- estava perto do limite de 200 variáveis locais do Lua.
local PX = {}

function PX.perfLevelPrice(level)
    if not level or level <= 0 then return 0 end
    local base = CONFIG.PERF_PRICES[level] or 0
    return math.floor(base * (CONFIG.PERF_PRICE_MULT or 1.0) + 0.5)
end

function PX.perfMaxLevel()
    return #CONFIG.PERF_LEVEL_NAMES - 1
end

--- Monta a FH13VehicleUpgradeState inteira (22 floats) a partir dos níveis por categoria.
--- Puro (sem UObject): campos multiplicam a partir de 1.0, PERF_ADDITIVE soma a partir de 0.0;
--- duas categorias no mesmo campo se compõem. Nível 0 ou categoria desconhecida não mexe.
---@param levels table|nil { [categoria] = nível 0..3 }
---@return table struct pronta para SetUpgradeState
function PX.composeUpgrade(levels)
    local st = {}
    for _, f in ipairs(CONFIG.PERF_FIELDS) do
        st[f] = CONFIG.PERF_ADDITIVE[f] and 0.0 or 1.0
    end
    if type(levels) ~= "table" then return st end
    for _, cat in ipairs(CONFIG.PERF_CATEGORIES) do
        local lvl = tonumber(levels[cat.id]) or 0
        if lvl > 0 then
            for field, vals in pairs(cat.fields) do
                local val = vals[math.min(math.floor(lvl), #vals)]
                if type(val) == "number" and st[field] ~= nil then
                    if CONFIG.PERF_ADDITIVE[field] then st[field] = st[field] + val
                    else st[field] = st[field] * val end
                end
            end
        end
    end
    return st
end

--- Normaliza { categoria = nível } (registro/estado): só categorias conhecidas, 0..max inteiro.
function PX.normalizePerf(t)
    if type(t) ~= "table" then return nil end
    local out = {}
    for _, cat in ipairs(CONFIG.PERF_CATEGORIES) do
        local n = tonumber(t[cat.id])
        if n then
            n = math.max(0, math.min(PX.perfMaxLevel(), math.floor(n)))
            if n > 0 then out[cat.id] = n end
        end
    end
    return out
end

function PX.stringList(t)
    if type(t) ~= "table" then return nil end
    local out, seen = {}, {}
    for _, s in ipairs(t) do
        if type(s) == "string" and s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end
    end
    return out
end

local function fmtMoney(n)
    n = math.floor((tonumber(n) or 0) + 0.5)
    local s = tostring(math.abs(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1."):reverse():gsub("^%.", "")
    if n < 0 then return "-" .. out end
    return out
end

---------------------------------------------------------------------------
-- Estado (preservado na recarga)
--   S.tabs = { {id, name, rows={...}}, ... }; rows = {kind, value, label, price, ...}
--   S.original = snapshot do carro pago; S.pending = prévia ainda não paga
--   S.engineByCar[chave] = { base = {PowerMax,...}, stage = n }  (persiste entre aberturas)
--   S.saved = registros ANTIGOS do bodyshop_saved.json (só leitura, importados pela garagem)
--   S.modsByCar[chave] = estado PAGO das peças, por carro, na sessão (mesma chave do motor):
--     { stock = { wheels = {comp=caminho}, kit = {peça=caminho} }, rim, tire, kit ("stock"|id),
--       hidden = {comp=true}, acc = {id=true}, accComps = {id={obj,addr}}, perf = {cat=nível} }
--     Necessário porque UpgradeState e os componentes adicionados não têm leitura de volta.
--     S.original.mods aponta para a mesma tabela enquanto o painel está aberto.
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIABODYSHOP_S")
if type(S) ~= "table" then
    S = {
        open = false, ui = {}, car = nil, tabs = nil, tab = 1, sel = {},
        original = nil, pending = {}, engineByCar = {}, status = nil, statusErr = false,
        enabled = true, missions = CONFIG.ALLOW_IN_MISSIONS, blockedPc = nil, testOpen = false,
        saved = {}, savedNextId = 1,
        -- Oficina física / câmera (2026-11-27). shop = oficina aberta; promptVehicle = carro da
        -- vaga enquanto o prompt está na tela; cam = câmera orbitando.
        shop = nil, title = nil, promptShown = false, promptShop = nil, promptVehicle = nil,
        bayVehicle = nil, bayScanAt = nil, bayScanShop = nil, cam = nil,
    }
    _G.MAFIABODYSHOP_S = S
end
S.sel = S.sel or {}
S.engineByCar = S.engineByCar or {}
S.modsByCar = S.modsByCar or {}
-- Restos da aba RODAS antiga (TestWheels): a prova guardava refs de mesh; descarta na recarga.
S.wheelsProven, S.wheelProof = nil, nil
S.saved = S.saved or {}
S.savedNextId = S.savedNextId or 1
S.pending = S.pending or {}
S.confirming = false
S.inlineConfirm = nil

local close, render -- definidos mais abaixo (usados por openFor/render/refreshTabs)
local revertAllPending -- definido junto da prévia (usado por applySavedToCurrent)
local refreshTabs -- definido depois do render (usado por finishCommit)

---------------------------------------------------------------------------
-- JSON mínimo (o UE4SS não traz biblioteca JSON). Mesmo formato local já usado no workspace
-- (MafiaGarage, histórico): objetos/arrays/strings/números/booleanos. Só o necessário para o
-- registro local; não é um parser genérico de terceiros.
---------------------------------------------------------------------------
local JSON = {}
do
    local function isArray(t)
        local n = 0
        for k in pairs(t) do
            if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
            n = n + 1
        end
        for i = 1, n do if t[i] == nil then return false end end
        return true, n
    end
    local function esc(s)
        return (s:gsub('[%c"\\]', function(c)
            if c == '"' then return '\\"' elseif c == "\\" then return "\\\\"
            elseif c == "\n" then return "\\n" elseif c == "\r" then return "\\r"
            elseif c == "\t" then return "\\t" end
            return string.format("\\u%04x", c:byte())
        end))
    end
    local function enc(v, ind, out)
        local t = type(v)
        if t == "nil" then out[#out + 1] = "null"
        elseif t == "boolean" then out[#out + 1] = v and "true" or "false"
        elseif t == "number" then
            if v ~= v or v == math.huge or v == -math.huge then out[#out + 1] = "0"
            elseif v % 1 == 0 and math.abs(v) < 1e15 then out[#out + 1] = string.format("%d", v)
            else out[#out + 1] = (string.format("%.6f", v):gsub("0+$", ""):gsub("%.$", ".0")) end
        elseif t == "string" then out[#out + 1] = '"' .. esc(v) .. '"'
        elseif t == "table" then
            local arr, n = isArray(v)
            local ni = ind .. "  "
            if arr and n == 0 and next(v) == nil then out[#out + 1] = "[]"; return end
            if arr then
                out[#out + 1] = "[\n"
                for i = 1, n do
                    out[#out + 1] = ni; enc(v[i], ni, out)
                    out[#out + 1] = i < n and ",\n" or "\n"
                end
                out[#out + 1] = ind .. "]"
            else
                local keys = {}
                for k in pairs(v) do keys[#keys + 1] = tostring(k) end
                table.sort(keys)
                out[#out + 1] = "{\n"
                for i, k in ipairs(keys) do
                    local val = v[k]
                    if val == nil then val = v[tonumber(k)] end
                    out[#out + 1] = ni .. '"' .. esc(k) .. '": '
                    enc(val, ni, out)
                    out[#out + 1] = i < #keys and ",\n" or "\n"
                end
                out[#out + 1] = ind .. "}"
            end
        else out[#out + 1] = "null" end
    end
    function JSON.encode(v) local out = {}; enc(v, "", out); return table.concat(out) end

    function JSON.decode(s)
        local pos = 1
        local function ws() pos = s:find("[^ \t\r\n]", pos) or (#s + 1) end
        local function err(m) error(string.format("JSON: %s na posição %d", m, pos), 0) end
        local function str()
            pos = pos + 1
            local out = {}
            while true do
                local c = s:sub(pos, pos)
                if c == "" then err("string sem fim") end
                if c == '"' then pos = pos + 1; break end
                if c == "\\" then
                    local e = s:sub(pos + 1, pos + 1)
                    local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f",
                                  ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
                    if map[e] then out[#out + 1] = map[e]; pos = pos + 2
                    elseif e == "u" then
                        local h = tonumber(s:sub(pos + 2, pos + 5), 16) or 63
                        out[#out + 1] = h < 128 and string.char(h) or (utf8 and utf8.char(h) or "?")
                        pos = pos + 6
                    else err("escape inválido") end
                else out[#out + 1] = c; pos = pos + 1 end
            end
            return table.concat(out)
        end
        local function val()
            ws()
            local c = s:sub(pos, pos)
            if c == "{" then
                pos = pos + 1; local t = {}
                ws(); if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
                while true do
                    ws(); if s:sub(pos, pos) ~= '"' then err("chave esperada") end
                    local k = str(); ws()
                    if s:sub(pos, pos) ~= ":" then err(": esperado") end
                    pos = pos + 1
                    t[k] = val(); ws()
                    local d = s:sub(pos, pos); pos = pos + 1
                    if d == "}" then return t end
                    if d ~= "," then err(", ou } esperado") end
                end
            elseif c == "[" then
                pos = pos + 1; local t = {}
                ws(); if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
                while true do
                    t[#t + 1] = val(); ws()
                    local d = s:sub(pos, pos); pos = pos + 1
                    if d == "]" then return t end
                    if d ~= "," then err(", ou ] esperado") end
                end
            elseif c == '"' then return str()
            elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
            elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
            elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
            else
                local n = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
                if not n or n == "" then err("valor inválido") end
                pos = pos + #n
                return tonumber(n) or err("número inválido")
            end
        end
        local r = val(); ws()
        if pos <= #s then err("lixo no fim") end
        return r
    end
end

---------------------------------------------------------------------------
-- Registro ANTIGO: bodyshop_saved.json (só leitura desde 2026-11-28). A aba CARROS SALVOS
-- agora é a garagem (MafiaGarage); este arquivo é lido para a importação única da garagem
-- (PX.legacySaved) e fica no disco como cópia de segurança. Formato:
--   { schema=1, nextId=n, cars={ {id, name, model, modelClass, exterior, interior, livery,
--     plate={l1..l4,color}, engineStage, roof, dirt, mud, rust, burn, wetness, spawner,
--     savedAt, rim?, tire?, kit? ("stock"|id), hiddenParts? [comp], accessories? [id],
--     perf? {cat=nível}}, ... } }
-- Os campos com ? são de 2026-11-28: ausentes (registro antigo) = aquele aspecto não é tocado.
-- Nunca usa endereço de ator como chave: o id é numérico e o modelo é o caminho da classe.
-- Arquivo ilegível vira .corrupt-<data> e o registro antigo fica vazio, sem crash.
---------------------------------------------------------------------------
local function scriptDir()
    local src = debug.getinfo(1, "S").source
    local dir = type(src) == "string" and src:match("^@(.*[/\\])") or nil
    return dir
end

local function savePath()
    local override = rawget(_G, "MAFIABODYSHOP_SAVE_PATH")
    if type(override) == "string" and override ~= "" then return override end
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.configPath) == "string" then
        return bus.configPath:gsub("[^/\\]+$", "") .. "bodyshop_saved.json"
    end
    local dir = scriptDir()
    if dir then
        local parent = dir:gsub("[/\\][Ss]cripts[/\\]$", "/")
        if parent ~= dir then return parent .. "bodyshop_saved.json" end
        return dir .. "bodyshop_saved.json"
    end
    return "bodyshop_saved.json"
end

local function readFile(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
end

local function normalizePlate(p)
    if type(p) ~= "table" then return nil end
    local c = p.color or p.LettersColor
    local color = { R = 1, G = 1, B = 1, A = 1 }
    if type(c) == "table" then
        color.R = tonumber(c.R) or 1; color.G = tonumber(c.G) or 1
        color.B = tonumber(c.B) or 1; color.A = tonumber(c.A) or 1
    end
    return {
        l1 = math.floor(tonumber(p.l1 or p.LetterId1) or 1),
        l2 = math.floor(tonumber(p.l2 or p.LetterId2) or 2),
        l3 = math.floor(tonumber(p.l3 or p.LetterId3) or 3),
        l4 = math.floor(tonumber(p.l4 or p.LetterId4) or 4),
        color = color,
    }
end

local function normalizeRecord(r)
    if type(r) ~= "table" then return nil end
    local name, model = r.name, r.model
    if type(name) ~= "string" or name == "" then return nil end
    if type(model) ~= "string" or model == "" then return nil end
    local id = tonumber(r.id) or 0
    if id <= 0 then return nil end
    local function num(x, d) x = tonumber(x); if x == nil then return d end; return x end
    return {
        id = math.floor(id), name = name, model = model,
        modelClass = type(r.modelClass) == "string" and r.modelClass or "",
        exterior = type(r.exterior) == "string" and r.exterior or "Default",
        interior = type(r.interior) == "string" and r.interior or "Default",
        livery = type(r.livery) == "string" and r.livery or "Default",
        plate = normalizePlate(r.plate),
        engineStage = math.max(0, math.min(#CONFIG.ENGINE_MULTS - 1, math.floor(num(r.engineStage, 0)))),
        roof = (type(r.roof) == "boolean") and r.roof or nil,
        dirt = num(r.dirt, 0), mud = num(r.mud, 0), rust = num(r.rust, 0),
        burn = num(r.burn, 0), wetness = num(r.wetness, 0),
        spawner = type(r.spawner) == "string" and r.spawner or "",
        savedAt = type(r.savedAt) == "string" and r.savedAt or "",
        -- Opcionais (nil = registro antigo; o aspecto fica como está no carro de destino).
        rim = (type(r.rim) == "string" and r.rim ~= "") and r.rim or nil,
        tire = (type(r.tire) == "string" and r.tire ~= "") and r.tire or nil,
        kit = (type(r.kit) == "string" and r.kit ~= "") and r.kit or nil,
        hiddenParts = PX.stringList(r.hiddenParts),
        accessories = PX.stringList(r.accessories),
        perf = PX.normalizePerf(r.perf),
    }
end

local function loadRegistry()
    local path = savePath()
    for _, p in ipairs({ path, path .. ".bak", path .. ".tmp" }) do
        local text = readFile(p)
        if text then
            local ok, d = pcall(JSON.decode, text)
            if ok and type(d) == "table" and type(d.cars) == "table" and type(d.nextId) == "number" then
                local cars = {}
                for _, r in ipairs(d.cars) do
                    local rec = normalizeRecord(r)
                    if rec then cars[#cars + 1] = rec end
                end
                table.sort(cars, function(a, b) return a.id < b.id end)
                S.saved, S.savedNextId = cars, math.max(1, math.floor(d.nextId))
                log(string.format("registro lido de %s: %d carro(s)", p, #cars))
                return
            end
            local bad = p .. ".corrupt-" .. os.date("%Y%m%d-%H%M%S")
            pcall(os.rename, p, bad)
            log("AVISO: registro ilegível em " .. p .. " (" .. tostring(d) .. "); movido para " .. bad)
        end
    end
    S.saved, S.savedNextId = {}, 1
    log("sem registro salvo: começando vazio (" .. path .. ")")
end

loadRegistry()

---------------------------------------------------------------------------
-- Dinheiro / integrações. Sem MafiaEconomy a cobrança é ignorada (ambiente de teste); a UI não
-- anuncia isso como texto de debug e os erros técnicos vão só para o log.
---------------------------------------------------------------------------
local function economy()
    local e = rawget(_G, "MafiaEconomy")
    if type(e) == "table" and type(e.TrySpend) == "function" then return e end
    return nil
end

local function money()
    local e = economy()
    if not e or type(e.GetMoney) ~= "function" then return nil end
    local ok, v = pcall(e.GetMoney)
    if ok and type(v) == "number" then return v end
    return nil
end

local function spend(price)
    if not price or price <= 0 then return true end
    local e = economy()
    if not e then return true end
    local ok, r, why = pcall(e.TrySpend, price)
    if ok and r == true then return true end
    local tech = (ok and type(why) == "string") and why or "falha ao debitar"
    return false, tech
end

local function notifyChanged(v, item, value, price)
    local vd = rawget(_G, "MafiaVehicleDamage")
    if type(vd) == "table" and type(vd.Rebaseline) == "function" then
        pcall(vd.Rebaseline, v)
    end
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then
        pcall(bus.emit, "vehicle_customized", {
            vehicle = v, item = item, value = value, price = price, source = "bodyshop",
        })
    end
end

local function emitStateApplied(v, source)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then
        pcall(bus.emit, "vehicle_state_applied", { vehicle = v, source = source or "bodyshop" })
    end
end

---------------------------------------------------------------------------
-- Tabelas do carro (mesmo caminho verificado do MafiaEconomy)
---------------------------------------------------------------------------
local function rowNames(v, field)
    local lib = class(P.dtLib)
    local names = {}
    if not (valid(v) and valid(lib)) then return names end
    local ok = pcall(function()
        local dt = v[field]
        if not valid(dt) then return end
        local out = {}
        lib:GetDataTableRowNames(dt, out)
        for _, x in ipairs(out) do
            local n = x
            if type(x) == "userdata" and x.get then n = x:get() end
            names[#names + 1] = fnameString(n)
        end
    end)
    if not ok then log("não leu a tabela " .. tostring(field)) end
    return names
end

local function vehicleId(v)
    local ok, id = pcall(function() return v:GetVehicleId() end)
    if ok and id ~= nil then
        local s = fnameString(id)
        if s ~= "" and s ~= "None" then return s end
    end
    local n = nameOf(v) or "carro"
    n = n:match("([^%.]+)$") or n
    return (n:gsub("_C$", ""))
end

local function classPathOf(v)
    if not valid(v) then return nil end
    local c = nil
    pcall(function() c = v:GetClass() end)
    if not valid(c) then return nil end
    local ok, full = pcall(function() return c:GetFullName() end)
    if not ok or type(full) ~= "string" then return nil end
    -- "Class /Script/..." ou "BlueprintGeneratedClass /Game/..." (carros BP). Só o prefixo
    -- "Class " deixava todo carro BP sem caminho (modelKey nil: sem ACESSÓRIOS/KIT, registro sem modelo).
    local path = full:match("^%S+%s+(/.+)$") or full
    if path:sub(1, 1) ~= "/" then return nil end
    return path
end

-- "BP_Dufort30_C" -> "Dufort30" (chave estável para nome amigável e spawner).
local function modelKeyOf(v)
    local path = classPathOf(v)
    if not path then return nil end
    local leaf = path:match("([^%.]+)$") or path
    leaf = leaf:gsub("_C$", "")
    if leaf:sub(1, 3) == "BP_" then leaf = leaf:sub(4) end
    return leaf
end

local function friendlyModel(key)
    if type(key) ~= "string" or key == "" then return "Carro" end
    return (key:gsub("_", " "):gsub("(%l)(%u)", "%1 %2"))
end

---------------------------------------------------------------------------
-- Cor exterior / interior / livery (setters e getters verificados ao vivo)
---------------------------------------------------------------------------
local function applyExterior(v, name)
    if not valid(v) then return false end
    local ok = pcall(function() v:SetVehicleExteriorColorByName(FName(name)) end)
    return ok and pairName(readName(v, "GetExteriorColorName"), name)
end

local function applyInterior(v, name)
    if not valid(v) then return false end
    local ok = pcall(function() v:SetVehicleInteriorColorByName(FName(name)) end)
    return ok and pairName(readName(v, "GetInteriorColorName"), name)
end

local function applyLivery(v, name)
    if not valid(v) then return false end
    local ok = pcall(function() v:SetVehicleLiveryByName(FName(name)) end)
    return ok and pairName(readName(v, "GetLiveryName"), name)
end

local function readPaint(v)
    return {
        exterior = readName(v, "GetExteriorColorName") or "Default",
        interior = readName(v, "GetInteriorColorName") or "Default",
        livery = readName(v, "GetLiveryName") or "Default",
    }
end

---------------------------------------------------------------------------
-- Placa (FH13VehicleLicencePlateState: LetterId1..4 + LettersColor — struct simples verificada)
-- Só presets seguros: a faixa de LetterId não está confirmada; a cor é FLinearColor livre.
---------------------------------------------------------------------------
local function plateColorTable(c)
    if type(c) == "table" or type(c) == "userdata" then
        local r, g, b, a = nil, nil, nil, nil
        pcall(function() r, g, b, a = c.R, c.G, c.B, c.A end)
        if type(r) == "number" then
            return { R = r, G = type(g) == "number" and g or 1,
                     B = type(b) == "number" and b or 1, A = type(a) == "number" and a or 1 }
        end
    end
    return { R = 1, G = 1, B = 1, A = 1 }
end

local function readPlate(v)
    if not valid(v) then return nil end
    local ok, p = pcall(function() return v:GetVehicleLicencePlateState() end)
    if not ok or p == nil then return nil end
    local l1, l2, l3, l4, color
    pcall(function()
        l1, l2, l3, l4 = p.LetterId1, p.LetterId2, p.LetterId3, p.LetterId4
        color = p.LettersColor
    end)
    if type(l1) ~= "number" then return nil end
    return {
        l1 = math.floor(l1), l2 = math.floor(tonumber(l2) or l1),
        l3 = math.floor(tonumber(l3) or l1), l4 = math.floor(tonumber(l4) or l1),
        color = plateColorTable(color),
    }
end

local function samePlate(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    if a.l1 ~= b.l1 or a.l2 ~= b.l2 or a.l3 ~= b.l3 or a.l4 ~= b.l4 then return false end
    local ca, cb = a.color or {}, b.color or {}
    return math.abs((ca.R or 1) - (cb.R or 1)) < 0.02
        and math.abs((ca.G or 1) - (cb.G or 1)) < 0.02
        and math.abs((ca.B or 1) - (cb.B or 1)) < 0.02
end

local function applyPlate(v, plate)
    if not valid(v) or type(plate) ~= "table" then return false, "placa inválida" end
    local t = {
        LetterId1 = math.floor(plate.l1 or 1), LetterId2 = math.floor(plate.l2 or 2),
        LetterId3 = math.floor(plate.l3 or 3), LetterId4 = math.floor(plate.l4 or 4),
        LettersColor = plate.color or { R = 1, G = 1, B = 1, A = 1 },
    }
    local ok = pcall(function() v:SetVehicleLicencePlateState(t) end)
    if not ok then return false, "o carro recusou a placa" end
    local got = readPlate(v)
    if not got then return false, "leitura da placa não bateu" end
    if not samePlate(got, plate) then return false, "leitura da placa não bateu" end
    return true
end

---------------------------------------------------------------------------
-- Capota: só existe se o modelo expõe RoofComponentName ~= "None".
-- GetVehicleRoofState() -> bool; SetVehicleRoofState(bCollapsed, bInstant). Escrita não testada
-- ao vivo neste workspace: revalidar com re-leitura (feita abaixo) e marcar no notes.
---------------------------------------------------------------------------
local function roofSupported(v)
    if not valid(v) then return false end
    local n = nil
    pcall(function() n = v.RoofComponentName end)
    if n == nil then return false end
    local s = fnameString(n)
    return s ~= "" and s ~= "None"
end

local function readRoof(v)
    if not valid(v) then return nil end
    local ok, r = pcall(function() return v:GetVehicleRoofState() end)
    if not ok then return nil end
    if type(r) == "boolean" then return r end
    if type(r) == "table" or type(r) == "userdata" then
        local b = nil
        pcall(function() b = r.bRoofCollapsed or r.RoofCollapsed end)
        if type(b) == "boolean" then return b end
    end
    return nil
end

local function applyRoof(v, collapsed)
    if not valid(v) then return false, "carro inválido" end
    local ok = pcall(function() v:SetVehicleRoofState(collapsed == true, true) end)
    if not ok then return false, "o carro recusou a capota" end
    local got = readRoof(v)
    if got ~= (collapsed == true) then return false, "leitura da capota não bateu" end
    return true
end

---------------------------------------------------------------------------
-- Motor (UH13VehicleDriveWheeledICE): leitura e escrita de propriedades (verificado ao vivo)
---------------------------------------------------------------------------
local function driveOf(v)
    if not valid(v) then return nil end
    local d = nil
    pcall(function() d = v.H13VehicleDriveWheeledICE end)
    if valid(d) then return d end
    return nil
end

local function readEngine(v)
    local d = driveOf(v)
    if not valid(d) then return nil end
    local out = {}
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok, val = pcall(function() return d[k] end)
        if not ok or type(val) ~= "number" then return nil end
        out[k] = val
    end
    return out
end

local function engineValues(base, stage)
    local mult = CONFIG.ENGINE_MULTS[stage + 1] or 1.0
    local out = {}
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do out[k] = base[k] * mult end
    return out
end

local function applyEngine(v, base, stage)
    local d = driveOf(v)
    if not valid(d) or type(base) ~= "table" then return false, "este carro não tem motor ICE" end
    local want = engineValues(base, stage)
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok = pcall(function() d[k] = want[k] end)
        if not ok then return false, "falha ao gravar " .. k end
    end
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok, val = pcall(function() return d[k] end)
        if not ok or type(val) ~= "number" or math.abs(val - want[k]) > 0.02 then
            return false, "leitura não bateu em " .. k
        end
    end
    return true
end

local function engineMatches(v, base, stage)
    local d = driveOf(v)
    if not valid(d) or type(base) ~= "table" then return false end
    local want = engineValues(base, stage)
    for _, k in ipairs(CONFIG.ENGINE_PROPS) do
        local ok, val = pcall(function() return d[k] end)
        if not ok or type(val) ~= "number" or math.abs(val - want[k]) > 0.02 then return false end
    end
    return true
end

-- Chave de sessão por carro (endereço + nome). NUNCA persistida no arquivo.
local function engineKey(v)
    local a = addrOf(v)
    if not a then return nil end
    return tostring(a) .. ":" .. tostring(nameOf(v))
end

-- Base de motor conhecida na sessão. Só é consultada ao ABRIR o carro: durante a sessão,
-- S.original.engineBase é a referência (a prévia não pode re-basear o motor).
local function engineEntry(v)
    local key = engineKey(v)
    if not key then return nil end
    local e = S.engineByCar[key]
    local cur = readEngine(v)
    if not cur then return nil end
    if type(e) ~= "table" or type(e.base) ~= "table" then
        e = { base = cur, stage = 0 }
        S.engineByCar[key] = e
        return e
    end
    if not engineMatches(v, e.base, e.stage or 0) then
        e.base, e.stage = cur, 0
    end
    return e
end

---------------------------------------------------------------------------
-- Componentes StaticMeshComponent e meshes (usados por ARO/PNEU/KIT/ACESSÓRIOS).
---------------------------------------------------------------------------
local function isStaticMesh(o)
    local cls = class(P.staticMesh)
    if not (valid(o) and valid(cls)) then return false end
    local ok, r = pcall(function() return o:IsA(cls) end)
    return ok and r == true
end

local function isStaticMeshComponent(o)
    local cls = class(P.staticMeshComp)
    if not (valid(o) and valid(cls)) then return false end
    local ok, r = pcall(function() return o:IsA(cls) end)
    return ok and r == true
end

local function meshOf(comp)
    if not valid(comp) then return nil end
    local m = nil
    pcall(function() m = comp.StaticMesh end)
    if valid(m) then return m end
    return nil
end

local function meshName(mesh)
    if not valid(mesh) then return "nil" end
    local n = nameOf(mesh)
    if not n then return "mesh" end
    return (n:gsub("^StaticMesh%s+", ""))
end

---------------------------------------------------------------------------
-- Assets /Game: LoadAsset uma vez e fixado num ObjectLibrary no RootSet (regra do GC do brief).
-- Só em ações pontuais (aplicar/trazer/salvar/teste de rodas), nunca em loop.
---------------------------------------------------------------------------
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end
local function usable(o) return valid(o) and not condemned(o) end

local function pinLibrary()
    local lib = rawget(_G, "MAFIABODYSHOP_PIN")
    if usable(lib) then return lib end
    local libCls = class(P.objectLibrary)
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local pk = valid(eng) and eng:GetOuter() or nil
        if valid(pk) and pk:GetFullName() == "Package /Engine/Transient" then pkg = pk end
    end)
    if not (usable(libCls) and valid(pkg)) then return nil end
    local name = string.format("MafiaBodyshop_Pin_%d", os.time())
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName(name), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIABODYSHOP_PIN = created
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

local ASSETS = rawget(_G, "MAFIABODYSHOP_assets")
if type(ASSETS) ~= "table" then ASSETS = {}; _G.MAFIABODYSHOP_assets = ASSETS end
local FAIL_AT = {}
local function gameAsset(path)
    if type(path) ~= "string" or path == "" then return nil end
    local o = ASSETS[path]
    if o ~= nil then
        if usable(o) then return o end
        ASSETS[path] = nil
    end
    if FAIL_AT[path] and os.clock() - FAIL_AT[path] < 20 then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    if not ok or not usable(loaded) then
        FAIL_AT[path] = os.clock(); log("não carregou: " .. path); return nil
    end
    if not pinObject(loaded) then
        FAIL_AT[path] = os.clock(); log("não fixou: " .. path); return nil
    end
    ASSETS[path] = loaded
    return loaded
end

local function loadStaticMesh(path)
    local o = gameAsset(path)
    if not isStaticMesh(o) then
        if o ~= nil then log("asset não é StaticMesh: " .. path) end
        return nil
    end
    return o
end

---------------------------------------------------------------------------
-- ARO / PNEU / PEÇAS / KIT / ACESSÓRIOS / DESEMPENHO (provado ao vivo 2026-11-28; chamadas da
-- sonda production/qa/live/bodyshop_parts_probe.lua). Regras: valid() antes de cada uso; meshes
-- só por loadStaticMesh (fixados no RootSet), inclusive os de série, que são fixados na primeira
-- leitura: depois da troca o carro deixa de referenciá-los e o GC poderia descarregá-los.
-- FName() em todo parâmetro FName; nada de soft pointer; só ações pontuais, nunca em loop.
---------------------------------------------------------------------------
-- Os nomes exportados do bloco ficam em PX (limite de 200 locais no chunk principal do Lua).
do
    function PX.lower(s) return type(s) == "string" and s:lower() or "" end

    -- Caminho completo do mesh ("/Game/.../X.X") ou nil.
    local function meshPath(mesh)
        if not valid(mesh) then return nil end
        local n = meshName(mesh)
        if type(n) == "string" and n:sub(1, 1) == "/" then return n end
        return nil
    end

    -- Fixa um mesh que o carro já usa (de série) e devolve o caminho; restaurar usa loadStaticMesh.
    -- Se a fixação falhar, o caminho ainda vale: loadStaticMesh recarrega e fixa na hora de usar.
    local function pinStockMesh(mesh)
        local path = meshPath(mesh)
        if not path then return nil end
        local cur = ASSETS[path]
        if cur ~= nil and usable(cur) then return path end
        if usable(mesh) and pinObject(mesh) then
            ASSETS[path] = mesh
        else
            log("não fixou o mesh de série: " .. path)
        end
        return path
    end

    -- Elemento de TArray devolvido pelo UE4SS: às vezes vem embrulhado (mesmo padrão da sonda).
    local function unwrap(x)
        local o = x
        pcall(function() if type(o) == "userdata" and o.get then o = o:get() end end)
        return o
    end

    local function componentName(c)
        if not valid(c) then return nil end
        local ok, n = pcall(function() return c:GetFName():ToString() end)
        if ok and type(n) == "string" and n ~= "" then return n end
        return nil
    end

    -- { {name, comp} } dos StaticMeshComponent do carro com estes nomes de propriedade.
    function PX.namedMeshComps(v, names)
        local out = {}
        if not valid(v) then return out end
        for _, name in ipairs(names) do
            local c = nil
            pcall(function() c = v[name] end)
            if isStaticMeshComponent(c) then out[#out + 1] = { name = name, comp = c } end
        end
        return out
    end

    local function partsComponent(v)
        if not valid(v) then return nil end
        local pc = nil
        pcall(function() pc = v:GetPartsComponent() end)
        if valid(pc) then return pc end
        return nil
    end

    local function findPart(v, name)
        if type(name) ~= "string" or name == "" then return nil end
        local pc = partsComponent(v)
        if not pc then return nil end
        local c = nil
        pcall(function() c = pc:FindPartComponentByName(FName(name)) end)
        if valid(c) then return c end
        return nil
    end

    -- Peças externas { {name, comp} }: uma chamada GetExternalParts, só ao montar as abas.
    function PX.externalParts(v)
        local out = {}
        local pc = partsComponent(v)
        if not pc then return out end
        pcall(function()
            local arr = pc:GetExternalParts()
            for i = 1, #arr do
                local c = unwrap(arr[i])
                local n = componentName(c)
                if n then out[#out + 1] = { name = n, comp = c } end
            end
        end)
        return out
    end

    --- Peça de enfeite que pode sair? (puro) PART_DENY vence PART_ALLOW.
    ---@param name string nome do componente
    ---@return boolean
    function PX.partAllowed(name)
        local l = PX.lower(name)
        if l == "" then return false end
        for _, d in ipairs(CONFIG.PART_DENY) do if l:find(d, 1, true) then return false end end
        for _, a in ipairs(CONFIG.PART_ALLOW) do if l:find(a, 1, true) then return true end end
        return false
    end

    --- Nome amigável da peça (puro): primeira entrada de PART_LABELS que casa; senão o nome cru.
    ---@param name string
    ---@return string
    function PX.partLabel(name)
        local l = PX.lower(name)
        for _, e in ipairs(CONFIG.PART_LABELS) do
            if l:find(e[1], 1, true) then return e[2] end
        end
        return (tostring(name):gsub("^[Pp]art_", ""):gsub("^SM_", ""))
    end

    function PX.partVisible(c)
        if not valid(c) then return nil end
        local ok, r = pcall(function() return c:IsVisible() end)
        if ok and type(r) == "boolean" then return r end
        return nil
    end

    function PX.setPartHidden(v, name, hide)
        local c = findPart(v, name)
        if not c then return false, "peça não encontrada: " .. tostring(name) end
        local ok = pcall(function() c:SetVisibility(hide ~= true, true) end)
        if not ok then return false, "o carro recusou a peça" end
        if PX.partVisible(c) ~= (hide ~= true) then return false, "leitura da peça não bateu" end
        return true
    end

    local function catalogEntry(list, id)
        for _, c in ipairs(list or {}) do if c.id == id then return c end end
        return nil
    end

    function PX.kitsFor(model)
        local k = type(model) == "string" and CONFIG.KITS[model] or nil
        if type(k) == "table" and #k > 0 then return k end
        return nil
    end

    local function kitById(model, id)
        return catalogEntry(PX.kitsFor(model), id)
    end

    local function accessoryById(id)
        return catalogEntry(CONFIG.ACCESSORIES, id)
    end

    local function accessoryFit(acc, model)
        if type(acc) ~= "table" or type(acc.fits) ~= "table" or type(model) ~= "string" then return nil end
        local f = acc.fits[model]
        if type(f) == "table" and type(f.X) == "number" and type(f.Y) == "number" and type(f.Z) == "number" then
            return f
        end
        return nil
    end

    function PX.accessoriesFor(model)
        local out = {}
        for _, a in ipairs(CONFIG.ACCESSORIES) do
            if accessoryFit(a, model) then out[#out + 1] = a end
        end
        return out
    end

    -- Id do acessório gravado na ComponentTags (FName "MafiaBodyshopAcc:<id>"), ou nil.
    local function accTagOf(comp)
        local prefix = CONFIG.ACCESSORY_TAG_PREFIX
        local found = nil
        pcall(function()
            local tags = comp.ComponentTags
            for i = 1, #tags do
                local s = fnameString(tags[i])
                if s:sub(1, #prefix) == prefix then found = s:sub(#prefix + 1); break end
            end
        end)
        return found
    end

    -- Só ao criar o registro do carro (ao abrir): acha acessórios nossos que sobreviveram a um
    -- estado Lua novo (Ctrl+R). Classe /Script válida em cache; nunca K2_GetComponentsByClass(nil).
    local function scanAccessories(v, e)
        if #CONFIG.ACCESSORIES == 0 then return end
        local cls = class(P.staticMeshComp)
        if not (valid(v) and valid(cls)) then return end
        local arr = nil
        local ok = pcall(function() arr = v:K2_GetComponentsByClass(cls) end)
        if not ok or arr == nil then return end
        local found = 0
        pcall(function()
            for i = 1, #arr do
                local c = unwrap(arr[i])
                if valid(c) then
                    local id = accTagOf(c)
                    if id and accessoryById(id) and not e.accComps[id] then
                        e.accComps[id] = { obj = c, addr = addrOf(c) }
                        e.acc[id] = true
                        found = found + 1
                    end
                end
            end
        end)
        if found > 0 then log(string.format("acessórios encontrados no carro pela tag: %d", found)) end
    end

    function PX.wheelTargetPath(e, catalog, compName, id)
        if id == nil or id == "stock" then return e.stock.wheels[compName] end
        local c = catalogEntry(catalog, id)
        return c and c.mesh or nil
    end

    function PX.applyWheelSet(v, e, compNames, catalog, id)
        if type(e) ~= "table" then return false, "sem estado do carro" end
        local comps = PX.namedMeshComps(v, compNames)
        if #comps == 0 then return false, "o carro não tem esses componentes" end
        if id ~= "stock" and not catalogEntry(catalog, id) then return false, "opção desconhecida: " .. tostring(id) end
        local applied = 0
        for _, s in ipairs(comps) do
            local path = PX.wheelTargetPath(e, catalog, s.name, id)
            local mesh = path and loadStaticMesh(path) or nil
            if mesh and valid(s.comp) then
                local ok = pcall(function() s.comp:SetStaticMesh(mesh) end)
                if ok and PX.lower(meshPath(meshOf(s.comp))) == PX.lower(path) then applied = applied + 1 end
            end
        end
        if applied < #comps then return false, string.format("trocou %d de %d componentes", applied, #comps) end
        return true
    end

    -- Kit: cada peça citada por algum kit do modelo vai ao mesh do kit escolhido ou ao de série.
    function PX.applyKit(v, e, id)
        if type(e) ~= "table" then return false, "sem estado do carro" end
        local kit = nil
        if id ~= "stock" then
            kit = kitById(modelKeyOf(v), id)
            if not kit then return false, "kit desconhecido: " .. tostring(id) end
        end
        local want = {}
        for part, path in pairs(e.stock.kit) do want[part] = path end
        if kit then for _, p in ipairs(kit.parts) do want[p.part] = p.mesh end end
        local total, applied = 0, 0
        for part, path in pairs(want) do
            total = total + 1
            local c = findPart(v, part)
            local mesh = c and loadStaticMesh(path) or nil
            if c and mesh then
                local ok = pcall(function() c:SetStaticMesh(mesh) end)
                if ok and PX.lower(meshPath(meshOf(c))) == PX.lower(path) then applied = applied + 1 end
            end
        end
        if total == 0 then return false, "nenhuma peça do kit no carro" end
        if applied < total then return false, string.format("kit: trocou %d de %d peças", applied, total) end
        return true
    end

    local function installAccessory(v, e, acc)
        local ref = e.accComps[acc.id]
        if ref and valid(ref.obj) and addrOf(ref.obj) == ref.addr then return true end
        e.accComps[acc.id] = nil
        local fit = accessoryFit(acc, modelKeyOf(v))
        if not fit then return false, "sem encaixe conferido para este modelo" end
        local mesh = loadStaticMesh(acc.mesh)
        local cls, kml = class(P.staticMeshComp), class(P.kml)
        if not (mesh and valid(cls) and valid(kml) and valid(v)) then return false, "mesh/classe ausente" end
        local comp = nil
        local ok, err = pcall(function()
            local xf = kml:MakeTransform({ X = fit.X, Y = fit.Y, Z = fit.Z },
                { Pitch = fit.Pitch or 0, Yaw = fit.Yaw or 0, Roll = fit.Roll or 0 }, { X = 1, Y = 1, Z = 1 })
            comp = v:AddComponentByClass(cls, false, xf, false)
        end)
        if not (ok and valid(comp)) then return false, "AddComponentByClass falhou: " .. tostring(err) end
        pcall(function() comp:SetCollisionEnabled(0) end)
        pcall(function() comp:SetStaticMesh(mesh) end)
        if PX.lower(meshPath(meshOf(comp))) ~= PX.lower(acc.mesh) then
            pcall(function() comp:K2_DestroyComponent(comp) end)
            return false, "o mesh do acessório não pegou"
        end
        local okTag = pcall(function()
            local tags = comp.ComponentTags
            tags[#tags + 1] = FName(CONFIG.ACCESSORY_TAG_PREFIX .. acc.id)
        end)
        if not okTag then log("acessório sem tag (não será achado depois de um Ctrl+R): " .. acc.id) end
        e.accComps[acc.id] = { obj = comp, addr = addrOf(comp) }
        return true
    end

    local function removeAccessory(e, id)
        local ref = e.accComps[id]
        e.accComps[id] = nil
        if ref and valid(ref.obj) and addrOf(ref.obj) == ref.addr then
            local ok = pcall(function() ref.obj:K2_DestroyComponent(ref.obj) end)
            if not ok then return false, "não removeu o acessório" end
        end
        return true
    end

    -- Liga/desliga o acessório físico (não mexe no estado pago e.acc).
    function PX.setAccessory(v, e, id, on)
        if type(e) ~= "table" then return false, "sem estado do carro" end
        local acc = accessoryById(id)
        if not acc then return false, "acessório desconhecido: " .. tostring(id) end
        if on then return installAccessory(v, e, acc) end
        return removeAccessory(e, id)
    end

    function PX.applyPerf(v, levels)
        if not valid(v) then return false, "carro inválido" end
        local st = PX.composeUpgrade(levels)
        local ok, err = pcall(function() v:SetUpgradeState(st) end)
        if not ok then return false, "SetUpgradeState falhou: " .. tostring(err) end
        return true
    end

    function PX.copyTable(t)
        local out = {}
        for k, val in pairs(t or {}) do out[k] = val end
        return out
    end

    function PX.sortedKeys(t)
        local out = {}
        for k, val in pairs(t or {}) do if val then out[#out + 1] = k end end
        table.sort(out)
        return out
    end

    -- Registro novo do carro: captura (e fixa) os meshes de série e procura acessórios pela tag.
    local function newModsEntry(v)
        local e = { stock = { wheels = {}, kit = {} }, rim = "stock", tire = "stock", kit = "stock",
                    hidden = {}, acc = {}, accComps = {}, perf = {} }
        for _, list in ipairs({ CONFIG.RIM_COMPONENTS, CONFIG.TIRE_COMPONENTS }) do
            for _, s in ipairs(PX.namedMeshComps(v, list)) do
                e.stock.wheels[s.name] = pinStockMesh(meshOf(s.comp))
            end
        end
        for _, kit in ipairs(PX.kitsFor(modelKeyOf(v)) or {}) do
            for _, p in ipairs(kit.parts) do
                local c = e.stock.kit[p.part] == nil and findPart(v, p.part) or nil
                local path = c and meshPath(meshOf(c)) or nil
                if path and PX.lower(path) == PX.lower(p.mesh) then
                    -- Já está com o mesh do kit (estado Lua novo): o de série é desconhecido.
                    e.kit = kit.id
                elseif path then
                    e.stock.kit[p.part] = pinStockMesh(meshOf(c))
                end
            end
        end
        scanAccessories(v, e)
        return e
    end

    local function wheelsMatch(v, e)
        for _, pair in ipairs({ { CONFIG.RIM_COMPONENTS, CONFIG.RIMS, e.rim }, { CONFIG.TIRE_COMPONENTS, CONFIG.TIRES, e.tire } }) do
            for _, s in ipairs(PX.namedMeshComps(v, pair[1])) do
                local want = PX.wheelTargetPath(e, pair[2], s.name, pair[3])
                if want and PX.lower(meshPath(meshOf(s.comp))) ~= PX.lower(want) then return false end
            end
        end
        return true
    end

    -- Estado pago das peças deste carro na sessão (S.modsByCar). Só ao abrir/aplicar registro:
    -- revalida contra o carro (rodas trocadas por fora = registro novo; acessório destruído ou peça
    -- reexibida por fora saem do estado pago).
    function PX.modsEntry(v)
        local key = engineKey(v)
        if not key then return nil end
        local e = S.modsByCar[key]
        if not (type(e) == "table" and type(e.stock) == "table" and wheelsMatch(v, e)) then
            e = newModsEntry(v)
            S.modsByCar[key] = e
        end
        for id, ref in pairs(e.accComps) do
            if not (valid(ref.obj) and addrOf(ref.obj) == ref.addr) then
                e.accComps[id] = nil
                e.acc[id] = nil
            end
        end
        for id in pairs(e.acc) do
            if not e.accComps[id] then e.acc[id] = nil end
        end
        for name in pairs(e.hidden) do
            if PX.partVisible(findPart(v, name)) ~= false then e.hidden[name] = nil end
        end
        return e
    end
end

---------------------------------------------------------------------------
-- Elegibilidade: só carro comum, não carro de missão, não carcaça/em chamas, a pé.
---------------------------------------------------------------------------
local function actorTags(actor)
    local names = {}
    pcall(function()
        local tags = actor.Tags
        for i = 1, #tags do names[#names + 1] = fnameString(tags[i]) end
    end)
    return names
end

local function missionTagged(v)
    for _, t in ipairs(actorTags(v)) do
        local l = t:lower()
        if l:find("mafiavehicledamagewreck", 1, true) then return true, "carcaça" end
        for _, bad in ipairs(CONFIG.MISSION_TAG_SUBSTRINGS) do
            if l:find(bad, 1, true) then return true, "tag de missão: " .. t end
        end
    end
    return false
end

local function distance2D(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy) / 100.0 -- cm -> m
end

local function playerInVehicle(v)
    local ok, inside = pcall(function() return v:IsPlayerInVehicle() end)
    return ok and inside == true
end

local function eligible(v)
    if not valid(v) then return false, "carro inválido" end
    if playerInVehicle(v) then return false, "saia do carro para abrir o bodyshop" end
    local bad, why = missionTagged(v)
    if bad then return false, why end
    local vd = rawget(_G, "MafiaVehicleDamage")
    if type(vd) == "table" and type(vd.StageOf) == "function" then
        local ok, stage = pcall(vd.StageOf, v)
        if ok and (stage == "burning" or stage == "wreck") then return false, "carro em chamas/destruído" end
    end
    return true
end

local function missionContextOk(pawn)
    if CONFIG.ALLOW_IN_MISSIONS then return true end
    local lib, cls = class(P.subsysLib), class(P.missionSubsys)
    if not (valid(lib) and valid(cls)) then return true end
    local ok, ms = pcall(function() return lib:GetWorldSubsystem(pawn, cls) end)
    if not ok or not valid(ms) then return true end
    local okMode, mode = pcall(function() return ms:GetProgressionMode() end)
    if not okMode or mode == nil then return true end
    local tag = ""
    pcall(function() tag = fnameString(mode.TagName) end)
    if not tag:find("FreeRide", 1, true) then return false end
    local okJob, job = pcall(function() return ms:IsActiveJobActivity() end)
    if okJob and job == true then return false end
    return true
end

---------------------------------------------------------------------------
-- Carros por perto (uma varredura pontual, só ao abrir pela tecla; nunca em loop)
---------------------------------------------------------------------------
local function getAllVehicles()
    local gs, w, cls = UEHelpers.GetGameplayStatics(), getWorld(), class(P.vehicle)
    if not (valid(gs) and w and valid(cls)) then return {} end
    local arr = {}
    local ok = pcall(function() gs:GetAllActorsOfClass(w, cls, arr) end)
    if not ok then log("GetAllActorsOfClass falhou") return {} end
    local out = {}
    for _, e in ipairs(arr) do
        local a = nil
        pcall(function() a = e:get() end)
        if valid(a) then out[#out + 1] = a end
    end
    return out
end

local function findNearbyVehicle(pawn)
    local ppos = nil
    pcall(function() ppos = pawn:K2_GetActorLocation() end)
    if not ppos then return nil end
    local best, bestD, anyD = nil, CONFIG.RANGE_M, nil
    for _, v in ipairs(getAllVehicles()) do
        if valid(v) then
            local loc = nil
            pcall(function() loc = v:K2_GetActorLocation() end)
            if loc and math.abs(loc.Z - ppos.Z) <= CONFIG.MAX_DZ_M * 100 then
                local d = distance2D(ppos, loc)
                if not anyD or d < anyD then anyD = d end
                if d <= bestD then best, bestD = v, d end
            end
        end
    end
    -- anyD: o carro mais próximo de qualquer distância (só para o aviso de "longe demais").
    return best, bestD, anyD
end

---------------------------------------------------------------------------
-- Oficinas físicas (CONFIG.SHOPS) e câmera cinematográfica.
--
-- Fluxo: o carro para na vaga (loc), o jogador desce e fica na área (radius). A cada passo do
-- vigia o módulo procura um carro elegível na vaga (varredura espaçada de 2 s, só dentro da
-- oficina) e mostra "E — OFICINA" pela MafiaUI. O E é dividido com a entrada nativa do jogo:
-- quando o jogo oferece "entrar no carro" (Interactable_Enter em alcance/available), o prompt da
-- oficina NÃO aparece — o E continua sendo entrar. Assim não há bloqueio nenhum no carro e o
-- jogador nunca fica preso: basta andar até a porta para entrar, ou ficar ao lado para a oficina.
---------------------------------------------------------------------------
local function shopRadiusM(shop)
    return tonumber(shop.radius) or CONFIG.SHOP_RADIUS_M
end

local function shopBayRadiusM(shop)
    return tonumber(shop.bayRadius) or CONFIG.SHOP_BAY_RADIUS_M
end

local function shopAtPlayer(pawn)
    local p = nil
    pcall(function() p = pawn:K2_GetActorLocation() end)
    if not p then return nil end
    for _, s in ipairs(CONFIG.SHOPS) do
        if type(s) == "table" and type(s.loc) == "table" and type(s.loc.X) == "number" then
            local d = distance2D(p, s.loc)
            if d <= shopRadiusM(s)
                and math.abs(p.Z - (s.loc.Z or p.Z)) <= 400 then -- 4 m de diferença vertical
                return s, p, d
            end
        end
    end
    return nil, p
end

-- Oficina dona da vaga onde o carro está (usado pelo G móvel para herdar título/câmera/spawn).
local function shopForVehicle(v)
    local loc = nil
    pcall(function() loc = v:K2_GetActorLocation() end)
    if not loc then return nil end
    for _, s in ipairs(CONFIG.SHOPS) do
        if type(s) == "table" and type(s.loc) == "table" and type(s.loc.X) == "number"
            and distance2D(loc, s.loc) <= shopBayRadiusM(s) then
            return s
        end
    end
    return nil
end

-- Velocidade como escalar (GetVelocitySize/GetForwardVelocity): sem leitura de struct por ator
-- no ciclo de 2 s. Se os dois campos faltarem, conta como parado (o raio da vaga é curto).
local function vehicleSpeedCms(v)
    local size = nil
    pcall(function() size = v:GetVelocitySize() end)
    if type(size) == "number" then return math.abs(size) end
    local f = nil
    pcall(function() f = v:GetForwardVelocity() end)
    if type(f) == "number" then return math.abs(f) end
    return 0
end

-- Carro parado na vaga: mais próximo de loc dentro de bayRadius (elegível). Uma varredura
-- GetAllActorsOfClass por passo de SHOP_SCAN_SEC, nunca por frame.
local function vehicleInBay(shop)
    if not (shop and shop.loc) then return nil end
    local best, bestD = nil, shopBayRadiusM(shop)
    for _, v in ipairs(getAllVehicles()) do
        if valid(v) then
            local loc = nil
            pcall(function() loc = v:K2_GetActorLocation() end)
            if loc and math.abs(loc.Z - (shop.loc.Z or loc.Z)) <= CONFIG.MAX_DZ_M * 100 then
                local d = distance2D(loc, shop.loc)
                if d <= bestD and vehicleSpeedCms(v) <= CONFIG.SHOP_PARK_MAX_CMS and eligible(v) then
                    best, bestD = v, d
                end
            end
        end
    end
    return best, bestD
end

local function hidePromptText()
    if not S.promptShown then return end
    S.promptShown = false
    local ui = mafiaUI()
    if ui and type(ui.Prompt) == "function" then pcall(ui.Prompt, "") end
end

local function clearPrompt(reason)
    hidePromptText()
    S.promptShop = nil
    S.promptVehicle = nil
end

-- A entrada nativa (E do jogo) está disponível agora? Mesmos campos que o MafiaCarTheft usa
-- (Interactable_Enter.InteractableState + PrimaryInteraction.CurrentInteractState; leituras
-- protegidas: campo ausente conta como "não disponível"). Quando o jogo oferece a entrada, o
-- prompt da oficina não aparece: o E da porta continua sendo entrar no carro.
local INTERACTABLE_IN_RANGE = 3
local INTERACTABLE_BEST = 4
local INTERACTION_AVAILABLE = 2

local function nativeEntryAvailable(v)
    if not valid(v) then return false end
    local blocked = false
    pcall(function() blocked = v:IsPlayerEnteringBlocked() == true end)
    if blocked then return false end
    local comp = nil
    pcall(function() comp = v.Interactable_Enter end)
    if not valid(comp) then return false end
    local state = nil
    pcall(function() state = comp.InteractableState end)
    if state ~= INTERACTABLE_IN_RANGE and state ~= INTERACTABLE_BEST then return false end
    local interaction = nil
    pcall(function() interaction = comp.PrimaryInteraction end)
    if not valid(interaction) then return false end
    local cur = nil
    pcall(function() cur = interaction.CurrentInteractState end)
    return cur == INTERACTION_AVAILABLE
end

local function showPrompt(shop, v)
    local ui = mafiaUI()
    if not (ui and type(ui.Prompt) == "function") then
        if not S.promptNoUi then S.promptNoUi = true; log("oficina: MafiaUI ausente; prompt indisponível") end
        return false
    end
    S.promptShop = shop
    S.promptVehicle = { obj = v, addr = addrOf(v), name = nameOf(v) }
    local nowS = os.time()
    if not S.promptShown then
        local okP, shown = pcall(ui.Prompt, T("Oficina", "Body shop"), CONFIG.PROMPT_KEY)
        if not (okP and shown) then
            if not S.promptNoUi then
                S.promptNoUi = true
                log("oficina: MafiaUI.Prompt falhou; prompt indisponível")
            end
            return false
        end
        S.promptShown, S.promptAt = true, nowS
        log("oficina: prompt E na vaga (" .. tostring(shop.name or shop.id) .. ")")
    elseif not S.promptAt or nowS - S.promptAt >= 2 then
        -- O MafiaUI reconstrói o widget na troca de mundo; reemite de 2 em 2 s enquanto mostrado.
        S.promptAt = nowS
        local okP, shown = pcall(ui.Prompt, T("Oficina", "Body shop"), CONFIG.PROMPT_KEY)
        if not (okP and shown) then S.promptShown = false end
    end
    return true
end

-- Chamado pelo vigia (500 ms). Não roda com o painel aberto.
local function shopWatch()
    if #CONFIG.SHOPS == 0 then
        if S.promptShown then clearPrompt("sem oficinas") end
        return
    end
    if S.open then return end
    if rawget(_G, "MAFIABODYSHOP_TEST_MODE") then return end
    if not S.enabled then return clearPrompt("desligado") end
    if gamePaused() then return clearPrompt("pausado") end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        if ok and open then return clearPrompt("menu aberto") end
    end
    local pawn = getPlayer()
    if not pawn then return clearPrompt("sem jogador") end
    local attached = nil
    pcall(function() attached = pawn:GetAttachParentActor() end)
    if valid(attached) then return clearPrompt("dentro de veículo") end

    -- A mesma porta de missão/job do openFor, checada a cada 2 s (não oferece o que vai recusar).
    local now = os.time()
    if not S.missionOkAt or now - S.missionOkAt >= CONFIG.SHOP_SCAN_SEC then
        S.missionOkAt = now
        S.missionOk = missionContextOk(pawn)
    end
    if S.missionOk == false then return clearPrompt("fora do Free Ride/job") end

    local shop, ppos = shopAtPlayer(pawn)
    if not shop then return clearPrompt("saiu") end

    -- Varredura espaçada: 2 s enquanto não há carro; 10 s quando um já está na vaga (o carro
    -- guardado é revalidado a cada passo e largado se sair do raio da vaga).
    local haveBay = type(S.bayVehicle) == "table" and valid(S.bayVehicle.obj)
    local due = S.bayScanShop ~= shop.id or not S.bayScanAt
        or now - S.bayScanAt >= (haveBay and CONFIG.SHOP_RESCAN_SEC or CONFIG.SHOP_SCAN_SEC)
    if due then
        S.bayScanShop, S.bayScanAt = shop.id, now
        local v = vehicleInBay(shop)
        S.bayVehicle = valid(v) and { obj = v, addr = addrOf(v), name = nameOf(v) } or nil
    end
    local b = S.bayVehicle
    if not (type(b) == "table" and valid(b.obj) and addrOf(b.obj) == b.addr
            and nameOf(b.obj) == b.name) then
        return clearPrompt("sem carro na vaga")
    end
    local vloc = nil
    pcall(function() vloc = b.obj:K2_GetActorLocation() end)
    if not vloc or distance2D(vloc, shop.loc) > shopBayRadiusM(shop) + 0.5 then
        S.bayVehicle, S.bayScanAt = nil, nil
        return clearPrompt("carro saiu da vaga")
    end
    if distance2D(ppos, vloc) > CONFIG.RANGE_M then
        return clearPrompt("longe do carro")
    end
    -- O E da porta é a entrada nativa; a oficina só aparece quando o jogo não está oferecendo entrar.
    if nativeEntryAvailable(b.obj) then return clearPrompt("entrada nativa") end
    showPrompt(shop, b.obj)
end

---------------------------------------------------------------------------
-- Câmera cinematográfica: camera actor nativo (/Script/Engine.CameraActor), órbita lenta em
-- volta do carro, com volta para o pawn ao fechar. Qualquer falha cai na câmera normal.
---------------------------------------------------------------------------
local function cameraClass()
    return class("/Script/Engine.CameraActor")
end

-- Lua 5.4 não tem math.atan2 (o atan de 2 args já é atan2); LuaJIT tem math.atan2.
local function atan2(y, x)
    if math.atan2 then return math.atan2(y, x) end
    return math.atan(y, x)
end

local function lookRotation(from, to)
    local dx, dy, dz = to.X - from.X, to.Y - from.Y, to.Z - from.Z
    local flat = math.sqrt(dx * dx + dy * dy)
    return { Pitch = math.deg(atan2(dz, flat)), Yaw = math.deg(atan2(dy, dx)), Roll = 0 }
end

-- Enquadramento atual da órbita (C alterna; a tela nativa usa a lista mais afastada).
function PX.camPresets()
    local list = S.native and CONFIG.NATIVE_CAMERA or CONFIG.CAMERA_PRESETS
    if type(list) ~= "table" or #list == 0 then
        list = { { radius = CONFIG.CAMERA_RADIUS_M, height = CONFIG.CAMERA_HEIGHT_M, fov = CONFIG.CAMERA_FOV } }
    end
    return list
end
function PX.camPreset()
    local list = PX.camPresets()
    return list[S.camIdx or 1] or list[1]
end

local function cameraStop(reason)
    if rawget(_G, "MAFIABODYSHOP_camLoop") then
        pcall(CancelDelayedAction, _G.MAFIABODYSHOP_camLoop)
        _G.MAFIABODYSHOP_camLoop = nil
    end
    _G.MAFIABODYSHOP_camGen = {}
    local c = S.cam
    S.cam = nil
    if type(c) ~= "table" then return end
    local pc = getPC()
    local cam, camAddr = c.obj, c.addr

    -- Devolve o jogador se o view target ainda for a nossa câmera (ou um alvo inválido).
    local function restorePlayer(blend)
        if not valid(pc) then return end
        local back = getPlayer()
        if not valid(back) then pcall(function() back = pc.Pawn end) end
        if valid(back) then
            pcall(function()
                pc:SetViewTargetWithBlend(back, blend or CONFIG.CAMERA_BLEND_S, 4, 0.5, false)
            end)
        end
    end
    local function currentlyCam()
        if not valid(pc) then return false end
        local t = nil
        pcall(function() t = pc:GetViewTarget() end)
        return valid(t) and addrOf(t) == camAddr
    end
    local function viewBroken()
        if not valid(pc) then return false end
        local t = nil
        pcall(function() t = pc:GetViewTarget() end)
        return t == nil or not valid(t)
    end

    if currentlyCam() or viewBroken() then restorePlayer() end
    if not valid(cam) then return end

    -- Destruir só depois que o blend sair da câmera: o camera manager ainda pode estar usando
    -- o ator pendurado. Se o blend não terminar (pausa/morte), insiste por ~3 s e depois força.
    local tries = 0
    local function tryDestroy()
        tries = tries + 1
        if not valid(cam) then return end
        if currentlyCam() or viewBroken() then
            if tries <= 15 then
                restorePlayer(0.2)
                -- ExecuteWithDelay roda no thread assíncrono do UE4SS e corrompeu o heap Lua
                -- (minidump das 18:22): só a variante do game thread.
                ExecuteInGameThreadWithDelay(200, tryDestroy)
                return
            end
            restorePlayer(0.0)
        end
        if valid(cam) then pcall(function() cam:K2_DestroyActor() end) end
    end
    ExecuteInGameThreadWithDelay(math.floor((CONFIG.CAMERA_BLEND_S + 0.4) * 1000), tryDestroy)
    log("câmera: voltou ao jogador (" .. tostring(reason or "fechou") .. ")")
end

-- Centro e meio-tamanho do carro por GetActorBounds. Ao vivo (28/11) o AABB vem inflado (~1 m a
-- mais que a carroceria em X/Y/Z, caixa alinhada ao mundo) e às vezes absurdo (um Dufort 30 deu
-- 870x969 cm, centro a 9 m da origem). Por isso: centro do bounds só perto da origem (senão a
-- origem + CAMERA_LOOK_Z_CM); meio-comprimento = maior extent - BOUNDS_PAD, preso em
-- BOUNDS_HALF_MIN..MAX. nil = bounds indisponível; quem chama cai na origem.
function PX.carGeometry(v)
    local l = nil
    pcall(function() l = v:K2_GetActorLocation() end)
    if not l then return nil end
    local center = { X = l.X, Y = l.Y, Z = l.Z + CONFIG.CAMERA_LOOK_Z_CM }
    local o, e = {}, {}
    local ok = pcall(function() v:GetActorBounds(true, o, e, false) end)
    if not (ok and type(o.X) == "number" and type(e.X) == "number" and type(e.Y) == "number") then
        return center, nil
    end
    local off = math.sqrt((o.X - l.X) ^ 2 + (o.Y - l.Y) ^ 2)
    if off <= (tonumber(CONFIG.CAMERA_BOUNDS_MAX_OFF_CM) or 150) then
        center.X, center.Y = o.X, o.Y
        center.Z = math.max(l.Z + 30, math.min(o.Z or center.Z, l.Z + 130))
    end
    local half = math.max(e.X, e.Y) - (tonumber(CONFIG.CAMERA_BOUNDS_PAD_CM) or 80)
    half = math.max(tonumber(CONFIG.CAMERA_HALF_MIN_CM) or 190, math.min(half, tonumber(CONFIG.CAMERA_HALF_MAX_CM) or 320))
    return center, { half = half, raw = { X = e.X, Y = e.Y, Z = e.Z }, off = off }
end

local function dist3(a, b)
    local dx, dy, dz = b.X - a.X, b.Y - a.Y, b.Z - a.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function lerp3(a, b, t)
    return { X = a.X + (b.X - a.X) * t, Y = a.Y + (b.Y - a.Y) * t, Z = a.Z + (b.Z - a.Z) * t }
end

-- Distância horizontal que mostra o carro inteiro: o raio do preset é o mínimo; recua até a
-- diagonal do carro (x FIT) caber na fração da largura da tela (coluna do meio na tela nativa).
-- FOV da CameraComponent é horizontal.
function PX.camFrameDist(pre, ext)
    local base = (tonumber(pre.radius) or CONFIG.CAMERA_RADIUS_M) * 100
    if type(ext) ~= "table" then return base end
    local fov = tonumber(pre.fov) or CONFIG.CAMERA_FOV
    local frac = tonumber(S.native and CONFIG.CAMERA_FRAME_FRAC_NATIVE or CONFIG.CAMERA_FRAME_FRAC) or 0.5
    local half = math.atan(frac * math.tan(math.rad(fov / 2)))
    local r = tonumber(ext.half) or math.sqrt(ext.X * ext.X + ext.Y * ext.Y)
    local need = r * (tonumber(CONFIG.CAMERA_FIT) or 1) / math.tan(half)
    return math.max(base, need)
end

-- Desvio da mira (graus) para o carro ficar no centro da coluna do meio, não no da tela.
function PX.camAimOffset(fov)
    local c = CONFIG.NATIVE_CENTER_PX
    if not (S.native and type(c) == "table") then return 0, 0 end
    local t = math.tan(math.rad((tonumber(fov) or CONFIG.CAMERA_FOV) / 2))
    local nx = ((tonumber(c.X) or 960) - 960) / 960
    local ny = ((tonumber(c.Y) or 540) - 540) / 540
    return math.deg(math.atan(nx * t)), math.deg(math.atan(ny * t * 9 / 16))
end

function PX.camAim(loc, center)
    local rot = lookRotation(loc, center)
    local dYaw, dPitch = PX.camAimOffset(PX.camPreset().fov)
    rot.Yaw = rot.Yaw - dYaw       -- câmera gira para a esquerda: o carro vai para a direita
    rot.Pitch = rot.Pitch + dPitch -- câmera olha mais para cima: o carro desce na tela
    return rot
end

-- Distância livre (cm, já sem a margem) de `from` até `to` e o comprimento total. Sphere trace
-- por canal; o mais curto vence. Ignora o carro e o jogador (relido aqui, nunca guardado). O
-- carro em geo.car só é usado depois de o chamador conferir o mundo (crash 28/11 22:42).
function PX.camClearDist(geo, from, to)
    local len = dist3(from, to)
    local lib = geo.lib
    if not (CONFIG.CAMERA_COLLISION and lib) then return len, len end
    local ctx = getPlayer() or geo.testCtx -- testCtx: só os testes puros (sem jogador)
    if not ctx then return len, len end
    local ignore = { ctx }
    if geo.car and valid(geo.car) and addrOf(geo.car) == geo.carAddr then ignore[2] = geo.car end
    local zero = { R = 0, G = 0, B = 0, A = 0 }
    local best = len
    for _, ch in ipairs(CONFIG.CAMERA_TRACE_CHANNELS or { 0 }) do
        local hit = {}
        local ok, blocked = pcall(function()
            return lib:SphereTraceSingle(ctx, from, to, CONFIG.CAMERA_PROBE_CM, ch, false, ignore, 0, hit,
                true, zero, zero, 0)
        end)
        if ok and blocked == true then
            local d = tonumber(hit.Distance)
            local l = hit.Location
            if (not d or d <= 0) and type(l) == "table" and type(l.X) == "number" then d = dist3(from, l) end
            if not d and tonumber(hit.Time) then d = hit.Time * len end
            if d and d < best then best = d end
            geo.hits = (geo.hits or 0) + 1
        elseif not ok and not geo.traceWarned then
            geo.traceWarned = true
            log("câmera: trace indisponível (" .. tostring(blocked) .. "); sem colisão")
        end
    end
    geo.traces = (geo.traces or 0) + 1
    if best < len then best = math.max(0, best - (tonumber(CONFIG.CAMERA_MARGIN_CM) or 45)) end
    return best, len
end

-- Posição da câmera para o ângulo `a` com o enquadramento atual. search = procura outro ângulo
-- (dir 1 = só para frente, como a órbita; nil = alterna +/-) e sobe LIFT_CM se o lado estiver
-- tapado. Devolve { angle, lift, frac, want, loc }; frac = parte livre da linha centro->câmera.
function PX.camSolve(geo, a, search, dir, lift0)
    local pre = PX.camPreset()
    local dist = PX.camFrameDist(pre, geo.ext)
    local h = (tonumber(pre.height) or CONFIG.CAMERA_HEIGHT_M) * 100
    local minFrac = tonumber(CONFIG.CAMERA_MIN_FRAC) or 0.8
    local step = math.max(5, tonumber(CONFIG.CAMERA_SEARCH_DEG) or 20)
    local lift = tonumber(CONFIG.CAMERA_LIFT_CM) or 0
    local lifts = ((search or (lift0 or 0) > 0) and lift > 0) and { 0, lift } or { 0 }
    local n = search and (math.floor(360 / step) - 1) or 0
    local best = nil
    for i = 0, n do
        local off
        if dir then
            off = i * step * dir
        else
            off = (i % 2 == 1) and math.ceil(i / 2) * step or -math.ceil(i / 2) * step
        end
        local ang = (a + off) % 360
        for _, up in ipairs(lifts) do
            local rad = math.rad(ang)
            local want = { X = geo.center.X + math.cos(rad) * dist, Y = geo.center.Y + math.sin(rad) * dist,
                           Z = geo.center.Z + h + up }
            local free, len = PX.camClearDist(geo, geo.center, want)
            local frac = len > 0 and math.min(1, free / len) or 1
            local cand = { angle = ang, lift = up, frac = frac, want = want, loc = lerp3(geo.center, want, frac) }
            if frac >= minFrac then return cand end
            if not best or frac > best.frac then best = cand end
        end
    end
    return best
end

-- Geometria da câmera: centro/tamanho do carro e a biblioteca de traces (CDO, vive o processo;
-- StaticFindObject só aqui, ao abrir, com cache em CLASSES; nunca no laço).
function PX.camGeometry(v)
    local o, e = PX.carGeometry(v)
    if not o then return nil end
    local lib = class("/Script/Engine.Default__KismetSystemLibrary")
    return { center = o, ext = e, lib = lib, car = v, carAddr = addrOf(v) }
end

local function cameraStart(v, shop)
    if not CONFIG.CAMERA then return end
    local world, pc = getWorld(), getPC()
    if not (world and pc) then return end
    local geo = PX.camGeometry(v)
    if not geo then return end
    local cls = cameraClass()
    if not valid(cls) then return end
    cameraStop("reabriu")

    local center = geo.center
    local angle = tonumber(shop and shop.camAngle)
    if not angle then
        angle = 35
        local pawn = getPlayer()
        if valid(pawn) then
            local ppos = nil
            pcall(function() ppos = pawn:K2_GetActorLocation() end)
            if ppos then angle = math.deg(atan2(ppos.Y - center.Y, ppos.X - center.X)) + 20 end
        end
    end

    -- Abrir: procura a primeira vista livre perto do ângulo pedido (alterna os dois lados).
    local sol = PX.camSolve(geo, angle, true)
    if not sol then return end
    local ok, cam = pcall(function() return world:SpawnActor(cls, sol.loc, PX.camAim(sol.loc, center)) end)
    if not (ok and valid(cam)) then log("câmera: spawn falhou; seguindo sem câmera"); return end
    pcall(function() cam.CameraComponent:SetFieldOfView(tonumber(PX.camPreset().fov) or CONFIG.CAMERA_FOV) end)
    local okBlend = pcall(function()
        pc:SetViewTargetWithBlend(cam, CONFIG.CAMERA_BLEND_S, 4, 0.5, false)
    end)
    if not okBlend then
        log("câmera: SetViewTargetWithBlend recusou; seguindo sem câmera")
        pcall(function() cam:K2_DestroyActor() end)
        return
    end
    S.cam = { obj = cam, addr = addrOf(cam), center = center, angle = sol.angle, lift = sol.lift,
              free = sol.frac, geo = geo,
              car = v, carAddr = addrOf(v), pcAddr = addrOf(pc), worldAddr = addrOf(world) }
    log(string.format("câmera: orbitando o carro (ângulo %.0f, livre %.0f%%, subida %d cm, meio-comprimento %s, %d traces)",
        sol.angle, sol.frac * 100, sol.lift, geo.ext and string.format("%.0f", geo.ext.half) or "?", geo.traces or 0))

    local gen = {}
    _G.MAFIABODYSHOP_camGen = gen
    local ticks = 0
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.CAMERA_MS, function()
        if _G.MAFIABODYSHOP_camGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        local c = S.cam
        -- Mundo trocou (morte/recarga): a câmera, o carro e o PC guardados podem estar soltos;
        -- valid()/addrOf neles já é acesso a UObject (crash 28/11 22:42 em FindProperty). Larga
        -- tudo sem tocar. Só o mundo é relido (objeto novo).
        if type(c) == "table" and addrOf(getWorld()) ~= c.worldAddr then
            S.cam = nil
            if handle then pcall(CancelDelayedAction, handle) end
            _G.MAFIABODYSHOP_camLoop = nil
            return true
        end
        if not (S.open and type(c) == "table" and valid(c.obj)) then
            if handle then pcall(CancelDelayedAction, handle) end
            _G.MAFIABODYSHOP_camLoop = nil
            return true
        end
        -- O carro assenta/rola alguns cm ao estacionar; recentra a cada ~2 s (uma leitura só).
        ticks = ticks + 1
        local g = c.geo
        if ticks % 20 == 0 and valid(c.car) and addrOf(c.car) == c.carAddr then
            local o, e = PX.carGeometry(c.car)
            if o then
                center.X, center.Y, center.Z = o.X, o.Y, o.Z
                if e then g.ext = e end
            end
        end
        -- Passo da órbita com colisão: 1-4 traces por passo de 100 ms (não por frame). Tapou
        -- (parede chegando, ou C pediu nova vista): procura a próxima vista livre, para frente na
        -- órbita ou alternando os lados depois do C.
        local research = c.research
        c.research = nil
        local minFrac = tonumber(CONFIG.CAMERA_MIN_FRAC) or 0.8
        local sol = PX.camSolve(g, (c.angle + (research and 0 or CONFIG.CAMERA_ORBIT_DEG)) % 360,
            false, nil, c.lift)
        if sol and sol.frac < minFrac then
            sol = PX.camSolve(g, sol.angle, true, (not research) and 1 or nil) or sol
            research = true
        end
        if sol then
            -- Encosta na hora (nunca atravessa); afasta suave (sem salto ao sair de trás de algo).
            if research or sol.frac < (c.free or 1) then
                c.free = sol.frac
            else
                c.free = c.free + (sol.frac - c.free) * 0.25
            end
            c.angle, c.lift = sol.angle, sol.lift
            local loc = lerp3(center, sol.want, c.free)
            pcall(function() c.obj:K2_SetActorLocation(loc, false, {}, true) end)
            pcall(function() c.obj:K2_SetActorRotation(PX.camAim(loc, center), true) end)
        end
        -- O jogo pode trocar o view target (modos de câmera nativos); reafirma se acontecer.
        -- Se ele recusar por ~3 s seguidos, desiste e volta à câmera do jogador.
        -- O PlayerController NÃO fica guardado: um PC novo (respawn) deixaria o antigo solto e
        -- valid() nele já crasha. getPC() é o UEHelpers do MafiaFreeRide (sem FindAllOf).
        local pc2 = getPC()
        if valid(pc2) then
            local cur = nil
            pcall(function() cur = pc2:GetViewTarget() end)
            if valid(cur) and addrOf(cur) == c.addr then
                c.miss = 0
            else
                c.miss = (c.miss or 0) + 1
                if c.miss <= 30 then
                    pcall(function() pc2:SetViewTargetWithBlend(c.obj, 0.2, 2, 0.5, false) end)
                elseif not c.missLogged then
                    c.missLogged = true
                    log("câmera: o jogo não aceitou o view target; voltando à câmera normal")
                    cameraStop("view target recusado")
                    return true
                end
            end
        end
        return false
    end)
    _G.MAFIABODYSHOP_camLoop = handle
end

---------------------------------------------------------------------------
-- Registro local: recriar o estado pago de um carro em outro carro (ou num carro novo).
-- Ordem de aplicação: livery ANTES das cores, depois placa, sujeira etc., motor, e (no spawn)
-- destravar interações + ligar ao entrar. Nada de save/missão; emite vehicle_state_applied.
---------------------------------------------------------------------------
local function recordById(id)
    local n = tonumber(id)
    if not n then return nil end
    for _, r in ipairs(S.saved) do if r.id == n then return r end end
    return nil
end

local function spawnerPathForModel(model)
    if type(model) ~= "string" or model == "" then return nil end
    return string.format(
        "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_%s.BP_Spawner_Vehicle_%s_C",
        model, model)
end

local function spawnerPathOf(v)
    local key = modelKeyOf(v)
    return key and spawnerPathForModel(key) or nil
end

local function readDirt(v)
    if not valid(v) then return {} end
    return {
        dirt = readFloat(v, "GetVehicleDirt") or 0,
        mud = readFloat(v, "GetVehicleMud") or 0,
        rust = readFloat(v, "GetVehicleRust") or 0,
        burn = readFloat(v, "GetVehicleBurn") or 0,
        wetness = readFloat(v, "GetVehicleWetness") or 0,
    }
end

local function applyDirt(v, rec)
    if not valid(v) or type(rec) ~= "table" then return end
    local function call(label, fn)
        local ok, err = pcall(fn)
        if not ok then log("sujeira: " .. label .. " falhou: " .. tostring(err)) end
    end
    if type(rec.dirt) == "number" then call("dirt", function() v:SetVehicleDirt(rec.dirt, true) end) end
    if type(rec.mud) == "number" then call("mud", function() v:SetVehicleMud(rec.mud, true) end) end
    if type(rec.rust) == "number" then call("rust", function() v:SetVehicleRust(rec.rust) end) end
    if type(rec.burn) == "number" then call("burn", function() v:SetVehicleBurn(rec.burn) end) end
    if type(rec.wetness) == "number" then call("wetness", function() v:SetVehicleWetness(rec.wetness, true) end) end
end

local function recordMatchesModel(v, rec)
    local cls, key = classPathOf(v), modelKeyOf(v)
    if rec.modelClass ~= "" and cls and rec.modelClass == cls then return true end
    if key and rec.model and key:lower() == rec.model:lower() then return true end
    return false
end

-- Campos de 2026-11-28 (rim/tire/kit/hiddenParts/accessories/perf). Cada um só é aplicado se
-- estiver no registro: registro antigo não mexe nas peças do carro de destino. Atualiza o estado
-- pago da sessão (S.modsByCar) com o que o carro aceitou.
function PX.applyRecordParts(v, rec)
    local e = PX.modsEntry(v)
    if not e then log("registro: sem estado de peças para o carro"); return end
    local function step(label, ok, why)
        if not ok then log("registro: " .. label .. " falhou: " .. tostring(why)) end
        return ok
    end
    if rec.rim and step("aro", PX.applyWheelSet(v, e, CONFIG.RIM_COMPONENTS, CONFIG.RIMS, rec.rim)) then
        e.rim = rec.rim
    end
    if rec.tire and step("pneu", PX.applyWheelSet(v, e, CONFIG.TIRE_COMPONENTS, CONFIG.TIRES, rec.tire)) then
        e.tire = rec.tire
    end
    if rec.kit and PX.kitsFor(modelKeyOf(v)) and step("kit", PX.applyKit(v, e, rec.kit)) then
        e.kit = rec.kit
    end
    if rec.hiddenParts then
        local want = {}
        for _, n in ipairs(rec.hiddenParts) do if PX.partAllowed(n) then want[n] = true end end
        for n in pairs(e.hidden) do
            if not want[n] and step("peça " .. n, PX.setPartHidden(v, n, false)) then e.hidden[n] = nil end
        end
        for n in pairs(want) do
            if not e.hidden[n] and step("peça " .. n, PX.setPartHidden(v, n, true)) then e.hidden[n] = true end
        end
    end
    if rec.accessories then
        local want = {}
        for _, id in ipairs(rec.accessories) do want[id] = true end
        for _, acc in ipairs(PX.accessoriesFor(modelKeyOf(v))) do
            local on = want[acc.id] == true
            if step("acessório " .. acc.id, PX.setAccessory(v, e, acc.id, on)) then e.acc[acc.id] = on or nil end
        end
    end
    if rec.perf and step("desempenho", PX.applyPerf(v, rec.perf)) then
        e.perf = PX.copyTable(rec.perf)
    end
end

-- baseOverride: base de motor do carro atual (S.original.engineBase), para não empilhar estágio.
local function applyRecordToVehicle(v, rec, baseOverride, spawned)
    if not (valid(v) and type(rec) == "table") then return false, "carro/registro inválido" end
    if not recordMatchesModel(v, rec) then return false, "modelo diferente" end

    local okL = applyLivery(v, rec.livery or "Default")
    local okE = applyExterior(v, rec.exterior or "Default")
    local okI = applyInterior(v, rec.interior or "Default")
    if not (okL and okE and okI) then log("registro: uma cor/livery não foi aceita") end

    if rec.plate then
        local okP, whyP = applyPlate(v, rec.plate)
        if not okP then log("registro: placa falhou: " .. tostring(whyP)) end
    end

    applyDirt(v, rec)

    -- Aplica inclusive o estágio 0 (volta ao original), para que um registro "de fábrica"
    -- realmente desfaça um motor que estava tunado no carro de destino.
    local base = baseOverride or readEngine(v)
    if type(base) == "table" then
        local okM, whyM = applyEngine(v, base, rec.engineStage or 0)
        if not okM then log("registro: motor falhou: " .. tostring(whyM)) end
    end

    if rec.roof ~= nil and roofSupported(v) then
        local okR, whyR = applyRoof(v, rec.roof)
        if not okR then log("registro: capota falhou: " .. tostring(whyR)) end
    end

    PX.applyRecordParts(v, rec)

    if spawned then
        pcall(function() v:BlockAllPlayerInteractions(false) end)
        pcall(function() v.bStartEngineOnEntry = true end)
    end
    emitStateApplied(v, spawned and "bodyshop_spawn" or "bodyshop_apply")
    return true
end

local function buildRecord(v, name)
    local paint = readPaint(v)
    local plate = (S.original and S.original.plate) or readPlate(v)
        or { l1 = 1, l2 = 2, l3 = 3, l4 = 4, color = { R = 1, G = 1, B = 1, A = 1 } }
    local stage = (S.original and S.original.engineStage) or 0
    local dirt = readDirt(v)
    -- Peças: o estado pago (prévia não entra). Com o painel aberto é S.original.mods.
    local m = (S.open and S.car and S.car.obj == v and S.original and S.original.mods) or PX.modsEntry(v)
    return {
        rim = m and m.rim or nil, tire = m and m.tire or nil,
        kit = (m and PX.kitsFor(modelKeyOf(v))) and m.kit or nil,
        hiddenParts = m and PX.sortedKeys(m.hidden) or nil,
        accessories = m and PX.sortedKeys(m.acc) or nil,
        perf = m and PX.copyTable(m.perf) or nil,
        name = name, model = modelKeyOf(v) or "Carro",
        modelClass = classPathOf(v) or "",
        exterior = (S.original and S.original.exterior) or paint.exterior,
        interior = (S.original and S.original.interior) or paint.interior,
        livery = (S.original and S.original.livery) or paint.livery,
        plate = plate, engineStage = stage,
        roof = (S.original and S.original.roof) or readRoof(v),
        dirt = dirt.dirt, mud = dirt.mud, rust = dirt.rust, burn = dirt.burn, wetness = dirt.wetness,
        spawner = spawnerPathOf(v) or "",
        savedAt = os.date("%Y-%m-%d %H:%M:%S"),
    }
end

-- vehicle opcional: sem ele, aplica no carro aberto no bodyshop. Com ele, serve para teste ao
-- vivo em qualquer carro do mesmo modelo (não mexe no estado do painel se não for o carro atual).
local function applySavedToCurrent(idOrRec, vehicle)
    local rec = type(idOrRec) == "table" and idOrRec or recordById(idOrRec)
    local v = vehicle
    if not valid(v) then v = S.car and S.car.obj end
    if not (valid(v) and type(rec) == "table") then return false, "carro/registro inválido" end
    if not recordMatchesModel(v, rec) then return false, "modelo diferente" end
    local isCurrent = S.open == true and S.car and S.car.obj == v
    -- Prévia pendente sai antes: um registro sem algum aspecto não pode deixar prévia não paga.
    if isCurrent and revertAllPending then revertAllPending() end
    local base = isCurrent and S.original and S.original.engineBase or nil
    local ok, why = applyRecordToVehicle(v, rec, base, false)
    if not ok then return false, why end
    if isCurrent then
        local paint = readPaint(v)
        S.original.exterior, S.original.interior, S.original.livery =
            paint.exterior, paint.interior, paint.livery
        S.original.plate = readPlate(v) or rec.plate
        S.original.roof = readRoof(v)
        S.original.engineStage = rec.engineStage or 0
        local e = S.engineByCar[engineKey(v)]
        if e then e.stage = S.original.engineStage end
        -- Peças: PX.applyRecordParts já atualizou o estado da sessão; o painel passa a apontar para ele.
        S.original.mods = S.modsByCar[engineKey(v)] or S.original.mods
        S.pending = {}
        S.car.savedId, S.car.savedName = rec.id, rec.name
    end
    log("registro aplicado: " .. rec.name)
    return true
end

---------------------------------------------------------------------------
-- Visual completo do carro para a MafiaGarage (2026-11-28). A aba CARROS SALVOS virou a
-- garagem: os registros moram no arquivo da garagem (uma fonte só) e o bodyshop só fornece o
-- visual (PX.captureLook) e o aplica num carro do mesmo modelo (PX.applyLook). O
-- bodyshop_saved.json antigo fica como cópia de segurança: a garagem importa os registros dele
-- uma vez (PX.legacySaved) e o bodyshop não grava mais nele.
---------------------------------------------------------------------------

-- Onde "Retirar" (pela aba) coloca o carro: o spawn da vaga, ou 8 m à frente do jogador. Sem
-- os +60 cm de folga: a garagem soma a folga dela ao criar o carro.
local function spawnPoint()
    local shop = S.shop
    if type(shop) == "table" and type(shop.spawn) == "table" and shop.spawn.X then
        return { X = shop.spawn.X, Y = shop.spawn.Y, Z = shop.spawn.Z, Yaw = tonumber(shop.spawn.yaw) or 0 }
    end
    local p = getPlayer()
    if not p then return nil end
    local loc, fwd, yaw = nil, nil, 0
    pcall(function()
        loc = p:K2_GetActorLocation(); fwd = p:GetActorForwardVector()
        yaw = p:K2_GetActorRotation().Yaw
    end)
    if not loc then return nil end
    local d = (CONFIG.SPAWN_DISTANCE_M or 8) * 100
    local fx, fy = 1, 0
    if fwd then fx, fy = tonumber(fwd.X) or 1, tonumber(fwd.Y) or 0 end
    local len = math.sqrt(fx * fx + fy * fy)
    if len > 0.001 then fx, fy = fx / len, fy / len end
    return { X = loc.X + fx * d, Y = loc.Y + fy * d, Z = loc.Z, Yaw = (tonumber(yaw) or 0) + 90 }
end

--- Cópia profunda de dados puros (registros/visuais; nunca UObject).
function PX.deepCopy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, val in pairs(t) do out[k] = PX.deepCopy(val) end
    return out
end

--- Estágio de motor válido (0..último) a partir de qualquer valor.
function PX.clampStage(n)
    n = math.floor(tonumber(n) or 0)
    return math.max(0, math.min(#CONFIG.ENGINE_MULTS - 1, n))
end

--- Visual completo do carro: o mesmo conteúdo de um registro de CARROS SALVOS (pintura, cores,
--- livery, placa, capota, sujeira etc., estágio de motor, aro, pneu, kit, peças escondidas,
--- acessórios, desempenho) mais model/modelClass/spawner. Estado PAGO: prévia não entra.
---@param v userdata veículo vivo
---@return table|nil look, string|nil motivo
function PX.captureLook(v)
    if not valid(v) then return nil, "carro inválido" end
    local model = modelKeyOf(v)
    if not model then return nil, "modelo ilegível" end
    local look
    if S.open and S.car and S.car.obj == v and S.original then
        look = buildRecord(v, "")
    else
        -- Fora do painel S.original é de outro carro: lê o carro e o estado de sessão dele.
        local paint, dirt = readPaint(v), readDirt(v)
        local m = PX.modsEntry(v)
        local e = engineEntry(v)
        look = {
            exterior = paint.exterior, interior = paint.interior, livery = paint.livery,
            plate = readPlate(v), engineStage = (e and e.stage) or 0, roof = readRoof(v),
            dirt = dirt.dirt, mud = dirt.mud, rust = dirt.rust, burn = dirt.burn, wetness = dirt.wetness,
            rim = m and m.rim or nil, tire = m and m.tire or nil,
            kit = (m and PX.kitsFor(model)) and m.kit or nil,
            hiddenParts = m and PX.sortedKeys(m.hidden) or nil,
            accessories = m and PX.sortedKeys(m.acc) or nil,
            perf = m and PX.copyTable(m.perf) or nil,
        }
    end
    look.name, look.savedAt, look.id = nil, nil, nil
    look.model, look.modelClass, look.spawner = model, classPathOf(v) or "", spawnerPathOf(v) or ""
    look.engineStage = PX.clampStage(look.engineStage)
    return look
end

--- Aplica um visual (PX.captureLook ou registro da garagem) num carro do mesmo modelo.
--- spawned = carro recém-criado (destrava e liga o motor ao entrar). Atualiza o estado de
--- sessão do carro (motor/peças), para que um novo captureLook devolva o mesmo visual.
---@return boolean ok, string|nil motivo
function PX.applyLook(v, look, spawned)
    if not (valid(v) and type(look) == "table") then return false, "carro/visual inválido" end
    local rec = PX.deepCopy(look)
    rec.name = type(rec.name) == "string" and rec.name or (modelKeyOf(v) or "carro")
    rec.modelClass = type(rec.modelClass) == "string" and rec.modelClass or ""
    rec.engineStage = PX.clampStage(rec.engineStage)
    if not recordMatchesModel(v, rec) then return false, "modelo diferente" end
    if S.open == true and S.car and S.car.obj == v and not spawned then
        return applySavedToCurrent(rec, v)
    end
    local e = engineEntry(v)
    local ok, why = applyRecordToVehicle(v, rec, e and e.base or nil, spawned == true)
    if ok and e then e.stage = rec.engineStage end
    return ok, why
end

--- Registros antigos do bodyshop_saved.json (só leitura), para a importação da garagem.
function PX.legacySaved()
    local out = {}
    for i, r in ipairs(S.saved) do out[i] = PX.deepCopy(r) end
    return out
end

--- A garagem, se carregada e ligada (API pública _G.MafiaGarage).
function PX.garage()
    local g = rawget(_G, "MafiaGarage")
    if type(g) ~= "table" or type(g.IsEnabled) ~= "function" then return nil end
    local ok, on = pcall(g.IsEnabled)
    if ok and on == true then return g end
    return nil
end

-- Guardar o carro na garagem: delega para a MafiaGarage (perto de uma garagem do mapa).
local function StoreInNativeGarage(v)
    if not valid(v) then return false, "carro inválido" end
    local g = PX.garage()
    if not g then return false, "garagem desligada" end
    local ok, id, why = pcall(g.Store, v)
    if not ok then
        log("ERRO em MafiaGarage.Store: " .. tostring(id))
        return false, "falha no módulo de garagem"
    end
    return id ~= nil, why
end

---------------------------------------------------------------------------
-- Cores para as amostras visuais. Nomes vêm das DataTables do jogo; o mapa abaixo cobre os
-- nomes vistos nos modelos e o resto cai num tom determinístico pela hash do nome.
---------------------------------------------------------------------------
local NAMED_COLORS = {
    Default = { 0.22, 0.22, 0.24 }, Black = { 0.03, 0.03, 0.035 }, White = { 0.92, 0.92, 0.88 },
    Ivory = { 0.86, 0.82, 0.70 }, Yellow = { 0.85, 0.69, 0.12 }, Orange = { 0.82, 0.36, 0.09 },
    DarkRed = { 0.36, 0.05, 0.05 }, Red = { 0.72, 0.09, 0.09 }, DarkGreen = { 0.07, 0.20, 0.09 },
    Green = { 0.12, 0.38, 0.16 }, LightGreen = { 0.46, 0.66, 0.35 }, KhakiGreen = { 0.42, 0.45, 0.26 },
    DarkBlue = { 0.05, 0.09, 0.26 }, Blue = { 0.10, 0.24, 0.55 }, LightBlue = { 0.44, 0.62, 0.78 },
    NavyBlue = { 0.05, 0.10, 0.22 }, Brown = { 0.34, 0.22, 0.12 }, DarkBrown = { 0.20, 0.12, 0.07 },
    LightBrown = { 0.58, 0.42, 0.27 }, ReddishBrown = { 0.45, 0.20, 0.13 }, Beige = { 0.76, 0.68, 0.55 },
    LightBeige = { 0.85, 0.79, 0.66 }, Grey = { 0.45, 0.45, 0.45 }, Gray = { 0.45, 0.45, 0.45 },
    Silver = { 0.72, 0.73, 0.74 },
}

local function hsvToRgb(h, s, v)
    local c = v * s
    local x = c * (1 - math.abs((h / 60) % 2 - 1))
    local m = v - c
    local r, g, b
    if h < 60 then r, g, b = c, x, 0
    elseif h < 120 then r, g, b = x, c, 0
    elseif h < 180 then r, g, b = 0, c, x
    elseif h < 240 then r, g, b = 0, x, c
    elseif h < 300 then r, g, b = x, 0, c
    else r, g, b = c, 0, x end
    return { r + m, g + m, b + m }
end

local function colorOf(name)
    local c = NAMED_COLORS[name]
    if c then return { R = c[1], G = c[2], B = c[3], A = 1 } end
    local h = 0
    for i = 1, #name do h = (h * 31 + name:byte(i)) % 360 end
    local rgb = hsvToRgb(h, 0.45, 0.72)
    return { R = rgb[1], G = rgb[2], B = rgb[3], A = 1 }
end

---------------------------------------------------------------------------
-- Modelo de abas/linhas
---------------------------------------------------------------------------
local function paintRows(v)
    local rows = {}
    for _, n in ipairs(rowNames(v, "VehicleExteriorColorsTable")) do
        rows[#rows + 1] = {
            kind = "exterior", value = n, label = (n == "Default" and T("Original de fábrica", "Factory original") or n),
            price = CONFIG.PRICES.exterior, swatch = colorOf(n),
        }
    end
    for _, n in ipairs(rowNames(v, "VehicleLiveryTable")) do
        rows[#rows + 1] = {
            kind = "livery", value = n,
            label = (n == "Default" and T("Pintura especial: nenhuma", "Livery: none")
                or string.format(T("Pintura especial · %s", "Livery · %s"), n)),
            price = CONFIG.PRICES.livery, swatch = { R = 0.32, G = 0.28, B = 0.20, A = 1 },
        }
    end
    if #rows == 0 then rows[1] = { kind = "none", value = "", label = T("Este modelo não tem pintura.", "This model has no paint options."), price = 0 } end
    return rows
end

local function interiorRows(v)
    local rows = {}
    for _, n in ipairs(rowNames(v, "VehicleInteriorColorsTable")) do
        rows[#rows + 1] = {
            kind = "interior", value = n, label = (n == "Default" and T("Original de fábrica", "Factory original") or n),
            price = CONFIG.PRICES.interior, swatch = colorOf(n),
        }
    end
    if #rows == 0 then rows[1] = { kind = "none", value = "", label = T("Este modelo não tem interior.", "This model has no interior options."), price = 0 } end
    return rows
end

local function engineRows(v)
    local d = driveOf(v)
    if not valid(d) then
        return { { kind = "none", value = "", label = T("Este carro não tem motor ICE.", "This car has no combustion engine."), price = 0 } }
    end
    local rows = {}
    for stage = 0, #CONFIG.ENGINE_MULTS - 1 do
        rows[#rows + 1] = {
            kind = "engine", value = stage, stage = stage,
            label = CONFIG.ENGINE_NAMES[stage + 1] or string.format(T("Estágio %d", "Stage %d"), stage),
            price = engineStagePrice(stage),
            swatch = { R = 0.28, G = 0.26, B = 0.24, A = 1 },
        }
    end
    return rows
end

local function currentPlate(v)
    return (S.original and S.original.plate) or readPlate(v)
end

local function plateRows(v)
    local rows = {}
    local cur = currentPlate(v)
    local curColor = (cur and cur.color) or { R = 1, G = 1, B = 1, A = 1 }
    for _, p in ipairs(CONFIG.PLATE_PRESETS) do
        rows[#rows + 1] = {
            kind = "plate", value = p.name, letters = p.letters, label = p.label or p.name,
            price = CONFIG.PRICES.plate, swatch = curColor,
        }
    end
    for _, c in ipairs(CONFIG.PLATE_COLORS) do
        rows[#rows + 1] = {
            kind = "plate_color", value = c.name, color = c.color,
            label = c.label or c.name, price = CONFIG.PRICES.plate, swatch = c.color,
        }
    end
    return rows
end

local function roofRows(v)
    return {
        { kind = "roof", value = false, collapsed = false, label = T("Capota levantada", "Roof up"),
          price = CONFIG.PRICES.roof },
        { kind = "roof", value = true, collapsed = true, label = T("Capota recolhida", "Roof down"),
          price = CONFIG.PRICES.roof },
    }
end

-- Aba CARROS SALVOS = a garagem (MafiaGarage). Linhas: registrar/atualizar o carro aberto,
-- aplicar o visual de um carro guardado do mesmo modelo, retirar um carro guardado (nasce no
-- ponto de saída da vaga ou à frente do jogador) e apagar. Sem a garagem: aviso, sem ações.
local function savedRows(v)
    local g = PX.garage()
    if not g then
        return { { kind = "none", value = "", price = 0, previewable = false,
                   label = T("A garagem está desligada (F12: Garagem).", "The garage is off (F12: Garage).") } }
    end
    local okL, list = pcall(g.List)
    if not okL or type(list) ~= "table" then list = {} end
    local mine = nil
    if valid(v) and type(g.RecordIdOf) == "function" then
        local okM, id = pcall(g.RecordIdOf, v)
        if okM then mine = id end
    end
    local function name(r) return PX.garageName(g, r) end
    local rows = {}
    local mineRec = nil
    for _, r in ipairs(list) do if r.id == mine then mineRec = r end end
    rows[#rows + 1] = { kind = "saved_save", value = "save", price = 0, previewable = false,
        label = mineRec and string.format(T("Atualizar na garagem: %s", "Update in the garage: %s"), name(mineRec))
            or T("Registrar este carro na garagem", "Register this car in the garage") }
    for _, r in ipairs(list) do
        if valid(v) and recordMatchesModel(v, { model = r.model, modelClass = r.modelClass or "" }) then
            rows[#rows + 1] = { kind = "saved_apply", value = r.id, rec = r, price = 0, previewable = false,
                label = string.format(T("Aplicar visual: %s", "Apply look: %s"), name(r)) }
        end
    end
    for _, r in ipairs(list) do
        if r.status == "stored" then
            rows[#rows + 1] = { kind = "saved_spawn", value = r.id, rec = r, price = 0, previewable = false,
                label = string.format(T("Retirar: %s", "Retrieve: %s"), name(r)) }
        end
    end
    for _, r in ipairs(list) do
        rows[#rows + 1] = { kind = "saved_delete", value = r.id, rec = r, price = 0, previewable = false,
            label = string.format(T("Apagar: %s", "Delete: %s"), name(r)) }
    end
    if #list == 0 then
        rows[#rows + 1] = { kind = "none", value = "", price = 0, previewable = false,
            label = T("A garagem está vazia.", "The garage is empty.") }
    end
    return rows
end

PX.PART_SWATCH = { R = 0.30, G = 0.30, B = 0.32, A = 1 }

function PX.paidMods() return S.original and S.original.mods or nil end

-- ARO / PNEU: "De série" (meshes capturados na primeira abertura do carro na sessão) + catálogo.
-- Entradas verify=true só entram se o asset carregar (validação pontual ao montar a aba).
function PX.wheelCatalogRows(v, kind, compNames, catalog, price)
    if not PX.paidMods() or #PX.namedMeshComps(v, compNames) == 0 then return nil end
    local rows = { { kind = kind, value = "stock", label = T("De série", "Stock"), price = 0, swatch = PX.PART_SWATCH } }
    for _, c in ipairs(catalog) do
        if not c.verify or loadStaticMesh(c.mesh) then
            rows[#rows + 1] = { kind = kind, value = c.id, label = c.label, price = price, swatch = PX.PART_SWATCH }
        end
    end
    return rows
end

function PX.partRows(v)
    local m = PX.paidMods()
    if not m then return nil end
    local rows, used = {}, {}
    for _, p in ipairs(PX.externalParts(v)) do
        if PX.partAllowed(p.name) then
            local hidden = m.hidden[p.name] == true
            -- Peça já escondida pelo jogo (e não por nós) fica de fora: "recolocar" não é nosso.
            if hidden or PX.partVisible(p.comp) == true then
                local base = PX.partLabel(p.name)
                used[base] = (used[base] or 0) + 1
                local nice = used[base] > 1 and (base .. " " .. used[base]) or base
                rows[#rows + 1] = {
                    kind = "part", value = p.name, part = p.name, hide = not hidden,
                    label = string.format(hidden and T("Recolocar: %s", "Refit: %s") or T("Remover: %s", "Remove: %s"), nice),
                    price = CONFIG.PRICES.part, swatch = PX.PART_SWATCH,
                }
            end
        end
    end
    if #rows == 0 then return nil end
    return rows
end

function PX.kitRows(v)
    local kits = PX.kitsFor(modelKeyOf(v))
    if not (kits and PX.paidMods()) then return nil end
    local rows = { { kind = "kit", value = "stock", label = T("De série", "Stock"), price = 0, swatch = PX.PART_SWATCH } }
    for _, k in ipairs(kits) do
        rows[#rows + 1] = { kind = "kit", value = k.id, label = k.label or k.id, price = CONFIG.PRICES.kit, swatch = PX.PART_SWATCH }
    end
    return rows
end

function PX.accessoryRows(v)
    local m = PX.paidMods()
    local list = PX.accessoriesFor(modelKeyOf(v))
    if not m or #list == 0 then return nil end
    local rows = {}
    for _, a in ipairs(list) do
        local on = m.acc[a.id] ~= true
        rows[#rows + 1] = {
            kind = "acc", value = a.id, acc = a.id, on = on,
            label = string.format(on and T("Instalar: %s", "Install: %s") or T("Remover: %s", "Remove: %s"), a.label or a.id),
            price = on and CONFIG.PRICES.accessory or 0, swatch = PX.PART_SWATCH,
        }
    end
    return rows
end

function PX.perfRows(v)
    if not (valid(v) and PX.paidMods()) then return nil end
    local rows = {}
    for _, cat in ipairs(CONFIG.PERF_CATEGORIES) do
        for lvl = 0, PX.perfMaxLevel() do
            rows[#rows + 1] = {
                kind = "perf", value = cat.id .. ":" .. lvl, cat = cat.id, level = lvl,
                label = string.format("%s — %s", cat.label or cat.id, CONFIG.PERF_LEVEL_NAMES[lvl + 1] or tostring(lvl)),
                price = PX.perfLevelPrice(lvl), swatch = { R = 0.28, G = 0.26, B = 0.24, A = 1 },
            }
        end
    end
    return rows
end

local function buildTabs(v)
    local tabs = {}
    local function add(id, name, rows)
        if rows then tabs[#tabs + 1] = { id = id, name = name, rows = rows } end
    end
    add("paint", T("PINTURA", "PAINT"), paintRows(v))
    add("interior", T("INTERIOR", "INTERIOR"), interiorRows(v))
    add("rim", T("ARO", "RIMS"), PX.wheelCatalogRows(v, "rim", CONFIG.RIM_COMPONENTS, CONFIG.RIMS, CONFIG.PRICES.rim))
    add("tire", T("PNEU", "TIRES"), PX.wheelCatalogRows(v, "tire", CONFIG.TIRE_COMPONENTS, CONFIG.TIRES, CONFIG.PRICES.tire))
    add("parts", T("PEÇAS", "PARTS"), PX.partRows(v))
    add("kit", T("KIT", "KIT"), PX.kitRows(v))
    add("acc", T("ACESSÓRIOS", "ACCESSORIES"), PX.accessoryRows(v))
    add("engine", T("MOTOR", "ENGINE"), engineRows(v))
    add("perf", T("DESEMPENHO", "PERFORMANCE"), PX.perfRows(v))
    add("plate", T("PLACA", "PLATE"), plateRows(v))
    if roofSupported(v) then add("roof", T("CAPOTA", "ROOF"), roofRows(v)) end
    add("saved", T("GARAGEM", "GARAGE"), savedRows(v))
    return tabs
end

local function currentRows()
    local t = S.tabs and S.tabs[S.tab]
    return t and t.rows or {}
end

local function clampWindow(n, sel, top, visible)
    if n == 0 then return 1, 1 end
    if sel < 1 then sel = 1 elseif sel > n then sel = n end
    if top > sel then top = sel end
    if sel > top + visible - 1 then top = sel - visible + 1 end
    if top > n - visible + 1 then top = n - visible + 1 end
    if top < 1 then top = 1 end
    return sel, top
end

---------------------------------------------------------------------------
-- Estado efetivo (prévia ou o estado pago)
---------------------------------------------------------------------------
local function effectiveExterior() return S.pending.exterior or (S.original and S.original.exterior) or "Default" end
local function effectiveLivery() return S.pending.livery or (S.original and S.original.livery) or "Default" end
local function effectiveInterior() return S.pending.interior or (S.original and S.original.interior) or "Default" end
local function effectiveEngineStage()
    if S.pending.engine ~= nil then return S.pending.engine end
    return (S.original and S.original.engineStage) or 0
end
local function effectivePlate()
    return S.pending.plate or (S.original and S.original.plate) or nil
end
local function effectiveRoof()
    if S.pending.roof ~= nil then return S.pending.roof end
    return S.original and S.original.roof or nil
end
function PX.effectiveRim() return S.pending.rim or (PX.paidMods() and PX.paidMods().rim) or "stock" end
function PX.effectiveTire() return S.pending.tire or (PX.paidMods() and PX.paidMods().tire) or "stock" end
function PX.effectiveKit() return S.pending.kit or (PX.paidMods() and PX.paidMods().kit) or "stock" end
function PX.effectivePartHidden(name)
    local p = S.pending.part
    if p and p.part == name then return p.hide == true end
    local m = PX.paidMods()
    return m ~= nil and m.hidden[name] == true
end
function PX.effectiveAcc(id)
    local p = S.pending.acc
    if p and p.acc == id then return p.on == true end
    local m = PX.paidMods()
    return m ~= nil and m.acc[id] == true
end
function PX.paidPerf(cat)
    local m = PX.paidMods()
    return (m and tonumber(m.perf[cat])) or 0
end
function PX.effectivePerf(cat)
    local p = S.pending.perf
    if p and p.cat == cat then return p.level end
    return PX.paidPerf(cat)
end
-- Níveis efetivos de todas as categorias (estado pago + a prévia de uma categoria).
function PX.effectivePerfLevels()
    local m = PX.paidMods()
    local levels = PX.copyTable(m and m.perf or {})
    local p = S.pending.perf
    if p then levels[p.cat] = p.level end
    return levels
end

-- Chave comparável do aro/pneu (caminho do mesh, minúsculas): "De série" e um item do catálogo
-- com o mesmo mesh contam como a mesma opção (não cobra troca que não muda nada).
function PX.wheelKey(compNames, catalog, id)
    local m = PX.paidMods()
    if not m then return PX.lower(id) end
    for _, n in ipairs(compNames) do
        if m.stock.wheels[n] then return PX.lower(PX.wheelTargetPath(m, catalog, n, id)) end
    end
    return PX.lower(id)
end
function PX.rimKey(id) return PX.wheelKey(CONFIG.RIM_COMPONENTS, CONFIG.RIMS, id) end
function PX.tireKey(id) return PX.wheelKey(CONFIG.TIRE_COMPONENTS, CONFIG.TIRES, id) end

local function rowIsCurrent(row)
    if row.kind == "exterior" then return pairName(row.value, effectiveExterior()) end
    if row.kind == "livery" then return pairName(row.value, effectiveLivery()) end
    if row.kind == "interior" then return pairName(row.value, effectiveInterior()) end
    if row.kind == "engine" then return row.stage == effectiveEngineStage() end
    if row.kind == "plate" then
        local p = effectivePlate()
        if not p or type(row.letters) ~= "table" then return false end
        return p.l1 == row.letters[1] and p.l2 == row.letters[2]
            and p.l3 == row.letters[3] and p.l4 == row.letters[4]
    end
    if row.kind == "plate_color" then
        local p = effectivePlate()
        if not p or type(row.color) ~= "table" then return false end
        local c = p.color or {}
        return math.abs((c.R or 1) - row.color.R) < 0.02 and math.abs((c.G or 1) - row.color.G) < 0.02
            and math.abs((c.B or 1) - row.color.B) < 0.02
    end
    if row.kind == "roof" then return effectiveRoof() == row.collapsed end
    if row.kind == "rim" then return PX.rimKey(row.value) == PX.rimKey(PX.effectiveRim()) end
    if row.kind == "tire" then return PX.tireKey(row.value) == PX.tireKey(PX.effectiveTire()) end
    if row.kind == "kit" then return row.value == PX.effectiveKit() end
    if row.kind == "part" then return PX.effectivePartHidden(row.part) == row.hide end
    if row.kind == "acc" then return PX.effectiveAcc(row.acc) == row.on end
    if row.kind == "perf" then return PX.effectivePerf(row.cat) == row.level end
    if row.kind == "none" then return true end
    return false
end

local function rowPendingDiffers(row)
    if not S.original then return false end
    if row.kind == "exterior" then
        return S.pending.exterior ~= nil and not pairName(S.pending.exterior, S.original.exterior)
    elseif row.kind == "livery" then
        return S.pending.livery ~= nil and not pairName(S.pending.livery, S.original.livery)
    elseif row.kind == "interior" then
        return S.pending.interior ~= nil and not pairName(S.pending.interior, S.original.interior)
    elseif row.kind == "engine" then
        return S.pending.engine ~= nil and S.pending.engine ~= S.original.engineStage
    elseif row.kind == "plate" or row.kind == "plate_color" then
        return S.pending.plate ~= nil and not samePlate(S.pending.plate, S.original.plate)
    elseif row.kind == "roof" then
        return S.pending.roof ~= nil and S.pending.roof ~= S.original.roof
    -- Aspectos de 2026-11-28: "prévia" só na linha que está em prévia (não na aba inteira).
    elseif row.kind == "rim" then
        return S.pending.rim ~= nil and rowIsCurrent(row) and PX.rimKey(S.pending.rim) ~= PX.rimKey(PX.paidMods().rim)
    elseif row.kind == "tire" then
        return S.pending.tire ~= nil and rowIsCurrent(row) and PX.tireKey(S.pending.tire) ~= PX.tireKey(PX.paidMods().tire)
    elseif row.kind == "kit" then
        return S.pending.kit ~= nil and S.pending.kit == row.value and S.pending.kit ~= PX.paidMods().kit
    elseif row.kind == "part" then
        local p = S.pending.part
        return p ~= nil and p.part == row.part and p.hide == row.hide
            and p.hide ~= (PX.paidMods().hidden[row.part] == true)
    elseif row.kind == "acc" then
        local p = S.pending.acc
        return p ~= nil and p.acc == row.acc and p.on == row.on and p.on ~= (PX.paidMods().acc[row.acc] == true)
    elseif row.kind == "perf" then
        local p = S.pending.perf
        return p ~= nil and p.cat == row.cat and p.level == row.level and p.level ~= PX.paidPerf(row.cat)
    end
    return false
end

---------------------------------------------------------------------------
-- Prévia ao vivo (sem cobrar) e reversão
---------------------------------------------------------------------------
local function applyPaintPreview(v)
    local okL = applyLivery(v, effectiveLivery())
    local okE = applyExterior(v, effectiveExterior())
    if not okL or not okE then return false, "o carro recusou a pintura" end
    return true
end

-- Peça/acessório: uma prévia por vez. Antes de prever outra linha do mesmo aspecto, a prévia
-- anterior volta ao estado pago.
function PX.dropPendingPart(v)
    local p = S.pending.part
    if not p then return end
    S.pending.part = nil
    local m = PX.paidMods()
    if m then PX.setPartHidden(v, p.part, m.hidden[p.part] == true) end
end

function PX.dropPendingAcc(v)
    local p = S.pending.acc
    if not p then return end
    S.pending.acc = nil
    local m = PX.paidMods()
    if m then PX.setAccessory(v, m, p.acc, m.acc[p.acc] == true) end
end

local function previewRow(v, row)
    if row.kind == "none" then return true end
    if row.kind == "exterior" then
        S.pending.exterior = row.value
        return applyPaintPreview(v)
    elseif row.kind == "livery" then
        S.pending.livery = row.value
        return applyPaintPreview(v)
    elseif row.kind == "interior" then
        S.pending.interior = row.value
        local ok = applyInterior(v, row.value)
        return ok, ok and nil or "o carro recusou a cor interna"
    elseif row.kind == "engine" then
        S.pending.engine = row.stage
        return applyEngine(v, S.original.engineBase, row.stage)
    elseif row.kind == "plate" then
        -- Mantém a cor efetiva (inclusive uma cor em prévia) ao trocar as letras.
        local cur = effectivePlate() or readPlate(v)
        local color = (cur and cur.color) or { R = 1, G = 1, B = 1, A = 1 }
        local plate = { l1 = row.letters[1], l2 = row.letters[2], l3 = row.letters[3],
                        l4 = row.letters[4], color = color }
        S.pending.plate = plate
        return applyPlate(v, plate)
    elseif row.kind == "plate_color" then
        -- Mantém as letras efetivas (inclusive um preset em prévia) ao trocar a cor.
        local cur = effectivePlate() or readPlate(v)
        if not cur then return false, "placa ilegível" end
        local plate = { l1 = cur.l1, l2 = cur.l2, l3 = cur.l3, l4 = cur.l4, color = row.color }
        S.pending.plate = plate
        return applyPlate(v, plate)
    elseif row.kind == "roof" then
        S.pending.roof = row.collapsed
        return applyRoof(v, row.collapsed)
    elseif row.kind == "rim" then
        S.pending.rim = row.value
        return PX.applyWheelSet(v, PX.paidMods(), CONFIG.RIM_COMPONENTS, CONFIG.RIMS, row.value)
    elseif row.kind == "tire" then
        S.pending.tire = row.value
        return PX.applyWheelSet(v, PX.paidMods(), CONFIG.TIRE_COMPONENTS, CONFIG.TIRES, row.value)
    elseif row.kind == "kit" then
        S.pending.kit = row.value
        return PX.applyKit(v, PX.paidMods(), row.value)
    elseif row.kind == "part" then
        local p = S.pending.part
        if p and p.part ~= row.part then PX.dropPendingPart(v) end
        S.pending.part = { part = row.part, hide = row.hide }
        return PX.setPartHidden(v, row.part, row.hide)
    elseif row.kind == "acc" then
        local p = S.pending.acc
        if p and p.acc ~= row.acc then PX.dropPendingAcc(v) end
        S.pending.acc = { acc = row.acc, on = row.on }
        return PX.setAccessory(v, PX.paidMods(), row.acc, row.on)
    elseif row.kind == "perf" then
        S.pending.perf = { cat = row.cat, level = row.level }
        return PX.applyPerf(v, PX.effectivePerfLevels())
    end
    return true
end

local function revertAspect(kind)
    local v = S.car and S.car.obj
    if not valid(v) or not S.original then return end
    pcall(function()
        if kind == "paint" then
            applyLivery(v, S.original.livery or "Default")
            applyExterior(v, S.original.exterior or "Default")
        elseif kind == "interior" then
            applyInterior(v, S.original.interior or "Default")
        elseif kind == "plate" then
            if S.original.plate then applyPlate(v, S.original.plate) end
        elseif kind == "roof" then
            if S.original.roof ~= nil and roofSupported(v) then applyRoof(v, S.original.roof) end
        elseif kind == "engine" then
            applyEngine(v, S.original.engineBase, S.original.engineStage or 0)
        end
    end)
    -- Peças: cada aspecto volta ao estado pago da sessão (S.original.mods). Fora do pcall de
    -- cima para um aspecto não impedir o outro; cada aplicador já protege as chamadas.
    local m = PX.paidMods()
    if not m then return end
    if kind == "rim" then
        PX.applyWheelSet(v, m, CONFIG.RIM_COMPONENTS, CONFIG.RIMS, m.rim)
    elseif kind == "tire" then
        PX.applyWheelSet(v, m, CONFIG.TIRE_COMPONENTS, CONFIG.TIRES, m.tire)
    elseif kind == "kit" then
        if PX.kitsFor(modelKeyOf(v)) then PX.applyKit(v, m, m.kit) end
    elseif kind == "part" then
        PX.dropPendingPart(v)
    elseif kind == "acc" then
        PX.dropPendingAcc(v)
    elseif kind == "perf" then
        PX.applyPerf(v, m.perf)
    end
end

-- Desfaz toda prévia não paga (fechar, aplicar registro). Lê S.pending antes de limpar.
revertAllPending = function()
    local v = S.car and S.car.obj
    local p = S.pending or {}
    if valid(v) then
        if p.exterior or p.livery then revertAspect("paint") end
        if p.interior then revertAspect("interior") end
        if p.plate then revertAspect("plate") end
        if p.roof ~= nil then revertAspect("roof") end
        if p.engine ~= nil then revertAspect("engine") end
        if p.rim ~= nil then revertAspect("rim") end
        if p.tire ~= nil then revertAspect("tire") end
        if p.kit ~= nil then revertAspect("kit") end
        if p.part ~= nil then revertAspect("part") end
        if p.acc ~= nil then revertAspect("acc") end
        if p.perf ~= nil then revertAspect("perf") end
    end
    S.pending = {}
end

---------------------------------------------------------------------------
-- Cobrar / confirmar
---------------------------------------------------------------------------
local function finishCommit(row, price, moneyBefore)
    local v = S.car and S.car.obj
    if row.kind == "exterior" then
        S.original.exterior = row.value; S.pending.exterior = nil
    elseif row.kind == "livery" then
        S.original.livery = row.value; S.pending.livery = nil
    elseif row.kind == "interior" then
        S.original.interior = row.value; S.pending.interior = nil
    elseif row.kind == "engine" then
        local e = S.engineByCar[engineKey(v)]
        if e then e.stage = row.stage end
        S.original.engineStage = row.stage; S.pending.engine = nil
    elseif row.kind == "plate" or row.kind == "plate_color" then
        S.original.plate = readPlate(v) or S.pending.plate; S.pending.plate = nil
    elseif row.kind == "roof" then
        S.original.roof = readRoof(v); if S.original.roof == nil then S.original.roof = row.collapsed end
        S.pending.roof = nil
    elseif row.kind == "rim" then
        PX.paidMods().rim = row.value; S.pending.rim = nil
    elseif row.kind == "tire" then
        PX.paidMods().tire = row.value; S.pending.tire = nil
    elseif row.kind == "kit" then
        PX.paidMods().kit = row.value; S.pending.kit = nil
    elseif row.kind == "part" then
        PX.paidMods().hidden[row.part] = row.hide and true or nil; S.pending.part = nil
    elseif row.kind == "acc" then
        PX.paidMods().acc[row.acc] = row.on and true or nil; S.pending.acc = nil
    elseif row.kind == "perf" then
        PX.paidMods().perf[row.cat] = (row.level > 0) and row.level or nil; S.pending.perf = nil
    end
    -- Toggles (PEÇAS/ACESSÓRIOS) trocam de rótulo e preço com o estado pago: remonta as linhas.
    if (row.kind == "part" or row.kind == "acc") and refreshTabs then refreshTabs() end
    notifyChanged(v, row.kind, row.value, price)
    local balAfter = money()
    local status = string.format(T("Aplicado: %s.", "Applied: %s."), tostring(row.label))
    if price > 0 and moneyBefore ~= nil then
        status = status .. "  −" .. fmtMoney(price) .. " D"
        if balAfter ~= nil then
            status = status .. string.format(T(" · Saldo %s D", " · Balance %s D"), fmtMoney(balAfter))
        end
    end
    S.status, S.statusErr = status, false
    log(string.format("aplicado: %s = %s (%d D)", row.kind, tostring(row.value), price))
    return true
end

local function commitNow(row)
    local v = S.car and S.car.obj
    if not S.open then return false end
    if not valid(v) then S.status, S.statusErr = T("O carro sumiu.", "The car is gone."), true; return false end
    if not row or row.kind == "none" then return false end
    if rowIsCurrent(row) and not rowPendingDiffers(row) then
        S.status, S.statusErr = T("Já está assim.", "Already like this."), false
        return false
    end
    local price = row.price or 0
    local moneyBefore = money()
    local okPrev, whyPrev = previewRow(v, row)
    if not okPrev then
        S.status, S.statusErr = T("O carro recusou esta opção.", "The car rejected this option."), true
        log("prévia falhou: " .. tostring(whyPrev))
        return false
    end
    if moneyBefore ~= nil and moneyBefore < price then
        S.status, S.statusErr = T("Dinheiro insuficiente.", "Not enough money."), true
        return false
    end
    local okPay, whyPay = spend(price)
    if not okPay then
        local gameMsg = (whyPay == "saldo insuficiente") and T("Dinheiro insuficiente.", "Not enough money.")
            or T("Não foi possível concluir a compra.", "Could not complete the purchase.")
        S.status, S.statusErr = gameMsg, true
        log("economia recusou: " .. tostring(whyPay))
        return false
    end
    return finishCommit(row, price, moneyBefore)
end

-- title/plain: título e texto sem as dicas de tecla, para o diálogo da tela nativa.
local function askInline(text, onYes, title, plain)
    if S.native then
        -- Na tela nativa Enter/Esc são do CarSelector: a confirmação é o diálogo do MafiaUI
        -- (NÃO em foco). Sem ele, não faz nada (nunca confirma sozinho).
        local ui = mafiaUI()
        if ui and type(ui.Confirm) == "function" then
            S.confirming = true
            local ok, opened = pcall(ui.Confirm, title or T("Confirmar", "Confirm"), plain or text,
                function()
                    S.confirming = false
                    if type(onYes) == "function" then pcall(onYes) end
                    if render then render() end
                end,
                function()
                    S.confirming = false
                    S.status, S.statusErr = T("Cancelado.", "Cancelled."), false
                    if render then render() end
                end, { defaultNo = true })
            if ok and opened then return end
            S.confirming = false
        end
        S.status, S.statusErr = T("Não foi possível pedir confirmação.", "Could not ask for confirmation."), true
        if render then render() end
        return
    end
    S.inlineConfirm = { onYes = onYes }
    S.status, S.statusErr = text, false
    if render then render() end
end

local function requestCommit(row)
    local price = row.price or 0
    if price <= CONFIG.CONFIRM_ABOVE then return commitNow(row) end
    local bal = money()
    if bal ~= nil and bal < price then
        S.status, S.statusErr = T("Dinheiro insuficiente.", "Not enough money."), true
        return false
    end
    local body = string.format("%s — %s D.%s", tostring(row.label), fmtMoney(price),
        bal ~= nil and string.format(T("  Saldo: %s D.", "  Balance: %s D."), fmtMoney(bal)) or "")
    local ui = mafiaUI()
    if ui and type(ui.Confirm) == "function" then
        S.confirming = true
        local ok, opened = pcall(ui.Confirm, T("Confirmar compra", "Confirm purchase"), body,
            function()
                S.confirming = false
                commitNow(row)
                if render then render() end
            end,
            function()
                S.confirming = false
                S.status, S.statusErr = T("Compra cancelada.", "Purchase cancelled."), false
                if render then render() end
            end, { defaultNo = true })
        if ok and opened then
            if render then render() end
            return true
        end
        S.confirming = false
        log("MafiaUI.Confirm indisponível: " .. tostring(opened))
    end
    askInline(T("Confirmar compra? Enter: sim · Esc: não", "Confirm purchase? Enter: yes · Esc: no"),
        function() commitNow(row) end, T("Confirmar compra", "Confirm purchase"), body)
    return true
end

---------------------------------------------------------------------------
-- UI UMG (montada em código, no estilo do menu do jogo)
---------------------------------------------------------------------------
local function construct(cls, outer, what)
    local o = StaticConstructObject(cls, outer, 0)
    if not valid(o) then error(what .. " não construído") end
    return o
end

local function styleText(tb, kind)
    local m = mafiaUI()
    if m then
        local ok, applied = pcall(m.StyleText, tb, kind, true)
        if ok and applied then return end
    end
    pcall(function()
        tb:SetShadowOffset({ X = 1, Y = 1 })
        tb:SetShadowColorAndOpacity(CONFIG.SHADOW_COLOR)
    end)
end

local function destroyUi()
    local ui = S.ui
    if ui and valid(ui.widget) then pcall(function() ui.widget:RemoveFromParent() end) end
    S.ui = {}
end

local function buildUi()
    local world = getWorld()
    if not world then error("sem mundo") end
    local gi = UEHelpers.GetGameplayStatics():GetGameInstance(world)
    if not valid(gi) then error("sem GameInstance") end

    local C = {
        uw = class("/Script/UMG.UserWidget"), wt = class("/Script/UMG.WidgetTree"),
        canvas = class("/Script/UMG.CanvasPanel"), border = class("/Script/UMG.Border"),
        vbox = class("/Script/UMG.VerticalBox"), hbox = class("/Script/UMG.HorizontalBox"),
        text = class("/Script/UMG.TextBlock"), size = class("/Script/UMG.SizeBox"),
    }
    for k, v in pairs(C) do if not valid(v) then error("classe UMG ausente: " .. k) end end

    local w = construct(C.uw, gi, "UserWidget")
    local tree = construct(C.wt, w, "WidgetTree")
    w.WidgetTree = tree
    local canvas = construct(C.canvas, tree, "CanvasPanel")
    tree.RootWidget = canvas

    local panel = construct(C.border, tree, "Border")
    local pslot = canvas:AddChildToCanvas(panel)
    if valid(pslot) then
        pslot:SetAnchors({ Minimum = { X = 1, Y = 0.5 }, Maximum = { X = 1, Y = 0.5 } })
        pslot:SetAlignment({ X = 1, Y = 0.5 })
        pslot:SetAutoSize(true)
        pslot:SetPosition(CONFIG.POSITION)
    end
    panel:SetBrushColor(CONFIG.PANEL_BG)
    panel:SetPadding({ Left = 16, Top = 12, Right = 16, Bottom = 12 })
    panel:SetRenderTransformPivot({ X = 1, Y = 0.5 })
    panel:SetRenderScale({ X = CONFIG.SCALE, Y = CONFIG.SCALE })

    -- Largura fixa: o painel não muda de tamanho nem de lugar entre as abas (captura de 28/11).
    local fixed = construct(C.size, tree, "SizeBox")
    fixed:SetWidthOverride(CONFIG.PANEL_WIDTH)
    pcall(function() fixed:SetClipping(1) end) -- ClipToBounds: aba ou texto longo não alarga
    panel:SetContent(fixed)
    local vbox = construct(C.vbox, tree, "VerticalBox")
    fixed:SetContent(vbox)

    -- Caixa de altura fixa (2 linhas) com quebra de linha: dica e status não mexem na altura.
    local function fixedHeight(tb, box)
        pcall(function() tb:SetAutoWrapText(true) end)
        local sz = construct(C.size, tree, "SizeBox")
        sz:SetHeightOverride(CONFIG.TEXT_BOX_H)
        sz:SetContent(box)
        return sz
    end

    -- TextBlock numa Border transparente: a cor do texto vem de SetContentColorAndOpacity.
    local function textInBox(color, minWidth, kind)
        local tb = construct(C.text, tree, "TextBlock")
        if minWidth then tb:SetMinDesiredWidth(minWidth) end
        styleText(tb, kind or "body")
        local box = construct(C.border, tree, "Border")
        box:SetBrushColor(CONFIG.NO_BG)
        box:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        box:SetContentColorAndOpacity(color)
        box:SetContent(tb)
        return tb, box
    end

    local function padSlot(owner, child, pad)
        local slot = owner:AddChildToVerticalBox(child)
        if valid(slot) and pad then slot:SetPadding(pad) end
        return slot
    end

    -- Cabeçalho: título dourado + saldo à direita
    local head = construct(C.border, tree, "Border")
    head:SetBrushColor(CONFIG.HEADER_BG)
    head:SetPadding({ Left = 8, Top = 6, Right = 8, Bottom = 6 })
    local hh = construct(C.hbox, tree, "HorizontalBox")
    head:SetContent(hh)
    local title, titleBox = textInBox(CONFIG.GOLD, 240, "header")
    local bal, balBox = textInBox(CONFIG.PARCHMENT, 130, "value")
    hh:AddChildToHorizontalBox(titleBox)
    hh:AddChildToHorizontalBox(balBox)
    padSlot(vbox, head, { Left = 0, Top = 0, Right = 0, Bottom = 8 })

    -- Divisor de 1px do cabeçalho (nativo: Brand_White_25).
    do
        local line = construct(C.border, tree, "Border")
        line:SetBrushColor(CONFIG.LINE_COLOR)
        local lineSize = construct(C.size, tree, "SizeBox")
        lineSize:SetHeightOverride(1)
        lineSize:SetContent(line)
        padSlot(vbox, lineSize, { Left = 0, Top = 0, Right = 0, Bottom = 8 })
    end

    -- Subtítulo: carro, aba e faixa da lista
    local sub, subBox = textInBox(CONFIG.GREY_LIGHT, nil, "hint")
    padSlot(vbox, subBox, { Left = 6, Top = 0, Right = 6, Bottom = 4 })

    -- Abas
    local tabs = S.tabs or {}
    local tabWidgets = {}
    local tabBar = construct(C.hbox, tree, "HorizontalBox")
    -- Com até 12 abas a barra ficaria mais larga que o painel: mostra uma janela em volta da
    -- aba atual, com ‹ › indicando que há mais (o painel é remontado a cada troca de aba).
    local maxT = math.max(1, tonumber(CONFIG.MAX_VISIBLE_TABS) or #tabs)
    local first = math.max(1, math.min(S.tab - math.floor(maxT / 2), #tabs - maxT + 1))
    local last = math.min(#tabs, first + maxT - 1)
    local function arrow(s)
        local tb = construct(C.text, tree, "TextBlock")
        styleText(tb, "button")
        local box = construct(C.border, tree, "Border")
        box:SetPadding({ Left = 4, Top = 4, Right = 4, Bottom = 4 })
        box:SetBrushColor(CONFIG.NO_BG)
        box:SetContentColorAndOpacity(CONFIG.GREY_LIGHT)
        box:SetContent(tb)
        pcall(function() tb:SetText(FText(s)) end)
        tabBar:AddChildToHorizontalBox(box)
    end
    if first > 1 then arrow("‹") end
    for i, t in ipairs(tabs) do
      if i >= first and i <= last then
        local tb = construct(C.text, tree, "TextBlock")
        styleText(tb, "button")
        local box = construct(C.border, tree, "Border")
        box:SetPadding({ Left = 8, Top = 4, Right = 8, Bottom = 4 })
        box:SetContentColorAndOpacity(i == S.tab and CONFIG.GOLD or CONFIG.GREY_LIGHT)
        box:SetBrushColor(i == S.tab and CONFIG.TAB_ACTIVE_BG or CONFIG.TAB_BG)
        box:SetContent(tb)
        pcall(function() tb:SetText(FText(t.name)) end)
        local slot = tabBar:AddChildToHorizontalBox(box)
        if valid(slot) then slot:SetPadding({ Left = 0, Top = 0, Right = 3, Bottom = 0 }) end
        tabWidgets[i] = { box = box, text = tb, cache = {} }
      end
    end
    if last < #tabs then arrow("›") end
    padSlot(vbox, tabBar, { Left = 4, Top = 0, Right = 4, Bottom = 2 })

    -- Dica da aba (uma linha curta; vazia nas abas que não precisam).
    local hint, hintBox = textInBox(CONFIG.GREY_LIGHT, nil, "hint")
    local hintSlot = padSlot(vbox, fixedHeight(hint, hintBox), { Left = 6, Top = 0, Right = 6, Bottom = 6 })

    -- Linhas
    -- Sempre MAX_VISIBLE_ROWS linhas (as sobrando ficam ocultas e ocupam o espaço).
    local visible = CONFIG.MAX_VISIBLE_ROWS
    local uiRows = {}
    for i = 1, visible do
        local rowBox = construct(C.border, tree, "Border")
        rowBox:SetBrushColor(CONFIG.NO_BG)
        rowBox:SetPadding({ Left = 6, Top = 2, Right = 6, Bottom = 2 })
        local h = construct(C.hbox, tree, "HorizontalBox")
        rowBox:SetContent(h)

        local size = construct(C.size, tree, "SizeBox")
        size:SetWidthOverride(CONFIG.SWATCH)
        size:SetHeightOverride(CONFIG.SWATCH)
        local sw = construct(C.border, tree, "Border")
        sw:SetBrushColor(CONFIG.NO_BG)
        size:SetContent(sw)
        local ss = h:AddChildToHorizontalBox(size)
        if valid(ss) then ss:SetPadding({ Left = 0, Top = 0, Right = 8, Bottom = 0 }) end

        local label, labelBox = textInBox(CONFIG.PARCHMENT, CONFIG.LABEL_WIDTH, "body")
        local price, priceBox = textInBox(CONFIG.GOLD, CONFIG.PRICE_WIDTH, "value")
        h:AddChildToHorizontalBox(labelBox)
        h:AddChildToHorizontalBox(priceBox)

        padSlot(vbox, rowBox, { Left = 0, Top = 0, Right = 0, Bottom = 0 })
        uiRows[i] = { box = rowBox, label = label, labelBox = labelBox,
                      price = price, priceBox = priceBox, swatch = sw, cache = {} }
    end

    -- Status e rodapé
    local status, statusBox = textInBox(CONFIG.GOLD, nil, "body")
    local statusSlot = padSlot(vbox, fixedHeight(status, statusBox), { Left = 6, Top = 8, Right = 6, Bottom = 0 })
    local footer, footerBox = textInBox(CONFIG.FOOTER_COLOR, nil, "hint")
    padSlot(vbox, footerBox, { Left = 6, Top = 6, Right = 6, Bottom = 0 })

    w:AddToViewport(CONFIG.Z_ORDER)
    w:SetVisibility(1) -- Collapsed até mostrar

    S.ui = {
        widget = w, rows = uiRows, tabs = tabWidgets, visible = visible, worldAddr = addrOf(world),
        title = title, balance = bal, balanceBox = balBox, subtitle = sub,
        hint = hint, hintBox = hintBox,
        status = status, statusBox = statusBox,
        footer = footer, shown = false, sig = tostring(S.tab),
        statusSlot = statusSlot, cache = {},
    }
end

local function same(a, b)
    return a and b and a.R == b.R and a.G == b.G and a.B == b.B and a.A == b.A
end

local function setColor(cache, key, widget, fn, color)
    if same(cache[key], color) then return end
    cache[key] = color
    pcall(function() widget[fn](widget, color) end)
end

local function setText(cache, key, tb, s)
    if cache[key] == s or not valid(tb) then return end
    cache[key] = s
    pcall(function() tb:SetText(FText(s)) end)
end

-- keepSpace: oculto (Hidden) em vez de recolhido; o layout não muda de altura.
local function setVisible(cache, key, widget, on, keepSpace)
    if cache[key] == on then return end
    cache[key] = on
    pcall(function() widget:SetVisibility(on and 3 or (keepSpace and 2 or 1)) end)
end

local function uiAlive()
    local ui = S.ui
    if not (ui and valid(ui.widget)) then return false end
    local w = getWorld()
    return w ~= nil and addrOf(w) == ui.worldAddr
end

local function rangeText(top, visible)
    local n = #currentRows()
    if n > visible then return string.format(T("%d-%d de %d", "%d-%d of %d"), top, top + visible - 1, n) end
    if n == 1 then return string.format(T("%d opção", "%d option"), n) end
    return string.format(T("%d opções", "%d options"), n)
end

render = function()
    if not S.open then return false end
    if not S.tabs or #S.tabs < 1 then return false end
    if S.native then return PX.nativeRender() end
    if S.tab < 1 then S.tab = 1 elseif S.tab > #S.tabs then S.tab = #S.tabs end
    local rows = currentRows()
    local visible = math.min(#rows, CONFIG.MAX_VISIBLE_ROWS)
    if visible < 1 then visible = 1 end
    if S.ui.sig ~= tostring(S.tab) then -- remonta só na troca de aba (janela da barra de abas)
        local wasShown = S.ui.shown
        destroyUi()
        local ok, err = pcall(buildUi)
        if not ok then log("UI indisponível: " .. tostring(err)); destroyUi(); return false end
        if wasShown then pcall(function() S.ui.widget:SetVisibility(3) end); S.ui.shown = true end
    end
    local ui = S.ui
    if not uiAlive() then return false end

    local sel = S.sel[S.tab] or 1
    local top
    sel, top = clampWindow(#rows, sel, S.sel.top or 1, visible)
    S.sel[S.tab], S.sel.top = sel, top

    setText(ui.cache, "title", ui.title, S.title or CONFIG.TITLE)
    local bal = money()
    setText(ui.cache, "balance", ui.balance,
        bal and string.format(T("SALDO  %s D", "BALANCE  %s D"), fmtMoney(bal)) or "")
    setColor(ui.cache, "balanceColor", ui.balanceBox, "SetContentColorAndOpacity", CONFIG.GOLD)

    local tab = S.tabs[S.tab]
    local carName = S.car and S.car.label or "?"
    setText(ui.cache, "sub", ui.subtitle, string.format("%s  ·  %s  ·  %s",
        carName, tab and tab.name or "", rangeText(top, visible)))
    local hintText = (tab and CONFIG.TAB_HINTS[tab.id]) or ""
    setText(ui.cache, "hint", ui.hint, hintText ~= "" and hintText or " ")

    for i, u in ipairs(ui.rows) do
        local idx = top + i - 1
        local row = rows[idx]
        if row then
            setVisible(u.cache, "show", u.box, true)
            local current = rowIsCurrent(row)
            local pending = rowPendingDiffers(row)
            setText(u.cache, "label", u.label, row.label or "")
            local priceText, priceColor
            if row.kind:sub(1, 6) == "saved_" or row.kind == "none" then
                priceText, priceColor = "", CONFIG.DIM
            elseif pending then
                priceText, priceColor = T("prévia", "preview"), CONFIG.GREEN
            elseif current then
                priceText, priceColor = T("atual", "current"), CONFIG.DIM
            elseif row.price and row.price > 0 then
                priceText = fmtMoney(row.price) .. " D"
                priceColor = (bal == nil or bal >= row.price) and CONFIG.GOLD or CONFIG.RED
            else
                priceText, priceColor = "", CONFIG.DIM
            end
            setText(u.cache, "price", u.price, priceText)
            setColor(u.cache, "pcolor", u.priceBox, "SetContentColorAndOpacity", priceColor)
            setColor(u.cache, "lcolor", u.labelBox, "SetContentColorAndOpacity",
                idx == sel and CONFIG.GOLD or ((row.kind == "none") and CONFIG.DIM or CONFIG.PARCHMENT))
            setColor(u.cache, "bg", u.box, "SetBrushColor", idx == sel and CONFIG.ROW_SEL_BG or CONFIG.NO_BG)
            setColor(u.cache, "sw", u.swatch, "SetBrushColor", row.swatch or CONFIG.NO_BG)
        else
            setVisible(u.cache, "show", u.box, false, true)
        end
    end

    setText(ui.cache, "status", ui.status, (S.status and S.status ~= "") and S.status or " ")
    setColor(ui.cache, "statusColor", ui.statusBox, "SetContentColorAndOpacity",
        S.statusErr and CONFIG.RED or CONFIG.GOLD)
    setText(ui.cache, "footer", ui.footer, CONFIG.FOOTER)
    return true
end

refreshTabs = function()
    local v = S.car and S.car.obj
    if not (S.open and valid(v)) then return end
    -- Mantém a aba pelo id (o conjunto de abas pode mudar ao remontar).
    local curId = S.tabs and S.tabs[S.tab] and S.tabs[S.tab].id
    S.tabs = buildTabs(v)
    for i, t in ipairs(S.tabs) do if t.id == curId then S.tab = i; break end end
    if S.tab > #S.tabs then S.tab = #S.tabs end
    if S.tab < 1 then S.tab = 1 end
    render()
end

local function show(on)
    local ui = S.ui
    if not valid(ui.widget) then return end
    if ui.shown == on then return end
    ui.shown = on
    pcall(function() ui.widget:SetVisibility(on and 3 or 1) end)
end

local function blockMove(on)
    if not CONFIG.BLOCK_MOVE then return end
    local pc = getPC()
    if on then
        if S.blockedPc then return end
        if not pc then return end
        -- Move e olhar: com a câmera cinematográfica, o mouse giraria o pawn e a volta ficaria torta.
        local ok = pcall(function() pc:SetIgnoreMoveInput(true); pc:SetIgnoreLookInput(true) end)
        if ok then S.blockedPc = addrOf(pc) end
    else
        local addr = S.blockedPc
        S.blockedPc = nil
        if not addr or not pc then return end
        if addrOf(pc) == addr then
            pcall(function() pc:SetIgnoreMoveInput(false); pc:SetIgnoreLookInput(false) end)
        end
    end
end

---------------------------------------------------------------------------
-- Abrir / fechar
---------------------------------------------------------------------------
local function cancelUiConfirm(reason)
    local ui = mafiaUI()
    if not ui then return end
    if type(ui.IsConfirmOpen) == "function" and type(ui.CloseConfirm) == "function" then
        local ok, open = pcall(ui.IsConfirmOpen)
        if ok and open then pcall(ui.CloseConfirm, reason or "bodyshop") end
    end
end

local function openFor(v, isTest, shop)
    if S.open then close("recarregar") end
    if not valid(v) then log("carro inválido"); return false end
    local ok, why = eligible(v)
    if not ok then log("recusado: " .. tostring(why)); return false, why end
    local pawn = getPlayer()
    if not pawn then return false, "sem jogador" end
    if not isTest and not missionContextOk(pawn) then
        log("recusado: fora do Free Ride/job ativo (opção missions desligada)")
        return false, "fora do Free Ride"
    end

    local paint = readPaint(v)
    local engines = engineEntry(v)
    local plate = readPlate(v)
    local roof = roofSupported(v) and readRoof(v) or nil
    S.open = true
    S.testOpen = isTest == true
    S.shop = shop or nil
    S.title = shop and string.upper(tostring(shop.title or shop.name or T("Oficina", "Body shop"))) or CONFIG.TITLE
    hidePromptText() -- o texto some com o painel aberto; o carro não fica bloqueado
    S.car = {
        obj = v, addr = addrOf(v), name = nameOf(v), label = vehicleId(v),
        modelClass = classPathOf(v), modelKey = modelKeyOf(v), savedId = nil,
    }
    S.car.friendly = S.car.modelKey and friendlyModel(S.car.modelKey) or S.car.label
    S.tab = 1
    S.sel = {}
    S.sel.top = 1
    S.camIdx = 1
    S.native = nil
    S.openWorld = addrOf(getWorld())
    S.openPc = addrOf(getPC())
    S.pending = {}
    S.inlineConfirm = nil
    S.confirming = false
    -- S.original antes de buildTabs: as linhas de PLACA leem o estado pago como referência.
    S.original = {
        exterior = paint.exterior, interior = paint.interior, livery = paint.livery,
        plate = plate,
        roof = roof,
        engineBase = engines and engines.base or nil,
        engineStage = engines and (engines.stage or 0) or 0,
        -- Estado pago das peças (aro/pneu/peças/kit/acessórios/desempenho) da sessão; mesma
        -- tabela de S.modsByCar, então a compra já fica lembrada para a próxima abertura.
        mods = PX.modsEntry(v),
    }
    S.tabs = buildTabs(v)
    S.status, S.statusErr = nil, false
    local native = CONFIG.NATIVE_SCREEN and PX.nativeOpen()
    if not native then
        local okB, errB = pcall(buildUi)
        if not okB then
            log("UI indisponível: " .. tostring(errB))
            destroyUi()
            S.open = false
            S.shop, S.title = nil, nil
            return false, "UI indisponível"
        end
        -- Preenche antes de mostrar: a primeira abertura saía só com as abas (28/11).
        render()
        show(true)
        blockMove(true)
    end
    -- Normal (E/G): câmera. Teste por API: só com oficina explícita (deixa a sonda livre).
    if shop or not isTest then cameraStart(v, shop) end
    log("aberto" .. (native and " (tela nativa)" or " (painel)") .. ": " .. S.car.label
        .. (shop and (" na " .. tostring(shop.name or shop.id)) or "")
        .. " (" .. tostring(#currentRows()) .. " opções na aba " .. S.tabs[S.tab].name .. ")")
    return true
end

-- worldGone: o mundo trocou; nenhum UObject guardado (carro, câmera) é tocado.
close = function(reason, worldGone)
    if not S.open then return false end
    if worldGone then S.car = nil; S.cam = nil end
    if S.native then
        S.native = nil -- antes do Close: o onClose do seletor não fecha de novo
        local cs = PX.selectorApi()
        if cs and not worldGone then pcall(cs.Close, "bodyshop: " .. tostring(reason)) end
    end
    if S.confirming then
        S.confirming = false
        cancelUiConfirm("bodyshop fechou")
    end
    pcall(revertAllPending) -- nunca impede o resto do fechamento
    S.pending = {}
    S.inlineConfirm = nil
    S.open = false
    S.testOpen = false
    -- Câmera + vaga: volta a câmera do jogador e limpa o contexto da oficina. O carro não tem
    -- bloqueio nenhum (a arbitragem do E é pelo estado da entrada nativa do jogo).
    S.shop, S.title = nil, nil
    S.bayVehicle, S.bayScanAt = nil, nil
    pcall(cameraStop, reason) -- nunca deixa destroyUi/blockMove(false) sem rodar
    hidePromptText()
    S.promptShop, S.promptVehicle = nil, nil
    destroyUi()
    blockMove(false)
    log("fechado (" .. tostring(reason or "sem motivo") .. ")")
    return true
end

local function openNearby()
    if S.open then return close("G") end
    if not S.enabled then log("desligado no menu F12"); return false end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        if ok and open then return false end
    end
    local pawn = getPlayer()
    if not pawn then return false end
    local v, d, anyD = findNearbyVehicle(pawn)
    local range = math.floor(CONFIG.RANGE_M + 0.5)
    if not v or (d and d > CONFIG.RANGE_M) then
        log("nenhum carro a até " .. CONFIG.RANGE_M .. " m"
            .. (anyD and string.format(" (o mais perto a %.1f m)", anyD) or ""))
        if anyD and anyD <= 40 then
            PX.toast(string.format(T("Nenhum carro a até %d m. O mais perto está a %d m.",
                "No car within %d m. The nearest is %d m away."), range, math.floor(anyD + 0.5)))
        else
            PX.toast(string.format(T("Nenhum carro a até %d m.", "No car within %d m."), range))
        end
        return false
    end
    -- Perto de uma vaga, herda o contexto daquela oficina (título, câmera, ponto de spawn).
    local ok, why = openFor(v, false, shopForVehicle(v))
    if not ok then PX.toast(PX.openFailText(why)) end
    return ok
end

-- Aviso na tela (MafiaUI.Toast). A falha do G não fica muda (captura de 28/11).
function PX.toast(text, kind)
    local ui = mafiaUI()
    if ui and type(ui.Toast) == "function" then pcall(ui.Toast, text, 4, kind or "warn") end
end

function PX.openFailText(why)
    if why == "fora do Free Ride" then
        return T("A oficina não abre durante missões (F12: permitir em missões).",
            "The body shop does not open during missions (F12: allow during missions).")
    elseif why == "UI indisponível" then
        return T("A tela da oficina não abriu.", "The body shop screen did not open.")
    end
    return T("Este carro não pode ser personalizado agora.", "This car cannot be customized right now.")
end

---------------------------------------------------------------------------
-- Ações da aba CARROS SALVOS (todas pela API da garagem; erros da garagem traduzidos por ela)
---------------------------------------------------------------------------
function PX.garageName(g, rec)
    if type(g) == "table" and type(g.DisplayName) == "function" then
        local ok, n = pcall(g.DisplayName, rec)
        if ok and type(n) == "string" then return n end
    end
    return tostring(type(rec) == "table" and (rec.name or rec.id) or "?")
end

function PX.garageErr(g, why)
    if type(g) == "table" and type(g.ErrText) == "function" then
        local ok, txt = pcall(g.ErrText, why)
        if ok and type(txt) == "string" then return txt end
    end
    return tostring(why)
end

local function doSavedApply(row)
    local g, rec, v = PX.garage(), row.rec, S.car and S.car.obj or nil
    if not (g and type(rec) == "table") then
        S.status, S.statusErr = T("Registro não encontrado.", "Saved car not found."), true; return
    end
    local look = PX.deepCopy(rec.look or {})
    look.model, look.modelClass = rec.model, rec.modelClass or ""
    if not recordMatchesModel(v, look) then
        S.status, S.statusErr = T("Este carro é de outro modelo.", "This car is a different model."), true
        return
    end
    local ok, why = PX.applyLook(v, look, false)
    local nm = PX.garageName(g, rec)
    if ok then
        S.status, S.statusErr = string.format(T("Aplicado: %s.", "Applied: %s."), nm), false
    else
        S.status, S.statusErr = T("Não foi possível aplicar o registro.", "Could not apply the saved car."), true
        log("aplicar visual da garagem falhou: " .. tostring(why))
    end
    refreshTabs()
end

local function doSavedSpawn(row)
    local g, rec = PX.garage(), row.rec
    if not (g and type(rec) == "table") then
        S.status, S.statusErr = T("Registro não encontrado.", "Saved car not found."), true; return
    end
    local loc = spawnPoint()
    if not loc then S.status, S.statusErr = T("Sem ponto para o carro.", "No spot for the car."), true; return end
    local okR, ticket, why = pcall(g.Retrieve, rec.id, { location = loc, anywhere = true,
        callback = function(car, err)
            if not S.open then return end
            if car then
                S.status, S.statusErr = T("Carro retirado da garagem.", "Car taken out of the garage."), false
            else
                S.status, S.statusErr = string.format(T("Não deu: %s", "Failed: %s"), PX.garageErr(g, err)), true
            end
            refreshTabs()
        end })
    if okR and ticket then
        S.status, S.statusErr = T("Retirando da garagem...", "Taking out of the garage..."), false
    else
        S.status, S.statusErr = string.format(T("Não deu: %s", "Failed: %s"), PX.garageErr(g, okR and why or ticket)), true
        log("retirar da garagem falhou: " .. tostring(okR and why or ticket))
    end
    refreshTabs()
end

local function doSavedSave()
    local g, v = PX.garage(), S.car and S.car.obj or nil
    if not g then S.status, S.statusErr = T("A garagem está desligada.", "The garage is off."), true; return end
    local okR, rec, why = pcall(g.Register, v)
    if okR and type(rec) == "table" then
        local nm = PX.garageName(g, rec)
        S.status, S.statusErr = string.format(T("Registrado na garagem: %s.", "Registered in the garage: %s."), nm), false
    else
        S.status, S.statusErr = string.format(T("Não deu: %s", "Failed: %s"), PX.garageErr(g, okR and why or rec)), true
        log("registrar na garagem falhou: " .. tostring(okR and why or rec))
    end
    refreshTabs()
end

local function doSavedDelete(row)
    local g, rec = PX.garage(), row.rec
    if not (g and type(rec) == "table") then return end
    local nm = PX.garageName(g, rec)
    askInline(string.format(T("Apagar %s da garagem? Enter: sim · Esc: não", "Delete %s from the garage? Enter: yes · Esc: no"), nm), function()
        local okD, done, why = pcall(g.Delete, rec.id)
        if okD and done then
            S.status, S.statusErr = T("Registro apagado.", "Saved car deleted."), false
        else
            S.status, S.statusErr = T("Não foi possível apagar.", "Could not delete."), true
            log("apagar da garagem falhou: " .. tostring(okD and why or done))
        end
        refreshTabs()
    end, T("Apagar da garagem", "Delete from the garage"),
        string.format(T("Apagar %s da garagem?", "Delete %s from the garage?"), nm))
end

local function activateSaved(row)
    if row.kind == "saved_save" then return doSavedSave() end
    if row.kind == "saved_apply" then return doSavedApply(row) end
    if row.kind == "saved_spawn" then return doSavedSpawn(row) end
    if row.kind == "saved_delete" then return doSavedDelete(row) end
end

---------------------------------------------------------------------------
-- Teclas
---------------------------------------------------------------------------
local function switchTab(delta)
    local n = S.tabs and #S.tabs or 0
    if n == 0 then return end
    S.tab = ((S.tab - 1 + delta) % n) + 1
    S.sel[S.tab] = S.sel[S.tab] or 1
    S.status, S.statusErr = nil, false
    render()
end

local function activateRow(row)
    if not row or row.kind == "none" then return end
    if row.kind:sub(1, 6) == "saved_" then return activateSaved(row) end
    local v = S.car and S.car.obj
    if not valid(v) then S.status, S.statusErr = T("O carro sumiu.", "The car is gone."), true; return end
    local ok, why = previewRow(v, row)
    if not ok then
        S.status, S.statusErr = T("O carro recusou esta opção.", "The car rejected this option."), true
        log("prévia falhou: " .. tostring(why))
        return
    end
    requestCommit(row)
end

-- O Esc que o painel consome também chega ao jogo e abriria o pause nativo; o MafiaUI fecha
-- esse pause numa janela curta (MafiaUI.GuardPauseAfterEsc).
local function guardPauseAfterEsc(ui)
    if ui and type(ui.GuardPauseAfterEsc) == "function" then pcall(ui.GuardPauseAfterEsc, "bodyshop") end
end

---------------------------------------------------------------------------
-- Tela nativa: MafiaUI.CarSelector com o carro REAL na órbita do bodyshop (decisão de 28/11).
-- O componente só recebe tabelas Lua; a lista é remontada de S.tabs a cada mudança. Teclas são
-- do componente: foco = prévia ao vivo (como as setas do painel antigo), F/Enter = aplicar ou
-- comprar (confirmação com NÃO em foco acima de CONFIRM_ABOVE), C = enquadramento da órbita,
-- V = visão livre, Esc = fechar (o componente arma o guarda do pause). Fechar reverte a prévia.
---------------------------------------------------------------------------
function PX.selectorApi()
    local m = mafiaUI()
    if m and type(m.CarSelector) == "table" and type(m.CarSelector.Open) == "function" then return m.CarSelector end
    return nil
end

-- Corta sem partir um caractere UTF-8.
function PX.short(s, max)
    s = tostring(s or "")
    if #s <= max then return s end
    local cut = max - 3
    while cut > 1 do
        local b = s:byte(cut + 1)
        if not b or b < 128 or b >= 192 then break end
        cut = cut - 1
    end
    return (s:sub(1, cut):gsub("%s+$", "")) .. "..."
end

function PX.int(n) return tostring(math.floor((tonumber(n) or 0) + 0.5)) end

-- Linha no estado PAGO (sem a prévia): é o "equipado" da lista nativa.
function PX.rowIsPaid(row)
    local saved = S.pending
    S.pending = {}
    local ok, r = pcall(rowIsCurrent, row)
    S.pending = saved
    return ok and r == true
end

PX.SWATCH_KINDS = { exterior = true, interior = true, plate_color = true }
-- Função (não tabela): T() no carregamento do mod ainda não sabe o idioma do jogo.
function PX.savedAction(kind)
    if kind == "saved_save" then return T("Registrar", "Register") end
    if kind == "saved_apply" then return T("Aplicar", "Apply") end
    if kind == "saved_spawn" then return T("Retirar", "Retrieve") end
    if kind == "saved_delete" then return T("Apagar", "Delete") end
    return ""
end

-- Rótulo do que está no carro (estado pago) para o aspecto da linha.
function PX.paidLabel(tab, row)
    local m = PX.paidMods()
    if row.kind == "part" then
        return (m and m.hidden[row.part]) and T("Removida", "Removed") or T("No carro", "On the car")
    elseif row.kind == "acc" then
        return (m and m.acc[row.acc]) and T("No carro", "On the car") or T("Sem", "None")
    end
    for _, r in ipairs(tab.rows or {}) do
        if r.kind == row.kind and (row.kind ~= "perf" or r.cat == row.cat) and PX.rowIsPaid(r) then
            return r.label
        end
    end
    return "—"
end

function PX.enginePct(stage)
    local mult = CONFIG.ENGINE_MULTS[(tonumber(stage) or 0) + 1] or 1
    local pct = math.floor((mult - 1) * 100 + 0.5)
    if pct == 0 then return T("De série", "Stock") end
    return string.format("%+d%%", pct)
end

-- Efeito de um nível de DESEMPENHO: o multiplicador do primeiro campo da categoria (os
-- campos de uma categoria andam juntos). Dado real do CONFIG; nada estimado.
function PX.perfPct(catId, level)
    if (tonumber(level) or 0) <= 0 then return T("De série", "Stock") end
    for _, c in ipairs(CONFIG.PERF_CATEGORIES) do
        if c.id == catId then
            local names = {}
            for f in pairs(c.fields) do names[#names + 1] = f end
            table.sort(names)
            local v = names[1] and c.fields[names[1]][level]
            if not v then return "?" end
            if CONFIG.PERF_ADDITIVE[names[1]] then return string.format("%+.2f", v) end
            return string.format("%+d%%", math.floor((v - 1) * 100 + 0.5))
        end
    end
    return "?"
end

function PX.catLabel(catId)
    for _, c in ipairs(CONFIG.PERF_CATEGORIES) do if c.id == catId then return c.label or c.id end end
    return tostring(catId)
end

-- Coluna da direita: modelo, o que a linha muda (atual -> novo), preço e saldo depois; barras
-- antes/depois só onde há níveis reais (MOTOR e DESEMPENHO).
function PX.nativeDetail(tab, row, paid, price, bal)
    local name = (S.car and (S.car.friendly or S.car.label)) or "?"
    local d = { brand = name:match("^(%S+)") or name, rows = {}, bars = {} }
    local rows, vmax = d.rows, CONFIG.NATIVE_VALUE_MAX
    rows[1] = { label = T("Modelo", "Model"), value = PX.short(name, vmax) }
    if row.kind == "none" then return d end
    if row.kind:sub(1, 6) == "saved_" then
        rows[2] = { label = T("Ação", "Action"), value = PX.savedAction(row.kind) }
        if type(row.rec) == "table" then
            rows[3] = { label = T("Carro", "Car"), value = PX.short(PX.garageName(PX.garage(), row.rec), vmax) }
        end
        return d
    end
    rows[#rows + 1] = { label = T("Atual", "Current"), value = PX.short(PX.paidLabel(tab, row), vmax) }
    rows[#rows + 1] = { label = T("Novo", "New"), value = PX.short(row.label, vmax) }
    local priceText
    if paid then priceText = T("Já instalado", "Already fitted")
    elseif price > 0 then priceText = PX.int(price)
    else priceText = T("Grátis", "Free") end
    rows[#rows + 1] = { label = T("Preço", "Price"), value = priceText }
    if not paid and price > 0 and bal ~= nil then
        rows[#rows + 1] = { label = T("Saldo depois", "Balance after"), value = PX.int(bal - price) }
    end
    if row.kind == "engine" then
        local from, max = (S.original and S.original.engineStage) or 0, #CONFIG.ENGINE_MULTS - 1
        rows[#rows + 1] = { label = T("Potência", "Power"),
            value = PX.enginePct(from) .. "  >  " .. PX.enginePct(row.stage) }
        if max > 0 then
            d.bars[1] = { label = T("Estágio do motor", "Engine stage"), value = from / max,
                          after = row.stage / max, steps = max }
        end
    elseif row.kind == "perf" then
        local from, max = PX.paidPerf(row.cat), PX.perfMaxLevel()
        rows[#rows + 1] = { label = T("Efeito", "Effect"),
            value = PX.perfPct(row.cat, from) .. "  >  " .. PX.perfPct(row.cat, row.level) }
        if max > 0 then
            d.bars[1] = { label = PX.catLabel(row.cat), value = from / max, after = row.level / max, steps = max }
        end
    end
    return d
end

function PX.nativeItem(tab, row, idx, bal)
    local saved, none = row.kind:sub(1, 6) == "saved_", row.kind == "none"
    local paid = not saved and not none and PX.rowIsPaid(row)
    local price = tonumber(row.price) or 0
    local it = { id = tostring(tab.id) .. ":" .. idx, title = row.label, enabled = not none, equipped = paid }
    if PX.SWATCH_KINDS[row.kind] and type(row.swatch) == "table" then it.swatch = row.swatch end
    if not saved and not none and not paid and price > 0 then
        it.price = PX.int(price)
        if bal ~= nil and bal < price then it.priceColor = "red" end
    end
    if saved then
        it.primaryLabel = PX.savedAction(row.kind)
    elseif not paid and price > 0 then
        it.primaryLabel = T("Comprar", "Buy")
    else
        it.primaryLabel = T("Aplicar", "Apply")
    end
    it.detail = PX.nativeDetail(tab, row, paid, price, bal)
    return it
end

function PX.nativeTabs()
    local bal = money()
    local out = {}
    for i, t in ipairs(S.tabs or {}) do
        local items = {}
        local marked = false
        for k, r in ipairs(t.rows or {}) do
            local it = PX.nativeItem(t, r, k, bal)
            -- ARO/PNEU: "De série" e o item do catálogo com o mesmo mesh contam como o mesmo
            -- (sem cobrança); só o primeiro leva o losango, como a lista nativa (um equipado).
            if it.equipped and (r.kind == "rim" or r.kind == "tire") then
                if marked then it.equipped = false end
                marked = true
            end
            items[k] = it
        end
        -- Abre cada aba no item equipado (como a aba ESTILOS nativa).
        local sel = S.sel[i]
        if not sel then
            for k, it in ipairs(items) do if it.equipped then sel = k; break end end
        end
        out[i] = { id = t.id, label = t.name, listTitle = t.name, countFormat = "position",
                   items = items, selected = sel or 1 }
    end
    return out
end

function PX.nativeMessage()
    if S.status and S.status ~= "" then return S.status, S.statusErr and "red" or "yellow" end
    local tab = S.tabs and S.tabs[S.tab]
    return (tab and CONFIG.TAB_HINTS[tab.id]) or "", "greyLight"
end

function PX.nativeRender()
    local cs = PX.selectorApi()
    if not (cs and S.native and S.open) then return false end
    local bal = money()
    local msg, color = PX.nativeMessage()
    local ok, done = pcall(cs.Update, { tabs = PX.nativeTabs(), tab = S.tab,
        balance = bal and PX.int(bal) or nil, message = msg, messageColor = color })
    return ok and done == true
end

function PX.carAlive()
    local v = S.car and S.car.obj
    if valid(v) and addrOf(v) == S.car.addr then return v end
    return nil
end

-- Foco num item: prévia ao vivo (sem cobrar). Abrir e trocar de aba NÃO prevê nada (como o
-- painel antigo): o foco inicial é o item equipado.
function PX.nativeFocus(idx)
    if not (S.open and S.native) then return end
    idx = tonumber(idx) or 1
    local moved = S.sel[S.tab] ~= nil and S.sel[S.tab] ~= idx
    S.sel[S.tab] = idx
    if S.skipFocusPreview then S.skipFocusPreview = false; return PX.nativeRender() end
    local row = currentRows()[idx]
    if moved then S.status, S.statusErr = nil, false end
    local v = PX.carAlive()
    if row and v and row.previewable ~= false and row.kind ~= "none" then
        local ok, why = previewRow(v, row)
        if not ok then
            S.status, S.statusErr = T("O carro recusou esta opção.", "The car rejected this option."), true
            log("prévia falhou: " .. tostring(why))
        end
    end
    PX.nativeRender()
end

function PX.nativeTab(idx)
    if not (S.open and S.native) then return end
    S.tab = math.max(1, math.min(tonumber(idx) or 1, #(S.tabs or {})))
    S.status, S.statusErr = nil, false
    S.skipFocusPreview = true
end

-- C: próximo enquadramento da órbita e um quarto de volta (a órbita continua girando).
function PX.cameraCycle()
    local list = PX.camPresets()
    S.camIdx = ((S.camIdx or 1) % #list) + 1
    local c = S.cam
    if type(c) == "table" and valid(c.obj) and addrOf(c.obj) == c.addr then
        c.angle = ((c.angle or 0) + 90) % 360
        c.lift = 0
        c.research = true -- o próximo passo do laço procura vista livre neste ângulo (traces só aqui)
        pcall(function() c.obj.CameraComponent:SetFieldOfView(tonumber(PX.camPreset().fov) or CONFIG.CAMERA_FOV) end)
    elseif CONFIG.CAMERA then
        local v = PX.carAlive()
        if v then cameraStart(v, S.shop) end
    else
        S.status, S.statusErr = T("Câmera cinematográfica desligada no F12.", "Cinematic camera is off in F12."), false
        PX.nativeRender()
    end
end

function PX.nativeAction(id, idx)
    if not (S.open and S.native) then return end
    if id == "camera" then return PX.cameraCycle() end
    if id ~= "primary" then return end
    local row = currentRows()[tonumber(idx) or S.sel[S.tab] or 1]
    if not row then return end
    S.status, S.statusErr = nil, false
    activateRow(row)
    if S.open and S.native then PX.nativeRender() end
end

function PX.nativeClosed(reason)
    if not S.native then return end
    S.native = nil
    if S.open then close("tela: " .. tostring(reason), reason == "mundo trocou") end
end

-- Abre a tela nativa. false = sem componente/recusou; quem chama cai no painel antigo.
function PX.nativeOpen()
    local cs = PX.selectorApi()
    if not cs then return false end
    S.native = true
    S.skipFocusPreview = true
    local bal = money()
    local msg, color = PX.nativeMessage()
    local spec = {
        title = S.title or CONFIG.TITLE,
        balance = bal and PX.int(bal) or nil,
        background = "veil",
        hidePlayer = true,
        listRight = CONFIG.NATIVE_LIST_RIGHT,
        titleMax = CONFIG.NATIVE_TITLE_MAX, titleMaxBadge = CONFIG.NATIVE_TITLE_MAX_PRICE,
        tabs = PX.nativeTabs(), tab = S.tab,
        actions = {
            { id = "primary", key = "F", label = T("Aplicar", "Apply") },
            { id = "camera", key = "C", label = T("Câmera", "Camera") },
            { id = "view", key = "V", label = T("Visão", "View") },
            { id = "exit", key = "Esc", label = T("Sair", "Exit") },
        },
        message = msg, messageColor = color,
        onFocus = function(_, idx) try("foco", PX.nativeFocus, idx) end,
        onTab = function(_, idx) try("aba", PX.nativeTab, idx) end,
        onAction = function(id, _, idx) try("ação", PX.nativeAction, id, idx) end,
        onClose = function(reason) try("tela fechou", PX.nativeClosed, reason) end,
    }
    local ok, opened, why = pcall(cs.Open, spec)
    if not (ok and opened) then
        S.native, S.skipFocusPreview = nil, false
        log("tela nativa indisponível (painel antigo): " .. tostring(ok and why or opened))
        return false
    end
    return true
end


local function onKey(name)
    if name == "g" then
        if S.open then return close("G") end
        if rawget(_G, "MAFIABODYSHOP_TEST_MODE") then return end
        -- A garagem (MafiaGarage) também usa G: perto de uma garagem, com o aviso dela na tela,
        -- a tecla é dela e a oficina móvel não abre (notes/garage.md, "Tecla").
        local garage = rawget(_G, "MafiaGarage")
        if type(garage) == "table" and type(garage.OwnsKey) == "function" then
            local okK, owns = pcall(garage.OwnsKey, "G")
            if okK and owns then
                -- A garagem responde ao mesmo G (aviso/tela dela): registra para não ficar mudo.
                log("G: a tecla é da garagem agora (aviso ou tela dela); a oficina não abre")
                return false
            end
        end
        -- Com oficinas cadastradas, o G só abre se a "oficina móvel" estiver ligada no F12.
        if #CONFIG.SHOPS > 0 and not CONFIG.MOBILE then
            log("G desligado: use a vaga da oficina (E). Ligue \"Oficina móvel\" no F12.")
            PX.toast(T("Oficina móvel desligada: use a vaga da oficina (E) ou ligue no F12.",
                "Mobile body shop is off: use the shop bay (E) or turn it on in F12."))
            return false
        end
        return openNearby()
    end
    if name == "e" then
        if S.open then return end
        if rawget(_G, "MAFIABODYSHOP_TEST_MODE") then return end
        -- MafiaEvents: com o aviso de um evento de rua na tela, o E é do evento.
        local ev = rawget(_G, "MafiaEvents")
        if type(ev) == "table" and type(ev.ClaimsInteract) == "function" then
            local oke, evClaimed = pcall(ev.ClaimsInteract)
            if oke and evClaimed then return end
        end
        local p, shop = S.promptVehicle, S.promptShop
        if not (S.promptShown and type(p) == "table" and shop) then return end
        local v = p.obj
        if not (valid(v) and addrOf(v) == p.addr and nameOf(v) == p.name) then
            return clearPrompt("carro sumiu")
        end
        -- Reavalia no instante da tecla (o prompt foi montado há até 500 ms): se o jogo passou a
        -- oferecer a entrada nativa, o E é da porta; o painel não pode abrir junto com a entrada.
        local pawn = getPlayer()
        local ppos, vloc = nil, nil
        if pawn then pcall(function() ppos = pawn:K2_GetActorLocation() end) end
        pcall(function() vloc = v:K2_GetActorLocation() end)
        if nativeEntryAvailable(v) then
            return clearPrompt("entrada nativa")
        end
        if not (ppos and vloc and distance2D(ppos, vloc) <= CONFIG.RANGE_M) then
            return clearPrompt("longe do carro")
        end
        if distance2D(vloc, shop.loc) > shopBayRadiusM(shop) + 0.5 then
            return clearPrompt("carro saiu da vaga")
        end
        local okElig, why = eligible(v)
        if not okElig then
            clearPrompt("carro não elegível")
            log("oficina: E recusado (" .. tostring(why) .. ")")
            return false
        end
        return openFor(v, false, shop)
    end
    if not S.open then return end
    -- Tela nativa: setas, A/D, F/Enter, C, V e Esc são do MafiaUI.CarSelector (callbacks abaixo).
    if S.native then return end
    if S.confirming then return end
    local ui = mafiaUI()
    if ui and type(ui.IsConfirmOpen) == "function" then
        local ok, open = pcall(ui.IsConfirmOpen)
        if ok and open then return end
    end
    if S.inlineConfirm then
        if name == "enter" then
            local fn = S.inlineConfirm.onYes
            S.inlineConfirm = nil
            if type(fn) == "function" then pcall(fn) end
            render()
        elseif name == "esc" then
            S.inlineConfirm = nil
            S.status, S.statusErr = T("Compra cancelada.", "Purchase cancelled."), false
            render()
            guardPauseAfterEsc(ui)
        end
        return
    end
    if name == "esc" then
        close("Esc")
        return guardPauseAfterEsc(ui)
    end
    local rows = currentRows()
    local n = #rows
    if n == 0 then return end
    local sel = S.sel[S.tab] or 1
    if name == "up" then
        sel = sel - 1; if sel < 1 then sel = n end
    elseif name == "down" then
        sel = sel + 1; if sel > n then sel = 1 end
    elseif name == "left" then
        return switchTab(-1)
    elseif name == "right" then
        return switchTab(1)
    elseif name == "enter" then
        local row = rows[sel]
        if row then activateRow(row) end
        S.sel[S.tab] = sel
        render()
        return
    else
        return
    end
    S.sel[S.tab] = sel
    -- A prévia acompanha a seleção (visual, sem cobrar) nas linhas que são opções de verdade.
    local row = rows[sel]
    if row and row.previewable ~= false and row.kind ~= "none" then
        local ok, why = previewRow(S.car.obj, row)
        if not ok then
            S.status, S.statusErr = T("O carro recusou esta opção.", "The car rejected this option."), true
            log("prévia falhou: " .. tostring(why))
        end
    end
    render()
end

---------------------------------------------------------------------------
-- Vigia: fecha com pausa, troca de mundo, carro sumido ou jogador longe.
-- Nunca faz varredura: usa a referência guardada e revalida.
---------------------------------------------------------------------------
local function watch()
    if not S.open then return end
    -- Mundo trocou: nada guardado é tocado (memória ponte-nao-tocar-uobject-guardado).
    if S.openWorld and addrOf(getWorld()) ~= S.openWorld then return close("mundo trocou", true) end
    -- PlayerController novo (respawn, crash de 28/11 22:42): fecha sem tocar no que estava guardado.
    if S.openPc and addrOf(getPC()) ~= S.openPc then return close("jogador trocou", true) end
    local v = S.car and S.car.obj
    if not valid(v) or addrOf(v) ~= S.car.addr or nameOf(v) ~= S.car.name then
        return close("carro sumiu")
    end
    if not getPC() then return close("sem jogador") end
    if CONFIG.CLOSE_WHEN_PAUSED and gamePaused() then return close("jogo pausado") end
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        if ok and open then return close("menu aberto") end
    end
    if not S.testOpen then
        local pawn = getPlayer()
        if not pawn then return close("sem jogador") end
        local ppos, vpos = nil, nil
        pcall(function() ppos = pawn:K2_GetActorLocation() end)
        pcall(function() vpos = v:K2_GetActorLocation() end)
        if ppos and vpos and distance2D(ppos, vpos) > CONFIG.CLOSE_DISTANCE_M then
            return close("longe do carro")
        end
    end
end

---------------------------------------------------------------------------
-- Registro no menu F12 (preços data-driven)
---------------------------------------------------------------------------
local function priceLabels(values)
    local t = {}
    for _, v in ipairs(values) do t[v] = fmtMoney(v) .. " D" end
    return t
end

local function multLabels(values)
    local t = {}
    for _, v in ipairs(values) do t[v] = "x" .. T((tostring(v):gsub("%.", ",")), tostring(v)) end
    return t
end

local function confirmLabels(values)
    local t = {}
    for _, v in ipairs(values) do
        if v == 0 then t[v] = T("sempre", "always")
        else t[v] = string.format(T("acima de %s D", "above %s D"), fmtMoney(v)) end
    end
    return t
end

local function registerMenu()
    local bus = rawget(_G, "MFR")
    if type(bus) ~= "table" or type(bus.registerModule) ~= "function" then return false end
    S.enabled = setting("enabled", S.enabled ~= false) and true or false
    S.missions = setting("missions", CONFIG.ALLOW_IN_MISSIONS) and true or false
    CONFIG.ALLOW_IN_MISSIONS = S.missions

    local options = {
        {
            id = "missions", name = T("Permitir em missões/jobs", "Allow during missions/jobs"), kind = "bool",
            get = function() return S.missions end,
            set = function(v)
                S.missions = v and true or false
                CONFIG.ALLOW_IN_MISSIONS = S.missions
            end,
        },
    }

    local priceOpts = {
        { id = "price_exterior", name = T("Preço: pintura", "Price: paint"), key = "exterior",
          values = CONFIG.PRICE_OPTIONS.price_exterior, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_exterior) },
        { id = "price_livery", name = T("Preço: pintura especial", "Price: livery"), key = "livery",
          values = CONFIG.PRICE_OPTIONS.price_livery, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_livery) },
        { id = "price_interior", name = T("Preço: interior", "Price: interior"), key = "interior",
          values = CONFIG.PRICE_OPTIONS.price_interior, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_interior) },
        { id = "price_plate", name = T("Preço: placa", "Price: plate"), key = "plate",
          values = CONFIG.PRICE_OPTIONS.price_plate, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_plate) },
        { id = "price_roof", name = T("Preço: capota", "Price: roof"), key = "roof",
          values = CONFIG.PRICE_OPTIONS.price_roof, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_roof) },
        { id = "price_rim", name = T("Preço: aro", "Price: rims"), key = "rim",
          values = CONFIG.PRICE_OPTIONS.price_rim, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_rim) },
        { id = "price_tire", name = T("Preço: pneu", "Price: tires"), key = "tire",
          values = CONFIG.PRICE_OPTIONS.price_tire, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_tire) },
        { id = "price_part", name = T("Preço: peça (tirar/recolocar)", "Price: part (remove/refit)"), key = "part",
          values = CONFIG.PRICE_OPTIONS.price_part, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_part) },
        { id = "price_kit", name = T("Preço: kit", "Price: kit"), key = "kit",
          values = CONFIG.PRICE_OPTIONS.price_kit, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_kit) },
        { id = "price_accessory", name = T("Preço: acessório", "Price: accessory"), key = "accessory",
          values = CONFIG.PRICE_OPTIONS.price_accessory, labels = priceLabels(CONFIG.PRICE_OPTIONS.price_accessory) },
    }
    for _, opt in ipairs(priceOpts) do
        local key = opt.key
        options[#options + 1] = {
            id = opt.id, name = opt.name, kind = "choice",
            values = opt.values, labels = opt.labels,
            get = function() return CONFIG.PRICES[key] end,
            set = function(v)
                local n = tonumber(v)
                if n and n >= 0 then CONFIG.PRICES[key] = n end
            end,
        }
    end
    options[#options + 1] = {
        id = "engine_price_mult", name = T("Preço: motor", "Price: engine"), kind = "choice",
        values = CONFIG.PRICE_OPTIONS.engine_price_mult,
        labels = multLabels(CONFIG.PRICE_OPTIONS.engine_price_mult),
        get = function() return CONFIG.ENGINE_PRICE_MULT end,
        set = function(v)
            local n = tonumber(v)
            if n and n > 0 then CONFIG.ENGINE_PRICE_MULT = n end
        end,
    }
    options[#options + 1] = {
        id = "perf_price_mult", name = T("Preço: desempenho", "Price: performance"), kind = "choice",
        values = CONFIG.PRICE_OPTIONS.perf_price_mult,
        labels = multLabels(CONFIG.PRICE_OPTIONS.perf_price_mult),
        get = function() return CONFIG.PERF_PRICE_MULT end,
        set = function(v)
            local n = tonumber(v)
            if n and n > 0 then CONFIG.PERF_PRICE_MULT = n end
        end,
    }
    options[#options + 1] = {
        id = "confirm_above", name = T("Confirmar compra acima de", "Confirm purchases above"), kind = "choice",
        values = CONFIG.PRICE_OPTIONS.confirm_above,
        labels = confirmLabels(CONFIG.PRICE_OPTIONS.confirm_above),
        get = function() return CONFIG.CONFIRM_ABOVE end,
        set = function(v)
            local n = tonumber(v)
            if n and n >= 0 then CONFIG.CONFIRM_ABOVE = n end
        end,
    }

    CONFIG.NATIVE_SCREEN = setting("native_screen", CONFIG.NATIVE_SCREEN) == true
    options[#options + 1] = {
        id = "native_screen", name = T("Tela nativa", "Native screen"), kind = "bool",
        get = function() return CONFIG.NATIVE_SCREEN == true end,
        set = function(v)
            CONFIG.NATIVE_SCREEN = v == true
            if S.open then close("tela trocada no menu") end
        end,
    }
    options[#options + 1] = {
        id = "mobile", name = T("Oficina móvel (G em qualquer lugar)", "Mobile body shop (G anywhere)"), kind = "bool",
        get = function() return CONFIG.MOBILE == true end,
        set = function(v) CONFIG.MOBILE = v == true end,
    }
    options[#options + 1] = {
        id = "camera", name = T("Câmera cinematográfica ao abrir", "Cinematic camera on open"), kind = "bool",
        get = function() return CONFIG.CAMERA == true end,
        set = function(v)
            CONFIG.CAMERA = v == true
            if not CONFIG.CAMERA then cameraStop("desligada no menu") end
        end,
    }

    pcall(bus.registerModule, {
        id = "bodyshop",
        name = T("Oficina de carroceria (bodyshop)", "Body shop (customization)"),
        isEnabled = function() return S.enabled end,
        setEnabled = function(b)
            S.enabled = b and true or false
            if not S.enabled and S.open then close("desligado") end
        end,
        options = options,
    })
    return true
end

---------------------------------------------------------------------------
-- Recarga por dofile: devolve a prévia pendente, fecha confirmação e desmonta o widget antigo.
---------------------------------------------------------------------------
local function cleanupPrevious()
    local ui = mafiaUI()
    if ui and type(ui.IsConfirmOpen) == "function" and type(ui.CloseConfirm) == "function" then
        local ok, open = pcall(ui.IsConfirmOpen)
        if ok and open then pcall(ui.CloseConfirm, "recarga do bodyshop") end
    end
    if S.open then close("recarga") end
    cameraStop("recarga")
    clearPrompt("recarga")
    S.ui = {}
    S.tabs = nil
    S.pending = {}
    S.inlineConfirm = nil
    S.confirming = false
end
cleanupPrevious()

---------------------------------------------------------------------------
-- Teclas e loop (registrados uma vez; recarga preserva as teclas e troca o loop)
---------------------------------------------------------------------------
_G.MAFIABODYSHOP_DISPATCH = { key = function(name) try("tecla " .. tostring(name), onKey, name) end }

if not rawget(_G, "MAFIABODYSHOP_keysRegistered") then
    _G.MAFIABODYSHOP_keysRegistered = true
    local function bind(key, name)
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIABODYSHOP_DISPATCH")
                if type(d) == "table" and type(d.key) == "function" then d.key(name) end
            end)
        end)
    end
    bind(CONFIG.OPEN_KEY, "g")
    for name, key in pairs(CONFIG.KEYS) do bind(key, name) end
end

-- E da oficina: registro com flag própria. Uma sessão que já carregou a versão sem E tem
-- _G.MAFIABODYSHOP_keysRegistered=true e não registraria a tecla nova no dofile.
if not rawget(_G, "MAFIABODYSHOP_eRegistered") then
    _G.MAFIABODYSHOP_eRegistered = true
    RegisterKeyBind(Key.E, function()
        ExecuteInGameThread(function()
            local d = rawget(_G, "MAFIABODYSHOP_DISPATCH")
            if type(d) == "table" and type(d.key) == "function" then d.key("e") end
        end)
    end)
end

if rawget(_G, "MAFIABODYSHOP_spawnLoop") then pcall(CancelDelayedAction, _G.MAFIABODYSHOP_spawnLoop) end
_G.MAFIABODYSHOP_spawnGen = {}

if rawget(_G, "MAFIABODYSHOP_loop") then pcall(CancelDelayedAction, _G.MAFIABODYSHOP_loop) end
do
    local gen = {}
    _G.MAFIABODYSHOP_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.WATCH_MS, function()
        if _G.MAFIABODYSHOP_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        try("vigia", watch)
        try("oficina", shopWatch)
        return false
    end)
    _G.MAFIABODYSHOP_loop = handle
end

registerMenu()

---------------------------------------------------------------------------
-- API pública
-- IsOpen responde false DURANTE a confirmação: a MafiaUI.Confirm recusa abrir com outro modal
-- (uiModalOpen consulta MafiaBodyshop.IsOpen); o bodyshop continua aberto por baixo do diálogo.
---------------------------------------------------------------------------
_G.MafiaBodyshop = {
    Config = CONFIG,
    State = S,
    IsOpen = function() return S.open == true and S.confirming ~= true end,
    OpenFor = function(v, shop) return openFor(v, true, shop) end,
    OpenNearby = function() return openNearby() end,
    Close = function(reason) return close(reason or "API") end,
    Key = function(name) return try("Key", onKey, name) end,
    Rows = function()
        local rows = currentRows()
        local sel = S.sel[S.tab] or 1
        local out = {}
        for i, r in ipairs(rows) do
            out[i] = (i == sel and "> " or "  ") .. tostring(r.label)
                .. ((r.price and r.price > 0) and (" = " .. fmtMoney(r.price) .. " D") or "")
                .. (rowIsCurrent(r) and "  (atual)" or "")
        end
        return out
    end,

    -- Lógica pura para os testes (tests/bodyshop_logic.lua). Nada aqui toca UObject.
    _test = {
        composeUpgrade = PX.composeUpgrade, normalizePerf = PX.normalizePerf,
        normalizeRecord = normalizeRecord, partAllowed = PX.partAllowed, partLabel = PX.partLabel,
        perfLevelPrice = PX.perfLevelPrice,
        -- tela nativa (2026-11-29): textos da coluna da direita
        short = PX.short, enginePct = PX.enginePct, perfPct = PX.perfPct, int = PX.int,
        -- câmera com colisão (2026-11-28)
        camFrameDist = PX.camFrameDist, camSolve = PX.camSolve,
    },

    -- Visual completo para a garagem (MafiaGarage): a aba CARROS SALVOS é a garagem.
    --   CaptureLook(v) -> look | nil, motivo   (pintura, placa, capota, sujeira, motor, aro, pneu,
    --                                           kit, peças, acessórios, desempenho + model/modelClass)
    --   ApplyLook(v, look, spawned?) -> ok, motivo   (só carro do mesmo modelo)
    CaptureLook = function(v)
        local ok, look, why = pcall(PX.captureLook, v)
        if ok then return look, why end
        log("ERRO em CaptureLook: " .. tostring(look)); return nil, "falha ao ler o visual"
    end,
    ApplyLook = function(v, look, spawned)
        local ok, done, why = pcall(PX.applyLook, v, look, spawned)
        if ok then return done == true, why end
        log("ERRO em ApplyLook: " .. tostring(done)); return false, "falha ao aplicar o visual"
    end,

    -- Registro ANTIGO (bodyshop_saved.json, só leitura): importado uma vez pela garagem.
    LegacySaved = function() return PX.legacySaved() end,
    ListSaved = function()
        local out = {}
        for _, r in ipairs(S.saved) do
            out[#out + 1] = { id = r.id, name = r.name, model = r.model,
                              modelClass = r.modelClass, savedAt = r.savedAt }
        end
        return out
    end,
    ApplySavedCar = function(idOrRec, vehicle) return applySavedToCurrent(idOrRec, vehicle) end,
    SavedPath = function() return savePath() end,

    -- Oficinas cadastradas, no formato que o MafiaMapMarkers consome (id/name/desc/loc/rot).
    Shops = function()
        -- Módulo desligado no F12: não anuncia oficina que o prompt não vai atender.
        if S.enabled == false then return {} end
        local out = {}
        for _, s in ipairs(CONFIG.SHOPS) do
            if type(s) == "table" and type(s.loc) == "table" and s.loc.X then
                out[#out + 1] = {
                    id = "bodyshop_" .. tostring(s.id or "oficina"),
                    name = s.markerTitle or s.name or T("Oficina", "Body shop"),
                    desc = s.markerDesc or T("Oficina de carroceria. Personalize o carro.", "Body shop. Customize your car."),
                    loc = { X = s.loc.X, Y = s.loc.Y, Z = s.loc.Z },
                    rot = { Pitch = 0, Yaw = tonumber(s.markerYaw) or 0, Roll = 0 },
                }
            end
        end
        return out
    end,

    -- Guarda o carro na garagem do mod (MafiaGarage.Store; perto de uma garagem do mapa).
    StoreInNativeGarage = function(v) return StoreInNativeGarage(v) end,
}

try("ensureMafiaUI", ensureMafiaUI)

log("carregado. E na vaga da oficina; G = oficina móvel (F12). API em _G.MafiaBodyshop.")

