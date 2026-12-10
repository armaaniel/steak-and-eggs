class GithubWebhooksController < ApplicationController
  SHA = /\A[0-9a-f]{40}\z/
  WORKFLOW_PATH = '.github/workflows/cicd.yml'
  WORKFLOW_NAME = 'CI/CD'
  BRANCH = 'main'
  JOB_STAGES = { 'scan_ruby' => 'scan', 'test' => 'test', 'deploy' => 'deploy' }.freeze
  RUNNING = %w[in_progress completed].freeze
  STEP_LIMIT = 50
  STEP_NAME_LIMIT = 200

  before_action(:verify_signature)

  rescue_from(JSON::ParserError, KeyError, ArgumentError, TypeError, NoMethodError) { head(:bad_request) }

  def create
    payload = JSON.parse(request.raw_post)

    case request.headers['X-GitHub-Event']
    when 'workflow_run' then workflow_run(payload.fetch('workflow_run'))
    when 'workflow_job' then workflow_job(payload.fetch('workflow_job'))
    end

    head(:no_content)
  end

  private

  def verify_signature
    secret = ENV['GITHUB_WEBHOOK_SECRET']
    expected = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret.to_s, request.raw_post)}"

    head(:unauthorized) unless secret.present? && ActiveSupport::SecurityUtils.secure_compare(expected, request.headers['X-Hub-Signature-256'].to_s)
  end

  def workflow_run(run)
    return unless run['path'] == WORKFLOW_PATH && run['head_branch'] == BRANCH && run['event'] == 'push'

    Deploy.pushed(sha(run['head_sha']), run_id: Integer(run['id']), message: Deploy.subject(run.dig('head_commit', 'message')),
                                        committed_at: time(run.dig('head_commit', 'timestamp')), pushed_at: time(run['created_at']))
  end

  def workflow_job(job)
    stage = JOB_STAGES[job['name']]
    return unless stage && job['workflow_name'] == WORKFLOW_NAME && job['head_branch'] == BRANCH

    Deploy.job_progressed(sha(job['head_sha']), run_id: Integer(job['run_id']), stage: stage, job: entry(job))
  end

  def entry(job)
    status = job.fetch('status')

    { 'id' => Integer(job['id']), 'status' => status, 'conclusion' => job['conclusion'],
      'queued_at' => utc(job['created_at']), 'started_at' => (utc(job['started_at']) if RUNNING.include?(status)), 'completed_at' => utc(job['completed_at']),
      'steps' => Array(job['steps']).first(STEP_LIMIT).map do |step|
        { 'number' => Integer(step['number']), 'name' => step['name'].to_s.first(STEP_NAME_LIMIT), 'conclusion' => step['conclusion'],
          'started_at' => utc(step['started_at']), 'completed_at' => utc(step['completed_at']) }
      end }
  end

  def sha(value)
    raise(ArgumentError, 'not a commit sha') unless value.to_s.match?(SHA)

    value
  end

  def time(value)
    value.present? ? Time.iso8601(value) : nil
  end

  def utc(value)
    time(value)&.utc&.iso8601
  end
end
