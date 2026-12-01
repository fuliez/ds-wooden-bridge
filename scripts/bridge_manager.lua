-- ============================================================================
-- BridgeManager: 两岸智能跨接几何求解、局部海岸/深渊墙放行、护栏保护与跨障路点路由
-- 支持地表跨水木桥 (wooden_bridge) 与洞穴/远古/地表通用石桥 (stone_bridge)
-- 适用于《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特，API Version 6）
-- ============================================================================

local BridgeManager = {}

BridgeManager.MIN_WATER_SPAN = 1.5
BridgeManager.SHORE_ANCHOR_INSET = 1.35     -- 两端伸入陆地的搭岸长度
BridgeManager.CORRIDOR_HALF_WIDTH = 1.24    -- 桥面净通行半宽（总净宽约 2.48 单位）
BridgeManager.CORRIDOR_END_PADDING = 0.45   -- 桥头陆地缓冲长度，确保提前解除空气墙
BridgeManager.DECK_VISUAL_HALF_WIDTH = 1.48 -- 脚步声与地面物品判定半宽

-- 配置参数（由 modmain 注入）
BridgeManager.max_water_span = 16
BridgeManager.speed_mult = "road"
BridgeManager.monster_crossing = true

-- 运行时注册表（绝不写入原版组件存档）
BridgeManager.active_bridges = {}   -- [inst] = bridge_data
BridgeManager.awake_bridges = {}    -- [inst] = bridge_data（仅视野唤醒态）
BridgeManager.tracked_entities = {} -- [ent] = true（当前处于桥面走廊物理放行态的实体）

-- 紧凑数组 + 全局 AABB 加速结构（仅在注册/注销/休眠/唤醒时重算，每帧查询零 pairs 零 GC）
local active_list = {}
local active_count = 0
local active_min_x, active_max_x = 0, 0
local active_min_z, active_max_z = 0, 0

local awake_list = {}
local awake_count = 0
local awake_min_x, awake_max_x = 0, 0
local awake_min_z, awake_max_z = 0, 0

BridgeManager.active_count = 0
BridgeManager.awake_count = 0

local DEG_TO_RAD = math.pi / 180.0
local RAD_TO_DEG = 180.0 / math.pi
local HUGE = math.huge
local ABS = math.abs
local SQRT = math.sqrt
local COS = math.cos
local SIN = math.sin
local FLOOR = math.floor
local CEIL = math.ceil
local MAX = math.max
local MIN = math.min

-- ============================================================================
-- 0. 紧凑索引与全局 AABB 重建（低频事件驱动）
-- ============================================================================

local function RebuildActiveIndex()
    local n = 0
    local min_x, max_x = HUGE, -HUGE
    local min_z, max_z = HUGE, -HUGE

    for inst, b in pairs(BridgeManager.active_bridges) do
        if inst:IsValid() then
            n = n + 1
            active_list[n] = b
            if b.aabb_min_x < min_x then min_x = b.aabb_min_x end
            if b.aabb_max_x > max_x then max_x = b.aabb_max_x end
            if b.aabb_min_z < min_z then min_z = b.aabb_min_z end
            if b.aabb_max_z > max_z then max_z = b.aabb_max_z end
        else
            BridgeManager.active_bridges[inst] = nil
        end
    end
    for i = n + 1, active_count do
        active_list[i] = nil
    end

    active_count = n
    BridgeManager.active_count = n
    if n > 0 then
        active_min_x, active_max_x = min_x, max_x
        active_min_z, active_max_z = min_z, max_z
    else
        active_min_x, active_max_x = 0, 0
        active_min_z, active_max_z = 0, 0
    end
end

local function RebuildAwakeIndex()
    local n = 0
    local min_x, max_x = HUGE, -HUGE
    local min_z, max_z = HUGE, -HUGE

    for inst, b in pairs(BridgeManager.awake_bridges) do
        if inst:IsValid() then
            n = n + 1
            awake_list[n] = b
            if b.aabb_min_x < min_x then min_x = b.aabb_min_x end
            if b.aabb_max_x > max_x then max_x = b.aabb_max_x end
            if b.aabb_min_z < min_z then min_z = b.aabb_min_z end
            if b.aabb_max_z > max_z then max_z = b.aabb_max_z end
        else
            BridgeManager.awake_bridges[inst] = nil
        end
    end
    for i = n + 1, awake_count do
        awake_list[i] = nil
    end

    awake_count = n
    BridgeManager.awake_count = n
    if n > 0 then
        awake_min_x, awake_max_x = min_x, max_x
        awake_min_z, awake_max_z = min_z, max_z
    else
        awake_min_x, awake_max_x = 0, 0
        awake_min_z, awake_max_z = 0, 0
    end
end

-- ============================================================================
-- 1. 跨 DLC 陆地、水面与洞穴/远古深渊判定
-- ============================================================================

function BridgeManager.IsBridgeRecipe(name)
    return name == "wooden_bridge" or name == "stone_bridge"
end

function BridgeManager.GetBridgeMaterialForRecipe(name)
    if name == "stone_bridge" then
        return "stone"
    end
    return "wood"
end

function BridgeManager.AllowsCave(material)
    return material == "stone"
end

function BridgeManager.IsInInterior()
    local world = GetWorld()
    if world and world.components and world.components.interiorspawner then
        local ok, inside = pcall(world.components.interiorspawner.IsInInterior, world.components.interiorspawner)
        if ok and inside then
            return true
        end
    end
    return false
end

