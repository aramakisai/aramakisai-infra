# ============================================================
# Healthchecks.io — Dead Man's Switch (festival_monitor 生存確認)
# ============================================================
# 通知先の webhook (discord-ops) はコンソールで管理し、ID だけを data source で引く
# (DISCORD_OPS_WEBHOOK_URL をコンソールに直接入力し、同値を Infisical にも記録してローテーション追跡を可能にする)

data "healthchecksio_channel" "discord_ops" {
  kind = "webhook"
  name = "discord-ops"
}

# 当日監視 (ops-dashboard collector) の評価が止まったことを検知する。
# timeout・grace は初期値 (仮)。通知先は discord-ops
resource "healthchecksio_check" "festival_monitor" {
  name = "festival-monitor"
  desc = "当日監視 collector の評価ループの生存確認 (評価成功のたびに ping)"

  tags = ["festival", "ops-dashboard"]

  timeout = 60
  grace   = 180

  channels = [data.healthchecksio_channel.discord_ops.id]
}
