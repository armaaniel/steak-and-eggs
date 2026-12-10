class DeploysController < ApplicationController
  SHA = /\A[0-9a-f]{40}\z/
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  JOBS = %w[scan_result test_result deploy_result].freeze
  TIMES = %w[committed_at pushed_at deploy_started_at live_at].freeze
  STAGE_TIMES = %w[started_at finished_at].freeze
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
      valid_failures?
  end

  def valid_stages?
    given = @payload.fetch('stages', {})

    given.is_a?(Hash) &&
      (given.keys - Deploy::STAGES).empty? &&
      given.values.all? do |stage|
        stage.is_a?(Hash) && Time.iso8601(stage['finished_at'].to_s) >= Time.iso8601(stage['started_at'].to_s)
      end
  end

  def valid_failures?
    given = @payload.fetch('failures', {})

    given.is_a?(Hash) &&
      (given.keys - Deploy::FAILURE_STAGES).empty? &&
      given.values.all? { |log| log.is_a?(String) && log.length <= Deploy::FAILURE_LIMIT }
  end

  def stages
    @payload['stages'].to_h do |name, stage|
      [name, STAGE_TIMES.to_h { |key| [key, Time.iso8601(stage[key]).utc.iso8601] }]
    end
  end

  def time(key)
    @payload[key].present? ? Time.iso8601(@payload[key]) : nil
  end

  def subject_line
    @payload['message'].to_s.lines.first.to_s.strip.truncate(MESSAGE_LIMIT).presence
  end
end