function BridgeManager.IsLandTile(map, tile)
    if not tile or tile == GROUND.INVALID or tile == GROUND.IMPASSABLE then
        return false
    end
    if GROUND.UNDERGROUND and tile >= GROUND.UNDERGROUND then
        return false
    end
    if GROUND.VOLCANO_LAVA and tile == GROUND.VOLCANO_LAVA then
        return false
    end
    if GROUND.INTERIOR and tile == GROUND.INTERIOR then
        return false
    end
    if map and map.IsWater and map:IsWater(tile) then
        return false
    end
    return true
end

-- 判断是否为桥面需接管的不可通行/水域/洞穴深渊瓦片（用于脚步声、丢物防吞与点击放行）
function BridgeManager.IsVoidOrWaterTile(map, tile)
    if tile == nil or tile == GROUND.IMPASSABLE then
        return true
    end
    if GROUND.UNDERGROUND and tile >= GROUND.UNDERGROUND then
        return true
    end
    if map and map.IsWater and map:IsWater(tile) then
        return true
    end
    return false
end

function BridgeManager.IsGapTile(map, tile, world, allow_cave)
    if not tile or tile == GROUND.INVALID then
        return false
    end
    if GROUND.VOLCANO_LAVA and tile == GROUND.VOLCANO_LAVA then
        return false
    end
    if GROUND.INTERIOR and tile == GROUND.INTERIOR then
        return false
    end

    local is_cave = world ~= nil and world:HasTag("cave")
    if is_cave then
        if not allow_cave then
            return false
        end
        -- 洞穴一层与远古二层深渊由 GROUND.WALL_* (>= GROUND.UNDERGROUND) 与 GROUND.IMPASSABLE 共同构成
        if tile == GROUND.IMPASSABLE or (GROUND.UNDERGROUND and tile >= GROUND.UNDERGROUND) then
            return true
        end
        if map and map.IsWater and map:IsWater(tile) then
            return true
        end
        return false
    end

    -- 地表世界（本体 / 巨人国 / 海难 / 哈姆雷特）
    if GROUND.UNDERGROUND and tile >= GROUND.UNDERGROUND then
        return false
    end
    if map and map.IsWater and map:IsWater(tile) then
        return true
    end
    if tile == GROUND.IMPASSABLE then
        if world and world.prefab == "porkland" then
            -- 哈姆雷特外围云海深渊禁止架桥，仅对内陆河流/莲花池放行
            return false
        end
        return true
    end
    return false
end

-- 兼容旧接口名
function BridgeManager.IsWaterGapTile(map, tile, world)
    return BridgeManager.IsGapTile(map, tile, world, false)
end

function BridgeManager.IsLandAt(x, z)
    local world = GetWorld()
    if not world or not world.Map then
        return false
    end
    local tile = world.Map:GetTileAtPoint(x, 0, z)
    return BridgeManager.IsLandTile(world.Map, tile)
end

function BridgeManager.IsWaterGapAt(x, z, allow_cave)
    local world = GetWorld()
    if not world or not world.Map then
        return false
    end
    local tile = world.Map:GetTileAtPoint(x, 0, z)
    return BridgeManager.IsGapTile(world.Map, tile, world, allow_cave == true)
end

-- 检查桥头着陆点是否被已有建筑/岩石/树木阻挡，以及是否与已有桥梁重叠
local BLOCKER_IGNORE_TAGS = { "player", "FX", "NOCLICK", "NOBLOCK", "INLIMBO", "DECOR", "bird", "insect", "flying" }

local function IsSpanClearOfObstacles(cx, cz, ux, uz, total_len, end_ax, end_az, end_bx, end_bz)
    -- 1. 与现有桥梁防重叠检测（OBB 投影分离轴）
    local half_len = total_len * 0.5
    local half_w = BridgeManager.DECK_VISUAL_HALF_WIDTH
    for i = 1, active_count do
        local b = active_list[i]
        if b.inst:IsValid() then
            local dx = cx - b.cx
            local dz = cz - b.cz
            local dist_sq = dx * dx + dz * dz
            local max_r = half_len + b.half_len + 1.0
            if dist_sq < max_r * max_r then
                local dot_u = ABS(ux * b.ux + uz * b.uz)
                local cross_u = ABS(ux * b.uz - uz * b.ux)
                local proj1_x = ABS(dx * ux + dz * uz)
                local proj1_z = ABS(-dx * uz + dz * ux)
                local proj2_x = ABS(dx * b.ux + dz * b.uz)
                local proj2_z = ABS(-dx * b.uz + dz * b.ux)
                if (proj1_x < half_len + b.half_len * dot_u + half_w * cross_u - 0.35
                    and proj1_z < half_w + b.half_len * cross_u + half_w * dot_u - 0.25)
                    and (proj2_x < b.half_len + half_len * dot_u + half_w * cross_u - 0.35
                    and proj2_z < half_w + half_len * cross_u + half_w * dot_u - 0.25)
                then
                    return false
                end
            end
        end
    end

    -- 2. 两端桥头陆地进出口不得被大型静态障碍物堵死
    for i = 1, 2 do
        local ex = (i == 1) and end_ax or end_bx
        local ez = (i == 1) and end_az or end_bz
        local ents = TheSim:FindEntities(ex, 0, ez, 1.5, nil, BLOCKER_IGNORE_TAGS)
        for j = 1, #ents do
            local v = ents[j]
            if v:IsValid()
                and v.entity:IsVisible()
                and v.components.placer == nil
                and v.components.inventoryitem == nil
                and v.components.locomotor == nil
                and (v:HasTag("structure") or v:HasTag("blocker") or v:HasTag("wall") or v:HasTag("Boulder") or v:HasTag("tree"))
            then
                local vx, _, vz = v.Transform:GetWorldPosition()
                local r = (v.Physics and v.Physics:GetRadius()) or 0.5
                local min_d = r + 0.65
                local ddx, ddz = vx - ex, vz - ez
                if ddx * ddx + ddz * ddz < min_d * min_d then
                    return false
                end
            end
        end
    end

    return true
