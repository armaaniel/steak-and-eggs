Sentry.init do |config|
  config.dsn = ENV['SENTRY_DSN']
  config.release = ENV['GIT_SHA'] if ENV['GIT_SHA'].present?
  config.breadcrumbs_logger = [:active_support_logger, :http_logger]
  config.send_default_pii = false
end
