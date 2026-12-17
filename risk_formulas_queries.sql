-- B2B Invoice Factoring | Portfolio Risk Analytics
-- Dialect: PostgreSQL 14+. Run this entire script in one session.
-- Source: invoice_data.csv (50,000 rows). The CSV is a separate demonstration
-- dataset, NOT the $15M+ revolving portfolio referenced in README.md.
-- All amounts are assumed to be comparable USD invoice face values. Verify
-- currency and amount semantics before using any output for decisions.

-- 0. STAGING: import every source field as text to preserve raw values.
-- In psql, create the table below, then run the following from the directory
-- containing invoice_data.csv (replace the path as needed):
-- \copy invoices_raw FROM 'invoice_data.csv' WITH (FORMAT csv, HEADER true, NULL '')
-- The explicit column order follows the source CSV header exactly.
CREATE TABLE IF NOT EXISTS invoices_raw (
    business_code text, cust_number text, name_customer text,
    clear_date text, buisness_year text, doc_id text,
    posting_date text, document_create_date text,
    "document_create_date.1" text, due_in_date text,
    invoice_currency text, "document type" text, posting_id text,
    area_business text, total_open_amount text, baseline_create_date text,
    cust_payment_terms text, invoice_id text, "isOpen" text
);
-- Import ONCE into an empty invoices_raw table to avoid duplicate loads.

-- Parse without aborting on malformed values. PostgreSQL's to_date() can
-- normalize impossible dates, so round-trip validation is applied.
CREATE OR REPLACE TEMP VIEW invoice_parsed AS
WITH raw AS (
 SELECT *,
   CASE WHEN posting_date ~ '^\d{1,2}/\d{1,2}/\d{4}$'
        THEN to_date(posting_date,'MM/DD/YYYY') END AS post_candidate,
   CASE WHEN due_in_date ~ '^\d{8}$'
        THEN to_date(due_in_date,'YYYYMMDD') END AS due_candidate,
   CASE WHEN clear_date ~ '^\d{1,2}/\d{1,2}/\d{4} \d{1,2}:\d{2}$'
        THEN to_timestamp(clear_date,'MM/DD/YYYY HH24:MI') END AS clear_candidate
 FROM invoices_raw
), parsed AS (
 SELECT *,
   CASE WHEN post_candidate IS NOT NULL AND
     to_char(post_candidate,'FMMM/FMDD/YYYY') = posting_date
     THEN post_candidate END AS posted_on,
   CASE WHEN due_candidate IS NOT NULL AND
     to_char(due_candidate,'YYYYMMDD') = due_in_date
     THEN due_candidate END AS due_on,
   CASE WHEN clear_candidate IS NOT NULL AND
     to_char(clear_candidate,'FMMM/FMDD/YYYY FMHH24:MI') = clear_date
     THEN clear_candidate::date END AS cleared_on
 FROM raw
)
SELECT invoice_id, cust_number, name_customer, invoice_currency,
       posting_date AS posting_raw, due_in_date AS due_raw,
       clear_date AS clear_raw, total_open_amount AS amount_raw,
       "isOpen" AS status_raw,
       posted_on, due_on, cleared_on,
       CASE WHEN trim(total_open_amount) ~ '^-?\d+(\.\d+)?$'
            THEN trim(total_open_amount)::numeric END AS invoice_amount,
       CASE WHEN "isOpen" IN ('0','1') THEN "isOpen"::integer END AS is_open
FROM parsed;

-- A consistent historical cutoff: latest invoice posting date, not TODAY.
-- If your dataset has a documented snapshot date, replace this view with it.
CREATE OR REPLACE TEMP VIEW portfolio_cutoff AS
SELECT MAX(posted_on) AS as_of_date FROM invoice_parsed;

