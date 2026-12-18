# app/services/notification_service/center.rb

module NotificationService
  class Center
    LOG_PREFIX = "[NotificationService]".freeze
    CHANNELS = %w[socket push email].freeze
    AUDIENCES = %w[users roles all].freeze

    class << self
      # ===== UNIFIED METHODS =====

      def operation(user_id:, operation_id:, operation_type:, operation_status:, message:, link:, data: {}, clients: nil)
        notify(
          user_id: user_id,
          title: message,
          message: message,
          operation_id: operation_id,
          operation_type: operation_type,
          operation_status: operation_status,
          link: link,
          clients: clients,
          data: data,
          send_socket: true
        )
      end

      def notify(user_id:, user_email: nil, title: nil, message: nil, push_title: nil, push_body: nil, link: nil, clients: nil, data: {}, operation_id: nil, operation_type: nil, operation_status: nil, send_socket: false, send_push: false, send_email: false, email_template: nil, email_template_data: {}, template_id: nil, push_template_id: nil, **kwargs)
        results = {}
        data = data.symbolize_keys
        if template_id.present?
          template_record = Notification.find_by(id: template_id)
          clients ||= template_record&.clients
          if template_record
            template_metadata = template_record.metadata.to_h.symbolize_keys
            data = template_metadata.merge(data)
            if template_record.cta_text.present? && data[:cta_text].blank?
              data[:cta_text] = template_record.cta_text
            end
          end
        end
        clients = notification_clients(clients, link)
        push_requested = send_push && clients.include?(NotificationConstants::Client::MOBILE) && (push_title.present? || title.present? || push_template_id.present?)
        # Every push has one canonical persisted in-app notification. This gives
        # every client the same UserNotification ID for open analytics.
        send_socket ||= push_requested

        # 1. Socket (WebSocket + In-App Database Persistence)
        if send_socket
          user_notification = nil
          if User.exists?(id: user_id)
            user_notification = if operation_id.present?
              NotificationService::OperationTracker.transition(
                operation: {
                  user_id: user_id,
                  operation_id: operation_id,
                  operation_type: operation_type,
                  title: title.presence || message.presence || "Notification",
                  message: message.presence || title.presence || "Notification",
                  link: link,
                  clients: clients,
                  data: data
                },
                status: operation_status,
                broadcast: false
              )
            else
              UserNotification.new(user_id: user_id)
            end
            if user_notification && operation_id.blank?
              user_notification.assign_attributes(
                user_id: user_id,
                notification_id: template_id,
                title: title.presence || message.presence || "Notification",
                message: message.presence || title.presence || "Notification",
                link: link,
                clients: clients,
                metadata: data,
                read_at: nil
              )
              user_notification.save!
            end
          end

          results[:socket] = enqueue(:socket) do
            if user_notification
              {
                user_id: user_id,
                id: user_notification.id,
                notification_id: user_notification.notification_id,
                title: user_notification.title,
                message: user_notification.message,
                link: user_notification.link,
                clients: user_notification.clients,
                operation_id: user_notification.operation_id,
                operation_type: user_notification.operation_type,
                operation_status: user_notification.operation_status,
                data: user_notification.metadata.to_h,
                read_at: user_notification.read_at,
                created_at: user_notification.created_at.iso8601
              }.compact
            else
              {
                user_id: user_id,
                message: message || title,
                clients: clients,
                data: data
              }
            end
          end
        end

        # 2. Push notification
        if push_requested
          push_data = data.merge(
            operation_id: operation_id,
            operation_type: operation_type,
            operation_status: operation_status,
            link: link,
            AnalyticsConstants::Parameter::NOTIFICATION_ID => user_notification&.id
          ).compact
          results[:push] = enqueue(:push) do
            {
              user_id: user_id,
              title: push_title.presence || title,
              body: push_body.presence || message || title,
              data: push_data,
              template_id: push_template_id
            }.compact
          end
        end

        # 3. Email
        if send_email
          results[:email] = enqueue(:email) do
            user_email ||= User.find_by(id: user_id)&.email
            email_link = AppConfig.client_url(link) if link.present?

            if email_template.present?
              {
                to: user_email,
                template_id: email_template,
                template_data: data.merge(email_template_data.symbolize_keys).merge({ link: email_link, cta_url: email_link }.compact)
              }
            else
              resolved_subject = email_template_data[:subject].presence ||
                                 email_template_data[:title].presence ||
                                 title ||
                                 notification_message(MessageService::Notification::DEFAULT_TITLE)
              resolved_body = email_template_data[:body].presence ||
                              email_template_data[:message].presence ||
                              message ||
                              notification_message(MessageService::Notification::DEFAULT_BODY)
              {
                to: user_email,
                subject: resolved_subject,
                body: resolved_body,
                data: data.merge(email_template_data).merge({ link: email_link, cta_url: email_link }.compact)
              }
            end
          end
        end

        results
      end

      # ===== ATOM NOTIFICATIONS =====

      def with_user_locale(user, locale: nil, &block)
        pref_locale = user.respond_to?(:preferences) ? user.preferences&.locale : nil
        effective = locale.presence || pref_locale.presence
        lang = effective.present? ? LocaleService.normalize(effective) : I18n.locale.to_s
        I18n.with_locale(lang, &block)
      end

      def atom_ready(atom, locale: nil, operation_id: nil, notify_when_no_reminders: true)
        return if atom.nil?

        proposed = pending_proposed_reminders(atom)
        if proposed.empty? && !notify_when_no_reminders
          SocketService::Client.broadcast(
            user_id: atom.user_id,
            message: "",
            data: {
              type: NotificationConstants::NotificationType::ATOM_UPDATED,
              atom_id: atom.id,
              silent: true
            }
          )
          return
        end

        resolved_locale = locale.presence || atom.metadata&.locale.presence
        subject, body = with_user_locale(atom.user, locale: resolved_locale) do
          source_key, default_title_key = atom_source_keys(atom)
          label = notification_message(source_key)
          title_text = atom.title.presence || notification_message(default_title_key)
          build_atom_ready_copy(label: label, title: title_text, proposed: proposed)
        end

        data = {
          type: NotificationConstants::NotificationType::ATOM_UPDATED,
          atom_id: atom.id
        }
        data[:proposed_reminders_count] = proposed.size if proposed.any?

        notify(
          user_id: atom.user_id,
          title: subject,
          message: body,
          push_title: subject,
          push_body: body,
          link: "/atoms/#{atom.id}",
          clients: NotificationConstants::Client::DEFAULT,
          operation_id: operation_id.presence || "atom_ready:#{atom.id}",
          operation_type: NotificationConstants::OperationType::AI_RESPONSE,
          operation_status: NotificationConstants::OperationStatus::COMPLETED,
          data: data,
          send_socket: true,
          send_push: true
        )
      rescue StandardError => error
        Rails.logger.warn("#{LOG_PREFIX} atom_ready failed for atom #{atom&.id}: #{error.message}")
      end

      # ===== PAYMENT NOTIFICATIONS =====

      def payment_success(user, product, purchase, **kwargs)
        template = template_for(NotificationConstants::NotificationType::PAYMENT_SUCCESS)
        context = {
          product_name: product.name,
          amount: product.display_price,
          date: purchase.paid_at.strftime("%B %d, %Y")
        }

        title, message = with_user_locale(user) do
          [
            template ? template.render_text(template.in_app_title, user: user, context: context) : payment_message(MessageService::Payment::PAYMENT_SUCCESS_TITLE),
            template ? template.render_text(template.in_app_body, user: user, context: context) : payment_message(MessageService::Payment::PAYMENT_SUCCESS_BODY, product_name: product.name, amount: product.display_price)
          ]
        end
        push_title = template ? template.render_text(template.push_title.presence || template.in_app_title, user: user, context: context) : title
        push_body = template ? template.render_text(template.push_body.presence || template.in_app_body, user: user, context: context) : message
        link = template_link(template, NotificationConstants::Link::PAYMENT)

        notify(
          user_id: user.id,
          user_email: user.email,
          template_id: template&.id,
          title: title,
          message: message,
          push_title: push_title,
          push_body: push_body,
          link: link,
          data: { type: NotificationConstants::NotificationType::PAYMENT_SUCCESS, product_name: product.name, amount: product.display_price },
          send_socket: true,
          send_push: true,
          send_email: true,
          push_template_id: template&.push_template_id,
          email_template: template&.email_template_id.presence || "payment_purchase_confirmation",
          email_template_data: {
            user_name: user.name || user.username,
            product_name: product.name,
            amount: product.display_price,
            date: purchase.paid_at.strftime("%B %d, %Y")
          },
          **kwargs
        )
      end

      def subscription_created(user, product, subscription, **kwargs)
        template = template_for(NotificationConstants::NotificationType::SUBSCRIPTION_CREATED)
        context = {
          product_name: product.name,
          period: product.period_label,
          active_until: format_date(subscription.current_period_end)
        }

        title, message = with_user_locale(user) do
          [
            template ? template.render_text(template.in_app_title, user: user, context: context) : payment_message(MessageService::Payment::SUBSCRIPTION_CREATED_TITLE, product_name: product.name),
            template ? template.render_text(template.in_app_body, user: user, context: context) : payment_message(MessageService::Payment::SUBSCRIPTION_CREATED_BODY)
          ]
        end
        push_title = template ? template.render_text(template.push_title.presence || template.in_app_title, user: user, context: context) : title
        push_body = template ? template.render_text(template.push_body.presence || template.in_app_body, user: user, context: context) : message
        link = template_link(template, NotificationConstants::Link::PAYMENT)

        notify(
          user_id: user.id,
          user_email: user.email,
          template_id: template&.id,
          title: title,
          message: message,
          push_title: push_title,
          push_body: push_body,
          link: link,
          data: { type: NotificationConstants::NotificationType::SUBSCRIPTION_CREATED, product_name: product.name, active_until: subscription.current_period_end },
          send_socket: true,
          send_push: true,
          send_email: true,
          push_template_id: template&.push_template_id,
          email_template: template&.email_template_id.presence || "payment_subscription_confirmation",
          email_template_data: {
            user_name: user.name || user.username,
            product_name: product.name,
            current_period_start: format_date(subscription.current_period_start),
            current_period_end: format_date(subscription.current_period_end),
            period: product.period_label
          },
          **kwargs
        )
      end

      def subscription_canceled(user, product, subscription, **kwargs)
        active_until = subscription.current_period_end
        template = template_for(NotificationConstants::NotificationType::SUBSCRIPTION_CANCELED)
        context = {
          product_name: product.name,
          active_until: active_until ? TimeService.parse_utc(active_until)&.strftime("%B %d, %Y") : nil
        }

        title, message, canceled_on, valid_until = with_user_locale(user) do
          [
            template ? template.render_text(template.in_app_title, user: user, context: context) : payment_message(MessageService::Payment::SUBSCRIPTION_CANCELED_TITLE),
            template ? template.render_text(template.in_app_body, user: user, context: context) : subscription_canceled_message(product, active_until),
            subscription.canceled_at ? format_date(subscription.canceled_at) : payment_message(MessageService::Payment::TODAY),
            active_until ? TimeService.parse_utc(active_until)&.strftime("%B %d, %Y") : payment_message(MessageService::Payment::END_OF_PERIOD)
          ]
        end
        push_title = template ? template.render_text(template.push_title.presence || template.in_app_title, user: user, context: context) : title
        push_body = template ? template.render_text(template.push_body.presence || template.in_app_body, user: user, context: context) : message
        link = template_link(template, NotificationConstants::Link::PAYMENT)

        notify(
          user_id: user.id,
          user_email: user.email,
          template_id: template&.id,
          title: title,
          message: message,
          push_title: push_title,
          push_body: push_body,
          link: link,
          data: {
            type: NotificationConstants::NotificationType::SUBSCRIPTION_CANCELED,
            product_name: product.name,
            active_until: active_until ? TimeService.iso8601(active_until) : nil
          },
          send_socket: true,
          send_push: true,
          send_email: true,
          push_template_id: template&.push_template_id,
          email_template: template&.email_template_id.presence || "payment_subscription_canceled",
          email_template_data: {
            user_name: user.name || user.username,
            product_name: product.name,
            canceled_on: canceled_on,
            valid_until: valid_until
          },
          **kwargs
        )
      end

      def subscription_resumed(user, product, subscription, **kwargs)
        template = template_for(NotificationConstants::NotificationType::SUBSCRIPTION_RESUMED)
        context = { product_name: product.name }

        title, message = with_user_locale(user) do
          [
            template ? template.render_text(template.in_app_title, user: user, context: context) : payment_message(MessageService::Payment::SUBSCRIPTION_RESUMED_TITLE),
            template ? template.render_text(template.in_app_body, user: user, context: context) : payment_message(MessageService::Payment::SUBSCRIPTION_RESUMED_BODY, product_name: product.name)
          ]
        end
        push_title = template ? template.render_text(template.push_title.presence || template.in_app_title, user: user, context: context) : title
        push_body = template ? template.render_text(template.push_body.presence || template.in_app_body, user: user, context: context) : message
        link = template_link(template, NotificationConstants::Link::PAYMENT)

        notify(
          user_id: user.id,
          user_email: user.email,
          template_id: template&.id,
          title: title,
          message: message,
          push_title: push_title,
          push_body: push_body,
          link: link,
          data: { type: NotificationConstants::NotificationType::SUBSCRIPTION_RESUMED, product_name: product.name },
          send_socket: true,
          send_push: true,
          send_email: true,
          push_template_id: template&.push_template_id,
          email_template: template&.email_template_id.presence || "payment_subscription_resumed",
          email_template_data: {
            user_name: user.name || user.username,
            product_name: product.name,
            current_period_end: format_date(subscription.current_period_end)
          },
          **kwargs
        )
      end

      def payment_failed(user, product, subscription = nil, **kwargs)
        due_date = subscription&.current_period_end ? format_date(subscription.current_period_end) : nil
        template = template_for(NotificationConstants::NotificationType::PAYMENT_FAILED)
        context = {
          product_name: product.name,
          amount: product.display_price,
          due_date: due_date
        }

        title, message = with_user_locale(user) do
          [
            template ? template.render_text(template.in_app_title, user: user, context: context) : payment_message(MessageService::Payment::PAYMENT_FAILED_TITLE),
            template ? template.render_text(template.in_app_body, user: user, context: context) : payment_message(MessageService::Payment::PAYMENT_FAILED_BODY, product_name: product.name, amount: product.display_price)
          ]
        end
        push_title = template ? template.render_text(template.push_title.presence || template.in_app_title, user: user, context: context) : title
        push_body = template ? template.render_text(template.push_body.presence || template.in_app_body, user: user, context: context) : message
        link = template_link(template, NotificationConstants::Link::PAYMENT)

        notify(
          user_id: user.id,
          user_email: user.email,
          template_id: template&.id,
          title: title,
          message: message,
          push_title: push_title,
          push_body: push_body,
          link: link,
          data: { type: NotificationConstants::NotificationType::PAYMENT_FAILED, product_name: product.name, amount: product.display_price },
          send_socket: true,
          send_push: true,
          send_email: true,
          push_template_id: template&.push_template_id,
          email_template: template&.email_template_id.presence || "payment_failed",
          email_template_data: {
            user_name: user.name || user.username,
            product_name: product.name,
            due_date: due_date
          },
          **kwargs
        )
      end

      # ===== AUTH NOTIFICATIONS =====

      def welcome(user, **kwargs)
        user = user.is_a?(User) ? user : User.find_by(id: user)
        user_name = user&.name.presence || user&.username.presence || "User"
        template = template_for(NotificationConstants::NotificationType::WELCOME)
        context = { user_name: user_name }

        title, message = with_user_locale(user) do
          [
            template ? template.render_text(template.in_app_title, user: user, context: context) : notification_message(MessageService::Notification::WELCOME_TITLE),
            template ? template.render_text(template.in_app_body, user: user, context: context) : notification_message(MessageService::Notification::WELCOME_BODY, name: user_name)
          ]
        end
        push_title = template ? template.render_text(template.push_title.presence || template.in_app_title, user: user, context: context) : title
        push_body = template ? template.render_text(template.push_body.presence || template.in_app_body, user: user, context: context) : message
        link = template_link(template, NotificationConstants::Link::HOME)

        notify(
          user_id: user&.id,
          user_email: user&.email,
          template_id: template&.id,
          title: title,
          message: message,
          push_title: push_title,
          push_body: push_body,
          link: link,
          data: { type: NotificationConstants::NotificationType::WELCOME, user_name: user_name },
          send_push: true,
          send_socket: true,
          send_email: false,
          push_template_id: template&.push_template_id,
          email_template: template&.email_template_id.presence || "welcome",
          email_template_data: {
            user_name: user_name
          },
          **kwargs
        )
      end

      def sign_in_alert(user, **kwargs)
        user = user.is_a?(User) ? user : User.find_by(id: user)
        user_name = user&.name.presence || user&.username.presence || "User"
        time_str = Time.current.strftime("%B %d, %Y %H:%M UTC")
        template = template_for(NotificationConstants::NotificationType::SIGN_IN_ALERT)
        context = { user_name: user_name, time: time_str }

        title, message = with_user_locale(user) do
          [
            template ? template.render_text(template.in_app_title, user: user, context: context) : notification_message(MessageService::Notification::SIGN_IN_ALERT_TITLE),
            template ? template.render_text(template.in_app_body, user: user, context: context) : notification_message(MessageService::Notification::SIGN_IN_ALERT_BODY, name: user_name)
          ]
        end
        push_title = template ? template.render_text(template.push_title.presence || template.in_app_title, user: user, context: context) : title
        push_body = template ? template.render_text(template.push_body.presence || template.in_app_body, user: user, context: context) : message
        link = template_link(template, NotificationConstants::Link::PROFILE)

        notify(
          user_id: user&.id,
          user_email: user&.email,
          template_id: template&.id,
          title: title,
          message: message,
          push_title: push_title,
          push_body: push_body,
          link: link,
          data: { type: NotificationConstants::NotificationType::SIGN_IN_ALERT, time: Time.current.iso8601, user_name: user_name },
          send_push: true,
          send_socket: true,
          send_email: false,
          push_template_id: template&.push_template_id,
          email_template: template&.email_template_id.presence || "sign_in_alert",
          email_template_data: {
            user_name: user_name,
            time: time_str
          },
          **kwargs
        )
      end

      def iam_updated(user)
        title, body = with_user_locale(user) do
          [
            notification_message(MessageService::Notification::IAM_UPDATED_TITLE),
            notification_message(MessageService::Notification::IAM_UPDATED_BODY)
          ]
        end
        notify(
          user_id: user.id,
          title: title,
          message: body,
          data: { type: NotificationConstants::NotificationType::IAM_UPDATED },
          send_socket: true
        )
      end

      def ai_model_deprecated(user, profile:, provider:, deprecated_model:, replacement_model:, raw_error: nil)
        title = notification_message(MessageService::Notification::AI_MODEL_DEPRECATED_TITLE)
        body = if replacement_model.present?
          notification_message(
            MessageService::Notification::AI_MODEL_DEPRECATED_MIGRATED_BODY,
            provider: provider.to_s.upcase,
            deprecated_model: deprecated_model,
            profile: profile.key,
            replacement_model: replacement_model
          )
        else
          notification_message(
            MessageService::Notification::AI_MODEL_DEPRECATED_NO_FALLBACK_BODY,
            provider: provider.to_s.upcase,
            deprecated_model: deprecated_model,
            profile: profile.key
          )
        end

        notify(
          user_id: user.id,
          user_email: user.email,
          title: title,
          message: body,
          push_title: title,
          push_body: body,
          link: NotificationConstants::Link::ADMIN_AI_PROFILES,
          clients: NotificationConstants::Client::DEFAULT,
          data: {
            type: NotificationConstants::NotificationType::AI_MODEL_DEPRECATED,
            provider: provider,
            deprecated_model: deprecated_model,
            replacement_model: replacement_model,
            profile_key: profile.key,
            raw_error: raw_error&.to_s&.truncate(240)
          }.compact,
          send_socket: true,
          send_push: true,
          send_email: true
        )
      end

      def recording_failure_alert(user:, stage:, reason:, atom: nil, recording: nil, status_code: nil, file_size_bytes: nil, notify_user: true)
        return if user.nil?

        target_id = recording&.id || atom&.id || user.id
        cache_key = "recording:failure_alert:#{stage}:#{target_id}"
        return unless Rails.cache.write(cache_key, true, expires_in: 15.minutes, unless_exist: true)

        title = atom&.title.presence || recording&.title.presence || "Recording"
        clean_reason = reason.to_s.strip.truncate(180).presence || "unknown error"
        is_upload = stage.to_s == "upload"
        event_type = is_upload ? NotificationConstants::NotificationType::RECORDING_UPLOAD_FAILED : NotificationConstants::NotificationType::RECORDING_PROCESSING_FAILED

        details_parts = [ clean_reason ]
        details_parts << "HTTP #{status_code}" if status_code.present?
        details_parts << "#{(file_size_bytes.to_f / 1.megabyte).round(1)} MB" if file_size_bytes.to_i.positive?
        details = details_parts.join(" | ")

        payload_data = {
          type: event_type,
          stage: stage.to_s,
          atom_id: atom&.id,
          recording_id: recording&.id,
          status_code: status_code,
          file_size_bytes: file_size_bytes,
          reason: clean_reason
        }.compact

        if notify_user
          user_title, user_body = with_user_locale(user, locale: atom&.metadata&.locale) do
            [
              notification_message(
                is_upload ? MessageService::Notification::RECORDING_UPLOAD_FAILED_USER_TITLE : MessageService::Notification::RECORDING_PROCESSING_FAILED_USER_TITLE
              ),
              notification_message(
                is_upload ? MessageService::Notification::RECORDING_UPLOAD_FAILED_USER_BODY : MessageService::Notification::RECORDING_PROCESSING_FAILED_USER_BODY,
                title: title,
                reason: clean_reason
              )
            ]
          end
          notify(
            user_id: user.id,
            user_email: user.email,
            title: user_title,
            message: user_body,
            push_title: user_title,
            push_body: user_body,
            link: atom.present? ? "/atoms/#{atom.id}" : NotificationConstants::Link::HOME,
            clients: NotificationConstants::Client::DEFAULT,
            data: payload_data,
            send_socket: true,
            send_push: true,
            send_email: false
          )
        end

        admin_title = notification_message(
          MessageService::Notification::RECORDING_FAILURE_ADMIN_TITLE,
          stage: stage.to_s,
          user_email: user.email
        )
        admin_body = notification_message(
          MessageService::Notification::RECORDING_FAILURE_ADMIN_BODY,
          user_email: user.email,
          stage: stage.to_s,
          title: title,
          details: details
        )
        admin_link = if atom.present?
          "#{NotificationConstants::Link::ADMIN_ATOMS}/#{atom.id}"
        elsif recording.present?
          "#{NotificationConstants::Link::ADMIN_RECORDINGS}/#{recording.id}"
        else
          NotificationConstants::Link::ADMIN_RECORDINGS
        end

        super_admins = User.kept.joins(:roles).where(iam_roles: { name: IamConstants::Role::SUPER_ADMIN }).distinct
        super_admins.find_each do |admin|
          notify(
            user_id: admin.id,
            user_email: admin.email,
            title: admin_title,
            message: admin_body,
            push_title: admin_title,
            push_body: admin_body,
            link: admin_link,
            clients: NotificationConstants::Client::DEFAULT,
            data: payload_data.merge(owner_email: user.email),
            send_socket: true,
            send_push: true,
            send_email: false
          )
        end

        if AppConfig::DISCORD_WEBHOOK_URL.present?
          enqueue(:discord) do
            {
              title: admin_title,
              description: admin_body,
              url: "#{AppConfig::CLIENT_BASE_URL}#{admin_link}",
              fields: [
                { name: "User", value: user.email, inline: true },
                { name: "Stage", value: stage.to_s, inline: true },
                { name: "Recording", value: title, inline: true },
                { name: "Details", value: details, inline: false }
              ]
            }
          end
        end
      rescue StandardError => error
        Rails.logger.warn("#{LOG_PREFIX} recording_failure_alert failed: #{error.message}")
      end

      def client_error_alert(client_log)
        return if client_log.blank? || AppConfig::DISCORD_WEBHOOK_URL.blank?

        severity = client_log.severity.to_s
        return unless [ LogConstants::Severity::ERROR, LogConstants::Severity::CRITICAL ].include?(severity)

        raw_version =
          if client_log.respond_to?(:metadata) && client_log.metadata.respond_to?(:app_version)
            client_log.metadata.app_version
          elsif client_log.respond_to?(:context)
            client_log.context&.dig("app_version")
          end
        app_version = raw_version.presence || client_log.version&.version_number.presence || "N/A"

        platform = client_log.platform.to_s.presence || "unknown"
        environment = client_log.environment.to_s.presence || Rails.env
        route = [ client_log.method.presence, client_log.url.presence ].compact.join(" ").presence || "N/A"
        os_info = [ client_log.os.presence, client_log.os_version.presence ].compact.join(" ").presence || "N/A"
        device_info = client_log.device.presence || client_log.browser.presence || "N/A"
        reporter = client_log.user&.email.presence || "Anonymous"
        trace_lines = Array(client_log.stack_trace).first(8).join("\n").strip
        description = +"**Message:** #{client_log.message.to_s.truncate(400)}"
        description << "\n```text\n#{trace_lines.truncate(900)}\n```" if trace_lines.present?

        color = severity == LogConstants::Severity::CRITICAL ? 0xDC2626 : 0xEF4444
        admin_path = "/admin/logs/#{client_log.id}"

        enqueue(:discord) do
          {
            title: "[Client #{severity.upcase}] #{platform} (#{environment}) - #{client_log.message.to_s.truncate(100)}",
            description: description,
            url: "#{AppConfig::CLIENT_BASE_URL}#{admin_path}",
            color: color,
            fields: [
              { name: "Platform", value: platform, inline: true },
              { name: "Environment", value: environment, inline: true },
              { name: "App Version", value: app_version.to_s, inline: true },
              { name: "OS", value: os_info, inline: true },
              { name: "Device / Browser", value: device_info, inline: true },
              { name: "User", value: reporter, inline: true },
              { name: "Trigger / Route", value: route, inline: false }
            ]
          }
        end
      rescue StandardError => error
        Rails.logger.warn("#{LOG_PREFIX} client_error_alert failed: #{error.message}")
      end

      # ===== EMAIL ONLY =====

      def confirmation_email(email:, code:, **kwargs)
        enqueue(:email) do
          {
            to: email,
            template_id: "email_confirmation",
            template_data: {
              code: code,
              email: email
            }
          }
        end
      end

      def password_reset_email(email:, token:, **kwargs)
        enqueue(:email) do
          {
            to: email,
            template_id: "password_reset",
            template_data: {
              token: token,
              email: email,
              reset_url: "#{AppConfig::CLIENT_BASE_URL}#{AuthConstants::ClientRoutes::PASSWORD_RESET}?reset_password_token=#{token}"
            }
          }
        end
      end

      def email(email:, subject:, body:, **kwargs)
        enqueue(:email) do
          { to: email, subject: subject, body: body }
        end
      end

      private

      def pending_proposed_reminders(atom)
        Array(atom.metadata&.reminders).select do |item|
          next false unless item.is_a?(Hash)
          next false if item[AtomConstants::ReminderKey::TITLE].to_s.strip.blank?

          Atom::Metadata.reminder_status_for(item) == AtomConstants::ReminderStatus::PROPOSED
        end
      end

      def atom_source_keys(atom)
        case atom&.source
        when AtomConstants::Source::MEETING
          [ MessageService::Notification::ATOM_SOURCE_MEETING, MessageService::Notification::ATOM_DEFAULT_TITLE_MEETING ]
        when AtomConstants::Source::ASSET
          [ MessageService::Notification::ATOM_SOURCE_ASSET, MessageService::Notification::ATOM_DEFAULT_TITLE_ASSET ]
        else
          [ MessageService::Notification::ATOM_SOURCE_NOTE, MessageService::Notification::ATOM_DEFAULT_TITLE_NOTE ]
        end
      end

      def build_atom_ready_copy(label:, title:, proposed:)
        count = proposed.size
        if count.zero?
          return [
            notification_message(MessageService::Notification::ATOM_READY_TITLE, label: label),
            notification_message(MessageService::Notification::ATOM_READY_BODY, title: title)
          ]
        end

        if count == 1
          first_title = proposed.first[AtomConstants::ReminderKey::TITLE].to_s.strip.truncate(60)
          return [
            notification_message(MessageService::Notification::ATOM_READY_ONE_REMINDER_TITLE, label: label),
            notification_message(
              MessageService::Notification::ATOM_READY_ONE_REMINDER_BODY,
              title: title,
              reminder_title: first_title
            )
          ]
        end

        [
          notification_message(MessageService::Notification::ATOM_READY_MANY_REMINDERS_TITLE, label: label, count: count),
          notification_message(MessageService::Notification::ATOM_READY_MANY_REMINDERS_BODY, title: title, count: count)
        ]
      end

      def notification_clients(clients, link)
        explicit = Array(clients).map(&:to_s).reject(&:blank?).uniq
        return explicit if explicit.any?
        return NotificationConstants::Client::ADMIN_PORTAL if link.to_s.start_with?(NotificationConstants::Link::ADMIN_PREFIX)

        NotificationConstants::Client::DEFAULT
      end

      def template_for(event)
        return nil unless defined?(Notification)

        Notification.find_by(event: event)
      rescue ActiveRecord::StatementInvalid
        nil
      end

      def template_link(template, fallback)
        return fallback unless template&.link.present?
        return template.link if template.link.in?(NotificationConstants::Link::TEMPLATE_LINKS)
        return template.link if template.link.start_with?(NotificationConstants::Link::HTTPS_PREFIX)

        fallback
      end

      def format_date(time)
        time&.strftime("%B %d, %Y")
      end

      def notification_message(key, **options)
        MessageService::Notification.t(key, **options)
      end

      def payment_message(key, **options)
        MessageService::Payment.t(key, **options)
      end

      def subscription_canceled_message(product, active_until)
        key = if active_until.present?
          MessageService::Payment::SUBSCRIPTION_CANCELED_BODY_WITH_DATE
        else
          MessageService::Payment::SUBSCRIPTION_CANCELED_BODY
        end

        payment_message(
          key,
          product_name: product.name,
          active_until: active_until ? TimeService.parse_utc(active_until)&.strftime("%B %d, %Y") : nil
        )
      end

      def enqueue(channel, operation: nil)
        NotificationService::OperationTracker.transition(
          operation: operation,
          status: NotificationConstants::OperationStatus::QUEUED
        ) if operation

        arguments = {
          channel: channel,
          payload: yield
        }
        arguments[:operation] = operation if operation
        Notification::DeliverJob.perform_later(**arguments)

        true
      rescue StandardError => error
        Rails.error.report(error)
        Rails.logger.error(
          "#{LOG_PREFIX} Could not enqueue #{channel} delivery: " \
          "#{error.class}: #{error.message}"
        )

        false
      end
    end
  end
end
