import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import mysql


revision = "20261212_01"
down_revision = "20261211_01"
branch_labels = None
depends_on = None


def upgrade() -> None:
    """为导入的到访和足迹来源增加字段，并新建交通行程表。"""
    op.add_column(
        "travel_footprints",
        sa.Column("ended_at", sa.DateTime(), nullable=True, comment="到访的离开时间（UTC）；GPS 和打卡为空"),
    )
    op.add_column(
        "travel_footprints",
        sa.Column("address", sa.String(512), nullable=True, comment="来源文件给出的到访地址原文"),
    )
    op.add_column(
        "travel_footprints",
        sa.Column("data_source", sa.String(24), nullable=False, server_default="VAGO", comment="记录来自哪个 App"),
    )
    op.add_column(
        "travel_footprints",
        sa.Column("import_batch_uuid", sa.String(32), nullable=True, comment="属于哪一次导入，用于撤销"),
    )
    op.create_index("idx_travel_footprints_user_batch", "travel_footprints", ["user_uuid", "import_batch_uuid"])

    # 毫秒精度与 trips 一致，客户端靠 updated_at 比较两边谁更新。
    timestamp = sa.DateTime().with_variant(mysql.DATETIME(fsp=3), "mysql")
    op.create_table(
        "transport_legs",
        sa.Column("id", sa.Integer(), primary_key=True, autoincrement=True),
        sa.Column("uuid", sa.String(32), nullable=False, comment="客户端生成的交通行程编号"),
        sa.Column("user_uuid", sa.String(32), nullable=False, comment="归属用户 UUID"),
        sa.Column("trip_uuid", sa.String(32), nullable=False, comment="关联正式行程 UUID"),
        sa.Column("mode", sa.String(16), nullable=False, comment="FLIGHT 或 TRAIN"),
        sa.Column("carrier", sa.String(100), nullable=True, comment="航空公司 ICAO 代码或铁路公司"),
        sa.Column("service_number", sa.String(32), nullable=True, comment="航班号或车次"),
        sa.Column("departure_place", sa.String(200), nullable=False, comment="出发机场三字码或车站"),
        sa.Column("departure_latitude", sa.Double(), nullable=True),
        sa.Column("departure_longitude", sa.Double(), nullable=True),
        sa.Column("departure_at", sa.DateTime(), nullable=False, comment="出发时间（UTC）"),
        sa.Column("departure_utc_offset_minutes", sa.SmallInteger(), nullable=False, comment="出发地当时的时差"),
        sa.Column("arrival_place", sa.String(200), nullable=False, comment="到达机场三字码或车站"),
        sa.Column("arrival_latitude", sa.Double(), nullable=True),
        sa.Column("arrival_longitude", sa.Double(), nullable=True),
        sa.Column("arrival_at", sa.DateTime(), nullable=False, comment="到达时间（UTC）"),
        sa.Column("arrival_utc_offset_minutes", sa.SmallInteger(), nullable=False, comment="到达地当时的时差"),
        sa.Column("cabin_class", sa.String(32), nullable=True, comment="舱位或席别"),
        sa.Column("seat_number", sa.String(16), nullable=True),
        sa.Column("seat_type", sa.String(32), nullable=True, comment="靠窗、过道等"),
        sa.Column("aircraft_type", sa.String(64), nullable=True, comment="机型，仅飞行使用"),
        sa.Column("price", sa.Numeric(10, 2), nullable=True),
        sa.Column("currency", sa.String(3), nullable=True),
        sa.Column("notes", sa.Text(), nullable=True),
        sa.Column("data_source", sa.String(24), nullable=False, server_default="VAGO", comment="记录来自哪个 App"),
        sa.Column("import_batch_uuid", sa.String(32), nullable=True, comment="属于哪一次导入，用于撤销"),
        sa.Column("created_at", timestamp, nullable=False),
        sa.Column("updated_at", timestamp, nullable=False),
        sa.Column("deleted_at", timestamp, nullable=True),
        sa.UniqueConstraint("user_uuid", "uuid", name="uk_transport_legs_user_uuid"),
        sa.Index("idx_transport_legs_trip_departure", "trip_uuid", "departure_at"),
        # 行程编号要和 trips 关联查询，排序规则必须一致。
        mysql_engine="InnoDB",
        mysql_charset="utf8mb4",
        mysql_collate="utf8mb4_unicode_ci",
        comment="用户的飞行和火车行程",
    )


def downgrade() -> None:
    """删除交通行程表和导入相关字段；导入的到访会随之删除，因为旧版本不认识这种类型。"""
    op.drop_table("transport_legs")
    op.execute("DELETE FROM travel_footprints WHERE footprint_type = 'VISIT'")
    op.drop_index("idx_travel_footprints_user_batch", table_name="travel_footprints")
    for name in ("import_batch_uuid", "data_source", "address", "ended_at"):
        op.drop_column("travel_footprints", name)
