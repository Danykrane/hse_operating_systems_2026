# ДЗ 7.1. Защита: репликация MySQL master-slave с GTID (руками)

Скрипт только запускает два пустых сервера MySQL. Пользователя для репликации, подключение
replica к source, проверку и демонстрацию GTID ты делаешь руками на глазах у преподавателя.

Термины: в MySQL 8.4 master называется **source**, slave называется **replica**.
Команды `CHANGE MASTER`, `START SLAVE`, `SHOW SLAVE STATUS` устарели, а в 8.4 часть из них уже удалена.

## Шпаргалка на 5 минут

Заранее, до вызова: запустить OrbStack и выполнить `./start.sh`. Открыть в Terminal две вкладки
в папке `Hw_7_manual`: в первой войти в source, во второй в replica (команды ниже).

```bash
docker compose exec source mysql -uroot -proot --prompt="source> "
```

```bash
docker compose exec replica mysql -uroot -proot --prompt="replica> "
```

| Где | Команда |
|---|---|
| Terminal | `cat config/source.cnf config/replica.cnf` |
| source | `CREATE USER 'repl'@'%' IDENTIFIED BY 'repl';` `GRANT REPLICATION SLAVE ON *.* TO 'repl'@'%';` |
| replica | `CHANGE REPLICATION SOURCE TO SOURCE_HOST='source', SOURCE_USER='repl', SOURCE_PASSWORD='repl', SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1;` |
| replica | `START REPLICA;` `SHOW REPLICA STATUS\G` |
| replica | `SET GLOBAL super_read_only = ON;` |
| source | `CREATE DATABASE hw7;` `CREATE TABLE hw7.students (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50));` `INSERT INTO hw7.students(name) VALUES ('Artem'),('Ivan');` |
| replica | `SELECT * FROM hw7.students;` `SELECT @@GLOBAL.gtid_executed;` |
| replica | `INSERT INTO hw7.students(name) VALUES ('hack');` |
| replica, потом source | `STOP REPLICA;`, на source: `INSERT INTO hw7.students(name) VALUES ('Offline');` |
| replica | `SELECT * FROM hw7.students;` `START REPLICA;` `SELECT * FROM hw7.students;` |
| DBeaver | обновить таблицу `students` на обоих подключениях (F5) |











## 0. Что в папке

| Файл | Что делает |
|---|---|
| `compose.yaml` | два контейнера `mysql:8.4`: `source` (порт Mac 3307) и `replica` (порт Mac 3308), пароль root `root` |
| `config/source.cnf` | настройки source: `server-id=1`, binlog, GTID |
| `config/replica.cnf` | настройки replica: `server-id=2`, binlog, relay log, GTID |
| `start.sh` | удаляет старый стенд, поднимает два сервера, печатает их настройки |
| `README.md` | отчет со скриншотами |

Перед парой: открыть OrbStack (иконка в строке меню должна быть активной).

## 1. Скрипт: базовый запуск

Открыть Terminal и выполнить:

```bash
cd ~/Documents/HSE/operating_systems_2026/hse_operating_systems_2026/Hw_7_manual
```

```bash
cat config/source.cnf config/replica.cnf
```

**Что говорить про конфиги:**

| Параметр | Зачем |
|---|---|
| `server-id = 1` / `2` | у каждого сервера свой номер. Если номера совпадут, replica откажется подключаться |
| `log-bin = mysql-bin` | включает бинарный журнал (binlog): в него source записывает каждое изменение данных. Replica читает именно его |
| `relay-log = relay-bin` (replica) | промежуточный журнал на replica: сюда складываются события, скачанные с source, перед применением |
| `gtid-mode = ON` | каждой транзакции присваивается глобальный ID вида `UUID_сервера:номер` |
| `enforce-gtid-consistency = ON` | запрещает операции, которые нельзя безопасно записать с GTID (например, `CREATE TABLE ... SELECT`). Без него `gtid-mode=ON` не включится |

```bash
cat start.sh
```

**Что говорить про скрипт:**

