-- carrega o MafiaEconomy do fonte no estado real (canal w). _G.MAFIAECO_NO_GARAGE evita mexer no MafiaGarage em teste.
_G.MAFIAECO_NO_GARAGE = true
local ok, err = pcall(dofile, 'E:/MafiaTOC-Modding/mods/lua/MafiaEconomy/Scripts/main.lua')
print('dofile', ok, err)
local M = rawget(_G, 'MafiaEconomy')
print('API', M and 'ok', M and M.GetMoney())
print('menu', _G.MFR.modules.economy and 'registrado')
