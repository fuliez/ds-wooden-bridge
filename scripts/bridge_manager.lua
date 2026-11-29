-- ============================================================================
-- BridgeManager: 两岸智能跨接几何求解、局部海岸碰撞放行、护栏保护与跨河路点路由
-- 适用于《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特，API Version 6）
-- ============================================================================

local BridgeManager = {}

BridgeManager.MIN_WATER_SPAN = 1.5
BridgeManager.SHORE_ANCHOR_INSET = 1.35     -- 两端伸入陆地的搭岸长度
BridgeManager.CORRIDOR_HALF_WIDTH = 1.24    -- 桥面净通行半宽（总净宽约 2.48 单位）
BridgeManager.CORRIDOR_END_PADDING = 0.45   -- 桥头陆地缓冲长度，确保提前解除海岸墙
BridgeManager.DECK_VISUAL_HALF_WIDTH = 1.48 -- 脚步声与地面物品判定半宽

-- 配置参数（由 modmain 注入）
BridgeManager.max_water_span = 16
BridgeManager.speed_mult = "road"
BridgeManager.monster_crossing = true

-- 运行时注册表（绝不写入原版组件存档）
BridgeManager.active_bridges = {} -- [inst] = bridge_data
BridgeManager.awake_bridges = {}  -- [inst] = bridge_data（仅视野唤醒态，供每帧零扫描查询）
BridgeManager.tracked_entities = {} -- [ent] = true（当前处于桥面走廊物理放行态的实体）

local DEG_TO_RAD = math.pi / 180.0
local RAD_TO_DEG = 180.0 / math.pi

-- ============================================================================
-- 1. 跨 DLC 陆地与可架桥水面判定
-- ============================================================================

function BridgeManager.IsInInterior()
    local world = GetWorld()
    if world and world.components and world.components.interiorspawner then
        local ok, inside = pcall(function()
            return world.components.interiorspawner:IsInInterior()
        end)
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
    if map.IsWater and map:IsWater(tile) then
        return false
    end
    return true
end

function BridgeManager.IsWaterGapTile(map, tile, world)
    if not tile or tile == GROUND.INVALID then
        return false
    end
    if GROUND.UNDERGROUND and tile >= GROUND.UNDERGROUND then
        return false
    end
    if GROUND.VOLCANO_LAVA and tile == GROUND.VOLCANO_LAVA then
        return false
    end
    if map.IsWater and map:IsWater(tile) then
        return true
    end
    -- 本体与巨人国（以及海难/哈姆雷特兼容下的 forest 地面世界）海水均为 GROUND.IMPASSABLE
    if tile == GROUND.IMPASSABLE then
        if world and world:HasTag("cave") then
            return false
        end
        if world and world.prefab == "porkland" then
            -- 哈姆雷特外围云海深渊禁止架木桥，仅对内陆河流/莲花池放行
            return false
        end
        return true
    end
    return false
end

function BridgeManager.IsLandAt(x, z)
    local world = GetWorld()
    if not world or not world.Map then
        return false
    end
    local tile = world.Map:GetTileAtPoint(x, 0, z)
    return BridgeManager.IsLandTile(world.Map, tile)
end

function BridgeManager.IsWaterGapAt(x, z)
    local world = GetWorld()
    if not world or not world.Map then
        return false
    end
    local tile = world.Map:GetTileAtPoint(x, 0, z)
    return BridgeManager.IsWaterGapTile(world.Map, tile, world)
end

-- 二分逼近水陆交界点（4 次迭代精度达 ~0.03 单位）
local function RefineShorePoint(wx, wz, lx, lz)
    for _ = 1, 4 do
        local mx = 0.5 * (wx + lx)
        local mz = 0.5 * (wz + lz)
        if BridgeManager.IsLandAt(mx, mz) then
            lx, lz = mx, mz
        else
            wx, wz = mx, mz
        end
    end
    return 0.5 * (wx + lx), 0.5 * (wz + lz)
