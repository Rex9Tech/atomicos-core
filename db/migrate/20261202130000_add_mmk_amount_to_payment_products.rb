# frozen_string_literal: true

class AddMmkAmountToPaymentProducts < ActiveRecord::Migration[8.1]
  def change
    add_column :payment_products, :mmk_amount, :integer
  end
end
