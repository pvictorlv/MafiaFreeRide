-- UGameEngine::Tick(float, bool) @ 0x143816D00 = vtable[95] de GameEngine
-- (slot 95 do Engine é o stub PURE_VIRTUAL que referencia "UEngine::Tick").
function Register()
    return "41 57 41 56 41 55 41 54 56 57 55 53 48 81 EC D8 00 00 00 0F 29 B4 24 C0 00 00 00 44 89 C3 0F 28 F1"
end

function OnMatchFound(MatchAddress)
    return MatchAddress
end
