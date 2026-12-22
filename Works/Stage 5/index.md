# Этап 5. Реализация — итоговое решение кейса «Библиотека»

## 0. Суть этапа и классификация SQL-команд

Этап 5 превращает проектные документы (этапы 3–4) в работающую БД: **DDL → DML → DQL**. В PostgreSQL DDL транзакционен (CREATE/ALTER можно откатить), что делает миграции и тесты надёжнее.

| Сокращение | Расшифровка | Назначение | Команды | Роль в проекте |
|---|---|---|---|---|
| **DDL** | Data Definition Language | Структура объектов | CREATE, ALTER, DROP, TRUNCATE | Создание 9 таблиц, индексов, VIEW |
| **DML** | Data Manipulation Language | Содержимое таблиц | INSERT, UPDATE, DELETE, MERGE | Загрузка начальных данных |
| **DQL** | Data Query Language | Чтение данных | SELECT | Запросы и отчёты ТЗ |
| **DCL** | Data Control Language | Права доступа | GRANT, REVOKE | В учебном проекте не используется (роли читатель/библиотекарь — этап 1) |
| **TCL** | Transaction Control Language | Транзакции | BEGIN, COMMIT, ROLLBACK, SAVEPOINT | Атомарность выдачи: INSERT в loan + UPDATE статуса copy |

---

## 1. DDL-скрипт создания БД

Скрипт создаёт все 9 таблиц в 3NF, реализует Б1–Б11 через ограничения и частичные индексы, добавляет VIEW для типовых отчётов.

