**Author:** samsani chihnika 
**Program:** Internmo Virtual Internship — Data Science / Analytics  
**Project:** Spotify Podcast Pulse — Video-First Discovery & A/B Experiment Analytics
**Experiment ID:** PROJ-SPOT-261029

---

**Spotify Podcasts Growth | Product Analytics read-out**

## Recommendation: **DO NOT SHIP to 100% yet. Iterate, then re-test.**

Under the brief's decision framework (§1.4), the primary metric is significantly positive, but the **app-crash guardrail is breached**. That outcome maps to **Iterate: fix, then re-test**. Treatment lifts daily podcast listening by about 10%, but it also shows about 19% more app crashes, and this test is too small to tell whether that is a real regression or noise. Find the crash cause (likely the autoplay video preview) and re-test with a larger sample before a global rollout.

---

## 1. Hypothesis and design

| Item | Detail |
|---|---|
| H0 / H1 | No effect on avg daily podcast minutes per user / Treatment listens more |
| Unit, split | User; 50/50 random, sticky for the full test |
| Population | 2,000 enrolled users (1,015 Control, 985 Treatment), 5 regions, Free and Premium |
| Window | 14 days from Mon 2025-03-03 |
| Analysis | Intent-to-treat at the **user level**; users with no activity count as zeros |
| Tests | Two-sided α = 0.05 for the primary; Bonferroni (α = 0.01) across 5 secondaries; one-sided harm tests for guardrails |

## 2. Data quality (all rows reconcile)

| Step | Rows after | Removed |
|---|---|---|
| Raw activity rows | 19,741 | n/a |
| Exact duplicate user-days | 19,663 | 78 |
| Orphan User_IDs (not in map) | 19,643 | 20 |
| Impossible podcast minutes (> 1,440) | 19,631 | 12 |

- 13 raw rows exceeded 1,440 minutes; one was already removed as a duplicate/orphan, so 12 are removed here.
- 157 clean rows have NULL podcast minutes. They are kept for other metrics and add zero to podcast sums, which is mildly conservative and equal across arms.
- Region labels standardized (`UPPER(TRIM())` and re-map to 5 names); 30 missing `Account_Age_Days` left null.
- Every enrolled user had at least one activity row, so none needed zero-filling in this extract, but the SQL handles it.

## 3. Randomization checks (passed before reading results)

| Check | Result | Verdict |
|---|---|---|
| SRM chi-square (1,015 vs 985) | χ² = 0.45, p = 0.50 | **Pass** (fail would be p < 0.001) |
| Premium_Status | p = 0.95 | Balanced |
| Account_Age_Days (845 vs 807 d) | p = 0.14 | Balanced |
| Region | p = 0.026 | **Nominal imbalance** (APAC 15% vs 19%, LATAM 17% vs 13%); not significant after correcting for 3 tests (0.017) |

Because of the Region result, the primary effect was re-estimated with covariate adjustment (OLS, robust SEs): **+1.08 to +1.10 min/day**, essentially identical to the unadjusted +1.08. The imbalance does not drive the result.

## 4. Primary result

| | Control | Treatment | Difference | 95% CI | p |
|---|---|---|---|---|---|
| Avg daily podcast minutes / user | 10.35 | 11.42 | **+1.08 min (+10.4%)** | [+0.21, +1.94] min; [+1.7%, +19.1%] | **0.015** |

Cohen's d = 0.11 (small, typical for product changes). Bootstrap (5,000 resamples) CI for the difference is [+0.24, +1.91]. Mann-Whitney is borderline (p = 0.058).

**Honest read:** the effect is statistically significant and consistent across the Welch test, bootstrap and adjusted models, but it is not bulletproof. The rank-based test is borderline because minutes are heavily right-skewed, and the CI runs from a negligible +1.7% to a large +19%.

