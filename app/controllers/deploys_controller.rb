class DeploysController < ApplicationController
  SHA = /\A[0-9a-f]{40}\z/
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  JOBS = %w[scan_result test_result deploy_result].freeze
  TIMES = %w[committed_at pushed_at deploy_started_at live_at].freeze
  STAGE_TIMES = %w[started_at finished_at].freeze
  JOB_TIMES = %w[queued_at started_at completed_at].freeze
  STEP_TIMES = %w[started_at completed_at].freeze
  CONCLUSIONS = %w[success failure cancelled skipped neutral timed_out action_required].freeze
  STEP_LIMIT = 50
  STEP_NAME_LIMIT = 200
  MESSAGE_LIMIT = 500

  before_action(:validate_request)

  rescue_from(ActiveRecord::StatementInvalid) do |e|
    Sentry.capture_exception(e)
    head(:unprocessable_entity)
  end

  def create
    attributes = { message: subject_line,
                   run_id: Integer(@payload['run_id']),
                   canary_run_id: @payload['canary_run_id'].presence,
                   canary_result: @payload['canary_result'].presence,
                   **JOBS.to_h { |key| [key.to_sym, @payload[key]] },
                   **TIMES.to_h { |key| [key.to_sym, time(key)] } }
    attributes[:stages] = stages if @payload.key?('stages')
    attributes[:failures] = @payload['failures'] if @payload.key?('failures')
    attributes[:summaries] = @payload['summaries'] if @payload.key?('summaries')
    attributes[:jobs] = jobs if @payload.key?('jobs')

    Deploy.report(@payload['sha'], attributes)

    head(:created)
  end

  private

  def validate_request
    return head(:forbidden) unless synthetic?

    @payload = JSON.parse(request.raw_post)
    head(:bad_request) unless valid_payload?
  rescue JSON::ParserError, ArgumentError, TypeError
    head(:bad_request)
  end

  def valid_payload?
    @payload.is_a?(Hash) &&
      @payload['sha'].to_s.match?(SHA) &&
      Integer(@payload['run_id']).positive? &&
      JOBS.all? { |key| Deploy::CI_RESULTS.include?(@payload[key]) } &&
      (@payload['canary_result'].blank? || Deploy::CANARY_RESULTS.include?(@payload['canary_result'])) &&
      (@payload['canary_run_id'].blank? || @payload['canary_run_id'].to_s.match?(UUID)) &&
      @payload['pushed_at'].present? &&
      TIMES.all? { |key| @payload[key].blank? || Time.iso8601(@payload[key].to_s) } &&
      valid_stages? &&
      valid_outputs?('failures', Deploy::FAILURE_STAGES) &&
      valid_outputs?('summaries', Deploy::SUMMARY_STAGES) &&
      valid_jobs?
  end

  def valid_stages?
    given = @payload.fetch('stages', {})

    given.is_a?(Hash) &&
      (given.keys - Deploy::STAGES).empty? &&
      given.values.all? do |stage|
        stage.is_a?(Hash) && Time.iso8601(stage['finished_at'].to_s) >= Time.iso8601(stage['started_at'].to_s)
      end
  end

  def valid_outputs?(key, stages)
    given = @payload.fetch(key, {})

    given.is_a?(Hash) &&
      (given.keys - stages).empty? &&
      given.values.all? { |output| output.is_a?(String) && output.length <= Deploy::OUTPUT_LIMIT }
  end

  def valid_jobs?
    given = @payload.fetch('jobs', {})

    given.is_a?(Hash) &&
      (given.keys - Deploy::JOB_STAGES).empty? &&
      given.values.all? do |job|
        job.is_a?(Hash) && Integer(job['id']).positive? && valid_run?(job, JOB_TIMES) &&
          job['steps'].is_a?(Array) && job['steps'].size <= STEP_LIMIT && job['steps'].all? { |step| valid_step?(step) }
      end
  end

  def valid_step?(step)
    step.is_a?(Hash) &&
      Integer(step['number']).positive? &&
      step['name'].is_a?(String) && step['name'].length <= STEP_NAME_LIMIT &&
      valid_run?(step, STEP_TIMES)
  end

  def valid_run?(run, times)
    (run['conclusion'].nil? || CONCLUSIONS.include?(run['conclusion'])) &&
      times.all? { |key| run[key].blank? || Time.iso8601(run[key].to_s) }
  end

  def stages
    @payload['stages'].to_h do |name, stage|
      [name, STAGE_TIMES.to_h { |key| [key, Time.iso8601(stage[key]).utc.iso8601] }]
    end
  end

  def jobs
    @payload['jobs'].to_h do |stage, job|
      steps = job['steps'].map do |step|
        { 'number' => Integer(step['number']), 'name' => step['name'], 'conclusion' => step['conclusion'], **utc_times(step, STEP_TIMES) }
      end

      [stage, { 'id' => Integer(job['id']), 'conclusion' => job['conclusion'], **utc_times(job, JOB_TIMES), 'steps' => steps }]
    end
  end

  def utc_times(run, keys)
    keys.to_h { |key| [key, run[key].present? ? Time.iso8601(run[key]).utc.iso8601 : nil] }
  end

  def time(key)
    @payload[key].present? ? Time.iso8601(@payload[key]) : nil
  end

  def subject_line
    @payload['message'].to_s.lines.first.to_s.strip.truncate(MESSAGE_LIMIT).presence
  end
end