-- Snapshot status is reconstructed from posting/clear dates, NOT isOpen.
-- Invoice face values are used as a proxy for balances; partial payments,
-- credits, reserves, advances, and write-offs are unavailable.
CREATE OR REPLACE TEMP VIEW invoice_snapshot AS
SELECT p.*, c.as_of_date,
  CASE WHEN p.posted_on <= c.as_of_date
         AND (p.cleared_on IS NULL OR p.cleared_on > c.as_of_date)
       THEN 1 ELSE 0 END AS open_asof,
  CASE WHEN p.cleared_on IS NOT NULL AND p.cleared_on <= c.as_of_date
       THEN (p.cleared_on - p.posted_on) END AS days_to_pay,
  CASE WHEN p.posted_on <= c.as_of_date
         AND (p.cleared_on IS NULL OR p.cleared_on > c.as_of_date)
       THEN (c.as_of_date - p.posted_on) END AS days_outstanding,
  CASE WHEN p.posted_on <= c.as_of_date
         AND (p.cleared_on IS NULL OR p.cleared_on > c.as_of_date)
         AND p.due_on IS NOT NULL
       THEN GREATEST(c.as_of_date - p.due_on,0) END AS days_past_due
FROM invoice_parsed p CROSS JOIN portfolio_cutoff c;

-- 1. DATA QUALITY: investigate, do not automatically delete exceptions.
SELECT COUNT(*) AS source_rows,
 COUNT(*) FILTER (WHERE invoice_id IS NULL OR trim(invoice_id)='') AS missing_invoice_ids,
 COUNT(*) - COUNT(DISTINCT invoice_id) AS nonunique_or_missing_invoice_ids,
 COUNT(*) FILTER (WHERE posted_on IS NULL) AS invalid_post_dates,
 COUNT(*) FILTER (WHERE due_on IS NULL) AS invalid_due_dates,
 COUNT(*) FILTER (WHERE clear_raw IS NOT NULL AND cleared_on IS NULL) AS invalid_clear_dates,
 COUNT(*) FILTER (WHERE invoice_amount IS NULL) AS invalid_amounts,
 COUNT(*) FILTER (WHERE invoice_amount < 0) AS negative_amounts,
 COUNT(*) FILTER (WHERE is_open IS NULL) AS invalid_statuses,
 COUNT(*) FILTER (WHERE cleared_on < posted_on) AS clears_before_posting,
 COUNT(*) FILTER (WHERE due_on < posted_on) AS due_before_posting,
 COUNT(*) FILTER (WHERE is_open=1 AND cleared_on IS NOT NULL) AS open_with_clear_date,
 COUNT(*) FILTER (WHERE is_open=0 AND cleared_on IS NULL) AS closed_without_clear_date,
 COUNT(DISTINCT invoice_currency) AS currency_count
FROM invoice_parsed;

-- Customer name variants associated with one customer ID.
SELECT cust_number, COUNT(DISTINCT name_customer) AS name_variants,
       COUNT(*) AS invoice_count
FROM invoice_parsed GROUP BY cust_number
HAVING COUNT(DISTINCT name_customer)>1
ORDER BY name_variants DESC, invoice_count DESC;

-- 2. DAYS TO PAY: closed invoices, measured from posting to clearing.
-- OPEN AR AGING: measured from due date to cutoff (not from posting).
WITH classified AS (
 SELECT *, CASE
   WHEN open_asof=0 THEN 'Paid / not open'
   WHEN days_past_due IS NULL THEN 'Open / due date missing'
   WHEN days_past_due=0 THEN 'Open / current'
   WHEN days_past_due<=30 THEN 'Open / 1-30 overdue'
   WHEN days_past_due<=60 THEN 'Open / 31-60 overdue'
   WHEN days_past_due<=90 THEN 'Open / 61-90 overdue'
   ELSE 'Open / 90+ overdue' END AS aging_bucket
 FROM invoice_snapshot WHERE posted_on<=as_of_date
)
SELECT aging_bucket, COUNT(*) AS invoice_count,
       SUM(invoice_amount) AS face_value_usd,
       ROUND(AVG(days_to_pay)::numeric,2) AS avg_paid_dtp,
       ROUND(AVG(days_outstanding)::numeric,2) AS avg_open_days_outstanding,
       ROUND(AVG(days_past_due)::numeric,2) AS avg_open_dpd
