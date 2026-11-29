-- ============================================================================
-- 跨水木桥 (Wooden Bridge)
-- 适用于《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特，API Version 6）
-- ============================================================================

PrefabFiles =
{
    "wooden_bridge",
}

Assets =
{
    Asset("ANIM", "anim/wooden_bridge.zip"),
    Asset("ATLAS", "images/inventoryimages/wooden_bridge.xml"),
    Asset("IMAGE", "images/inventoryimages/wooden_bridge.tex"),
    Asset("ATLAS", "images/minimap/wooden_bridge_map.xml"),
    Asset("IMAGE", "images/minimap/wooden_bridge_map.tex"),
}

AddMinimapAtlas("images/minimap/wooden_bridge_map.xml")

local GLOBAL = GLOBAL
local STRINGS = GLOBAL.STRINGS
local RECIPETABS = GLOBAL.RECIPETABS
local TECH = GLOBAL.TECH
local Ingredient = GLOBAL.Ingredient
local Vector3 = GLOBAL.Vector3
local GROUND = GLOBAL.GROUND
local ACTIONS = GLOBAL.ACTIONS

local BridgeManager = GLOBAL.require("bridge_manager")

-- ============================================================================
-- 1. 读取配置项并同步至 BridgeManager
-- ============================================================================

local MAX_WATER_SPAN = GetModConfigData("max_water_span")
if type(MAX_WATER_SPAN) ~= "number" then
    MAX_WATER_SPAN = 16
end

local BRIDGE_SPEED_MULT = GetModConfigData("bridge_speed_mult")
if BRIDGE_SPEED_MULT == nil then
    BRIDGE_SPEED_MULT = "road"
end

local MONSTER_CROSSING = GetModConfigData("monster_crossing")
if MONSTER_CROSSING == nil then
    MONSTER_CROSSING = true
end

local TECH_LEVEL_CFG = GetModConfigData("tech_level") or "science_two"
local RECIPE_COST_CFG = GetModConfigData("recipe_cost") or "standard"

BridgeManager.max_water_span = MAX_WATER_SPAN
BridgeManager.speed_mult = BRIDGE_SPEED_MULT
BridgeManager.monster_crossing = MONSTER_CROSSING

-- ============================================================================
-- 2. 中文本地化文案与人物检视台词
-- ============================================================================

STRINGS.NAMES.WOODEN_BRIDGE = "木桥"
STRINGS.RECIPE_DESC.WOODEN_BRIDGE = "横跨狭窄水面，连通两岸陆地。"

if STRINGS.CHARACTERS then
    if STRINGS.CHARACTERS.GENERIC and STRINGS.CHARACTERS.GENERIC.DESCRIBE then
        STRINGS.CHARACTERS.GENERIC.DESCRIBE.WOODEN_BRIDGE = "结构扎实的木桥，再也不用绕远路过河了。"
    end
    if STRINGS.CHARACTERS.WILLOW and STRINGS.CHARACTERS.WILLOW.DESCRIBE then
        STRINGS.CHARACTERS.WILLOW.DESCRIBE.WOODEN_BRIDGE = "居然烧不着？好吧，至少不用游过去了。"
    end
    if STRINGS.CHARACTERS.WOLFGANG and STRINGS.CHARACTERS.WOLFGANG.DESCRIBE then
        STRINGS.CHARACTERS.WOLFGANG.DESCRIBE.WOODEN_BRIDGE = "结实的木板桥，撑得住沃尔夫冈！"
    end
    if STRINGS.CHARACTERS.WENDY and STRINGS.CHARACTERS.WENDY.DESCRIBE then
        STRINGS.CHARACTERS.WENDY.DESCRIBE.WOODEN_BRIDGE = "跨越暗流的一道短暂羁绊。"
    end
    if STRINGS.CHARACTERS.WX78 and STRINGS.CHARACTERS.WX78.DESCRIBE then
        STRINGS.CHARACTERS.WX78.DESCRIBE.WOODEN_BRIDGE = "高效规避水体短路的陆路延伸模块。"
    end
    if STRINGS.CHARACTERS.WICKERBOTTOM and STRINGS.CHARACTERS.WICKERBOTTOM.DESCRIBE then
        STRINGS.CHARACTERS.WICKERBOTTOM.DESCRIBE.WOODEN_BRIDGE = "简单而可靠的简支木梁桥，大幅缩短了通行路径。"
    end
    if STRINGS.CHARACTERS.WOODIE and STRINGS.CHARACTERS.WOODIE.DESCRIBE then
        STRINGS.CHARACTERS.WOODIE.DESCRIBE.WOODEN_BRIDGE = "上好的木材用在了正地方，对吧露西？"
    end
    if STRINGS.CHARACTERS.WAXWELL and STRINGS.CHARACTERS.WAXWELL.DESCRIBE then
        STRINGS.CHARACTERS.WAXWELL.DESCRIBE.WOODEN_BRIDGE = "总算让这片荒野有了几分体面的秩序。"
    end
