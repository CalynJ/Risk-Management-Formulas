B2B Invoice Factoring: Portfolio Risk Analytics in SQL
A practical SQL demonstration of the financial metrics used to monitor invoice payment behavior, customer concentration, and portfolio movement in B2B factoring and accounts receivable management.
Purpose and context
Factoring decisions cannot rely on unweighted invoice averages alone. A $25 invoice that takes 100 days to pay should not influence a dollar-weighted payment metric as much as a $50,000 invoice that pays in 30 days. This project translates factoring-oriented business questions into repeatable SQL calculations, with explicit assumptions and data-quality checks.
The analytical approach draws on experience with a $15M+ revolving portfolio. The 50,000-row invoice dataset is a separate demonstration dataset, not a representation of that portfolio. The analysis is descriptive; it does not claim to forecast defaults or produce a validated credit-risk score.
Files
`invoice_data.csv`: 50,000 invoice-level AR records with posting, due, and clearing dates, customer identifiers, amounts, and open/closed indicators.
`risk_formulas_queries.sql`: PostgreSQL 14+ script containing staging, normalization, validation, and eight analytical sections.
How to run
Create an empty PostgreSQL database and open a `psql` session.
Run the `CREATE TABLE` statement at the beginning of `risk_formulas_queries.sql`.
From the directory containing the CSV, import it using:
```sql
   \copy invoices_raw FROM 'invoice_data.csv' WITH (FORMAT csv, HEADER true, NULL '')
   ```
Run the remainder of `risk_formulas_queries.sql` in the same session (it creates temporary views).
Inspect the data-quality outputs before interpreting portfolio metrics. Do not import twice without clearing the staging table.
The import table deliberately stores raw columns as text. The script converts dates and numeric values and checks invalid values before calculating metrics. Source date formats are `M/D/YYYY` (posting), `YYYYMMDD` (due), and `M/D/YYYY H:MM` (clearing). The source CSV includes the literal header `buisness_year` and a duplicate-derived header `document_create_date.1`; the staging schema preserves both.
Metrics implemented
Analysis	Definition	Decision use
Data quality	Missing IDs, duplicate/missing invoice identifiers, malformed dates, inconsistent status, negative amounts, customer name variants	Assess reliability before drawing conclusions
Days to Pay (DTP)	Clearing date minus posting date, paid invoices only	Measure realized collection speed
Open AR aging	Days past due = `max(as-of date − due date, 0)`	Distinguish current from delinquent receivables
Weighted average DTP	`SUM(invoice face value × DTP) / SUM(invoice face value)` for paid invoices	Prevent small invoices from dominating payment-speed interpretation
Customer concentration	Customer open face value / portfolio open face value × 100	Identify large outstanding customer exposures
Purchased-volume share	Customer purchased face value / total purchased face value × 100	Distinguish business volume from current exposure
Monthly net portfolio movement ratio	`(Purchased − Cleared) / Average(starting and ending proxy balance)`	Compare net portfolio expansion/contraction with average balance
Month-over-month growth	`(Current monthly purchased volume / Prior monthly purchased volume − 1) × 100`	Monitor changes in purchase activity
Cumulative growth	`(Current monthly purchased volume / First full month's volume − 1) × 100`	Compare each month with a fixed baseline
Weighted average days past due	`SUM(open face value × DPD) / SUM(open face value)`	Measure delinquency severity in dollar-weighted terms
Terminology: The monthly net portfolio movement ratio is a factoring-specific flow-to-balance measure. It is not conventional accounts receivable turnover (`net credit sales / average AR`). Likewise, “loan ratio” can be ambiguous; the SQL names the customer measure `open_exposure_share_pct`.
Why weighting matters
Two paid invoices illustrate the difference:
$25 invoice, paid in 100 days
$50,000 invoice, paid in 30 days
Simple average DTP = 65 days. Dollar-weighted average DTP = 30.03 days. Both calculations are correct, but they answer different questions. Weighted DTP better reflects the payment timing of dollars purchased; the simple mean describes the typical invoice without regard to size.
Metrics intentionally not calculated
The CSV lacks advance balances, discount fees, schedule fees, miscellaneous fees, partial-payment events, and actual capital deployment. Therefore the following experience-based formulas are documented but not fabricated from the data:
Simple ROI: `(Discount fees + Schedule fees + Miscellaneous fees) / Client advance`
Simple annualized yield: `ROI / (Days to Pay / 365)` for a positive holding period
Weighted average yield: `SUM(Yield × normalized weight)`; weights must reflect a consistent exposure base
Actual average yield: a portfolio-level fee-to-capital calculation annualized using an appropriately defined average holding period
ROI and yield definitions vary with contract structure, fee timing, reserve releases, and the capital base used. The formulas above are simplified operating measures, not universal accounting standards or compounded effective annual returns. A defensible calculation requires the underlying transaction-level cash flows.
Dataset and modeling assumptions
Historical cutoff: The script uses the latest posting date as a proxy `as_of_date`, rather than the current calendar date. The source spans approximately December 2018 to May 2020. This proxy is not proof of the actual extract date; replace it with a documented snapshot date if available.
Historical status: An invoice is treated as open at the cutoff if it was posted by then and has no clearing date on or before that cutoff. The source `isOpen` field is retained for data-quality comparisons but is not assumed to be a historical status flag.
Face value versus actual exposure: `total_open_amount` is treated as invoice face value in this demonstration. If it instead represents remaining balance, historical purchase and payment totals require a different source field. Partial payments, write-offs, disputes, credits, reserve balances, and factoring advances are not available. Open face value is not verified net credit exposure.
Cash movement approximation: Each cleared invoice is treated as paid in full on its clearing date. Monthly balances assume a zero opening balance at the start of the extract. These are analytical proxies, not reconciled general-ledger balances.
Currency: Amounts are assumed comparable in USD. Check `invoice_currency` before aggregating; mixed currencies require conversion at appropriate exchange rates.
Customer identity: Multiple customer-name variants can share a customer ID. Grouping by ID avoids splitting those records, but separate IDs may still belong to the same legal parent. Proper entity resolution remains necessary.
Partial periods: The earliest month is partial, so the month-over-month query suppresses growth for the first two observed months and cumulative growth uses the second observed month as its baseline. The final month may also be incomplete.
Exceptional values: Negative invoices, dates before posting, and duplicate IDs are flagged for investigation rather than automatically discarded. They may represent adjustments or source-system conventions.
SQL portability: The script targets PostgreSQL 14+ and uses `to_date`, `to_timestamp`, `date_trunc`, `generate_series`, `FILTER`, and window functions. Other engines require syntax changes.
Interpretation and next steps
Compare simple and weighted DTP to see whether small invoices distort the apparent payment cycle.
Monitor the share of outstanding face value that is overdue, especially 90+ days.
Review top customer exposures by open balance and purchased volume; the two rankings can differ.
Investigate data-quality exceptions before using results for escalation, limits, or underwriting.
For production factoring analysis, add transaction-level payments, advances, reserve releases, fee schedules, write-offs, currency normalization, a documented extract date, and customer-parent mapping.
Scope: An educational, reproducible SQL analysis of a historical invoice dataset. It does not provide audited balances, credit recommendations, or a validated predictive model.

## Notes

Traditional financial management formulas (standard CAGR, generic growth rate calculations) don't always translate cleanly to factoring-specific risk decisions, where short payment cycles and invoice-level variance matter more than they would in traditional lending or investment contexts. These formulas were adapted with that in mind.