end

-- 验证岸上锚点具备稳固陆地厚度与左右宽度（排除极尖锐礁石角）
local function IsValidShoreAnchor(shore_x, shore_z, inland_dx, inland_dz)
    local perp_x = -inland_dz
    local perp_z = inland_dx
    local check_d1 = 0.65
    local check_d2 = BridgeManager.SHORE_ANCHOR_INSET
    if not BridgeManager.IsLandAt(shore_x + inland_dx * check_d1, shore_z + inland_dz * check_d1) then
        return false
    end
    local ax = shore_x + inland_dx * check_d2
    local az = shore_z + inland_dz * check_d2
    if not BridgeManager.IsLandAt(ax, az) then
        return false
    end
    -- 左右各 0.85 单位也需在陆地上，保证桥头两侧不悬空入水
    if not BridgeManager.IsLandAt(ax + perp_x * 0.85, az + perp_z * 0.85) then
        return false
    end
    if not BridgeManager.IsLandAt(ax - perp_x * 0.85, az - perp_z * 0.85) then
        return false
    end
    return true
end

-- 检查桥头着陆点是否被已有建筑/岩石/树木阻挡，以及是否与已有木桥重叠
local BLOCKER_IGNORE_TAGS = { "player", "FX", "NOCLICK", "NOBLOCK", "INLIMBO", "DECOR", "bird", "insect", "flying" }

local function IsSpanClearOfObstacles(cx, cz, ux, uz, total_len, end_ax, end_az, end_bx, end_bz)
    -- 1. 与现有木桥防重叠检测（OBB 投影分离轴）
    local half_len = total_len * 0.5
    local half_w = BridgeManager.DECK_VISUAL_HALF_WIDTH
    for inst, b in pairs(BridgeManager.active_bridges) do
        if inst:IsValid() then
            local dx = cx - b.cx
            local dz = cz - b.cz
            local dist_sq = dx * dx + dz * dz
            local max_r = half_len + b.half_len + 1.0
            if dist_sq < max_r * max_r then
                -- 在双方局部坐标系下检查中心投影间距
                local proj1_x = math.abs(dx * ux + dz * uz)
                local proj1_z = math.abs(-dx * uz + dz * ux)
                local proj2_x = math.abs(dx * b.ux + dz * b.uz)
                local proj2_z = math.abs(-dx * b.uz + dz * b.ux)
                if (proj1_x < half_len + b.half_len * math.abs(ux * b.ux + uz * b.uz) + half_w * math.abs(ux * b.uz - uz * b.ux) - 0.35
                    and proj1_z < half_w + b.half_len * math.abs(-uz * b.ux + ux * b.uz) + half_w * math.abs(ux * b.ux + uz * b.uz) - 0.25)
                    and (proj2_x < b.half_len + half_len * math.abs(ux * b.ux + uz * b.uz) + half_w * math.abs(ux * b.uz - uz * b.ux) - 0.35
                    and proj2_z < half_w + half_len * math.abs(-uz * b.ux + ux * b.uz) + half_w * math.abs(ux * b.ux + uz * b.uz) - 0.25)
                then
                    return false
                end
            end
        end
    end

    -- 2. 两端桥头陆地进出口不得被大型静态障碍物堵死
    local endpoints = { { end_ax, end_az }, { end_bx, end_bz } }
    for i = 1, 2 do
        local ex, ez = endpoints[i][1], endpoints[i][2]
        local ents = TheSim:FindEntities(ex, 0, ez, 1.5, nil, BLOCKER_IGNORE_TAGS)
        for _, v in ipairs(ents) do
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
-- 2. 两岸智能跨接求解器 SolveSpan
-- ============================================================================

