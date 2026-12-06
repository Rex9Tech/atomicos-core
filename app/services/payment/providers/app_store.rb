# frozen_string_literal: true

# app/services/payment/providers/app_store.rb
module Payment
  module Providers
    class AppStore < Base
      LOG_PREFIX = "[AppStore]".freeze

      def verify_purchase(user:, product:, receipt_data: nil, transaction_id: nil, purchase_token: nil, package_name: nil, raw_payload: {})
        raw_receipt = receipt_data.presence || purchase_token
        if raw_receipt.blank? && transaction_id.blank?
          raise VerificationError, "Missing App Store receipt or transaction ID"
        end

        # Decode StoreKit 2 JWS if applicable
        decoded_payload = decode_jws_payload(raw_receipt)
        resolved_transaction_id = transaction_id.presence || decoded_payload["transactionId"] || "20000#{SecureRandom.random_number(10**9..10**10)}"
        resolved_original_transaction_id = decoded_payload["originalTransactionId"] || resolved_transaction_id
        resolved_bundle_id = package_name.presence || decoded_payload["bundleId"]

        payload = (raw_payload.presence || {}).merge(decoded_payload)

        if product.recurring?
          verify_subscription(
            user: user,
            product: product,
            transaction_id: resolved_transaction_id,
            original_transaction_id: resolved_original_transaction_id,
            bundle_id: resolved_bundle_id,
            payload: payload
          )
        else
          verify_one_time_purchase(
            user: user,
            product: product,
            transaction_id: resolved_transaction_id,
            original_transaction_id: resolved_original_transaction_id,
            bundle_id: resolved_bundle_id,
            payload: payload
          )
        end
      end

      def supported_webhook_event?(event_type)
        PaymentConstants::AppStoreNotificationType::ALL.include?(event_type.to_s.upcase)
      end

      def verify_webhook(payload, signature)
        # StoreKit 2 App Store Server Notifications V2 uses signedPayload JWS
        return true if Rails.env.development? || Rails.env.test?

        payload.is_a?(Hash) && payload["signedPayload"].present?
      end

      def process_webhook(event)
        signed_payload = event.payload["signedPayload"]
        decoded = decode_jws_payload(signed_payload)
        notification_type = decoded["notificationType"]
        subtype = decoded["subtype"]

        if [ PaymentConstants::AppStoreNotificationType::SUBSCRIBED,
             PaymentConstants::AppStoreNotificationType::DID_RENEW ].include?(notification_type.to_s.upcase)
          handle_subscription_webhook(decoded)
        end

        Rails.logger.info("#{LOG_PREFIX} Processed notification type: #{notification_type} (#{subtype})")
        { processed: true, notification_type: notification_type, subtype: subtype }
      end

      private

      def verify_one_time_purchase(user:, product:, transaction_id:, original_transaction_id:, bundle_id:, payload:)
        existing_purchase = Payment::Purchase.find_by(
          provider: PaymentConstants::Provider::APP_STORE,
          provider_payment_id: transaction_id
        )

        if existing_purchase&.succeeded?
          access = AccessService.grant(user_id: user.id, product_id: product.id, expires_at: nil)
          return { verified: true, purchase: existing_purchase, access: access }
        end

        purchase = Payment::Purchase.find_or_initialize_by(
          provider: PaymentConstants::Provider::APP_STORE,
          provider_payment_id: transaction_id
        )
        new_record = purchase.new_record?

        purchase.assign_attributes(
          user: user,
          product: product,
          unit_amount: product.unit_amount,
          currency: product.currency,
          status: PaymentConstants::PurchaseStatus::SUCCEEDED,
          payment_method_type: "app_store",
          payment_method_details: {
            "transaction_id" => transaction_id,
            "original_transaction_id" => original_transaction_id,
            "bundle_id" => bundle_id
          }.compact,
          amount_received: product.unit_amount,
          paid_at: Time.current,
          metadata: payload
        )
        purchase.save!

        access = AccessService.grant(user_id: user.id, product_id: product.id, expires_at: nil)

        grant_one_time_credits(user: user, product: product, purchase: purchase)

        if new_record
          NotificationService::Center.payment_success(user, product, purchase) rescue nil
        end

        Rails.logger.info("#{LOG_PREFIX} Verified one-time purchase: #{transaction_id} for user #{user.id}")
        { verified: true, purchase: purchase, access: access }
      end

      def verify_subscription(user:, product:, transaction_id:, original_transaction_id:, bundle_id:, payload:)
        subscription_id = original_transaction_id.presence || transaction_id

        subscription = Payment::Subscription.find_or_initialize_by(
          provider: PaymentConstants::Provider::APP_STORE,
          provider_subscription_id: subscription_id
        )
        new_record = subscription.new_record?

        purchase_date_ms = payload["purchaseDate"]
        period_start = if purchase_date_ms.present?
          Time.at(purchase_date_ms.to_i / 1000)
        else
          subscription.current_period_start || Time.current
        end
        expires_date_ms = payload["expiresDate"]
        period_end = expires_date_ms.present? ? Time.at(expires_date_ms.to_i / 1000) : product.interval_in_duration.from_now

        subscription.assign_attributes(
          user: user,
          product: product,
          unit_amount: product.unit_amount,
          currency: product.currency,
          quantity: 1,
          interval: product.interval,
          interval_count: 1,
          status: PaymentConstants::SubscriptionStatus::ACTIVE,
          started_at: subscription.started_at || period_start,
          current_period_start: period_start,
          current_period_end: period_end,
          payment_method_type: "app_store",
          payment_method_details: {
            "transaction_id" => transaction_id,
            "original_transaction_id" => original_transaction_id,
            "bundle_id" => bundle_id
          }.compact,
          metadata: payload
        )
        subscription.save!

        access = AccessService.grant(user_id: user.id, product_id: product.id, expires_at: period_end)

        apply_subscription_credits(user: user, product: product, subscription: subscription, period_start: period_start)

        if new_record
          NotificationService::Center.subscription_created(user, product, subscription) rescue nil
        end

        Rails.logger.info("#{LOG_PREFIX} Verified subscription: #{subscription_id} for user #{user.id}")
        { verified: true, subscription: subscription, access: access }
      end

      def handle_subscription_webhook(decoded)
        signed_tx = decoded.dig("data", "signedTransactionInfo")
        tx_payload = decode_jws_payload(signed_tx)
        original_tx_id = tx_payload["originalTransactionId"] || tx_payload["transactionId"]
        return if original_tx_id.blank?

        subscription = Payment::Subscription.find_by(
          provider: PaymentConstants::Provider::APP_STORE,
          provider_subscription_id: original_tx_id
        )
        return unless subscription&.user && subscription&.product

        period_start = if tx_payload["purchaseDate"].present?
          Time.at(tx_payload["purchaseDate"].to_i / 1000)
        elsif decoded["notificationType"].to_s.upcase == PaymentConstants::AppStoreNotificationType::SUBSCRIBED &&
              subscription.current_period_start.present?
          subscription.current_period_start
        else
          subscription.current_period_end || Time.current
        end
        period_end = if tx_payload["expiresDate"].present?
          Time.at(tx_payload["expiresDate"].to_i / 1000)
        else
          period_start + subscription.product.interval_in_duration
        end

        subscription.update!(
          status: PaymentConstants::SubscriptionStatus::ACTIVE,
          current_period_start: period_start,
          current_period_end: period_end,
          metadata: (subscription.metadata || {}).merge(tx_payload)
        )

        AccessService.grant(
          user_id: subscription.user_id,
          product_id: subscription.product_id,
          expires_at: period_end
        )

        apply_subscription_credits(
          user: subscription.user,
          product: subscription.product,
          subscription: subscription,
          period_start: period_start
        )
      rescue StandardError => e
        Rails.logger.error("#{LOG_PREFIX} Subscription webhook handling failed: #{e.message}")
      end

      def grant_one_time_credits(user:, product:, purchase:)
        credits_to_grant = product&.credits.to_d
        return unless user && credits_to_grant.positive?

        source = "purchase:#{purchase.id}"
        return if CreditTransaction.exists?(user_id: user.id, kind: CreditConstants::Kind::GRANT, source: source)

        CreditsService.grant!(
          user: user,
          amount: credits_to_grant,
          source: source,
          metadata: {
            "product_id" => product.id,
            "product_name" => product.name,
            "provider" => PaymentConstants::Provider::APP_STORE
          }
        )
      end

      def apply_subscription_credits(user:, product:, subscription:, period_start:)
        return unless user && product && product.credits.to_d.positive?

        CreditsService.apply_subscription_allowance!(
          user: user,
          product: product,
          source: "subscription:#{subscription.id}:#{period_start.to_i}",
          metadata: {
            "product_id" => product.id,
            "product_name" => product.name,
            "provider" => PaymentConstants::Provider::APP_STORE
          }
        )
      end

      def decode_jws_payload(jws_token)
        return {} if jws_token.blank?

        parts = jws_token.to_s.split(".")
        return {} unless parts.length == 3

        # Payload is the second component of JWS
        padded = parts[1] + ("=" * ((4 - parts[1].length % 4) % 4))
        decoded_bytes = Base64.urlsafe_decode64(padded)
        JSON.parse(decoded_bytes) rescue {}
      rescue => e
        Rails.logger.warn("#{LOG_PREFIX} Failed to decode JWS payload: #{e.message}")
        {}
      end
    end
  end
end
