# Money correctness

How money numbers move through Steak & Eggs, where they can go wrong, and what stops each fault. Every number here was measured on 2026-12-13 or 2026-12-14 unless it says otherwise.

## The model

Every money number takes the same trip: it **enters** the app, gets **converted** between types, is **computed** with, is **stored**, and **leaves** for a client. Faults get in at the hops, wherever a number changes representation or loses digits.

Four rules keep it correct:

1. **No binary floats where it matters.** A Float can't hold 0.1 exactly. Anything that decides an outcome or gets stored is a `BigDecimal` in Ruby, a `numeric` in Postgres and a `Big` in the spa.
2. **Round at most once, at a known place.** Rounding the balance and the transaction row separately is how the ledger drifted. Each number gets rounded once, then every later step is exact.
3. **Boundaries accept only what is good.** Each guard is written as "accept if good" (`amount.finite? && amount > 0`), not "reject if bad" (`amount <= 0`), because NaN fails every comparison and slips past a reject-if-bad guard. Everything else gets a loud error, never a silent change.
4. **The ledger must equal the balance.** Deposits − withdrawals − buys + sells, summed from `transactions`, equals `users.balance` for every user.

## The path

| Hop | Where | Representation | Guard |
|---|---|---|---|
| Amount in | `POST /deposit`, `/withdraw` | clients send a 2-decimal string; `BigDecimal(params[:amount].to_s, exception: false)` | 422 unless finite, > 0 and at most 2 decimals |
| Quantity in | `POST /stocks/:symbol/buy`, `/sell` | clients send digits only; `Integer(params[:quantity].to_s, 10, exception: false)` | 422 unless a positive whole number |
| Price in | Polygon → ingester → Valkey → Rails | JSON text → Oj **Float** → `Float#to_d` → stored as `"0.35164e3"` → `BigDecimal(string)` | ingester skips prices ≤ 0; Rails raises before locking anything unless the price is finite and > 0 |
| Trade value | `MarketService.buy`, `.sell` | `(quantity * price).round(6)` | exact for prices with ≤ 6 decimals |
| Balance | buy, sell, deposit, withdraw | `balance ± amount`, all on the 6-decimal grid | `SELECT … FOR UPDATE` on the user row |
| Average price | buy into an existing position | `((shares * avg) + value) / new_shares` | rounded once, at save |
| Realized P&L | sell | `value - avg * quantity` | exact, given the stored average |
| Portfolio value | `PositionService.get_aum`, `rake record` | `balance + Σ shares * price` | BigDecimal throughout |
| Out to clients | JSON responses | BigDecimal is encoded as a string, `"8.17845"` | — |
| Out to the chart | `PositionService.portfolio_records` | `value.to_f` | display only |
| In the spa | `BuySell`, `FundsButton`, `toCurrency` | the buy button's funds check uses big.js (`costExceedsBalance` in `src/lib/money.ts`); everything else is `parseFloat` / `Number` | display, plus the withdraw hint (fault 9) |

## Columns

Precision is the total number of digits. Scale is how many of those come after the point. Precision − scale = digits before the point.

| Columns | Type | Largest value | Why |
|---|---|---|---|
| `users.balance`, `transactions.value`, `transactions.realized_pnl`, `portfolio_records.portfolio_value`, `concurrency_runs.deposit` | `numeric(19,6)` | 9,999,999,999,999.999999 | 13 digits before the point is the most the spa's `parseFloat` can show to the cent |
| `transactions.market_price`, `transactions.average_price`, `positions.average_price`, `concurrency_runs.price`, `price_after` | `numeric(13,6)` | 9,999,999.999999 | 10× the most expensive US stock |
| `transactions.quantity`, `positions.shares` | `bigint` | 9,223,372,036,854,775,807 | a position can't outgrow the row that records selling it |

Every `numeric` column also has a `<column>_not_nan` check, explained under fault 7.

