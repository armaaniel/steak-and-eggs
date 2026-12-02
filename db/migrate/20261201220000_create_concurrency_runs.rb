class CreateConcurrencyRuns < ActiveRecord::Migration[8.0]
  def change
    create_table :concurrency_runs do |t|
      t.uuid :run_id, null: false
      t.string :symbol, null: false
      t.integer :shares, null: false
      t.decimal :price, precision: 17, scale: 4, null: false
      t.decimal :price_after, precision: 17, scale: 4, null: false
      t.decimal :deposit, precision: 17, scale: 4, null: false
      t.string :username
      t.datetime :started_at, null: false
      t.datetime :ended_at, null: false
      t.jsonb :readings, null: false, default: {}
      t.jsonb :orders, null: false, default: []
      t.timestamps
    end

    add_index :concurrency_runs, :run_id, unique: true
  end
end
