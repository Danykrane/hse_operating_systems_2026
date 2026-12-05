# ДЗ 7.1. Шпаргалка для показа: что я ввожу и что это значит

Две вкладки Terminal: слева **source** (master), справа **replica** (slave). Перед показом в первой вкладке выполнить `./start.sh`:
он чисто пересоздает оба сервера. Без этого останутся данные прошлого прогона и `CREATE DATABASE` выдаст ошибку.

## 0. Вход в консоли MySQL

```bash
cd ~/Documents/HSE/operating_systems_2026/hse_operating_systems_2026/Hw_7_manual
./start.sh
docker compose exec source mysql -uroot -proot --prompt="source> "
```

Во второй вкладке:

```bash
cd ~/Documents/HSE/operating_systems_2026/hse_operating_systems_2026/Hw_7_manual
docker compose exec replica mysql -uroot -proot --prompt="replica> "
```

| Часть команды | Что значит |
|---|---|
| `docker compose exec source` | выполнить команду внутри работающего контейнера `source` |
| `mysql -uroot -proot` | консольный клиент MySQL, пользователь `root`, пароль `root` |
| `--prompt="source> "` | приглашение показывает, на каком я сервере |

Что выводит клиент:

- `[Warning] Using a password on the command line...` — пароль передан прямо в команде, его видно в истории. Для учебного стенда допустимо.
- `Server version: 8.4.13` — версия MySQL. В 8.4 master называется source, slave называется replica.
- `\h` — справка самого клиента (`\G`, `exit`, `source` и т. д.), а не команды сервера. На защите вводить не обязательно.

## 1. Source: пользователь для репликации

```sql
CREATE USER 'repl'@'%' IDENTIFIED BY 'repl';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'%';
```

| Команда | Что делаю | Что говорю |
|---|---|---|
| `CREATE USER 'repl'@'%'` | создаю пользователя `repl` с паролем `repl`; `%` — подключаться можно с любого хоста | replica подключается к source как обычный клиент, ей нужна учетная запись |
| `GRANT REPLICATION SLAVE ON *.*` | даю единственное право: читать binlog | лишних прав нет, только чтение журнала изменений |

Вывод: `Query OK, 0 rows affected` — команды выполнены. «0 rows» нормально: строки таблиц здесь не меняются.

## 2. Replica: подключение к source по GTID

```sql
CHANGE REPLICATION SOURCE TO SOURCE_HOST='source', SOURCE_USER='repl', SOURCE_PASSWORD='repl', SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1;
```

| Параметр | Что значит |
|---|---|
| `SOURCE_HOST='source'` | адрес master. `source` — имя контейнера, Docker сам превращает его в IP. Порт по умолчанию 3306 |
| `SOURCE_USER`, `SOURCE_PASSWORD` | пользователь из шага 1 |
| `SOURCE_AUTO_POSITION=1` | **это и есть GTID (задание со звездочкой)**: replica сама говорит source, какие транзакции у нее уже есть, и получает недостающие. Файл binlog и позицию не указываю |
| `GET_SOURCE_PUBLIC_KEY=1` | пароль по умолчанию проверяется плагином `caching_sha2_password`. Без SSL replica запрашивает у source открытый RSA-ключ и шифрует им пароль. Без этого параметра будет `Connecting` с ошибкой «Authentication requires secure connection» |

Вывод: `Query OK, 0 rows affected, 2 warnings`. Это не ошибки, а две заметки (проверено через `SHOW WARNINGS;`):

- `1759 Sending passwords in plain text without SSL/TLS is extremely insecure` — соединение без SSL.
- `1760 Storing MySQL user name or password information in the connection metadata repository is not secure` — пароль
  сохраняется в служебной таблице `mysql.slave_master_info`.

Для учебного стенда допустимо. В продакшене включают SSL.

## 3. Replica: запуск и статус

Лучше вводить двумя отдельными командами с паузой в 1–2 секунды:

```sql
START REPLICA;
SHOW REPLICA STATUS\G
```

`START REPLICA` запускает два потока на replica. `\G` выводит результат вертикально: одно поле — одна строка.

