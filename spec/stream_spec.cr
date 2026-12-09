require "../src/positron/event_bus"
require "../src/positron/async_work"
{% if compare_versions(Crystal::VERSION, "1.21.0") >= 0 %}
  require "../src/positron/async_work_parallel"
{% else %}
  require "../src/positron/async_work_fallback"
{% end %}
require "../src/positron/command_registry"
require "../src/positron/state_manager"
require "../src/positron/http_router"
require "../src/positron/plugin"
require "../src/positron/js_facade_generator"
require "../src/positron/dev/asset_server"
require "../src/positron/ports/webview_port"
require "../src/positron/ports/tray_port"
require "../src/positron/application"
require "../src/positron/host"
require "spec"
require "json"

# Headless fakes (the host_spec pattern) so StreamHub can be exercised
# without a GUI: every emit_to_js lands in the eval log.
class NullWebView < Positron::WebViewPort
  property evals = [] of String

  def create(config : Positron::WebViewConfig); end

  def load_url(url : String); end

  def load_html(html : String, base_url : String? = nil); end

  def eval_js(script : String)
    evals << script
  end

  def show; end

  def hide; end

  def close; end

  def bind(name : String, &handler : String -> String); end
end

class NullTray < Positron::TrayPort
  def supported? : Bool
    false
  end

  def create(icon : Positron::IconSource? = nil, title : String? = nil); end

  def set_icon(icon : Positron::IconSource); end

  def set_title(title : String); end

  def set_tooltip(tooltip : String); end

  def add_or_update_item(item : Positron::TrayItem); end

  def add_separator(id : Int32); end

  def remove_item(id : Int32); end

  def show_item(id : Int32); end

  def hide_item(id : Int32); end

  def on_item_click(&block : Int32 ->); end

  def show; end

  def hide; end

  def quit; end
end

class FakeStreamHost < Positron::Host
  getter webview : Positron::WebViewPort
  getter tray : Positron::TrayPort

  def initialize(app : Positron::Application)
    @webview = NullWebView.new
    @tray = NullTray.new
    super(app)
  end

  def eval_js(script : String)
    webview.eval_js(script)
  end

  def run_on_main(&block : ->) : Nil
    block.call
  end

  def run; end

  def stop; end
end

class StreamApp < Positron::Application
  def on_ready; end

  def application_html : String
    ""
  end
end

def build_stream_host
  FakeStreamHost.new(StreamApp.new)
end

def evals_of(host)
  host.webview.as(NullWebView).evals
end

describe Positron::Stream do
  it "streams chunks and done to the frontend as notify events" do
    host = build_stream_host

    stream = host.start_stream do |s|
      s.push({text: "hello"})
      s.push({text: "world"})
    end

    sleep 50.milliseconds # let the producer fiber run

    evals = evals_of(host)
    evals.size.should eq(3) # 2 chunks + done
    evals[0].should contain("__positronNotify(\"stream.chunk\"")
    evals[0].should contain("\"stream\":\"#{stream.id}\"")
    evals[0].should contain("\"data\":{\"text\":\"hello\"}")
    evals[1].should contain("\"text\":\"world\"")
    evals[2].should contain("__positronNotify(\"stream.done\"")
    evals[2].should contain("\"stream\":\"#{stream.id}\"")
  end

  it "closes the stream implicitly when the producer returns" do
    host = build_stream_host

    stream = host.start_stream { |_s| }
    sleep 50.milliseconds

    stream.closed?.should be_true
    evals_of(host).last.should contain("__positronNotify(\"stream.done\"")
    # the hub forgets finished streams: cancel reports unknown
    host.stream_hub.cancel(stream.id).should be_false
  end

  it "reports a crashing producer as stream.error" do
    host = build_stream_host

    stream = host.start_stream { |_s| raise ArgumentError.new("kaboom") }
    sleep 50.milliseconds

    stream.closed?.should be_true
    last = evals_of(host).last
    last.should contain("__positronNotify(\"stream.error\"")
    last.should contain("\"stream\":\"#{stream.id}\"")
    last.should contain("\"error\":\"kaboom\"")
  end

  it "stops delivery on stream.cancel and reports cancellation as done" do
    host = build_stream_host

    stream = host.start_stream do |s|
      i = 0
      until s.cancelled?
        s.push({i: i})
        i += 1
        sleep 5.milliseconds
      end
    end

    sleep 30.milliseconds # producer is running and pushing

    response = host.dispatch_now(
      %({"type":"command","id":"c1","name":"stream.cancel","args":{"id":"#{stream.id}"}}))
    response.should contain("true")

    sleep 20.milliseconds # producer observes cancelled? and exits

    stream.cancelled?.should be_true
    done = evals_of(host).select(&.includes?("__positronNotify(\"stream.done\""))
    done.size.should eq(1)
    done.first.should contain("\"canceled\":true")

    # no chunks after the cancellation event
    index = evals_of(host).index(done.first).not_nil!
    evals_of(host)[index..].none?(&.includes?("stream.chunk")).should be_true
  end

  it "answers stream.cancel with an error for unknown ids" do
    host = build_stream_host

    response = host.dispatch_now(
      %({"type":"command","id":"c2","name":"stream.cancel","args":{"id":"deadbeef"}}))

    response.should contain("false")
    response.should contain("no such stream: deadbeef")
  end

  it "makes late pushes no-ops after close" do
    host = build_stream_host

    stream = host.start_stream { |_s| }
    sleep 50.milliseconds
    before = evals_of(host).size

    stream.push({text: "too late"})
    stream.close # second close is also a no-op

    evals_of(host).size.should eq(before)
  end

  it "runs on_cancel callbacks when the consumer cancels" do
    host = build_stream_host

    woke = Channel(Nil).new(1)
    stream = host.start_stream do |s|
      s.on_cancel { woke.send(nil) }
      woke.receive # blocking producer woken by cancellation
    end

    sleep 20.milliseconds # producer parked in receive
    host.stream_hub.cancel(stream.id)
    sleep 50.milliseconds

    stream.cancelled?.should be_true
    # cancel callback fired, done(canceled) emitted, hub cleaned up
    evals_of(host).last.should contain("\"canceled\":true")
    host.stream_hub.cancel(stream.id).should be_false
  end
end
