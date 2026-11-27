-- FName::FName(const WIDECHAR*, EFindName) @ 0x143230AF0
-- Endereço encontrado por scripts/re (build Steam 24975580). Assinatura no início da função.
function Register()
    return "41 57 41 56 56 57 53 48 81 EC 40 04 00 00 48 89 CE 48 8B 05 ?? ?? ?? ?? 48 31 E0 48 89 84 24 38 04 00 00 B1 01"
end

function OnMatchFound(MatchAddress)
    return MatchAddress
end
