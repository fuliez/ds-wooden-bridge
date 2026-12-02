-- ============================================================================
-- BridgePrefabCommon: 木桥 / 石桥共享装配、对象池复用预览、休眠物理卸载与拆除逻辑
-- 适用于《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特，API Version 6）
-- ============================================================================

local BridgeManager = require("bridge_manager")

local DEG_TO_RAD = math.pi / 180.0
local RAD_TO_DEG = 180.0 / math.pi
local COS = math.cos
local SIN = math.sin
local ABS = math.abs
local MAX = math.max
local CEIL = math.ceil
local FLOOR = math.floor

-- 护栏物理碰撞体参数：
-- r = 0.50, step = 0.88 -> 相邻圆心距 0.88 < 2*0.50，重叠弦半宽 ~0.24，实体绝对无法漏出；
-- RAIL_Z = GUARDRAIL_INNER_HALF_WIDTH (1.58) + 0.50 = 2.08 -> 内侧净半宽 1.58（总净宽 3.16）：
--   · 玩家/猪人/牛 (R=0.50): 中心可移至 ±1.08，紧贴 ±1.34 视觉扶手且脚底不悬水；
--   · 大象 (R=0.75): 中心余量 ±0.83；伏特羊/石虾/麋鹿鹅 (R=1.00): 中心余量 ±0.58（较旧版提升 2.6 倍）；
--   · 熊獾/发条战车 (R=1.50) 与座狼 (R=2.00): 被护栏与最大半径限制自然阻挡。
local RAIL_RADIUS = 0.50
local RAIL_STEP = 0.88
local RAIL_Z = BridgeManager.GUARDRAIL_INNER_HALF_WIDTH + RAIL_RADIUS

local BRIDGE_SCAN_INTERVAL = 0.10 -- 唤醒桥低频巡检间隔（仅在屏内存在唤醒桥时运行，离屏休眠即销毁）
local PLACER_SOLVE_INTERVAL = 0.045 -- 预览射线求解节流 (~22Hz)，拖动顺滑且大幅降低 CPU 占用

local BridgePrefabCommon = {}

-- ============================================================================
-- 1. 视觉拼段与隐形护栏管理（支持预览子段复用 & 休眠卸载物理护栏）
-- ============================================================================

local function ClearRailings(inst)
    local railings = inst._wb_railings
    if railings then
        for i = 1, #railings do
            local rail = railings[i]
            if rail and rail:IsValid() then
                rail:Remove()
            end
        end
    end
    inst._wb_railings = {}
end

local function ClearAllBridgeParts(inst)
    local parts = inst._wb_parts
    if parts then
        for i = 1, #parts do
            local part = parts[i]
            if part and part:IsValid() then
                part:Remove()
            end
        end
    end
    inst._wb_parts = {}
    inst._wb_mid_parts = {}
    inst._wb_ramp_parts = {}
    inst._wb_post_parts = {}
    ClearRailings(inst)
end

local function CreateDeckPart(root, spec, anim_name, sort_order, is_clickable)
    local part = CreateEntity()
    part.persists = false
    part.entity:AddTransform()
    part.entity:AddAnimState()

    part.AnimState:SetBank(spec.bank)
    part.AnimState:SetBuild(spec.build)
    part.AnimState:PlayAnimation(anim_name, true)
    part.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
    part.AnimState:SetLayer(LAYER_BACKGROUND)
    part.AnimState:SetSortOrder(sort_order)
    part.AnimState:SetRayTestOnBB(true)

    part.entity:SetCanSleep(true)
    part:AddTag("NOBLOCK")
    if is_clickable then
        part._wb_root = root
    else
        part:AddTag("NOCLICK")
        part:AddTag("FX")
    end
    return part
end

local function CreatePostPart(spec)
    local post = CreateEntity()
    post.persists = false
    post.entity:AddTransform()
    post.entity:AddAnimState()

    post.AnimState:SetBank(spec.bank)
    post.AnimState:SetBuild(spec.build)
    post.AnimState:PlayAnimation("post", true)

    post.entity:SetCanSleep(true)
    post:AddTag("NOCLICK")
    post:AddTag("NOBLOCK")
    post:AddTag("FX")
    return post
