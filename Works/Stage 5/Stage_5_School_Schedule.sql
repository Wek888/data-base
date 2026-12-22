-- Этап 5. Реализация
-- Предметная область: управление школьным расписанием
-- СУБД: PostgreSQL

-- Для повторного запуска в учебной базе сначала удаляем объекты в обратном порядке.
DROP VIEW IF EXISTS v_teacher_weekly_load;
DROP VIEW IF EXISTS v_class_schedule;
DROP VIEW IF EXISTS v_free_rooms;
DROP TABLE IF EXISTS replacement, lesson, teacher_subject, room, school_class, subject, teacher CASCADE;

-- 1. DDL: создание таблиц
CREATE TABLE teacher (
    teacher_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    staff_number VARCHAR(15) NOT NULL UNIQUE,
    last_name VARCHAR(50) NOT NULL,
    first_name VARCHAR(50) NOT NULL,
    patronymic VARCHAR(50),
    phone VARCHAR(20),
    email VARCHAR(120) UNIQUE
);

CREATE TABLE subject (
    subject_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    subject_name VARCHAR(80) NOT NULL UNIQUE,
    description TEXT
);

CREATE TABLE school_class (
    class_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    class_name VARCHAR(10) NOT NULL UNIQUE,
    student_count SMALLINT NOT NULL CHECK (student_count BETWEEN 1 AND 40),
    class_teacher_id BIGINT REFERENCES teacher(teacher_id) ON UPDATE CASCADE ON DELETE SET NULL
);

CREATE TABLE room (
    room_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_number VARCHAR(10) NOT NULL UNIQUE,
    capacity SMALLINT NOT NULL CHECK (capacity > 0),
    room_type VARCHAR(30) NOT NULL CHECK
        (room_type IN ('обычный', 'компьютерный', 'лаборатория', 'спортивный', 'актовый'))
);