Если ввести `START REPLICA; SHOW REPLICA STATUS\G` одной строкой, статус снимается через миллисекунды после старта.
Так и было у меня: `Replica_IO_State: Checking source version`, `Retrieved_Gtid_Set` пустой, `Source_UUID` пустой.
Replica еще только подключалась. Повторный `SHOW REPLICA STATUS\G` через секунду покажет заполненные поля.

| Поле | Хорошее значение | Что значит |
|---|---|---|
| `Replica_IO_State` | `Waiting for source to send event` | поток IO подключен и ждет новые события. `Checking source version` — еще подключается |
| `Source_Host`, `Source_User`, `Source_Port` | `source`, `repl`, `3306` | куда и под кем подключена |
| `Replica_IO_Running` | `Yes` | поток **IO (receiver)** читает binlog с source и пишет его в relay log |
| `Replica_SQL_Running` | `Yes` | поток **SQL (applier)** применяет события из relay log к данным replica |
| `Last_IO_Errno`, `Last_SQL_Errno` | `0` | ошибок нет |
| `Seconds_Behind_Source` | `0` | отставания нет |
| `Source_Server_Id`, `Source_UUID` | `1`, UUID source | с кем связана. Пока подключение не завершено — `0` и пусто |
| `Retrieved_Gtid_Set` | `uuid_source:1-N` | какие транзакции source уже получены |
| `Executed_Gtid_Set` | `uuid_replica:1-5, uuid_source:1-N` | какие транзакции применены. `uuid_replica:1-5` — собственные служебные транзакции replica при создании контейнера |
| `Auto_Position` | `1` | репликация по GTID |
| `Get_Source_public_key` | `1` | параметр из шага 2 |
| `Source_SSL_Allowed` | `No` | соединение без SSL, отсюда и предупреждение 1759 |

## 4. Replica: запрет прямой записи

```sql
SET GLOBAL super_read_only = ON;
```

Вывод `Query OK`. Теперь на replica не может писать никто, даже root. Поток репликации при этом пишет. Это защищает от рассинхронизации:
если записать что-то прямо в slave, данные разойдутся с master и репликация может остановиться с ошибкой.

## 5. Source: создаю данные

Вводить **один раз**:

```sql
CREATE DATABASE hw7;
CREATE TABLE hw7.students (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50));
INSERT INTO hw7.students(name) VALUES ('Artem'),('Ivan');
```

| Вывод | Что значит |
|---|---|
| `Query OK, 1 row affected` после `CREATE DATABASE` | база создана |
| `Query OK, 0 rows affected` после `CREATE TABLE` | таблица создана |
| `Query OK, 2 rows affected, Records: 2 Duplicates: 0` | вставлены две строки |

Каждая команда — отдельная транзакция со своим GTID: 8 — база, 9 — таблица, 10 — INSERT (одна транзакция на две строки).

**Что было у меня при повторном вводе той же строки:** `ERROR 1007 database exists` и `ERROR 1050 Table already exists` — база и
таблица уже есть, эти команды не выполнились и GTID не получили. Но `INSERT` прошел, поэтому появились строки 3 и 4 (`Artem`, `Ivan`) и GTID 11.
Ничего не сломалось, но на показе лучше не повторять.

## 6. Replica: проверяю, что данные приехали

```sql
SELECT * FROM hw7.students;
SELECT @@GLOBAL.gtid_executed;
```

- В таблице те же строки, что на source, хотя на replica я их не вставлял: они пришли по репликации.
- `gtid_executed` = `aa87f7c3-...:1-5, aa8866c8-...:1-10`. Вторая часть — **UUID source**, транзакции 1–10: те же номера, что на source.
  GTID у транзакции один и тот же на всех серверах. Первая часть — свои служебные транзакции replica.
- После повторной вставки на source GTID стал `1-11`, на replica появились строки 3 и 4: каждая новая транзакция source доходит до replica.

## 7. Replica: попытка записи

```sql
INSERT INTO hw7.students(name) VALUES ('hack');
```

`ERROR 1290 (HY000): The MySQL server is running with the --super-read-only option` — ожидаемая ошибка. Запись на slave запрещена, это проверка шага 4.

## 8. GTID в действии: остановка и догон

