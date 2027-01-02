module Pricing
  def self.subtotal(unit_cents, quantity)
    unit_cents * quantity
  end
end
