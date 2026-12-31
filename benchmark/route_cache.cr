# crystal run --release benchmark/route_cache.cr -- 4
# Supply the number of workers on Crystal 1.21 or newer.
require "../src/kemal"

workers = ARGV.first?.try(&.to_i) || 1
raise "Expected 1 to 64 workers" unless (1..64).includes?(workers)
{% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 %}
  contexts = Array.new(workers) { |i| Fiber::ExecutionContext::Concurrent.new("worker-#{i}") }
{% else %}
  raise "Multiple workers require Crystal 1.21+" unless workers == 1
{% end %}

router = Kemal::RouteHandler.new
router.add_route("GET", "/health") { "OK" }
router.add_route("GET", "/items/:id") { "OK" }

[1, 2, 256, 8192].each do |size|
  ids = Array.new(size, &.to_s)
  paths = Array.new(size) { |i| size == 1 ? "/health" : "/items/#{i}" }
  [10_000, 500_000].each do |total|
    done = Channel(Bool).new
    ready = Channel(Nil).new
    start = Channel(Nil).new
    workers.times do |worker|
      run = -> {
        ready.send(nil)
        start.receive?
        done.send((total // workers).times.all? do |i|
          index = (i + worker) % size
          path = paths[index]
          result = router.lookup_route("GET", path)
          result.found? && (size == 1 ? result.payload.path == path : result.params["id"]? == ids[index])
        end)
        nil
      }
      {% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 %}
        contexts[worker].spawn(&run)
      {% else %}
        spawn(&run)
      {% end %}
    end
    workers.times { ready.receive }
    GC.collect
    allocated = GC.stats.total_bytes
    elapsed = Time.measure do
      start.close
      workers.times { raise "wrong route" unless done.receive }
    end
    bytes = GC.stats.total_bytes - allocated
    next if total == 10_000
    count = total // workers * workers
    printf "%d workers %5d paths %8.1f ns/lookup %8.1f B/lookup\n", workers, size, elapsed.total_nanoseconds / count, bytes / count
  end
end