end

local function EnsurePoolCount(pool, target_count, create_fn)
    local cur = #pool
    if cur < target_count then
        for i = cur + 1, target_count do
            pool[i] = create_fn()
        end
    elseif cur > target_count then
        for i = cur, target_count + 1, -1 do
            local ent = pool[i]
            if ent and ent:IsValid() then
                ent:Remove()
            end
            pool[i] = nil
        end
    end
end

local function RebuildFlatPartsList(inst)
    local parts = {}
    local n = 0
    local pools = { inst._wb_mid_parts, inst._wb_ramp_parts, inst._wb_post_parts }
    for p = 1, 3 do
        local pool = pools[p]
        if pool then
            for i = 1, #pool do
                n = n + 1
                parts[n] = pool[i]
            end
        end
    end
    inst._wb_parts = parts
end

-- 复用已有视觉子段并更新位置/角度，仅在段数变化时增删实体（彻底消除预览拖动时的实体抖动与 GC）
local function UpdateBridgeVisuals(inst, spec, cx, cz, angle, total_len, water_len, is_placer)
    inst._wb_mid_parts = inst._wb_mid_parts or {}
    inst._wb_ramp_parts = inst._wb_ramp_parts or {}
    inst._wb_post_parts = inst._wb_post_parts or {}

    local rad = angle * DEG_TO_RAD
    local ux = COS(rad)
    local uz = -SIN(rad)
    local px = -uz
    local pz = ux

    local half_len = total_len * 0.5
    local ramp_half = 0.76
    local clickable = not is_placer

    -- 主实体自身置于桥中心，承载中间主甲板段（SortOrder = 2）
    inst.Transform:SetPosition(cx, 0, cz)
    inst.Transform:SetRotation(angle)

    -- 1. 中段 mid 甲板拼段（以主实体 offset=0 为对称中心向两侧成对排布）
    local inner_span = MAX(0, total_len - ramp_half * 4.0)
    local half_inner = inner_span * 0.5
    local pairs_count = 0
    local step = 0
    if half_inner > 0.92 then
        local reach = half_inner - 0.82
        pairs_count = MAX(1, CEIL(reach / 1.85))
        step = reach / pairs_count
    end

    local mid_target = pairs_count * 2
    local prev_mid = #inst._wb_mid_parts
    EnsurePoolCount(inst._wb_mid_parts, mid_target, function()
        return CreateDeckPart(inst, spec, "mid", 2, clickable)
    end)
    for p = 1, pairs_count do
        local offset_x = p * step
        local left_part = inst._wb_mid_parts[p * 2 - 1]
        left_part.Transform:SetPosition(cx - ux * offset_x, 0, cz - uz * offset_x)
        left_part.Transform:SetRotation(angle)

        local right_part = inst._wb_mid_parts[p * 2]
        right_part.Transform:SetPosition(cx + ux * offset_x, 0, cz + uz * offset_x)
        right_part.Transform:SetRotation(angle)
    end

    -- 2. 两端搭岸斜坡引桥（SortOrder = 3，压在 mid 两端之上，形成无缝过渡）
    local prev_ramp = #inst._wb_ramp_parts
    EnsurePoolCount(inst._wb_ramp_parts, 2, function()
        return CreateDeckPart(inst, spec, "ramp", 3, clickable)
    end)
    local ramp_offset = MAX(0.76, half_len - ramp_half)
    inst._wb_ramp_parts[1].Transform:SetPosition(cx - ux * ramp_offset, 0, cz - uz * ramp_offset)
    inst._wb_ramp_parts[1].Transform:SetRotation(angle)
    inst._wb_ramp_parts[2].Transform:SetPosition(cx + ux * ramp_offset, 0, cz + uz * ramp_offset)
    inst._wb_ramp_parts[2].Transform:SetRotation(angle + 180.0)

    -- 3. 四角桥头立柱 + 长桥中段桥墩立柱（3D 竖直遮挡层级）
    local num_piers = (water_len >= 7.5) and FLOOR(water_len / 5.5) or 0
    local post_target = 4 + num_piers * 2
    local prev_post = #inst._wb_post_parts
    EnsurePoolCount(inst._wb_post_parts, post_target, function()
        return CreatePostPart(spec)
    end)

    local post_x = MAX(0.55, half_len - 1.38)
    local post_z = 1.34
    local posts = inst._wb_post_parts
    posts[1].Transform:SetPosition(cx - ux * post_x + px * post_z, 0, cz - uz * post_x + pz * post_z)
    posts[2].Transform:SetPosition(cx - ux * post_x - px * post_z, 0, cz - uz * post_x - pz * post_z)
    posts[3].Transform:SetPosition(cx + ux * post_x + px * post_z, 0, cz + uz * post_x + pz * post_z)
    posts[4].Transform:SetPosition(cx + ux * post_x - px * post_z, 0, cz + uz * post_x - pz * post_z)

    local idx = 4
    for p = 1, num_piers do
        local frac = (p / (num_piers + 1)) - 0.5
        local pier_x = frac * water_len
        idx = idx + 1
        posts[idx].Transform:SetPosition(cx + ux * pier_x + px * post_z, 0, cz + uz * pier_x + pz * post_z)
        idx = idx + 1
        posts[idx].Transform:SetPosition(cx + ux * pier_x - px * post_z, 0, cz + uz * pier_x - pz * post_z)
    end

    if prev_mid ~= mid_target or prev_ramp ~= 2 or prev_post ~= post_target or not inst._wb_parts then
        RebuildFlatPartsList(inst)
    end
