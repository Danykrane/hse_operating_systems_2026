# ДЗ 7.1. MySQL master-slave с GTID

Подготовлен стенд для основной части задания и части со звездочкой: два отдельных MySQL 8.4, односторонняя асинхронная репликация с GTID. В современных командах MySQL используются названия **source** (master) и **replica** (slave).

## Запуск и проверка

Нужны работающий OrbStack или Docker Desktop, Docker Compose и интернет для первого скачивания `mysql:8.4`. На macOS не требуется устанавливать MySQL отдельно. Запускать в обычном Terminal:

```bash
cd ~/Documents/HSE/operating_systems_2026/hse_operating_systems_2026/Hw_7
bash scripts/test.sh
```

Скрипт запускает оба сервера, настраивает репликацию и проверяет:

1. Включение GTID на обоих серверах и разные `server_id`.
2. Перенос `INSERT`, `UPDATE`, `DELETE` с source на replica.
3. Отказ в прямой записи на replica (`ERROR 1290`). В данном тесте это ожидаемый результат.
4. Отсутствие новой строки при остановленной репликации и ее появление после `START REPLICA`.
5. Продолжение репликации после перезапуска контейнера replica и сохранение запрета записи.
6. Совпадение содержимого таблицы на обоих серверах и отсутствие ошибок потоков репликации.

Успех подтверждают **`RESULT=PASS` и `EXIT_CODE=0` в конце протокола**. Протокол автоматически сохраняется в `logs/`. Контейнеры остаются запущенными для демонстрации. Повторный запуск допустим: существующие данные не удаляются, добавляются новые демонстрационные строки. Не запускайте несколько копий теста одновременно.

Только настройка, без полного теста:

```bash
bash scripts/setup.sh
```

Один `docker compose up` запускает серверы; для настройки канала необходимо также выполнить `setup.sh` или `test.sh`.

## Устройство стенда

| Параметр | source | replica |
|---|---|---|
| Образ | `mysql:8.4` | `mysql:8.4` |
| `server_id` | 1 | 2 |
| `gtid_mode` | ON | ON |
| `enforce_gtid_consistency` | ON | ON |
| Бинарный журнал | `mysql-bin` | `mysql-bin` |
| Формат журнала | ROW | ROW |
| Хранилище данных | `source-data` | `replica-data` |
| Прямые записи после настройки | разрешены | запрещены, `super_read_only=ON` |

Сервисы находятся в сети проекта `hw71`. Replica обращается к `source:3306` по внутреннему DNS Docker. Порты на хост не публикуются, поэтому стенд не занимает локальный порт 3306 и не конфликтует с ДЗ 5.

Каждый сервер получает собственный `server_uuid` в отдельном томе. На source изменения записываются в binlog; receiver-поток replica получает их в relay log, applier применяет к данным. После каждой операции тест ожидает конкретный набор GTID через `WAIT_FOR_EXECUTED_GTID_SET(..., 30)`, а не предполагает мгновенную синхронизацию.

`super_read_only` включается через `SET PERSIST` после первоначальной инициализации контейнера, чтобы не мешать созданию служебных пользователей MySQL. Значение сохраняется в томе и действует после перезапуска. Поток репликации может применять изменения и при этом запрете.

## Настройка GTID

Основные параметры обоих серверов:

```ini
gtid-mode=ON
enforce-gtid-consistency=ON
```

На source при первой инициализации создается пользователь `repl` с правом `REPLICATION SLAVE`. Создание этого локального аккаунта исключено из binlog через `SET SESSION sql_log_bin=0`.

Команды настройки replica находятся в `sql/replication.sql`:

```sql
CHANGE REPLICATION SOURCE TO
    SOURCE_HOST = 'source',
    SOURCE_PORT = 3306,
    SOURCE_USER = 'repl',
    SOURCE_PASSWORD = 'hw71_repl_demo',
    SOURCE_AUTO_POSITION = 1,
    SOURCE_SSL = 1,
    SOURCE_CONNECT_RETRY = 2;
START REPLICA;
```

При повторной настройке `setup.sh` сначала выполняет `STOP REPLICA` для существующего канала. `SOURCE_AUTO_POSITION=1` включает выбор недостающих транзакций по GTID. Имя binlog и позиция вручную не задаются. GTID имеет вид `UUID:номер_транзакции` и сохраняет идентичность транзакции при репликации.

Для учебного стенда пароли явно заданы в файлах: root — `hw71_root_demo`, repl — `hw71_repl_demo`. Репликация использует TLS с автоматически созданным сертификатом MySQL; проверка удостоверяющего центра и имени сервера здесь не настроена. Это локальный учебный пример, не конфигурация для развертывания в публичной сети.

## Команды для демонстрации

```bash
docker compose ps
docker compose exec source mysql -uroot -p
```

