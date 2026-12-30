# Bastion · этап 2 · 29.12.2026

База 2e184e3. Эталон Delivest server 711005fe53a45a8bc8f822776819ea70582a414f. Миграций и изменений production нет. Точный список путей даёт git show --stat по коммиту этапа.

В assets/css прежние параллельные палитры shell и shadcn заменены ролями из theme.css. В priv/static/fonts находятся Inter Variable и OFL. Из bastion/ запустить python ../docs/shell/import.py только для обновления из Git эталона. Обычная сборка автономна. В root локальный preload и существующая блокирующая инициализация темы. В assets/js обновлены индикатор загрузки и восстановление прокрутки в пределах LiveView. Ссылка строится сервером, позиция восстанавливается для точного URL исходного списка, при прямом входе действует штатная ссылка без позиции.

В components/layouts и Layouts.app шапка содержит одну h1, compact_actions, back_link с to и label, title_content, action и navigation. Последний слот получает :sidebar либо :header для уникальных ID. В LandingLive одна модель ссылок, CSS показывает только одну группу. Для будущих самостоятельных страниц сохранять этот контракт. Изменены списки Instance и Node, возврат Move, обзор и S3. Удалены крошки, второй заголовок и ссылка S3 на саму себя. Публичный landing/ без изменений.

| Тема | Delivest, заказы | Bastion, обзор |
|---|---|---|
| Светлая | [Эталон](delivest-light.png) | [Кабинет](bastion-light.png) |
| Тёмная | [Эталон](delivest-dark.png) | [Кабинет](bastion-dark.png) |

[Замеры](computed.json) в Chrome 1280×800. Совпадают 23/23 роли в каждой теме, вычисленные фон body, поверхность меню и текст h1, Inter 22px/620 с высотой строки 28.6px. Эталон получен из серверного HTML с тестовыми данными, без клиентского подключения Delivest. Bastion проверен с LiveView. Контент страниц различается. До этапа 10 остаётся полная матрица ширин и масштаба. Подтверждена тема первого стилизованного кадра при локальной загрузке, медленная сеть отдельно не измерялась.

## Повтор проверки

1. В изолированной распаковке git archive указанного server с зависимостями Elixir и assets/node_modules положить reference.exs в test/. При MIX_ENV=test TEST_DB_HOST=127.0.0.1 MIX_TEST_PARTITION=_bsref2 выполнить mix ecto.create, mix ecto.migrate, mix tailwind delivest и mix test test/reference.exs. REFERENCE для probe.cjs — абсолютный путь к priv/static этой копии. HTML с тестовой сессией не публиковать.
2. Из bastion/ с TEST_DB_HOST=127.0.0.1 MIX_TEST_PARTITION=_inventory запустить mix assets.build и mix precommit. Отдельно mix test test/inventory.exs. Результат 338 + 1 без ошибок. В landing/ npm test прошли 15. При первом прогоне три ошибки из-за ID вкладок и текста возврата исправлены с сохранением прежних тестов.
3. В тестовой среде экспортировать PROBE_CODE на приватный временный файл mktemp. Запустить MIX_ENV=test mix run ../docs/shell/server.exs. В том же окружении с REFERENCE и доступным через Node playwright выполнить node ../docs/shell/probe.cjs. Сервер слушает loopback 49126, транзакция sandbox, Telegram перехвачен Req.Test. Остановить после проверки. Временный файл содержит только одноразовый тестовый код.
4. Проверены пароль и код, профиль и системная тема, перезагрузка, список с q и возврат с прокруткой, ноды, лендинг, S3, переключение группы, 360px и Escape, принудительное закрытие WebSocket и восстановление. На этапе 3 унифицировать компоненты и формы и добавить проверки дублей по ТЗ. Старые bs-переменные остаются адаптерами.