end

-- ============================================================================
-- 2. 两岸智能跨接求解器 SolveSpan（本地缓存 map/world，消除上千次 GetWorld 开销）
-- ============================================================================

function BridgeManager.SolveSpan(cursor_x, cursor_z, player_pos, bridge_material)
    local world = GetWorld()
    if not world or not world.Map or BridgeManager.IsInInterior() then
        return nil
    end

    local material = bridge_material or "wood"
    local allow_cave = BridgeManager.AllowsCave(material)
    local is_cave = world:HasTag("cave")
    if is_cave and not allow_cave then
        return nil
    end

    local map = world.Map
    local has_is_water = (map.IsWater ~= nil)
    local is_porkland = (world.prefab == "porkland")
    local G_INVALID = GROUND.INVALID
    local G_IMPASSABLE = GROUND.IMPASSABLE
    local G_UNDERGROUND = GROUND.UNDERGROUND
    local G_LAVA = GROUND.VOLCANO_LAVA
    local G_INTERIOR = GROUND.INTERIOR

    local function is_land(x, z)
        local t = map:GetTileAtPoint(x, 0, z)
        if not t or t == G_INVALID or t == G_IMPASSABLE then
            return false
        end
        if G_UNDERGROUND and t >= G_UNDERGROUND then
            return false
        end
        if G_LAVA and t == G_LAVA then
            return false
        end
        if G_INTERIOR and t == G_INTERIOR then
            return false
        end
        if has_is_water and map:IsWater(t) then
            return false
        end
        return true
    end

    local function is_gap(x, z)
        local t = map:GetTileAtPoint(x, 0, z)
        if not t or t == G_INVALID then
            return false
        end
        if G_LAVA and t == G_LAVA then
            return false
        end
        if G_INTERIOR and t == G_INTERIOR then
            return false
        end
        if is_cave then
            if t == G_IMPASSABLE or (G_UNDERGROUND and t >= G_UNDERGROUND) then
                return true
            end
            return has_is_water and map:IsWater(t) or false
        else
            if G_UNDERGROUND and t >= G_UNDERGROUND then
                return false
            end
            if has_is_water and map:IsWater(t) then
                return true
            end
            if t == G_IMPASSABLE then
                return not is_porkland
            end
            return false
        end
    end

    local function refine_shore(wx, wz, lx, lz)
        for _ = 1, 4 do
            local mx = 0.5 * (wx + lx)
            local mz = 0.5 * (wz + lz)
            if is_land(mx, mz) then
                lx, lz = mx, mz
            else
                wx, wz = mx, mz
            end
        end
        return 0.5 * (wx + lx), 0.5 * (wz + lz)
    end

    local inset = BridgeManager.SHORE_ANCHOR_INSET
    local function valid_shore_anchor(shore_x, shore_z, inland_dx, inland_dz)
        local perp_x = -inland_dz
        local perp_z = inland_dx
        if not is_land(shore_x + inland_dx * 0.65, shore_z + inland_dz * 0.65) then
            return false
        end
        local ax = shore_x + inland_dx * inset
        local az = shore_z + inland_dz * inset
        if not is_land(ax, az) then
            return false
        end
        if not is_land(ax + perp_x * 0.85, az + perp_z * 0.85) then
            return false
        end
        if not is_land(ax - perp_x * 0.85, az - perp_z * 0.85) then
            return false
        end
        return true
    end

    local max_span = BridgeManager.max_water_span or 16
    local step = 0.5
    local max_steps = CEIL((max_span + 1.5) / step)
    local best = nil

    local on_gap = is_gap(cursor_x, cursor_z)
    local on_land = (not on_gap) and is_land(cursor_x, cursor_z)
    if not on_gap and not on_land then
        return nil
    end

    if on_gap then
        -- 鼠标位于狭窄水面或洞穴深渊上方：发射 18 组贯通直径射线（每 10° 一组，覆盖 360°）
        for deg = 0, 170, 10 do
            local rad = deg * DEG_TO_RAD
            local dx = COS(rad)
            local dz = -SIN(rad)

            local pos_land_d = nil
            local pos_valid = true
            for s = 1, max_steps do
                local d = s * step
                local tx, tz = cursor_x + dx * d, cursor_z + dz * d
                if is_land(tx, tz) then
                    pos_land_d = d
                    break
                elseif not is_gap(tx, tz) then
                    pos_valid = false
                    break
                end
            end

            local neg_land_d = nil
            local neg_valid = true
            if pos_valid and pos_land_d then
                for s = 1, max_steps do
                    local d = s * step
                    local tx, tz = cursor_x - dx * d, cursor_z - dz * d
                    if is_land(tx, tz) then
                        neg_land_d = d
                        break
                    elseif not is_gap(tx, tz) then
                        neg_valid = false
                        break
                    end
                end
            end

            if pos_valid and neg_valid and pos_land_d and neg_land_d then
                local sx_b, sz_b = refine_shore(
                    cursor_x + dx * (pos_land_d - step), cursor_z + dz * (pos_land_d - step),
                    cursor_x + dx * pos_land_d, cursor_z + dz * pos_land_d
                )
                local sx_a, sz_a = refine_shore(
                    cursor_x - dx * (neg_land_d - step), cursor_z - dz * (neg_land_d - step),
                    cursor_x - dx * neg_land_d, cursor_z - dz * neg_land_d
                )
                local span_dx = sx_b - sx_a
                local span_dz = sz_b - sz_a
                local water_len = SQRT(span_dx * span_dx + span_dz * span_dz)
                if water_len >= BridgeManager.MIN_WATER_SPAN and water_len <= max_span + 0.25 then
                    local ux, uz = span_dx / water_len, span_dz / water_len
                    if valid_shore_anchor(sx_a, sz_a, -ux, -uz) and valid_shore_anchor(sx_b, sz_b, ux, uz) then
                        local mcx, mcz = 0.5 * (sx_a + sx_b), 0.5 * (sz_a + sz_b)
                        local c_off = SQRT((mcx - cursor_x) * (mcx - cursor_x) + (mcz - cursor_z) * (mcz - cursor_z))
                        local score = water_len + c_off * 0.22
                        if not best or score < best.score then
                            best = {
                                score = score,
                                sx_a = sx_a, sz_a = sz_a,
                                sx_b = sx_b, sz_b = sz_b,
                                water_len = water_len,
                            }
                        end
                    end
                end
            end
        end
    else
        -- 鼠标位于近岸/崖边陆地上：向四周 36 个方向探测入渊/入水点并跨向对岸
        local max_land_lead = 4.0
        local max_total_steps = CEIL((max_land_lead + max_span + 1.5) / step)
        for deg = 0, 350, 10 do
            local rad = deg * DEG_TO_RAD
            local dx = COS(rad)
            local dz = -SIN(rad)

            local enter_gap_d = nil
            local exit_gap_d = nil
            local aborted = false

            for s = 1, max_total_steps do
                local d = s * step
                local tx, tz = cursor_x + dx * d, cursor_z + dz * d
                if not enter_gap_d then
                    if d > max_land_lead then
                        aborted = true
                        break
                    end
                    if is_gap(tx, tz) then
                        enter_gap_d = d
                    elseif not is_land(tx, tz) then
                        aborted = true
                        break
                    end
                else
                    if is_land(tx, tz) then
                        exit_gap_d = d
                        break
                    elseif not is_gap(tx, tz) then
                        aborted = true
                        break
                    end
                end
            end

            if not aborted and enter_gap_d and exit_gap_d then
                local sx_a, sz_a = refine_shore(
                    cursor_x + dx * enter_gap_d, cursor_z + dz * enter_gap_d,
                    cursor_x + dx * (enter_gap_d - step), cursor_z + dz * (enter_gap_d - step)
                )
                local sx_b, sz_b = refine_shore(
                    cursor_x + dx * (exit_gap_d - step), cursor_z + dz * (exit_gap_d - step),
                    cursor_x + dx * exit_gap_d, cursor_z + dz * exit_gap_d
                )
                local span_dx = sx_b - sx_a
                local span_dz = sz_b - sz_a
                local water_len = SQRT(span_dx * span_dx + span_dz * span_dz)
                if water_len >= BridgeManager.MIN_WATER_SPAN and water_len <= max_span + 0.25 then
                    local ux, uz = span_dx / water_len, span_dz / water_len
                    if valid_shore_anchor(sx_a, sz_a, -ux, -uz) and valid_shore_anchor(sx_b, sz_b, ux, uz) then
                        local near_off = SQRT((sx_a - cursor_x) * (sx_a - cursor_x) + (sz_a - cursor_z) * (sz_a - cursor_z))
                        local score = water_len + near_off * 0.35
                        if not best or score < best.score then
                            best = {
                                score = score,
                                sx_a = sx_a, sz_a = sz_a,
                                sx_b = sx_b, sz_b = sz_b,
                                water_len = water_len,
                            }
                        end
                    end
                end
            end
        end
    end

    if not best then
        return nil
    end

    -- 统一将离玩家更近的一岸作为 A 端（建造站立端），对岸作为 B 端
    local sx_a, sz_a = best.sx_a, best.sz_a
    local sx_b, sz_b = best.sx_b, best.sz_b
    if player_pos then
        local da = (sx_a - player_pos.x) * (sx_a - player_pos.x) + (sz_a - player_pos.z) * (sz_a - player_pos.z)
        local db = (sx_b - player_pos.x) * (sx_b - player_pos.x) + (sz_b - player_pos.z) * (sz_b - player_pos.z)
        if db < da then
            sx_a, sz_a, sx_b, sz_b = sx_b, sz_b, sx_a, sz_a
        end
    end

    local water_len = best.water_len
    local ux = (sx_b - sx_a) / water_len
    local uz = (sz_b - sz_a) / water_len

    local end_ax = sx_a - ux * inset
    local end_az = sz_a - uz * inset
    local end_bx = sx_b + ux * inset
    local end_bz = sz_b + uz * inset

    local cx = 0.5 * (end_ax + end_bx)
    local cz = 0.5 * (end_az + end_bz)
    local total_len = water_len + inset * 2.0
    local angle = math.atan2(-uz, ux) * RAD_TO_DEG

    if not IsSpanClearOfObstacles(cx, cz, ux, uz, total_len, end_ax, end_az, end_bx, end_bz) then
        return nil
    end

    return {
        valid = true,
        material = material,
        cx = cx,
        cz = cz,
        ux = ux,
        uz = uz,
        angle = angle,
        water_len = water_len,
        total_len = total_len,
        end_ax = end_ax,
        end_az = end_az,
        end_bx = end_bx,
        end_bz = end_bz,
        -- 玩家走到本侧岸上桥头动工点
        build_x = sx_a - ux * 1.15,
        build_z = sz_a - uz * 1.15,
    }
