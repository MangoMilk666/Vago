import sqlalchemy as sa
from alembic import op


revision = "20261211_01"
down_revision = "20261106_01"
branch_labels = None
depends_on = None


def upgrade() -> None:
    """把足迹经纬度从 FLOAT 改为 DOUBLE，让接口读回完整坐标。"""
    # MySQL 返回 FLOAT 时只给 6 位有效数字，经度 103.773103 会变成 103.773，位置偏移几十米。
    for name, comment in (("latitude", "WGS-84 纬度"), ("longitude", "WGS-84 经度")):
        op.alter_column(
            "travel_footprints",
            name,
            existing_type=sa.Float(),
            type_=sa.Double(),
            existing_nullable=False,
            comment=comment,
        )


def downgrade() -> None:
    """恢复 FLOAT 列类型；升级后写入的坐标会重新丢失精度。"""
    for name, comment in (("latitude", "WGS-84 纬度"), ("longitude", "WGS-84 经度")):
        op.alter_column(
            "travel_footprints",
            name,
            existing_type=sa.Double(),
            type_=sa.Float(),
            existing_nullable=False,
            existing_comment=comment,
        )
