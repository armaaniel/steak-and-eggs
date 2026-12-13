source "https://rubygems.org"

ruby file: ".ruby-version"

gem "rails", "~> 8.1.4"
gem "puma", ">= 5.0"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

gem 'lograge'

gem 'rspec-rails'
gem 'factory_bot_rails'

# actioncable's pubsub adapter requires redis < 6; on 6.x it fails to load and broadcasts silently stop
gem 'redis', '~> 5.4'

gem 'pg'

gem 'jwt'

gem 'sentry-ruby'
gem 'sentry-rails'

gem 'oj'

gem 'bcrypt'

gem 'polygonio', git: 'https://github.com/armaaniel/pr.git'

gem 'rack-cors'

gem 'graphql'

gem "aws-sdk-cloudwatch"
gem "aws-sdk-s3"

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false
end

group :development do
  gem 'dotenv-rails'
end