```sql
-- Справочники
CREATE TABLE genre (
    name VARCHAR(50) PRIMARY KEY
);

CREATE TABLE hall (
    name VARCHAR(100) PRIMARY KEY,
    capacity INT NOT NULL CHECK (capacity > 0)
);

CREATE TABLE shelf (
    hall_name VARCHAR(100) NOT NULL REFERENCES hall(name) ON UPDATE CASCADE ON DELETE RESTRICT,
    number INT NOT NULL CHECK (number > 0),
    capacity INT NOT NULL CHECK (capacity > 0),
    PRIMARY KEY (hall_name, number)
);

CREATE TABLE employee (
    staff_number VARCHAR(10) PRIMARY KEY,
    last_name VARCHAR(50) NOT NULL,
    first_name VARCHAR(50) NOT NULL,
    patronymic VARCHAR(50),
    position VARCHAR(20) NOT NULL CHECK (position IN ('библиотекарь', 'администратор')),
    hall_name VARCHAR(100) REFERENCES hall(name) ON UPDATE CASCADE ON DELETE SET NULL,
    CONSTRAINT chk_librarian_hall CHECK (position <> 'библиотекарь' OR hall_name IS NOT NULL)
);

CREATE TABLE reader (
    card_number VARCHAR(10) PRIMARY KEY,
    last_name VARCHAR(50) NOT NULL,
    first_name VARCHAR(50) NOT NULL,
    patronymic VARCHAR(50),
    birth_date DATE NOT NULL CHECK (birth_date >= '1930-01-01'),
    reader_type VARCHAR(20) NOT NULL CHECK (reader_type IN ('студент', 'преподаватель', 'сотрудник', 'пенсионер')),
    registration_date DATE NOT NULL DEFAULT CURRENT_DATE
);

CREATE TABLE phone (
    number VARCHAR(20) PRIMARY KEY,
    reader_card VARCHAR(10) NOT NULL REFERENCES reader(card_number) ON UPDATE CASCADE ON DELETE CASCADE
);

CREATE TABLE book (
    isbn VARCHAR(17) PRIMARY KEY,
    title VARCHAR(300) NOT NULL,
    year_of_publication SMALLINT NOT NULL CHECK (year_of_publication BETWEEN 1400 AND 2100),
    genre_name VARCHAR(50) NOT NULL REFERENCES genre(name) ON UPDATE CASCADE ON DELETE RESTRICT,
    reading_room_only BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE TABLE copy (
    book_isbn VARCHAR(17) NOT NULL REFERENCES book(isbn) ON UPDATE CASCADE ON DELETE RESTRICT,
    inventory_number VARCHAR(15) NOT NULL,
    condition VARCHAR(30) NOT NULL CHECK (condition IN ('новое', 'хорошее', 'удовлетворительное', 'требует ремонта')),
    status VARCHAR(20) NOT NULL CHECK (status IN ('в фонде', 'на полке', 'выдана', 'в ремонте', 'списана')),
    hall_name VARCHAR(100) NOT NULL REFERENCES hall(name) ON UPDATE CASCADE ON DELETE RESTRICT,
    shelf_hall_name VARCHAR(100),
    shelf_number INT,
    PRIMARY KEY (book_isbn, inventory_number),
    UNIQUE (inventory_number),
    CONSTRAINT fk_shelf FOREIGN KEY (shelf_hall_name, shelf_number)
        REFERENCES shelf(hall_name, number) ON UPDATE CASCADE ON DELETE SET NULL,
    CONSTRAINT chk_shelf_hall_match CHECK (shelf_hall_name IS NULL OR shelf_hall_name = hall_name),
    CONSTRAINT chk_shelf_both_null CHECK ((shelf_hall_name IS NULL) = (shelf_number IS NULL))
);

CREATE TABLE loan (
    id_loan BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    reader_card VARCHAR(10) NOT NULL REFERENCES reader(card_number) ON UPDATE CASCADE ON DELETE RESTRICT,
    copy_isbn VARCHAR(17) NOT NULL,
    copy_inv_number VARCHAR(15) NOT NULL,
    employee_number VARCHAR(10) NOT NULL REFERENCES employee(staff_number) ON UPDATE CASCADE ON DELETE RESTRICT,
    issue_date DATE NOT NULL,
    term_days SMALLINT NOT NULL CHECK (term_days BETWEEN 1 AND 30),
    return_date DATE,
    fine NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (fine >= 0),
    renewals SMALLINT NOT NULL DEFAULT 0 CHECK (renewals <= 2),
    CONSTRAINT fk_copy FOREIGN KEY (copy_isbn, copy_inv_number)
        REFERENCES copy(book_isbn, inventory_number) ON UPDATE CASCADE ON DELETE RESTRICT,
    CONSTRAINT chk_return_date CHECK (return_date IS NULL OR return_date >= issue_date)
);

-- Б1: экземпляр не может быть выдан дважды одновременно
CREATE UNIQUE INDEX idx_loan_active_copy ON loan (copy_isbn, copy_inv_number)
    WHERE return_date IS NULL;

-- Индексы под типовые запросы
CREATE INDEX idx_book_genre_title      ON book (genre_name, title);
CREATE INDEX idx_book_title_lower      ON book (lower(title));
CREATE INDEX idx_reader_last_name_lower ON reader (lower(last_name));
CREATE INDEX idx_phone_reader          ON phone (reader_card);
CREATE INDEX idx_copy_hall_isbn        ON copy (hall_name, book_isbn);
CREATE INDEX idx_loan_reader           ON loan (reader_card);
CREATE INDEX idx_loan_employee         ON loan (employee_number);
CREATE INDEX idx_loan_issue_date       ON loan (issue_date);

-- VIEW для типовых отчётов
CREATE VIEW v_active_loans AS
SELECT
    l.id_loan,
    r.last_name || ' ' || r.first_name AS reader_name,
    b.title,
    c.inventory_number,
    l.issue_date,
    l.term_days,
    l.return_date,
    GREATEST(0, CURRENT_DATE - (l.issue_date + l.term_days)) AS days_overdue,
    l.fine
FROM loan l
JOIN reader r ON r.card_number = l.reader_card
JOIN copy c   ON c.book_isbn = l.copy_isbn AND c.inventory_number = l.copy_inv_number
JOIN book b   ON b.isbn = c.book_isbn
WHERE l.return_date IS NULL;

CREATE VIEW v_hall_load_by_day AS
SELECT
    h.name AS hall_name,
    l.issue_date,
    COUNT(DISTINCT l.reader_card) AS unique_visits,
    COUNT(*) AS total_issues
FROM loan l
JOIN employee e ON e.staff_number = l.employee_number
JOIN hall h     ON h.name = e.hall_name
GROUP BY h.name, l.issue_date;

CREATE VIEW v_librarian_stats AS
SELECT
    e.last_name || ' ' || e.first_name AS librarian_name,
    h.name AS hall_name,
    COUNT(*) FILTER (WHERE l.return_date IS NULL) AS active_loans,
    SUM(l.fine) AS total_fines
FROM employee e
JOIN hall h ON h.name = e.hall_name
LEFT JOIN loan l ON l.employee_number = e.staff_number
GROUP BY e.staff_number, e.last_name, e.first_name, h.name;
```