Ввести пароль `hw71_root_demo`, затем выполнить на source:

```sql
SELECT @@server_id, @@server_uuid, @@gtid_mode, @@enforce_gtid_consistency;
INSERT INTO hw71.messages(message) VALUES ('Hello from master!');
SELECT * FROM hw71.messages;
SELECT @@GLOBAL.gtid_executed;
exit
```

Открыть replica:

```bash
docker compose exec replica mysql -uroot -p
```

Выполнить:

```sql
SELECT @@server_id, @@server_uuid, @@gtid_mode, @@super_read_only;
SHOW REPLICA STATUS\G
SELECT * FROM hw71.messages;
SELECT @@GLOBAL.gtid_executed;
exit
```

Репликация асинхронная: при ручной проверке новая строка может появиться с небольшой задержкой. В `SHOW REPLICA STATUS` показать `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes`, `Auto_Position: 1`, `Last_IO_Errno: 0`, `Last_SQL_Errno: 0` и заполненный `Executed_Gtid_Set`. Поле `Seconds_Behind_Source: 0` само по себе не доказывает корректность; поэтому скрипт дополнительно ожидает GTID и сравнивает строки.

## Остановка, повторный запуск, диагностика

```bash
docker compose down
docker compose up -d --wait --wait-timeout 300
```

Обычный `down` сохраняет тома, данные и ранее настроенный канал репликации. После уже выполненной настройки сервер replica автоматически возобновляет репликацию при старте.

Если проверка завершилась ошибкой:

```bash
docker compose ps -a
docker compose logs --tail 100 source replica
docker compose exec replica mysql -uroot -p -e 'SHOW REPLICA STATUS\G'
```

Посмотреть `Last_IO_Error` и `Last_SQL_Error`. Скрипт рассчитан на новые выделенные тома этого стенда или его повторный запуск. Для подключения к существующей рабочей базе сначала нужен согласованный снимок данных с корректными GTID; одной команды `SOURCE_AUTO_POSITION=1` для такой миграции недостаточно. Если нужные binlog уже удалены на source, отставшую replica потребуется восстановить из снимка. В стенде срок хранения binlog — 7 дней.

Полный сброс **с удалением всех данных только этого ДЗ**, если они больше не нужны:

```bash
docker compose down -v
bash scripts/test.sh
```

## Файлы для сдачи

- `compose.yaml`, `config/`, `sql/`, `scripts/` — конфигурация и воспроизводимый запуск.
- `README.md` — инструкция; `DEFENSE.md` — краткие ответы для защиты.
- Успешный реальный протокол из `logs/`.
- Скриншоты `docker compose ps`, `SHOW REPLICA STATUS\G` и одинаковой таблицы на source/replica после запуска.

## Статус проверки

**28.11.2026, запуск в 13:45:49 МСК: полный тест успешно пройден.** Протокол: [logs/20261128-134549-49319.log](logs/20261128-134549-49319.log). Итог: `SETUP=PASS`, все восемь `CHECK ...=PASS`, `RESULT=PASS`, `EXIT_CODE=0`.

Стенд проверен на macOS arm64 с OrbStack, Docker Engine 29.8.2, Docker Compose v5.5.0 и MySQL 8.4.13. Оба контейнера Healthy. В финальном статусе `Replica_IO_Running=Yes`, `Replica_SQL_Running=Yes`, `Auto_Position=1`, `Last_IO_Errno=0`, `Last_SQL_Errno=0`.

Подтверждены INSERT/UPDATE/DELETE, запрет прямой записи на replica, получение пропущенной транзакции после STOP/START REPLICA, продолжение работы после перезапуска контейнера и совпадение всех строк. `ERROR 1290` внутри протокола — ожидаемый отказ в записи на сервер с `super_read_only=ON`; соответствующая проверка завершилась успешно.

На обоих узлах применены транзакции source `33f898f2-eb18-11f1-b4d6-fe88f7d29c78:1-14`. Дополнительный диапазон с UUID replica в ее `gtid_executed` относится к локальной истории узла и не означает отсутствие транзакций source. Полное равенство наборов GTID не требуется: проверяется применение набора source и совпадение пользовательских данных.

Ранние неуспешные попытки сохранены в `logs/` для диагностики. Ошибка разбора статуса исправлена включением `--column-names` для вертикального вывода. Для сдачи использовать успешный протокол, указанный выше.

## Документация

- [Настройка репликации с GTID, MySQL 8.4](https://dev.mysql.com/doc/refman/8.4/en/replication-gtids-howto.html).
- [GTID Auto-Positioning](https://dev.mysql.com/doc/refman/8.4/en/replication-gtids-auto-positioning.html).
- [CHANGE REPLICATION SOURCE TO](https://dev.mysql.com/doc/refman/8.4/en/change-replication-source-to.html).
