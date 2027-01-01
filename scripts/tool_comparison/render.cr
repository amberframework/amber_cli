require "./page"

snapshot = Comparison::Snapshot.from_json(File.read(ARGV[0]))
page = Comparison::Page.new(snapshot, Comparison.inventory).perform
File.write(ARGV[1], page)