| Строка | Что делает |
|---|---|
| `docker compose down -v` | останавливает и удаляет контейнеры и их тома с данными: начинаем с чистого листа |
| `docker compose up -d --wait` | запускает оба контейнера в фоне и ждет, пока MySQL внутри будет готов (healthcheck `mysqladmin ping`) |
| `docker compose ps` | показывает, что оба контейнера `healthy` и какие порты проброшены |
| цикл `SELECT @@server_id, @@gtid_mode...` | на каждом сервере проверяет, что конфиг применился |

```bash
./start.sh
```

**Что увидишь и что сказать:**

```
hw7m-replica-1 ... Up (healthy)  127.0.0.1:3308->3306/tcp
hw7m-source-1  ... Up (healthy)  127.0.0.1:3307->3306/tcp
== source
@@server_id  @@gtid_mode  @@enforce_gtid_consistency  @@log_bin
1            ON           ON                          1
== replica
2            ON           ON                          1
```

«Два независимых сервера, у каждого свои данные. server_id разные, GTID и binlog включены.
Репликации между ними пока нет — дальше настраиваю ее руками.»

Предупреждение `Using a password on the command line interface can be insecure` — это просто
напоминание MySQL, что пароль передан в командной строке. Для учебного стенда нормально.

## 2. Руками: два окна консоли MySQL

Открыть в Terminal две вкладки (Cmd+T). В обеих сначала:

```bash
cd ~/Documents/HSE/operating_systems_2026/hse_operating_systems_2026/Hw_7_manual
```

Вкладка 1, source (master):

```bash
docker compose exec source mysql -uroot -proot --prompt="source> "
```

Вкладка 2, replica (slave):

```bash
docker compose exec replica mysql -uroot -proot --prompt="replica> "
```

`docker compose exec source` запускает команду внутри контейнера `source`,
`mysql -uroot -proot` — консольный клиент MySQL под root, `--prompt` — чтобы приглашение показывало,
на каком ты сервере. Дальше все команды вводятся в эти консоли, каждая заканчивается `;`.

### Шаг 1. Source: смотрим GTID до настройки

```sql
SELECT @@server_id, @@server_uuid, @@gtid_mode;
SELECT @@GLOBAL.gtid_executed;
```

Вывод примерно: `d8e9e928-...:1-5`.

«`server_uuid` — уникальный ID сервера, он же первая часть каждого GTID. `gtid_executed` — набор всех
транзакций, выполненных на сервере. Уже есть 1-5: это служебные транзакции, которые Docker выполнил
при инициализации (очистка таблиц часовых поясов).»

### Шаг 2. Source: пользователь для репликации

```sql
CREATE USER 'repl'@'%' IDENTIFIED BY 'repl';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'%';
SELECT user, host FROM mysql.user WHERE user = 'repl';
```

«Replica подключается к source как обычный клиент. Ей нужен отдельный пользователь с единственным
правом `REPLICATION SLAVE` — право читать binlog. `'%'` — подключаться можно с любого хоста
(replica в соседнем контейнере).»

### Шаг 3. Replica: подключаем к source по GTID

```sql
CHANGE REPLICATION SOURCE TO
  SOURCE_HOST = 'source',
  SOURCE_PORT = 3306,
  SOURCE_USER = 'repl',
  SOURCE_PASSWORD = 'repl',
  SOURCE_AUTO_POSITION = 1,
  GET_SOURCE_PUBLIC_KEY = 1;
```

| Параметр | Зачем |
|---|---|
| `SOURCE_HOST = 'source'` | имя контейнера; Docker сам резолвит его в IP внутри своей сети |
| `SOURCE_PORT = 3306` | порт внутри сети Docker (3307 — это порт только для Mac) |
| `SOURCE_USER/PASSWORD` | пользователь из шага 2 |
| `SOURCE_AUTO_POSITION = 1` | **главное для задания со звездочкой**: replica сама сообщает source, какие GTID у нее уже есть, и получает только недостающие. Имя binlog-файла и позицию указывать не надо |
| `GET_SOURCE_PUBLIC_KEY = 1` | в MySQL 8 пароли по умолчанию `caching_sha2_password`. Без SSL пароль надо зашифровать открытым RSA-ключом source; параметр разрешает этот ключ запросить. Без него replica зависнет в `Connecting` с ошибкой «Authentication requires secure connection» |

