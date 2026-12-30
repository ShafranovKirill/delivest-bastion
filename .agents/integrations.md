# Bastion ↔ Node: команды и подтверждение

`applies_to`: `bastion/lib/bastion/instances.ex`, `nodes.ex`, managed rollout и его UI/протокол.
`read_when`: перед изменением отправки, retry, timeout, установки, обновления, полномочий или ответа Node.

Фактические входы: `Bastion.Instances.retry_command/2`, `command_started/2`, `command_finished/4` и `Bastion.Nodes.retry_install/2`. Сверяйте текущие контракты с Node `lib/delivest_node/journal.ex`. UI инициирует действие, контекст проверяет полномочие и durable state, Node ведёт журнал фактического эффекта; ответ после timeout может опоздать. Не считайте timeout доказательством отказа операции. При повторе сохраняйте ID и проверяйте journal/состояние перед новым эффектом. Проверку прав повторяйте при исполнении и доставке из очереди, если права могли быть отозваны после клика.

Допустимый пример: `retry_command/2` повторно посылает ту же разрешённую update-команду в состоянии `sent`/`running`, после проверки release в кэше. Ошибка: создать новый command ID после timeout или отправить команду при отозванном праве. Обнаружение: задержать ответ Node, поменять право/статус, повторить доставку и сверить одну запись и один реальный эффект. Адресно из корня `bastion/`: `mix test test/bastion/managed_rollout_test.exs test/bastion_web/live/managed_rollout_live_test.exs test/integration/release_protocol_test.exs`. Это локальная проверка контрактов; живой round trip с реальным Node и production остаются отдельными проверками до фактического запуска. Полный `mix precommit`, CI и E2E — выпускной gate, не подмена адресных тестов в документационном этапе.

CI запускает mix test в bastion. Сценарий отказа проверять на ревью. Автоматический контроль новых границ запланирован.
