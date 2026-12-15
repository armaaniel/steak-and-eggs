# Steak & Eggs

Backend for [steakneggs.app](https://steakneggs.app/), a paper-trading app with streaming market data, and for [DataCat](https://steakneggs.app/datacat), the monitoring tool built into it.

**Try it:** open [steakneggs.app](https://steakneggs.app/) and press **Try Demo** for an account with $100k, no sign-up needed. DataCat is public.

Frontend repo: [steak-and-eggs-spa](https://github.com/armaaniel/steak-and-eggs-spa)

Price ingestion: [steak-and-eggs-ingester](https://github.com/armaaniel/steak-and-eggs-ingester)

![Architecture: the web and mobile clients reach Rails through the ALB. Rails uses Valkey, Postgres and Polygon's REST API. The ingester streams prices from Polygon into Valkey, reads its ticker list from Postgres and writes health samples back.](docs/architecture.svg)

## Highlights

- **A streaming price pipeline** with two halves that deploy and fail independently. The ingester holds Polygon's WebSocket and writes to Valkey, and Rails pushes each price to clients over ActionCable.
- **Money stays correct in five layers.** Transactions, row locks taken in a fixed order, model validations and database check constraints all overlap, with `BigDecimal` and `numeric(19,6)` for exact math. Idempotency keys make a retried trade return the original instead of running twice.
- **Three caching models,** each matched to how the data changes: continuous overwrite for streaming prices, TTL-only for data users can't change, and explicit invalidation for state they can.
- **DataCat, with no external APM.** Every request writes a waterfall of its SQL, Redis and HTTP calls. A canary walks the full user journey every 5 minutes against a 99.5% SLO, and k6 load tests are joined to the server's traces by request ID.
- **A measured ceiling:** about 308 requests a second on a quarter of a vCPU, and 3,500–4,000 WebSocket messages a second on the same task.
- **All of AWS in Terraform,** with GitHub Actions running Brakeman and RSpec on every PR and deploying every merge to `main`.

---

## Deep Dive

### Market Data Pipeline

Polygon pushes 15-minute-delayed per-second bars over a WebSocket, for every ticker in the `tickers` table that isn't marked delisted. Here's what happens to each bar:

```
Polygon WebSocket            one bar per second a stock trades
 └─ ingester                 one Redis pipeline per bar
     ├─ SET price:<symbol>, open:<symbol>     (6-day TTL)
     └─ PUBLISH price_channel:<symbol>
         └─ ActionCable (Rails)               → every client subscribed to that symbol
```

**Two services, on purpose.** The ingester runs as its own ECS task, so a Rails restart doesn't drop the Polygon connection, and an ingester crash doesn't touch API requests. Polygon allows one WebSocket per API key, so the ingester deploys with `minimum_healthy_percent = 0`: the old task stops before the new one starts. That has cost 63–80 seconds of feed per deploy, and Valkey keeps serving the last prices meanwhile.

**It knows when silence is wrong.** The ingester knows the market calendar, including holidays and early closes. During trading hours it checks once a minute, and more than 55 seconds without a message counts as a stale connection and triggers a reconnect. Outside trading hours, silence is expected.

**It reports on itself.** The ingester never serves a request, so traces can't see it. Instead it works out its own state from its thread and the market calendar: booting, connecting, streaming, idle, stale, dead, backoff or shutdown. It writes a row to `ingester_samples` every 60 seconds, and again on every state change with the cause (boot, a reconnect after going stale, an error, or a deploy's SIGTERM). Each row counts frames and events, how late each bar arrived, and how long the ingester spent working versus waiting. If a write fails, its counts carry into the next row instead of being lost.

The samples show prices arriving spread across each second, about 170 frames a second, not in bursts. The lag baseline (15 minutes plus Polygon's 2-second holdback) is the same offset `/livedata` and the SPA's Live chart use. More detail is in the [ingester repo](https://github.com/armaaniel/steak-and-eggs-ingester).

### Money Stays Correct

A trade updates the user's balance, the position row and a transaction record in one database transaction. Five layers overlap, so if one fails, another catches it:

1. **Database transactions:** every write succeeds, or they all roll back.
2. **Pessimistic row locks:** `SELECT ... FOR UPDATE` on the user and position rows, so two trades at once can't lose an update.
3. **Consistent lock ordering:** always the user first, then the position, which prevents deadlocks.
4. **Model validations:** balance ≥ 0, shares > 0, quantity and value > 0, and case-insensitive username uniqueness.
5. **Check constraints and unique indexes:** the same rules again in Postgres, so raw SQL, `update_columns` or a future rake task can't get around them.

Every amount is a `BigDecimal` in Ruby and a `numeric` in Postgres: `(19,6)` for money and `(13,6)` for prices, because Polygon sends some prices with 6 decimals. Each trade's value is rounded once, so a trade can't make the balance drift from the sum of the user's transactions. Transactions record the market price at execution and realized P&L, and positions keep a weighted-average cost basis.

**A retry can't run a trade twice.** When a response is lost, the client can't tell whether the trade went through, so it sends it again. Every buy, sell, deposit and withdrawal takes an `Idempotency-Key` header. The key is stored on the transaction row, in the same database transaction as the trade, with a unique index on `(user_id, idempotency_key)`. A retry with the same key gets the original response back, and a key reused for a different request gets a 422. The SPA keeps each order's key until it gets a definitive answer, and offers Try again when an order isn't confirmed.

Every place a number enters, gets converted or gets rounded, the faults found at each, and every setting that was chosen are in [docs/money.md](docs/money.md).

### Caching

Cache-aside everywhere, with three deliberately different freshness models:

| Model | What's cached | How it stays fresh |
|---|---|---|
| Continuous overwrite | `price:<symbol>`, `open:<symbol>` | The ingester overwrites them on every bar. The 6-day TTL is a safety net for long market closures, not the freshness mechanism. |
| TTL-only | market snapshots (5 min), company descriptions (3 days), chart bars (5 min for 1D up to 1 hour for longer ranges), the last minute of live bars (2 s) | Nothing a user does can change them, so there's no invalidation logic. The next request after expiry refetches. |
| Explicit invalidation | positions, portfolio history, the activity feed | `CacheService.invalidate_user` deletes the affected keys synchronously after every write. |

**One round trip for many prices.** `MGET` fetches every position's price at once for the portfolio value.

**Redis can fail without breaking anything.** Every Redis call goes through `RedisService.safe_*`, which rescues errors and returns `nil`. Callers fall through to Postgres or Polygon, so a Redis outage means slower reads, not 500s.

### DataCat

DataCat is the monitoring tool built into this API. Its dashboard lives in the [SPA](https://github.com/armaaniel/steak-and-eggs-spa) at [`/datacat`](https://steakneggs.app/datacat) and reads from this app over GraphQL. Each of its four questions has a source here:

| Question | Where the data comes from |
|---|---|
| Is it up? | A k6 canary that walks the whole user journey every 5 minutes |
| Is it fast? | A trace for every request, with a span for each call inside it |
| Why not, when it isn't? | CloudWatch metrics for every dependency, plus the ingester's own samples |
| How much can it take? | k6 load runs that post their results back and join to the server's traces |

**Traces.** A listener subscribes to Rails' own instrumentation. Each controller action is the root, and every SQL query, transaction, Redis command, HTTP call, `before_action` and JSON render inside it becomes a span, along with service methods instrumented as `*.datacat`. Each Puma thread keeps its own stack of open spans, and a span's parent is whatever is on top of that stack when it starts.

- **Self time adds up.** A span's self time is its total minus its children's, so the app, SQL, Redis, HTTP, callback and render times always add up to the request's duration.
- **Queries are stored by shape.** SQL is saved with its literals replaced by `?`, and Redis commands as the verb and key prefix (`GET price:?`). Cache hits are read from what Redis actually returned.
- **Big requests stay bounded.** A trace keeps up to 500 spans and records how many it dropped.

**Off the request path.** A finished trace goes onto an in-memory queue. A background thread drains it once a second and writes the batch with one `insert_all`. A crash loses up to a second of traces, and a failed batch goes to Sentry and is dropped. That's acceptable for monitoring data, and never for trades, which are written inside the request.

**The canary.** Every 5 minutes, a k6 script walks the journey in 15 steps. It signs up, logs in, deposits, searches, checks a price, buys, sells, withdraws, changes the password and deletes the account, then confirms the old token is rejected. The share of runs that pass is tracked against a 99.5% SLO over 30 days, which allows an error budget of 43 failed runs.

**Synthetic traffic stays separate.** The canary and the load tests send a `Synthetic-Key` header with a source and a run ID. Their traces are tagged, so they never mix with real traffic, and each run can be opened request by request.

**Dependencies.** `DependencyHealthService` reads CloudWatch metrics for the ALB, both ECS services, RDS and Valkey, and caches them in Valkey.

**Load tests.** k6 drives HTTP and WebSocket load and posts its results to `/load_samples`, `/cable_samples` and `/run_metrics`. A per-second sampler records CPU and GC on the task, and each k6 request is joined to the server's trace by request ID.

**Queries run in Postgres.** `PERCENTILE_DISC` gives exact p50, p95 and p99, and `FILTER` clauses count cache hits and canary passes and failures. Trace lists are capped at 1,000 rows.

#### What DataCat Found

| Test | Result |
|---|---|
| HTTP capacity | A price request costs about 0.8 ms of CPU, so throughput levels off at about **308 requests/s**. Server p99 stays under 5 ms up to 200 requests/s and reaches 72 ms at 300. |
| Past capacity | At a 350 requests/s target, the server still answers in about 4 ms (p50), but client p50 rises to 1.2 s. Requests are waiting in line, not being worked on. |
| Live price fan-out | **3,500–4,000 WebSocket messages/s** on the same task, with a median lag of 24–38 ms from publish to a client in Palo Alto. Past that, lag climbs into seconds. |

**A health check that took the task down.** During a WebSocket overload test, the canary's sign-up took 79 seconds inside Rails. The health check was shallow (no Redis or Postgres call), and it still timed out, because the process itself was saturated. ECS replaced the task, which cut every open WebSocket.

The ALB doesn't ask Puma anymore. It checks a small listener on port 3001 that runs in its own thread, outside Puma's request queue. It answers 200 unless every Puma thread is busy *and* no request has finished for 60 seconds, so a task that's slow but still working stays in service.

### Scheduled Jobs

EventBridge Scheduler starts three standalone Fargate tasks a night. Each reuses the app's task definition with a different command.

| Job | When (UTC) | What it does |
|---|---|---|
| Ticker sync (`tickers:sync`) | 2 AM | Upserts the active tickers from Polygon and marks the rest delisted. If more than 5% of listed tickers would be marked, it refuses and writes nothing, since that looks like an incomplete list from Polygon. `DRY_RUN=1` previews the changes, and `FORCE=1` lets a large drop through once it's been checked. |
| Portfolio snapshots (`record`) | 5 AM | Goes through users 1,000 at a time. Each batch is one users query, one bulk positions query, one `MGET` for every symbol, one `upsert_all` and one bulk cache delete, however many positions it holds. `unique_by: [:user_id, :date]` makes reruns converge on the same result, and a per-user `rescue` keeps one bad row from stopping the rest. |
| Trace pruning (`prune_traces`) | 6 AM | Archives each day of traces, ingester samples and live price checks to S3 as gzipped JSON lines, checks the upload's size and row count, then deletes rows older than 31 days in batches of 10,000 with a pause between them. Load-test traces are kept. |

### Resilience

Every external call has a timeout, because a slow upstream otherwise ties up Puma threads and cascades into a full outage:

| Dependency | Timeout |
|---|---|
| Polygon HTTP | 0.5–1.5 s to connect, 1 s to read, one retry |
| Redis | 1 s to connect, read and write |
| Postgres | 2 s to connect |

Controller actions rescue errors and return fallback JSON in the same shape as success (`{open: 'N/A', high: 'N/A', ...}`), so the frontend always gets something it can render. Domain errors map to their own status codes, for example `InsufficientFundsError` → 422. Every error goes to Sentry, and the request's trace keeps the Sentry event ID.

### Infrastructure

Terraform provisions all of it: the VPC, ECS Fargate on ARM64 (the app and the ingester), RDS Postgres 17, ElastiCache Valkey 8.2, the ALB, ECR and EventBridge Scheduler.

**The API scales itself.** The Rails service runs 1 to 12 tasks of 0.25 vCPU and 512 MB. It tracks 50% CPU, and a faster rule doubles the task count when a 10-second CPU metric that each task publishes goes over 60%.

**Why Fargate.** Rails runs two copies during every deploy, and the ingester can never run two, so they're separate services with different deploy rules. One EC2 box would cost about half as much. The full comparison is in [docs/decisions/0001-compute.md](docs/decisions/0001-compute.md).

**CI/CD.** GitHub Actions runs Brakeman and the RSpec suite, against real Postgres 17 and Valkey, on every PR. A merge to `main` deploys to ECS.

### Testing

RSpec covers models, services, requests, channels, GraphQL, rake tasks and the tracing code. The tests cover:
- buy and sell correctness: balance debits, position creation and removal, weighted-average recalculation, and realized P&L including losses
- idempotency: a retry returns the original result, including one that arrives while the first is still running, and a reused key is rejected
- the schema itself: every `numeric` column rejects NaN, and the idempotency key's unique index holds, checked directly against Postgres
- domain error mapping
- Redis cache behavior: hits, misses, TTLs and invalidation
- graceful degradation on `Redis::BaseError`
- JWT auth on the REST endpoints
- input validation

### API

Three surfaces, used by both the React web app and the React Native mobile app:

| Surface | For | Auth |
|---|---|---|
| REST | the trading app | JWT in the `authToken` header |
| WebSocket (`/cable`) | live price subscriptions | none, since prices are public |
| GraphQL (`/graphql`) | DataCat | public |

Every endpoint and table is listed in [docs/api.md](docs/api.md).

## Trade-offs

These choices keep a demo app cheap. They're the first things I'd change for real users.

- **Little redundancy.** The API can scale out, but it idles at one task. The ingester is always one task, and there's a single-AZ RDS instance (7-day backups) and a single Valkey node. If one fails, that part is down until AWS or ECS replaces it.
- **Tasks run in public subnets** with public IPs, behind security groups, to avoid paying for a NAT gateway.
- **Ingester deploys cost about a minute of prices,** because Polygon allows one socket per key. Valkey keeps serving the last prices meanwhile.
- **The trace queue lives in memory,** so a crash loses up to a second of traces.
- **The traffic is mostly mine:** the canary, the load tests and me. DataCat's numbers come from deliberate load, not real users.

## Running Locally

Needs Ruby 3.4.9, PostgreSQL, Valkey or Redis on `localhost:6379`, and a [Polygon.io](https://polygon.io/) API key.

```sh
echo "API_KEY=<your Polygon key>" > .env
bin/setup --skip-server   # installs gems and creates the database
bin/rails tickers:sync    # loads the ticker list from Polygon
bin/dev                   # serves the API on http://localhost:3000
```

Live prices need the [ingester](https://github.com/armaaniel/steak-and-eggs-ingester) running against the same Valkey. CORS already allows the SPA's dev server on `localhost:5173`.

Tests need Postgres and Valkey running too:

```sh
bin/rails db:test:prepare
bundle exec rspec
```

## Tech Stack

Rails 8 · PostgreSQL · Valkey · ActionCable · GraphQL · Polygon.io · AWS (ECS Fargate, RDS, ElastiCache, ALB, EventBridge Scheduler, CloudWatch, S3) · Terraform · GitHub Actions · k6 · Sentry
