# Повторный аудит UI

49 файлов. Учитываются определения, примеры и комментарии.

| Файл | button | bs-button | .input | HTML поля | table | dialog | h1 |
|---|---:|---:|---:|---:|---:|---:|---:|
| Всего | 33 | 5 | 91 | 16 | 11 | 4 | 6 |
| [components/core_components.ex](../../bastion/lib/bastion_web/components/core_components.ex) | 2 | 3 | 6 | 7 | 1 | 0 | 1 |
| [components/layouts/root.html.heex](../../bastion/lib/bastion_web/components/layouts/root.html.heex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [components/layouts/shell.ex](../../bastion/lib/bastion_web/components/layouts/shell.ex) | 7 | 0 | 0 | 1 | 0 | 1 | 1 |
| [components/layouts.ex](../../bastion/lib/bastion_web/components/layouts.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 1 |
| [controllers/backup_controller.ex](../../bastion/lib/bastion_web/controllers/backup_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/command_controller.ex](../../bastion/lib/bastion_web/controllers/command_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/error_html.ex](../../bastion/lib/bastion_web/controllers/error_html.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 1 |
| [controllers/error_json.ex](../../bastion/lib/bastion_web/controllers/error_json.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/landing_controller.ex](../../bastion/lib/bastion_web/controllers/landing_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/node_registration_controller.ex](../../bastion/lib/bastion_web/controllers/node_registration_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/push_controller.ex](../../bastion/lib/bastion_web/controllers/push_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/session_controller.ex](../../bastion/lib/bastion_web/controllers/session_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/session_html.ex](../../bastion/lib/bastion_web/controllers/session_html.ex) | 0 | 0 | 3 | 0 | 0 | 0 | 2 |
| [controllers/snapshot_controller.ex](../../bastion/lib/bastion_web/controllers/snapshot_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [controllers/telegram_controller.ex](../../bastion/lib/bastion_web/controllers/telegram_controller.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/backup_storage_live.ex](../../bastion/lib/bastion_web/live/backup_storage_live.ex) | 0 | 0 | 7 | 0 | 0 | 0 | 0 |
| [live/domain_live/index.ex](../../bastion/lib/bastion_web/live/domain_live/index.ex) | 0 | 0 | 3 | 0 | 0 | 0 | 0 |
| [live/domain_live/show.ex](../../bastion/lib/bastion_web/live/domain_live/show.ex) | 1 | 0 | 5 | 0 | 1 | 0 | 0 |
| [live/incident_live.ex](../../bastion/lib/bastion_web/live/incident_live.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/agent_updates_panel.ex](../../bastion/lib/bastion_web/live/instance_live/agent_updates_panel.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/components.ex](../../bastion/lib/bastion_web/live/instance_live/components.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/create_wizard.ex](../../bastion/lib/bastion_web/live/instance_live/create_wizard.ex) | 0 | 0 | 7 | 1 | 0 | 0 | 0 |
| [live/instance_live/environment_panel.ex](../../bastion/lib/bastion_web/live/instance_live/environment_panel.ex) | 0 | 0 | 1 | 1 | 0 | 0 | 0 |
| [live/instance_live/environment_panel_state.ex](../../bastion/lib/bastion_web/live/instance_live/environment_panel_state.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/index.ex](../../bastion/lib/bastion_web/live/instance_live/index.ex) | 3 | 0 | 3 | 3 | 1 | 0 | 0 |
| [live/instance_live/links.ex](../../bastion/lib/bastion_web/live/instance_live/links.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/load_chart.ex](../../bastion/lib/bastion_web/live/instance_live/load_chart.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/managed_panel.ex](../../bastion/lib/bastion_web/live/instance_live/managed_panel.ex) | 2 | 0 | 2 | 0 | 0 | 0 | 0 |
| [live/instance_live/move.ex](../../bastion/lib/bastion_web/live/instance_live/move.ex) | 1 | 0 | 5 | 2 | 0 | 0 | 0 |
| [live/instance_live/node_snapshots_panel.ex](../../bastion/lib/bastion_web/live/instance_live/node_snapshots_panel.ex) | 0 | 0 | 1 | 1 | 0 | 0 | 0 |
| [live/instance_live/node_updates_panel.ex](../../bastion/lib/bastion_web/live/instance_live/node_updates_panel.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/overview_components.ex](../../bastion/lib/bastion_web/live/instance_live/overview_components.ex) | 2 | 0 | 0 | 0 | 2 | 1 | 0 |
| [live/instance_live/panel_helpers.ex](../../bastion/lib/bastion_web/live/instance_live/panel_helpers.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/instance_live/settings_panel.ex](../../bastion/lib/bastion_web/live/instance_live/settings_panel.ex) | 3 | 0 | 1 | 0 | 0 | 0 | 0 |
| [live/instance_live/show.ex](../../bastion/lib/bastion_web/live/instance_live/show.ex) | 1 | 0 | 7 | 0 | 4 | 0 | 0 |
| [live/instance_live/snapshots_panel.ex](../../bastion/lib/bastion_web/live/instance_live/snapshots_panel.ex) | 0 | 2 | 0 | 0 | 1 | 0 | 0 |
| [live/landing_live.ex](../../bastion/lib/bastion_web/live/landing_live.ex) | 0 | 0 | 9 | 0 | 0 | 0 | 0 |
| [live/lead_live.ex](../../bastion/lib/bastion_web/live/lead_live.ex) | 0 | 0 | 3 | 0 | 0 | 0 | 0 |
| [live/link_live.ex](../../bastion/lib/bastion_web/live/link_live.ex) | 0 | 0 | 5 | 0 | 0 | 0 | 0 |
| [live/monitoring_live.ex](../../bastion/lib/bastion_web/live/monitoring_live.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/node_live/index.ex](../../bastion/lib/bastion_web/live/node_live/index.ex) | 0 | 0 | 8 | 0 | 0 | 0 | 0 |
| [live/node_live/show.ex](../../bastion/lib/bastion_web/live/node_live/show.ex) | 10 | 0 | 14 | 0 | 0 | 0 | 0 |
| [live/node_live/status.ex](../../bastion/lib/bastion_web/live/node_live/status.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/operations_live.ex](../../bastion/lib/bastion_web/live/operations_live.ex) | 0 | 0 | 1 | 0 | 1 | 0 | 0 |
| [live/overview_live.ex](../../bastion/lib/bastion_web/live/overview_live.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/shared/infrastructure_components.ex](../../bastion/lib/bastion_web/live/shared/infrastructure_components.ex) | 1 | 0 | 0 | 0 | 0 | 2 | 0 |
| [live/shared/measurement.ex](../../bastion/lib/bastion_web/live/shared/measurement.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/shared/page.ex](../../bastion/lib/bastion_web/live/shared/page.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| [live/shared/status.ex](../../bastion/lib/bastion_web/live/shared/status.ex) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |

## Цветовые литералы

- app.css — 0
- shadcn.css — 0
- shell.css — 0
- theme.css — 50
