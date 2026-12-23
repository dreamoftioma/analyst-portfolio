/*
Проект: анализ монетизации и активности игроков RPG «Секреты Тёмнолесья»
Диалект: PostgreSQL

Источники:
  fantasy.users  — игроки, раса персонажа и признак payer (0/1);
  fantasy.race   — справочник рас;
  fantasy.events — внутриигровые транзакции;
  fantasy.items  — справочник предметов.

Важно:
- payer — признак из таблицы пользователей; он не тождественен наличию
  транзакций с amount > 0 в fantasy.events;
- для анализа фактической активности используются только события amount > 0;
- суммы amount относятся к игровой экономике и не равны денежной выручке.
*/

-- -----------------------------------------------------------------------------
-- 1. Доля пользователей с признаком payer = 1
-- Средняя по payer корректна как доля при кодировке строго 0/1.
-- Пользователи с payer IS NULL исключаются из знаменателя AVG.
-- -----------------------------------------------------------------------------
SELECT
    COUNT(*) AS users_count,
    COUNT(payer) AS users_with_known_payer_status,
    COUNT(*) FILTER (WHERE payer = 1) AS payer_flag_users_count,
    ROUND(AVG(payer)::numeric, 4) AS payer_flag_users_share
FROM fantasy.users;


-- -----------------------------------------------------------------------------
-- 2. Доля пользователей с payer = 1 по расам персонажей
-- -----------------------------------------------------------------------------
SELECT
    r.race,
    u.race_id,
    COUNT(*) AS users_count,
    COUNT(u.payer) AS users_with_known_payer_status,
    COUNT(*) FILTER (WHERE u.payer = 1) AS payer_flag_users_count,
    ROUND(AVG(u.payer)::numeric, 4) AS payer_flag_users_share
FROM fantasy.users AS u
LEFT JOIN fantasy.race AS r
    ON r.race_id = u.race_id
GROUP BY u.race_id, r.race
ORDER BY users_count DESC, r.race;


-- -----------------------------------------------------------------------------
-- 3. Описательная статистика amount по всем событиям
-- -----------------------------------------------------------------------------
SELECT
    COUNT(*) AS events_count,
    COUNT(amount) AS events_with_amount,
    SUM(amount) AS total_amount,
    MIN(amount) AS min_amount,
    MAX(amount) AS max_amount,
    ROUND(AVG(amount)::numeric, 2) AS avg_amount,
    PERCENTILE_DISC(0.5) WITHIN GROUP (ORDER BY amount) AS median_amount,
    ROUND(STDDEV(amount)::numeric, 2) AS stddev_amount
FROM fantasy.events;


-- -----------------------------------------------------------------------------
-- 4. Статистика по событиям с положительной суммой
-- -----------------------------------------------------------------------------
SELECT
    COUNT(*) AS positive_events_count,
    ROUND(AVG(amount)::numeric, 2) AS avg_amount,
    PERCENTILE_DISC(0.5) WITHIN GROUP (ORDER BY amount) AS median_amount,
    MIN(amount) AS min_amount
FROM fantasy.events
WHERE amount > 0;


-- -----------------------------------------------------------------------------
-- 5. Диагностика событий с нулевыми, отрицательными и отсутствующими суммами
-- -----------------------------------------------------------------------------
SELECT
    COUNT(*) AS events_count,
    COUNT(*) FILTER (WHERE amount = 0) AS zero_amount_events_count,
    COUNT(*) FILTER (WHERE amount < 0) AS negative_amount_events_count,
    COUNT(*) FILTER (WHERE amount IS NULL) AS null_amount_events_count,
    ROUND(
        COUNT(*) FILTER (WHERE amount = 0)::numeric / NULLIF(COUNT(*), 0),
        4
    ) AS zero_amount_events_share
FROM fantasy.events;


-- -----------------------------------------------------------------------------
-- 6. Популярность предметов: количество событий и уникальных покупателей
-- Доля транзакций считается от ВСЕХ событий с amount > 0, даже если код
-- предмета отсутствует в справочнике. Один покупатель может покупать разные
-- предметы, поэтому доли покупателей по предметам не суммируются до 100%.
-- -----------------------------------------------------------------------------
WITH positive_events AS (
    SELECT
        id AS user_id,
        item_code
    FROM fantasy.events
    WHERE amount > 0
),
item_stats AS (
    SELECT
        item_code,
        COUNT(*) AS transactions_count,
        COUNT(DISTINCT user_id) AS unique_buyers_count
    FROM positive_events
    GROUP BY item_code
),
overall_stats AS (
    SELECT
        COUNT(*) AS transactions_count,
        COUNT(DISTINCT user_id) AS unique_buyers_count
    FROM positive_events
)
SELECT
    i.item_code,
    i.game_items AS item_name,
    COALESCE(s.transactions_count, 0) AS transactions_count,
    COALESCE(s.unique_buyers_count, 0) AS unique_buyers_count,
    COALESCE(
        ROUND(s.transactions_count::numeric / NULLIF(o.transactions_count, 0), 4),
        0
    ) AS share_of_positive_transactions,
    COALESCE(
        ROUND(s.unique_buyers_count::numeric / NULLIF(o.unique_buyers_count, 0), 4),
        0
    ) AS share_of_unique_buyers
FROM fantasy.items AS i
LEFT JOIN item_stats AS s
    ON s.item_code = i.item_code
CROSS JOIN overall_stats AS o
ORDER BY transactions_count DESC, i.game_items;


-- -----------------------------------------------------------------------------
-- 7. Ad hoc: активность покупателей по расам персонажей
-- Сначала агрегируем покупки по игроку, чтобы каждый пользователь участвовал
-- в расчёте численности своей расы ровно один раз.
-- -----------------------------------------------------------------------------
WITH user_transactions AS (
    SELECT
        id AS user_id,
        COUNT(*) AS transactions_count,
        SUM(amount) AS total_amount
    FROM fantasy.events
    WHERE amount > 0
    GROUP BY id
),
race_stats AS (
    SELECT
        u.race_id,
        COUNT(*) AS users_count,
        COUNT(t.user_id) AS buyers_count,
        COUNT(t.user_id) FILTER (WHERE u.payer = 1) AS payer_flag_buyers_count,
        COALESCE(SUM(t.transactions_count), 0) AS transactions_count,
        COALESCE(SUM(t.total_amount), 0) AS total_amount
    FROM fantasy.users AS u
    LEFT JOIN user_transactions AS t
        ON t.user_id = u.id
    GROUP BY u.race_id
)
SELECT
    r.race,
    s.race_id,
    s.users_count,
    s.buyers_count,
    s.transactions_count,
    ROUND(s.buyers_count::numeric / NULLIF(s.users_count, 0), 4)
        AS buyers_share_of_all_users,
    ROUND(s.payer_flag_buyers_count::numeric / NULLIF(s.buyers_count, 0), 4)
        AS payer_flag_share_among_buyers,
    ROUND(s.transactions_count::numeric / NULLIF(s.buyers_count, 0), 2)
        AS avg_transactions_per_buyer,
    ROUND(s.total_amount::numeric / NULLIF(s.transactions_count, 0), 2)
        AS avg_amount_per_transaction,
    ROUND(s.total_amount::numeric / NULLIF(s.buyers_count, 0), 2)
        AS avg_total_amount_per_buyer
FROM race_stats AS s
LEFT JOIN fantasy.race AS r
    ON r.race_id = s.race_id
ORDER BY r.race NULLS LAST;