end

-- ============================================================================
-- 3. 注册「建筑」栏配方（自动适配本体/巨人国与海难/哈姆雷特参数差异）
-- ============================================================================

local function ResolveTechLevel(cfg)
    if cfg == "none" then
        return TECH.NONE
    elseif cfg == "science_one" then
        return TECH.SCIENCE_ONE
    end
    return TECH.SCIENCE_TWO
end

local function ResolveIngredients(cfg)
    if cfg == "light" then
        return { Ingredient("boards", 2), Ingredient("rope", 1) }
    elseif cfg == "heavy" then
        return { Ingredient("boards", 6), Ingredient("rope", 2), Ingredient("cutstone", 2) }
    end
    return { Ingredient("boards", 4), Ingredient("rope", 2) }
end

local bridge_ingredients = ResolveIngredients(RECIPE_COST_CFG)
local bridge_tech = ResolveTechLevel(TECH_LEVEL_CFG)
local inv_atlas = GLOBAL.resolvefilepath("images/inventoryimages/wooden_bridge.xml")

local bridge_recipe = nil
local recipe_game_type = GLOBAL.rawget(GLOBAL, "RECIPE_GAME_TYPE")
if recipe_game_type ~= nil then
    -- 海难 / 哈姆雷特（含勾选了兼容海难/哈姆雷特的巨人国存档）：第 5 参数为 game_type，第 6 参数为 placer
    bridge_recipe = GLOBAL.Recipe(
        "wooden_bridge",
        bridge_ingredients,
        RECIPETABS.TOWN,
        bridge_tech,
        recipe_game_type.COMMON,
        "wooden_bridge_placer",
        1.0
    )
    bridge_recipe.distance = 2.2
else
    -- 纯本体 / 纯巨人国存档：第 5 参数直接为 placer
    bridge_recipe = GLOBAL.Recipe(
        "wooden_bridge",
        bridge_ingredients,
        RECIPETABS.TOWN,
        bridge_tech,
        "wooden_bridge_placer",
        1.0
    )
    bridge_recipe.distance = 2.2
end

bridge_recipe.atlas = inv_atlas
bridge_recipe.image = "wooden_bridge.tex"

local common_recipes = GLOBAL.rawget(GLOBAL, "Common_Recipes")
if type(common_recipes) == "table" and common_recipes["wooden_bridge"] then
    common_recipes["wooden_bridge"].atlas = inv_atlas
    common_recipes["wooden_bridge"].image = "wooden_bridge.tex"
    common_recipes["wooden_bridge"].distance = 2.2
end

-- ============================================================================
-- 4. Hook Builder：放行跨水建造判定，引导玩家走到近岸桥头动工并将桥精准落位河心
-- ============================================================================