```sql
START REPLICA;
SHOW REPLICA STATUS\G
```

`\G` выводит результат вертикально: одно поле — одна строка.

**Что показать в выводе `SHOW REPLICA STATUS\G`:**

| Поле | Значение | Что значит |
|---|---|---|
| `Source_Host` | `source` | куда подключена |
| `Replica_IO_Running` | `Yes` | поток-приемник (receiver) работает: подключен к source и качает binlog в relay log |
| `Replica_SQL_Running` | `Yes` | поток-исполнитель (applier) работает: применяет события из relay log к данным |
| `Last_IO_Error`, `Last_SQL_Error` | пусто | ошибок нет |
| `Seconds_Behind_Source` | `0` | не отстает |
| `Retrieved_Gtid_Set` | `uuid_source:1-7` | какие транзакции source уже получены |
| `Executed_Gtid_Set` | `uuid_replica:1-5, uuid_source:1-7` | какие транзакции применены. Часть с UUID replica — ее собственные служебные транзакции |
| `Auto_Position` | `1` | репликация по GTID |

«Replica сразу получила все 7 транзакций source, включая создание пользователя repl:
GTID не нужна стартовая позиция, replica берет все, чего у нее нет.»

### Шаг 4. Replica: запрещаем прямую запись

```sql
SET GLOBAL super_read_only = ON;
```

«На slave никто не должен писать напрямую, иначе данные разойдутся с master. `super_read_only`
запрещает запись даже root. Поток репликации при этом продолжает работать.»

### Шаг 5. Source: создаем данные

```sql
CREATE DATABASE hw7;
CREATE TABLE hw7.students (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50));
INSERT INTO hw7.students(name) VALUES ('Artem'), ('Ivan');
SELECT * FROM hw7.students;
SELECT @@GLOBAL.gtid_executed;
```

Вывод GTID: `uuid_source:1-10`. «Три новые транзакции: 8 — CREATE DATABASE, 9 — CREATE TABLE, 10 — INSERT
(один INSERT на две строки — одна транзакция).»

### Шаг 6. Replica: данные приехали

```sql
SHOW DATABASES;
SELECT * FROM hw7.students;
SELECT @@GLOBAL.gtid_executed;
```

На replica те же строки и в GTID тот же `uuid_source:1-10`: «Транзакция сохраняет свой GTID на всех
серверах. Значит, по GTID видно, что именно эта транзакция с master уже применена на slave.»

### Шаг 7. Replica: попытка записи

```sql
INSERT INTO hw7.students(name) VALUES ('hack');
```

Ожидаемо: `ERROR 1290 (HY000): The MySQL server is running with the --super-read-only option...`
«Это нормально, так и задумано.»

### Шаг 8. GTID в действии: остановка и догон

Replica:

```sql
STOP REPLICA;
```

Source:

```sql
INSERT INTO hw7.students(name) VALUES ('Offline');
UPDATE hw7.students SET name = 'Ivan Petrov' WHERE id = 2;
SELECT * FROM hw7.students;
```

Replica:

```sql
SELECT * FROM hw7.students;
```

Новой строки нет, Ivan не изменился: репликация остановлена.

```sql
START REPLICA;
SELECT * FROM hw7.students;
SHOW REPLICA STATUS\G
```

Теперь есть `Offline` и `Ivan Petrov`, `Retrieved_Gtid_Set` = `uuid_source:1-12`.
«После старта replica отправила source свой набор GTID (1-10), source по нему понял, что не хватает
11 и 12, и прислал только их. Никаких файлов и позиций я не указывал — в этом смысл GTID.»

### Шаг 9 (если спросят). Как это выглядит в binlog

Source:

```sql
SHOW BINARY LOGS;
SHOW BINLOG EVENTS IN 'mysql-bin.000003';
```

