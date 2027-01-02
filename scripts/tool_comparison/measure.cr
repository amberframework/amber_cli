require "./measure_pair"

# Each process has a private project and compiler cache.
worker = ARGV[0].to_u8
workers = ARGV[1].to_u8
raise Comparison::InvalidReport.new("Invalid worker") unless worker < workers && workers <= 4
directory = File.realpath(ARGV[2])
full = ARGV[3] == "renew"
results = [] of Comparison::Result
# Run the parser, encoding and reverse probes first to expose tool changes early.
pairs = Comparison.partition(Comparison.inventory, ARGV[3]).sort_by { |pair| pair.rule.starts_with?("Reverse/") || pair.rule == "Lint/Syntax" ? 0_u8 : 1_u8 }
pairs.each_with_index do |pair, index|
  next unless index % workers == worker
  STDERR.puts "#{worker} #{pair.key}"
  results << Comparison::MeasurePair.new(pair, "#{directory}/project-#{worker}", full).perform
end
File.write("#{directory}/part-#{worker}.json", results.to_json)
