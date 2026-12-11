-- ============================================================
-- Vago (叠迹) — 当前 Travel Footprint 全量数据库 DDL
-- 数据库：MySQL 8.0+  字符集：utf8mb4_unicode_ci
-- 一键重建：mysql -u <user> -p <database> < docs/database/db_schema.sql
-- 注意：本脚本会 DROP 并重建下列所有表，仅用于全新本地数据库。
--
-- 表创建顺序：
--   1. users              用户主表
--   2. user_oauth_bindings 第三方登录绑定
--   3. user_settings      用户偏好设置
--   4. travel_preferences 用户明确旅行偏好
--   5. trips              正式行程
--   6. plans              旅行计划（草稿）
--   7. guides             旅游攻略
--   8. knowledge_sources  个人知识来源
--   9. itinerary_days     每日行程主表
--  10. itinerary_spots    每日景点/活动
--  11. travel_footprints 统一旅行足迹点位（自动 GPS / 手动打卡）
--  12. travel_memories    Grounded Travel Memory
--  13. transport_legs     飞行和火车行程（在 trips 之后创建）
-- ============================================================

SET NAMES utf8mb4;
SET FOREIGN_KEY_CHECKS = 0;

-- ------------------------------------------------------------
-- 清空旧表（按依赖逆序 DROP，重建时幂等）
-- ------------------------------------------------------------
DROP TABLE IF EXISTS transport_legs;
DROP TABLE IF EXISTS travel_footprints;
DROP TABLE IF EXISTS travel_memories;
DROP TABLE IF EXISTS itinerary_spots;
DROP TABLE IF EXISTS itinerary_days;
DROP TABLE IF EXISTS guides;
DROP TABLE IF EXISTS knowledge_sources;
DROP TABLE IF EXISTS plans;
DROP TABLE IF EXISTS trips;
DROP TABLE IF EXISTS user_settings;
DROP TABLE IF EXISTS travel_preferences;
DROP TABLE IF EXISTS user_oauth_bindings;
DROP TABLE IF EXISTS users;

-- ============================================================
-- 模块一：用户与认证
-- ============================================================

