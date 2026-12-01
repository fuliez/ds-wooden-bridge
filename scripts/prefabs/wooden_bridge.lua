local BridgePrefabCommon = require("bridge_prefab_common")

local assets =
{
    Asset("ANIM", "anim/wooden_bridge.zip"),
    Asset("ATLAS", "images/inventoryimages/wooden_bridge.xml"),
    Asset("IMAGE", "images/inventoryimages/wooden_bridge.tex"),
    Asset("ATLAS", "images/minimap/wooden_bridge_map.xml"),
    Asset("IMAGE", "images/minimap/wooden_bridge_map.tex"),
}

local prefabs =
{
    "collapse_big",
    "collapse_small",
    "boards",
    "rope",
    "cutstone",
}

local SPEC =
{
    prefab_name = "wooden_bridge",
    material = "wood",
    bank = "wooden_bridge",
    build = "wooden_bridge",
    minimap_icon = "wooden_bridge_map.tex",
    build_sound = "dontstarve/common/place_structure_wood",
    destroy_sound = "dontstarve/common/destroy_wood",
    work_left = 4,
    flash_r = 0.25,
    flash_g = 0.20,
    flash_b = 0.15,
}

return Prefab("common/objects/wooden_bridge", BridgePrefabCommon.MakeBridgeFn(SPEC), assets, prefabs),
       Prefab("common/wooden_bridge_placer", BridgePrefabCommon.MakePlacerFn(SPEC), assets)