CREATE TABLE teacher_subject (
    teacher_id BIGINT NOT NULL REFERENCES teacher(teacher_id) ON UPDATE CASCADE ON DELETE CASCADE,
    subject_id BIGINT NOT NULL REFERENCES subject(subject_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    PRIMARY KEY (teacher_id, subject_id)
);

CREATE TABLE lesson (
    lesson_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    weekday SMALLINT NOT NULL CHECK (weekday BETWEEN 1 AND 6),
    lesson_number SMALLINT NOT NULL CHECK (lesson_number BETWEEN 1 AND 7),
    class_id BIGINT NOT NULL REFERENCES school_class(class_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    subject_id BIGINT NOT NULL REFERENCES subject(subject_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    teacher_id BIGINT NOT NULL REFERENCES teacher(teacher_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    room_id BIGINT NOT NULL REFERENCES room(room_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    lesson_type VARCHAR(20) NOT NULL DEFAULT 'обычный'
        CHECK (lesson_type IN ('обычный', 'практический', 'контрольный'))
);

CREATE TABLE replacement (
    replacement_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    lesson_id BIGINT NOT NULL REFERENCES lesson(lesson_id) ON UPDATE CASCADE ON DELETE CASCADE,
    replacement_date DATE NOT NULL,
    new_teacher_id BIGINT NOT NULL REFERENCES teacher(teacher_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    reason TEXT
);

-- Б1-Б3: одновременная занятость учителя, кабинета и класса.
CREATE UNIQUE INDEX uq_lesson_teacher_slot ON lesson(teacher_id, weekday, lesson_number);
CREATE UNIQUE INDEX uq_lesson_room_slot ON lesson(room_id, weekday, lesson_number);
CREATE UNIQUE INDEX uq_lesson_class_slot ON lesson(class_id, weekday, lesson_number);

-- Индексы под основные выборки и внешние ключи.
CREATE INDEX idx_lesson_class_day ON lesson(class_id, weekday, lesson_number);
CREATE INDEX idx_lesson_teacher_day ON lesson(teacher_id, weekday, lesson_number);
CREATE INDEX idx_lesson_room_slot ON lesson(room_id, weekday, lesson_number);
CREATE INDEX idx_replacement_lesson_date ON replacement(lesson_id, replacement_date);
CREATE INDEX idx_teacher_last_name_lower ON teacher(lower(last_name));

-- Б6: проверка, что учитель назначен на данный предмет.
CREATE OR REPLACE FUNCTION check_teacher_subject()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM teacher_subject ts
        WHERE ts.teacher_id = NEW.teacher_id AND ts.subject_id = NEW.subject_id
    ) THEN
        RAISE EXCEPTION 'Учитель % не закреплён за предметом %', NEW.teacher_id, NEW.subject_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_check_teacher_subject
BEFORE INSERT OR UPDATE OF teacher_id, subject_id ON lesson
FOR EACH ROW EXECUTE FUNCTION check_teacher_subject();

-- Б7: не более 30 уроков у учителя за неделю.
CREATE OR REPLACE FUNCTION check_teacher_weekly_load()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    current_load INTEGER;
BEGIN
    SELECT COUNT(*) INTO current_load
    FROM lesson
    WHERE teacher_id = NEW.teacher_id
      AND (TG_OP = 'INSERT' OR lesson_id <> NEW.lesson_id);

    IF current_load >= 30 THEN
        RAISE EXCEPTION 'Нагрузка учителя % превысит 30 уроков в неделю', NEW.teacher_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_teacher_weekly_load
BEFORE INSERT OR UPDATE OF teacher_id ON lesson
FOR EACH ROW EXECUTE FUNCTION check_teacher_weekly_load();

-- Представление расписания классов.
CREATE VIEW v_class_schedule AS
SELECT c.class_name, l.weekday, l.lesson_number, s.subject_name,
       t.last_name || ' ' || t.first_name AS teacher_name, r.room_number,
       l.lesson_type
FROM lesson l
JOIN school_class c ON c.class_id = l.class_id
JOIN subject s ON s.subject_id = l.subject_id
JOIN teacher t ON t.teacher_id = l.teacher_id
JOIN room r ON r.room_id = l.room_id;

-- Свободные кабинеты для выбранного дня и номера урока.
CREATE VIEW v_free_rooms AS
SELECT r.room_id, r.room_number, r.capacity, r.room_type
FROM room r
WHERE NOT EXISTS (
    SELECT 1 FROM lesson l
    WHERE l.room_id = r.room_id
      AND l.weekday = 1 AND l.lesson_number = 1
);

-- Нагрузка учителей за неделю.
CREATE VIEW v_teacher_weekly_load AS
SELECT t.teacher_id, t.last_name || ' ' || t.first_name AS teacher_name,
       COUNT(l.lesson_id) AS lessons_per_week
FROM teacher t
LEFT JOIN lesson l ON l.teacher_id = t.teacher_id
GROUP BY t.teacher_id, t.last_name, t.first_name;

-- 2. DML: начальные данные
INSERT INTO teacher (staff_number, last_name, first_name, patronymic, phone, email) VALUES
('T001','Иванова','Анна','Петровна','+7-900-100-00-01','ivanova@school.ru'),
('T002','Петров','Сергей','Иванович','+7-900-100-00-02','petrov@school.ru'),
('T003','Сидорова','Мария','Олеговна',NULL,'sidorova@school.ru'),
('T004','Кузнецов','Дмитрий','Андреевич','+7-900-100-00-04','kuznetsov@school.ru'),
('T005','Смирнова','Елена','Викторовна',NULL,'smirnova@school.ru'),
('T006','Орлов','Павел','Сергеевич','+7-900-100-00-06','orlov@school.ru'),
('T007','Васильева','Ольга','Игоревна',NULL,'vasileva@school.ru'),
('T008','Морозов','Алексей','Денисович','+7-900-100-00-08','morozov@school.ru'),
('T009','Фёдорова','Наталья','Романовна',NULL,'fedorova@school.ru'),
('T010','Никитин','Илья','Максимович','+7-900-100-00-10','nikitin@school.ru');

INSERT INTO subject (subject_name, description) VALUES
('Математика','Алгебра и геометрия'),
('Русский язык','Русский язык и развитие речи'),
('Литература','Изучение художественных произведений'),
('История','История России и мира'),
('Английский язык','Иностранный язык'),
('Физика','Основы физики'),
('Информатика','Информационные технологии'),
('Физическая культура','Практические занятия');

INSERT INTO school_class (class_name, student_count, class_teacher_id) VALUES
('5А',25,1),('5Б',27,2),('6А',24,3),('6Б',26,4),('7А',28,5),
('7Б',23,6),('8А',29,7),('8Б',22,8),('9А',30,9),('9Б',21,10);

INSERT INTO room (room_number, capacity, room_type) VALUES
('101',30,'обычный'),('102',30,'обычный'),('103',32,'обычный'),
('201',30,'компьютерный'),('202',28,'лаборатория'),
('Спортзал',40,'спортивный'),('204',32,'обычный'),('Актовый',60,'актовый');

INSERT INTO teacher_subject (teacher_id, subject_id) VALUES
(1,1),(1,6),(2,2),(2,3),(3,4),(4,5),(5,1),(6,7),(7,3),(8,6),
(9,2),(10,8),(3,1),(4,7),(5,6),(6,5),(7,4),(8,1),(9,3),(10,5);

-- Небольшой, но разнообразный набор уроков для демонстрации запросов.
INSERT INTO lesson (weekday, lesson_number, class_id, subject_id, teacher_id, room_id, lesson_type) VALUES
(1,1,1,1,1,1,'обычный'),
(1,2,1,2,2,2,'обычный'),
(1,1,2,2,2,3,'обычный'),
(1,2,2,1,5,1,'практический'),
(1,3,1,5,4,4,'обычный'),
(2,1,1,4,3,3,'обычный'),
(2,2,1,7,6,4,'практический'),
(2,1,2,1,1,1,'обычный'),
(2,2,2,5,4,2,'обычный'),
(3,1,3,1,5,1,'обычный'),
(3,2,3,3,7,2,'обычный'),
(3,1,4,2,9,3,'обычный'),
(4,1,5,6,8,5,'практический'),
(4,2,5,8,10,6,'практический'),
(4,1,6,7,6,4,'практический'),
(5,1,7,4,3,3,'обычный'),
(5,2,7,1,8,1,'обычный'),
(5,1,8,5,6,2,'обычный'),
(6,1,9,2,2,1,'контрольный'),
(6,2,9,3,7,2,'обычный');

INSERT INTO replacement (lesson_id, replacement_date, new_teacher_id, reason) VALUES
(1,'2026-12-23',8,'Болезнь основного учителя'),
(5,'2026-12-24',6,'Участие учителя в мероприятии'),
(10,'2026-12-25',1,'Временная замена');

-- 3. Каталог запросов (DQL)

-- Задача 1. Расписание выбранного класса на неделю.
SELECT class_name, weekday, lesson_number, subject_name, teacher_name, room_number
FROM v_class_schedule
WHERE class_name = '5А'
ORDER BY weekday, lesson_number;

-- Задача 2. Расписание конкретного учителя.
SELECT class_name, weekday, lesson_number, subject_name, room_number
FROM v_class_schedule
WHERE teacher_name = 'Иванова Анна'
ORDER BY weekday, lesson_number;

-- Задача 3. Свободные кабинеты в выбранный слот (понедельник, 1-й урок).
SELECT r.room_number, r.capacity, r.room_type
FROM room r
WHERE NOT EXISTS (
    SELECT 1 FROM lesson l
    WHERE l.room_id = r.room_id AND l.weekday = 1 AND l.lesson_number = 1
)
ORDER BY r.room_number;

-- Задача 4. Поиск конфликтов по учителю, кабинету и классу.
-- При действующих UNIQUE-индексах запрос обычно возвращает 0 строк;
-- он полезен для проверки уже загруженных данных или старой схемы.
SELECT weekday, lesson_number, 'учитель' AS conflict_type, teacher_id AS object_id, COUNT(*) AS amount
FROM lesson GROUP BY weekday, lesson_number, teacher_id HAVING COUNT(*) > 1
UNION ALL
SELECT weekday, lesson_number, 'кабинет', room_id, COUNT(*)
FROM lesson GROUP BY weekday, lesson_number, room_id HAVING COUNT(*) > 1
UNION ALL
SELECT weekday, lesson_number, 'класс', class_id, COUNT(*)
FROM lesson GROUP BY weekday, lesson_number, class_id HAVING COUNT(*) > 1;

-- Задача 5. Недельная нагрузка каждого учителя, включая тех, у кого пока нет уроков.
SELECT teacher_name, lessons_per_week
FROM v_teacher_weekly_load
ORDER BY lessons_per_week DESC, teacher_name;

-- Задача 6. Учителя с нагрузкой больше 5 уроков (пример GROUP BY + HAVING).
SELECT t.last_name || ' ' || t.first_name AS teacher_name, COUNT(*) AS lesson_count
FROM teacher t JOIN lesson l ON l.teacher_id = t.teacher_id
GROUP BY t.teacher_id, t.last_name, t.first_name
HAVING COUNT(*) > 5
ORDER BY lesson_count DESC;

-- Задача 7. Замены на выбранную дату.
SELECT c.class_name, l.weekday, l.lesson_number, s.subject_name,
       old_t.last_name || ' ' || old_t.first_name AS absent_teacher,
       new_t.last_name || ' ' || new_t.first_name AS replacement_teacher,
       rp.reason
FROM replacement rp
JOIN lesson l ON l.lesson_id = rp.lesson_id
JOIN school_class c ON c.class_id = l.class_id
JOIN subject s ON s.subject_id = l.subject_id
JOIN teacher old_t ON old_t.teacher_id = l.teacher_id
JOIN teacher new_t ON new_t.teacher_id = rp.new_teacher_id
WHERE rp.replacement_date = DATE '2026-12-23'
ORDER BY c.class_name, l.lesson_number;

-- Задача 8. Сколько уроков каждого предмета стоит в расписании.
SELECT s.subject_name, COUNT(l.lesson_id) AS lesson_count
FROM subject s LEFT JOIN lesson l ON l.subject_id = s.subject_id
GROUP BY s.subject_id, s.subject_name
ORDER BY lesson_count DESC, s.subject_name;

-- Задача 9. Предметы, которые ведёт выбранный учитель (EXISTS).
SELECT s.subject_name
FROM subject s
WHERE EXISTS (
    SELECT 1 FROM teacher_subject ts
    WHERE ts.subject_id = s.subject_id AND ts.teacher_id = 1
)
ORDER BY s.subject_name;

-- Задача 10. Топ-5 самых загруженных кабинетов.
SELECT r.room_number, COUNT(*) AS lesson_count
FROM room r JOIN lesson l ON l.room_id = r.room_id
GROUP BY r.room_id, r.room_number
ORDER BY lesson_count DESC, r.room_number
LIMIT 5;

-- Задача 11. Распределение уроков по типу с понятным текстовым статусом (CASE).
SELECT lesson_id,
       CASE lesson_type
         WHEN 'обычный' THEN 'Стандартный урок'
         WHEN 'практический' THEN 'Практическое занятие'
         WHEN 'контрольный' THEN 'Проверка знаний'
         ELSE 'Неизвестный тип'
       END AS lesson_description
FROM lesson
ORDER BY lesson_id;

-- 4. Проверки ограничений. Каждый запрос ниже запускается отдельно,
-- поскольку ожидается ошибка PostgreSQL.
-- PK:
-- INSERT INTO subject(subject_name) VALUES ('Математика');
-- FK:
-- INSERT INTO lesson(weekday,lesson_number,class_id,subject_id,teacher_id,room_id)
-- VALUES (6,7,999,1,1,1);
-- UNIQUE:
-- INSERT INTO room(room_number,capacity,room_type) VALUES ('101',20,'обычный');
-- CHECK weekday:
-- INSERT INTO lesson(weekday,lesson_number,class_id,subject_id,teacher_id,room_id)
-- VALUES (7,1,1,1,1,1);
-- CHECK lesson_number:
-- INSERT INTO lesson(weekday,lesson_number,class_id,subject_id,teacher_id,room_id)
-- VALUES (1,8,1,1,1,1);
-- CHECK room capacity:
-- INSERT INTO room(room_number,capacity,room_type) VALUES ('999',0,'обычный');
-- Б1 учитель занят:
-- INSERT INTO lesson(weekday,lesson_number,class_id,subject_id,teacher_id,room_id)
-- VALUES (1,1,3,1,1,7);
-- Б2 кабинет занят:
-- INSERT INTO lesson(weekday,lesson_number,class_id,subject_id,teacher_id,room_id)
-- VALUES (1,1,3,4,3,1);
-- Б3 класс занят:
-- INSERT INTO lesson(weekday,lesson_number,class_id,subject_id,teacher_id,room_id)
-- VALUES (1,1,3,4,3,7);

-- 5. Безопасный пример изменения: сначала контрольный SELECT, затем транзакция.
-- SELECT lesson_id, teacher_id FROM lesson WHERE lesson_id = 1;
-- BEGIN;
-- UPDATE lesson SET teacher_id = 8 WHERE lesson_id = 1;
-- -- Если проверка прошла:
-- COMMIT;
-- -- Если нет:
-- -- ROLLBACK;

-- 6. Пример экспорта отчёта в CSV из psql:
-- \copy (SELECT * FROM v_teacher_weekly_load ORDER BY teacher_name)
-- TO 'teacher_load.csv' WITH (FORMAT csv, HEADER true, DELIMITER ';', ENCODING 'UTF8');
