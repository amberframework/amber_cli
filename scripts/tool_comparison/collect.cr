require "./snapshot"

# Replays keep the published observation date. A renewal dates the new run.
directory = ARGV[0]
date = case ARGV[1]
       when "renew" then Time.utc.to_s("%F")
       when "check" then Comparison::Snapshot.from_json(File.read("results.json")).date
       else              raise Comparison::InvalidReport.new("Expected renew or check")
       end
results = ARGV.skip(2).flat_map { |path| Array(Comparison::Result).from_json(File.read(path)) }
snapshot = Comparison::Snapshot.new(date, Comparison.inventory, results, full: ARGV[1] == "renew")
File.write("#{directory}/results.json", snapshot.to_pretty_json + "\n")