Видно чередование: `Gtid` (`SET @@SESSION.GTID_NEXT= 'uuid:8'`) и следом сама транзакция
(`CREATE DATABASE hw7`, `Write_rows`, `Update_rows`, `COMMIT`). «Перед каждой транзакцией в binlog
записан ее GTID. Формат ROW: в журнал пишутся сами измененные строки, а не текст запроса.»

Выйти из консоли: `exit`.

## Вариант: подключение по IP-адресу вместо docker exec

`docker compose exec` запускает клиент `mysql` внутри контейнера. Можно иначе: запустить клиент на самом Mac
и подключиться к серверу по сети, по IP и порту. Клиент установлен через `brew install mysql-client`.

### Клиент на Mac → сервер по IP и порту

Контейнеры пробрасывают порты на Mac: source — `127.0.0.1:3307`, replica — `127.0.0.1:3308`.

В каждой вкладке Terminal сначала добавить клиент в `PATH` (он установлен в отдельную папку):

```bash
export PATH="/opt/homebrew/opt/mysql-client/bin:$PATH"
```

Вкладка source:

```bash
mysql -h 127.0.0.1 -P 3307 -uroot -proot --get-server-public-key --prompt="source> "
```

Вкладка replica:

```bash
mysql -h 127.0.0.1 -P 3308 -uroot -proot --get-server-public-key --prompt="replica> "
```

| Часть команды | Что значит |
|---|---|
| `-h 127.0.0.1` | IP-адрес сервера (Mac, порт проброшен в контейнер) |
| `-P 3307` / `-P 3308` | порт: 3307 — source, 3308 — replica |
| `-uroot -proot` | пользователь и пароль |
| `--get-server-public-key` | без SSL разрешает клиенту запросить RSA-ключ сервера для передачи пароля. То же, что `GET_SOURCE_PUBLIC_KEY=1` у replica и `allowPublicKeyRetrieval` в DBeaver |

Как показать, что подключение сетевое:

```sql
SELECT @@server_id, USER();
```

`USER()` вернет `root@192.168.147.1`: сервер видит клиента как подключение по сети с IP шлюза Docker.
Все остальные SQL-команды такие же, как в основном сценарии.

### Replica → source по IP вместо имени

В `CHANGE REPLICATION SOURCE` вместо имени контейнера `source` можно указать его IP во внутренней сети Docker.
Узнать IP (в Terminal на Mac):

```bash
docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' hw7m-source-1
```

Вывод, например, `192.168.147.2`. Тогда на replica:

```sql
CHANGE REPLICATION SOURCE TO SOURCE_HOST='192.168.147.2', SOURCE_PORT=3306, SOURCE_USER='repl', SOURCE_PASSWORD='repl', SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1;
```

Порт здесь `3306`: replica обращается к source внутри сети Docker, а не через проброшенный порт Mac.

### Ограничения

- После `./start.sh` сеть Docker создается заново, и IP контейнеров может поменяться. Узнавать IP командой выше перед `CHANGE REPLICATION SOURCE`.
  Имя `source` от этого не зависит, поэтому в основном сценарии используется оно.
- С Mac напрямую на IP контейнера (`192.168.147.2`) подключиться нельзя. С Mac подключаться через `127.0.0.1:3307` и `127.0.0.1:3308`.
- Первое подключение после перезапуска сервера без `--get-server-public-key` может упасть с ошибкой авторизации, поэтому флаг указывать всегда.

## 3. DBeaver

Серверы проброшены на Mac: source — `localhost:3307`, replica — `localhost:3308`.

Для каждого сервера:

1. **Database → New Database Connection → MySQL → Next.**
2. Server Host `localhost`, Port `3307` (для replica `3308`), Username `root`, Password `root`.
3. Вкладка **Driver properties**: `allowPublicKeyRetrieval` = `true`, `useSSL` = `false`
   (та же причина, что `GET_SOURCE_PUBLIC_KEY` выше).
