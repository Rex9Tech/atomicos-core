# config/routes.rb
Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # The core is an API - opening its domain in a browser lands on the web app.
  root to: redirect(
    ENV.fetch("RAILS_CLIENT_BASE_URL", "https://atomicos-web.khantsithu.tech"),
    status: 302
  )

  # Default Action Cable mounts the WebSocket server at /cable
  mount ActionCable.server => "/cable"

  # ===== HEALTH CHECK =====
  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up", to: "rails/health#show", as: :rails_health_check
  # get "up" => "rails/health#show", as: :rails_health_check

  # ===== API DOCS - RSWAG (Admin HTTP Basic Auth Protected) =====
  mount Rack::Auth::Basic.new(Rswag::Ui::Engine, "Admin Area") { |u, p|
    AdminAuthService.authenticate(username: u, password: p).present?
  } => "/admin/api-docs"

  mount Rack::Auth::Basic.new(Rswag::Api::Engine, "Admin Area") { |u, p|
    AdminAuthService.authenticate(username: u, password: p).present?
  } => "/admin/api-docs"

  # ===== RAILS PULSE PERFORMANCE =====
  mount RailsPulse::Engine => "/admin/pulse"

  # ===== RED - RAILS ERROR DASHBOARD =====
  mount RailsErrorDashboard::Engine => "admin/red" # or /error_dashboard

  # ===== SOLID STACK =====
  mount SolidWebUi::Queue::Engine => "/admin/queue"
  mount SolidWebUi::Cache::Engine => "/admin/cache"
  mount SolidWebUi::Cable::Engine => "/admin/cable"

  # ============================================================
  # ADMINISTRATE
  # ============================================================
  # Separate from the versioned application API.
  # Administrate is intended for Super Admin access.
  namespace :admin do
    resources :users, only: %i[index show new create edit update destroy]
    resources :assets, only: %i[index show new create edit update destroy]
    resources :accesses, only: %i[index show new create edit update destroy]
    resources :feedbacks, only: %i[index show new create edit update destroy]
    resources :settings, only: %i[index show edit update]
    namespace :client do
      resources :logs, only: %i[index show new create edit update destroy]
      resources :versions, only: %i[index show new create edit update destroy]
      resources :user_versions, only: %i[index show]
    end

    namespace :iam do
      resources :permissions, only: %i[index show new create edit update destroy]
      resources :roles, only: %i[index show new create edit update destroy]
      resources :user_roles, only: %i[index show new create edit update destroy]
      resources :role_permissions, only: %i[index show new create edit update destroy]
    end

    namespace :payment do
      resources :products, only: %i[index show new create edit update destroy]
      resources :subscriptions, only: %i[index show new create edit update destroy]
      resources :purchases, only: %i[index show new create edit update destroy]
      resources :coupons, only: %i[index show new create edit update destroy]
      resources :user_coupons, only: %i[index show new create edit update destroy]
      resources :webhook_events, only: %i[index show]
    end

    # Credit ledger (grants/spends) - usage by source (chat, meeting_summary, …)
    resources :credit_transactions, only: %i[index show]

    namespace :chat do
      resources :rooms, only: %i[index show new create edit update destroy]
      resources :messages, only: %i[index show new create edit update destroy]
    end

    namespace :ai do
      resources :profiles, only: %i[index show new create edit update destroy]
      resources :runs, only: %i[index show destroy]
      resources :prices, only: %i[index show new create edit update destroy] do
        collection do
          post :sync
        end
      end
    end

    resources :notifications, only: %i[index show new create edit update destroy]
    resources :user_notifications, only: %i[index show new create edit update destroy]

    # AtomicOS domain consoles (full super_admin CRUD + inspection)
    resources :atoms, only: %i[index show new create edit update destroy]
    resources :categories, only: %i[index show new create edit update destroy]
    resources :contacts, only: %i[index show new create edit update destroy]
    resources :atom_contacts, only: %i[index show new create edit update destroy]
    resources :recordings, only: %i[index show new create edit update destroy]
    namespace :recording do
      resources :transcripts, only: %i[index show new create edit update destroy]
    end

    root to: "users#index"
  end

  # ===== AUTH (Devise) =====
  devise_for :users,
    path: "",
    path_names: {
      sign_in: "signin",
      sign_out: "signout",
      registration: "signup"
    },
    controllers: {
      sessions: "auth/sessions",
      registrations: "auth/registrations",
      confirmations: "auth/confirmations",
      passwords: "auth/passwords"
    }

  devise_scope :user do
    get "peek", to: "auth/sessions#peek_user"

    post "signin/google", to: "auth/sessions#google_sign_in"
    post "signin/google/complete", to: "auth/sessions#google_sign_in_complete"
    post "signin/token", to: "auth/sessions#token_sign_in"

    post "confirmation/send_code", to: "auth/confirmations#send_code"
    post "confirmation/confirm_code", to: "auth/confirmations#confirm_code"

    post "password/forgot", to: "auth/passwords#create"
    put "password/reset", to: "auth/passwords#update"
  end

  # ===== WEBHOOKS =====
  post "webhooks/stripe", to: "webhooks/stripe#create"
  post "webhooks/myanmyanpay", to: "webhooks/myanmyanpay#create"

  # ============================================================
  # API V1 - All API routes should be API-only (no new/edit)
  # ============================================================
  namespace :v1 do
    namespace :client do
      resources :logs, only: [ :create, :index, :show, :destroy ] do
        member do
          put :update_resolve, path: "resolve"
          put :update_unresolve, path: "unresolve"
          post :discard
          post :undiscard
        end
      end
      get "versions/current", to: "versions#read_current"
      post "versions/user-version", to: "user_versions#create_install"
    end

    # ===== USERS =====
    scope :users, controller: :users do
      get :current, action: :read_current_user
      put :current, action: :update_current_user
      delete :current, action: :discard_current_user
    end

    # ===== ADMIN API =====
    # React Admin Dashboard.
    # Requires admin role (with `_admin` suffix) + resource permissions.
    namespace :admin do
      scope "/assets/uploads", controller: :asset_uploads do
        post :init, action: :create_init
        post ":id/parts", action: :create_parts
        post ":id/complete", action: :create_complete
        delete ":id", action: :destroy
      end

      # API-only: no new/edit needed
      resources :assets, only: %i[index show update destroy] do
        collection do
          post :create_upload, path: "upload"
          get :read_storage_stats, path: "storage_stats"
          delete :destroy_bin, path: "bin"
          post :discard_batch
          post :undiscard_batch
          post :destroy_batch
        end
        member do
          post :discard
          post :undiscard
          post :update_compress, path: "compress"
          get :read_download, path: "download"
          post :update_thumbnail_regenerate, path: "thumbnail/regenerate"
          post :update_thumbnail_upload, path: "thumbnail/upload"
          post :update_subtitle_upload, path: "subtitle/upload"
        end
      end

      resources :users, only: %i[index show create update] do
        collection do
        end

        member do
          post :discard
          post :undiscard
        end
      end

      namespace :iam do
        resources :permissions, only: %i[index show create update destroy] do
          member do
            post :discard
            post :undiscard
          end
        end
        resources :roles, only: %i[index show create update destroy] do
          member do
            post :discard
            post :undiscard
          end
          resources :users, only: %i[index create destroy], param: :user_id, controller: "user_roles"
        end

        resources :users, only: [] do
          resources :roles, only: %i[index create destroy], param: :role_id, controller: "user_roles"
        end
      end

      namespace :chat do
        resources :rooms, only: %i[index show update destroy] do
          member do
            post :discard
            post :undiscard
          end
        end
        resources :messages, only: %i[index show update destroy] do
          member do
            post :discard
            post :undiscard
          end
        end
      end

      namespace :ai do
        resources :profiles, only: %i[index show create update destroy] do
          collection do
            get :read_config, path: "config"
            post :update_sync_prices, path: "sync_prices"
          end
        end
        resources :prices, only: %i[index show create update destroy] do
          collection do
            post :update_sync, path: "sync"
          end
          member do
            post :discard
            post :undiscard
          end
        end
        resources :runs, only: %i[index show]
      end

      namespace :payment do
        resources :products, only: %i[index show create update] do
          collection do
          end

          member do
            post :discard
            post :undiscard
          end
        end

        resources :purchases, only: %i[index show]
        resources :subscriptions, only: %i[index show]

        resources :coupons, only: %i[index show create update destroy] do
          collection do
            post :create_batch, path: "batch"
            delete :destroy_bin, path: "bin"
            post :discard_batch
            post :undiscard_batch
            post :destroy_batch
          end

          member do
            post :discard
            post :undiscard
            get :read_redemptions, path: "redemptions"
          end
        end

        resources :user_coupons, only: %i[index show]

        # Credit ledger + usage reporting (chat, meeting summaries, grants, purchases)
        resources :credits, only: %i[index] do
          collection do
            get :summary
          end
        end
      end

      resources :settings, only: %i[index show update] do
        collection do
          post :update_sync, path: "sync"
        end

        member do
          post :update_reset, path: "reset"
        end
      end

      resources :notifications do
        collection do
          post :dispatch, action: :create_dispatch
        end
        member do
          post :undiscard
        end
      end

      resources :user_notifications, only: %i[index show destroy] do
        collection do
          delete :destroy_bin, path: "bin"
          post :discard_batch
          post :undiscard_batch
          post :destroy_batch
        end
        member do
          post :discard
          post :undiscard
        end
      end

      resources :accesses, only: %i[index show create update destroy]

      resources :feedbacks, only: %i[index show update destroy]

      namespace :client do
        resources :versions, only: %i[index show create update] do
          collection do
            get "user_versions", to: "user_versions#index"
          end

          member do
            get :read_user_versions, path: "user_versions"
            post :discard
            post :undiscard
          end
        end
      end

      get "analytics/overview", to: "analytics#read_overview"

      resources :atoms, only: %i[index show create update destroy] do
        member do
          post :discard
          post :undiscard
        end
      end

      resources :recordings, only: %i[index show update destroy] do
        member do
          post :discard
          post :undiscard
          post :reprocess, action: :update_reprocess
        end
      end

      resources :categories, only: %i[index show create update destroy] do
        member do
          post :discard
          post :undiscard
        end
      end

      resources :contacts, only: %i[index show create update destroy] do
        member do
          post :discard
          post :undiscard
        end
      end

      resources :atom_contacts, only: %i[index show create update destroy] do
        member do
          post :discard
          post :undiscard
        end
      end
    end

    # ===== NOTIFICATIONS (User In-App) =====
    resources :notifications, only: %i[index destroy] do
      collection do
        get :read_unread_count, path: "unread_count"
        put :update_read_all, path: "read_all"
      end
      member do
        put :update_read, path: "read"
      end
    end

    # ===== PUBLIC APP SETTINGS & USER PREFERENCES =====
    get "settings/public", to: "settings#read_public"
    get "settings/preferences", to: "settings#read_preferences"
    put "settings/preferences", to: "settings#update_preferences"

    # ===== FEEDBACK =====
    resources :feedbacks, only: %i[create index show] do
      collection do
        get :featured
      end
    end

    # ===== IAM (Current User) =====
    namespace :iam do
      resources :permissions, only: [] do
        collection do
          get :read_current_permissions, path: "current"
        end
      end

      resources :roles, only: [] do
        collection do
          get :read_current_roles, path: "current"
        end
      end
    end

    # ===== ASSETS / MEDIA =====
    scope "/assets/uploads", controller: :asset_uploads do
      post :init, action: :create_init
      post ":id/parts", action: :create_parts
      post ":id/complete", action: :create_complete
      delete ":id", action: :destroy
    end

    resources :assets, only: %i[index show create update destroy] do
      collection do
        post :create_upload, path: "upload"
      end

      member do
        get :read_playback, path: "playback"
        get "subtitles/:subtitle_id", to: "assets#read_subtitle", as: :subtitle
      end
    end

    # Legacy upload path kept for already-installed mobile builds, which POST
    # to /v1/media/upload (ServerRoutes.uploadAsset). Canonical path going
    # forward is /v1/assets/upload; both must stay served or background
    # uploads (recordings audio, attachments) 404 on the device.
    post "media/upload", to: "assets#create_upload"

    # ===== PAYMENTS - CLIENT =====
    namespace :payment do
      resources :products, only: %i[index show]

      resources :subscriptions, only: %i[index show destroy] do
        member do
          post :create_cancel, path: "cancel"
          post :create_resume, path: "resume"
        end
      end

      resources :purchases, only: %i[index show] do
        collection do
          get :read_recent, path: "recent"
        end
      end

      post "session", to: "payments#create"
      get "session/:session_id", to: "payments#read_status"
      get "mmpay/session/:order_id", to: "payments#mmpay_status"
      post "verify", to: "payments#create_verify"
      post "coupons/validate", to: "coupons#validate_coupon"
    end

    # ===== ACCESSES =====
    resources :accesses, only: %i[index destroy] do
      collection do
        get :active, action: :read_active
        get :check, action: :read_check
      end
    end

    # ===== CHAT =====
    namespace :chat do
      resources :rooms, only: %i[index show create update destroy]
      resources :messages, only: %i[index show create update destroy] do
        collection do
          delete :destroy_all
        end
      end
    end

    # ===== AI (legacy mobile surface - bridges to the chat stack) =====
    scope "ai", controller: "ai" do
      post "chat", action: :create_chat
      post "voice-command", action: :create_voice_command
      get "history", action: :read_history
      get "presets", action: :read_presets
      delete "clear", action: :destroy_clear
      put "rename", action: :update_rename
      get "rooms", action: :read_rooms
      post "rooms", action: :create_room
      delete "rooms/:id", action: :destroy_room
      post "summarize", action: :create_summarize
      post "translate", action: :create_translate
      post "analyze", action: :create_analyze
      post "decisions", action: :create_decisions
      post "tasks", action: :create_tasks
      post "report", action: :create_report
    end

    # ===== SPEECH =====
    post "speech/tts", to: "speech#create_tts"
    post "speech/stt", to: "speech#create_stt"

    # ===== ATOMS =====
    get "shared-atoms/:token/preview", to: "shared_atoms#read_preview"
    get "shared-atoms/:token/og-image.png", to: "shared_atoms#read_og_image"
    get "shared-atoms/:token", to: "shared_atoms#show"
    resources :atoms do
      collection do
        get :read_recap, path: "recap"
        get :read_reminders, path: "reminders"
        post :create_prep_brief, path: "prep-brief"
        post :create_from_note, path: "from-note"
        post :create_from_url, path: "from-url"
        post :create_from_asset, path: "from-asset"
        post :create_from_share, path: "from-share"
      end
      member do
        get :read_assets, path: "assets"
        post :create_asset, path: "assets"
        delete "assets/:asset_id", to: "atoms#destroy_asset"
        get :read_speaker_suggestions, path: "speaker-suggestions"
        post :update_assign_speaker, path: "speakers/assign"
        put "reminders/confirm", to: "atoms#update_confirm_reminders"
        put "reminders/:reminder_id", to: "atoms#update_reminder"
        post :create_follow_up_draft, path: "follow-up-draft"
        post :create_share, path: "share"
        delete :destroy_share, path: "share"
      end
    end

    # ===== CATEGORIES (personal taxonomy; every user manages their own) =====
    resources :categories, only: %i[index create update destroy]

    # ===== RECORDINGS =====
    resources :recordings, only: %i[create show update] do
      member do
        post :create_transcript, path: "transcripts"
        post :create_segment, path: "segments"
        post :create_finish, path: "finish"
        post :create_reprocess, path: "reprocess"
        post :create_upload_failed, path: "upload-failed"
      end
    end
  end
end
