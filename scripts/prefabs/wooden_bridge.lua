local BridgeManager = require("bridge_manager")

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

local DEG_TO_RAD = math.pi / 180.0

-- ============================================================================
-- 辅助：清理与重建木桥子视觉段 & 两侧隐形护栏碰撞体
-- ============================================================================

local function ClearBridgeParts(inst)
    if inst._wb_parts then
        for _, part in ipairs(inst._wb_parts) do
            if part and part:IsValid() then
                part:Remove()
            end
        end
    end
    inst._wb_parts = {}

    if inst._wb_railings then
        for _, rail in ipairs(inst._wb_railings) do
            if rail and rail:IsValid() then
                rail:Remove()
            end
        end
    end
    inst._wb_railings = {}
end

local function SpawnDeckPart(root, anim_name, sort_order, wx, wz, rot_deg, is_clickable)
    local part = CreateEntity()
    part.persists = false
    part.entity:AddTransform()
    part.entity:AddAnimState()

    part.Transform:SetPosition(wx, 0, wz)
    part.Transform:SetRotation(rot_deg)

    part.AnimState:SetBank("wooden_bridge")
    part.AnimState:SetBuild("wooden_bridge")
    part.AnimState:PlayAnimation(anim_name, true)
    part.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
    part.AnimState:SetLayer(LAYER_BACKGROUND)
    part.AnimState:SetSortOrder(sort_order)
    part.AnimState:SetRayTestOnBB(true)

    part:AddTag("NOBLOCK")
    if is_clickable then
        part._wb_root = root
    else
        part:AddTag("NOCLICK")
        part:AddTag("FX")
    end

    table.insert(root._wb_parts, part)
    return part
end

local function SpawnPostPart(root, wx, wz)
    local post = CreateEntity()
    post.persists = false
    post.entity:AddTransform()
    post.entity:AddAnimState()

    post.Transform:SetPosition(wx, 0, wz)

    post.AnimState:SetBank("wooden_bridge")
    post.AnimState:SetBuild("wooden_bridge")
    post.AnimState:PlayAnimation("post", true)

    post:AddTag("NOCLICK")
    post:AddTag("NOBLOCK")
    post:AddTag("FX")

    table.insert(root._wb_parts, post)
    return post
end

local function SpawnRailingCollider(root, wx, wz)
    local rail = CreateEntity()
    rail.persists = false
    rail.entity:AddTransform()
    MakeObstaclePhysics(rail, 0.32, 2)
    -- 移除 blocker 标签并加上 NOBLOCK/NOCLICK，避免干扰鼠标取物与岸边建造判定，仅保留纯物理护栏阻挡
    rail:RemoveTag("blocker")
    rail:AddTag("NOCLICK")
    rail:AddTag("NOBLOCK")
    rail:AddTag("FX")
    rail:AddTag("bridge_railing")
    rail.Transform:SetPosition(wx, 0, wz)

    table.insert(root._wb_railings, rail)
    return rail
end

