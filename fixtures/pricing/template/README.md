# Pricing

`Pricing.subtotal(unit_cents, quantity)` returns the total price in cents.
Run `ruby test.rb` from this directory. No gems are needed.

## Task

Add `Pricing.discounted_total(cents, percent)` in `pricing.rb` and add tests
in `test.rb`. Preserve subtotal behaviour. Use only Ruby's standard library.

- Return the **remaining** price as integer cents, rounding **down** after
  applying the discount. For example, 25% off 101 cents leaves 75 cents.
- Accept non-negative integer cents and an integer percentage from 0 to 100
  inclusive. Zero percent leaves the price unchanged; 100% leaves zero.
- Raise `ArgumentError` for any other input.
