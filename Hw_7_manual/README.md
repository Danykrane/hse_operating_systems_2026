# ДЗ 7.1. Репликация MySQL master-slave с использованием GTID

**Задание.** Настроить репликацию MySQL master-slave. Со звездочкой: настроить репликацию с использованием GTID.

**Результат.** Сделаны обе части. Два сервера MySQL 8.4 запущены в Docker (OrbStack на macOS):
`source` (master) и `replica` (slave). Репликация асинхронная, по GTID (`SOURCE_AUTO_POSITION = 1`).
Скрипт только запускает два пустых сервера. Пользователь для репликации, подключение replica к source и
все проверки выполнены вручную в консоли `mysql`. Ниже на скриншотах показаны реальные запуски.

В MySQL 8.4 вместо master/slave используются термины **source/replica**, вместо `CHANGE MASTER TO`,
`START SLAVE` и `SHOW SLAVE STATUS` — команды `CHANGE REPLICATION SOURCE TO`, `START REPLICA`
и `SHOW REPLICA STATUS`.

## Стенд

| | source (master) | replica (slave) |
|---|---|---|
| Образ | `mysql:8.4` | `mysql:8.4` |
| `server-id` | 1 | 2 |
| binlog | `mysql-bin` | `mysql-bin`, relay log `relay-bin` |
| GTID | `gtid-mode=ON`, `enforce-gtid-consistency=ON` | то же |
| Порт на Mac | `127.0.0.1:3307` | `127.0.0.1:3308` |
| Запись | разрешена | запрещена (`super_read_only=ON`) |

Файлы: `compose.yaml`, `config/source.cnf`, `config/replica.cnf`, `start.sh`. Пароль root на обоих серверах `root`
(учебный стенд, порты доступны только с самого Mac).

## Шаг 1. Конфигурация серверов

![Конфиги](screenshots/01_configs.png)

- `server-id` — уникальный номер сервера в схеме репликации, у source и replica разный.
- `log-bin` — бинарный журнал. В него source записывает все изменения, replica читает его.
- `relay-log` — журнал на replica, куда складываются события, полученные с source, перед применением.
- `gtid-mode=ON` — каждой транзакции присваивается глобальный ID `server_uuid:номер`.
- `enforce-gtid-consistency=ON` — запрещает операции, которые нельзя записать с GTID; без него GTID не включается.

![compose.yaml](screenshots/02_compose.png)

Два контейнера из одного образа. Каждый получает свой конфиг в `/etc/mysql/conf.d/` и свой порт на Mac.
Внутри сети Docker контейнеры видят друг друга по именам `source` и `replica`.

## Шаг 2. Запуск серверов скриптом

![start.sh](screenshots/03_start.png)

`start.sh` удаляет старые контейнеры вместе с данными (`down -v`), запускает оба сервера и ждет
статуса `healthy` (`up -d --wait`). Затем проверяет на обоих серверах, что применились настройки:
`server_id` 1 и 2, GTID `ON`, binlog включен. Репликации на этом этапе еще нет.

## Шаг 3. Source: пользователь для репликации

![Пользователь repl](screenshots/04_source_user.png)

- `server_uuid` source — первая часть всех его GTID.
- `gtid_executed = uuid:1-5` — служебные транзакции, которые Docker выполнил при инициализации (таблицы часовых поясов).
- `CREATE USER 'repl'` + `GRANT REPLICATION SLAVE` — отдельный пользователь, у которого есть только право читать binlog.
  Replica подключается к source под ним.

## Шаг 4. Replica: подключение к source по GTID

![CHANGE REPLICATION SOURCE и SHOW REPLICA STATUS](screenshots/05_replica_connect.png)

```sql
CHANGE REPLICATION SOURCE TO
  SOURCE_HOST = 'source', SOURCE_PORT = 3306,
  SOURCE_USER = 'repl', SOURCE_PASSWORD = 'repl',
  SOURCE_AUTO_POSITION = 1,
  GET_SOURCE_PUBLIC_KEY = 1;
START REPLICA;
SHOW REPLICA STATUS\G
```

- `SOURCE_AUTO_POSITION = 1` — **репликация по GTID** (задание со звездочкой). Replica сама сообщает source,
  какие GTID у нее уже есть, и получает недостающие. Файл binlog и позицию указывать не нужно.
- `GET_SOURCE_PUBLIC_KEY = 1` — для пароля `caching_sha2_password` без SSL. Без этого параметра replica остается
  в состоянии `Connecting` с ошибкой «Authentication requires secure connection» (проверено).

