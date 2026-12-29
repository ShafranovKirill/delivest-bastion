# Bastion · этап 1 · 29 декабря 2026

Срез до и после инвентаризации одинаков по прикладному коду. Bastion 0.2.8 5ab3fb4, Node 0.4.1 d3a7d9d, Delivest ced03e8 принял этап 3, server 711005fe53a45a8bc8f822776819ea70582a414f поверх 4bad4fa8. Рабочие правки админки в эталон не включать. Изменены только docs/inventory, bastion/test/{inventory.exs,support/inventory.ex} и внешняя карта tasks/bastion/audit.md. Миграций и изменений окружения приложения нет.

## Переходы и регрессия

Левая колонка задаёт исходную страницу и действия, средняя — целевое место. Для каждого события проверить успех, запрет при неподходящем состоянии, ошибку и повтор. Для команд использовать адаптер, проверять ровно одну постановку после подтверждения и ноль при отмене. Для каждого окна — Escape, возврат фокуса и отсутствие секретов после закрытия. Для всех списков — пусто, загрузка, сбой, обновление, узкая ширина и возврат с теми же q, фильтрами, страницей и прокруткой. Хранить разрешённые параметры и относительный путь в рамках раздела, исключить контакты и внешние return URL. Сохранять admin plug и on_mount при прямом входе и patch.

| Вход или событие | Куда | Сценарий |
|---|---|---|
| GET/POST /login, /login/code, DELETE /logout | те же | пароль, неверный и истёкший код, повтор, вход без настроенного Telegram, выход и запрет старой сессии |
| / и общая Shell | / | счётчик → реестр → назад. Свернуть, раскрыть, мобильная шторка, поиск команд, профиль, push вкл/выкл/запрещён, три темы, flash, пропажа связи и reconnect |
| /instances search | тот же список | q и draft сохранять при переходе в карточку |
| open_create, create_change/recover/next/back/cancel/keep/discard/managed | мастер списка франшиз | пройти пять шагов, ошибка, восстановление draft после разрыва, отмена с сохранением или удалением, завершение |
| check_images, rollout, rollout_cancel, open/close_managed_rollout, managed_rollout_change, managed_rollout, managed_rollout_pause/resume | там же | проверить образы, отдельно Agent и Node, выбор, запуск, пауза, продолжение и отмена |
| /instances/:id и ?tab=client, edit_client, save_client, cancel_client, reveal_password, hide_password, change_managed_name, rename_managed | /instances/:id/client | пустая или неизвестная вкладка → клиент, проверить переименование, уход сбрасывает пароль и редактирование |
| ?tab=state, metrics_period, maintenance_toggle/start/finish | /instances/:id/state | период, свежие и устаревшие метрики, начало и окончание тишины |
| errors, crm_dismiss, open_technical_detail, close_technical_detail | errors под той же карточкой | раскрыть технические детали, скрыть выбранное предупреждение |
| updates, install_release, install_agent_release, refresh_latest, managed_update, managed_retry_rollback | updates | сведения релиза, нет пути обновления, запуск по транспорту, повтор отката |
| logs, logs | logs Agent, history Node | служба и хвост логов, недоступный агент, старый Node tab=logs → история |
| backups, backup, full_snapshot, managed_snapshot, managed_database_backup, managed_restore_checked, managed_retry_prune, validate_dump, restore_file, restore | backups | скачать, проверить восстановление, повтор очистки, выбор копии или загрузка файла до 5 ГиБ, отказ при превышении |
| history&operation=ID | history?operation=ID | результат задания, закрыть детали, сохранить q |
| settings, env_load/reload/change/save, recover_env, close_env, mobile_registry_reconcile, delete, managed_delete | settings | конфликт и восстановление черновика, сверка реестра, разные ограничения удаления |
| placement, managed_retry_create, managed_cancel_create, managed_cleanup, managed_prepare_domain, managed_confirm_browser, managed_activate_domain, managed_release_domain | placement только Node | повтор создания, отмена, очистка, подготовка домена, проверка браузером, ввод и освобождение. Agent → client |
| command, managed_command | контекстная команда карточки → history | проверить допустимые команды транспорта, занятость, отказ и результат |
| /instances/:id/move, change_move, reserve, confirm, change_cancellation, cancel | тот же URL с q | плановый и аварийный сценарии, инструкция, резерв, ошибочный ID, отмена |
| /nodes open_install, close_install, auth_method, next_install, previous_install, toggle_manual, close_manual, create, install | /nodes | ручная регистрация и установка, смена способа доступа, шаг назад и закрытие |
| /nodes/:id prepare, command | карточка → placements | пустая нода, подготовка размещения, status, stop/start с подтверждением |
| графики и node-operations | metrics и history под /nodes/:id | смена периода, пустая телеметрия, раскрыть задание |
| node-installation, public_addresses, toggle_maintenance, retry_install, cancel_stalled_install, reset_registration, revoke | settings под /nodes/:id | подробности установки, адреса, запрет размещения, зависание, повтор, перевыпуск и отзыв доступа |
| /domains open_create, change_create, create, close_create | тот же список | открыть, проверить занятое имя, сохранить или отменить |
| /domains/:id reserve, prepare, release, save_zone_access, check_zone_access | та же карточка | резерв, панель DNS привязки, проверка доступа, подготовка, освобождение |
| /operations?q=…&operation=ID search, close_operation | /operations/ID?q=… | без ID список, с ID детали и журнал, возврат, отсутствующий ID |
| /landing, tab=overview, refresh | /landing и /landing/advertising | today, 7, 30 (иначе 7), обновление Яндекса, повтор во время загрузки, сбой |
| tab=leads, lead=ID, status, close_lead | /leads или /leads/ID | сохранить явный period, без него все даты, четыре статуса, закрыть в исходную выборку |
| tab=settings, edit_settings, save | /landing/settings | счётчик выключен, неверные цели, получатели, сохранение |
| /settings/s3 validate, save, check | тот же | скрытые реквизиты, валидация, тест подключения и ошибка |

