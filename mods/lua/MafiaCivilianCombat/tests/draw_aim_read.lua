-- Lê _G.MCC_DRAW_TEST (tests/draw_aim_test.lua), restaura a câmera do jogador e limpa o estado.
-- Rodar ~2 s depois, ainda com a trava do jogador.
local T = rawget(_G, 'MCC_DRAW_TEST')
local p = UEHelpers.GetPlayer()
if not T then print('sem MCC_DRAW_TEST (rode draw_aim_test primeiro)') return end
print('target=' .. tostring(T.target) .. ' ret=' .. tostring(T.ret) .. ' why=' .. tostring(T.why))
if T.post then
    print('post tags=' .. table.concat(T.post.tags or {}, '|'))
    print('post montage=' .. tostring(T.post.montage) .. ' animMode=' .. tostring(T.post.animMode))
else
    print('sem post (o callback de 1,5 s ainda não rodou?)')
end
if valid(p) and valid(p.Controller) and T.rot then
    pcall(function() p.Controller:SetControlRotation(T.rot) end)
end
_G.MCC_DRAW_TEST = nil
print('câmera restaurada')