end

-- ============================================================================
-- 3. 桥梁注册与桥面几何查询（AABB 快速剔除 + 紧凑数组零 pairs 遍历）
-- ============================================================================

function BridgeManager.RegisterBridge(inst, data)
    local rad = (data.angle or 0) * DEG_TO_RAD
    local ux = COS(rad)
    local uz = -SIN(rad)
    local total_len = data.total_len or 6.0
    local water_len = data.water_len or MAX(1.5, total_len - BridgeManager.SHORE_ANCHOR_INSET * 2.0)
    local half_len = total_len * 0.5
    local material = data.material or (inst:HasTag("stone_bridge") and "stone" or "wood")
    local footstep_tile = (material == "stone") and GROUND.CHECKER or GROUND.WOODFLOOR
    local aabb_r = half_len + BridgeManager.DECK_VISUAL_HALF_WIDTH + 1.0

    local entry = {
        inst = inst,
        material = material,
        footstep_tile = footstep_tile,
        cx = data.cx,
        cz = data.cz,
        ux = ux,
        uz = uz,
        angle = data.angle or 0,
        total_len = total_len,
        water_len = water_len,
        half_len = half_len,
        end_ax = data.cx - ux * half_len,
        end_az = data.cz - uz * half_len,
        end_bx = data.cx + ux * half_len,
        end_bz = data.cz + uz * half_len,
        bound_r_sq = (half_len + 2.5) * (half_len + 2.5),
        aabb_min_x = data.cx - aabb_r,
        aabb_max_x = data.cx + aabb_r,
        aabb_min_z = data.cz - aabb_r,
        aabb_max_z = data.cz + aabb_r,
    }

    BridgeManager.active_bridges[inst] = entry
    RebuildActiveIndex()

    if not inst:IsAsleep() then
        BridgeManager.awake_bridges[inst] = entry
        RebuildAwakeIndex()
    end
    return entry