| Где | Команда | Что показываю |
|---|---|---|
| replica | `STOP REPLICA;` | останавливаю оба потока, replica отключена от source |
| source | `INSERT INTO hw7.students(name) VALUES ('Offline');` | source продолжает работать; эта транзакция получает GTID 12 |
| replica | `SELECT * FROM hw7.students;` | строки `Offline` нет: репликация остановлена |
| replica | `START REPLICA;` | replica подключается и сообщает source, что у нее GTID `1-11`. Source присылает только недостающую транзакцию 12 |
| replica | подождать 1–2 секунды, потом `SELECT * FROM hw7.students;` | строка `Offline` появилась |
| replica | `SELECT @@GLOBAL.gtid_executed;` | `uuid_source:1-12` — как на source |

**Почему у меня после `START REPLICA; SELECT ...` в одной строке `Offline` не было.** `SELECT` выполнился через миллисекунды после старта,
и поток еще не успел подключиться и применить транзакцию. Репликация **асинхронная**: изменения доходят с небольшой задержкой.
Проверка чуть позже показывает строку 5 `Offline` и GTID `1-12`. Поэтому `START REPLICA` и `SELECT` нужно вводить отдельно, с паузой.

Главная фраза: «Файл и позицию в binlog я нигде не указывал. Replica по набору GTID сама определила, чего ей не хватает».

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

## 9. DBeaver

Серверы проброшены на Mac: **source — `localhost:3307`**, **replica — `localhost:3308`**. Пароль root `root`.

### Подключение (сделать два раза: для 3307 и 3308)

| Шаг | Что сделать |
|---|---|
| 1 | кнопка **New Database Connection** (вилка с плюсом слева вверху) или меню **Database → New Database Connection** |
| 2 | выбрать **MySQL** → **Next** |
| 3 | вкладка **Main**: Connect by **Host**, Server Host `localhost`, Port `3307` (для второго `3308`), Database пусто, Username `root`, Password `root`, галочка **Save password** |
| 4 | вкладка **Driver properties**: если DBeaver предложит скачать драйвер MySQL, нажать **Download**. Затем `allowPublicKeyRetrieval` = `true`, `useSSL` = `false` |
| 5 | **Test Connection...** → должно появиться `Connected`. Потом **Finish** |
| 6 | в списке слева правый клик по подключению → **Rename**: `source (master) 3307` и `replica (slave) 3308` |

Зачем шаг 4: это то же, что `GET_SOURCE_PUBLIC_KEY=1` у replica. Без SSL клиенту нужно разрешить запросить RSA-ключ сервера,
иначе будет ошибка `Public Key Retrieval is not allowed`.

### Что показывать в DBeaver

| Действие | Что видно |
|---|---|
| Раскрыть оба подключения: `Databases → hw7 → Tables → students`, двойной клик, вкладка **Data** | одинаковые строки на master и slave |
| На source: правый клик → **SQL Editor → Open SQL script**, ввести `INSERT INTO hw7.students(name) VALUES ('From DBeaver');`, **Cmd+Enter** | строка добавлена на master |
| На replica: открыть `students`, вкладка Data, **F5** (обновить) | новая строка уже на slave |
| На replica в SQL Editor: `SHOW REPLICA STATUS;` | те же поля, что в консоли, в виде таблицы: `Replica_IO_Running = Yes`, `Replica_SQL_Running = Yes` |
| На replica в SQL Editor: `INSERT INTO hw7.students(name) VALUES ('x');` | ошибка 1290 — запись на slave запрещена |
| Если DBeaver не видит новую базу | правый клик по подключению → **Refresh** (F5) |

Auto-commit в DBeaver включен по умолчанию, поэтому `INSERT` сразу фиксируется и уходит на replica.

## 10. Если спросят

| Вопрос | Ответ |
|---|---|
| Как идут данные? | source пишет транзакцию в binlog → поток IO на replica читает binlog и пишет relay log → поток SQL применяет события к таблицам |
| Что такое GTID? | `server_uuid:номер` — глобальный ID транзакции. Он одинаковый на всех серверах |
| Чем GTID лучше классики? | в классике нужно указать `SOURCE_LOG_FILE` и `SOURCE_LOG_POS`. С GTID replica сама знает, какие транзакции у нее есть. Проще восстановление и переключение на другой master |
| Синхронная ли репликация? | нет, асинхронная: master не ждет slave. Это видно в шаге 8 по задержке |
| Это бэкап? | нет: `DELETE` и `DROP` тоже реплицируются |