4. Если DBeaver предложит скачать драйвер MySQL — согласиться.
5. **Test Connection** → **Finish**. Переименовать соединения: `source (master)` и `replica (slave)`
   (правый клик → Rename).

**Что показывать:**

- Слева у обоих соединений раскрыть `Databases → hw7 → Tables → students`, вкладка **Data**: строки одинаковые.
- На `source (master)`: правый клик → **SQL Editor → Open SQL script**, ввести
  `INSERT INTO hw7.students(name) VALUES ('From DBeaver');` и нажать Cmd+Enter.
- На `replica (slave)`: открыть таблицу `students`, вкладка Data, нажать F5 (обновить). Новая строка там.
- В SQL-редакторе replica выполнить `SHOW REPLICA STATUS;` — те же поля, что в консоли, в виде таблицы.
- В SQL-редакторе replica попробовать `INSERT` — DBeaver покажет ту же ошибку 1290.

## 4. Если что-то пошло не так

| Симптом | Причина и что делать |
|---|---|
| `Cannot connect to the Docker daemon` | не запущен OrbStack: открыть его и подождать 10 секунд |
| `Replica_IO_Running: Connecting`, «Authentication requires secure connection» | забыт `GET_SOURCE_PUBLIC_KEY = 1`: `STOP REPLICA;` и повторить шаг 3 |
| `Replica_IO_Running: Connecting`, ошибка 1045 | неверный пароль/пользователь: проверить шаг 2 |
| `Replica_SQL_Running: No` | смотреть `Last_SQL_Error`. Обычно кто-то писал прямо в replica |
| хочется начать заново | `exit` из консолей и снова `./start.sh` |

После пары остановить стенд:

```bash
docker compose down -v
```

## 5. Вопросы преподавателя

**Как работает репликация?** Source пишет каждую транзакцию в binlog. На replica поток IO (receiver)
подключается к source, читает binlog и складывает события в relay log. Поток SQL (applier) применяет
события из relay log к своим таблицам.

**Чем GTID лучше классической репликации?** Классическая: в `CHANGE REPLICATION SOURCE` надо указать
`SOURCE_LOG_FILE` и `SOURCE_LOG_POS` (взять из `SHOW BINARY LOG STATUS` на source), и replica помнит
позицию в конкретном файле. С GTID каждая транзакция имеет глобальный ID, replica хранит набор выполненных
GTID, и при подключении source сам вычисляет, что прислать. Проще восстановление после остановки и
переключение replica на другой source: позиции в разных серверах разные, а GTID одинаковые.

**Из чего состоит GTID?** `server_uuid` сервера, где транзакция выполнена впервые, и порядковый номер:
`d8e9e928-...:11`. Набор записывается диапазонами: `uuid:1-12`.

**Почему на replica в `gtid_executed` два UUID?** Один — транзакции source, приехавшие по репликации.
Второй — собственные служебные транзакции replica при инициализации Docker. Это нормально.

**Зачем `enforce_gtid_consistency`?** Чтобы каждая транзакция однозначно получила один GTID. Запрещены
операции, которые нельзя так записать: `CREATE TABLE ... SELECT`, смешивание транзакционных и
нетранзакционных таблиц в одной транзакции.

**Синхронная ли это репликация?** Нет, асинхронная: source подтверждает COMMIT, не дожидаясь replica.
Если source упадет сразу после COMMIT, последняя транзакция может не дойти. Есть полусинхронный плагин,
но в задании он не нужен.

**Что будет, если source удалит старые binlog, пока replica выключена?** Replica не сможет догнать
(ошибка 1236): нужные GTID уже недоступны. Тогда replica восстанавливают из свежего бэкапа source.

**Это бэкап?** Нет: `DELETE` и `DROP` тоже реплицируются. Реплика нужна для чтения, отказоустойчивости
и бэкапа без нагрузки на source.

**Зачем Docker?** Два независимых сервера MySQL на одном Mac без установки MySQL в систему. У каждого
контейнера свой диск (данные), своя сеть и свой `server_uuid`. Это та же изоляция процессов
(namespaces, cgroups), что мы проходили в курсе.