AddComponentPostInit("builder", function(self)
    local function wrap_can_build_at_point(old_fn)
        return function(bself, pt, recipe, ...)
            if recipe and recipe.name == "wooden_bridge" and pt then
                local ppos = bself.inst and bself.inst:GetPosition() or nil
                local span = BridgeManager.SolveSpan(pt.x, pt.z, ppos)
                return span ~= nil and span.valid == true
            end
            return old_fn(bself, pt, recipe, ...)
        end
    end

    local function wrap_make_recipe(old_fn)
        return function(bself, recipe, pt, rot, ...)
            if recipe and recipe.name == "wooden_bridge" and not bself._wb_in_make_recipe then
                local ppos = bself.inst and bself.inst:GetPosition() or nil
                local span = BridgeManager.last_placer_span
                if not span or not span.valid then
                    local check_pt = pt or ppos
                    if check_pt then
                        span = BridgeManager.SolveSpan(check_pt.x, check_pt.z, ppos)
                    end
                end
                if not span or not span.valid then
                    return false
                end
                bself._wb_pending_span = span
                local stand_pt = Vector3(span.build_x, 0, span.build_z)
                bself._wb_in_make_recipe = true
                local ok, res = GLOBAL.pcall(old_fn, bself, recipe, stand_pt, span.angle, ...)
                bself._wb_in_make_recipe = nil
                if not ok then
                    GLOBAL.error(res)
                end
                return res
            end
            return old_fn(bself, recipe, pt, rot, ...)
        end
    end

    -- 1. 原型级一次性包装
    local mt = GLOBAL.getmetatable(self)
    local proto = mt and mt.__index
    if type(proto) == "table" and not proto._wb_builder_hooked then
        proto._wb_builder_hooked = true

        proto.CanBuildAtPoint = wrap_can_build_at_point(proto.CanBuildAtPoint)
        proto.MakeRecipe = wrap_make_recipe(proto.MakeRecipe)

        local old_do_build = proto.DoBuild
        proto.DoBuild = function(bself, recname, pt, rotation, ...)
            if recname == "wooden_bridge" then
                local span = bself._wb_pending_span
                bself._wb_pending_span = nil
                if (not span or not span.valid) and pt then
                    local ppos = bself.inst and bself.inst:GetPosition() or nil
                    span = BridgeManager.SolveSpan(pt.x, pt.z, ppos)
                end

                local function on_build_structure(inst, data)
                    if data and data.item and data.item.prefab == "wooden_bridge" and span and data.item.ConfigureSpan then
                        data.item:ConfigureSpan(span)
                    end
                end

                if bself.inst then
                    bself.inst:ListenForEvent("buildstructure", on_build_structure)
                end
                local ok, r1, r2 = GLOBAL.pcall(old_do_build, bself, recname, pt, rotation, ...)
                if bself.inst then
                    bself.inst:RemoveEventCallback("buildstructure", on_build_structure)
                end
                if not ok then
                    GLOBAL.error(r1)
                end
                return r1, r2
            end
            return old_do_build(bself, recname, pt, rotation, ...)
        end
    end

    -- 2. 若几何布局等工坊 Mod 先于本 Mod 在实例层直接赋了 self.CanBuildAtPoint / self.MakeRecipe，同步包裹实例方法
    if GLOBAL.rawget(self, "CanBuildAtPoint") ~= nil and not self._wb_inst_cbap_wrapped then
        self._wb_inst_cbap_wrapped = true
        self.CanBuildAtPoint = wrap_can_build_at_point(self.CanBuildAtPoint)
    end
    if GLOBAL.rawget(self, "MakeRecipe") ~= nil and not self._wb_inst_mr_wrapped then
        self._wb_inst_mr_wrapped = true
        self.MakeRecipe = wrap_make_recipe(self.MakeRecipe)
    end
end)

-- ============================================================================
-- 5. Hook EntityScript:GetCurrentTileType
--    赋予桥面原版木板脚步声、GetIsOnWater()==false 以及桥面掉落物防沉海/防进云层保护
-- ============================================================================