end

local function SpawnRailingCollider(root, wx, wz)
    local rail = CreateEntity()
    rail.persists = false
    rail.entity:AddTransform()
    MakeObstaclePhysics(rail, RAIL_RADIUS, 2)
    -- 移除 blocker 标签并加上 NOBLOCK/NOCLICK，避免干扰鼠标取物与岸边建造判定，仅保留纯物理护栏阻挡
    rail:RemoveTag("blocker")
    rail:AddTag("NOCLICK")
    rail:AddTag("NOBLOCK")
    rail:AddTag("FX")
    rail:AddTag("bridge_railing")
    rail.Transform:SetPosition(wx, 0, wz)
    return rail
end

-- 仅在桥梁处于视野唤醒态时构建隐形物理护栏；离屏休眠时自动卸载，全图多桥零物理负担
local function EnsureRailingsBuilt(inst)
    local cfg = inst._wb_cfg
    if not cfg then
        return
    end
    if inst._wb_railings and #inst._wb_railings > 0 then
        return
    end

    local rad = (cfg.angle or 0) * DEG_TO_RAD
    local ux = COS(rad)
    local uz = -SIN(rad)
    local px = -uz
    local pz = ux

    -- 护栏精确覆盖水面/深渊段，不再向陆地引桥深伸 0.35 形成窄卡口，
    -- 首尾球体自然圆弧面在岸线处可顺滑导流大半径动物（如伏特羊）向中轴靠拢
    local rail_half_span = MAX(0.5, (cfg.water_len or 3.3) * 0.5 + 0.05)
    local count = MAX(2, CEIL((rail_half_span * 2.0) / RAIL_STEP))
    local railings = {}
    local n = 0
    for i = 0, count do
        local lx = -rail_half_span + (i / count) * (rail_half_span * 2.0)
        n = n + 1
        railings[n] = SpawnRailingCollider(inst, cfg.cx + ux * lx + px * RAIL_Z, cfg.cz + uz * lx + pz * RAIL_Z)
        n = n + 1
        railings[n] = SpawnRailingCollider(inst, cfg.cx + ux * lx - px * RAIL_Z, cfg.cz + uz * lx - pz * RAIL_Z)
    end
    inst._wb_railings = railings
end

-- ============================================================================
-- 2. 建成态桥梁 Prefab 工厂
-- ============================================================================