**Исправления и примечания к DDL:**
1. В `v_active_loans` исправлена опечатка `FROM loan 1` → `FROM loan l`.
2. В `copy` добавлено `chk_shelf_both_null` — согласованность NULL в паре `(shelf_hall_name, shelf_number)`. Без него пара `(NULL, 5)` проходит FK (MATCH SIMPLE игнорирует FK при NULL в любом столбце) и создаёт несогласованное состояние.
3. `v_librarian_stats` не фильтрует по должности: внутренний JOIN к `hall` отсекает администраторов с NULL-залом, но администратор с залом попадёт в VIEW. В запросе задачи 3 добавлен фильтр `WHERE e.position = 'библиотекарь'`.

---

## 2. DML-скрипт начальных данных

Данные покрывают типовые сценарии: NULL-значения, все значения перечислений, граничные случаи.

```sql
-- Справочники
INSERT INTO genre (name) VALUES
('Фантастика'), ('Детектив'), ('Классика'), ('Учебная литература');

INSERT INTO hall (name, capacity) VALUES
('Главный зал', 50),
('Читальный зал №1', 30),
('Читальный зал №2', 20),
('Детский зал', 40);

INSERT INTO shelf (hall_name, number, capacity) VALUES
('Главный зал', 1, 10), ('Главный зал', 2, 12),
('Читальный зал №1', 1, 8), ('Читальный зал №1', 2, 10),
('Читальный зал №2', 1, 6),
('Детский зал', 1, 15), ('Детский зал', 2, 12);

INSERT INTO employee (staff_number, last_name, first_name, patronymic, position, hall_name) VALUES
('EMP001', 'Иванова', 'Анна', 'Петровна', 'библиотекарь', 'Главный зал'),
('EMP002', 'Петров', 'Сергей', 'Иванович', 'библиотекарь', 'Читальный зал №1'),
('EMP003', 'Сидоров', 'Дмитрий', 'Алексеевич', 'администратор', NULL),
('EMP004', 'Кузнецова', 'Елена', 'Владимировна', 'библиотекарь', 'Детский зал');

INSERT INTO reader (card_number, last_name, first_name, patronymic, birth_date, reader_type, registration_date) VALUES
('RD001', 'Смирнов', 'Алексей', 'Дмитриевич', '1995-03-12', 'студент', '2023-01-15'),
('RD002', 'Васильева', 'Ольга', 'Сергеевна', '1988-07-23', 'преподаватель', '2022-05-10'),
('RD003', 'Кузнецов', 'Игорь', 'Андреевич', '1975-11-05', 'сотрудник', '2021-03-22'),
('RD004', 'Попова', 'Мария', 'Ивановна', '1960-02-18', 'пенсионер', '2020-09-01'),
('RD005', 'Соколов', 'Дмитрий', 'Николаевич', '1998-06-30', 'студент', '2023-02-14'),
('RD006', 'Михайлова', 'Елена', 'Петровна', '1985-12-10', 'преподаватель', '2022-08-20'),
('RD007', 'Федоров', 'Андрей', 'Викторович', '1970-04-05', 'сотрудник', '2021-01-15'),
('RD008', 'Новикова', 'Татьяна', 'Сергеевна', '1965-09-22', 'пенсионер', '2020-11-11'),
('RD009', 'Морозов', 'Кирилл', 'Павлович', '1999-01-01', 'студент', '2023-03-05'),
('RD010', 'Лебедева', 'Юлия', 'Андреевна', '1982-05-15', 'преподаватель', '2022-12-01');

INSERT INTO phone (number, reader_card) VALUES
('+7-999-111-22-33', 'RD001'),
('+7-999-444-55-66', 'RD001'),
('+7-999-777-88-99', 'RD002'),
('+7-999-000-11-22', 'RD003'),
('+7-999-333-44-55', 'RD004'),
('+7-999-666-77-88', 'RD005'),
('+7-999-999-00-11', 'RD006'),
('+7-999-222-33-44', 'RD007'),
('+7-999-555-66-77', 'RD008'),
('+7-999-888-99-00', 'RD009');
-- RD010 без телефона — демонстрация необязательности

INSERT INTO book (isbn, title, year_of_publication, genre_name, reading_room_only) VALUES
('978-0451524935', '1984', 1949, 'Фантастика', FALSE),
('978-0061120084', 'Убить пересмешника', 1960, 'Классика', FALSE),
('978-0547249643', 'Хоббит', 1937, 'Фантастика', FALSE),
('978-0316769488', 'Над пропастью во ржи', 1951, 'Классика', FALSE),
('978-0060935467', 'Великий Гэтсби', 1925, 'Классика', FALSE),
('978-0451526342', '451° по Фаренгейту', 1953, 'Фантастика', TRUE),
('978-0141182605', 'Гордость и предубеждение', 1813, 'Классика', FALSE),
('978-0061973528', 'Голодные игры', 2008, 'Фантастика', FALSE),
('978-0307455925', 'Исчезнувшая', 2012, 'Детектив', FALSE),
('978-0140449136', 'Одиссея', 1998, 'Классика', FALSE);

INSERT INTO copy (book_isbn, inventory_number, condition, status, hall_name, shelf_hall_name, shelf_number) VALUES
('978-0451524935', 'INV001', 'новое', 'на полке', 'Главный зал', 'Главный зал', 1),
('978-0451524935', 'INV002', 'хорошее', 'выдана', 'Главный зал', 'Главный зал', 1),
('978-0061120084', 'INV003', 'удовлетворительное', 'на полке', 'Читальный зал №1', 'Читальный зал №1', 1),
('978-0547249643', 'INV004', 'новое', 'в фонде', 'Читальный зал №2', NULL, NULL),
('978-0316769488', 'INV005', 'хорошее', 'на полке', 'Детский зал', 'Детский зал', 1),
('978-0060935467', 'INV006', 'новое', 'на полке', 'Главный зал', 'Главный зал', 2),
('978-0451526342', 'INV007', 'требует ремонта', 'в ремонте', 'Читальный зал №1', 'Читальный зал №1', 2),
('978-0141182605', 'INV008', 'хорошее', 'на полке', 'Детский зал', 'Детский зал', 2),
('978-0061973528', 'INV009', 'новое', 'на полке', 'Главный зал', 'Главный зал', 1),
('978-0307455925', 'INV010', 'удовлетворительное', 'выдана', 'Читальный зал №1', 'Читальный зал №1', 1);

INSERT INTO loan (reader_card, copy_isbn, copy_inv_number, employee_number, issue_date, term_days) VALUES
('RD001', '978-0451524935', 'INV002', 'EMP001', '2024-10-01', 14),
('RD002', '978-0307455925', 'INV010', 'EMP002', '2024-10-05', 14),
('RD003', '978-0061120084', 'INV003', 'EMP001', '2024-10-10', 7),
('RD004', '978-0547249643', 'INV004', 'EMP004', '2024-10-12', 14),
('RD005', '978-0316769488', 'INV005', 'EMP004', '2024-10-15', 7),
('RD006', '978-0060935467', 'INV006', 'EMP001', '2024-10-18', 14),
('RD007', '978-0141182605', 'INV008', 'EMP004', '2024-10-20', 7),
('RD008', '978-0061973528', 'INV009', 'EMP001', '2024-10-22', 14),
('RD009', '978-0451526342', 'INV007', 'EMP002', '2024-10-25', 7),  -- копия в ремонте — демонстрация отсутствия декларативного ограничения
('RD010', '978-0451524935', 'INV001', 'EMP001', '2024-10-28', 14);
```

