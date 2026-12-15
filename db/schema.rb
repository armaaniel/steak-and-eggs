# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_14_190000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "autoscale_runs", force: :cascade do |t|
    t.uuid "run_id", null: false
    t.string "label", null: false
    t.datetime "started_at", null: false
    t.datetime "ended_at", null: false
    t.jsonb "stages", default: {}, null: false
    t.jsonb "summary", default: {}, null: false
    t.jsonb "minutes", default: [], null: false
    t.jsonb "events", default: [], null: false
    t.jsonb "cpu_points", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["run_id"], name: "index_autoscale_runs_on_run_id", unique: true
  end

  create_table "cable_samples", force: :cascade do |t|
    t.uuid "run_id", null: false
    t.datetime "at", null: false
    t.string "source", null: false
    t.integer "vu"
    t.integer "frames", default: 0, null: false
    t.integer "lags", array: true
    t.index ["run_id", "at"], name: "index_cable_samples_on_run_id_and_at"
    t.check_constraint "source::text = ANY (ARRAY['publisher'::character varying, 'client'::character varying]::text[])", name: "valid_cable_source"
  end

  create_table "concurrency_runs", force: :cascade do |t|
    t.uuid "run_id", null: false
    t.string "symbol", null: false
    t.integer "shares", null: false
    t.decimal "price", precision: 13, scale: 6, null: false
    t.decimal "price_after", precision: 13, scale: 6, null: false
    t.decimal "deposit", precision: 19, scale: 6, null: false
    t.string "username"
    t.datetime "started_at", null: false
    t.datetime "ended_at", null: false
    t.jsonb "readings", default: {}, null: false
    t.jsonb "orders", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["run_id"], name: "index_concurrency_runs_on_run_id", unique: true
    t.check_constraint "deposit <> 'NaN'::numeric", name: "deposit_not_nan"
    t.check_constraint "price <> 'NaN'::numeric", name: "price_not_nan"
    t.check_constraint "price_after <> 'NaN'::numeric", name: "price_after_not_nan"
  end

  create_table "deploys", force: :cascade do |t|
    t.string "sha", null: false
    t.string "message"
    t.datetime "committed_at"
    t.datetime "pushed_at"
    t.bigint "run_id"
    t.string "scan_result"
    t.string "test_result"
    t.string "deploy_result"
    t.datetime "deploy_started_at"
    t.datetime "live_at"
    t.uuid "canary_run_id"
    t.string "canary_result"
    t.datetime "booted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "stages", default: {}, null: false
    t.jsonb "failures", default: {}, null: false
    t.jsonb "jobs", default: {}, null: false
    t.jsonb "summaries", default: {}, null: false
    t.index ["pushed_at"], name: "index_deploys_on_pushed_at"
    t.index ["sha"], name: "index_deploys_on_sha", unique: true
  end

  create_table "ingester_samples", force: :cascade do |t|
    t.datetime "at", null: false
    t.uuid "boot_id", null: false
    t.uuid "connection_id"
    t.string "kind", default: "tick", null: false
    t.string "state", null: false
    t.string "cause"
    t.bigint "frames", default: 0, null: false
    t.bigint "events", default: 0, null: false
    t.integer "symbols"
    t.datetime "last_message_at"
    t.datetime "first_message_at"
    t.jsonb "detail"
    t.bigint "sum_lag_ms"
    t.integer "sampled_events"
    t.bigint "sum_process_ms"
    t.bigint "sum_idle_ms"
    t.index ["at"], name: "index_ingester_samples_on_at"
    t.index ["boot_id", "at"], name: "index_ingester_samples_on_boot_id_and_at"
    t.index ["connection_id", "at"], name: "index_ingester_samples_on_connection_id_and_at"
    t.index ["kind", "at"], name: "index_ingester_samples_on_kind_and_at"
  end

  create_table "job_runs", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.string "error_class"
    t.string "sentry_event_id"
    t.index ["name", "started_at"], name: "index_job_runs_on_name_and_started_at"
  end

  create_table "live_price_checks", force: :cascade do |t|
    t.uuid "run_id", null: false
    t.datetime "published_at", null: false
    t.integer "round_trip_ms"
    t.index ["published_at"], name: "index_live_price_checks_on_published_at"
    t.index ["run_id"], name: "index_live_price_checks_on_run_id", unique: true
  end

  create_table "load_samples", force: :cascade do |t|
    t.uuid "run_id", null: false
    t.uuid "request_id", null: false
    t.datetime "at", null: false
    t.string "route", null: false
    t.integer "duration", null: false
    t.integer "waiting"
    t.integer "status"
    t.index ["run_id", "at"], name: "index_load_samples_on_run_id_and_at"
  end

  create_table "portfolio_records", force: :cascade do |t|
    t.integer "user_id", null: false
    t.date "date", null: false
    t.decimal "portfolio_value", precision: 19, scale: 6, null: false
    t.index ["user_id", "date"], name: "index_portfolio_records_on_user_id_and_date", unique: true
    t.index ["user_id"], name: "index_portfolio_records_on_user_id"
    t.check_constraint "portfolio_value <> 'NaN'::numeric", name: "portfolio_value_not_nan"
    t.check_constraint "portfolio_value >= 0::numeric", name: "portfolio_value_non_negative"
  end

  create_table "positions", force: :cascade do |t|
    t.string "symbol", null: false
    t.bigint "shares", null: false
    t.integer "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "average_price", precision: 13, scale: 6, null: false
    t.index ["user_id", "symbol"], name: "index_positions_on_user_id_and_symbol", unique: true
    t.index ["user_id"], name: "index_positions_on_user_id"
    t.check_constraint "average_price <> 'NaN'::numeric", name: "average_price_not_nan"
    t.check_constraint "average_price > 0::numeric", name: "average_price_positive"
    t.check_constraint "shares > 0", name: "shares_positive"
  end

  create_table "run_metrics", force: :cascade do |t|
    t.uuid "run_id", null: false
    t.string "metric", null: false
    t.datetime "at", null: false
    t.float "minimum"
    t.float "maximum"
    t.float "average"
    t.index ["run_id", "metric", "at"], name: "index_run_metrics_on_run_id_and_metric_and_at", unique: true
  end

  create_table "tickers", force: :cascade do |t|
    t.string "symbol", null: false
    t.string "name", null: false
    t.string "ticker_type", null: false
    t.string "exchange", null: false
    t.string "currency", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "delisted_at"
    t.index ["name"], name: "index_tickers_on_name"
    t.index ["symbol"], name: "index_tickers_on_symbol", unique: true
  end

  create_table "traces", force: :cascade do |t|
    t.string "endpoint", null: false
    t.float "duration"
    t.integer "status"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "controller"
    t.string "action"
    t.bigint "user_id"
    t.boolean "synthetic", default: false, null: false
    t.string "source", default: "user", null: false
    t.uuid "run_id"
    t.string "result"
    t.uuid "request_id"
    t.string "error_class"
    t.string "error_location"
    t.string "sentry_event_id"
    t.json "spans"
    t.float "app_ms"
    t.float "sql_ms"
    t.float "redis_ms"
    t.integer "cache_hits"
    t.integer "cache_misses"
    t.float "http_ms"
    t.float "callbacks_ms"
    t.float "render_ms"
    t.index ["created_at"], name: "index_traces_on_created_at_canary", where: "((source)::text = 'canary'::text)", include: ["run_id", "result", "status"]
    t.index ["created_at"], name: "index_traces_on_created_at_canary_result", where: "(((source)::text = 'canary'::text) AND (result IS NOT NULL))", include: ["run_id", "result", "status"]
    t.index ["created_at"], name: "index_traces_on_created_at_user_canary", where: "((source)::text = ANY ((ARRAY['user'::character varying, 'canary'::character varying])::text[]))", include: ["endpoint", "duration", "status", "cache_hits", "cache_misses", "http_ms", "id"]
    t.index ["request_id"], name: "index_traces_on_request_id", where: "(request_id IS NOT NULL)"
    t.index ["run_id"], name: "index_traces_on_run_id", where: "(run_id IS NOT NULL)"
    t.index ["source", "created_at"], name: "index_traces_on_source_and_created_at"
  end

  create_table "transactions", force: :cascade do |t|
    t.integer "transaction_type", null: false
    t.decimal "value", precision: 19, scale: 6, null: false
    t.bigint "quantity", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.string "symbol", null: false
    t.decimal "realized_pnl", precision: 19, scale: 6
    t.decimal "market_price", precision: 13, scale: 6, null: false
    t.decimal "average_price", precision: 13, scale: 6
    t.uuid "idempotency_key"
    t.index ["user_id", "idempotency_key"], name: "index_transactions_on_user_id_and_idempotency_key", unique: true
    t.index ["user_id"], name: "index_transactions_on_user_id"
    t.check_constraint "average_price <> 'NaN'::numeric", name: "average_price_not_nan"
    t.check_constraint "market_price <> 'NaN'::numeric", name: "market_price_not_nan"
    t.check_constraint "market_price >= 0::numeric", name: "market_price_non_negative"
    t.check_constraint "quantity > 0", name: "quantity_positive"
    t.check_constraint "realized_pnl <> 'NaN'::numeric", name: "realized_pnl_not_nan"
    t.check_constraint "transaction_type = ANY (ARRAY[0, 1, 2, 3])", name: "valid_transaction_type"
    t.check_constraint "value <> 'NaN'::numeric", name: "value_not_nan"
    t.check_constraint "value > 0::numeric", name: "value_positive"
  end

  create_table "users", force: :cascade do |t|
    t.string "password_digest", null: false
    t.decimal "balance", precision: 19, scale: 6, default: "0.0"
    t.string "username", limit: 20, null: false
    t.index "lower((username)::text)", name: "index_users_on_LOWER_username", unique: true
    t.check_constraint "balance <> 'NaN'::numeric", name: "balance_not_nan"
    t.check_constraint "balance >= 0::numeric", name: "balance_non_negative"
  end

  add_foreign_key "portfolio_records", "users"
  add_foreign_key "positions", "users"
  add_foreign_key "transactions", "users"
end
