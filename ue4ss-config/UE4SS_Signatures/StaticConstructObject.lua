-- StaticConstructObject_Internal(const FStaticConstructObjectParameters&) @ 0x143346A40
-- Endereço encontrado por scripts/re (build Steam 24975580). Assinatura no início da função.
function Register()
    return "41 57 41 56 41 55 41 54 56 57 55 53 48 81 EC C8 02 00 00 48 89 CB"
end

function OnMatchFound(MatchAddress)
    return MatchAddress
end