local function SpawnRefundLootSafely(inst, spec, worker)
    local drop_x, drop_z = nil, nil
    if worker and worker:IsValid() and worker.Transform then
        local wx, _, wz = worker.Transform:GetWorldPosition()
        if BridgeManager.IsLandAt(wx, wz) then
            drop_x, drop_z = wx, wz
        end
    end
    local entry = BridgeManager.active_bridges[inst]
    if (not drop_x or not drop_z) and entry then
        if worker and worker:IsValid() and worker.Transform then
            local wx, _, wz = worker.Transform:GetWorldPosition()
            local da = (wx - entry.end_ax) * (wx - entry.end_ax) + (wz - entry.end_az) * (wz - entry.end_az)
            local db = (wx - entry.end_bx) * (wx - entry.end_bx) + (wz - entry.end_bz) * (wz - entry.end_bz)
            if da <= db then
                drop_x, drop_z = entry.end_ax, entry.end_az
            else
                drop_x, drop_z = entry.end_bx, entry.end_bz
            end
        else
            drop_x, drop_z = entry.end_ax, entry.end_az
        end
    end
    if not drop_x or not drop_z then
        local ix, _, iz = inst.Transform:GetWorldPosition()
        drop_x, drop_z = ix, iz
    end

    local recipe = GetRecipe and GetRecipe(spec.prefab_name) or nil
    local loot_pct = (TUNING and TUNING.HAMMER_LOOT_PERCENT) or 0.5
    if recipe and recipe.ingredients then
        for i = 1, #recipe.ingredients do
            local ing = recipe.ingredients[i]
            local refund_amt = MAX(1, CEIL((ing.amount or 1) * loot_pct))
            for _ = 1, refund_amt do
                local loot = SpawnPrefab(ing.type)
                if loot then
                    loot.Transform:SetPosition(drop_x, 0, drop_z)
                    if loot.Physics then
                        local ang = math.random() * 2 * math.pi
                        loot.Physics:SetVel(1.5 * COS(ang), 6, 1.5 * SIN(ang))
                    end
                end
            end
        end
    end
end