Служебные маршруты сохраняются без переноса. По [router](../../bastion/lib/bastion_web/router.ex) проверить GET /command/search с сессией и без, POST и DELETE /push/subscriptions с CSRF, GET /backups/:id/download и /backups/snapshots/:id/download с допустимым и чужим ID. С полномочиями Agent и без них проверить PUT /agent/backups/:id, PUT /agent/backups/snapshots/:id, GET /agent/backups/:id/file. POST /node/register проверять с действующим и использованным токеном. Сокеты /live, /agent, /node переподключить с валидной и отозванной сессией. Через публичный nginx оставить GET /api/landing/config, POST /api/landing/events и /api/landing/leads, проверить повтор ID и отказ доступа к кабинету.

### Telegram

POST /telegram/webhook либо polling (по умолчанию), разрешённый и посторонний чат. Сохранить [Bot](../../bastion/lib/bastion/telegram/bot.ex) и старые кнопки. /overview и fleet → состояние, прочие команды и l/m/d/servers/operations/n:id → список, l:page → страница, текст → поиск имени/хоста (0/1/много). i → обновить карточку, f → новая, o → открыть из оповещения в ветке, x/di → детали, e → ещё, cm/mute → тишина из карточки/алерта, logs → подсказка, cx → снять предупреждение заказа. a/y → запрос/подтверждение действия, ma/my → управляемое обновление с проверкой токена. Проверить устаревшую кнопку и неизвестный ID без выполнения команды. Ссылки /instances/:id (включая push), /landing?tab=leads&lead=ID должны пройти вход и открыть объект. Новые инциденты → /monitoring/incidents/:id. Не объединять получателей заявок, входа и аварий.

## Эталон

[Светлый](light.png) и [тёмный](dark.png) образцы получены через python3 docs/inventory/capture.py из Git-объектов server с Inter и staff CSS. Это тестовая разметка с локальными отступами, геометрию реальной страницы сверить на этапе 2. [23 роли](roles.json) взяты из stage-2-palette-probe.js, сверены с декларациями. Импорт нужен для обновления образцов, сборка от него не зависит.

| Delivest | Bastion | Потребители и замена |
|---|---|---|
| staff_theme, Inter | общий слой переменных | shell.css, shadcn.css, вход, порталы. Удалять прежние литералы после переключения |
| StaffHeader, sidebar | Layouts.Shell | все LiveView, вместо хлебных крошек и локальных h1 |
| staff-button, staff-input | CoreComponents | Node.Show, Domain.Show, ManagedPanel, Instance.Show, S3 вместо ручных классов и полей |
| section, setting_row, section_tabs | общие формы | S3 и параметры франшизы, длинный env без размонтирования. Файл дампа сохраняет LiveUpload |
| dialog, sheet, confirm | InfrastructureComponents | Node.Show, Move, Domain.Show, восстановление вместо отдельных подложек |
| badge, alert | Status и InfrastructureComponents | ноды, франшизы, доставка, заменить локальные индикаторы |
| table, pagination, filters | общая таблица и фильтры | реестры, операции, заявки, отчёты вместо ручных таблиц. Графики остаются специализированными |

## Контрольная выборка

