class AddNotNanChecksToNumericColumns < ActiveRecord::Migration[8.0]
  def change
    add_check_constraint :users, "balance <> 'NaN'", name: "balance_not_nan"

    add_check_constraint :transactions, "value <> 'NaN'", name: "value_not_nan"
    add_check_constraint :transactions, "realized_pnl <> 'NaN'", name: "realized_pnl_not_nan"
    add_check_constraint :transactions, "market_price <> 'NaN'", name: "market_price_not_nan"
    add_check_constraint :transactions, "average_price <> 'NaN'", name: "average_price_not_nan"

    add_check_constraint :positions, "average_price <> 'NaN'", name: "average_price_not_nan"

    add_check_constraint :portfolio_records, "portfolio_value <> 'NaN'", name: "portfolio_value_not_nan"

    add_check_constraint :concurrency_runs, "price <> 'NaN'", name: "price_not_nan"
    add_check_constraint :concurrency_runs, "price_after <> 'NaN'", name: "price_after_not_nan"
    add_check_constraint :concurrency_runs, "deposit <> 'NaN'", name: "deposit_not_nan"
  end
end
