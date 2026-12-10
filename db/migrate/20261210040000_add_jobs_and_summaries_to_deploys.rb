class AddJobsAndSummariesToDeploys < ActiveRecord::Migration[8.0]
  def change
    add_column :deploys, :jobs, :jsonb, null: false, default: {}
    add_column :deploys, :summaries, :jsonb, null: false, default: {}
  end
end
