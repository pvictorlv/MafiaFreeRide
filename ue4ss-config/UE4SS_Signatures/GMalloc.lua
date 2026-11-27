-- GMalloc @ 0x14AF46038 (mov rcx, GMalloc)
-- Assinatura numa instrução RIP-relative que referencia a global (disp32 em +3, instrução de 7 bytes).
function Register()
    return "48 8B 0D ?? ?? ?? ?? 48 85 C9 74 40 48 8B 11 4C 8B 4A 50 48 8D 15 ?? ?? ?? ?? 49 39 D1 75 41"
end

function OnMatchFound(MatchAddress)
    return MatchAddress + 7 + DerefToInt32(MatchAddress + 3)
end
