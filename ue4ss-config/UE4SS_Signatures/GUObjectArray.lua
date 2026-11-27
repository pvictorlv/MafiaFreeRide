-- GUObjectArray @ 0x14B03F1F0 (lea rcx, GUObjectArray)
-- Assinatura numa instrução RIP-relative que referencia a global (disp32 em +3, instrução de 7 bytes).
function Register()
    return "48 8D 0D ?? ?? ?? ?? 48 89 FA E8 ?? ?? ?? ?? 8B 6F 10"
end

function OnMatchFound(MatchAddress)
    return MatchAddress + 7 + DerefToInt32(MatchAddress + 3)
end
