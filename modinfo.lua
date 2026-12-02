name = "跨水木桥与洞穴石桥"
description = "在「建筑」栏新增【木桥】与【石桥】，专为打通狭窄水面与洞穴/远古深渊而生：\n\n1. 双桥定位：木桥适用于地表狭窄水面；石桥由石砖筑就，既可跨越洞穴一层与远古二层的黑色深渊，也可用于地表水面。\n2. 两岸智能跨接（一键成桥）：预览时自动探测两侧最近岸线/崖壁，支持任意斜角对齐并随跨距自动伸缩桥面；仅在两端稳固着陆且不超过跨距上限时可建。\n3. 丝滑通行与护栏防坠：走上引桥自动放行海岸/深渊空气墙（木桥木板脚步声、石桥清脆石板脚步声），桥侧隐形物理护栏防止走偏；桥上丢弃物品稳留桥面不沉海、不进云层。\n4. 随从与动物全场景过桥：支持左键直点对岸，全面适配伏特羊、石虾、大象、皮弗娄牛、猪人、兔人、切斯特等常规及大型动物（半径 ≤ 1.0）的推赶、拉仇恨追击、驱赶逃跑与游荡过桥；同时保持护栏阻挡熊獾、座狼等超大型 Boss。\n5. 极致性能与防困死保护：零改地形存档、唤醒桥梁 AABB 快速剔除与离屏零物理负担；免疫自燃、雷击、地震落石与 Boss 破坏，仅可由玩家锤拆或分解法杖拆除。\n\n兼容本体 / 巨人国 / 海难 / 哈姆雷特，兼容「几何布局」与「附近取材制作」。"
author = "fuliez"
version = "1.2.0"
forumthread = ""

-- 饥荒单机版（含 WeGame / Steam 全 DLC）固定为 API Version 6
api_version = 6

dont_starve_compatible = true
reign_of_giants_compatible = true
shipwrecked_compatible = true
hamlet_compatible = true

icon_atlas = "modicon.xml"
icon = "modicon.tex"

configuration_options =
{
    {
        name = "max_water_span",
        label = "最大允许跨距",
        options =
        {
            { description = "2格地皮 (8)", data = 8 },
            { description = "3格地皮 (12)", data = 12 },
            { description = "4格地皮 (16 推荐)", data = 16 },
            { description = "5格地皮 (20)", data = 20 },
            { description = "6格地皮 (24)", data = 24 },
        },
        default = 16,
    },
    {
        name = "bridge_speed_mult",
        label = "桥面移速加成",
        options =
        {
            { description = "等同卵石路 (+30%)", data = "road" },
            { description = "轻快 (+15%)", data = 1.15 },
            { description = "疾行 (+50%)", data = 1.5 },
            { description = "关闭 (原版移速)", data = 1.0 },
        },
        default = "road",
    },
    {
        name = "monster_crossing",
        label = "敌对生物顺桥追击",
        options =
        {
            { description = "开启 (默认)", data = true },
            { description = "关闭 (仅玩家与随从)", data = false },
        },
        default = true,
    },
    {
        name = "tech_level",
        label = "解锁所需科技",
        options =
        {
            { description = "二本科技 (炼金引擎)", data = "science_two" },
            { description = "一本科技 (科学机器)", data = "science_one" },
            { description = "无需科技 (开局可造)", data = "none" },
        },
        default = "science_two",
    },
    {
        name = "recipe_cost",
        label = "建造材料消耗",
        options =
        {
            { description = "标准 (木4板2绳 / 石6砖)", data = "standard" },
            { description = "省料 (木2板1绳 / 石3砖)", data = "light" },
            { description = "加固 (木6板2绳2砖 / 石8砖2绳)", data = "heavy" },
        },
        default = "standard",
    },
}