-- ------------------------------------------------------------
-- 用户主表（users）
-- status: 1=正常 2=封禁 3=注销中
-- ------------------------------------------------------------
CREATE TABLE users (
    id              BIGINT UNSIGNED NOT NULL AUTO_INCREMENT      COMMENT '自增主键',
    uuid            CHAR(36)        NOT NULL                     COMMENT '对外业务 ID（UUID v4）',
    phone           VARCHAR(20)     DEFAULT NULL                 COMMENT '手机号（E.164 格式，如 +8613800138000）',
    email           VARCHAR(128)    DEFAULT NULL                 COMMENT '邮箱（可选）',
    nickname        VARCHAR(64)     NOT NULL                     COMMENT '昵称',
    avatar_oss_key  VARCHAR(512)    DEFAULT NULL                 COMMENT '头像 OSS 路径',
    plan_type       TINYINT         NOT NULL DEFAULT 0           COMMENT '订阅套餐：0=免费版 1=付费版',
    article_quota   SMALLINT        NOT NULL DEFAULT 50          COMMENT '攻略库配额上限（免费版50条）',
    ai_calls_today  SMALLINT        NOT NULL DEFAULT 0           COMMENT '今日 AI 调用次数（Redis 主要计数，此字段为日终归档）',
    status          TINYINT         NOT NULL DEFAULT 1           COMMENT '账户状态：1=正常 2=封禁 3=注销中',
    created_at      DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at      DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
    deleted_at      DATETIME(3)     DEFAULT NULL                 COMMENT '注销时间（软删除）',

    PRIMARY KEY (id),
    UNIQUE KEY uk_uuid              (uuid),
    UNIQUE KEY uk_phone             (phone),
    UNIQUE KEY uk_email             (email),
    INDEX      idx_status_created   (status, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='用户主表';


-- ------------------------------------------------------------
-- 第三方登录绑定（user_oauth_bindings）
-- provider: wechat / apple / google
-- ------------------------------------------------------------
CREATE TABLE user_oauth_bindings (
    id              BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    user_id         BIGINT UNSIGNED NOT NULL                     COMMENT '关联 users.id',
    provider        VARCHAR(32)     NOT NULL                     COMMENT '登录方：wechat / apple / google',
    open_id         VARCHAR(128)    NOT NULL                     COMMENT '第三方平台用户唯一 ID',
    access_token    VARCHAR(512)    DEFAULT NULL                 COMMENT '最新 Access Token（加密存储）',
    expires_at      DATETIME(3)     DEFAULT NULL                 COMMENT 'Token 过期时间',
    created_at      DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at      DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),

    PRIMARY KEY (id),
    UNIQUE KEY uk_provider_openid   (provider, open_id),
    INDEX      idx_user_id          (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='第三方登录绑定';


-- ------------------------------------------------------------
-- 用户偏好设置（user_settings）
-- 与 users 一对一，user_id 即主键
-- ------------------------------------------------------------
CREATE TABLE user_settings (
    user_id                 BIGINT UNSIGNED NOT NULL             COMMENT '关联 users.id，一对一',
    gps_mode                TINYINT         NOT NULL DEFAULT 1   COMMENT 'GPS 采集模式：0=省电 1=标准 2=精细',
    fog_unlock_radius_m     SMALLINT        NOT NULL DEFAULT 300 COMMENT '迷雾解锁半径（米）',
    default_visibility      TINYINT         NOT NULL DEFAULT 0   COMMENT '存档默认可见性：0=私密 1=链接可见 2=公开',
    language                VARCHAR(10)     NOT NULL DEFAULT 'zh-CN',
    timezone                VARCHAR(64)     NOT NULL DEFAULT 'Asia/Shanghai',
    notification_checkin    TINYINT         NOT NULL DEFAULT 1   COMMENT '行程结束提醒开关',
    updated_at              DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),

    PRIMARY KEY (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='用户偏好设置（一对一）';


-- ------------------------------------------------------------
-- 用户明确旅行偏好（travel_preferences）
-- 不存储模型推断的偏好信号；所有字段均由用户主动维护。
-- ------------------------------------------------------------
CREATE TABLE travel_preferences (
    user_uuid       VARCHAR(36)     NOT NULL                     COMMENT '归属 users.uuid，一位用户一份明确偏好',
    pace            VARCHAR(32)     DEFAULT NULL                 COMMENT '旅行节奏，如 leisurely / balanced / packed',
    budget_level    VARCHAR(32)     DEFAULT NULL                 COMMENT '预算倾向，如 budget / mid / premium',
    interests       TEXT            DEFAULT NULL                 COMMENT '兴趣标签 JSON 数组',
    notes           TEXT            DEFAULT NULL                 COMMENT '用户补充的旅行偏好或约束',
    created_at      DATETIME        NOT NULL                     COMMENT '创建时间（UTC）',
    updated_at      DATETIME        NOT NULL                     COMMENT '更新时间（UTC）',

    PRIMARY KEY (user_uuid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='用户明确旅行偏好';


-- ============================================================
-- 模块二：旅行核心业务
-- ============================================================

-- ------------------------------------------------------------
-- 正式行程表（trips）
-- status: 1=未开始 2=进行中 3=已结束
-- ------------------------------------------------------------
CREATE TABLE trips (
    id              BIGINT          NOT NULL AUTO_INCREMENT      COMMENT '自增主键',
    uuid            VARCHAR(32)     NOT NULL                     COMMENT '对外业务 ID',
    user_uuid       VARCHAR(32)     NOT NULL                     COMMENT '归属用户 UUID',
    title           VARCHAR(100)    NOT NULL                     COMMENT '行程标题',
    destination     VARCHAR(200)    DEFAULT NULL                 COMMENT '主目的地',
    cover_image_key VARCHAR(500)    DEFAULT NULL                 COMMENT '封面图 OSS Key',
    start_date      DATE            NOT NULL                     COMMENT '出发日期',
    end_date        DATE            NOT NULL                     COMMENT '返回日期',
    status          TINYINT         NOT NULL DEFAULT 1           COMMENT '状态：1=未开始 2=进行中 3=已结束',
    created_at      DATETIME(3)     NOT NULL                     COMMENT '创建时间',
    updated_at      DATETIME(3)     NOT NULL                     COMMENT '更新时间',
    deleted_at      DATETIME(3)     DEFAULT NULL                 COMMENT '软删除时间（NULL=未删除）',

    PRIMARY KEY (id),
    UNIQUE KEY uk_trips_uuid        (uuid),
    INDEX      idx_trips_user_uuid  (user_uuid),
    INDEX      idx_trips_start_date (start_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='行程表';


-- ------------------------------------------------------------
-- 交通行程表（transport_legs）
-- 用户的飞行和火车；时间保存为 UTC，时差单独保存用于显示当地时间
-- ------------------------------------------------------------
CREATE TABLE transport_legs (
    id                           INT           NOT NULL AUTO_INCREMENT    COMMENT '自增主键',
    uuid                         VARCHAR(32)   NOT NULL                   COMMENT '客户端生成的交通行程编号',
    user_uuid                    VARCHAR(32)   NOT NULL                   COMMENT '归属用户 UUID',
    trip_uuid                    VARCHAR(32)   NOT NULL                   COMMENT '关联正式行程 UUID',
    mode                         VARCHAR(16)   NOT NULL                   COMMENT 'FLIGHT 或 TRAIN',
    carrier                      VARCHAR(100)  DEFAULT NULL               COMMENT '航空公司 ICAO 代码或铁路公司',
    service_number               VARCHAR(32)   DEFAULT NULL               COMMENT '航班号或车次',
    departure_place              VARCHAR(200)  NOT NULL                   COMMENT '出发机场三字码或车站',
    departure_latitude           DOUBLE        DEFAULT NULL               COMMENT '出发地 WGS-84 纬度',
    departure_longitude          DOUBLE        DEFAULT NULL               COMMENT '出发地 WGS-84 经度',
    departure_at                 DATETIME      NOT NULL                   COMMENT '出发时间（UTC）',
    departure_utc_offset_minutes SMALLINT      NOT NULL                   COMMENT '出发地当时的时差',
    arrival_place                VARCHAR(200)  NOT NULL                   COMMENT '到达机场三字码或车站',
    arrival_latitude             DOUBLE        DEFAULT NULL               COMMENT '到达地 WGS-84 纬度',
    arrival_longitude            DOUBLE        DEFAULT NULL               COMMENT '到达地 WGS-84 经度',
    arrival_at                   DATETIME      NOT NULL                   COMMENT '到达时间（UTC）',
    arrival_utc_offset_minutes   SMALLINT      NOT NULL                   COMMENT '到达地当时的时差',
    cabin_class                  VARCHAR(32)   DEFAULT NULL               COMMENT '舱位或席别',
    seat_number                  VARCHAR(16)   DEFAULT NULL               COMMENT '座位号',
    seat_type                    VARCHAR(32)   DEFAULT NULL               COMMENT '靠窗、过道等',
    aircraft_type                VARCHAR(64)   DEFAULT NULL               COMMENT '机型，仅飞行使用',
    price                        DECIMAL(10,2) DEFAULT NULL               COMMENT '票价',
    currency                     VARCHAR(3)    DEFAULT NULL               COMMENT '币种三位代码',
    notes                        TEXT          DEFAULT NULL               COMMENT '备注',
    data_source                  VARCHAR(24)   NOT NULL DEFAULT 'VAGO'    COMMENT '记录来自哪个 App',
    import_batch_uuid            VARCHAR(32)   DEFAULT NULL               COMMENT '属于哪一次导入，用于撤销',
    created_at                   DATETIME(3)   NOT NULL                   COMMENT '创建时间',
    updated_at                   DATETIME(3)   NOT NULL                   COMMENT '更新时间',
    deleted_at                   DATETIME(3)   DEFAULT NULL               COMMENT '软删除时间（NULL=未删除）',

    PRIMARY KEY (id),
    UNIQUE KEY uk_transport_legs_user_uuid (user_uuid, uuid),
    INDEX      idx_transport_legs_trip_departure (trip_uuid, departure_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='用户的飞行和火车行程';


-- ------------------------------------------------------------
-- 旅行计划表（plans）
-- 草稿态，可转为正式行程
-- status: 0=草稿 1=已转为正式行程
-- ------------------------------------------------------------
CREATE TABLE plans (
    id                  BIGINT          NOT NULL AUTO_INCREMENT  COMMENT '自增主键',
    uuid                VARCHAR(32)     NOT NULL                 COMMENT '对外业务 ID',
    user_uuid           VARCHAR(32)     NOT NULL                 COMMENT '归属用户 UUID',
    title               VARCHAR(100)    NOT NULL                 COMMENT '计划标题',
    destination         VARCHAR(200)    DEFAULT NULL             COMMENT '目标地点',
    start_date          DATE            DEFAULT NULL             COMMENT '计划出发日期（可空）',
    end_date            DATE            DEFAULT NULL             COMMENT '计划返回日期（可空）',
    budget              DECIMAL(10,2)   DEFAULT NULL             COMMENT '费用预算',
    budget_currency     VARCHAR(3)      NOT NULL DEFAULT 'CNY'   COMMENT '货币单位',
    notes               TEXT            DEFAULT NULL             COMMENT '备注/草稿内容',
    converted_trip_uuid VARCHAR(32)     DEFAULT NULL             COMMENT '已转换的行程 UUID',
    status              TINYINT         NOT NULL DEFAULT 0       COMMENT '状态：0=草稿 1=已转换',
    created_at          DATETIME(3)     NOT NULL                 COMMENT '创建时间',
    updated_at          DATETIME(3)     NOT NULL                 COMMENT '更新时间',
    deleted_at          DATETIME(3)     DEFAULT NULL             COMMENT '软删除时间',

    PRIMARY KEY (id),
    UNIQUE KEY uk_plans_uuid        (uuid),
    INDEX      idx_plans_user_uuid  (user_uuid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='旅行计划表（草稿）';


-- ------------------------------------------------------------
-- 旅游攻略表（guides）
-- status: 0=草稿 1=已发布
-- ------------------------------------------------------------
CREATE TABLE guides (
    id              BIGINT          NOT NULL AUTO_INCREMENT      COMMENT '自增主键',
    uuid            VARCHAR(32)     NOT NULL                     COMMENT '对外业务 ID',
    user_uuid       VARCHAR(32)     NOT NULL                     COMMENT '归属用户 UUID',
    title           VARCHAR(100)    NOT NULL                     COMMENT '攻略标题',
    destination     VARCHAR(200)    DEFAULT NULL                 COMMENT '目的地',
    cover_image_key VARCHAR(500)    DEFAULT NULL                 COMMENT '封面图 OSS Key',
    image_keys      TEXT            DEFAULT NULL                 COMMENT '图片列表（JSON 数组）',
    content         MEDIUMTEXT      NOT NULL                     COMMENT '攻略正文',
    tags            VARCHAR(500)    DEFAULT NULL                 COMMENT '标签列表（JSON 数组）',
    view_count      INT             NOT NULL DEFAULT 0           COMMENT '浏览量',
    like_count      INT             NOT NULL DEFAULT 0           COMMENT '点赞数',
    status          TINYINT         NOT NULL DEFAULT 1           COMMENT '状态：0=草稿 1=已发布',
    ai_status       TINYINT         DEFAULT NULL                 COMMENT 'RAG 向量化状态：NULL=草稿未索引 0=PENDING 1=INDEXING 2=INDEXED 3=FAILED',
    created_at      DATETIME(3)     NOT NULL                     COMMENT '创建时间',
    updated_at      DATETIME(3)     NOT NULL                     COMMENT '更新时间',
    deleted_at      DATETIME(3)     DEFAULT NULL                 COMMENT '软删除时间',

    PRIMARY KEY (id),
    UNIQUE KEY uk_guides_uuid           (uuid),
    INDEX      idx_guides_user_uuid     (user_uuid),
    INDEX      idx_guides_status_ctime  (status, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='旅游攻略表';

-- ------------------------------------------------------------
-- 个人知识来源表（knowledge_sources）
-- 不承载点赞、浏览、发布、发现或收藏夹等社区语义。
-- ------------------------------------------------------------
CREATE TABLE knowledge_sources (
    id                BIGINT          NOT NULL AUTO_INCREMENT      COMMENT '自增主键',
    uuid              VARCHAR(32)     NOT NULL                     COMMENT '对外业务 ID',
    user_uuid         VARCHAR(36)     NOT NULL                     COMMENT '归属 users.uuid',
    title             VARCHAR(100)    NOT NULL                     COMMENT '资料标题',
    source_type       VARCHAR(16)     NOT NULL                     COMMENT '来源方式：TEXT / URL / FILE',
    origin_url        VARCHAR(2048)   DEFAULT NULL                 COMMENT 'URL 原始地址',
    original_filename VARCHAR(255)    DEFAULT NULL                 COMMENT '原始文件名',
    mime_type         VARCHAR(128)    DEFAULT NULL                 COMMENT '文件或文本 MIME 类型',
    storage_key       VARCHAR(512)    DEFAULT NULL                 COMMENT '原始文件 storage key',
    content_text      MEDIUMTEXT      DEFAULT NULL                 COMMENT '当前可阅读/索引的提取文本',
    destination       VARCHAR(200)    DEFAULT NULL                 COMMENT '旅行目的地辅助标签',
    tags              TEXT            DEFAULT NULL                 COMMENT '用户标签 JSON 数组',
    parse_status      VARCHAR(16)     NOT NULL                     COMMENT 'PENDING / PARSING / READY / FAILED',
    parse_error       VARCHAR(1000)   DEFAULT NULL                 COMMENT '最近解析错误',
    index_status      VARCHAR(16)     NOT NULL                     COMMENT 'NOT_INDEXED / PENDING / INDEXING / INDEXED / FAILED',
    index_error       VARCHAR(1000)   DEFAULT NULL                 COMMENT '最近索引错误',
    created_at        DATETIME(3)     NOT NULL                     COMMENT '创建时间',
    updated_at        DATETIME(3)     NOT NULL                     COMMENT '更新时间',
    deleted_at        DATETIME(3)     DEFAULT NULL                 COMMENT '软删除时间',

    PRIMARY KEY (id),
    UNIQUE KEY uk_knowledge_sources_uuid (uuid),
    INDEX      idx_knowledge_sources_user_uuid (user_uuid),
    INDEX      idx_knowledge_sources_user_ctime (user_uuid, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='用户个人旅行知识来源';


-- ============================================================
-- 模块三：每日行程（Itinerary）
-- ============================================================

-- ------------------------------------------------------------
-- 每日行程主表（itinerary_days）
--
-- ref_type: 1=行程(trip)  2=计划(plan)
-- ref_uuid: 对应 trips.uuid 或 plans.uuid
--
-- 同一 ref 下同一日期只保留一条记录；当天的景点、交通和备注均归入该日程。
-- ------------------------------------------------------------
CREATE TABLE itinerary_days (
    id              BIGINT          NOT NULL AUTO_INCREMENT      COMMENT '自增主键',
    uuid            VARCHAR(32)     NOT NULL                     COMMENT '对外业务 ID',
    ref_uuid        VARCHAR(32)     NOT NULL                     COMMENT '所属行程/计划 UUID',
    ref_type        TINYINT         NOT NULL                     COMMENT '归属类型：1=行程 2=计划',
    day_date        DATE            NOT NULL                     COMMENT '当日日期',
    day_index       SMALLINT        NOT NULL                     COMMENT '第几天（1起始，支持长行程）',
    transportation  VARCHAR(200)    DEFAULT NULL                 COMMENT '出行方式（飞机/高铁/自驾…）',
    accommodation   VARCHAR(300)    DEFAULT NULL                 COMMENT '住宿地点/酒店名称',
    meal_breakfast  VARCHAR(200)    DEFAULT NULL                 COMMENT '早餐地点',
    meal_lunch      VARCHAR(200)    DEFAULT NULL                 COMMENT '午餐地点',
    meal_dinner     VARCHAR(200)    DEFAULT NULL                 COMMENT '晚餐地点',
    budget_day      DECIMAL(10,2)   DEFAULT NULL                 COMMENT '当日预算',
    notes           TEXT            DEFAULT NULL                 COMMENT '当日备注/提醒',
    created_at      DATETIME(3)     NOT NULL                     COMMENT '创建时间',
    updated_at      DATETIME(3)     NOT NULL                     COMMENT '更新时间',

    PRIMARY KEY (id),
    UNIQUE KEY uk_day_uuid  (uuid),
    UNIQUE KEY uk_day_ref_date (ref_uuid, ref_type, day_date),
    INDEX      idx_day_ref  (ref_uuid, ref_type)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='每日行程主表';


-- ------------------------------------------------------------
-- 景点/打卡点表（itinerary_spots）
--
-- category: 0=景点 1=餐厅/美食 2=购物 3=娱乐/活动 4=交通中转 5=其他
-- ------------------------------------------------------------
CREATE TABLE itinerary_spots (
    id               BIGINT         NOT NULL AUTO_INCREMENT      COMMENT '自增主键',
    uuid             VARCHAR(32)    NOT NULL                     COMMENT '对外业务 ID',
    day_uuid         VARCHAR(32)    NOT NULL                     COMMENT '所属 itinerary_days.uuid',
    name             VARCHAR(100)   NOT NULL                     COMMENT '景点/地点名称',
    address          VARCHAR(300)   DEFAULT NULL                 COMMENT '详细地址',
    category         TINYINT        NOT NULL DEFAULT 0           COMMENT '类别：0=景点 1=餐厅 2=购物 3=娱乐 4=中转 5=其他',
    sort_order       INT            NOT NULL DEFAULT 0           COMMENT '自定义排序（升序）',
    duration_minutes INT            DEFAULT NULL                 COMMENT '预计停留时长（分钟）',
    notes            VARCHAR(500)   DEFAULT NULL                 COMMENT '备注',
    created_at       DATETIME(3)    NOT NULL                     COMMENT '创建时间',
    updated_at       DATETIME(3)    NOT NULL                     COMMENT '更新时间',

    PRIMARY KEY (id),
    UNIQUE KEY uk_spot_uuid (uuid),
    INDEX      idx_spot_day (day_uuid, sort_order)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='每日景点/活动表';


-- ============================================================
-- 模块四：旅行足迹点位
-- ============================================================

-- ------------------------------------------------------------
-- 统一旅行足迹点位（travel_footprints）
-- 自动 GPS 与手动打卡共享事实基础；footprint_type 区分采集方式并保留打卡语义。
-- 不建立外键：当前 Trip / User 跨迁移阶段仍由业务层做归属校验。
-- ------------------------------------------------------------
CREATE TABLE travel_footprints (
    id              INT             NOT NULL AUTO_INCREMENT      COMMENT '自增主键',
    uuid            VARCHAR(32)     NOT NULL                     COMMENT '服务端旅行足迹 UUID',
    client_event_uuid VARCHAR(64)   NOT NULL                     COMMENT '客户端生成的稳定事件键',
    user_uuid       VARCHAR(32)     NOT NULL                     COMMENT '归属用户 UUID',
    trip_uuid       VARCHAR(32)     NOT NULL                     COMMENT '关联正式行程 UUID',
    footprint_type  VARCHAR(24)     NOT NULL                     COMMENT 'AUTO_GPS、MANUAL_CHECKIN 或 VISIT',
    latitude        DOUBLE          NOT NULL                     COMMENT 'WGS-84 纬度',
    longitude       DOUBLE          NOT NULL                     COMMENT 'WGS-84 经度',
    accuracy_m      FLOAT           DEFAULT NULL                 COMMENT '自动 GPS 的水平定位精度（米）',
    speed_mps       FLOAT           DEFAULT NULL                 COMMENT '自动 GPS 的移动速度（米/秒）',
    tracking_segment_uuid VARCHAR(36) DEFAULT NULL               COMMENT '连续前台记录段 UUID；非记录时打卡可为空',
    location_name   VARCHAR(256)    DEFAULT NULL                 COMMENT '手动打卡的地点名称',
    note            TEXT            DEFAULT NULL                 COMMENT '手动打卡的旅行笔记',
    occurred_at     DATETIME        NOT NULL                     COMMENT '足迹点位实际发生时间（UTC）',
    created_at      DATETIME        NOT NULL                     COMMENT '服务端持久化时间（UTC）',
    ended_at        DATETIME        DEFAULT NULL                 COMMENT '到访的离开时间（UTC）；GPS 和打卡为空',
    address         VARCHAR(512)    DEFAULT NULL                 COMMENT '来源文件给出的到访地址原文',
    data_source     VARCHAR(24)     NOT NULL DEFAULT 'VAGO'      COMMENT '记录来自哪个 App',
    import_batch_uuid VARCHAR(32)   DEFAULT NULL                 COMMENT '属于哪一次导入，用于撤销',

    PRIMARY KEY (id),
    UNIQUE KEY uk_travel_footprints_uuid        (uuid),
    UNIQUE KEY uk_travel_footprints_user_client (user_uuid, client_event_uuid),
    INDEX      idx_travel_footprints_user_uuid  (user_uuid),
    INDEX      idx_travel_footprints_trip_occurred_at (trip_uuid, occurred_at),
    INDEX      idx_travel_footprints_user_batch (user_uuid, import_batch_uuid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='用户旅行足迹点位事实';


-- ============================================================
-- 模块五：Grounded Travel Memory
-- ============================================================

-- ------------------------------------------------------------
-- 旅行回忆（travel_memories）
-- fact_snapshot 是从 Trip / Itinerary / TravelFootprint 生成的可追溯事实；
-- narrative 是用户可编辑叙事，不能覆盖原始旅行事实。
-- ------------------------------------------------------------
CREATE TABLE travel_memories (
    id                  INT             NOT NULL AUTO_INCREMENT  COMMENT '自增主键',
    uuid                VARCHAR(32)     NOT NULL                 COMMENT '对外业务 ID',
    user_uuid           VARCHAR(36)     NOT NULL                 COMMENT '归属 users.uuid',
    trip_uuid           VARCHAR(32)     NOT NULL                 COMMENT '对应已结束行程 UUID',
    title               VARCHAR(100)    NOT NULL                 COMMENT '用户可编辑回忆标题',
    fact_snapshot       TEXT            NOT NULL                 COMMENT '结构化旅行事实 JSON 快照',
    narrative           TEXT            DEFAULT NULL             COMMENT '可编辑回忆叙事，不等同原始事实',
    facts_refreshed_at  DATETIME        NOT NULL                 COMMENT '事实快照最近刷新时间（UTC）',
    created_at          DATETIME        NOT NULL                 COMMENT '创建时间（UTC）',
    updated_at          DATETIME        NOT NULL                 COMMENT '更新时间（UTC）',

    PRIMARY KEY (id),
    UNIQUE KEY uk_travel_memories_uuid      (uuid),
    UNIQUE KEY uk_travel_memories_user_trip (user_uuid, trip_uuid),
    INDEX      idx_travel_memories_user_uuid (user_uuid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='基于旅行事实的个人回忆';


-- ============================================================
-- 模块六：Agent 对话历史
-- ============================================================

-- ------------------------------------------------------------
-- Agent 会话（agent_conversations）
-- 每个用户可保存多段独立对话；两个开关记录用户本段会话的授权选择。
-- ------------------------------------------------------------
CREATE TABLE agent_conversations (
    id                   INT             NOT NULL AUTO_INCREMENT  COMMENT '自增主键',
    uuid                 VARCHAR(32)     NOT NULL                 COMMENT '对外会话 UUID',
    user_uuid            VARCHAR(36)     NOT NULL                 COMMENT '归属 users.uuid',
    title                VARCHAR(120)    NOT NULL                 COMMENT '首条问题自动生成或用户指定的会话标题',
    use_rag              BOOLEAN         NOT NULL DEFAULT TRUE    COMMENT '是否允许个人知识语义检索',
    use_personal_context BOOLEAN         NOT NULL DEFAULT TRUE    COMMENT '是否允许读取旅行结构化上下文',
    created_at           DATETIME        NOT NULL                 COMMENT '创建时间（UTC）',
    updated_at           DATETIME        NOT NULL                 COMMENT '最近活跃时间（UTC）',

    PRIMARY KEY (id),
    UNIQUE KEY uk_agent_conversations_uuid (uuid),
    INDEX idx_agent_conversations_user_uuid (user_uuid),
    INDEX idx_agent_conversations_user_updated (user_uuid, updated_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='用户持久化 Agent 对话';

-- ------------------------------------------------------------
-- Agent 消息（agent_messages）
-- 保存用户与 Agent 的可回放文本、公开引用、上下文标签、执行事件和结构化计划展示数据。
-- ------------------------------------------------------------
CREATE TABLE agent_messages (
    id                INT             NOT NULL AUTO_INCREMENT  COMMENT '自增排序主键',
    uuid              VARCHAR(32)     NOT NULL                 COMMENT '对外消息 UUID',
    conversation_uuid VARCHAR(32)     NOT NULL                 COMMENT '所属 agent_conversations.uuid',
    role              VARCHAR(16)     NOT NULL                 COMMENT 'user 或 assistant',
    content           TEXT            NOT NULL                 COMMENT '消息正文',
    sources           TEXT            DEFAULT NULL             COMMENT '个人知识引用 JSON',
    context_labels    TEXT            DEFAULT NULL             COMMENT '本轮已读取上下文类别 JSON',
    agent_events      TEXT            DEFAULT NULL             COMMENT '可展示 Agent 执行事件 JSON，不含模型推理',
    structured_plan   TEXT            DEFAULT NULL             COMMENT '可保存行程的结构化计划 JSON',
    created_at        DATETIME        NOT NULL                 COMMENT '创建时间（UTC）',

    PRIMARY KEY (id),
    UNIQUE KEY uk_agent_messages_uuid (uuid),
    INDEX idx_agent_messages_conversation_uuid (conversation_uuid),
    INDEX idx_agent_messages_conversation_id (conversation_uuid, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='Agent 对话消息回放记录';

-- ------------------------------------------------------------
-- 规划候选版本（plan_proposals）
-- 与正式 plans/trips 分离；阶段 2 只持久化与回读，不代表约束已通过或用户已确认。
-- ------------------------------------------------------------
CREATE TABLE plan_proposals (
    id                     INT             NOT NULL AUTO_INCREMENT COMMENT '内部排序主键',
    uuid                   VARCHAR(32)     NOT NULL                COMMENT '服务端生成的候选 UUID',
    user_uuid              VARCHAR(36)     NOT NULL                COMMENT '归属 users.uuid',
    conversation_uuid      VARCHAR(32)     NOT NULL                COMMENT '所属 Agent 会话 UUID',
    version                INT             NOT NULL                COMMENT '会话内从 1 开始的候选版本',
    idempotency_key        VARCHAR(128)    NOT NULL                COMMENT '同一会话内的请求幂等键',
    request_fingerprint    VARCHAR(64)     NOT NULL                COMMENT '请求内容 SHA-256，用于拒绝幂等键复用冲突',
    target_kind            VARCHAR(16)     NOT NULL                COMMENT 'new_plan 或 draft_plan',
    target_plan_uuid       VARCHAR(32)     DEFAULT NULL            COMMENT '编辑草稿时指向的正式 Plan UUID',
    target_plan_updated_at DATETIME        DEFAULT NULL            COMMENT '候选创建时目标 Plan 的更新时间快照',
    status                 VARCHAR(32)     NOT NULL                COMMENT 'VALIDATED、BLOCKED 或旧版本 PENDING_VALIDATION',
    brief                  JSON            NOT NULL                COMMENT '规划目标及约束的原始结构化数据',
    content                JSON            NOT NULL                COMMENT '地点、路线、警告等完整候选内容',
    source_system          VARCHAR(32)     NOT NULL                COMMENT '来源系统；公开接口固定为 vago',
    source_ref             JSON            DEFAULT NULL            COMMENT '后续历史导入使用的原始来源 ID 映射',
    validation_result      JSON            DEFAULT NULL            COMMENT '确定性时间线与约束校验结果',
    validated_at           DATETIME        DEFAULT NULL            COMMENT '最近一次校验时间（UTC）',
    created_at             DATETIME        NOT NULL                COMMENT '创建时间（UTC）',

    PRIMARY KEY (id),
    UNIQUE KEY uk_plan_proposals_uuid (uuid),
    UNIQUE KEY uk_plan_proposals_conversation_version (conversation_uuid, version),
    UNIQUE KEY uk_plan_proposals_conversation_key (conversation_uuid, idempotency_key),
    INDEX idx_plan_proposals_user_conversation (user_uuid, conversation_uuid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='会话中未确认的旅行规划候选版本';

-- wkf 历史导入的逐条来源和目标映射；仅用于专用测试账号审计与撤回。
CREATE TABLE wkf_import_records (
    id             BIGINT       NOT NULL AUTO_INCREMENT,
    user_uuid      VARCHAR(36)  NOT NULL,
    source_key     VARCHAR(255) NOT NULL,
    source_hash    VARCHAR(64)  NOT NULL,
    source_kind    VARCHAR(32)  NOT NULL,
    source_payload JSON         NOT NULL,
    target_kind    VARCHAR(32)  DEFAULT NULL,
    target_uuid    VARCHAR(32)  DEFAULT NULL,
    batch_id       VARCHAR(64)  NOT NULL,
    created_at     DATETIME     NOT NULL,
    PRIMARY KEY (id),
    UNIQUE KEY uk_wkf_import_user_source (user_uuid, source_key),
    INDEX idx_wkf_import_user_batch (user_uuid, batch_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci COMMENT='wkf 历史导入溯源记录';


SET FOREIGN_KEY_CHECKS = 1;
