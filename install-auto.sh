#!/bin/zsh
# 로그인 시 자동으로 카메라 감시 시작 (끄려면 ./uninstall-auto.sh)
cd "$(dirname "$0")"
L=com.kyeokyeo.canon-wifi-import
P=~/Library/LaunchAgents/$L.plist
cat > $P <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$L</string>
  <key>ProgramArguments</key><array><string>$(pwd)/canon-wifi-import</string><string>--watch</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/CanonWifiImport.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/CanonWifiImport.log</string>
</dict></plist>
PL
launchctl bootout gui/$(id -u)/$L 2>/dev/null
launchctl bootstrap gui/$(id -u) $P && echo "자동 가져오기 켜짐 (로그: ~/Library/Logs/CanonWifiImport.log)"
