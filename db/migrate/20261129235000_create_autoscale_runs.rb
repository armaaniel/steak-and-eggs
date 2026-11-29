class CreateAutoscaleRuns < ActiveRecord::Migration[8.0]
  def change
    create_table :autoscale_runs do |t|
      t.uuid :run_id, null: false
      t.string :label, null: false
      t.datetime :started_at, null: false
      t.datetime :ended_at, null: false
      t.jsonb :stages, null: false, default: {}
      t.jsonb :summary, null: false, default: {}
      t.jsonb :minutes, null: false, default: []
      t.jsonb :events, null: false, default: []
      t.jsonb :cpu_points, null: false, default: []
      t.timestamps
    end

    add_index :autoscale_runs, :run_id, unique: true
  end
end
