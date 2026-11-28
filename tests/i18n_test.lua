-- Teste de idioma dos textos dos mods (rodar pela ponte, canal do bundle):
--   python scripts/bridge.py -c u -f tests/i18n_test.lua
-- 1) cada main.lua de mods/lua compila (load sem executar), 2) MFR.lang segue o idioma do jogo,
-- 3) MFR.langOverride força pt/en e volta ao automático. Imprime PASS/FAIL por item.
local ROOT = ((os.getenv("MAFIA_MODDING_ROOT") or "E:/MafiaTOC-Modding"):gsub("\\", "/"))
local MODS = {
    "MafiaAI", "MafiaAllies", "MafiaAmbient", "MafiaBodyshop", "MafiaCarTheft", "MafiaCivilianCombat",
    "MafiaEconomy", "MafiaGarage", "MafiaInteriors", "MafiaJobs", "MafiaMapMarkers", "MafiaMenu",
    "MafiaPedestrians", "MafiaPolice", "MafiaTraffic", "MafiaUI", "MafiaVehicleDamage", "MafiaVoice",
    "MafiaWorld", "MafiaFreeRide",
}

local failures = 0
local function check(name, ok, detail)
    if not ok then failures = failures + 1 end
    print(string.format("%s %s%s", ok and "PASS" or "FAIL", name, detail and (" — " .. detail) or ""))
end

for _, mod in ipairs(MODS) do
    local path = ROOT .. "/mods/lua/" .. mod .. "/Scripts/main.lua"
    local f = io.open(path, "rb")
    if not f then
        check("compila " .. mod, false, "arquivo não encontrado")
    else
        local src = f:read("a")
        f:close()
        local fn, err = load(src, "@" .. path)
        check("compila " .. mod, fn ~= nil, err)
        local helper = mod == "MafiaFreeRide" or src:find("local T\r?\ndo", 1) ~= nil
        check("helper T em " .. mod, helper)
    end
end

local MFR = rawget(_G, "MFR")
if type(MFR) ~= "table" or type(MFR.lang) ~= "function" then
    check("MFR.lang existe", false, "rode no estado do bundle MafiaFreeRide")
else
    local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
    local game = lib and lib:IsValid() and lib:GetCurrentLanguage():ToString() or "?"
    local expected = game:lower():match("^pt") and "pt" or "en"
    MFR.langOverride = nil
    check("MFR.lang segue o jogo", MFR.lang() == expected, "jogo=" .. game .. " mods=" .. MFR.lang())
    MFR.langOverride = "pt"
    check("override pt", MFR.lang() == "pt")
    MFR.langOverride = "en"
    check("override en", MFR.lang() == "en")
    MFR.langOverride = nil
    check("volta ao automático", MFR.lang() == expected)
end

print(failures == 0 and "RESULTADO: PASS" or ("RESULTADO: FAIL (" .. failures .. ")"))
