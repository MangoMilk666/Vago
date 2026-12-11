from alembic import op


revision = "20261106_01"
down_revision = "20261026_02"
branch_labels = None
depends_on = None


def upgrade() -> None:
    """让足迹的 Trip UUID 与既有 trips 表使用相同排序规则。"""
    if op.get_bind().dialect.name == "mysql":
        # 如果两表的 UUID 排序规则不同，MySQL 无法执行足迹与行程的等值关联。
        op.execute("ALTER TABLE travel_footprints CONVERT TO CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci")


def downgrade() -> None:
    """恢复创建足迹表时继承的 MySQL 默认排序规则。"""
    if op.get_bind().dialect.name == "mysql":
        op.execute("ALTER TABLE travel_footprints CONVERT TO CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci")
