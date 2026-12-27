# The native audio runner — opt-in: `require
# "positron/plugins/audio/runner"` installs the Sysports::Audio and
# Sysports::Microphone runners. Apps without it keep the headless
# no-op ports and link no audio code.
#
# Platform split:
#   Android  → ./android_runner.cr (Java MediaPlayer pool +
#              AudioRecord ring through the JNI bridge — no C in the
#              APK)
#   desktops,
#   iOS      → ./minaudio_runner.cr (vendored miniaudio C; desktops
#              build it via the shard's rake, iOS via build_ios.sh)

{% if flag?(:android) %}
  require "./android_runner"
{% else %}
  require "./minaudio_runner"
{% end %}