function BridgePrefabCommon.MakeBridgeFn(spec)
    local flash_r = spec.flash_r or 0.25
    local flash_g = spec.flash_g or 0.20
    local flash_b = spec.flash_b or 0.15

    local function OnHammerWorked(inst, worker, workleft)
        if inst.SoundEmitter and spec.destroy_sound then
            inst.SoundEmitter:PlaySound(spec.destroy_sound)
        end
        inst.AnimState:SetAddColour(flash_r, flash_g, flash_b, 0)
        local parts = inst._wb_parts
        if parts then
            for i = 1, #parts do
                local part = parts[i]
                if part:IsValid() and part.AnimState then
                    part.AnimState:SetAddColour(flash_r, flash_g, flash_b, 0)
                end
            end
        end
        inst:DoTaskInTime(0.12, function()
            if inst:IsValid() then
                inst.AnimState:SetAddColour(0, 0, 0, 0)
                local p2 = inst._wb_parts
                if p2 then
                    for i = 1, #p2 do
                        local part = p2[i]
                        if part:IsValid() and part.AnimState then
                            part.AnimState:SetAddColour(0, 0, 0, 0)
                        end
                    end
                end
            end
        end)
    end

    local function OnHammerFinished(inst, worker)
        local cx, _, cz = inst.Transform:GetWorldPosition()
        local fx = SpawnPrefab("collapse_big")
        if fx then
            fx.Transform:SetPosition(cx, 0, cz)
        end
        local entry = BridgeManager.active_bridges[inst]
        if entry then
            local fx_a = SpawnPrefab("collapse_small")
            if fx_a then fx_a.Transform:SetPosition(entry.end_ax, 0, entry.end_az) end
            local fx_b = SpawnPrefab("collapse_small")
            if fx_b then fx_b.Transform:SetPosition(entry.end_bx, 0, entry.end_bz) end
        end

        SpawnRefundLootSafely(inst, spec, worker)
        BridgeManager.UnregisterBridge(inst)
        inst:Remove()
    end

    local function StopBridgeScanTask(inst)
        if inst._wb_scan_task then
            inst._wb_scan_task:Cancel()
            inst._wb_scan_task = nil
        end
    end

    local function StartBridgeScanTask(inst)
        StopBridgeScanTask(inst)
        inst._wb_scan_task = inst:DoPeriodicTask(BRIDGE_SCAN_INTERVAL, function()
            if inst:IsValid() then
                BridgeManager.ScanEntitiesNearBridge(inst)
            end
        end)
    end

    local function ConfigureSpan(inst, span_data)
        local cx = span_data.cx
        local cz = span_data.cz
        local angle = span_data.angle or 0
        local total_len = span_data.total_len or 6.0
        local water_len = span_data.water_len or MAX(1.5, total_len - BridgeManager.SHORE_ANCHOR_INSET * 2.0)

        inst._wb_cfg = {
            material = spec.material,
            cx = cx,
            cz = cz,
            angle = angle,
            total_len = total_len,
            water_len = water_len,
        }

        UpdateBridgeVisuals(inst, spec, cx, cz, angle, total_len, water_len, false)
        ClearRailings(inst)
        BridgeManager.RegisterBridge(inst, inst._wb_cfg)
        if not inst:IsAsleep() then
            EnsureRailingsBuilt(inst)
            BridgeManager.ScanEntitiesNearBridge(inst)
            StartBridgeScanTask(inst)
            -- 读档时动物实体可能在桥梁之后同帧完成加载，次帧再兜底巡检一次
            inst:DoTaskInTime(0, function()
                if inst:IsValid() and not inst:IsAsleep() then
                    BridgeManager.ScanEntitiesNearBridge(inst)
                end
            end)
        else
            StopBridgeScanTask(inst)
        end
    end

    local function OnSave(inst, data)
        if inst._wb_cfg then
            data.wb_angle = inst._wb_cfg.angle
            data.wb_total_len = inst._wb_cfg.total_len
            data.wb_water_len = inst._wb_cfg.water_len
            data.wb_cx = inst._wb_cfg.cx
            data.wb_cz = inst._wb_cfg.cz
        end
    end

    local function OnLoad(inst, data)
        if data and data.wb_total_len then
            local ix, _, iz = inst.Transform:GetWorldPosition()
            ConfigureSpan(inst, {
                cx = data.wb_cx or ix,
                cz = data.wb_cz or iz,
                angle = data.wb_angle or inst.Transform:GetRotation(),
                total_len = data.wb_total_len,
                water_len = data.wb_water_len,
            })
        end
    end

    local function OnBuilt(inst)
        if inst.SoundEmitter and spec.build_sound then
            inst.SoundEmitter:PlaySound(spec.build_sound)
        end
    end

    local function OnEntitySleep(inst)
        StopBridgeScanTask(inst)
        BridgeManager.SetBridgeAwake(inst, false)
        ClearRailings(inst)
    end

    local function OnEntityWake(inst)
        EnsureRailingsBuilt(inst)
        BridgeManager.SetBridgeAwake(inst, true)
        BridgeManager.ScanEntitiesNearBridge(inst)
        StartBridgeScanTask(inst)
    end

    local function OnRemoveEntity(inst)
        StopBridgeScanTask(inst)
        ClearAllBridgeParts(inst)
        BridgeManager.UnregisterBridge(inst)
    end

    return function()
        local inst = CreateEntity()
        inst.entity:AddTransform()
        inst.entity:AddAnimState()
        inst.entity:AddSoundEmitter()

        local minimap = inst.entity:AddMiniMapEntity()
        minimap:SetIcon(spec.minimap_icon)
        minimap:SetPriority(4)

        inst.AnimState:SetBank(spec.bank)
        inst.AnimState:SetBuild(spec.build)
        inst.AnimState:PlayAnimation("mid", true)
        inst.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
        inst.AnimState:SetLayer(LAYER_BACKGROUND)
        inst.AnimState:SetSortOrder(2)
        inst.AnimState:SetRayTestOnBB(true)

        -- 标签设计：
        -- 1. structure：建筑身份；
        -- 2. bridge + 专属材质标签：统一交互与材质辨识；
        -- 3. groundpoundimmune：免疫熊獾/龙蝇/洞穴震地摧毁；
        -- 4. NOBLOCK：允许在桥头陆地紧邻处正常摆放光源或建筑，桥梁防重叠由 BridgeManager 精确管控；
        -- 5. 不挂 burnable / propagator：100% 免疫夏季自燃、闪电与火狗引燃。
        inst:AddTag("structure")
        inst:AddTag("bridge")
        inst:AddTag(spec.prefab_name)
        inst:AddTag("groundpoundimmune")
        inst:AddTag("NOBLOCK")

        inst.entity:SetCanSleep(true)

        inst:AddComponent("inspectable")

        inst:AddComponent("workable")
        inst.components.workable:SetWorkAction(ACTIONS.HAMMER)
        inst.components.workable:SetWorkLeft(spec.work_left or 4)
        inst.components.workable:SetOnWorkCallback(OnHammerWorked)
        inst.components.workable:SetOnFinishCallback(OnHammerFinished)

        -- 防 Boss / 洞穴落石 / 远古犀牛误拆保护：仅响应玩家主动锤拆
        local orig_worked_by = inst.components.workable.WorkedBy
        inst.components.workable.WorkedBy = function(self, worker, numworks)
            if not worker or not worker:HasTag("player") then
                return
            end
            return orig_worked_by(self, worker, numworks)
        end
        inst.components.workable.Destroy = function(self, destroyer)
            if destroyer and destroyer:HasTag("player") then
                if not self.destroyed then
                    self:WorkedBy(destroyer, self.workleft)
                    self.destroyed = true
                end
            end
        end

        inst.ConfigureSpan = ConfigureSpan
        inst.OnBuilt = OnBuilt
        inst.OnSave = OnSave
        inst.OnLoad = OnLoad
        inst.OnEntitySleep = OnEntitySleep
        inst.OnEntityWake = OnEntityWake
        inst.OnRemoveEntity = OnRemoveEntity

        -- 控制台直接 c_spawn 时的智能兜底初始化
        inst:DoTaskInTime(0, function()
            if not inst:IsValid() or inst._wb_cfg then
                return
            end
            local x, _, z = inst.Transform:GetWorldPosition()
            local player = GetPlayer()
            local ppos = player and player:GetPosition() or nil
            local span = BridgeManager.SolveSpan(x, z, ppos, spec.material)
            if span then
                ConfigureSpan(inst, span)
            else
                ConfigureSpan(inst, {
                    cx = x,
                    cz = z,
                    angle = inst.Transform:GetRotation(),
                    total_len = 6.0,
                    water_len = 3.3,
                })
            end
        end)

        return inst
    end