В `SHOW REPLICA STATUS\G`: `Replica_IO_Running: Yes` (поток-получатель скачивает binlog),
`Replica_SQL_Running: Yes` (поток-исполнитель применяет события), `Last_IO_Errno: 0`, `Last_SQL_Errno: 0`,
`Seconds_Behind_Source: 0`, `Auto_Position: 1`. В `Retrieved_Gtid_Set` и `Executed_Gtid_Set` указано `uuid_source:1-7`:
replica сразу получила все транзакции source, включая создание пользователя `repl`.

## Шаг 5. Replica: запрет прямой записи

![super_read_only](screenshots/06_super_read_only.png)

`super_read_only = ON` запрещает запись даже пользователю root. Поток репликации при этом работает.
Так данные на slave не расходятся с master.

## Шаг 6. Source: создание данных

![Данные на source](screenshots/07_source_data.png)

Созданы база `hw7`, таблица `students` и две строки. `gtid_executed` стал `1-10`: добавились три транзакции —
CREATE DATABASE (8), CREATE TABLE (9) и INSERT (10, одна транзакция на обе строки).

## Шаг 7. Replica: данные приехали, запись запрещена

![Данные на replica](screenshots/08_replica_data.png)

На replica появились база `hw7` и те же строки. В `gtid_executed` тот же `uuid_source:1-10`: транзакция сохраняет
свой GTID на всех серверах. Второй UUID (`:1-5`) — собственные служебные транзакции replica.
Попытка `INSERT` на replica завершается ошибкой `ERROR 1290 ... --super-read-only`. Так и должно быть.

## Шаг 8. Остановка репликации

![STOP REPLICA](screenshots/09_stop_replica.png)

1. На replica выполнен `STOP REPLICA`.
2. На source добавлена строка `Offline` и обновлена строка `Ivan → Ivan Petrov`. На source GTID стал `1-12`.
3. На replica изменений нет, у нее по-прежнему GTID source `1-10`.

## Шаг 9. Догон по GTID

![START REPLICA](screenshots/10_catch_up.png)

После `START REPLICA` на replica появились обе пропущенные транзакции, GTID стал `uuid_source:1-12`.
В `performance_schema.replication_connection_status`: `SERVICE_STATE = ON`, ошибок нет (`0`).
Replica отправила source свой набор GTID (`1-10`). Source по нему определил недостающие транзакции 11 и 12 и прислал только их.
Позиции в binlog вручную не указывались — в этом и состоит преимущество GTID.

## Шаг 10. GTID в бинарном журнале source

![SHOW BINLOG EVENTS](screenshots/11_binlog.png)

Перед каждой транзакцией в binlog записано событие `Gtid` (`SET @@SESSION.GTID_NEXT = 'uuid:N'`), за ним идет сама
транзакция: `CREATE USER` (6), `GRANT` (7), `CREATE DATABASE` (8), `CREATE TABLE` (9), `Write_rows` (10, 11),
`Update_rows` (12). При формате ROW в журнал пишутся измененные строки, а не текст запроса.

## Итог

| Проверка | Результат |
|---|---|
| Оба сервера запущены, разные `server_id`, GTID включен | да |
| Replica подключена по GTID (`Auto_Position: 1`), потоки IO и SQL работают | да |
| CREATE DATABASE / CREATE TABLE / INSERT / UPDATE с source появляются на replica | да |
| Одинаковые GTID транзакций на source и replica | да |
| Прямая запись на replica запрещена (`ERROR 1290`) | да |
| После `STOP`/`START REPLICA` replica сама догоняет пропущенные транзакции | да |

## Как повторить

```bash
cd ~/Documents/HSE/operating_systems_2026/hse_operating_systems_2026/Hw_7_manual
./start.sh
docker compose exec source mysql -uroot -proot --prompt="source> "
docker compose exec replica mysql -uroot -proot --prompt="replica> "
```

Затем выполнить SQL из шагов 3–9. Подробный сценарий защиты — в `DEFENSE.md`.

## Документация

- MySQL 8.4: Setting Up Replication Using GTIDs — https://dev.mysql.com/doc/refman/8.4/en/replication-gtids-howto.html
- GTID Auto-Positioning — https://dev.mysql.com/doc/refman/8.4/en/replication-gtids-auto-positioning.html
- CHANGE REPLICATION SOURCE TO — https://dev.mysql.com/doc/refman/8.4/en/change-replication-source-to.html