local EntityScript = GLOBAL.EntityScript
if EntityScript and EntityScript.GetCurrentTileType and not EntityScript._wb_tiletype_hooked then
    EntityScript._wb_tiletype_hooked = true
    local old_get_current_tile_type = EntityScript.GetCurrentTileType

    EntityScript.GetCurrentTileType = function(self, x, y, z)
        local tile, tileinfo = old_get_current_tile_type(self, x, y, z)
        if GLOBAL.next(BridgeManager.active_bridges) == nil then
            return tile, tileinfo
        end

        local world = GLOBAL.GetWorld()
        local is_water_or_void = (tile == nil)
            or (tile == GROUND.IMPASSABLE)
            or (world and world.Map and world.Map.IsWater and world.Map:IsWater(tile))

        if is_water_or_void then
            local px, pz = x, z
            if (px == nil or pz == nil) and self.Transform then
                local wx, _, wz = self.Transform:GetWorldPosition()
                px, pz = wx, wz
            end
            if px and pz and BridgeManager.GetBridgeAtPoint(px, pz, 0.25, BridgeManager.DECK_VISUAL_HALF_WIDTH, false) then
                return GROUND.WOODFLOOR, GLOBAL.GetTileInfo(GROUND.WOODFLOOR)
            end
        end

        return tile, tileinfo
    end
end

-- ============================================================================
-- 6. Hook LocoMotor：局部海岸墙放行、桥面移速加成、跨河路点引导与岸上拆桥距离适配
-- ============================================================================

AddComponentPostInit("locomotor", function(self)
    local mt = GLOBAL.getmetatable(self)
    local proto = mt and mt.__index
    if type(proto) ~= "table" or proto._wb_locomotor_hooked then
        return
    end
    proto._wb_locomotor_hooked = true

    local old_on_update = proto.OnUpdate
    proto.OnUpdate = function(lself, dt, ...)
        BridgeManager.UpdateEntityBridgeState(lself.inst)
        return old_on_update(lself, dt, ...)
    end

    local old_update_ground_speed = proto.UpdateGroundSpeedMultiplier
    if old_update_ground_speed then
        proto.UpdateGroundSpeedMultiplier = function(lself, ...)
            old_update_ground_speed(lself, ...)
            if BridgeManager.speed_mult ~= 1.0
                and not lself.wasoncreep
                and GLOBAL.next(BridgeManager.awake_bridges) ~= nil
                and lself.inst
                and lself.inst.Transform
                and (not lself.GetFasterOnRoad or lself:GetFasterOnRoad())
            then
                local x, _, z = lself.inst.Transform:GetWorldPosition()
                if BridgeManager.GetBridgeAtPoint(x, z, 0.20, BridgeManager.DECK_VISUAL_HALF_WIDTH, true) then
                    local mult = BridgeManager.ResolveSpeedMultiplier(lself.fastmultiplier)
                    if mult > (lself.groundspeedmultiplier or 1.0) then
                        lself.groundspeedmultiplier = mult
                    end
                end
            end
        end
    end

    local old_find_path = proto.FindPath
    if old_find_path then
        proto.FindPath = function(lself, ...)
            if lself.dest and lself.dest:IsValid() and lself.inst and lself.inst.Transform and GLOBAL.next(BridgeManager.active_bridges) ~= nil then
                local x0, y0, z0 = lself.inst.Transform:GetWorldPosition()
                local x1, y1, z1 = lself.dest:GetPoint()
                local steps = BridgeManager.TryBuildBridgePath(lself.inst, Vector3(x0, y0 or 0, z0), Vector3(x1, y1 or 0, z1))
                if steps then
                    lself:KillPathSearch()
                    lself.path = {
                        steps = steps,
                        currentstep = 2,
                    }
                    return
                end
            end
            return old_find_path(lself, ...)
        end
    end

    local old_go_to_entity = proto.GoToEntity
    if old_go_to_entity then
        proto.GoToEntity = function(lself, target, bufferedaction, run, ...)
            if target and target:HasTag("wooden_bridge") and bufferedaction and bufferedaction.action == ACTIONS.HAMMER then
                local b = BridgeManager.active_bridges[target]
                if b then
                    bufferedaction.distance = math.max(bufferedaction.distance or 2.0, b.half_len + 0.85)
                end
            end
            return old_go_to_entity(lself, target, bufferedaction, run, ...)
        end
    end
end)

