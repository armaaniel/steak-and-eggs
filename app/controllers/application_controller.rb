class ApplicationController < ActionController::API
  SYNTHETIC_SOURCES = %w[canary load concurrency deploy].freeze
  RESULTS = %w[pass fail].freeze
  IDEMPOTENCY_KEY = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  def verify_token
    token = request.headers['authToken']
    return render(json: {error: 'No Token'}, status: 401) unless token

    decoded = JWT.decode(token, Rails.application.secret_key_base, true, algorithm: 'HS256')
    id = decoded[0]['user_id']

    @current_user = User.select(:id, :balance).find(id)

  rescue JWT::DecodeError, ActiveRecord::RecordNotFound => e
    record_error(e)
    render(json: {error: 'Authentication failed'}, status: 401)
  rescue => e
    report_error(e)
    render(json: {error: 'Service temporarily unavailable'}, status: 503)
  end

  private

  def read_idempotency_key
    @idempotency_key = request.headers['Idempotency-Key'].presence
    return if @idempotency_key.nil? || @idempotency_key.match?(IDEMPOTENCY_KEY)

    render(json: {error: 'Invalid idempotency key'}, status: 422)
  end

  def record_error(e)
    @error = e
  end

  def report_error(e)
    record_error(e)
    @sentry_event_id = Sentry.capture_exception(e)&.event_id
  end

  def synthetic?
    key = ENV['SYNTHETIC_KEY']
    return false if key.blank?
    ActiveSupport::SecurityUtils.secure_compare(request.headers['Synthetic-Key'].to_s, key)
  end

  def append_info_to_payload(payload)
    super
    payload[:user_id] = @current_user&.id
    if @error
      payload[:error_class] = @error.class.name
      payload[:error_location] = Rails.backtrace_cleaner.clean(@error.backtrace || []).first
      payload[:sentry_event_id] = @sentry_event_id
    end
    if synthetic?
      payload[:source] = request.headers['Synthetic-Source'].presence_in(SYNTHETIC_SOURCES) || 'unknown'
      payload[:run_id] = request.headers['Synthetic-Run-Id'].presence
      payload[:result] = request.headers['Synthetic-Result'].presence_in(RESULTS)
      payload[:request_id] = request.headers['X-Load-Request-Id'].presence
    else
      payload[:source] = 'user'
    end
  rescue => e
    Sentry.capture_exception(e)
  end

end
