name = "跨水木桥"
description = "在「建筑」栏新增【木桥】，专为打通两块陆地之间的狭窄水面而生：\n\n1. 两岸智能跨接（一键成桥）：预览时自动探测两侧最近海岸线，支持任意斜角对齐并随水宽自动伸缩桥面；仅在两端稳固搭岸且水宽在限制范围内时可建，杜绝半截烂尾桥或外海无限延伸。\n2. 丝滑通行与护栏防落水：走上引桥自动放行海岸空气墙并触发木板脚步声，桥侧内置隐形物理护栏防止走偏落水；桥上丢弃物品稳留桥面不沉海、不进云层。\n3. 左键直达与随从过桥：内置桥头-桥尾路点引导，左键点击对岸或带切斯特、猪人、格罗姆、牛群过河均可自动上桥直穿。\n4. 巨人国防困死保护：默认免疫夏季自燃、雷击引燃与巨鹿/熊獾拆毁，仅可由玩家用锤子主动拆除（桥上生物与物品自动安全退回岸边），大地图自带桥梁图标，100% 不改底层地形存档。\n\n兼容本体 / 巨人国 / 海难 / 哈姆雷特，兼容「几何布局」与「附近取材制作」。"
author = "fuliez"
version = "1.0.1"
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
        label = "最大允许跨水宽度",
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
            { description = "标准 (4木板+2绳子)", data = "standard" },
            { description = "省料 (2木板+1绳子)", data = "light" },
            { description = "加固 (6木板+2绳+2石砖)", data = "heavy" },
        },
        default = "standard",
    },
}