FROM classified GROUP BY aging_bucket
ORDER BY CASE aging_bucket
 WHEN 'Paid / not open' THEN 1 WHEN 'Open / current' THEN 2
 WHEN 'Open / 1-30 overdue' THEN 3 WHEN 'Open / 31-60 overdue' THEN 4
 WHEN 'Open / 61-90 overdue' THEN 5 WHEN 'Open / 90+ overdue' THEN 6
 ELSE 7 END;

-- 3. WEIGHTED DAYS TO PAY: paid invoices only. Weight = invoice face
-- value / total face value of paid invoices. Compare with simple average.
SELECT COUNT(*) AS paid_invoices,
 ROUND(AVG(days_to_pay)::numeric,2) AS simple_avg_dtp,
 ROUND((SUM(invoice_amount * days_to_pay)
        / NULLIF(SUM(invoice_amount),0))::numeric,2) AS weighted_avg_dtp
FROM invoice_snapshot
WHERE days_to_pay IS NOT NULL AND days_to_pay>=0
  AND invoice_amount>0;

-- 4. CUSTOMER CONCENTRATION: distinguish purchased volume from
-- open-as-of exposure. Customer ID is not guaranteed to identify an
-- ultimate parent company; related customer IDs may still be fragmented.
WITH customer AS (
 SELECT cust_number, MAX(name_customer) AS display_name,
        COUNT(*) AS invoice_count,
        SUM(invoice_amount) AS purchased_face_value,
        SUM(invoice_amount) FILTER (WHERE open_asof=1) AS open_face_value
 FROM invoice_snapshot WHERE posted_on<=as_of_date
 GROUP BY cust_number
), portfolio AS (
 SELECT SUM(COALESCE(open_face_value,0)) AS open_total,
        SUM(purchased_face_value) AS purchased_total FROM customer
)
SELECT c.cust_number, c.display_name, c.invoice_count,
       c.purchased_face_value, COALESCE(c.open_face_value,0) AS open_face_value,
       ROUND(100*c.purchased_face_value/NULLIF(p.purchased_total,0),2) AS purchased_share_pct,
       ROUND(100*COALESCE(c.open_face_value,0)/NULLIF(p.open_total,0),2) AS open_exposure_share_pct,
       RANK() OVER (ORDER BY COALESCE(c.open_face_value,0) DESC) AS open_exposure_rank
FROM customer c CROSS JOIN portfolio p
ORDER BY open_exposure_rank, c.cust_number LIMIT 20;

-- 5. MONTHLY NET PORTFOLIO MOVEMENT RATIO (not standard AR turnover).
-- Invoiced = invoice face value posted in month; paid = full face value
-- cleared in month. Zero opening balance is an assumption, not a GL fact.
WITH bounds AS (
 SELECT date_trunc('month',MIN(posted_on))::date AS first_month,
        date_trunc('month',MAX(posted_on))::date AS last_month
 FROM invoice_parsed
), calendar AS (
 SELECT generate_series(first_month,last_month,interval '1 month')::date AS month
 FROM bounds
), invoiced AS (
 SELECT date_trunc('month',posted_on)::date AS month,
        SUM(invoice_amount) AS purchased
 FROM invoice_parsed WHERE posted_on IS NOT NULL
 GROUP BY 1
), paid AS (
 SELECT date_trunc('month',cleared_on)::date AS month,
        SUM(invoice_amount) AS cleared
 FROM invoice_parsed CROSS JOIN portfolio_cutoff
 WHERE cleared_on IS NOT NULL AND cleared_on<=as_of_date
 GROUP BY 1
), activity AS (
 SELECT c.month, COALESCE(i.purchased,0) AS purchased,
        COALESCE(p.cleared,0) AS cleared
 FROM calendar c LEFT JOIN invoiced i USING(month)
 LEFT JOIN paid p USING(month)
), balances AS (
 SELECT *, SUM(purchased-cleared) OVER
        (ORDER BY month ROWS UNBOUNDED PRECEDING) AS ending_balance
 FROM activity
), prior AS (
 SELECT *, LAG(ending_balance,1,0) OVER (ORDER BY month) AS starting_balance
 FROM balances
)
SELECT month, purchased, cleared, starting_balance, ending_balance,
 ROUND(((purchased-cleared)/NULLIF((starting_balance+ending_balance)/2.0,0))::numeric,4)
 AS net_portfolio_movement_ratio
