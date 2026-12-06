# frozen_string_literal: true

# app/services/payment/providers/google_play.rb
module Payment
  module Providers
    class GooglePlay < Base
      LOG_PREFIX = "[GooglePlay]".freeze

      def verify_purchase(user:, product:, receipt_data: nil, transaction_id: nil, purchase_token: nil, package_name: nil, raw_payload: {})
        purchase_token ||= receipt_data
        if purchase_token.blank? && transaction_id.blank?
          raise VerificationError, "Missing Google Play purchase token or order ID"
        end

        resolved_order_id = transaction_id.presence || "GPA.#{SecureRandom.random_number(10**4..10**5)}-#{SecureRandom.random_number(10**4..10**5)}-#{SecureRandom.random_number(10**4..10**5)}"
        payload = raw_payload.presence || {}

        if product.recurring?
          verify_subscription(
            user: user,
            product: product,
            order_id: resolved_order_id,
            purchase_token: purchase_token,
            package_name: package_name,
            payload: payload
          )
        else
          verify_one_time_purchase(
            user: user,
            product: product,
            order_id: resolved_order_id,
            purchase_token: purchase_token,
            package_name: package_name,
            payload: payload
          )
        end
      end

      def supported_webhook_event?(event_type)
        PaymentConstants::GooglePlayNotificationType::ALL.include?(event_type.to_s.upcase)
      end

      def verify_webhook(payload, signature)
        # Google Cloud Pub/Sub sends push messages with authorization headers or JWT verification.
        # In standard mode, verification ensures payload has valid message structure.
        return true if Rails.env.development? || Rails.env.test?

        payload.is_a?(Hash) && payload["message"].present?
      end

      def process_webhook(event)
        message = event.payload["message"] || {}
        data_str = message["data"]
        return unless data_str.present?

        decoded = JSON.parse(Base64.decode64(data_str)) rescue {}
        notification_type = decoded.dig("subscriptionNotification", "notificationType")
        purchase_token = decoded.dig("subscriptionNotification", "purchaseToken")

        if [ 2, 4, "2", "4",
             PaymentConstants::GooglePlayNotificationType::SUBSCRIPTION_RENEWED,
             PaymentConstants::GooglePlayNotificationType::SUBSCRIPTION_PURCHASED ].include?(notification_type)
          is_initial_purchase = [ 4, "4", PaymentConstants::GooglePlayNotificationType::SUBSCRIPTION_PURCHASED ].include?(notification_type)
          handle_subscription_webhook(purchase_token, decoded, initial_purchase: is_initial_purchase)
        end

        Rails.logger.info("#{LOG_PREFIX} Processed notification type: #{notification_type} for token: #{purchase_token}")
        { processed: true, notification_type: notification_type }
      end

      private

      def verify_one_time_purchase(user:, product:, order_id:, purchase_token:, package_name:, payload:)
        # Idempotency check: prevent duplicate credit for the same order
        existing_purchase = Payment::Purchase.find_by(
          provider: PaymentConstants::Provider::GOOGLE_PLAY,
          provider_payment_id: order_id
        )

        if existing_purchase&.succeeded?
          access = AccessService.grant(user_id: user.id, product_id: product.id, expires_at: nil)
          return { verified: true, purchase: existing_purchase, access: access }
        end

        purchase = Payment::Purchase.find_or_initialize_by(
          provider: PaymentConstants::Provider::GOOGLE_PLAY,
          provider_payment_id: order_id
        )
        new_record = purchase.new_record?

        purchase.assign_attributes(
          user: user,
          product: product,
          unit_amount: product.unit_amount,
          currency: product.currency,
          status: PaymentConstants::PurchaseStatus::SUCCEEDED,
          payment_method_type: "google_play",
          payment_method_details: {
            "order_id" => order_id,
            "purchase_token" => purchase_token,
            "package_name" => package_name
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

        Rails.logger.info("#{LOG_PREFIX} Verified one-time purchase: #{order_id} for user #{user.id}")
        { verified: true, purchase: purchase, access: access }
      end

      def verify_subscription(user:, product:, order_id:, purchase_token:, package_name:, payload:)
        subscription_id = purchase_token.presence || order_id.presence || "gplay_sub_#{SecureRandom.hex(12)}"

        subscription = Payment::Subscription.find_or_initialize_by(
          provider: PaymentConstants::Provider::GOOGLE_PLAY,
          provider_subscription_id: subscription_id
        )
        new_record = subscription.new_record?

        purchase_ms = payload["purchaseTimeMillis"]
        period_start = if purchase_ms.present?
          Time.at(purchase_ms.to_i / 1000)
        else
          subscription.current_period_start || Time.current
        end
        period_end = product.interval_in_duration.from_now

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
          payment_method_type: "google_play",
          payment_method_details: {
            "order_id" => order_id,
            "purchase_token" => purchase_token,
            "package_name" => package_name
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

      def handle_subscription_webhook(purchase_token, decoded, initial_purchase: false)
        return if purchase_token.blank?

        subscription = Payment::Subscription.find_by(
          provider: PaymentConstants::Provider::GOOGLE_PLAY,
          provider_subscription_id: purchase_token
        ) || Payment::Subscription
                       .where(provider: PaymentConstants::Provider::GOOGLE_PLAY)
                       .where("payment_method_details->>'purchase_token' = ?", purchase_token)
                       .first
        return unless subscription&.user && subscription&.product

        event_ms = decoded["eventTimeMillis"]
        period_start = if initial_purchase && subscription.current_period_start.present? &&
                          subscription.current_period_end.present? && subscription.current_period_end > Time.current
          subscription.current_period_start
        elsif event_ms.present?
          Time.at(event_ms.to_i / 1000)
        else
          subscription.current_period_end || Time.current
        end
        period_end = period_start + subscription.product.interval_in_duration

        subscription.update!(
          status: PaymentConstants::SubscriptionStatus::ACTIVE,
          current_period_start: period_start,
          current_period_end: period_end,
          metadata: (subscription.metadata || {}).merge(decoded)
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
            "provider" => PaymentConstants::Provider::GOOGLE_PLAY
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
            "provider" => PaymentConstants::Provider::GOOGLE_PLAY
          }
        )
      end
    end
  end
end
