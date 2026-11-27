-- FUObjectHashTables singleton @ 0x14B03EF80 (instance, not Get()).
-- Anchor: ShrinkUObjectHashTables() @ 0x1441F2320 (console command "ShrinkUObjectHashTables"):
--   call FUObjectHashTables::Get(); cmp byte [..],0; jne; lea rsi, [Singleton]; mov rcx, rsi;
--   call [EnterCriticalSection]  (the CriticalSection is the first member of the tables).
-- Why the instance: Get() @ 0x1442B79C0 only runs the thread-safe static init; Clang dropped its
-- return value (the fast path returns with eax = guard epoch), so calling it gives garbage.
-- UE4SS's SetupGetAddress takes a non-executable address as the singleton itself (VirtualQuery).
function Register()
    return "56 48 83 EC 20 E8 ?? ?? ?? ?? 80 3D ?? ?? ?? ?? 00 75 24 48 8D 35 ?? ?? ?? ?? 48 89 F1 FF 15"
end

function OnMatchFound(MatchAddress)
    -- lea rsi, [rip+disp32] at +0x13: disp32 at +0x16, instruction ends at +0x1A
    return MatchAddress + 0x1A + DerefToInt32(MatchAddress + 0x16)
end