local function BuildBridgeAssembly(inst, cx, cz, angle, total_len, water_len, is_placer)
    ClearBridgeParts(inst)

    local rad = angle * DEG_TO_RAD
    local ux = math.cos(rad)
    local uz = -math.sin(rad)
    local px = -uz
    local pz = ux

    local half_len = total_len * 0.5
    local ramp_half = 0.76

    -- 主实体自身置于桥中心，承载中间主甲板段（SortOrder = 2）
    inst.Transform:SetPosition(cx, 0, cz)
    inst.Transform:SetRotation(angle)

    -- 计算两端引桥之间的净中段跨度，以主实体 (offset=0) 为对称中心向两侧成对排布 mid 甲板段
    local inner_span = math.max(0, total_len - ramp_half * 4.0)
    local half_inner = inner_span * 0.5
    if half_inner > 0.92 then
        local reach = half_inner - 0.82
        local pairs_count = math.max(1, math.ceil(reach / 1.85))
        local step = reach / pairs_count
        for p = 1, pairs_count do
            local offset_x = p * step
            SpawnDeckPart(
                inst,
                "mid",
                2,
                cx - ux * offset_x,
                cz - uz * offset_x,
                angle,
                not is_placer
            )
            SpawnDeckPart(
                inst,
                "mid",
                2,
                cx + ux * offset_x,
                cz + uz * offset_x,
                angle,
                not is_placer
            )
        end
    end

    -- 两端搭岸斜坡引桥（SortOrder = 3，压在 mid 两端之上，形成无缝过渡）
    local ramp_offset = math.max(0.76, half_len - ramp_half)
    SpawnDeckPart(
        inst,
        "ramp",
        3,
        cx - ux * ramp_offset,
        cz - uz * ramp_offset,
        angle,
        not is_placer
    )
    SpawnDeckPart(
        inst,
        "ramp",
        3,
        cx + ux * ramp_offset,
        cz + uz * ramp_offset,
        angle + 180.0,
        not is_placer
    )

    -- 四角桥头立柱与长桥中段桥墩立柱（3D 竖直遮挡层级）
    local post_x = math.max(0.55, half_len - 1.38)
    local post_z = 1.34
    SpawnPostPart(inst, cx - ux * post_x + px * post_z, cz - uz * post_x + pz * post_z)
    SpawnPostPart(inst, cx - ux * post_x - px * post_z, cz - uz * post_x - pz * post_z)
    SpawnPostPart(inst, cx + ux * post_x + px * post_z, cz + uz * post_x + pz * post_z)
    SpawnPostPart(inst, cx + ux * post_x - px * post_z, cz + uz * post_x - pz * post_z)

    if water_len >= 7.5 then
        local num_piers = math.floor(water_len / 5.5)
        for p = 1, num_piers do
            local frac = (p / (num_piers + 1)) - 0.5
            local pier_x = frac * water_len
            SpawnPostPart(inst, cx + ux * pier_x + px * post_z, cz + uz * pier_x + pz * post_z)
            SpawnPostPart(inst, cx + ux * pier_x - px * post_z, cz + uz * pier_x - pz * post_z)
        end
    end

    -- 实体建成后生成两侧连续重叠的隐形物理护栏（仅覆盖水面与岸唇，两端岸上敞开）
    if not is_placer then
        local rail_half_span = water_len * 0.5 + 0.35
        local rail_step = 0.54
        local count = math.max(2, math.ceil((rail_half_span * 2.0) / rail_step))
        local rail_z = BridgeManager.CORRIDOR_HALF_WIDTH + 0.30
        for i = 0, count do
            local lx = -rail_half_span + (i / count) * (rail_half_span * 2.0)
            SpawnRailingCollider(inst, cx + ux * lx + px * rail_z, cz + uz * lx + pz * rail_z)
            SpawnRailingCollider(inst, cx + ux * lx - px * rail_z, cz + uz * lx - pz * rail_z)
        end
    end
end

-- ============================================================================
-- 1. 建成态木桥实体 ("wooden_bridge")
-- ============================================================================

local function OnHammerWorked(inst, worker, workleft)
    if inst.SoundEmitter then
        inst.SoundEmitter:PlaySound("dontstarve/common/destroy_wood")
    end
    -- 敲击反馈闪烁
    inst.AnimState:SetAddColour(0.25, 0.2, 0.15, 0)
    for _, part in ipairs(inst._wb_parts or {}) do
        if part:IsValid() and part.AnimState then
            part.AnimState:SetAddColour(0.25, 0.2, 0.15, 0)
        end
    end
    inst:DoTaskInTime(0.12, function()
        if inst:IsValid() then
            inst.AnimState:SetAddColour(0, 0, 0, 0)
            for _, part in ipairs(inst._wb_parts or {}) do
                if part:IsValid() and part.AnimState then
                    part.AnimState:SetAddColour(0, 0, 0, 0)
                end
            end
        end
    end)
end

local function SpawnRefundLootSafely(inst, worker)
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

    local recipe = GetRecipe and GetRecipe("wooden_bridge") or nil
    local loot_pct = (TUNING and TUNING.HAMMER_LOOT_PERCENT) or 0.5
    if recipe and recipe.ingredients then
        for _, ing in ipairs(recipe.ingredients) do
            local refund_amt = math.max(1, math.ceil((ing.amount or 1) * loot_pct))
            for _ = 1, refund_amt do
                local loot = SpawnPrefab(ing.type)
                if loot then
                    loot.Transform:SetPosition(drop_x, 0, drop_z)
                    if loot.Physics then
                        local ang = math.random() * 2 * math.pi
                        loot.Physics:SetVel(1.5 * math.cos(ang), 6, 1.5 * math.sin(ang))
                    end
                end
            end
        end
    end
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

    SpawnRefundLootSafely(inst, worker)
    BridgeManager.UnregisterBridge(inst)
    inst:Remove()
