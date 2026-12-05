Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Health status on /up that includes a Redis write check.
  get "up" => "health#show", as: :rails_health_check

  # Public status page with deep checks of every critical path (also /status.json).
  get "status" => "status#show", as: :status_page
  get "status/checks" => "status#checks", as: :status_checks

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Defines the root path route ("/")
  root "rooms#index"

  # Room routes for nullroom P2P messaging
  # No :index: GET /rooms would duplicate the landing page served at root.
  resources :rooms, only: [ :create, :show ]

  # Zero-knowledge handshake (ephemeral code-based room sharing)
  post "handshakes/:id", to: "handshakes#create"
  get  "handshakes/:id", to: "handshakes#show"

  # Anonymous blind token donation receipt flows (Monero + blind signatures)
  post "blind_tokens/session" => "blind_tokens#create_payment_session"
  post "blind_tokens/status" => "blind_tokens#status"
  post "blind_tokens/sign" => "blind_tokens#sign"
  post "blind_tokens/verify" => "blind_tokens#verify"
  get "blind_tokens/public_key" => "blind_tokens#public_key"
  get "blind_tokens/qr" => "blind_tokens#qr"

  # Static pages
  get "privacy" => "pages#privacy", as: :privacy_page
  get "faq" => "pages#faq", as: :faq_page
  get "about" => "pages#about", as: :about_page
  get "use-cases" => "pages#use_cases", as: :use_cases_page
  get "cli" => "pages#cli", as: :cli_page

  # Long-form articles
  get "learn" => "articles#index", as: :articles
  get "learn/:slug" => "articles#show", as: :article

  # ActionCable mount point for WebSocket connections
  mount ActionCable.server => "/cable"
end
