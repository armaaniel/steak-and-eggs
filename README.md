# Steak & Eggs

Backend for [steakneggs.app](https://steakneggs.app/), a paper-trading app with streaming market data, and for [DataCat](https://steakneggs.app/datacat), the monitoring tool built into it.

**Try it:** open [steakneggs.app](https://steakneggs.app/) and press **Try Demo** for an account with $100k, no sign-up needed. DataCat is public.

Frontend repo: [steak-and-eggs-spa](https://github.com/armaaniel/steak-and-eggs-spa)

Price ingestion: [steak-and-eggs-ingester](https://github.com/armaaniel/steak-and-eggs-ingester)

![Architecture: the web and mobile clients reach Rails through the ALB. Rails uses Valkey, Postgres and Polygon's REST API. The ingester streams prices from Polygon into Valkey, reads its ticker list from Postgres and writes health samples back.](docs/architecture.svg)

## How it works

- **Streaming price pipeline.** A separate ingester holds Polygon's WebSocket and writes prices to Valkey, and Rails pushes them to clients over ActionCable. The two deploy and fail independently.
- **Money stays correct.** Transactions, row locks taken in a fixed order, model validations and database check constraints overlap, with `BigDecimal` and `decimal(17,4)` for exact math.
- **Three caching models.** Continuous overwrite for streaming prices, TTL-only for data users can't change, and explicit invalidation for state they can.
- **Resilience.** Every external call has a timeout, every Redis call fails soft, and the ingester reconnects on its own.
- **DataCat.** Every request writes a trace, a canary walks the full user journey every 5 minutes against a 99.5% SLO, and k6 load tests are joined to the server's traces by request ID. No external APM.
- **Infrastructure and CI/CD.** Terraform provisions all of AWS: ECS Fargate on ARM64, RDS Postgres, ElastiCache Valkey, the ALB and EventBridge Scheduler. GitHub Actions runs Brakeman and RSpec on every PR, and a merge to `main` deploys to ECS. [Why Fargate](docs/decisions/0001-compute.md)

## Trade-offs

These choices keep a demo app cheap. They're the first things I'd change for real users.

- **No redundancy.** There's one task per service, a single-AZ RDS instance (7-day backups) and a single Valkey node. If one fails, that part is down until AWS or ECS replaces it.
- **Tasks run in public subnets** with public IPs, behind security groups, to avoid paying for a NAT gateway.
- **Ingester deploys cost about a minute of prices,** because Polygon allows one socket per key. Valkey keeps serving the last prices meanwhile.
- **The trace queue lives in memory,** so a crash loses up to a second of traces.
- **The traffic is mostly mine:** the canary, the load tests and me. DataCat's numbers come from deliberate load, not real users.

## More

- [Deep dive](docs/deep-dive.md): the price pipeline, money correctness, caching, DataCat's internals, scheduled jobs, resilience and testing
- [API and data model](docs/api.md): every endpoint and table

**Tech Stack:** Rails 8 · PostgreSQL · Valkey · ActionCable · GraphQL · Polygon.io · AWS (ECS Fargate, RDS, ElastiCache, ALB, EventBridge Scheduler, CloudWatch) · Terraform · k6 · Sentry
