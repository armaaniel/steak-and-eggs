module Types
  class DeployDetailsType < Types::DeployType
    description('one push with what happened inside each job, which the list of pushes leaves out to stay small')

    field(:jobs, [Types::DeployJobType], null: false, description: "GitHub's own steps for the scan, test and deploy jobs, recorded from Dec 10 on")
    field(:scan_summary, String, description: "Brakeman's overview and what it ignored, when the scan passed")
    field(:test_summary, String, description: "rspec's slowest examples, its time and its count, when the tests passed")

    def jobs
      object.job_details
    end

    def scan_summary
      object.summaries['scan']
    end

    def test_summary
      object.summaries['test']
    end
  end
end