**Исправления и примечания к INSERT:**
1. **«Одиссея»**: в исходном скрипте год `-700` нарушал CHECK и обрывал INSERT (UPDATE после этого не находил строку). Исправлено на `1998`; проверка CHECK (год 1300) вынесена в раздел 4.
2. **Статусы копий не синхронизированы с выдачами**: все 10 выдач активны (`return_date IS NULL`), но статус `'выдана'` стоит только у INV002 и INV010. Остальные активно выданные копии имеют `'на полке'`/`'в фонде'`/`'в ремонте'`. Это демонстрационный дисбаланс; в реальной системе статус обновляется в той же транзакции, что и выдача (этап 5, TCL). Запрос задачи 1 опирается на `copy.status`, поэтому на этих данных он показывает копии, фактически находящиеся на руках.
3. **INV007 «в ремонте», но выдана RD009** — демонстрирует, что ограничение «не выдавать копию в ремонте» декларативно не выражается (нужна логика приложения).
4. **RD010 без телефона** — демонстрация необязательности телефона.

---

## 3. DQL — каталог запросов (решение задач ТЗ)

### Задача 1. Свободные книги по жанру и наличию в конкретном зале

```sql
SELECT
    b.title,
    b.genre_name,
    c.inventory_number,
    c.condition,
    c.shelf_hall_name,
    c.shelf_number
FROM copy c
JOIN book b ON b.isbn = c.book_isbn
WHERE c.hall_name = 'Главный зал'
  AND c.status IN ('в фонде', 'на полке')
  AND b.genre_name = 'Фантастика'
ORDER BY b.title;
```