end

local function ConfigureSpan(inst, span_data)
    local cx = span_data.cx
    local cz = span_data.cz
    local angle = span_data.angle or 0
    local total_len = span_data.total_len or 6.0
    local water_len = span_data.water_len or math.max(1.5, total_len - BridgeManager.SHORE_ANCHOR_INSET * 2.0)

    inst._wb_cfg = {
        cx = cx,
        cz = cz,
        angle = angle,
        total_len = total_len,
        water_len = water_len,
    }

    BuildBridgeAssembly(inst, cx, cz, angle, total_len, water_len, false)
    BridgeManager.RegisterBridge(inst, inst._wb_cfg)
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
    if inst.SoundEmitter then
        inst.SoundEmitter:PlaySound("dontstarve/common/place_structure_wood")
    end
end

local function OnEntitySleep(inst)
    BridgeManager.SetBridgeAwake(inst, false)
end

local function OnEntityWake(inst)
    BridgeManager.SetBridgeAwake(inst, true)
    local player = GetPlayer()
    if player then
        BridgeManager.UpdateEntityBridgeState(player)
    end
end

local function OnRemoveEntity(inst)
    ClearBridgeParts(inst)
    BridgeManager.UnregisterBridge(inst)
end

local function bridge_fn()
    local inst = CreateEntity()
    inst.entity:AddTransform()
    inst.entity:AddAnimState()
    inst.entity:AddSoundEmitter()

    local minimap = inst.entity:AddMiniMapEntity()
    minimap:SetIcon("wooden_bridge_map.tex")
    minimap:SetPriority(4)

    inst.AnimState:SetBank("wooden_bridge")
    inst.AnimState:SetBuild("wooden_bridge")
    inst.AnimState:PlayAnimation("mid", true)
    inst.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
    inst.AnimState:SetLayer(LAYER_BACKGROUND)
    inst.AnimState:SetSortOrder(2)
    inst.AnimState:SetRayTestOnBB(true)

    -- 标签设计：
    -- 1. structure：建筑身份；
    -- 2. groundpoundimmune：免疫熊獾/龙蝇等震地摧毁；
    -- 3. NOBLOCK：允许在桥头陆地紧邻处正常种植或摆放灯具，桥与桥重叠由 BridgeManager 精确管控；
    -- 4. 不挂 burnable / propagator：100% 免疫巨人国夏季自燃、闪电与火狗引燃。
    inst:AddTag("structure")
    inst:AddTag("wooden_bridge")
    inst:AddTag("groundpoundimmune")
    inst:AddTag("NOBLOCK")

    inst.entity:SetCanSleep(true)

    inst:AddComponent("inspectable")

    inst:AddComponent("workable")
    inst.components.workable:SetWorkAction(ACTIONS.HAMMER)
    inst.components.workable:SetWorkLeft(4)
    inst.components.workable:SetOnWorkCallback(OnHammerWorked)
    inst.components.workable:SetOnFinishCallback(OnHammerFinished)

    -- 防 Boss 误拆保护：仅响应玩家的锤子敲击，忽略巨鹿、熊獾、发条战车、火药与飓风破坏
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

    -- 控制台直接 c_spawn("wooden_bridge") 时的智能兜底初始化
    inst:DoTaskInTime(0, function()
        if not inst:IsValid() or inst._wb_cfg then
            return
        end
        local x, _, z = inst.Transform:GetWorldPosition()
        local player = GetPlayer()
        local ppos = player and player:GetPosition() or nil
        local span = BridgeManager.SolveSpan(x, z, ppos)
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

-- ============================================================================
-- 2. 两岸智能跨接预览器 ("wooden_bridge_placer")
--    实例级接管 Placer:OnUpdate，天然兼容「几何布局 (Geometric Placement)」
-- ============================================================================

local function ApplyPlacerTint(inst, is_valid)
    local r = is_valid and 0.25 or 0.75
    local g = is_valid and 0.75 or 0.25
    local b = 0.25
    inst.AnimState:SetAddColour(r, g, b, 1)
    inst.AnimState:SetMultColour(1, 1, 1, 0.82)
    for _, part in ipairs(inst._wb_parts or {}) do
        if part:IsValid() and part.AnimState then
            part.AnimState:SetAddColour(r, g, b, 1)
            part.AnimState:SetMultColour(1, 1, 1, 0.82)
        end
    end
end

local function BridgePlacerOnUpdate(self, dt)
    -- 若装有几何布局，首次更新时清理其可能创建的网格辅助点，保持跨岸动态预览干净清晰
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

    -- 鼠标未明显移动时直接复用上一帧求解结果，节省射线采样开销
    local inst = self.inst
    local span = inst._wb_cached_span
    local need_solve = true
    if inst._wb_last_ix and inst._wb_last_iz then
        local mdx = input_pt.x - inst._wb_last_ix
        local mdz = input_pt.z - inst._wb_last_iz
        if mdx * mdx + mdz * mdz < 0.01 then
            need_solve = false
        end
    end

    if need_solve then
        inst._wb_last_ix = input_pt.x
        inst._wb_last_iz = input_pt.z
        span = BridgeManager.SolveSpan(input_pt.x, input_pt.z, ppos)
        inst._wb_cached_span = span
    end

    if span and span.valid then
        self.can_build = true
        self.targetPos = Vector3(span.build_x, 0, span.build_z)
        BridgeManager.last_placer_span = span

        -- 仅当跨度或朝向发生变化时才重建预览子段
        local prev = inst._wb_vis_sig
        if not prev
            or math.abs(prev.cx - span.cx) > 0.02
            or math.abs(prev.cz - span.cz) > 0.02
            or math.abs(prev.angle - span.angle) > 0.2
            or math.abs(prev.total_len - span.total_len) > 0.05
        then
            inst._wb_vis_sig = {
                cx = span.cx,
                cz = span.cz,
                angle = span.angle,
                total_len = span.total_len,
            }
            BuildBridgeAssembly(inst, span.cx, span.cz, span.angle, span.total_len, span.water_len, true)
        end
        inst:Show()
        ApplyPlacerTint(inst, true)
    else
        self.can_build = false
        self.targetPos = input_pt
        BridgeManager.last_placer_span = nil

        local dx = input_pt.x - ppos.x
        local dz = input_pt.z - ppos.z
        local fallback_angle = (dx * dx + dz * dz > 0.01) and (math.atan2(-dz, dx) * (180.0 / math.pi)) or 0
        local prev = inst._wb_vis_sig
        if not prev
            or math.abs(prev.cx - input_pt.x) > 0.05
            or math.abs(prev.cz - input_pt.z) > 0.05
            or math.abs(prev.angle - fallback_angle) > 1.0
            or prev.total_len ~= 6.0
        then
            inst._wb_vis_sig = {
                cx = input_pt.x,
                cz = input_pt.z,
                angle = fallback_angle,
                total_len = 6.0,
            }
            BuildBridgeAssembly(inst, input_pt.x, input_pt.z, fallback_angle, 6.0, 3.3, true)
        end
        inst:Show()
        ApplyPlacerTint(inst, false)
    end
end

local function placer_fn()
    local inst = CreateEntity()
    inst.persists = false
    inst.entity:AddTransform()
    inst.entity:AddAnimState()

    inst:AddTag("NOCLICK")
    inst:AddTag("NOBLOCK")
    inst:AddTag("FX")

    inst.AnimState:SetBank("wooden_bridge")
    inst.AnimState:SetBuild("wooden_bridge")
    inst.AnimState:PlayAnimation("mid", true)
    inst.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
    inst.AnimState:SetLayer(LAYER_BACKGROUND)
    inst.AnimState:SetSortOrder(2)
    inst.AnimState:SetLightOverride(1)

    inst:AddComponent("placer")
    -- 实例级覆写 OnUpdate，优先级高于原型方法，与几何布局等任何 Placer Mod 100% 和平共处
    inst.components.placer.OnUpdate = BridgePlacerOnUpdate

    inst.OnRemoveEntity = ClearBridgeParts

    return inst
end

return Prefab("common/objects/wooden_bridge", bridge_fn, assets, prefabs),
       Prefab("common/wooden_bridge_placer", placer_fn, assets)
