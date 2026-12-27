require "spec"
require "../src/sysports"

describe "runner ports defaults" do
  after_each do
    Sysports::Haptics.use_runner
    Sysports::Badge.use_runner
    Sysports::Share.use_runner
    Sysports::Motion.use(nil)
  end

  it "haptics: silent no-op without a runner" do
    Sysports::Haptics.supported?.should be_false
    Sysports::Haptics.tap(Sysports::Haptics::STYLE_HEAVY).should be_nil
    Sysports::Haptics.vibrate(50).should be_nil
  end

  it "haptics: runner receives (style, ms)" do
    seen = [] of {Int32, Int32}
    Sysports::Haptics.use_runner { |style, ms| seen << {style, ms} }
    Sysports::Haptics.supported?.should be_true
    Sysports::Haptics.tap(Sysports::Haptics::STYLE_SELECTION)
    Sysports::Haptics.vibrate(120)
    seen.should eq([{Sysports::Haptics::STYLE_SELECTION, 0},
                    {Sysports::Haptics::STYLE_MEDIUM, 120}])
  end

  it "badge: unsupported without a runner" do
    Sysports::Badge.supported?.should be_false
    Sysports::Badge.set(3).should be_false
    Sysports::Badge.clear
  end

  it "badge: set/clear through the runner" do
    counts = [] of Int32
    Sysports::Badge.use_runner { |count| counts << count }
    Sysports::Badge.supported?.should be_true
    Sysports::Badge.set(5).should be_true
    Sysports::Badge.set(100_000).should be_true # clamped
    Sysports::Badge.clear
    counts.should eq([5, 99_999, 0])
  end

  it "share: unsupported without a runner" do
    Sysports::Share.supported?.should be_false
    Sysports::Share.text("subject", "body").should be_false
  end

  it "share: routes through the runner" do
    Sysports::Share.use_runner { |subject, text| subject == "s" && text == "t" }
    Sysports::Share.supported?.should be_true
    Sysports::Share.text("s", "t").should be_true
    Sysports::Share.text("no", "t").should be_false
  end

  it "motion: headless default answers false" do
    Sysports::Motion.reduced?.should be_false
  end

  it "motion: installed implementation is consulted" do
    Sysports::Motion.use(Sysports::Motion::Implementation.new)
    # still false — subclass below flips it
    Sysports::Motion.reduced?.should be_false
    Sysports::Motion.use(ReducedMotionImpl.new)
    Sysports::Motion.reduced?.should be_true
    Sysports::Motion.use(nil)
    Sysports::Motion.reduced?.should be_false
  end
end

private class ReducedMotionImpl < Sysports::Motion::Implementation
  def reduced? : Bool
    true
  end
end
