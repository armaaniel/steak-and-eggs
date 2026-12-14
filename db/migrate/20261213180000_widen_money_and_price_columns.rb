class WidenMoneyAndPriceColumns < ActiveRecord::Migration[8.0]
  def up
    change_table :users, bulk: true do |t|
      t.change :balance, :decimal, precision: 19, scale: 6
    end

    change_table :transactions, bulk: true do |t|
      t.change :value, :decimal, precision: 19, scale: 6
      t.change :realized_pnl, :decimal, precision: 19, scale: 6
      t.change :market_price, :decimal, precision: 13, scale: 6
      t.change :average_price, :decimal, precision: 13, scale: 6
      t.change :quantity, :bigint
    end

    change_table :positions, bulk: true do |t|
      t.change :average_price, :decimal, precision: 13, scale: 6
    end

    change_table :portfolio_records, bulk: true do |t|
      t.change :portfolio_value, :decimal, precision: 19, scale: 6
    end

    change_table :concurrency_runs, bulk: true do |t|
      t.change :deposit, :decimal, precision: 19, scale: 6
      t.change :price, :decimal, precision: 13, scale: 6
      t.change :price_after, :decimal, precision: 13, scale: 6
    end
  end

  def down
    change_table :users, bulk: true do |t|
      t.change :balance, :decimal, precision: 17, scale: 4
    end

    change_table :transactions, bulk: true do |t|
      t.change :value, :decimal, precision: 17, scale: 4
      t.change :realized_pnl, :decimal, precision: 17, scale: 4
      t.change :market_price, :decimal, precision: 10, scale: 4
      t.change :average_price, :decimal, precision: 10, scale: 4
      t.change :quantity, :integer
    end

    change_table :positions, bulk: true do |t|
      t.change :average_price, :decimal, precision: 10, scale: 4
    end

    change_table :portfolio_records, bulk: true do |t|
      t.change :portfolio_value, :decimal, precision: 17, scale: 4
    end

    change_table :concurrency_runs, bulk: true do |t|
      t.change :deposit, :decimal, precision: 17, scale: 4
      t.change :price, :decimal, precision: 17, scale: 4
      t.change :price_after, :decimal, precision: 17, scale: 4
    end
  end
end