function BridgeManager.SolveSpan(cursor_x, cursor_z, player_pos)
    local world = GetWorld()
    if not world or not world.Map or world:HasTag("cave") or BridgeManager.IsInInterior() then
        return nil
    end

    local max_span = BridgeManager.max_water_span or 16
    local step = 0.5
    local max_steps = math.ceil((max_span + 1.5) / step)
    local best = nil

    local on_water = BridgeManager.IsWaterGapAt(cursor_x, cursor_z)
    local on_land = (not on_water) and BridgeManager.IsLandAt(cursor_x, cursor_z)
    if not on_water and not on_land then
        return nil
    end

    if on_water then
        -- 鼠标位于狭窄水面上：发射 18 组贯通直径射线（每 10° 一组，覆盖 360°）
        for deg = 0, 170, 10 do
            local rad = deg * DEG_TO_RAD
            local dx = math.cos(rad)
            local dz = -math.sin(rad)

            local pos_land_d = nil
            local pos_valid = true
            for s = 1, max_steps do
                local d = s * step
                local tx, tz = cursor_x + dx * d, cursor_z + dz * d
                if BridgeManager.IsLandAt(tx, tz) then
                    pos_land_d = d
                    break
                elseif not BridgeManager.IsWaterGapAt(tx, tz) then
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
                    if BridgeManager.IsLandAt(tx, tz) then
                        neg_land_d = d
                        break
                    elseif not BridgeManager.IsWaterGapAt(tx, tz) then
                        neg_valid = false
                        break
                    end
                end
            end

            if pos_valid and neg_valid and pos_land_d and neg_land_d then
                local sx_b, sz_b = RefineShorePoint(
                    cursor_x + dx * (pos_land_d - step), cursor_z + dz * (pos_land_d - step),
                    cursor_x + dx * pos_land_d, cursor_z + dz * pos_land_d
                )
                local sx_a, sz_a = RefineShorePoint(
                    cursor_x - dx * (neg_land_d - step), cursor_z - dz * (neg_land_d - step),
                    cursor_x - dx * neg_land_d, cursor_z - dz * neg_land_d
                )
                local span_dx = sx_b - sx_a
                local span_dz = sz_b - sz_a
                local water_len = math.sqrt(span_dx * span_dx + span_dz * span_dz)
                if water_len >= BridgeManager.MIN_WATER_SPAN and water_len <= max_span + 0.25 then
                    local ux, uz = span_dx / water_len, span_dz / water_len
                    if IsValidShoreAnchor(sx_a, sz_a, -ux, -uz) and IsValidShoreAnchor(sx_b, sz_b, ux, uz) then
                        local mcx, mcz = 0.5 * (sx_a + sx_b), 0.5 * (sz_a + sz_b)
                        local c_off = math.sqrt((mcx - cursor_x) * (mcx - cursor_x) + (mcz - cursor_z) * (mcz - cursor_z))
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
        -- 鼠标位于近岸陆地上：向四周 36 个方向探测近岸入水点并跨向对岸
        local max_land_lead = 4.0
        local max_total_steps = math.ceil((max_land_lead + max_span + 1.5) / step)
        for deg = 0, 350, 10 do
            local rad = deg * DEG_TO_RAD
            local dx = math.cos(rad)
            local dz = -math.sin(rad)

            local enter_water_d = nil
            local exit_water_d = nil
            local aborted = false

            for s = 1, max_total_steps do
                local d = s * step
                local tx, tz = cursor_x + dx * d, cursor_z + dz * d
                if not enter_water_d then
                    if d > max_land_lead then
                        aborted = true
                        break
                    end
                    if BridgeManager.IsWaterGapAt(tx, tz) then
                        enter_water_d = d
                    elseif not BridgeManager.IsLandAt(tx, tz) then
                        aborted = true
                        break
                    end
                else
                    if BridgeManager.IsLandAt(tx, tz) then
                        exit_water_d = d
                        break
                    elseif not BridgeManager.IsWaterGapAt(tx, tz) then
                        aborted = true
                        break
                    end
                end
            end

            if not aborted and enter_water_d and exit_water_d then
                local sx_a, sz_a = RefineShorePoint(
                    cursor_x + dx * enter_water_d, cursor_z + dz * enter_water_d,
                    cursor_x + dx * (enter_water_d - step), cursor_z + dz * (enter_water_d - step)
                )
                local sx_b, sz_b = RefineShorePoint(
                    cursor_x + dx * (exit_water_d - step), cursor_z + dz * (exit_water_d - step),
                    cursor_x + dx * exit_water_d, cursor_z + dz * exit_water_d
                )
                local span_dx = sx_b - sx_a
                local span_dz = sz_b - sz_a
                local water_len = math.sqrt(span_dx * span_dx + span_dz * span_dz)
                if water_len >= BridgeManager.MIN_WATER_SPAN and water_len <= max_span + 0.25 then
                    local ux, uz = span_dx / water_len, span_dz / water_len
                    if IsValidShoreAnchor(sx_a, sz_a, -ux, -uz) and IsValidShoreAnchor(sx_b, sz_b, ux, uz) then
                        local near_off = math.sqrt((sx_a - cursor_x) * (sx_a - cursor_x) + (sz_a - cursor_z) * (sz_a - cursor_z))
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

    local inset = BridgeManager.SHORE_ANCHOR_INSET
    local end_ax = sx_a - ux * inset
    local end_az = sz_a - uz * inset
    local end_bx = sx_b + ux * inset
    local end_bz = sz_b + uz * inset

    local cx = 0.5 * (end_ax + end_bx)
    local cz = 0.5 * (end_az + end_bz)
    local total_len = water_len + inset * 2.0
    local angle = math.atan2(-uz, ux) * RAD_TO_DEG

    local clear = IsSpanClearOfObstacles(cx, cz, ux, uz, total_len, end_ax, end_az, end_bx, end_bz)
    if not clear then
        return nil
    end

    return {
        valid = true,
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
-- 3. 桥梁注册与桥面几何查询
-- ============================================================================

function BridgeManager.RegisterBridge(inst, data)
    local rad = (data.angle or 0) * DEG_TO_RAD
    local ux = math.cos(rad)
    local uz = -math.sin(rad)
    local total_len = data.total_len or 6.0
    local water_len = data.water_len or math.max(1.5, total_len - BridgeManager.SHORE_ANCHOR_INSET * 2.0)
    local half_len = total_len * 0.5

    local entry = {
        inst = inst,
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
    }

    BridgeManager.active_bridges[inst] = entry
    if not inst:IsAsleep() then
        BridgeManager.awake_bridges[inst] = entry
    end
    return entry
end

function BridgeManager.SetBridgeAwake(inst, awake)
    local entry = BridgeManager.active_bridges[inst]
    if awake and entry then
        BridgeManager.awake_bridges[inst] = entry
    else
        BridgeManager.awake_bridges[inst] = nil
    end
end

function BridgeManager.UnregisterBridge(inst)
    local entry = BridgeManager.active_bridges[inst]
    BridgeManager.active_bridges[inst] = nil
    BridgeManager.awake_bridges[inst] = nil
    if entry then
        BridgeManager.EvacuateEntitiesFromBridge(entry)
    end
end

-- 判断点 (x, z) 是否位于任意木桥桥面（用于脚步声、防溺水、掉落物不沉海与点击通行）
function BridgeManager.GetBridgeAtPoint(x, z, extra_len, extra_width, awake_only)
    if not x or not z then
        return nil
    end
    local pad_x = extra_len or 0.15
    local pad_z = extra_width or BridgeManager.DECK_VISUAL_HALF_WIDTH
    local pool = awake_only and BridgeManager.awake_bridges or BridgeManager.active_bridges
    for inst, b in pairs(pool) do
        if inst:IsValid() then
            local dx = x - b.cx
            local dz = z - b.cz
            if dx * dx + dz * dz <= b.bound_r_sq then
                local lx = math.abs(dx * b.ux + dz * b.uz)
                local lz = math.abs(-dx * b.uz + dz * b.ux)
                if lx <= b.half_len + pad_x and lz <= pad_z then
                    return b, lx, lz
                end
            end
        end
    end
    return nil
end

-- ============================================================================
-- 4. 角色/生物过桥权限与海岸物理墙动态放行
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
        local is_player_follower = ent.components.follower
            and ent.components.follower.leader ~= nil
            and (ent.components.follower.leader == player
                or (ent.components.follower.leader.components.inventoryitem
                    and ent.components.follower.leader.components.inventoryitem:GetGrandOwner() == player))
        if not is_player_follower and (ent:HasTag("monster") or ent:HasTag("hostile")) then
            return false
        end
    end
    return true
end

local ALL_KNOWN_COLLISION_BITS = nil
local SHORELINE_LIMIT_BITS = nil

local function InitCollisionTables()
    if ALL_KNOWN_COLLISION_BITS then
        return
    end
    ALL_KNOWN_COLLISION_BITS = {}
    SHORELINE_LIMIT_BITS = {}

    local candidates = {
        "INTWALL", "GROUND", "ITEMS", "OBSTACLES", "CHARACTERS", "FLYERS", "SANITY", "WAVES",
    }
    for _, k in ipairs(candidates) do
        local v = COLLISION[k]
        if type(v) == "number" then
            ALL_KNOWN_COLLISION_BITS[v] = true
        end
    end
    if type(COLLISION.LIMITS) == "number" then
        SHORELINE_LIMIT_BITS[COLLISION.LIMITS] = true
    end
    if type(COLLISION.LIMITS_01) == "number" then
        SHORELINE_LIMIT_BITS[COLLISION.LIMITS_01] = true
    end
    if type(COLLISION.LIMITS_02) == "number" then
        SHORELINE_LIMIT_BITS[COLLISION.LIMITS_02] = true
    end
end

local function HasBit(mask, bit)
    return math.floor(mask / bit) % 2 == 1
end

local function ApplyBridgePhysicsMask(ent)
    if not ent.Physics then
        return
    end
    InitCollisionTables()

    local cur_mask = nil
    if ent.Physics.GetCollisionMask then
        local ok, m = pcall(function() return ent.Physics:GetCollisionMask() end)
        if ok and type(m) == "number" then
            cur_mask = m
        end
    end

    if not ent._wb_on_bridge then
        ent._wb_saved_mask = cur_mask
        ent._wb_on_bridge = true
        BridgeManager.tracked_entities[ent] = true
    else
        -- 若已在桥上但某个 StateGraph 重置了 Physics（重新带上了 LIMITS 位），才会重刷掩码
        if cur_mask then
            local has_limit = false
            for lbit, _ in pairs(SHORELINE_LIMIT_BITS) do
                if HasBit(cur_mask, lbit) then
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
    ent.Physics:ClearCollisionMask()
    if source_mask and source_mask > 0 then
        -- 保留除 LIMITS 海岸墙以外的全部原有碰撞位，并确保包含 GROUND (64)
        ent.Physics:CollidesWith(COLLISION.GROUND)
        for bit, _ in pairs(ALL_KNOWN_COLLISION_BITS) do
            if bit ~= COLLISION.GROUND and HasBit(source_mask, bit) then
                ent.Physics:CollidesWith(bit)
            end
        end
    else
        ent.Physics:CollidesWith(COLLISION.GROUND)
        ent.Physics:CollidesWith(COLLISION.OBSTACLES)
        ent.Physics:CollidesWith(COLLISION.CHARACTERS)
        if COLLISION.INTWALL then
            ent.Physics:CollidesWith(COLLISION.INTWALL)
        end
        if COLLISION.WAVES then
            ent.Physics:CollidesWith(COLLISION.WAVES)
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
        InitCollisionTables()
        ent.Physics:ClearCollisionMask()
        if saved and saved > 0 then
            for bit, _ in pairs(ALL_KNOWN_COLLISION_BITS) do
                if HasBit(saved, bit) then
                    ent.Physics:CollidesWith(bit)
                end
            end
            for lbit, _ in pairs(SHORELINE_LIMIT_BITS) do
                if HasBit(saved, lbit) then
                    ent.Physics:CollidesWith(lbit)
                end
            end
        else
            local get_world_col = rawget(_G, "GetWorldCollision")
            local get_water_col = rawget(_G, "GetWaterCollision")
            local world_col = get_world_col and get_world_col() or COLLISION.WORLD
            ent.Physics:CollidesWith(world_col)
            if get_water_col then
                ent.Physics:CollidesWith(get_water_col())
            end
            ent.Physics:CollidesWith(COLLISION.OBSTACLES)
            ent.Physics:CollidesWith(COLLISION.CHARACTERS)
            if COLLISION.INTWALL then
                ent.Physics:CollidesWith(COLLISION.INTWALL)
            end
            if COLLISION.WAVES then
                ent.Physics:CollidesWith(COLLISION.WAVES)
            end
        end
    end

    if ent:IsValid() and ent.components.locomotor then
        ent.components.locomotor.creep_check_timeout = 0
    end
end

function BridgeManager.UpdateEntityBridgeState(ent)
    if not ent or not ent:IsValid() or not ent.Transform or not ent.Physics then
        BridgeManager.tracked_entities[ent] = nil
        return
    end

    -- 快速短路：屏幕内无唤醒木桥且该实体未处于过桥态时，零计算直接返回
    if not ent._wb_on_bridge and next(BridgeManager.awake_bridges) == nil then
        return
    end

    if not BridgeManager.CanEntityUseBridge(ent) then
        if ent._wb_on_bridge then
            RestoreNormalPhysicsMask(ent)
        end
        return
    end

    local x, _, z = ent.Transform:GetWorldPosition()
    local b = BridgeManager.GetBridgeAtPoint(
        x, z,
        BridgeManager.CORRIDOR_END_PADDING,
        BridgeManager.CORRIDOR_HALF_WIDTH,
        not ent._wb_on_bridge
    )

    if b then
        ent._wb_last_bridge = b
        ApplyBridgePhysicsMask(ent)
    elseif ent._wb_on_bridge then
        -- 只有确认实体已经踏上真实陆地后才恢复海岸空气墙，杜绝卡在岸线外侧
        if BridgeManager.IsLandAt(x, z) then
            ent._wb_last_bridge = nil
            RestoreNormalPhysicsMask(ent)
        else
            -- 万一被强外力击退挤出护栏边缘，将其安全拉回桥面中轴线内侧
            local lb = ent._wb_last_bridge
            if lb and lb.inst and lb.inst:IsValid() then
                local dx, dz = x - lb.cx, z - lb.cz
                local lx = math.max(-lb.half_len, math.min(lb.half_len, dx * lb.ux + dz * lb.uz))
                local lz = math.max(-0.95, math.min(0.95, -dx * lb.uz + dz * lb.ux))
                local safe_x = lb.cx + lb.ux * lx - lb.uz * lz
                local safe_z = lb.cz + lb.uz * lx + lb.ux * lz
                ent.Physics:Teleport(safe_x, 0, safe_z)
            end
        end
    end
end

-- 当锤子拆除木桥时，将仍处于桥面水上区域的玩家、生物与掉落物安全撤离至最近岸头
function BridgeManager.EvacuateEntitiesFromBridge(b)
    local ents = TheSim:FindEntities(b.cx, 0, b.cz, b.half_len + 2.0, nil, { "FX", "NOCLICK", "INLIMBO" })
    for _, ent in ipairs(ents) do
        if ent:IsValid() and ent ~= b.inst and ent.Transform and not ent:HasTag("flying") and not ent:HasTag("aquatic") then
            local x, y, z = ent.Transform:GetWorldPosition()
            if not BridgeManager.IsLandAt(x, z) then
                -- 检查是否仍在另一座完好木桥上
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
    if not item or not item:IsValid() or not item.Physics then
        return
    end
    local b = BridgeManager.GetBridgeAtPoint(x, z, 0.35, BridgeManager.DECK_VISUAL_HALF_WIDTH, false)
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
-- 6. 跨桥智能路点路由（支持左键点对岸 & 切斯特/猪人等随从自动顺桥通行）
-- ============================================================================

local function SegmentIntersectsWater(x0, z0, x1, z1)
    local dx, dz = x1 - x0, z1 - z0
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist < 0.5 then
        return false
    end
    local steps = math.min(40, math.max(2, math.ceil(dist / 1.0)))
    for i = 1, steps - 1 do
        local t = i / steps
        if not BridgeManager.IsLandAt(x0 + dx * t, z0 + dz * t) then
            return true
        end
    end
    return false
end

function BridgeManager.TryBuildBridgePath(ent, p0, p1)
    if next(BridgeManager.active_bridges) == nil then
        return nil
    end
    if not BridgeManager.CanEntityUseBridge(ent) then
        return nil
    end

    local x0, z0 = p0.x, p0.z
    local x1, z1 = p1.x, p1.z

    -- 情形 1：起点或终点本身就在某座木桥桥面上
    local b0 = BridgeManager.GetBridgeAtPoint(x0, z0, 0.35, BridgeManager.DECK_VISUAL_HALF_WIDTH, false)
    local b1 = BridgeManager.GetBridgeAtPoint(x1, z1, 0.35, BridgeManager.DECK_VISUAL_HALF_WIDTH, false)

    if b0 and b0 == b1 then
        -- 同一座桥面上点对点直走
        return {
            { x = x0, y = 0, z = z0 },
            { x = x1, y = 0, z = z1 },
        }
    elseif b0 and not b1 then
        -- 角色正在桥上，点击某侧岸上目标：引导先走出对应桥头再到目标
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
        -- 角色在岸上，直接左键点击桥面中央：引导从较近桥头走上桥面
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

    -- 情形 2：起点与终点分处水岸两侧，中间直线被水阻断时搜索附近最优桥梁捷径
    local direct_dx, direct_dz = x1 - x0, z1 - z0
    local direct_dist = math.sqrt(direct_dx * direct_dx + direct_dz * direct_dz)
    if direct_dist < 1.0 or direct_dist > 65.0 then
        return nil
    end
    if not SegmentIntersectsWater(x0, z0, x1, z1) then
        return nil
    end

    local best_steps = nil
    local best_cost = math.huge

    for inst, b in pairs(BridgeManager.active_bridges) do
        if inst:IsValid() then
            -- 方向 1: p0 -> end_a -> end_b -> p1
            local d0a = math.sqrt((x0 - b.end_ax) * (x0 - b.end_ax) + (z0 - b.end_az) * (z0 - b.end_az))
            local db1 = math.sqrt((x1 - b.end_bx) * (x1 - b.end_bx) + (z1 - b.end_bz) * (z1 - b.end_bz))
            -- 方向 2: p0 -> end_b -> end_a -> p1
            local d0b = math.sqrt((x0 - b.end_bx) * (x0 - b.end_bx) + (z0 - b.end_bz) * (z0 - b.end_bz))
            local da1 = math.sqrt((x1 - b.end_ax) * (x1 - b.end_ax) + (z1 - b.end_az) * (z1 - b.end_az))

            local cost1 = d0a + b.total_len + db1
            local cost2 = d0b + b.total_len + da1

            if cost1 <= cost2 then
                if d0a < 40.0 and cost1 < best_cost and cost1 < direct_dist * 3.0 + 16.0 then
                    if not SegmentIntersectsWater(x0, z0, b.end_ax, b.end_az) then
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
                    if not SegmentIntersectsWater(x0, z0, b.end_bx, b.end_bz) then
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
