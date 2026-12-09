class CreateDeploys < ActiveRecord::Migration[8.0]
  def change
    create_table :deploys do |t|
      t.string :sha, null: false
      t.string :message
      t.datetime :committed_at
      t.datetime :pushed_at
      t.bigint :run_id
      t.string :scan_result
      t.string :test_result
      t.string :deploy_result
      t.datetime :deploy_started_at
      t.datetime :live_at
      t.uuid :canary_run_id
      t.string :canary_result
      t.datetime :booted_at
      t.timestamps
    end

    add_index :deploys, :sha, unique: true
    add_index :deploys, :pushed_at
  end
end