end

function BridgeManager.SetBridgeAwake(inst, awake)
    local entry = BridgeManager.active_bridges[inst]
    local cur = BridgeManager.awake_bridges[inst]
    if awake and entry then
        if cur ~= entry then
            BridgeManager.awake_bridges[inst] = entry
            RebuildAwakeIndex()
        end
    else
        if cur ~= nil then
            BridgeManager.awake_bridges[inst] = nil
            RebuildAwakeIndex()
        end
    end
end

function BridgeManager.UnregisterBridge(inst)
    local entry = BridgeManager.active_bridges[inst]
    local was_awake = BridgeManager.awake_bridges[inst] ~= nil
    BridgeManager.active_bridges[inst] = nil
    BridgeManager.awake_bridges[inst] = nil
    if entry then
        RebuildActiveIndex()
    end
    if was_awake then
        RebuildAwakeIndex()
    end
    if entry then
        BridgeManager.EvacuateEntitiesFromBridge(entry)
    end
end

-- 判断点 (x, z) 是否位于任意桥梁桥面（用于脚步声、防溺水、掉落物保护与点击通行）
function BridgeManager.GetBridgeAtPoint(x, z, extra_len, extra_width, awake_only)
    if not x or not z then
        return nil
    end

    local list, count
    if awake_only then
        count = awake_count
        if count == 0 or x < awake_min_x or x > awake_max_x or z < awake_min_z or z > awake_max_z then
            return nil
        end
        list = awake_list
    else
        count = active_count
        if count == 0 or x < active_min_x or x > active_max_x or z < active_min_z or z > active_max_z then
            return nil
        end
        list = active_list
    end

    local pad_x = extra_len or 0.15
    local pad_z = extra_width or BridgeManager.DECK_VISUAL_HALF_WIDTH

    for i = 1, count do
        local b = list[i]
        if x >= b.aabb_min_x and x <= b.aabb_max_x and z >= b.aabb_min_z and z <= b.aabb_max_z then
            local dx = x - b.cx
            local dz = z - b.cz
            if dx * dx + dz * dz <= b.bound_r_sq then
                local lx = ABS(dx * b.ux + dz * b.uz)
                local lz = ABS(-dx * b.uz + dz * b.ux)
                if lx <= b.half_len + pad_x and lz <= pad_z and b.inst:IsValid() then
                    return b, lx, lz
                end
            end
        end
    end
    return nil
end

-- ============================================================================
-- 4. 角色/生物过桥权限与海岸/深渊物理墙动态放行（零每帧闭包分配）
-- ============================================================================

function BridgeManager.CanEntityUseBridge(ent)
    if not ent or not ent:IsValid() then
        return false
    end
    if ent:HasTag("player") then
        if ent.components.driver and ent.components.driver:GetIsDriving() then
            return false
        end
        return true
    end
    if ent:HasTag("flying") or ent:HasTag("aquatic") or ent:HasTag("ghost") then
        return false
    end
    if not BridgeManager.monster_crossing then
        local player = GetPlayer()
        local follower = ent.components.follower
        local leader = follower and follower.leader or nil
        local is_player_follower = leader ~= nil
            and (leader == player
                or (leader.components.inventoryitem
                    and leader.components.inventoryitem:GetGrandOwner() == player))
        if not is_player_follower and (ent:HasTag("monster") or ent:HasTag("hostile")) then
            return false
        end
    end
    return true
