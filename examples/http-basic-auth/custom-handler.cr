require "kemal"
require "kemal-basic-auth"

# Create a custom authentication handler by inheriting from Kemal::BasicAuth::Handler
class CustomAuthHandler < Kemal::BasicAuth::Handler
  # Override the call method to add your own logic around the authentication
  def call(context)
    # Keep the protected pages out of browser and proxy caches
    context.response.headers["Cache-Control"] = "no-store"

    # Call the parent class's authentication logic
    # This will prompt for username/password and validate credentials
    super
  end
end

# Credentials come from ENV, never source; refuse to start if unset or empty.
# Basic auth sends them in plain text: serve it over HTTPS only.
username = ENV["BASIC_AUTH_USER"]?.presence
password = ENV["BASIC_AUTH_PASSWORD"]?.presence
abort "Set BASIC_AUTH_USER and BASIC_AUTH_PASSWORD" unless username && password

# Protect /dashboard and /admin, their subpaths included, for every HTTP method.
# Do not use `only` with "/*" or "*" for this: the one of kemal-basic-auth knows
# neither, and protects the wrong paths or none at all.
use "/dashboard", CustomAuthHandler.new(username, password)
use "/admin", CustomAuthHandler.new(username, password)

get "/" do
  "This is shown to everyone."
end

get "/dashboard" do
  "This is shown if basic auth successful."
end

get "/admin/users" do
  "This is shown if basic auth successful."
end

# Start the Kemal web server
Kemal.run
