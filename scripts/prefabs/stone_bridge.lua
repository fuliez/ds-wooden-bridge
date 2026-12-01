local BridgePrefabCommon = require("bridge_prefab_common")

local assets =
{
    Asset("ANIM", "anim/stone_bridge.zip"),
    Asset("ATLAS", "images/inventoryimages/stone_bridge.xml"),
    Asset("IMAGE", "images/inventoryimages/stone_bridge.tex"),
    Asset("ATLAS", "images/minimap/stone_bridge_map.xml"),
    Asset("IMAGE", "images/minimap/stone_bridge_map.tex"),
}

local prefabs =
{
    "collapse_big",
    "collapse_small",
    "cutstone",
    "rope",
}

local SPEC =
{
    prefab_name = "stone_bridge",
    material = "stone",
    bank = "stone_bridge",
    build = "stone_bridge",
    minimap_icon = "stone_bridge_map.tex",
    build_sound = "dontstarve/common/place_structure_stone",
    destroy_sound = "dontstarve/common/destroy_stone",
    work_left = 6,
    flash_r = 0.22,
    flash_g = 0.24,
    flash_b = 0.28,
}

return Prefab("common/objects/stone_bridge", BridgePrefabCommon.MakeBridgeFn(SPEC), assets, prefabs),
       Prefab("common/stone_bridge_placer", BridgePrefabCommon.MakePlacerFn(SPEC), assets)
