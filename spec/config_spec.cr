require "./spec_helper"

describe "Config" do
  it "sets default port to 3000" do
    Kemal::Config.new.port.should eq 3000
  end

  it "sets default environment to development" do
    Kemal::Config.new.env.should eq "development"
  end

  it "sets environment to production" do
    config = Kemal.config
    config.env = "production"
    config.env.should eq "production"
  end

  it "shows exceptions only in development unless told otherwise" do
    config = Kemal.config
    config.env = "development"
    config.show_exceptions?.should be_true

    config.env = "staging"
    config.show_exceptions?.should be_false

    config.show_exceptions = true
    config.show_exceptions?.should be_true

    config.env = "development"
    config.show_exceptions = false
    config.show_exceptions?.should be_false
  end

  it "sets default powered_by_header to false" do
    Kemal::Config.new.powered_by_header?.should be_false
  end

  it "applies the configured cache capacity to the application router" do
    router = Kemal::RouteHandler::INSTANCE
    router.add_route("GET", "/items/:id") { "item" }
    Kemal.config.max_route_cache_size = 2
    Kemal.config.setup
    3.times { |i| router.lookup_route("GET", "/items/#{i}") }
    router.cached_routes.size.should eq(2)

    Kemal::Config.new.max_route_cache_size = 5
    router.cached_routes.capacity.should eq(2)
    Kemal.config.max_route_cache_size = 0
    router.lookup_route("GET", "/items/1").params["id"].should eq("1")
    router.cached_routes.size.should eq(0)

    Kemal.config.clear
    router.cached_routes.capacity.should eq(Kemal::Config.new.max_route_cache_size)
  end

  it "sets host binding" do
    config = Kemal.config
    config.host_binding = "127.0.0.1"
    config.host_binding.should eq "127.0.0.1"
  end

  it "adds a custom handler" do
    config = Kemal.config
    config.add_handler CustomTestHandler.new
    Kemal.config.setup
    config.handlers.size.should eq(7)
  end

  it "toggles the shutdown message" do
    config = Kemal.config
    config.shutdown_message = false
    config.shutdown_message.should be_false
    config.shutdown_message = true
    config.shutdown_message.should be_true
  end

  it "waits up to 30 seconds for in-flight requests on shutdown by default" do
    Kemal::Config.new.shutdown_timeout.should eq 30.seconds
  end

  it "adds custom options" do
    config = Kemal.config
    ARGV.push("--test")
    ARGV.push("FOOBAR")
    test_option = nil

    config.extra_options do |parser|
      parser.on("--test TEST_OPTION", "Test an option") do |opt|
        test_option = opt
      end
    end
    Kemal::CLI.new ARGV
    test_option.should eq("FOOBAR")
  end

  it "gets the version from shards.yml" do
    Kemal::VERSION.should_not be("")
  end

  it "sets application name" do
    config = Kemal.config
    config.app_name.should eq "Kemal"
    config.app_name = "testapp"
    config.app_name.should eq "testapp"
  end
end
