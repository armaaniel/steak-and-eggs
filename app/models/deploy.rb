class Deploy < ApplicationRecord
  CI_RESULTS = %w[success failure cancelled skipped].freeze
  CANARY_RESULTS = %w[pass fail].freeze
  STAGES = %w[scan test build canary].freeze
  FAILURE_STAGES = %w[scan test deploy canary].freeze
  OUTPUT_LIMIT = 16_000
  JOB_STAGES = %w[scan test deploy].freeze
  SUMMARY_STAGES = %w[scan test].freeze
  DETAIL_COLUMNS = %w[jobs summaries].freeze
  LIMIT = 1000
  MESSAGE_LIMIT = 500
  CHANNEL = 'deploys'
  JOB_PROGRESS = { 'queued' => 0, 'waiting' => 0, 'in_progress' => 1, 'completed' => 2 }.freeze
  BUILD_STEP = 'Build and push'
  ECS_STEP = 'Ask ECS to deploy'
  ROLLOUT_STEP = 'Wait until the new version has replaced the old one'
  CANARY_STEP = 'Run the canary against the new version'

  def self.recent
    without_details.order(pushed_at: :desc).limit(LIMIT)
  end

  def self.without_details
    select(column_names - DETAIL_COLUMNS)
  end

  def self.summary
    pushes = without_details.where.not(pushed_at: nil).order(:pushed_at).to_a

    { since: pushes.first&.pushed_at,
      pushes: pushes.size,
      held: pushes.count { |deploy| deploy.status == 'held' } }
  end

  def self.subject(message)
    message.to_s.lines.first.to_s.strip.truncate(MESSAGE_LIMIT).presence
  end

  def self.report(sha, attributes)
    upsert(attributes.merge(sha: sha), unique_by: :sha)
    changed(sha)
  end

  def self.booted(sha, at: Time.current)
    return if sha.blank?

    upsert({ sha: sha, booted_at: at }, unique_by: :sha,
           on_duplicate: Arel.sql('booted_at = COALESCE(deploys.booted_at, EXCLUDED.booted_at)'))
    changed(sha)
  rescue => e
    Sentry.capture_exception(e)
  end

  def self.pushed(sha, run_id:, message:, committed_at:, pushed_at:)
    attributes = { run_id: run_id, message: message, committed_at: committed_at, pushed_at: pushed_at }
    upsert(attributes.merge(sha: sha), unique_by: :sha,
           on_duplicate: Arel.sql(attributes.keys.map { |column| "#{column} = COALESCE(deploys.#{column}, EXCLUDED.#{column})" }.join(', ')))
    changed(sha)
  end

  def self.job_progressed(sha, run_id:, stage:, job:)
    moved = transaction do
      insert({ sha: sha }, unique_by: :sha)
      deploy = lock.find_by!(sha: sha)
      next false unless deploy.takes_job?(run_id, stage, job)

      deploy.update!(deploy.job_attributes(stage, job))
      true
    end

    changed(sha) if moved
  end

  def self.changed(sha)
    ActionCable.server.broadcast(CHANNEL, { sha: sha })
  rescue => e
    Sentry.capture_exception(e)
  end

  def stage_seconds(name)
    stage = stages[name]
    return nil unless stage

    Time.iso8601(stage['finished_at']) - Time.iso8601(stage['started_at'])
  end

  def job_details
    JOB_STAGES.filter_map do |stage|
      job = jobs[stage]
      next unless job

      { stage: stage, id: job['id'], status: job.fetch('status', 'completed'), conclusion: job['conclusion'],
        queued_at: parse_time(job['queued_at']), started_at: parse_time(job['started_at']), completed_at: parse_time(job['completed_at']),
        steps: job['steps'].map do |step|
          { number: step['number'], name: step['name'], conclusion: step['conclusion'],
            started_at: parse_time(step['started_at']), completed_at: parse_time(step['completed_at']) }
        end }
    end
  end

  def status
    return 'held' if [scan_result, test_result].any? { |result| result && result != 'success' }
    return 'broken' if canary_result == 'fail'
    return 'verified' if canary_result == 'pass'
    return 'live' if live_at
    return (deploy_started_at ? 'stuck' : 'build_failed') if deploy_result == 'failure'
    return 'not_deployed' if %w[cancelled skipped].include?(deploy_result)
    return 'deployed' if deploy_result == 'success'
    return 'checking' unless booted_at || (scan_result && test_result)

    'deploying'
  end

  def takes_job?(given_run_id, stage, job)
    return false if run_id && run_id != given_run_id

    current = jobs[stage]
    current.nil? || JOB_PROGRESS.fetch(job['status'], 0) > JOB_PROGRESS.fetch(current.fetch('status', 'completed'), 0)
  end

  def job_attributes(stage, job)
    attributes = { jobs: jobs.merge(stage => job) }
    return attributes unless job['status'] == 'completed'

    attributes[:"#{stage}_result"] = CI_RESULTS.include?(job['conclusion']) ? job['conclusion'] : 'failure'
    attributes[:stages] = stages.merge(finished_stages(stage, job))
    stage == 'deploy' ? attributes.merge(rollout(job['steps'])) : attributes
  end

  private

  def parse_time(value)
    value && Time.iso8601(value)
  end

  def finished_stages(stage, job)
    spans = stage == 'deploy' ? { 'build' => step(job['steps'], BUILD_STEP), 'canary' => step(job['steps'], CANARY_STEP) } : { stage => job }

    spans.filter_map do |name, run|
      [name, { 'started_at' => run['started_at'], 'finished_at' => run['completed_at'] }] if run&.dig('started_at') && run['completed_at']
    end.to_h
  end

  def rollout(steps)
    ecs = step(steps, ECS_STEP)
    rolled_out = step(steps, ROLLOUT_STEP)
    canary = step(steps, CANARY_STEP)

    { deploy_started_at: (ecs['started_at'] if ecs&.dig('conclusion') == 'success'),
      live_at: (rolled_out['completed_at'] if rolled_out&.dig('conclusion') == 'success'),
      canary_result: { 'success' => 'pass', 'failure' => 'fail' }[canary&.dig('conclusion')] }.compact
  end

  def step(steps, name)
    steps.find { |candidate| candidate['name'] == name }
  end
end