Why scale 6: on 2026-12-13, prod Valkey held 11,641 prices, and 37 had more than 4 decimals (13 had 5, 24 had 6), including RL at 391.42128 and NUE at 250.946561. Whole shares × a price with ≤ 6 decimals has ≤ 6 decimals, so trades fit exactly.

Why not unlimited: `numeric` with no limits allows 131,072 digits before the point. But division never ends anyway, digits pile up with every multiplication, a stray Float gets stored with its error (0.1 added ten times is 0.9999999999999999), and nothing would catch a runaway value.

Storage doesn't depend on the declared precision. Postgres stores the digits a value actually has: 2 bytes per group of 4 digits, plus 3–8 bytes of overhead.

## How rounding happens

- **Rails rounds on assignment**, before any SQL runs. The rule depends on what you assign:
  - **A string** is parsed exactly, then rounded to the column's scale.
  - **A BigDecimal** is rounded to the column's scale.
  - **A Float** is rounded to the column's scale *as a Float*, then 16 significant digits are kept (`activemodel/lib/active_model/type/decimal.rb`, `convert_float_to_big_decimal`).
  - Ties round away from zero: `"1.23455"` becomes 1.2346.
- **Postgres** rounds extra decimals the same way. Too many digits *before* the point raise `ActiveRecord::RangeError`, and the whole transaction rolls back.
- **Two roundings disagree only on ties, and only when subtracting.** Across 200,000 random amounts with 5–8 decimals, rounding `balance + amount` always matched `balance + round(amount)`. Rounding `balance - amount` disagreed in 5,740 cases, and every one was an exact tie.

## Fault catalog

Each fault class has an example from this app, then its status.

### 1. Binary representation

A Float stores 0.1 as 0.1000000000000000055511151231257827…, so `0.1 + 0.2 == 0.3` is false, and `0.3 < 3 * 0.1` is true.

- **Handled in the backend:** everything that decides or stores uses BigDecimal.
- **Handled in the spa (e4f8368):** the buy button used to compute `Number(quantity) * Number(price) > Number(balance)`.
  - When the balance exactly equaled the cost, that disabled the button in 12–14% of cases (200,000 random trades per price shape). For example, 89 × 38.052373 came out as 3386.6611970000004 against a balance of 3386.661197.
  - `costExceedsBalance` now multiplies with big.js and rounds to 6 decimals the way the backend does. It also reads the cable's exponent-form prices.
  - Across the same 600,000 trades, it blocked none where the balance equaled the cost, and every one where the balance was a millionth short.

### 2. Silent rounding (scale)

Digits past the scale are dropped without an error.

- **Handled:** scale 6 covers every price seen in prod. Amounts are limited to 2 decimals.
- **Before 2026-12-13:** at scale 4, a buy at 0.36431 stored the price as 0.3643 in three places.

### 3. Drift from rounding twice

Rounding the new balance and the transaction value separately.

- **Example:** withdrawing 1.00005 from 2 left a balance of 1.0000 but recorded 1.0001, so the ledger said 0.9999. A buy at a tie price did the same.
- **Handled:**
  - 5506b0d rejects amounts with more than 2 decimals.
  - 6677653 rounds `trade_value` once, so even a price with 7 or more decimals keeps the balance and the row in agreement.
- Specs in `spec/requests/users_spec.rb` and `spec/services/market_service_spec.rb` cover both. Each was checked to fail on the old code.

### 4. Overflow (precision)

Too many digits before the point raise an error and roll the trade back. It's loud, but it can still trap a user.

- **Before 2026-12-13:** prices were capped below $1M. A share bought at $990,000 became unsellable once the price passed $1M.
- **Handled:** prices are capped below $10M; money is unchanged at 13 digits; quantity is `bigint`.
- **Open:** `rake record` upserts 1,000 users per batch, so one overflowing portfolio value fails the whole batch. This comes from reading the code; it hasn't been tested.

### 5. Division

Division almost never ends.

