-- FString FName::ToString() const @ 0x1431FE000 (Clang; inline do FNamePool @ 0x14AF52540)
-- Endereço encontrado por scripts/re (build Steam 24975580). Assinatura no início da função.
function Register()
    return "41 57 41 56 56 57 55 53 48 83 EC 28 48 89 D6 83 79 04 00"
end

function OnMatchFound(MatchAddress)
    return MatchAddress
end
