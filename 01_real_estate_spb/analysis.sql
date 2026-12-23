/*
Проект: рынок недвижимости Санкт-Петербурга и Ленинградской области
Диалект: PostgreSQL

Источники: real_estate.flats, real_estate.advertisement,
           real_estate.city, real_estate.type

Важно:
- days_exposition описывает срок размещения объявления, а не факт продажи;
- в аналитическую выборку попадают объявления с рассчитанной датой снятия
  до 01.01.2019 и датой публикации не ранее 01.01.2015;
- пороги исключения выбросов рассчитаны по всей таблице flats.
*/

-- -----------------------------------------------------------------------------
-- 1. Длительность размещения и характеристики объявлений по регионам
-- -----------------------------------------------------------------------------
WITH limits AS (
    SELECT
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY total_area) AS area_max,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY rooms) AS rooms_max,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY balcony) AS balconies_max,
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_max,
        PERCENTILE_CONT(0.01) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_min
    FROM real_estate.flats
),
filtered_flats AS (
    SELECT
        f.id,
        f.type_id,
        f.city_id,
        f.total_area,
        f.rooms,
        f.balcony,
        f.ceiling_height,
        f.parks_around3000
    FROM real_estate.flats AS f
    CROSS JOIN limits AS l
    WHERE f.total_area < l.area_max
      AND (f.rooms < l.rooms_max OR f.rooms IS NULL)
      AND (f.balcony < l.balconies_max OR f.balcony IS NULL)
      AND (
          (f.ceiling_height > l.ceiling_min AND f.ceiling_height < l.ceiling_max)
          OR f.ceiling_height IS NULL
      )
),
classified_listings AS (
    SELECT
        CASE
            WHEN c.city_id = '6X8I' THEN 'Санкт-Петербург'
            ELSE 'Ленинградская область'
        END AS location_group,
        CASE
            WHEN a.days_exposition BETWEEN 1 AND 30 THEN '1-30 days'
            WHEN a.days_exposition BETWEEN 31 AND 90 THEN '31-90 days'
            WHEN a.days_exposition BETWEEN 91 AND 180 THEN '91-180 days'
            WHEN a.days_exposition > 180 THEN '181+ days'
            ELSE 'not classified'
        END AS exposure_group,
        a.last_price / NULLIF(f.total_area, 0) AS price_per_sqm,
        f.total_area,
        f.rooms,
        f.balcony,
        f.ceiling_height,
        f.parks_around3000
    FROM filtered_flats AS f
    JOIN real_estate.advertisement AS a USING (id)
    JOIN real_estate.type AS t USING (type_id)
    JOIN real_estate.city AS c USING (city_id)
    WHERE t.type = 'город'
      AND a.first_day_exposition >= DATE '2015-01-01'
      AND a.days_exposition IS NOT NULL
      AND a.first_day_exposition
          + a.days_exposition::integer * INTERVAL '1 day' < TIMESTAMP '2019-01-01'
)
SELECT
    location_group,
    exposure_group,
    COUNT(*) AS listings_count,
    ROUND(AVG(price_per_sqm)::numeric, 2) AS avg_price_per_sqm,
    ROUND(AVG(total_area)::numeric, 2) AS avg_total_area,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY rooms) AS median_rooms,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY balcony) AS median_balconies,
    ROUND(AVG(ceiling_height)::numeric, 2) AS avg_ceiling_height,
    PERCENTILE_CONT(0.5) WITHIN GROUP (
        ORDER BY parks_around3000
    ) AS median_parks_3km
FROM classified_listings
GROUP BY location_group, exposure_group
ORDER BY location_group, listings_count DESC;


-- -----------------------------------------------------------------------------
-- 2. Сезонность публикации и снятия объявлений (по месяцам, все годы вместе)
-- -----------------------------------------------------------------------------
WITH limits AS (
    SELECT
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY total_area) AS area_max,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY rooms) AS rooms_max,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY balcony) AS balconies_max,
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_max,
        PERCENTILE_CONT(0.01) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_min
    FROM real_estate.flats
),
filtered_flats AS (
    SELECT
        f.id,
        f.type_id,
        f.total_area
    FROM real_estate.flats AS f
    CROSS JOIN limits AS l
    WHERE f.total_area < l.area_max
      AND (f.rooms < l.rooms_max OR f.rooms IS NULL)
      AND (f.balcony < l.balconies_max OR f.balcony IS NULL)
      AND (
          (f.ceiling_height > l.ceiling_min AND f.ceiling_height < l.ceiling_max)
          OR f.ceiling_height IS NULL
      )
),
base AS (
    SELECT
        f.id,
        EXTRACT(MONTH FROM a.first_day_exposition)::integer AS publication_month,
        EXTRACT(
            MONTH FROM a.first_day_exposition
            + a.days_exposition::integer * INTERVAL '1 day'
        )::integer AS removal_month,
        a.last_price / NULLIF(f.total_area, 0) AS price_per_sqm,
        f.total_area
    FROM filtered_flats AS f
    JOIN real_estate.advertisement AS a USING (id)
    JOIN real_estate.type AS t USING (type_id)
    WHERE t.type = 'город'
      AND a.first_day_exposition >= DATE '2015-01-01'
      AND a.days_exposition IS NOT NULL
      AND a.first_day_exposition
          + a.days_exposition::integer * INTERVAL '1 day' < TIMESTAMP '2019-01-01'
),
publication_stats AS (
    SELECT
        publication_month,
        COUNT(*) AS publications_count,
        ROUND(AVG(price_per_sqm)::numeric, 2) AS avg_price_per_sqm_publication,
        ROUND(AVG(total_area)::numeric, 2) AS avg_area_publication
    FROM base
    GROUP BY publication_month
),
removal_stats AS (
    SELECT
        removal_month,
        COUNT(*) AS removals_count,
        ROUND(AVG(price_per_sqm)::numeric, 2) AS avg_price_per_sqm_removal,
        ROUND(AVG(total_area)::numeric, 2) AS avg_area_removal
    FROM base
    GROUP BY removal_month
)
SELECT
    p.publication_month AS month_number,
    p.publications_count,
    COALESCE(r.removals_count, 0) AS removals_count,
    p.avg_price_per_sqm_publication,
    r.avg_price_per_sqm_removal,
    p.avg_area_publication,
    r.avg_area_removal
FROM publication_stats AS p
LEFT JOIN removal_stats AS r
    ON p.publication_month = r.removal_month
ORDER BY month_number;