- **Handled:** the average price is rounded once, when saved. That was checked across 1,000,000 random averages: Rails' stored value always equaled one `round`.
- Division never touches the balance. It only shifts `realized_pnl`, by up to half a millionth per share sold. For example, buy 1 share at 351.64 and 2 at 351.65, then sell all 3 at 351.70. At scale 4 that recorded 0.1599 instead of 0.16.

### 6. Conversion at boundaries

Every Float hop is a chance to lose digits.

- **Ingester:** Oj parses JSON numbers as Floats up to 16 significant digits, and as BigDecimal from 17. Measured on 50,000 random prices per shape:
  - prices with ≤ 15 significant digits come through unchanged;
  - at exactly 16, about 1 in 10 change in the last digit (8911417694.855166 → …165).
  - Prices need at most 13 digits.
- **JSON numbers in params:** `{"amount": 0.1}` arrives as a Float. The controller turns it into the string `"0.1"` before parsing, which gives exactly 0.1.
- **`Float#to_d` and Rails' Float cast** keep 16 significant digits. So 1234567890123.4567 comes out as 1234567890123.457.

### 7. Special values: NaN and Infinity

Ruby and Postgres treat NaN differently:

- **In Ruby, NaN fails every comparison.** `NaN <= 0` is false, so a guard written as "reject if `amount <= 0`" lets it through. `NaN > 0` is also false, so "accept if `amount > 0`" stops it.
- **In Postgres, NaN equals itself and sorts above every number**, so that it can be sorted and indexed. `'NaN'::numeric >= 0` is true, so `CHECK (balance >= 0)` alone lets it through. A raw SQL `UPDATE users SET balance = 'NaN'` used to succeed.
- **Infinity** passes `> 0`, which is why the guards also ask `finite?`. Postgres rejects Infinity for typed numeric columns (`numeric field overflow`).

How each layer handles them now:

| Layer | Rule | Commit |
|---|---|---|
| Controller | amounts: `amount&.finite? && amount > 0`, so NaN, Infinity and garbage get "Invalid amount" without a Sentry event | 577d800 |
| Service | prices: `stock_price.finite? && stock_price > 0`, checked before any row is locked | 959b4a7 |
| Model | `numericality` validations reject NaN | — |
| Postgres | every `numeric` column has a `<column>_not_nan` check | d476863 |

`spec/db/numeric_columns_spec.rb` asks Postgres for every `numeric` column and fails if one lacks a NaN check, so a new money column can't skip it. When the checks were added in prod, Postgres validated every existing row and found no NaN.

### 8. Lenient parsing