end

local ALL_KNOWN_COLLISION_LIST = nil
local SHORELINE_LIMIT_LIST = nil
local collision_mask_supported = nil

local function InitCollisionTables()
    if ALL_KNOWN_COLLISION_LIST then
        return
    end
    ALL_KNOWN_COLLISION_LIST = {}
    SHORELINE_LIMIT_LIST = {}

    local seen = {}
    local candidates = {
        "INTWALL", "GROUND", "ITEMS", "OBSTACLES", "CHARACTERS", "FLYERS", "SANITY", "WAVES",
    }
    for i = 1, #candidates do
        local v = COLLISION[candidates[i]]
        if type(v) == "number" and not seen[v] then
            seen[v] = true
            ALL_KNOWN_COLLISION_LIST[#ALL_KNOWN_COLLISION_LIST + 1] = v
        end
    end

    local limit_seen = {}
    local limit_names = { "LIMITS", "LIMITS_01", "LIMITS_02" }
    for i = 1, #limit_names do
        local v = COLLISION[limit_names[i]]
        if type(v) == "number" and not limit_seen[v] then
            limit_seen[v] = true
            SHORELINE_LIMIT_LIST[#SHORELINE_LIMIT_LIST + 1] = v
        end
    end
end

local function HasBit(mask, bit)
    return FLOOR(mask / bit) % 2 == 1
end

local function SafeGetCollisionMask(phys)
    if collision_mask_supported == false then
        return nil
    end
    if collision_mask_supported == true then
        return phys:GetCollisionMask()
    end
    if phys.GetCollisionMask then
        local ok, m = pcall(phys.GetCollisionMask, phys)
        if ok and type(m) == "number" then
            collision_mask_supported = true
            return m
        end
    end
    collision_mask_supported = false
    return nil
end

local function ApplyBridgePhysicsMask(ent)
    local phys = ent.Physics
    if not phys then
        return
    end
    if not ALL_KNOWN_COLLISION_LIST then
        InitCollisionTables()
    end

    local cur_mask = SafeGetCollisionMask(phys)

    if not ent._wb_on_bridge then
        ent._wb_saved_mask = cur_mask
        ent._wb_on_bridge = true
        BridgeManager.tracked_entities[ent] = true
    else
        -- 若已在桥上且 StateGraph 未重置 LIMITS 位，直接零开销返回
        if cur_mask then
            local has_limit = false
            for i = 1, #SHORELINE_LIMIT_LIST do
                if HasBit(cur_mask, SHORELINE_LIMIT_LIST[i]) then
                    has_limit = true
                    break
                end
            end
            if not has_limit then
                return
            end
        else
            return
        end
    end

    local source_mask = cur_mask or ent._wb_saved_mask
    phys:ClearCollisionMask()
    if source_mask and source_mask > 0 then
        -- 保留除 LIMITS 海岸/深渊墙以外的全部原有碰撞位，并确保包含 GROUND (64)
        phys:CollidesWith(COLLISION.GROUND)
        for i = 1, #ALL_KNOWN_COLLISION_LIST do
            local bit = ALL_KNOWN_COLLISION_LIST[i]
            if bit ~= COLLISION.GROUND and HasBit(source_mask, bit) then
                phys:CollidesWith(bit)
            end
        end
    else
        phys:CollidesWith(COLLISION.GROUND)
        phys:CollidesWith(COLLISION.OBSTACLES)
        phys:CollidesWith(COLLISION.CHARACTERS)
        if COLLISION.INTWALL then
            phys:CollidesWith(COLLISION.INTWALL)
        end
        if COLLISION.WAVES then
            phys:CollidesWith(COLLISION.WAVES)
        end
    end

    if ent.components.locomotor then
        ent.components.locomotor.creep_check_timeout = 0
    end
end

local function RestoreNormalPhysicsMask(ent)
    if not ent._wb_on_bridge then
        return
    end
    ent._wb_on_bridge = nil
    local saved = ent._wb_saved_mask
    ent._wb_saved_mask = nil
    BridgeManager.tracked_entities[ent] = nil

    if ent:IsValid() and ent.Physics then
        if not ALL_KNOWN_COLLISION_LIST then
            InitCollisionTables()
        end
        local phys = ent.Physics
        phys:ClearCollisionMask()
        if saved and saved > 0 then
            for i = 1, #ALL_KNOWN_COLLISION_LIST do
                local bit = ALL_KNOWN_COLLISION_LIST[i]
                if HasBit(saved, bit) then
                    phys:CollidesWith(bit)
                end
            end
            for i = 1, #SHORELINE_LIMIT_LIST do
                local lbit = SHORELINE_LIMIT_LIST[i]
                if HasBit(saved, lbit) then
                    phys:CollidesWith(lbit)
                end
            end
        else
            local get_world_col = rawget(_G, "GetWorldCollision")
            local get_water_col = rawget(_G, "GetWaterCollision")
            local world_col = get_world_col and get_world_col() or COLLISION.WORLD
            phys:CollidesWith(world_col)
            if get_water_col then
                phys:CollidesWith(get_water_col())
            end
            phys:CollidesWith(COLLISION.OBSTACLES)
            phys:CollidesWith(COLLISION.CHARACTERS)
            if COLLISION.INTWALL then
                phys:CollidesWith(COLLISION.INTWALL)
            end
            if COLLISION.WAVES then
                phys:CollidesWith(COLLISION.WAVES)
            end
        end
    end

    if ent:IsValid() and ent.components.locomotor then
        ent.components.locomotor.creep_check_timeout = 0
    end
end

function BridgeManager.UpdateEntityBridgeState(ent)
    if not ent then
        return
    end
    -- 最热路径短路：屏幕内无唤醒桥梁且实体不在桥上 -> 单次整数比较直接返回
    local on_bridge = ent._wb_on_bridge
    if not on_bridge and awake_count == 0 then
        return
    end

    if not ent:IsValid() or not ent.Transform or not ent.Physics then
        BridgeManager.tracked_entities[ent] = nil
        return
    end

    local x, _, z = ent.Transform:GetWorldPosition()

    -- 次热路径短路：实体不在桥上且坐标在全部唤醒桥梁的全局 AABB 之外 -> 4 次浮点比较直接返回，连 HasTag 都不调用
    if not on_bridge then
        if x < awake_min_x or x > awake_max_x or z < awake_min_z or z > awake_max_z then
            return
        end
    end

    if not BridgeManager.CanEntityUseBridge(ent) then
        if on_bridge then
            RestoreNormalPhysicsMask(ent)
        end
        return
    end

    local b = BridgeManager.GetBridgeAtPoint(
        x, z,
        BridgeManager.CORRIDOR_END_PADDING,
        BridgeManager.CORRIDOR_HALF_WIDTH,
        not on_bridge
    )

    if b then
        ent._wb_last_bridge = b
        ApplyBridgePhysicsMask(ent)
    elseif on_bridge then
        -- 只有确认实体已经踏上真实陆地后才恢复空气墙，杜绝卡在岸线/崖壁外侧
        if BridgeManager.IsLandAt(x, z) then
            ent._wb_last_bridge = nil
            RestoreNormalPhysicsMask(ent)
        else
            -- 万一被强外力击退挤出护栏边缘，将其安全拉回桥面中轴线内侧
            local lb = ent._wb_last_bridge
            if lb and lb.inst and lb.inst:IsValid() then
                local dx, dz = x - lb.cx, z - lb.cz
                local lx = MAX(-lb.half_len, MIN(lb.half_len, dx * lb.ux + dz * lb.uz))
                local lz = MAX(-0.95, MIN(0.95, -dx * lb.uz + dz * lb.ux))
                local safe_x = lb.cx + lb.ux * lx - lb.uz * lz
                local safe_z = lb.cz + lb.uz * lx + lb.ux * lz
                ent.Physics:Teleport(safe_x, 0, safe_z)
            end
        end
    end
end

-- 当锤子拆除桥梁时，将仍处于桥面水上/深渊区域的玩家、生物与掉落物安全撤离至最近岸头
function BridgeManager.EvacuateEntitiesFromBridge(b)
    local ents = TheSim:FindEntities(b.cx, 0, b.cz, b.half_len + 2.0, nil, { "FX", "NOCLICK", "INLIMBO" })
    for i = 1, #ents do
        local ent = ents[i]
        if ent:IsValid() and ent ~= b.inst and ent.Transform and not ent:HasTag("flying") and not ent:HasTag("aquatic") then
            local x, y, z = ent.Transform:GetWorldPosition()
            if not BridgeManager.IsLandAt(x, z) then
                local other = BridgeManager.GetBridgeAtPoint(x, z, 0.2, BridgeManager.DECK_VISUAL_HALF_WIDTH, false)
                if not other then
                    local da = (x - b.end_ax) * (x - b.end_ax) + (z - b.end_az) * (z - b.end_az)
                    local db = (x - b.end_bx) * (x - b.end_bx) + (z - b.end_bz) * (z - b.end_bz)
                    local tx = (da <= db) and b.end_ax or b.end_bx
                    local tz = (da <= db) and b.end_az or b.end_bz
                    if ent.Physics then
                        ent.Physics:Teleport(tx, y or 0, tz)
                    else
                        ent.Transform:SetPosition(tx, y or 0, tz)
                    end
                    if ent._wb_on_bridge then
                        ent._wb_last_bridge = nil
                        RestoreNormalPhysicsMask(ent)
                    end
                end
            elseif ent._wb_on_bridge then
                ent._wb_last_bridge = nil
                RestoreNormalPhysicsMask(ent)
            end
        end
    end
end

-- ============================================================================
-- 5. 地面掉落物桥面防撞墙与防沉没保护
-- ============================================================================

function BridgeManager.ProtectItemPhysicsOnBridge(item, x, z)
    if awake_count == 0 or not item or not item:IsValid() or not item.Physics then
        return
    end
    local b = BridgeManager.GetBridgeAtPoint(x, z, 0.35, BridgeManager.DECK_VISUAL_HALF_WIDTH, true)
    if b then
        item.Physics:ClearCollisionMask()
        item.Physics:CollidesWith(COLLISION.GROUND)
        item.Physics:CollidesWith(COLLISION.OBSTACLES)
        if COLLISION.INTWALL then
            item.Physics:CollidesWith(COLLISION.INTWALL)
        end
    end
end

-- ============================================================================
-- 6. 跨桥智能路点路由（支持左键点对岸 & 切斯特/兔人/石虾/猪人等随从自动顺桥通行）
-- ============================================================================

local function SegmentIntersectsGap(x0, z0, x1, z1)
    local dx, dz = x1 - x0, z1 - z0
    local dist = SQRT(dx * dx + dz * dz)
    if dist < 0.5 then
        return false
    end
    local world = GetWorld()
    local map = world and world.Map
    if not map then
        return false
    end
    local steps = MIN(40, MAX(2, CEIL(dist / 1.0)))
    for i = 1, steps - 1 do
        local t = i / steps
        local tile = map:GetTileAtPoint(x0 + dx * t, 0, z0 + dz * t)
        if not BridgeManager.IsLandTile(map, tile) then
            return true
        end
    end
    return false
end

function BridgeManager.TryBuildBridgePath(ent, p0, p1)
    if active_count == 0 then
        return nil
    end
    if not BridgeManager.CanEntityUseBridge(ent) then
        return nil
    end

    local x0, z0 = p0.x, p0.z
    local x1, z1 = p1.x, p1.z

    -- 情形 1：起点或终点本身就在某座桥梁桥面上
    local b0 = BridgeManager.GetBridgeAtPoint(x0, z0, 0.35, BridgeManager.DECK_VISUAL_HALF_WIDTH, false)
    local b1 = BridgeManager.GetBridgeAtPoint(x1, z1, 0.35, BridgeManager.DECK_VISUAL_HALF_WIDTH, false)

    if b0 and b0 == b1 then
        return {
            { x = x0, y = 0, z = z0 },
            { x = x1, y = 0, z = z1 },
        }
    elseif b0 and not b1 then
        local da = (x1 - b0.end_ax) * (x1 - b0.end_ax) + (z1 - b0.end_az) * (z1 - b0.end_az)
        local db = (x1 - b0.end_bx) * (x1 - b0.end_bx) + (z1 - b0.end_bz) * (z1 - b0.end_bz)
        local ex = (da <= db) and b0.end_ax or b0.end_bx
        local ez = (da <= db) and b0.end_az or b0.end_bz
        return {
            { x = x0, y = 0, z = z0 },
            { x = ex, y = 0, z = ez },
            { x = x1, y = 0, z = z1 },
        }
    elseif not b0 and b1 then
        local da = (x0 - b1.end_ax) * (x0 - b1.end_ax) + (z0 - b1.end_az) * (z0 - b1.end_az)
        local db = (x0 - b1.end_bx) * (x0 - b1.end_bx) + (z0 - b1.end_bz) * (z0 - b1.end_bz)
        local sx = (da <= db) and b1.end_ax or b1.end_bx
        local sz = (da <= db) and b1.end_az or b1.end_bz
        return {
            { x = x0, y = 0, z = z0 },
            { x = sx, y = 0, z = sz },
            { x = x1, y = 0, z = z1 },
        }
    end

    -- 情形 2：起点与终点分处水面或深渊两侧，中间直线被阻断时搜索附近最优桥梁捷径
    local direct_dx, direct_dz = x1 - x0, z1 - z0
    local direct_dist = SQRT(direct_dx * direct_dx + direct_dz * direct_dz)
    if direct_dist < 1.0 or direct_dist > 65.0 then
        return nil
    end
    if not SegmentIntersectsGap(x0, z0, x1, z1) then
        return nil
    end

    local best_steps = nil
    local best_cost = HUGE

    for i = 1, active_count do
        local b = active_list[i]
        if b.inst:IsValid() then
            local d0a = SQRT((x0 - b.end_ax) * (x0 - b.end_ax) + (z0 - b.end_az) * (z0 - b.end_az))
            local db1 = SQRT((x1 - b.end_bx) * (x1 - b.end_bx) + (z1 - b.end_bz) * (z1 - b.end_bz))
            local d0b = SQRT((x0 - b.end_bx) * (x0 - b.end_bx) + (z0 - b.end_bz) * (z0 - b.end_bz))
            local da1 = SQRT((x1 - b.end_ax) * (x1 - b.end_ax) + (z1 - b.end_az) * (z1 - b.end_az))

            local cost1 = d0a + b.total_len + db1
            local cost2 = d0b + b.total_len + da1

            if cost1 <= cost2 then
                if d0a < 40.0 and cost1 < best_cost and cost1 < direct_dist * 3.0 + 16.0 then
                    if not SegmentIntersectsGap(x0, z0, b.end_ax, b.end_az) then
                        best_cost = cost1
                        best_steps = {
                            { x = x0, y = 0, z = z0 },
                            { x = b.end_ax, y = 0, z = b.end_az },
                            { x = b.end_bx, y = 0, z = b.end_bz },
                            { x = x1, y = 0, z = z1 },
                        }
                    end
                end
            else
                if d0b < 40.0 and cost2 < best_cost and cost2 < direct_dist * 3.0 + 16.0 then
                    if not SegmentIntersectsGap(x0, z0, b.end_bx, b.end_bz) then
                        best_cost = cost2
                        best_steps = {
                            { x = x0, y = 0, z = z0 },
                            { x = b.end_bx, y = 0, z = b.end_bz },
                            { x = b.end_ax, y = 0, z = b.end_az },
                            { x = x1, y = 0, z = z1 },
                        }
                    end
                end
            end
        end
    end

    return best_steps
end

function BridgeManager.ResolveSpeedMultiplier(fast_default)
    local cfg = BridgeManager.speed_mult
    if cfg == "road" then
        return fast_default or 1.3
    elseif type(cfg) == "number" and cfg > 0 then
        return cfg
    end
    return 1.0
end

return BridgeManager
