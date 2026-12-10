module Types
  class DeployJobType < Types::BaseObject
    field(:stage, String, null: false, description: 'scan, test or deploy; the canary is a step of the deploy job')
    field(:id, ID, null: false, description: 'the GitHub Actions job, an ID because it is too large for a GraphQL Int; its log is at /actions/runs/<run id>/job/<id>')
    field(:status, String, null: false, description: "queued, waiting, in_progress or completed, from GitHub's last word on the job")
    field(:conclusion, String, description: 'success, failure, skipped or cancelled, as GitHub reported it')
    field(:queued_at, GraphQL::Types::ISO8601DateTime, description: 'when the job was ready and started waiting for a runner')
    field(:started_at, GraphQL::Types::ISO8601DateTime, description: 'when a runner picked it up')
    field(:completed_at, GraphQL::Types::ISO8601DateTime)
    field(:queued_seconds, Float, description: 'how long the job waited for a runner')
    field(:seconds, Float, description: 'how long the job ran once it had a runner')
    field(:steps, [Types::DeployStepType], null: false)

    def queued_seconds
      object[:started_at] - object[:queued_at] if object[:queued_at] && object[:started_at]
    end

    def seconds
      object[:completed_at] - object[:started_at] if object[:started_at] && object[:completed_at]
    end
  end
end