**Power:** with ~1,000 users per arm, the minimum detectable effect at 80% power is about 1.12 min/day (**10.8%**). The observed lift sits right at that floor, so the test could only reliably see a lift this large. The point estimate is likely somewhat inflated (winner's curse); the true effect is plausibly smaller.

## 5. Secondary metrics (Bonferroni α = 0.01)

| Metric | Control | Treatment | Rel. lift | p | Significant |
|---|---|---|---|---|---|
| Feed clicks / user-day | 0.688 | 0.986 | **+43.3%** | < 0.001 | Yes |
| Podcast listening days / user | 6.72 | 6.99 | **+4.0%** | 0.009 | Yes |
| Podcast share of listening | 20.6% | 21.6% | +4.9% | 0.080 | No |
| Active-day rate | 69.5% | 70.7% | +1.8% | 0.134 | No |
| Podcast listener rate (≥ 1 min) | 99.7% | 99.6% | -0.1% | 0.676 | No |

The mechanism holds: more feed clicks lead to more listening days and more minutes. Listener rate is saturated (almost everyone listens at least once in 14 days), so it cannot show a conversion effect. Gains are in **depth and habit**, not reach.

## 6. Guardrails (one-sided tests for harm)

| Guardrail | Control | Treatment | Change (95% CI) | Rule | Status |
|---|---|---|---|---|---|
| **App crashes / user-day** | 0.0161 | 0.0191 | **+18.8%** (-2.9% to +40.5%) | Flag if significantly higher or > +10% | **BREACHED** (one-sided p = 0.032; above +10%) |
| Music minutes / user-day | 38.54 | 38.47 | -0.2% (-3.9% to +3.5%) | Flag if decline > 3% | Pass; no cannibalization, though the CI cannot fully rule out a small decline |
| Active-day rate | 69.5% | 70.7% | +1.8% | Flag on significant decline | Pass |
| Premium cancellation rate | n/a | n/a | n/a | Flag on significant increase | **Not evaluable**; neither table carries a cancellation event. Join from billing in production. |

**On crashes:** both of the brief's triggers fire, but the evidence is thin. Crashes are rare, the CI includes zero, and the p-value would not survive correction for three guardrails. Treat it as an unresolved, plausible regression to investigate, not proven harm and not noise. Crashes are a trust-critical metric, which is why a plausible regression blocks a global ship.

## 7. Exploratory cuts (hypotheses only)

| Segment | Rel. lift | p (unadjusted) | p (Bonferroni, 7 cuts) |
|---|---|---|---|
| Premium | +13.0% | 0.047 | 0.33 |
| Free | +8.2% | 0.144 | 1.0 |
| LATAM | +24.8% | 0.035 | 0.24 |
| Europe / N. America / APAC | +12.8% / +8.3% / +5.4% | 0.11 / 0.28 / 0.58 | n.s. |
| MEA (n = 122) | -8.2% | 0.60 | n.s. |

Direction is mostly positive, but no segment survives multiple-testing correction and cells are small. **Do not target or exclude any segment on this evidence.**

**Novelty check:** the lift is +11.9% in week 1 (p = 0.015) and +9.0% in week 2 (p = 0.078). That is a mild fade, not statistically distinguishable from a stable effect, but worth watching in a longer re-test.

## 8. Caveats and limits

- **Not evaluable with the provided data:** Premium cancellation, **show follows** and **OS (iOS/Android)**. None of these fields exist in either table.
- Only 2,000 users and 14 days: the test detects ~10% lifts only, and long-term retention or habit effects are unobserved.
- Primary metric is mean-based on skewed data; the Mann-Whitney test (p = 0.058) is borderline.
- Multiple testing: Bonferroni applied to secondaries; segments are exploratory and unadjusted in the main read.
- Dropping an impossible-value row also drops that day's other metrics (12 rows, 0.06%), following the brief's SQL.

## 9. Next steps

1. Root-cause the crash delta: split by app version, OS and device, and look at video-decoding or autoplay memory use.
2. Re-test with a fix, powered to detect a ~5% podcast lift (roughly 4× the sample, i.e. ~8,000 users) and with crash rate as a pre-registered guardrail.
3. Add billing cancellation, show-follow events and OS to the experiment data so those metrics can be evaluated.
4. Run 3-4 weeks to separate novelty from durable effect.

---

## Files

| File | Purpose |
|---|---|
| `01_data_cleaning.sql` | Commented SQLite script: audit, cleaning log, user-level metric CTEs, variant summary, novelty queries (13 statements, run with 0 errors) |
| `02_spotify_ab_analysis.ipynb` | Executed notebook: SQL run, cleaning log, SRM/balance, tests, segments, power, charts, decision logic |
| `01_srm_check.png`, `02_lift_with_ci.png`, `03_guardrails.png`, `04_daily_trend.png` | Visualization charts for SRM check, metric lift with 95% CIs, guardrails, and daily novelty trend |
| `users_experiment_map.csv`, `daily_user_activity.csv` | Input datasets (2,000 enrolled users and 19,741 daily activity rows) |
| `*_results.csv`, `balance_checks.csv`, `cleaning_log.csv`, `user_metrics.csv`, `results.json` | Exported summary tables and statistical outputs |

**To reproduce:** `pip install pandas numpy scipy statsmodels matplotlib seaborn jupyter`, then run the notebook from this folder.

