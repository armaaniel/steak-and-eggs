require 'open3'
require_relative '../../.github/scripts/failure_excerpt'

RSpec.describe(FailureExcerpt) do
  def github_log(text)
    "﻿" + text.lines.map { |line| "2026-11-29T22:43:10.1234567Z #{line}" }.join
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
    expect(FailureExcerpt.cut(test_job)).to(eq(test_excerpt))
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

    expect(FailureExcerpt.cut(log)).to(eq(<<~EXCERPT.chomp))
      bundle install
      Fetching gem metadata from https://rubygems.org/
      Net::HTTPServiceUnavailable: 503 Service Unavailable
      Error: The process '/opt/hostedtoolcache/Ruby/3.3.5/x64/bin/bundle' failed with exit code 17
    EXCERPT
  end

  it('keeps the first 60 lines of a long failure list and says how many it left out') do
    failures = (1..30).flat_map { |n| ["  #{n}) Deploy records push #{n}", '     Failure/Error: Deploy.report(sha, attributes)', ''] }
    log = github_log([ '##[group]Run bundle exec rspec', '##[endgroup]', 'Failures:', '', *failures,
                       'Finished in 2 seconds', '573 examples, 573 failures', '##[error]Process completed with exit code 1.' ].join("\n"))

    excerpt = FailureExcerpt.cut(log).lines(chomp: true)

    expect(excerpt.size).to(eq(62))
    expect(excerpt.last(2)).to(eq(['... 32 more lines', '573 examples, 573 failures']))
  end

  it('returns nothing for a job that did not fail') do
    expect(FailureExcerpt.cut(github_log("##[group]Run bundle exec rspec\n##[endgroup]\n573 examples, 0 failures\n"))).to(eq(''))
  end

  it('reads the log from stdin when the report job runs it') do
    stdout, status = Open3.capture2(RbConfig.ruby, File.expand_path('../../.github/scripts/failure_excerpt.rb', __dir__), stdin_data: test_job)

    expect(status).to(be_success)
    expect(stdout.chomp).to(eq(test_excerpt))
  end
end
