require 'open3'
require_relative '../../.github/scripts/job_output'

RSpec.describe(JobOutput) do
  def github_log(text)
    "\uFEFF" + text.lines.map { |line| "2026-11-29T22:43:10.1234567Z #{line}" }.join
  end

  let(:test_job) do
    github_log(<<~LOG)
      ##[group]Run actions/checkout@v4
      with:
        repository: armaaniel/steak-and-eggs
      ##[endgroup]
      Syncing repository: armaaniel/steak-and-eggs
      ##[group]Run bin/rails db:test:prepare && bundle exec rspec
      bin/rails db:test:prepare && bundle exec rspec
      shell: /usr/bin/bash -e {0}
      env:
        RAILS_ENV: test
      ##[endgroup]

      MarketService
        .buy
          averages the price of a position it adds to (FAILED - 1)
          spends exactly all of the balance

      Failures:

        1) MarketService .buy averages the price of a position it adds to
           Failure/Error: expect(position.average_price).to(eq(95.0))

             expected: 95.0
                  got: 90.0

             (compared using ==)
           # ./spec/services/market_service_spec.rb:37:in `block (3 levels) in <top (required)>'

      Finished in 41.2 seconds (files took 3.1 seconds to load)
      573 examples, 1 failure

      Failed examples:

      rspec ./spec/services/market_service_spec.rb:31 # MarketService .buy averages the price of a position it adds to

      ##[error]Process completed with exit code 1.
      Post job cleanup.
      Cleaning up orphan processes
    LOG
  end

  let(:test_excerpt) do
    <<~EXCERPT.chomp
      Failures:

        1) MarketService .buy averages the price of a position it adds to
           Failure/Error: expect(position.average_price).to(eq(95.0))

             expected: 95.0
                  got: 90.0

             (compared using ==)
           # ./spec/services/market_service_spec.rb:37:in `block (3 levels) in <top (required)>'

      573 examples, 1 failure
    EXCERPT
  end

  it("keeps rspec's failures and its count, and drops the timestamps, the setup and the cleanup") do
    expect(JobOutput.cut(test_job)).to(eq(test_excerpt))
  end

  it('falls back to the end of the failed step, without its color codes, when there is no rspec output') do
    log = github_log(<<~LOG)
      ##[group]Run actions/checkout@v4
      ##[endgroup]
      Syncing repository: armaaniel/steak-and-eggs
      ##[group]Run ruby/setup-ruby@v1
      with:
        ruby-version: .ruby-version
      ##[endgroup]
      ##[group]bundle install
      Fetching gem metadata from https://rubygems.org/
      \e[31mNet::HTTPServiceUnavailable: 503 Service Unavailable\e[0m
      ##[endgroup]
      ##[error]Error: The process '/opt/hostedtoolcache/Ruby/3.3.5/x64/bin/bundle' failed with exit code 17
      Post job cleanup.
    LOG

    expect(JobOutput.cut(log)).to(eq(<<~EXCERPT.chomp))
      bundle install
      Fetching gem metadata from https://rubygems.org/
      Net::HTTPServiceUnavailable: 503 Service Unavailable
      Error: The process '/opt/hostedtoolcache/Ruby/3.3.5/x64/bin/bundle' failed with exit code 17
    EXCERPT
  end

  it('starts at the syntax error that stopped the app loading, not the errors it caused, and drops the frames inside gems') do
    log = github_log(<<~LOG)
      ##[group]Run bin/rails db:test:prepare && bundle exec rspec
      ##[endgroup]

      While loading ./spec/graphql/query_type_spec.rb a `raise SyntaxError` occurred, RSpec will now quit.
      Failure/Error: require_relative '../config/environment'

      SyntaxError:
        /home/runner/work/steak-and-eggs/steak-and-eggs/app/models/load_sample.rb:33: syntax errors found
      # ./vendor/bundle/ruby/3.3.0/gems/zeitwerk-2.7.3/lib/zeitwerk/core_ext/kernel.rb:26:in `require'
      # ./config/environment.rb:5:in `<main>'
      # ./spec/rails_helper.rb:4:in `require_relative'

      An error occurred while loading ./spec/models/portfolio_record_spec.rb.
      Failure/Error: require_relative '../config/environment'

      FrozenError:
        can't modify frozen Array
      # ./vendor/bundle/ruby/3.3.0/gems/tsort-0.2.0/lib/tsort.rb:418:in `call'
      # ./config/environment.rb:5:in `<main>'

      Finished in 0.00006 seconds (files took 1.22 seconds to load)
      0 examples, 0 failures, 2 errors occurred outside of examples
      ##[error]Process completed with exit code 1.
    LOG

    expect(JobOutput.cut(log)).to(eq(<<~EXCERPT.chomp))
      While loading ./spec/graphql/query_type_spec.rb a `raise SyntaxError` occurred, RSpec will now quit.
      Failure/Error: require_relative '../config/environment'

      SyntaxError:
        /home/runner/work/steak-and-eggs/steak-and-eggs/app/models/load_sample.rb:33: syntax errors found
      # ./config/environment.rb:5:in `<main>'
      # ./spec/rails_helper.rb:4:in `require_relative'

      An error occurred while loading ./spec/models/portfolio_record_spec.rb.
      Failure/Error: require_relative '../config/environment'

      FrozenError:
        can't modify frozen Array
      # ./config/environment.rb:5:in `<main>'

      0 examples, 0 failures, 2 errors occurred outside of examples
    EXCERPT
  end

  it('keeps the first 60 lines of a long failure list and says how many it left out') do
    failures = (1..30).flat_map { |n| ["  #{n}) Deploy records push #{n}", '     Failure/Error: Deploy.report(sha, attributes)', ''] }
    log = github_log([ '##[group]Run bundle exec rspec', '##[endgroup]', 'Failures:', '', *failures,
                       'Finished in 2 seconds', '573 examples, 573 failures', '##[error]Process completed with exit code 1.' ].join("\n"))

    excerpt = JobOutput.cut(log).lines(chomp: true)

    expect(excerpt.size).to(eq(62))
    expect(excerpt.last(2)).to(eq(['... 32 more lines', '573 examples, 573 failures']))
  end

  let(:brakeman_progress) do
    <<~LOG
      Brakeman v8.0.6
      Loading scanner...
      Parsing files...
      Running 79 checks in parallel...
      Generating report...

      == Brakeman Report ==

      Rails Version: 8.0.5.1
      Checks Run: BasicAuth, BasicAuthTimingAttack, CSRFTokenForgeryCVE, ContentTag

    LOG
  end

  it("starts a failed scan at Brakeman's overview, with how many checks it ran instead of its progress") do
    log = github_log(<<~LOG)
      ##[group]Run bundle exec brakeman --no-pager --show-ignored
      ##[endgroup]
      #{brakeman_progress}== Overview ==

      Security Warnings: 1

      == Warnings ==

      Category: SQL Injection
      File: app/models/trace.rb
      Line: 54
      ##[error]Process completed with exit code 3.
    LOG

    expect(JobOutput.cut(log)).to(eq(<<~EXCERPT.chomp))
      Running 79 checks in parallel...

      == Overview ==

      Security Warnings: 1

      == Warnings ==

      Category: SQL Injection
      File: app/models/trace.rb
      Line: 54
    EXCERPT
  end

  it("sums up a passing scan with Brakeman's overview and what it was told to ignore") do
    log = github_log(<<~LOG)
      ##[group]Run bundle exec brakeman --no-pager --show-ignored
      ##[endgroup]
      #{brakeman_progress}== Overview ==

      Security Warnings: 0
      Ignored Warnings: 1

      No warnings found

      == Ignored Warnings ==

      Category: Unmaintained Dependency
      Message: Support for Rails 8.0.5.1 ended on 2026-11-07

      Post job cleanup.
      [command]/usr/bin/git version
    LOG

    expect(JobOutput.cut(log)).to(eq(<<~EXCERPT.chomp))
      Running 79 checks in parallel...

      == Overview ==

      Security Warnings: 0
      Ignored Warnings: 1

      No warnings found

      == Ignored Warnings ==

      Category: Unmaintained Dependency
      Message: Support for Rails 8.0.5.1 ended on 2026-11-07
    EXCERPT
  end

  it("sums up passing tests with rspec's slowest examples, its time and its count") do
    log = github_log(<<~LOG)
      ##[group]Run bin/rails db:test:prepare && bundle exec rspec --profile 5
      ##[endgroup]
      MarketService
        .buy
          spends exactly all of the balance

      Top 1 slowest examples (0.43 seconds, 8.4% of total time):
        Types::QueryType trace_list limits results to 1000
          0.42916 seconds ./spec/graphql/query_type_spec.rb:235

      Top 1 slowest example groups:
        prune_traces
          0.03269 seconds average (0.26151 seconds / 8 examples) ./spec/tasks/prune_traces_spec.rb:4

      Finished in 5.08 seconds (files took 1.12 seconds to load)
      584 examples, 0 failures

      Post job cleanup.
    LOG

    expect(JobOutput.cut(log)).to(eq(<<~EXCERPT.chomp))
      Top 1 slowest examples (0.43 seconds, 8.4% of total time):
        Types::QueryType trace_list limits results to 1000
          0.42916 seconds ./spec/graphql/query_type_spec.rb:235

      Top 1 slowest example groups:
        prune_traces
          0.03269 seconds average (0.26151 seconds / 8 examples) ./spec/tasks/prune_traces_spec.rb:4

      Finished in 5.08 seconds (files took 1.12 seconds to load)
      584 examples, 0 failures
    EXCERPT
  end

  it('returns nothing for a job with neither a failure nor a summary to show') do
    expect(JobOutput.cut(github_log("##[group]Run actions/checkout@v4\n##[endgroup]\nSyncing repository: armaaniel/steak-and-eggs\n"))).to(eq(''))
  end

  it('reads the log from stdin when the report job runs it') do
    stdout, status = Open3.capture2(RbConfig.ruby, File.expand_path('../../.github/scripts/job_output.rb', __dir__), stdin_data: test_job)

    expect(status).to(be_success)
    expect(stdout.chomp).to(eq(test_excerpt))
  end
end