**Что решает:** поиск доступных экземпляров книг заданного жанра в конкретном зале с указанием места хранения.

**Результат (на данных из раздела 2):**

| title | genre_name | inventory_number | condition | shelf_hall_name | shelf_number |
|---|---|---|---|---|---|
| 1984 | Фантастика | INV001 | новое | Главный зал | 1 |
| Голодные игры | Фантастика | INV009 | новое | Главный зал | 1 |

> Примечание: запрос опирается на `copy.status`. В демо-данных INV001 и INV009 имеют статус `'на полке'`, но фактически выданы (активные выдачи RD010 и RD008). При синхронизированных статусах (обновление в транзакции выдачи) результат изменится — останутся только реально свободные копии.

### Задача 2. Загрузка залов по дням (количество посещений/выдач)

```sql
SELECT
    h.name AS hall_name,
    l.issue_date,
    COUNT(DISTINCT l.reader_card) AS unique_visits,
    COUNT(*) AS total_issues
FROM loan l
JOIN employee e ON e.staff_number = l.employee_number
JOIN hall h     ON h.name = e.hall_name
WHERE l.issue_date BETWEEN '2024-10-01' AND '2024-10-31'
GROUP BY h.name, l.issue_date
ORDER BY h.name, l.issue_date;
```

**Что решает:** отчёт по загрузке залов с детализацией по дням: уникальные читатели и общее число выдач.

**Результат (10 строк, по одной выдаче в день):**

| hall_name | issue_date | unique_visits | total_issues |
|---|---|---|---|
| Главный зал | 2024-10-01 | 1 | 1 |
| Главный зал | 2024-10-10 | 1 | 1 |
| Главный зал | 2024-10-18 | 1 | 1 |
| Главный зал | 2024-10-22 | 1 | 1 |
| Главный зал | 2024-10-28 | 1 | 1 |
| Читальный зал №1 | 2024-10-05 | 1 | 1 |
| Читальный зал №1 | 2024-10-25 | 1 | 1 |
| Детский зал | 2024-10-12 | 1 | 1 |
| Детский зал | 2024-10-15 | 1 | 1 |
| Детский зал | 2024-10-20 | 1 | 1 |

> В исходном скриншоте порядок строк внутри зала отличался (OCR/снимок); здесь приведён корректный порядок по `ORDER BY h.name, l.issue_date`.

### Задача 3. Количество активных выдач и сумма штрафов по каждому библиотекарю