FROM prior ORDER BY month;

-- 6. MONTH-OVER-MONTH PURCHASED VOLUME GROWTH.
-- Suppress growth for first observed month AND the next month because
-- first observed month is partial. Last month may also be partial.
WITH monthly AS (
 SELECT date_trunc('month',posted_on)::date AS month,
        SUM(invoice_amount) AS purchased_volume
 FROM invoice_parsed WHERE posted_on IS NOT NULL GROUP BY 1
), previous AS (
 SELECT *, LAG(purchased_volume) OVER (ORDER BY month) AS prior_volume,
        ROW_NUMBER() OVER (ORDER BY month) AS month_index FROM monthly
)
SELECT month, purchased_volume, prior_volume,
 CASE WHEN month_index<=2 THEN NULL
      ELSE ROUND((100*(purchased_volume-prior_volume)/NULLIF(prior_volume,0))::numeric,2)
 END AS mom_growth_pct
FROM previous ORDER BY month;

-- 7. CUMULATIVE GROWTH AGAINST FIRST FULL MONTH.
-- Excludes the partial first observed month from the baseline.
WITH monthly AS (
 SELECT date_trunc('month',posted_on)::date AS month,
        SUM(invoice_amount) AS purchased_volume
 FROM invoice_parsed WHERE posted_on IS NOT NULL GROUP BY 1
), indexed AS (
 SELECT *, ROW_NUMBER() OVER (ORDER BY month) AS month_index FROM monthly
), full_months AS (
 SELECT * FROM indexed WHERE month_index>=2
), baseline AS (
 SELECT *, FIRST_VALUE(purchased_volume) OVER (ORDER BY month) AS base_volume
 FROM full_months
)
SELECT month, purchased_volume, base_volume,
 ROUND((100*(purchased_volume/NULLIF(base_volume,0)-1))::numeric,2)
 AS cumulative_growth_pct
FROM baseline ORDER BY month;

-- 8. PORTFOLIO RISK SUMMARY: snapshot face-value proxy, not true
-- receivable ledger balance; partial settlements are not represented.
SELECT MAX(as_of_date) AS as_of_date,
 COUNT(*) FILTER (WHERE open_asof=1) AS open_invoice_count,
 SUM(invoice_amount) FILTER (WHERE open_asof=1) AS open_face_value,
 SUM(invoice_amount) FILTER (WHERE days_past_due>0) AS overdue_face_value,
 SUM(invoice_amount) FILTER (WHERE days_past_due>90) AS over_90_face_value,
 ROUND(100*COALESCE(SUM(invoice_amount) FILTER (WHERE days_past_due>0),0)
       /NULLIF(SUM(invoice_amount) FILTER (WHERE open_asof=1),0),2) AS overdue_share_pct,
 ROUND((SUM(invoice_amount*days_past_due) FILTER (WHERE open_asof=1 AND days_past_due IS NOT NULL)
       /NULLIF(SUM(invoice_amount) FILTER (WHERE open_asof=1 AND days_past_due IS NOT NULL),0))::numeric,2)
 AS weighted_avg_days_past_due
FROM invoice_snapshot WHERE posted_on<=as_of_date AND invoice_amount>0;