- **Amounts:** `BigDecimal()` accepts `"1e3"` (1000), `"1_000"` (1000) and `" 100 "`. Garbage such as `"abc"` or `"0x10"` parses to `nil` and gets "Invalid amount".
- **Quantities (3ab9bd3):** quantities used to be parsed with `to_i`, which changed what was asked without saying so:

  | Sent | Before: shares bought | Now |
  |---|---|---|
  | `"1e3"` | **1** | 422 |
  | `"1.9"` | 1 | 422 |
  | `"5abc"` | 5 | 422 |
  | JSON `2.7` | 2 | 422 |
  | `"010"` | 10 | 10 (base 10, so it isn't read as octal 8) |

  The spa only sends digits, so only direct API callers were affected.

### 9. Decisions made on imprecise values

A comparison that runs before rounding can't be fixed by rounding later.

- **Handled:** the backend's `balance < trade_value` compares BigDecimals. The spa's buy button compares with big.js (fault 1).
- **Open:** the withdraw hint in `FundsButton` compares two `parseFloat` values. That's fine for 2-decimal amounts. It can only be wrong when a balance is so large that a Float can't tell it apart from an amount a millionth away, and then the backend still rejects the withdrawal.

## Where each invariant is enforced

| Invariant | Controller | Service | Model | Postgres | Verified by |
|---|---|---|---|---|---|
| balance ≥ 0 | — | buy and withdraw check funds inside the lock | `numericality ≥ 0` | `balance_non_negative`, `balance_not_nan` | specs, concurrency runs |
| balance = ledger | amounts limited to 2 decimals | trade value rounded once | — | — | specs, `k6/concurrency_run.rb`, the query below |
| value > 0 | — | — | `numericality > 0` | `value_positive`, `value_not_nan` | specs |
| no NaN or Infinity | finite and > 0 | finite and > 0 | `numericality` | `*_not_nan` on every `numeric` column | `users_spec.rb`, `market_service_spec.rb`, `numeric_columns_spec.rb` |
| whole-number quantities | `Integer(…, 10)` | — | `numericality > 0` | `bigint`, `quantity_positive`, `shares_positive` | `stocks_spec.rb`, `position_spec.rb` |
| no lost updates | — | `User.lock`, then `Position.lock` | — | row locks | concurrency runs: 50 orders sent within 3–6 ms, balance = ledger |
| prices exact to 6 decimals | — | `.round(6)` on the trade value | — | scale 6 | `market_service_spec.rb` |

## Checking the ledger

Users whose balance differs from their transactions. In development this also lists seeded users whose balance was set directly.

```sql
select u.id, u.balance, l.ledger, u.balance - l.ledger as drift
from users u
join lateral (
  select coalesce(sum(case t.transaction_type when 0 then t.value when 3 then t.value else -t.value end), 0) as ledger
  from transactions t
  where t.user_id = u.id
) l on true
where u.balance is distinct from l.ledger
order by abs(u.balance - l.ledger) desc nulls first;
```

- `transaction_type` is 0 Deposit, 1 Withdraw, 2 Buy, 3 Sell.
- `users.balance` can be NULL. `<>` would skip a NULL balance; `is distinct from` lists it.
- **Run against prod on 2026-12-14:** 949 users, none drifted, none with a NULL balance. So the rounding-twice bug (fault 3) never actually hit a prod account before it was fixed.

## Checklist for new money code

At every hop a new feature adds, answer:

1. What type is the number here? A Float anywhere is a red flag.
2. Can it have more decimals than the column's scale? Who rounds it, and is it rounded only once?
3. Can it have more digits before the point than the precision allows? If so, what happens to the user?
4. Does a comparison run before the rounding?
5. Is the guard "accept if good"? What does it do with `NaN`, `Infinity`, `"1e3"`, `""` and a JSON number?
6. Does a new `numeric` column have a `_not_nan` check? `numeric_columns_spec.rb` fails if not.
7. Does the ledger query still come back empty?

## Still open

- The spa has no test framework. `costExceedsBalance` was verified with a one-off script, not a test that runs in CI.
- `rake record` fails a whole batch on one overflow (fault 4).

## Known and accepted

- Rows written before 2026-12-13 were rounded to 4 decimals. Widening the columns doesn't bring the lost digits back.
- Balances have 6 decimals, but withdrawals take 2, so the sub-cent remainder of a balance can't be withdrawn.
- A price with 7 or more decimals is still rounded when stored in `market_price`. The ledger stays correct because the trade value is rounded once first.
- The withdraw hint can be wrong for very large balances (fault 9). The backend decides.

## History

- **2025-08-15:** money columns created as `numeric(15,4)`, prices as `(10,4)`.
- **2025-08-21, b84a1ca:** money raised to `(17,4)`. No reason recorded.
- **2026-12-13, 5506b0d:** deposits and withdrawals limited to 2 decimals.
- **2026-12-13, 6677653:** money columns to `(19,6)`, price columns to `(13,6)`, `quantity` to `bigint`, the trade value rounded once. The prod migration took 1.97 s.
- **2026-12-14, d476863:** a `_not_nan` check on all 10 `numeric` columns. The prod migration took 0.38 s.
- **2026-12-14, 577d800, 959b4a7, 3ab9bd3:** "accept if good" guards for amounts and prices, and whole-number quantity parsing.
- **2026-12-14, spa e4f8368:** the buy button's funds check uses big.js.
- **2026-12-14:** `spec/models/position.rb` renamed to `position_spec.rb`. It had never run because of the missing suffix. All 9 examples pass, and 6 of them fail when the model's validations are removed.
