# MafiaFood: live probes (2026-11-29, channel y, NeroWorld Free Ride, build 24975580)

All results below were read live through `scripts/bridge.py -c y`. No crash. Player was not moved.

## Gotcha found on the bridge

A function stored in `_G` and defined in an earlier bridge command keeps the `print` of that
earlier command: its output is lost. Pass `print` in as a parameter (`FOODY_scan(path, max, print)`).

## 1. Native map icons (`PauseMenuMapTabController.MapIconsCache`)

```lua
local ctrl = FindAllOf('PauseMenuMapTabController')[1]   -- one-shot only
local c = ctrl.MapIconsCache                              -- 134 entries this session
-- per entry d: d:GetIconIDStr():ToString(), d.IconTitle:ToString(), d.IconCategory,
--              d.SubIconType:ToString(), d.XPosition, d.YPosition, d.IconDescription:ToString()
```

Breakdown: 9 Photograph, 8 Saints' Card, 30 Newspaper, 31 Trinacria, 3 Mystery Fox (cat 5,
collectibles); 7 Refueling Station (cat 5); locations (cat 6/7/8); player places (cat 4);
districts (cat 11); races (cat 9/10); plus 9 `None` entries that are our own mods' markers
(MafiaMapMarkers/events, stale X/Y 4092,5461).

Food/drink-relevant native icons (no grocery, market, tavern or stall icon exists natively):

| ID | Title | Cat | mapX,mapY | approx world X,Y (inverse affine) |
|----|-------|-----|-----------|-----------------------------------|
| bar | Bar Caffè Ginevra | 7 | 3486,7357 | -57257, 153717 (Porto Almaro) |
| The_Fence | Pasquale’s Store | 4 | 4090,4064 | 9847, -123842 |
| The_Fence_-_South | Pasquale’s Gas Station | 4 | 2727,6545 | -118031, 80956 |
| Townhall | San Celeste Town Hall | 7 | 3917,4833 | -8544, -59177 |
| SanCeleste | SAN CELESTE (label) | 6 | 3973,4873 | -3966, -55504 |
| San_Celeste | San Celeste (district) | 11 | 3831,5064 | -16967, -39914 |
| brothel | Bordello | 7 | 4137,4923 | 9763, -50466 |
| Porto | PORTO ALMARO | 6 | 3542,7318 | -34581, 140803 |
| customs | Royal Customs | 7 | 3666,7278 | -41552, 147846 |
| Tonnara | Fratelli Galante Tonnara | 7 | 2059,6172 | (not computed) |

