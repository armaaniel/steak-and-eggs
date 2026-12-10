module JobOutput
  LINES = 60
  WIDTH = 200
  TIMESTAMP = /\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z ?/
  COLOR = /\e\[[\d;?]*[A-Za-z]/
  CONTROL = /[\x00-\x08\x0A-\x1F\x7F]/
  SUMMARY = /\A\d+ examples?, \d+ failures?/
  RSPEC_START = /\A(Failures:\z|An error occurred |While loading )/
  PROFILE = /\ATop \d+ slowest examples/
  GEM_FRAME = %r{\A\s*# (\./vendor/bundle/|/opt/hostedtoolcache/|/usr/lib/ruby/)}
  BRAKEMAN_CHECKS = /\ARunning \d+ checks/
  BRAKEMAN_START = '== Overview =='
  STEP_END = /\A(##\[|Post job cleanup\.)/

  def self.cut(log)
    lines = log.dup.force_encoding(Encoding::UTF_8).scrub.delete_prefix("\uFEFF").lines(chomp: true).map { |line| clean(line) }
    error = lines.index { |line| line.start_with?('##[error]') }
    excerpt = error ? failure(lines, error) : summary(lines)
    excerpt.map { |line| line[0, WIDTH] }.join("\n").strip
  end

  def self.clean(line)
    line.sub(TIMESTAMP, '').gsub(COLOR, '').gsub(CONTROL, '')
  end

  def self.failure(lines, error)
    step = failed_step(lines.take(error)).grep_v(GEM_FRAME)
    rspec_failures(step) || brakeman_report(step) || [*step.last(LINES), lines[error].delete_prefix('##[error]')]
  end

  def self.summary(lines)
    rspec_summary(lines) || brakeman_report(lines) || []
  end

  def self.failed_step(lines)
    header = lines.rindex { |line| line.start_with?('##[group]Run ') }
    return lines unless header

    step = lines.drop(header + 1)
    opened = step.index('##[endgroup]')
    step = step.drop(opened + 1) if opened
    step.reject { |line| line == '##[endgroup]' }.map { |line| line.delete_prefix('##[group]') }
  end

  def self.rspec_failures(step)
    start = step.index { |line| line.match?(RSPEC_START) }
    return nil unless start

    rest = step.drop(start)
    finish = rest.index { |line| line.start_with?('Finished in ') }
    return nil unless finish

    [*capped(rest.take(finish)), rest.drop(finish).find { |line| line.match?(SUMMARY) }].compact
  end

  def self.rspec_summary(lines)
    finish = lines.index { |line| line.match?(SUMMARY) }
    return nil unless finish

    before = lines.take(finish)
    start = before.rindex { |line| line.match?(PROFILE) } || before.rindex { |line| line.start_with?('Finished in ') }
    return nil unless start

    capped(lines[start..finish])
  end

  def self.brakeman_report(lines)
    start = lines.index(BRAKEMAN_START)
    return nil unless start

    rest = lines.drop(start)
    report = rest.take(rest.index { |line| line.match?(STEP_END) } || rest.size)
    checks = lines.take(start).find { |line| line.match?(BRAKEMAN_CHECKS) }
    capped(checks ? [checks, '', *report] : report)
  end

  def self.capped(lines)
    lines.size > LINES ? [*lines.take(LINES), "... #{lines.size - LINES} more lines"] : lines
  end
end

puts(JobOutput.cut($stdin.binmode.read)) if $PROGRAM_NAME == __FILE__