end

-- ============================================================================
-- 3. 两岸智能跨接预览器 Prefab 工厂（复用子实体池 + 22Hz 求解节流，兼容几何布局）
-- ============================================================================

local function ApplyPlacerTint(inst, is_valid)
    local r = is_valid and 0.25 or 0.75
    local g = is_valid and 0.75 or 0.25
    local b = 0.25
    inst.AnimState:SetAddColour(r, g, b, 1)
    inst.AnimState:SetMultColour(1, 1, 1, 0.82)
    local parts = inst._wb_parts
    if parts then
        for i = 1, #parts do
            local part = parts[i]
            if part:IsValid() and part.AnimState then
                part.AnimState:SetAddColour(r, g, b, 1)
                part.AnimState:SetMultColour(1, 1, 1, 0.82)
            end
        end
    end
end

function BridgePrefabCommon.MakePlacerFn(spec)
    local function BridgePlacerOnUpdate(self, dt)
        -- 若装有几何布局，清理其可能创建的网格辅助点，保持跨岸/跨渊动态预览干净清晰
        if self.RemoveBuildGrid then
            self:RemoveBuildGrid()
        end
        if self.tileinst and self.tileinst:IsValid() then
            self.tileinst:Hide()
        end
        if self.gridinst and self.gridinst:IsValid() then
            self.gridinst:Hide()
        end

        local player = GetPlayer()
        if not player then
            return
        end

        local ppos = player:GetPosition()
        local input_pt = nil
        if TheInput:ControllerAttached() then
            input_pt = Vector3(player.entity:LocalToWorldSpace(3.5, 0, 0))
        else
            input_pt = TheInput:GetWorldPosition()
        end

        local inst = self.inst
        local now = GetTime()
        local span = inst._wb_cached_span
        local need_solve = false

        if inst._wb_last_solve_t == nil then
            need_solve = true
        elseif (now - inst._wb_last_solve_t) >= PLACER_SOLVE_INTERVAL then
            local mdx = input_pt.x - (inst._wb_last_ix or 0)
            local mdz = input_pt.z - (inst._wb_last_iz or 0)
            if mdx * mdx + mdz * mdz >= 0.01 then
                need_solve = true
            end
        end

        if need_solve then
            inst._wb_last_solve_t = now
            inst._wb_last_ix = input_pt.x
            inst._wb_last_iz = input_pt.z
            span = BridgeManager.SolveSpan(input_pt.x, input_pt.z, ppos, spec.material)
            inst._wb_cached_span = span
        end

        if span and span.valid then
            self.can_build = true
            self.targetPos = Vector3(span.build_x, 0, span.build_z)
            BridgeManager.last_placer_span = span

            local prev = inst._wb_vis_sig
            if not prev
                or ABS(prev.cx - span.cx) > 0.02
                or ABS(prev.cz - span.cz) > 0.02
                or ABS(prev.angle - span.angle) > 0.2
                or ABS(prev.total_len - span.total_len) > 0.05
            then
                if not prev then
                    prev = {}
                    inst._wb_vis_sig = prev
                end
                prev.cx = span.cx
                prev.cz = span.cz
                prev.angle = span.angle
                prev.total_len = span.total_len
                UpdateBridgeVisuals(inst, spec, span.cx, span.cz, span.angle, span.total_len, span.water_len, true)
                ApplyPlacerTint(inst, true)
                inst._wb_last_tint_valid = true
            elseif inst._wb_last_tint_valid ~= true then
                ApplyPlacerTint(inst, true)
                inst._wb_last_tint_valid = true
            end
            inst:Show()
        else
            self.can_build = false
            self.targetPos = input_pt
            if BridgeManager.last_placer_span and BridgeManager.last_placer_span.material == spec.material then
                BridgeManager.last_placer_span = nil
            end

            local dx = input_pt.x - ppos.x
            local dz = input_pt.z - ppos.z
            local fallback_angle = (dx * dx + dz * dz > 0.01) and (math.atan2(-dz, dx) * RAD_TO_DEG) or 0
            local prev = inst._wb_vis_sig
            if not prev
                or ABS(prev.cx - input_pt.x) > 0.05
                or ABS(prev.cz - input_pt.z) > 0.05
                or ABS(prev.angle - fallback_angle) > 1.0
                or prev.total_len ~= 6.0
            then
                if not prev then
                    prev = {}
                    inst._wb_vis_sig = prev
                end
                prev.cx = input_pt.x
                prev.cz = input_pt.z
                prev.angle = fallback_angle
                prev.total_len = 6.0
                UpdateBridgeVisuals(inst, spec, input_pt.x, input_pt.z, fallback_angle, 6.0, 3.3, true)
                ApplyPlacerTint(inst, false)
                inst._wb_last_tint_valid = false
            elseif inst._wb_last_tint_valid ~= false then
                ApplyPlacerTint(inst, false)
                inst._wb_last_tint_valid = false
            end
            inst:Show()
        end
    end

    return function()
        local inst = CreateEntity()
        inst.persists = false
        inst.entity:AddTransform()
        inst.entity:AddAnimState()

        inst:AddTag("NOCLICK")
        inst:AddTag("NOBLOCK")
        inst:AddTag("FX")

        inst.AnimState:SetBank(spec.bank)
        inst.AnimState:SetBuild(spec.build)
        inst.AnimState:PlayAnimation("mid", true)
        inst.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
        inst.AnimState:SetLayer(LAYER_BACKGROUND)
        inst.AnimState:SetSortOrder(2)
        inst.AnimState:SetLightOverride(1)

        inst:AddComponent("placer")
        -- 实例级覆写 OnUpdate，优先级高于原型方法，与几何布局等任何 Placer Mod 100% 和平共处
        inst.components.placer.OnUpdate = BridgePlacerOnUpdate

        inst.OnRemoveEntity = ClearAllBridgeParts

        return inst
    end
end

return BridgePrefabCommon
