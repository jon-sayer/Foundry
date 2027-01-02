# Run against generated code only inside a restricted, disposable worker.
require File.expand_path("pricing.rb", ARGV.fetch(0))

abort "Subtotal regression" unless Pricing.subtotal(125, 3) == 375 && Pricing.subtotal(125, 0) == 0
abort "Missing discounted_total" unless Pricing.respond_to?(:discounted_total)

[
  [ 0, 50, 0 ],
  [ 129, 0, 129 ],
  [ 129, 100, 0 ],
  [ 500, 20, 400 ],
  [ 101, 25, 75 ],
  [ 1, 1, 0 ],
  [ 10**18 + 3, 50, 5 * 10**17 + 1 ]
].each do |cents, percent, expected|
  actual = Pricing.discounted_total(cents, percent)
  abort "Wrong price for #{cents}, #{percent}" unless expected.eql?(actual)
end

[ [ -1, 20 ], [ 1, -1 ], [ 1, 101 ], [ 1.0, 20 ], [ 1, 20.0 ], [ "1", 10 ], [ 1, nil ] ].each do |args|
  Pricing.discounted_total(*args)
  abort "Expected ArgumentError for #{args.inspect}"
rescue ArgumentError
  next
end

puts "Pricing accepted"