-- ============================================================================
-- 7. Hook PlayerActionPicker：
--    - 平时左键点击桥面走位/丢物品等同点击普通地面；
--    - 按住强制检视键(Alt)或手持锤子/分解法杖时精准选中整座木桥；
--    - 桥面覆盖的 IMPASSABLE 区域放行地面点击交互（如鼠标丢弃物品）。
-- ============================================================================

local function ResolveBridgeTarget(picker, target_ent, right)
    if not target_ent then
        return nil
    end
    local root = target_ent._wb_root or (target_ent:HasTag("wooden_bridge") and target_ent or nil)
    if not root or not root:IsValid() then
        return target_ent
    end

    -- 强制检视 (Alt) 时允许查看木桥
    if picker.ShouldForceInspect and picker:ShouldForceInspect() then
        return root
    end

    local inv = picker.inst and picker.inst.components.inventory
    local active_item = inv and inv:GetActiveItem() or nil
    local equip_hand = inv and inv:GetEquippedItem(GLOBAL.EQUIPSLOTS.HANDS) or nil

    -- 手持或装备锤子 / 绿色分解法杖时选中木桥本体执行敲毁或分解
    local function can_act_on_bridge(item)
        if not item or not item:IsValid() then
            return false
        end
        if item.components.tool and item.components.tool:CanDoAction(ACTIONS.HAMMER) then
            return true
        end
        if item.components.spellcaster and (item.prefab == "greenstaff" or item.components.spellcaster.canuseontargets) then
            return true
        end
        return false
    end

    if right and (can_act_on_bridge(active_item) or can_act_on_bridge(equip_hand)) then
        return root
    end

    -- 其余情形（空手左键走上桥面、拿物品左键丢在桥面等）视为点击桥面地板而非实体
    return nil
end

local function CallWithBridgeTilePassable(position, fn)
    if not position or GLOBAL.next(BridgeManager.active_bridges) == nil then
        return fn()
    end
    local world = GLOBAL.GetWorld()
    local map = world and world.Map
    if not map or not BridgeManager.GetBridgeAtPoint(position.x, position.z, 0.25, BridgeManager.DECK_VISUAL_HALF_WIDTH, false) then
        return fn()
    end

    local map_mt = GLOBAL.getmetatable(map)
    local map_idx = map_mt and map_mt.__index
    if type(map_idx) ~= "table" or not map_idx.GetTileAtPoint then
        return fn()
    end

    local orig_get_tile = map_idx.GetTileAtPoint
    map_idx.GetTileAtPoint = function(mself, px, py, pz, ...)
        local t = orig_get_tile(mself, px, py, pz, ...)
        if (t == GROUND.IMPASSABLE or (mself.IsWater and mself:IsWater(t)))
            and px and pz
            and BridgeManager.GetBridgeAtPoint(px, pz, 0.25, BridgeManager.DECK_VISUAL_HALF_WIDTH, false)
        then
            return GROUND.WOODFLOOR
        end
        return t
    end

    local ok, r1, r2 = GLOBAL.pcall(fn)
    map_idx.GetTileAtPoint = orig_get_tile
    if not ok then
        GLOBAL.error(r1)
    end
    return r1, r2
end