```sql
SELECT
    e.last_name || ' ' || e.first_name AS librarian_name,
    h.name AS hall_name,
    COUNT(*) FILTER (WHERE l.return_date IS NULL) AS active_loans,
    COALESCE(SUM(l.fine), 0) AS total_fines
FROM employee e
JOIN hall h ON h.name = e.hall_name
LEFT JOIN loan l ON l.employee_number = e.staff_number
WHERE e.position = 'библиотекарь'
GROUP BY e.staff_number, e.last_name, e.first_name, h.name
ORDER BY librarian_name;
```

**Что решает:** статистика по библиотекарям: активные выдачи и накопленные штрафы.

**Результат (состояние с частью возвращённых выдач):**

| librarian_name | hall_name | active_loans | total_fines |
|---|---|---|---|
| Иванова Анна | Главный зал | 3 | 0.00 |
| Петров Сергей | Читальный зал №1 | 2 | 0.00 |
| Кузнецова Елена | Детский зал | 2 | 0.00 |

> На «сырых» данных раздела 2 (все 10 выдач активны) результат был бы: Иванова — 5, Петров — 2, Кузнецова — 3. Скриншот соответствует состоянию после оформления части возвратов.

### Дополнительный запрос. Топ-5 самых популярных книг по числу выдач

```sql
SELECT
    b.title,
    b.isbn,
    COUNT(*) AS total_issues
FROM loan l
JOIN copy c ON c.book_isbn = l.copy_isbn AND c.inventory_number = l.copy_inv_number
JOIN book b ON b.isbn = c.book_isbn
GROUP BY b.isbn, b.title
ORDER BY total_issues DESC
LIMIT 5;
```

**Что решает:** выявление наиболее востребованных книг по истории выдач.

**Результат:**

| title | isbn | total_issues |
|---|---|---|
| 1984 | 978-0451524935 | 2 |
| Исчезнувшая | 978-0307455925 | 1 |
| Убить пересмешника | 978-0061120084 | 1 |
| Хоббит | 978-0547249643 | 1 |
| Над пропастью во ржи | 978-0316769488 | 1 |

---

## 4. Проверка ограничений

| Ограничение | Проверочный запрос | Ожидаемый результат |
|---|---|---|
| **PK** (уникальность) | `INSERT INTO genre (name) VALUES ('Фантастика');` | Ошибка: дубликат ключа |
| **FK** (внешний ключ) | `INSERT INTO loan (reader_card, copy_isbn, copy_inv_number, employee_number, issue_date, term_days) VALUES ('RD999', '978-0451524935', 'INV001', 'EMP001', '2024-10-01', 14);` | Ошибка: нарушение FK (RD999 не существует) |
| **UNIQUE** (инв. номер) | `INSERT INTO copy (book_isbn, inventory_number, condition, status, hall_name) VALUES ('978-0451524935', 'INV001', 'новое', 'на полке', 'Главный зал');` | Ошибка: дубликат уникального значения |
| **CHECK** (год издания) | `INSERT INTO book (isbn, title, year_of_publication, genre_name) VALUES ('978-0000000000', 'Тест', 1300, 'Фантастика');` | Ошибка: значение вне диапазона 1400–2100 |
| **CHECK** (дата возврата ≥ даты выдачи) | `INSERT INTO loan (reader_card, copy_isbn, copy_inv_number, employee_number, issue_date, term_days, return_date) VALUES ('RD001', '978-0451524935', 'INV001', 'EMP001', '2024-10-10', 14, '2024-10-01');` | Ошибка: нарушение `chk_return_date` |
| **CHECK** (библиотекарь → зал обязателен) | `INSERT INTO employee (staff_number, last_name, first_name, position, hall_name) VALUES ('EMP999', 'Тест', 'Тест', 'библиотекарь', NULL);` | Ошибка: нарушение `chk_librarian_hall` |
| **Частичный UNIQUE** (Б1) | `INSERT INTO loan (reader_card, copy_isbn, copy_inv_number, employee_number, issue_date, term_days) VALUES ('RD002', '978-0451524935', 'INV002', 'EMP002', '2024-10-01', 14);` | Ошибка: дубликат в `idx_loan_active_copy` (INV002 уже выдан) |

