# ДЗ 7.1. Сценарий показа через IP-адрес

Клиент `mysql` запускается на самом Mac и подключается к серверам по сети, по IP и порту, без `docker compose exec`.
Replica подключается к source по IP во внутренней сети Docker, а не по имени `source`.

## Где что вводить

Смотреть на приглашение в начале строки:

| Приглашение | Где ты | Что вводить |
|---|---|---|
| `... %` | Terminal на Mac (zsh) | команды Mac: `cd`, `./start.sh`, `docker ...`, `export`, `mysql ...` |
| `source>` | MySQL на source | только SQL |
| `replica>` | MySQL на replica | только SQL |

Если по ошибке ввести команду Mac в `source>` или `replica>`, MySQL ждет продолжения и показывает `->`.
Набрать `\c` и Enter — ввод сбросится. `exit` — выход из MySQL обратно в Terminal.

## Сценарий

| № | Где (приглашение) | Что ввести | Что получится |
|---|---|---|---|
| 1 | Вкладка 1, Mac `%` | `cd ~/Documents/HSE/operating_systems_2026/hse_operating_systems_2026/Hw_7_manual` | перешел в папку ДЗ |
| 2 | Вкладка 1, Mac `%` | `./start.sh` | два чистых сервера, оба `healthy` |
| 3 | Вкладка 1, Mac `%` | `docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' hw7m-source-1` | IP source, например `192.168.147.2`. **Запомнить** |
| 4 | Вкладка 1, Mac `%` | `export PATH="/opt/homebrew/opt/mysql-client/bin:$PATH"` | теперь работает команда `mysql` |
| 5 | Вкладка 1, Mac `%` | `mysql -h 127.0.0.1 -P 3307 -uroot -proot --get-server-public-key --prompt="source> "` | приглашение `source>` |
| 6 | Вкладка 2 (Cmd+T), Mac `%` | `export PATH="/opt/homebrew/opt/mysql-client/bin:$PATH"` | |
| 7 | Вкладка 2, Mac `%` | `mysql -h 127.0.0.1 -P 3308 -uroot -proot --get-server-public-key --prompt="replica> "` | приглашение `replica>` |
| 8 | `replica>` | `SELECT @@server_id, USER();` | `2`, `root@192.168.147.1`: подключение по сети |
| 9 | `source>` | `CREATE USER 'repl'@'%' IDENTIFIED BY 'repl';` | Query OK |
| 10 | `source>` | `GRANT REPLICATION SLAVE ON *.* TO 'repl'@'%';` | Query OK |
| 11 | `replica>` | `CHANGE REPLICATION SOURCE TO SOURCE_HOST='192.168.147.2', SOURCE_PORT=3306, SOURCE_USER='repl', SOURCE_PASSWORD='repl', SOURCE_AUTO_POSITION=1, GET_SOURCE_PUBLIC_KEY=1;` | Query OK, 2 warnings. **IP из шага 3** |
| 12 | `replica>` | `START REPLICA;` | Query OK |
| 13 | `replica>` | подождать 2 секунды, потом `SHOW REPLICA STATUS\G` | `Source_Host: 192.168.147.2`, IO и SQL `Yes`, `Auto_Position: 1` |
| 14 | `replica>` | `SET GLOBAL super_read_only = ON;` | Query OK |
| 15 | `source>` | `CREATE DATABASE hw7;` | |
| 16 | `source>` | `CREATE TABLE hw7.students (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50));` | |
| 17 | `source>` | `INSERT INTO hw7.students(name) VALUES ('Artem'),('Ivan');` | 2 rows affected |
| 18 | `replica>` | `SELECT * FROM hw7.students;` | те же 2 строки |
| 19 | `replica>` | `SELECT @@GLOBAL.gtid_executed;` | GTID source такие же, как на source |
| 20 | `replica>` | `INSERT INTO hw7.students(name) VALUES ('hack');` | ERROR 1290, так и задумано |
| 21 | `replica>` | `STOP REPLICA;` | |
| 22 | `source>` | `INSERT INTO hw7.students(name) VALUES ('Offline');` | |
| 23 | `replica>` | `SELECT * FROM hw7.students;` | строки `Offline` нет |
| 24 | `replica>` | `START REPLICA;` | |
| 25 | `replica>` | подождать 2 секунды, потом `SELECT * FROM hw7.students;` | строка `Offline` появилась |

## Отличия от обычного сценария

- Шаги 5 и 7: вход через `mysql -h 127.0.0.1 -P ...` вместо `docker compose exec`.
  `-h` — IP сервера, `-P` — порт (3307 — source, 3308 — replica, проброшены с Mac в контейнеры).
  `--get-server-public-key` — без SSL клиенту нужно разрешить запросить RSA-ключ сервера для передачи пароля.
- Шаг 11: `SOURCE_HOST` — IP source из шага 3, а не имя `source`. Порт `3306`: replica обращается к source
  внутри сети Docker, а не через проброшенный порт Mac.

## Ограничения

- После `./start.sh` сеть Docker создается заново, и IP может поменяться. Шаг 3 делать после `./start.sh`.
- С Mac напрямую на IP контейнера (`192.168.147.2`) подключиться нельзя. С Mac подключаться через `127.0.0.1:3307` и `127.0.0.1:3308`.
- `./start.sh` удаляет все данные и закрывает открытые подключения к MySQL. После него заново выполнить шаги 4–7.
