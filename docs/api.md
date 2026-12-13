# API and data model

## Models

| Table | Description |
|---|---|
| `users` | Auth, balance tracking; has many positions, transactions, and portfolio records |
| `positions` | Symbol, share count, and weighted average cost basis per user |
| `transactions` | Trade history with market price at execution and realized P&L |
| `portfolio_records` | Daily snapshots of portfolio value |
| `tickers` | Symbol reference data (name, exchange, type, currency) and delisted status |
| `traces` | One row per API request, with a JSONB breakdown of its Redis, Postgres and Polygon calls |
| `ingester_samples` | The ingester's state, throughput and lag, every 60 seconds and on every state change |
| `load_samples` | One row per k6 HTTP request, joined to `traces` by request ID |
| `cable_samples` | Per-second WebSocket load-test samples: frames received and their lag |
| `run_metrics` | Server metrics such as CPU, sampled during a load run |

## API

Three surfaces: REST (trading app), WebSocket (live prices via ActionCable), and GraphQL (DataCat). JWT authentication uses the `authToken` header. WebSocket auth uses query params.

| Method | Endpoint | Description |
|---|---|---|
| `POST` | `/signup` | Create account |
| `POST` | `/login` | Authenticate, receive JWT |
| `POST` | `/demo` | Create demo account with $100k |
| `POST` | `/change_password` | Update password |
| `DELETE` | `/delete_account` | Destroy user and all associated data |
| `GET` | `/` | Health check |
| `POST` | `/deposit` | Add funds |
| `POST` | `/withdraw` | Withdraw funds |
| `GET` | `/search` | Ticker search |
| `GET` | `/portfoliochart` | Historical portfolio value |
| `GET` | `/portfoliodata` | Current AUM + positions with live prices |
| `GET` | `/activitydata` | Transaction history |
| `GET` | `/stocks/:symbol/tickerdata` | Ticker reference info |
| `GET` | `/stocks/:symbol/chartdata` | Price chart for a `range` of 1D, 1W, 1M, 3M, YTD, 1Y or 5Y (default 1D) |
| `GET` | `/stocks/:symbol/livedata` | The last minute of per-second bars, to seed the Live chart |
| `GET` | `/stocks/:symbol/companydata` | Market cap + description |
| `GET` | `/stocks/:symbol/marketdata` | Intraday OHLV snapshot |
| `GET` | `/stocks/:symbol/stockprice` | Live price + daily open |
| `GET` | `/stocks/:symbol/userdata` | User's position + balance for symbol |
| `POST` | `/stocks/:symbol/buy` | Execute buy order |
| `POST` | `/stocks/:symbol/sell` | Execute sell order |
| `POST` | `/load_samples`, `/cable_samples`, `/run_metrics` | Load-test results (synthetic key required) |
| `WS` | `/cable` | ActionCable (live price subscriptions) |
| `POST` | `/graphql` | DataCat queries |