Из bastion выполнить `TEST_DB_HOST=127.0.0.1 MIX_TEST_PARTITION=_inventory mix test test/inventory.exs` на выделенной локальной PostgreSQL. [Inventory](../../bastion/test/support/inventory.ex) создаёт N1 north/center, N2 south и отдельный Agent, heartbeat v0.4.1, 205 разных request_id через полчаса с четырьмя вариантами атрибуции. Для повторяемых дат передать leads/1 время UTC. Sandbox откатывает записи. Явный тест привязан к старому поведению, вне шаблона *_test.exs. На этапах 4 и 8 сохранить данные, заменить исторические ожидания в новых регрессионных тестах.

Worker.perform, шесть запусков, по восемь разных запросов Req.Test, четыре checked_at, три размещения. Время в мс без задержки 58.703 (первый), 8.040, 6.671. С паузой 100 мс на north.test получено 106.493, 107.535, 105.226. Нет активных ping. Проверка сертификатов выключена, Oban manual, порог down в тесте 0. Это длительность всего обхода в стенде без сети, реальная ёмкость и состав парка неизвестны. В БД 205 заявок, list_leads/0 отдаёт 200 за 7 дней, старейшая доступна через get_lead. Проверки прошли — отдельный тест 1, mix precommit 338, node --test test/landing-client.test.mjs 15. Рабочие сервисы и доставка не проверялись.

### Расписание и риски

[Oban](../../bastion/config/config.exs) UTC, checks 2, telegram 1. Каждую минуту Checks, Instances.Expire, Nodes.Dispatch и ManagedRollout, через 5 минут PaymentReminder, 00:00 Backups, 00:30 Snapshots и Metrics.Prune, 02/06/10/14/18/22 Database, понедельник 04:00 RestoreDrill. Pruner 86400 с. Checks один запуск без повтора, 10 задач, предел каждой 60 с. Все Instances, внутри последовательно /ready (200 status ok) и / (200 с id="app"), receive timeout 10 с каждый плюс сертификаты, пустые адреса пропускаются. Затем maintenance/busy, первый down ожидает подтверждения (50 с), Agent идёт через Alerts. Только после всех задач Fleet перебирает все ноды, включая пустые. Выход задачи не становится записью о пропуске.

MANAGED_FLEET_ALERTS_ENABLED только при "true" разрешает сообщения Fleet об инцидентах, сайтах и копиях. Сохранение инцидента не зависит от флага. Изменение причины сейчас возвращает unchanged. Проверить флаг в обоих состояниях, отсутствие TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID и отдельный TELEGRAM_LOGIN_CHAT_ID. MANAGED_METRICS_STALE_SECONDS 90, CPU_WARNING_PERCENT 90, RAM_WARNING_KIB 524288, DISK_WARNING_KIB 5242880, BACKUP_WARNING_SECONDS 129600 (везде префикс MANAGED_). Node v1 объявляет mobile_registry_v1, heartbeat по умолчанию через 30 с после сбора, окно связи 90 с. Активного ping нет. Согласовать capability без смены v1, старый клиент оставить на heartbeat. Версии установленных клиентов и значения production неизвестны.

Клиент хранит пять UTM, yclid, origin + pathname referrer, 30 минут бездействия, память при недоступном storage. Внутри окна смену распознаёт на новом документе только для полной referral с изменением source/medium/campaign/content и delivest_sidebar либо delivest_footer в content. Нет dl_ref. Сводка top-5 и direct при пустом source теряет детализацию.

### Добавочные миграции и передача

1. Этап 4 — цикл UTC и ожидаемые цели с уникальностью по типу, ID, минуте и ревизии, отдельно результаты сервисов и пропуски. Индексы по цели и времени, незавершённым циклам. На стенде 6 × 1440 = 8640 целевых записей в сутки, 259200 за 30 дней без детализации. Измерить байты с индексами, утвердить хранение. Переключить существующий cron, исключить двойной запуск.
2. Этап 5 — связать открытые инциденты с историей переходов, составом и очередью по получателю, уникальный ключ инцидент/версия/чат. Перенести открытые состояния без повторного открытия. Сверить количества и pending до переключения единственного отправителя.
3. Этап 7 — ссылки и версии с уникальным кодом, nullable связи и снимки источника событий и заявок. Сохранить event_id/request_id. Сервер → клиент → включение ссылок. Старые UTM читать без перезаписи или выдуманных визитов.
4. Этапы 8–9 — история статусов, индексы по (дата, ID), статусу, источнику, версии и session_id по EXPLAIN. Проверить все 205, сверить отчёт с реестром. Откат приложения с остановкой новых производителей, сохранением таблиц, очередей и совместимого приёма. Без удаления данных.

Далее этап 2 — сравнить реальные страницы с закреплённым server, проверить обе темы, вход, профиль и первый кадр. На этапе 10 заново проверить принятый SHA.
