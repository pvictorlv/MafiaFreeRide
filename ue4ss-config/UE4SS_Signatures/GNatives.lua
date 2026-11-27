-- GNatives @ 0x14B03D750 (lea rsi, GNatives dentro de ProcessInternal @ 0x144175800;
-- usado como GNatives[*Code++]).
function Register()
    return "48 8D 35 ?? ?? ?? ?? 48 8D 1D ?? ?? ?? ?? 4C 8D 35 ?? ?? ?? ?? 0F 57 F6"
end

function OnMatchFound(MatchAddress)
    return MatchAddress + 7 + DerefToInt32(MatchAddress + 3)
end