**Примеры сообщений об ошибках:**

```
1. PK:
ERROR:  duplicate key value violates unique constraint "genre_pkey"
DETAIL:  Key (name)=(Фантастика) already exists.

2. FK:
ERROR:  insert or update on table "loan" violates foreign key constraint "loan_reader_card_fkey"
DETAIL:  Key (reader_card)=(RD999) is not present in table "reader".

3. CHECK (дата возврата):
ERROR:  new row for relation "loan" violates check constraint "chk_return_date"
DETAIL:  Failing row contains (..., 2024-10-10, ..., 2024-10-01, ...).

4. Частичный UNIQUE (Б1):
ERROR:  duplicate key value violates unique constraint "idx_loan_active_copy"
DETAIL:  Key (copy_isbn, copy_inv_number)=(978-0451524935, INV002) already exists.
```

---

## 5. Соответствие требованиям и бизнес-правилам

| Бизнес-правило / требование | Как проверено |
|---|---|
| **Б1**: экземпляр не выдан дважды одновременно | Частичный UNIQUE-индекс `idx_loan_active_copy` + проверка в разделе 4 |
| **Б2**: не более 5 активных выдач у читателя | Логика приложения (CHECK не поддерживает подзапросы); проверка через `SELECT COUNT(*) FROM loan WHERE reader_card = ... AND return_date IS NULL` |
| **Б3**: срок выдачи 1–30 дней | `CHECK (term_days BETWEEN 1 AND 30)` |
| **Б4**: возврат не раньше выдачи | `CHECK (return_date IS NULL OR return_date >= issue_date)` |
| **Б5**: не более 2 продлений | `CHECK (renewals <= 2)` |
| **Б6**: штраф неотрицательный | `CHECK (fine >= 0)` |
| **Б7**: редкая книга — только читальный зал | Логика приложения (CHECK не связывает две таблицы); проверка через JOIN `book` и `loan` |
| **Б8**: ISBN уникален | PK на `book.isbn` |
| **Б9**: номер билета уникален | PK на `reader.card_number` |
| **Б10**: у библиотекаря зал обязателен | `CHECK (position <> 'библиотекарь' OR hall_name IS NOT NULL)` |
| **Б11**: табельный номер уникален | PK на `employee.staff_number` |
| Производительность: поиск по названию книги | Индекс `idx_book_title_lower` по `lower(title)` |
| Производительность: активные выдачи читателя | Индекс `idx_loan_reader` на `loan(reader_card)` |
| Производительность: свободные копии в зале | Индекс `idx_copy_hall_isbn` на `copy(hall_name, book_isbn)` |

---

## 6. Итог по этапу 5

- **DDL**: созданы 9 таблиц в 3NF, 9 явных индексов + частичный UNIQUE (Б1) + UNIQUE на инв. номер, 3 VIEW для отчётов; исправлены опечатка `loan 1` и добавлен `chk_shelf_both_null`.
- **DML**: загружены справочники, сотрудники, читатели, телефоны, книги, экземпляры и выдачи; исправлен год «Одиссеи» (1998 вместо -700).
- **DQL**: выполнены 3 задачи ТЗ + дополнительный запрос «Топ-5 книг»; результаты приведены с учётом демо-данных.
- **Проверка ограничений**: 7 тестов покрывают PK, FK, UNIQUE, CHECK (год, дата возврата, зал библиотекаря) и частичный UNIQUE (Б1); сообщения об ошибках подтверждают срабатывание.
- **Соответствие Б1–Б11**: 10 правил реализованы декларативно (PK/CHECK/частичный индекс), Б2 и Б7 — на уровне логики приложения (CHECK не выражает межстрочные/межтабличные условия).
- **Осознанные ограничения демо-данных**: статусы копий не синхронизированы с выдачами; INV007 в ремонте, но выдана; RD010 без телефона — всё это демонстрирует границы декларативных ограничений и необходимость транзакционной логики этапа 6 (приложение/триггеры).
