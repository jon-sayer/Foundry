require_relative "pricing"

abort "Single item failed" unless Pricing.subtotal(125, 1) == 125
abort "Multiple items failed" unless Pricing.subtotal(125, 3) == 375
abort "Empty order failed" unless Pricing.subtotal(125, 0) == 0

puts "Subtotal checks passed"