AddComponentPostInit("playeractionpicker", function(self)
    local mt = GLOBAL.getmetatable(self)
    local proto = mt and mt.__index
    if type(proto) ~= "table" or proto._wb_picker_hooked then
        return
    end
    proto._wb_picker_hooked = true

    local old_get_click = proto.GetClickActions
    proto.GetClickActions = function(pself, target_ent, position, ...)
        local resolved_target = ResolveBridgeTarget(pself, target_ent, false)
        return CallWithBridgeTilePassable(position, function()
            return old_get_click(pself, resolved_target, position, ...)
        end)
    end

    local old_get_right = proto.GetRightClickActions
    proto.GetRightClickActions = function(pself, target_ent, position, ...)
        local resolved_target = ResolveBridgeTarget(pself, target_ent, true)
        return CallWithBridgeTilePassable(position, function()
            return old_get_right(pself, resolved_target, position, ...)
        end)
    end
end)

-- ============================================================================
-- 8. 兼容海难/哈姆雷特底层环境下的 KeepOnLand 防拉回与掉落物物理保护
-- ============================================================================

-- 仅当存档运行 DLC0002 / DLC0003 脚本树（存在 keeponland 组件）时挂载
local has_keeponland = GLOBAL.pcall(GLOBAL.require, "components/keeponland")
if has_keeponland then
    AddComponentPostInit("keeponland", function(self)
        local mt = GLOBAL.getmetatable(self)
        local proto = mt and mt.__index
        if type(proto) ~= "table" or proto._wb_keeponland_hooked then
            return
        end
        proto._wb_keeponland_hooked = true

        local old_on_update = proto.OnUpdate
        proto.OnUpdate = function(kself, dt, ...)
            if kself.inst and kself.inst:IsValid() then
                if kself.inst._wb_on_bridge then
                    return
                end
                if GLOBAL.next(BridgeManager.awake_bridges) ~= nil and kself.inst.Transform then
                    local x, _, z = kself.inst.Transform:GetWorldPosition()
                    if BridgeManager.GetBridgeAtPoint(x, z, 0.50, BridgeManager.DECK_VISUAL_HALF_WIDTH, false) then
                        return
                    end
                end
            end
            return old_on_update(kself, dt, ...)
        end
    end)
end

-- 兼容 DLC0002 / DLC0003 下 PlayerController:OnLeftClick 将水面点击截断在岸边的问题
AddComponentPostInit("playercontroller", function(self)
    local mt = GLOBAL.getmetatable(self)
    local proto = mt and mt.__index
    if type(proto) ~= "table" or proto._wb_pc_hooked then
        return
    end
    proto._wb_pc_hooked = true

    local old_on_left_click = proto.OnLeftClick
    proto.OnLeftClick = function(pcself, down, ...)
        if down and GLOBAL.next(BridgeManager.active_bridges) ~= nil then
            local wpos = GLOBAL.TheInput:GetWorldPosition()
            if wpos and BridgeManager.GetBridgeAtPoint(wpos.x, wpos.z, 0.25, BridgeManager.DECK_VISUAL_HALF_WIDTH, false) then
                return CallWithBridgeTilePassable(wpos, function()
                    return old_on_left_click(pcself, down, ...)
                end)
            end
        end
        return old_on_left_click(pcself, down, ...)
    end
end)

AddComponentPostInit("inventoryitem", function(self)
    local mt = GLOBAL.getmetatable(self)
    local proto = mt and mt.__index
    if type(proto) ~= "table" or proto._wb_invitem_hooked then
        return
    end
    proto._wb_invitem_hooked = true

    local old_on_dropped = proto.OnDropped
    proto.OnDropped = function(iself, ...)
        local ret = old_on_dropped(iself, ...)
        if iself.inst and iself.inst:IsValid() and iself.inst.Transform and GLOBAL.next(BridgeManager.awake_bridges) ~= nil then
            local x, _, z = iself.inst.Transform:GetWorldPosition()
            BridgeManager.ProtectItemPhysicsOnBridge(iself.inst, x, z)
        end
        return ret
    end
end)

-- 读档时若玩家恰好站在桥面中央保存退出，首帧立即恢复桥面通行状态
AddPlayerPostInit(function(player)
    player:DoTaskInTime(0, function()
        if player and player:IsValid() then
            BridgeManager.UpdateEntityBridgeState(player)
        end
    end)
end)