Other location icons: abandonedfarm, BanditCamp, castle, cistrusfarm, Mine, Quarry, ruins_temple,
Tannery (Fiumansa), Villa (Villa Ludovici), warehouse (Galante Warehouse), Ruins, olive_farm
(Marco Farm), fichera_farm, collezolfo_factory, Vineyard (Villa Torrisi), Apartment (Enzo's).

Inverse of the MafiaMapMarkers affine (a=0.011706, b=0.000654, k=a²+b²):
`dx=mapX-4055.72; dy=mapY-5520.14; x=(a*dx-b*dy)/k; y=(b*dx+a*dy)/k`.
Sanity check: player at world (-9774,-48393) maps to (3910,4960), next to the Town Hall icon.
Galante Bar door (-46369,142054) maps to (3606,7213), i.e. Porto Almaro, about 1.5 km
(map units) from the "Bar Caffè Ginevra" icon: they are different places.

## 2. World positions

Player position: (-9774,-48393,16297) then (-9933,-48053,16301), on foot, San Celeste center.

```lua
-- LoadAsset full object path, then engine iteration
local cls = LoadAsset('/Game/Nero/Environment/Props/Generic/StreetProps/MarketStalls_01/BP_MarketStalls_01_FruitSeller_01_a.BP_MarketStalls_01_FruitSeller_01_a_C')
local arr = {}; UEHelpers.GetGameplayStatics():GetAllActorsOfClass(UEHelpers.GetWorld(), cls, arr)
```

- `BP_MarketStalls_01_{Baker,Butcher,FruitSeller_01,FruitSeller_02,Vegetables,Wine,Night,Urchins,Pots}_01_a`:
  all load, **0 actors** in the world (standing in San Celeste). Stalls are probably baked into
  packed level instances / ISM, not live BP actors. `BP_TableMarket_02_a`: 0.
- World-interaction smart objects (base `/Script/Nero.NeroBaseAnimSequenceWiActor`, 85 loaded
  around the player, so they stream in near the player only):

| Name | World X,Y,Z | Source | Confidence |
|------|-------------|--------|------------|
| Market vendor + customer (BP_WISOStandTalkingVendorCustomerMix) | -9674, -46961, 16188 | live actor | high (a vendor stands here) |
| Market browse-wares table (BP_WISOStandBrowseWaresTable) | -6390, -42804, 16125 | live actor | high (a market table) |
| Cook cutting vegetables (BP_WISOStandCookCutVeg) | present, position not read | live actor | low |
| Galante Bar door | -46369, 142054 | MafiaInteriors (verified 2026-11-27) | high |
| Bar Caffè Ginevra | ~ -57257, 153717 | map icon, inverse affine | medium (±few m, Z unknown) |
| Pasquale’s Store | ~ 9847, -123842 | map icon, inverse affine | medium |
| San Celeste Town Hall (square) | ~ -8544, -59177 | map icon, inverse affine | medium |
| Player at probe time | -9933, -48053, 16301 | live | high |

Other asset classes that exist (not probed): `BP_WISOVendorCalling`, `BP_WISOStandBrowseWaresStall`
(both 0 near the player), `BP_Spawner_Char_Main_ParadeShopkeeper`, food props under
`/Game/Nero/Environment/Props/Generic/Food/` (Arancini, Bread, Apple, Orange, Ham...),
`BP_CartLarge_01_b_BarrelsDrinks_01_a`.

## 3. Drunk / heal visuals

```lua
local c  = LoadAsset('/Game/Nero/Camera/Modifiers/BP_CameraModifier_Drunk.BP_CameraModifier_Drunk_C')
local cm = UEHelpers.GetPlayerController().PlayerCameraManager      -- BP_NeroCameraManager_C
local m  = cm:AddNewCameraModifier(c)    -- returns BP_CameraModifier_Drunk_C instance
-- ... later
cm:RemoveCameraModifier(m)
```

- Class has no own variables; only overrides `BlueprintModifyPostProcess`. Alpha 0 on the add
  call, 1.0 on the next command (AlphaInTime 0, AlphaOutTime 5).
- Effect verified through `cm.PostProcessBlendCache[i].WeightedBlendables.Array`: with the
  modifier on, a new entry `MI_PP_Drunk@1.00` appears; after `RemoveCameraModifier` it is gone.
  Not verified on screen (game window was behind the terminal).
- `BP_CameraModifier_Heal_C`: same flow; own var `BloomIntensity=2.0`; adds
  `mi_vfx_pp_onscreen_heal@1.00`; removed cleanly.
- `/Game/Nero/Materials/Master/PostProcess/MI_PP_Drunk.MI_PP_Drunk` loads
  (MaterialInstanceConstant). Not injected by hand: the drunk modifier already does it.
- `ExecuteInGameThreadWithDelay(10000, remove)` safety net worked.
- Baseline modifiers: HorseBoost, Suppressed, CameraAnimation, SicilianMode, Shake.

## 4. Heal API

```lua
local lib = LoadAsset('/Game/Nero/Core/Abilities/BPFL_AbilityUtility.BPFL_AbilityUtility_C'):GetCDO()
local p = UEHelpers.GetPlayer(); local h = p.NeroHealthComponent
h:GetHealth(), h:GetMaxHealth()         -- 12.0, 15.0
lib:ApplyGenericHealingToActor(p, 2.0, p) -- (Target, HealAmount double, __WorldContext); returns nil
h:GetHealth()                            -- 14.0
```

Params (reflection): Target, HealAmount:Double, __WorldContext. `SetActorHealth(Target,
NewHealth:Double, TriggerDamageReactions:Bool, __WorldContext)` also exists (not called).

## 5. Drunk driving

`/Script/H13Vehicles.H13Vehicle:SetDrunkDriverMode(bool bEnable)` exists (live function object;
SDK `AH13Vehicle`). Related tuning: `UH13VehicleInputHandlerCar.DrunkSteeringRate` etc. @0x554..,
`UH13VehicleDriveWheeledICE.ShiftDelayDrunk` @0x4DC. Not called: player was on foot.
