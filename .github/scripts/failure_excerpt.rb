module FailureExcerpt
  LINES = 60
  WIDTH = 200
  TIMESTAMP = /\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z ?/
  COLOR = /\e\[[\d;?]*[A-Za-z]/
  CONTROL = /[\x00-\x08\x0A-\x1F\x7F]/
  SUMMARY = /\A\d+ examples?, \d+ failures?/
  RSPEC_START = /\A(Failures:\z|An error occurred |While loading )/
  GEM_FRAME = %r{\A\s*# (\./vendor/bundle/|/opt/hostedtoolcache/|/usr/lib/ruby/)}

  def self.cut(log)
    lines = log.dup.force_encoding(Encoding::UTF_8).scrub.delete_prefix("\uFEFF").lines(chomp: true).map { |line| clean(line) }
    error = lines.index { |line| line.start_with?('##[error]') }
    return '' unless error

    step = failed_step(lines.take(error)).grep_v(GEM_FRAME)
    excerpt = rspec_failures(step) || [*step.last(LINES), lines[error].delete_prefix('##[error]')]
    excerpt.map { |line| line[0, WIDTH] }.join("\n").strip
  end

  def self.clean(line)
    line.sub(TIMESTAMP, '').gsub(COLOR, '').gsub(CONTROL, '')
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

    failures = rest.take(finish)
    failures = [*failures.take(LINES), "... #{failures.size - LINES} more lines"] if failures.size > LINES
    [*failures, rest.drop(finish).find { |line| line.match?(SUMMARY) }].compact
  end
end

puts(FailureExcerpt.cut($stdin.binmode.read)) if $PROGRAM_NAME == __FILE__
