require "../src/positron/ports/webview_port"
require "spec"
require "json"

# The port-level streaming contract every platform adapter implements
# (WKURLSchemeTask didReceiveData: on WebKit, a GInputStream the
# network process drains on WebKitGTK, a Java InputStream over the
# Android shim queue; Windows buffers to completion inside a
# deferral). The producer block is pulled lazily and may block.
describe Positron::SchemeResponse do
  it "one-shot responses carry bytes and a MIME type, no source" do
    response = Positron::SchemeResponse.new(Bytes[1, 2, 3], "application/octet-stream")

    response.bytes.should eq(Bytes[1, 2, 3])
    response.mime_type.should eq("application/octet-stream")
    response.source.should be_nil
    response.streaming?.should be_false
  end

  it "streaming responses pull chunks lazily through the source" do
    calls = 0
    response = Positron::SchemeResponse.streaming("text/plain; charset=utf-8") do
      calls += 1
      calls <= 2 ? "chunk-#{calls}".to_slice : nil
    end

    response.streaming?.should be_true
    response.mime_type.should eq("text/plain; charset=utf-8")
    response.bytes.should be_empty # bytes carry no meaning for streams
    calls.should eq(0) # lazy: nothing produced before the first pull

    source = response.source.not_nil!
    source.cancelled?.should be_false
    source.next_chunk.should eq("chunk-1".to_slice)
    source.next_chunk.should eq("chunk-2".to_slice)
    source.next_chunk.should be_nil # EOF
    calls.should eq(3)
  end

  it "cancel stops the source: later pulls return nil without calling the block" do
    calls = 0
    response = Positron::SchemeResponse.streaming("text/plain") do
      calls += 1
      "x".to_slice
    end
    source = response.source.not_nil!

    source.next_chunk.should eq("x".to_slice)
    source.cancel
    source.cancelled?.should be_true

    # A cancelled source is silent even for a producer that would
    # happily continue.
    source.next_chunk.should be_nil
    calls.should eq(1)
    source.cancel # idempotent
  end

  it "cancel wins over a producer with more data (adapter stop contract)" do
    response = Positron::SchemeResponse.streaming("text/plain") { "more".to_slice }
    source = response.source.not_nil!

    source.cancel
    source.next_chunk.should be_nil
  end
end
